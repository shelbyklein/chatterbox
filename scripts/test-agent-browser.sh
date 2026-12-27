#!/bin/bash
# End-to-end test for bin/agent-browser against real headless Google Chrome:
# persistent cookies across Chrome restarts, server-side session expiry + zero-exposure
# auto-relogin, two-step + TOTP 2FA login, CAPTCHA human-handoff detection, DOM snapshot/
# click/type/upload/screenshot, and MCP JSON-RPC stdio round-trips.
set -euo pipefail
cd "$(dirname "$0")/.."
source "$(dirname "$0")/lib/test-hygiene.sh"

TMP=$(mktemp -d /tmp/chatterbox-agent-browser.XXXXXX)
unset CHATTERBOX_CHAT_ID
export CHATTERBOX_BROWSER_DIR="$TMP/AgentBrowser"
export CHATTERBOX_BROWSER_PORT=$(free_port)
SERVER_PORT=$(free_port)
NODE_BIN=$([[ -x /opt/homebrew/bin/node ]] && echo /opt/homebrew/bin/node || command -v node)
"$NODE_BIN" tests/agent-browser/outlook.js

cleanup_browser() {
  bin/agent-browser stop >/dev/null 2>&1 || true
}
trap cleanup_browser EXIT

echo "1. Checking RFC 6238 TOTP test vector..."
TOTP_OUT=$(bin/agent-browser _totp GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ --time 59000)
[[ "$TOTP_OUT" == "287082" ]] || { echo "FAIL: expected TOTP 287082, got $TOTP_OUT" >&2; exit 1; }

echo "2. Starting local mock ReviewStudio + 2FA + CAPTCHA server on port $SERVER_PORT..."
cat <<'EOF' > "$TMP/mock-server.js"
const http = require('node:http');
const crypto = require('node:crypto');

const PORT = Number(process.env.MOCK_PORT);
const EXPECT_USER = 'shelby@example.test';
const EXPECT_PASS = 'Sup3r-Secret-Proof-Pass!';
const TOTP_SECRET = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';

function base32Decode(s) {
  const alpha = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  let bits = 0, val = 0, out = [];
  for (const ch of s.toUpperCase().replace(/[\s=-]+/g, '')) {
    val = (val << 5) | alpha.indexOf(ch);
    bits += 5;
    if (bits >= 8) { out.push((val >>> (bits - 8)) & 0xff); bits -= 8; }
  }
  return Buffer.from(out);
}
function totpAt(offsetSteps = 0) {
  const key = base32Decode(TOTP_SECRET);
  const counter = BigInt(Math.floor(Date.now() / 1000 / 30) + offsetSteps);
  const buf = Buffer.alloc(8); buf.writeBigUInt64BE(counter, 0);
  const h = crypto.createHmac('sha1', key).update(buf).digest();
  const off = h[h.length - 1] & 0x0f;
  const code = (((h[off] & 0x7f) << 24) | ((h[off+1] & 0xff) << 16) | ((h[off+2] & 0xff) << 8) | (h[off+3] & 0xff)) % 1000000;
  return String(code).padStart(6, '0');
}
function validTotp(code) {
  return [-1, 0, 1].some((d) => totpAt(d) === String(code || '').trim());
}

let activeTokens = new Set();
let active2faTokens = new Set();
let strictSessions = new Map();
let loginCount = 0;
let lastBoxes = null; // the boxes ticked at the last sign-in

function parseCookies(req) {
  const out = {};
  for (const part of String(req.headers.cookie || '').split(';')) {
    const i = part.indexOf('=');
    if (i > 0) out[part.slice(0, i).trim()] = part.slice(i + 1).trim();
  }
  return out;
}

function readBody(req) {
  return new Promise((resolve) => {
    let data = '';
    req.on('data', (c) => (data += c));
    req.on('end', () => resolve(data));
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://127.0.0.1:${PORT}`);
  const cookies = parseCookies(req);

  if (url.pathname === '/health') {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: true, loginCount, lastBoxes }));
    return;
  }

  if (url.pathname === '/expire-session') {
    activeTokens.clear();
    active2faTokens.clear();
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ expired: true }));
    return;
  }

  if (url.pathname === '/login' && req.method === 'GET') {
    const next = url.searchParams.get('next') || '/app';
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>MockRS Sign In</title></head><body>
      <h1>Sign in to MockRS</h1>
      <form method="POST" action="/login">
        <input type="hidden" name="next" value="${next}">
        <label for="email">Email</label>
        <input id="email" name="email" type="email" autocomplete="username" required>
        <label for="pw">Password</label>
        <input id="pw" name="password" type="password" required>
        <label><input type="checkbox" name="news" value="1"> Email me news</label>
        <label><input type="checkbox" name="public" value="1"> Don't remember me here</label>
        <input id="keep" type="checkbox" name="persist" value="1" style="position:absolute;opacity:0;width:0;height:0"><label for="keep">Remember me</label>
        <button type="submit">Sign In</button>
      </form>
    </body></html>`);
    return;
  }

  if (url.pathname === '/login' && req.method === 'POST') {
    const body = new URLSearchParams(await readBody(req));
    if (body.get('email') === EXPECT_USER && body.get('password') === EXPECT_PASS) {
      loginCount += 1;
      lastBoxes = ['news', 'public', 'persist'].filter((n) => body.has(n)).join(',');
      const tok = crypto.randomBytes(12).toString('hex');
      activeTokens.add(tok);
      const next = body.get('next') || '/app';
      res.writeHead(302, {
        'Set-Cookie': `rs_session=${tok}; Path=/; Max-Age=86400; HttpOnly`,
        Location: next,
      });
      res.end();
      return;
    }
    res.writeHead(401, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>MockRS Sign In</title></head><body>
      <div role="alert">Invalid email or password</div>
      <form method="POST" action="/login">
        <input name="email" type="email"><input name="password" type="password"><button type="submit">Sign In</button>
      </form>
    </body></html>`);
    return;
  }

  if (url.pathname === '/app' || url.pathname === '/app/project/42') {
    if (!activeTokens.has(cookies.rs_session)) {
      res.writeHead(302, { Location: `/login?next=${encodeURIComponent(url.pathname)}` });
      res.end();
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>MockRS Project 42</title></head><body>
      <h1>Project 42: USA Archery Brochure</h1>
      <p id="status">Pending Review</p>
      <input id="comment-box" type="text" placeholder="Leave a review note">
      <button id="approve-btn" onclick="document.getElementById('status').textContent = 'Approved: ' + document.getElementById('comment-box').value">Approve Proof</button>
      <input id="proof-file" type="file" onchange="document.getElementById('upload-status').textContent = this.files[0]?.name || ''">
      <div id="upload-status">none</div>
    </body></html>`);
    return;
  }

  // Two-step + TOTP 2FA flow
  if (url.pathname === '/login-2fa') {
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>2FA Portal Sign In</title></head><body>
      <h1>Sign in with 2FA</h1>
      <div id="step1">
        <input id="u" type="email" placeholder="Email">
        <button id="next1" onclick="document.getElementById('step1').style.display='none';document.getElementById('step2').style.display='block';">Continue</button>
      </div>
      <div id="step2" style="display:none">
        <input id="p" type="password" placeholder="Password">
        <button id="next2" onclick="document.getElementById('step2').style.display='none';document.getElementById('step3').style.display='block';">Sign In</button>
      </div>
      <div id="step3" style="display:none">
        <p>Enter your 6-digit authenticator verification code:</p>
        <input id="otp" autocomplete="one-time-code" inputmode="numeric" placeholder="6-digit code">
        <button id="verify" onclick="fetch('/verify-2fa',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({u:document.getElementById('u').value,p:document.getElementById('p').value,otp:document.getElementById('otp').value})}).then(r=>{if(r.ok)location.href='/app-2fa';})">Verify</button>
      </div>
    </body></html>`);
    return;
  }

  if (url.pathname === '/verify-2fa' && req.method === 'POST') {
    const data = JSON.parse(await readBody(req));
    if (data.u === EXPECT_USER && data.p === EXPECT_PASS && validTotp(data.otp)) {
      const tok = crypto.randomBytes(12).toString('hex');
      active2faTokens.add(tok);
      res.writeHead(200, {
        'Set-Cookie': `rs2fa=${tok}; Path=/; Max-Age=86400; HttpOnly`,
        'Content-Type': 'application/json',
      });
      res.end(JSON.stringify({ ok: true }));
      return;
    }
    res.writeHead(401, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: false }));
    return;
  }

  if (url.pathname === '/app-2fa') {
    if (!active2faTokens.has(cookies.rs2fa)) {
      res.writeHead(302, { Location: '/login-2fa' });
      res.end();
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>2FA Portal Dashboard</title></head><body><h1>2FA Authenticated OK</h1></body></html>`);
    return;
  }

  if (url.pathname === '/captcha') {
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>Security Check</title></head><body>
      <h1>Verify you are human</h1>
      <div class="cf-turnstile"></div>
    </body></html>`);
    return;
  }

  // Session-only cookie (no Max-Age/Expires) endpoint — mimics Dropbox/SSO session cookies.
  if (url.pathname === '/session-login') {
    res.writeHead(200, {
      'Set-Cookie': ['sjar=session-only-secret-token; Path=/; HttpOnly', 'sid_flag=1; Path=/'],
      'Content-Type': 'text/html',
    });
    res.end('<!doctype html><html><head><title>Session Logged In</title></head><body><h1>Session cookie set</h1></body></html>');
    return;
  }

  if (url.pathname === '/session-check') {
    if (cookies.sjar === 'session-only-secret-token' && cookies.sid_flag === '1') {
      res.writeHead(200, { 'Content-Type': 'text/html' });
      res.end('<!doctype html><html><head><title>Session Still Alive</title></head><body><h1 id="sess-ok">SESSION_COOKIE_SURVIVED</h1></body></html>');
    } else {
      res.writeHead(401, { 'Content-Type': 'text/html' });
      res.end('<!doctype html><html><head><title>Session Lost</title></head><body><h1>SESSION_COOKIE_LOST</h1></body></html>');
    }
    return;
  }

  // Strict UA-bound session-only cookie + sessionStorage endpoint — mimics Apple / Cloudflare /
  // Dropbox / MSAL services that reject HeadlessChrome UA changes or wiped sessionStorage.
  if (url.pathname === '/strict-login') {
    const ua = String(req.headers['user-agent'] || '');
    const tok = 'strict-' + crypto.randomBytes(8).toString('hex');
    strictSessions.set(tok, ua);
    res.writeHead(200, {
      'Set-Cookie': [`strict_sess=${tok}; Path=/; HttpOnly`],
      'Content-Type': 'text/html',
    });
    res.end(`<!doctype html><html><head><title>Strict Login</title></head><body>
      <script>sessionStorage.setItem('strict_ss_token', 'ss-secret-42');</script>
      <h1>Strict Login OK</h1>
    </body></html>`);
    return;
  }

  if (url.pathname === '/strict-check') {
    const ua = String(req.headers['user-agent'] || '');
    const expectedUa = strictSessions.get(cookies.strict_sess);
    const uaMatches = Boolean(expectedUa && expectedUa === ua && !ua.includes('HeadlessChrome'));
    if (!uaMatches) {
      res.writeHead(401, { 'Content-Type': 'text/html' });
      res.end(`<!doctype html><html><head><title>Strict Auth Rejected</title></head><body>
        <h1>STRICT_AUTH_REJECTED</h1>
        <pre id="reason">${JSON.stringify({ hasCookie: Boolean(cookies.strict_sess), expectedUa, gotUa: ua })}</pre>
      </body></html>`);
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html' });
    res.end(`<!doctype html><html><head><title>Strict Auth Alive</title></head><body>
      <h1>STRICT_AUTH_OK</h1>
      <div id="ss-val"></div>
      <div id="nav-ua"></div>
      <script>
        document.getElementById('ss-val').textContent = sessionStorage.getItem('strict_ss_token') || 'MISSING';
        document.getElementById('nav-ua').textContent = navigator.userAgent;
      </script>
    </body></html>`);
    return;
  }

  res.writeHead(404); res.end('Not found');
});

server.listen(PORT, '127.0.0.1', () => {
  console.log('MOCK_READY');
});
EOF

MOCK_PORT=$SERVER_PORT "$NODE_BIN" "$TMP/mock-server.js" > "$TMP/mock-server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 40); do
  grep -q MOCK_READY "$TMP/mock-server.log" 2>/dev/null && break
  sleep 0.1
done
grep -q MOCK_READY "$TMP/mock-server.log" || { echo "FAIL: mock server failed to start" >&2; exit 1; }

export MOCKRS_USER='shelby@example.test'
export MOCKRS='Sup3r-Secret-Proof-Pass!'
export MOCKRS_TOTP='GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
BASE_URL="http://127.0.0.1:$SERVER_PORT"

echo "3. Saving site recipe & checking site list..."
bin/agent-browser site add mockrs --url "$BASE_URL/app" --secret MOCKRS --name "Mock ReviewStudio" >/dev/null
SITE_LIST=$(bin/agent-browser site list)
echo "$SITE_LIST" | grep -q '"passwordPresent": true' || { echo "FAIL: passwordPresent not true" >&2; exit 1; }
if echo "$SITE_LIST" | grep -qF "$MOCKRS"; then
  echo "FAIL: secret password leaked in site list!" >&2; exit 1
fi

echo "4. Opening protected deep URL -> zero-exposure auto-login..."
LOGIN1=$(bin/agent-browser open "$BASE_URL/app/project/42" --site mockrs)
echo "$LOGIN1" | grep -q '"status": "auto_logged_in"' || { echo "FAIL: expected auto_logged_in: $LOGIN1" >&2; exit 1; }
echo "$LOGIN1" | grep -q '/app/project/42' || { echo "FAIL: did not land on deep URL: $LOGIN1" >&2; exit 1; }
if echo "$LOGIN1" | grep -qF "$MOCKRS"; then
  echo "FAIL: password leaked in login output!" >&2; exit 1
fi

echo "5. Stopping Chrome completely and reopening -> verifying persistent cookies survive restart..."
bin/agent-browser stop >/dev/null
LOGIN2=$(bin/agent-browser open "$BASE_URL/app/project/42" --site mockrs)
echo "$LOGIN2" | grep -q '"status": "already_signed_in"' || { echo "FAIL: cookie did NOT persist across Chrome restart: $LOGIN2" >&2; exit 1; }

echo "6. Simulating server-side session expiration -> verifying silent auto-relogin..."
curl -fsS "$BASE_URL/expire-session" >/dev/null
LOGIN3=$(bin/agent-browser login mockrs --url "$BASE_URL/app/project/42")
echo "$LOGIN3" | grep -q '"status": "auto_logged_in"' || { echo "FAIL: auto-relogin after expiry failed: $LOGIN3" >&2; exit 1; }

echo "6b. Remember me is ticked only for sites set to use it, and nothing else is..."
boxes() { curl -fsS "$BASE_URL/health" | "$NODE_BIN" -p 'JSON.parse(require("node:fs").readFileSync(0, "utf8")).lastBoxes'; }
relogin() { curl -fsS "$BASE_URL/expire-session" >/dev/null; bin/agent-browser login mockrs --url "$BASE_URL/app/project/42"; }
[[ -z "$(boxes)" ]] || { echo "FAIL: ticked a box without being asked: $(boxes)" >&2; exit 1; }
if echo "$LOGIN3" | grep -q rememberMe; then echo "FAIL: mentioned Remember me for a site not using it" >&2; exit 1; fi
bin/agent-browser site add mockrs --remember >/dev/null
bin/agent-browser site add mockrs --name "Mock ReviewStudio" | grep -q '"rememberMe": true' || { echo "FAIL: another change to the site lost Remember me" >&2; exit 1; }
LOGIN_KEPT=$(relogin)
echo "$LOGIN_KEPT" | grep -q '"rememberMe": "ticked"' || { echo "FAIL: Remember me not reported: $LOGIN_KEPT" >&2; exit 1; }
[[ "$(boxes)" == persist ]] || { echo "FAIL: expected only Remember me, got: $(boxes)" >&2; exit 1; }
bin/agent-browser site add mockrs --remember false >/dev/null
relogin | grep -q '"status": "auto_logged_in"' || { echo "FAIL: sign-in with Remember me off" >&2; exit 1; }
[[ -z "$(boxes)" ]] || { echo "FAIL: still ticked after turning it off" >&2; exit 1; }

echo "7. Testing snapshot, type, click, local file upload, and screenshot..."
SNAP=$(bin/agent-browser snapshot)
echo "$SNAP" | grep -q 'Project 42: USA Archery Brochure' || { echo "FAIL: snapshot text missing: $SNAP" >&2; exit 1; }
bin/agent-browser type "Looks great!" --selector '#comment-box' >/dev/null
bin/agent-browser click --text "Approve Proof" >/dev/null
STATUS_VAL=$(bin/agent-browser eval "document.getElementById('status').textContent")
echo "$STATUS_VAL" | grep -q 'Approved: Looks great!' || { echo "FAIL: click/type did not update page: $STATUS_VAL" >&2; exit 1; }

echo "sample proof pdf" > "$TMP/brochure-v2.pdf"
bin/agent-browser upload '#proof-file' "$TMP/brochure-v2.pdf" >/dev/null
UP_VAL=$(bin/agent-browser eval "document.getElementById('upload-status').textContent")
echo "$UP_VAL" | grep -q 'brochure-v2.pdf' || { echo "FAIL: file upload did not register: $UP_VAL" >&2; exit 1; }

SHOT_PATH="$TMP/proof.png"
bin/agent-browser screenshot "$SHOT_PATH" >/dev/null
[[ -s "$SHOT_PATH" ]] || { echo "FAIL: screenshot missing" >&2; exit 1; }
file "$SHOT_PATH" | grep -qi 'PNG image' || { echo "FAIL: screenshot not a PNG" >&2; exit 1; }

echo "8. Testing two-step + TOTP 2FA auto-login..."
LOGIN_2FA=$(bin/agent-browser login portal2fa --url "$BASE_URL/app-2fa" --secret MOCKRS --totp MOCKRS_TOTP)
echo "$LOGIN_2FA" | grep -q '"status": "auto_logged_in"' || { echo "FAIL: 2FA login failed: $LOGIN_2FA" >&2; exit 1; }
echo "$LOGIN_2FA" | grep -q '2FA Portal Dashboard' || { echo "FAIL: did not reach 2FA dashboard: $LOGIN_2FA" >&2; exit 1; }

bin/agent-browser site add portalkeep --url "$BASE_URL/app-2fa" --secret MOCKRS --totp MOCKRS_TOTP --remember >/dev/null
curl -fsS "$BASE_URL/expire-session" >/dev/null
KEEP_2FA=$(bin/agent-browser login portalkeep)
echo "$KEEP_2FA" | grep -q '"status": "auto_logged_in"' && echo "$KEEP_2FA" | grep -q '"rememberMe": "no such box found"' || { echo "FAIL: a site without the box should sign in and say so: $KEEP_2FA" >&2; exit 1; }
bin/agent-browser site list | "$NODE_BIN" -e 'const s=JSON.parse(require("node:fs").readFileSync(0,"utf8")).sites; const on=(id)=>s.find((x)=>x.id===id).rememberMe; if (!on("portalkeep") || on("mockrs")) process.exit(1)' || { echo "FAIL: site list Remember me" >&2; exit 1; }

echo "9. Testing CAPTCHA detection (must refuse to bypass and ask for human handoff)..."
CAP_OUT=$(bin/agent-browser login captchasite --url "$BASE_URL/captcha" --secret MOCKRS)
echo "$CAP_OUT" | grep -q '"needsHuman": true' || { echo "FAIL: expected needsHuman on CAPTCHA: $CAP_OUT" >&2; exit 1; }

echo "10. Testing MCP JSON-RPC stdio server..."
MCP_OUT=$("$NODE_BIN" -e '
const { spawn } = require("node:child_process");
const p = spawn("bin/agent-browser", ["mcp"], { stdio: ["pipe", "pipe", "pipe"] });
let buf = "";
const replies = [];
p.stdout.on("data", (d) => {
  buf += d.toString();
  while (buf.includes("\n")) {
    const i = buf.indexOf("\n");
    const line = buf.slice(0, i).trim();
    buf = buf.slice(i + 1);
    if (line) replies.push(JSON.parse(line));
    if (replies.length === 3) {
      console.log(JSON.stringify(replies));
      p.kill();
      clearTimeout(timer);
      process.exit(0);
    }
  }
});
p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2024-11-05" } }) + "\n");
p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/list", params: {} }) + "\n");
p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "browser_status", arguments: {} } }) + "\n");
const timer = setTimeout(() => { console.error("MCP timeout"); process.exit(1); }, 10000);
')
echo "$MCP_OUT" | "$NODE_BIN" -e '
const fs = require("node:fs");
const replies = JSON.parse(fs.readFileSync(0, "utf8"));
if (replies[0]?.result?.serverInfo?.name !== "chatterbox-agent-browser") process.exit(1);
if (!replies[1]?.result?.tools?.some((t) => t.name === "browser_ensure_logged_in")) process.exit(2);
const status = JSON.parse(replies[2]?.result?.content?.[0]?.text || "{}");
if (status.running !== true || status.mode !== "headless") process.exit(3);
' || { echo "FAIL: MCP assertions failed: $MCP_OUT" >&2; exit 1; }

echo "11. Testing session-linked multi-tab groups and on-demand restart restore..."
SESSION_A="11111111-1111-1111-1111-111111111111"
SESSION_B="22222222-2222-2222-2222-222222222222"
CHATTERBOX_CHAT_ID="$SESSION_A" bin/agent-browser open "$BASE_URL/app" >/dev/null
CHATTERBOX_CHAT_ID="$SESSION_A" bin/agent-browser open "$BASE_URL/app/project/42" --new-tab >/dev/null
CHATTERBOX_CHAT_ID="$SESSION_B" bin/agent-browser open "$BASE_URL/login" >/dev/null

TABS_A=$(CHATTERBOX_CHAT_ID="$SESSION_A" bin/agent-browser tabs)
echo "$TABS_A" | "$NODE_BIN" -e '
const fs = require("node:fs");
const out = JSON.parse(fs.readFileSync(0, "utf8"));
if (!out.currentSessionGroup || out.currentSessionGroup.tabIDs.length !== 2) {
  console.error("Expected Session A group to have 2 live tabs:", out);
  process.exit(1);
}
if ((out.currentSessionGroup.savedTabs || []).length !== 2) {
  console.error("Expected Session A group to snapshot 2 savedTabs:", out);
  process.exit(2);
}
const ownTabs = out.tabs.filter((t) => t.inCurrentSessionGroup);
if (ownTabs.length !== 2) {
  console.error("Expected 2 tabs marked inCurrentSessionGroup:", out);
  process.exit(3);
}
if ((out.groups || []).length < 2) {
  console.error("Expected at least 2 distinct session groups:", out);
  process.exit(4);
}
' || { echo "FAIL: session tab group assertions failed: $TABS_A" >&2; exit 1; }

bin/agent-browser stop >/dev/null
"$NODE_BIN" -e '
const fs = require("node:fs");
const data = JSON.parse(fs.readFileSync(process.env.CHATTERBOX_BROWSER_DIR + "/tab-groups.json", "utf8"));
const ga = data.groups.find((g) => g.sessionID === "'"$SESSION_A"'");
const gb = data.groups.find((g) => g.sessionID === "'"$SESSION_B"'");
if (!ga || ga.tabIDs.length !== 0 || ga.savedTabs.length !== 2) {
  console.error("Expected Session A to keep 2 savedTabs after stop:", ga);
  process.exit(1);
}
if (!gb || gb.tabIDs.length !== 0 || gb.savedTabs.length !== 1) {
  console.error("Expected Session B to keep 1 savedTab after stop:", gb);
  process.exit(2);
}
' || { echo "FAIL: savedTabs not preserved on stop" >&2; exit 1; }

# On-demand restore: touching Session A restores ONLY Session A's 2 saved tabs, leaving Session B restorable.
CHATTERBOX_CHAT_ID="$SESSION_A" bin/agent-browser snapshot >/dev/null
TABS_RESTORED=$(CHATTERBOX_CHAT_ID="$SESSION_A" bin/agent-browser tabs)
echo "$TABS_RESTORED" | "$NODE_BIN" -e '
const fs = require("node:fs");
const out = JSON.parse(fs.readFileSync(0, "utf8"));
const ga = out.groups.find((g) => g.sessionID === "'"$SESSION_A"'");
const gb = out.groups.find((g) => g.sessionID === "'"$SESSION_B"'");
if (!ga || ga.tabIDs.length !== 2) {
  console.error("Expected Session A to restore 2 live tabs on demand:", ga);
  process.exit(1);
}
if (!gb || gb.tabIDs.length !== 0 || gb.savedTabs.length !== 1) {
  console.error("Expected Session B to remain restorable until opened:", gb);
  process.exit(2);
}
' || { echo "FAIL: on-demand restore assertions failed: $TABS_RESTORED" >&2; exit 1; }

echo "12. Testing session-only cookie preservation across Chrome stop/restart (e.g. visible -> headless)..."
bin/agent-browser open "$BASE_URL/session-login" >/dev/null
bin/agent-browser stop >/dev/null
SESS_OUT=$(bin/agent-browser open "$BASE_URL/session-check")
echo "$SESS_OUT" | grep -q 'Session Still Alive' || { echo "FAIL: session-only cookie did not survive restart: $SESS_OUT" >&2; exit 1; }
[[ ! -e "$CHATTERBOX_BROWSER_DIR/session-cookies.json" ]] || { echo "FAIL: temporary session-cookies.json was not cleaned up after restore" >&2; exit 1; }

echo "13. Testing visible -> headless switch preserves UA-bound session cookies, sessionStorage, and active URL..."
bin/agent-browser show "$BASE_URL/strict-login" >/dev/null
HL_OUT=$(bin/agent-browser headless "$BASE_URL/strict-check")
echo "$HL_OUT" | grep -q 'Strict Auth Alive' || { echo "FAIL: UA-bound auth did not survive visible -> headless switch: $HL_OUT" >&2; exit 1; }
SS_VAL=$(bin/agent-browser eval "document.getElementById('ss-val').textContent")
echo "$SS_VAL" | grep -q 'ss-secret-42' || { echo "FAIL: sessionStorage did not survive visible -> headless switch: $SS_VAL" >&2; exit 1; }
NAV_UA=$(bin/agent-browser eval "document.getElementById('nav-ua').textContent")
if echo "$NAV_UA" | grep -q 'HeadlessChrome'; then
  echo "FAIL: headless navigator.userAgent still exposes HeadlessChrome: $NAV_UA" >&2; exit 1
fi
[[ ! -e "$CHATTERBOX_BROWSER_DIR/session-cookies.json" ]] || { echo "FAIL: temporary session-cookies.json was not cleaned up" >&2; exit 1; }
[[ ! -e "$CHATTERBOX_BROWSER_DIR/session-storage.json" ]] || { echo "FAIL: temporary session-storage.json was not cleaned up" >&2; exit 1; }
rm -f "$CHATTERBOX_BROWSER_DIR/state.json"
STATUS_NO_STATE=$(bin/agent-browser status)
echo "$STATUS_NO_STATE" | grep -q '"mode": "headless"' || { echo "FAIL: mode detection without state.json did not detect headless: $STATUS_NO_STATE" >&2; exit 1; }

if [[ "$(uname -s)" == Darwin ]]; then
  echo "14. Closing only the last Chrome window returns the isolated browser to headless..."
  bin/agent-browser show "$BASE_URL/session-login" >/dev/null
  BEFORE_CLOSE=$(bin/agent-browser open "$BASE_URL/session-check")
  echo "$BEFORE_CLOSE" | grep -q 'Session Still Alive' || { echo "FAIL: fixture login before close: $BEFORE_CLOSE" >&2; exit 1; }
  "$NODE_BIN" --input-type=module <<'NODE'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { setTimeout as wait } from 'node:timers/promises';
import { once } from 'node:events';

const state = () => JSON.parse(readFileSync(process.env.CHATTERBOX_BROWSER_DIR + '/state.json'));
const url = 'http://127.0.0.1:' + process.env.CHATTERBOX_BROWSER_PORT;
const initial = state();
assert.equal(initial.mode, 'visible');
const version = await fetch(url + '/json/version').then(r => r.json());
const ws = new WebSocket(version.webSocketDebuggerUrl);
await once(ws, 'open');
let id = 0;
async function send(method, params) {
  ws.send(JSON.stringify({ id: ++id, method, params }));
  const [event] = await once(ws, 'message', { signal: AbortSignal.timeout(5000) });
  const reply = JSON.parse(event.data);
  assert.equal(reply.id, id);
  assert.ifError(reply.error);
  return reply.result;
}
const pages = async () => (await fetch(url + '/json/list').then(r => r.json())).filter(t => t.type === 'page');
const [original] = await pages();
const newWindow = () => send('Target.createTarget', { url: 'about:blank', newWindow: true });
const second = await newWindow();
await send('Target.closeTarget', { targetId: original.id });
await wait(1300);
assert.deepEqual(state(), initial, 'closing one of two windows switched modes');
assert.deepEqual((await pages()).map(p => p.id), [second.targetId]);
await send('Target.closeTarget', second);
const replacement = await newWindow();
await wait(1300);
assert.deepEqual(state(), initial, 'a replacement window must stay open');
await send('Target.closeTarget', replacement);
ws.close();
for (let i = 0; i < 100; i++) {
  await wait(150);
  const current = (() => { try { return state(); } catch { return null; } })();
  if (current?.mode === 'headless' && current.pid !== initial.pid) break;
}
assert.equal(state().mode, 'headless');
assert.notEqual(state().pid, initial.pid);
assert.deepEqual((await pages()).map(p => p.url), ['about:blank'], 'closed pages must stay closed');
NODE
  AUTO_OUT=$(bin/agent-browser open "$BASE_URL/session-check")
  echo "$AUTO_OUT" | grep -q 'Session Still Alive' || { echo "FAIL: lost the session on automatic return: $AUTO_OUT" >&2; exit 1; }
  [[ ! -e "$CHATTERBOX_BROWSER_DIR/session-cookies.json" ]] || { echo "FAIL: leftover cookie snapshot" >&2; exit 1; }
  echo "15. Explicitly stopping visible Chrome keeps it stopped..."
  bin/agent-browser show >/dev/null
  bin/agent-browser stop >/dev/null
  sleep 1
  bin/agent-browser status | grep -q '"mode": "stopped"' || { echo "FAIL: explicit stop restarted Chrome" >&2; exit 1; }
fi

kill "$SERVER_PID" 2>/dev/null || true
echo "PASS: all agent-browser end-to-end checks passed."
