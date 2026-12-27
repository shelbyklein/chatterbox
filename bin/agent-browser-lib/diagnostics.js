'use strict';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const PRIVATE_HEADER = /cookie|authorization|auth|token|secret|session|api-?key|csrf|xsrf|credential|signature/i;

/** An address with its query's names but not their values, which can carry tokens. */
function plainUrl(raw) {
  try {
    const u = new URL(raw);
    if (!/^https?:$/.test(u.protocol)) return `${u.protocol}…`;
    const keys = [...new Set(u.searchParams.keys())].slice(0, 8);
    return `${u.origin}${u.pathname.slice(0, 160)}${keys.length ? `?${keys.map((k) => `${k.slice(0, 40)}=…`).join('&')}` : ''}`;
  } catch { return '(address)'; }
}

/** Keys and tokens a page printed in its own console. */
const hideTokens = (text) => String(text)
  .replace(/\beyJ[\w-]{8,}(\.[\w-]+){0,2}/g, '[token]')
  .replace(/\b(bearer|basic)\s+[\w.+/=~-]{8,}/gi, '$1 [token]')
  .replace(/https?:\/\/[^\s"'<>)]+/g, (u) => plainUrl(u))
  .replace(/((?:pass(?:word)?|token|secret|api[_-]?key|authorization)["']?\s*[:=]\s*["']?)[^\s"',}]+/gi, '$1[redacted]');

const headers = (all) => Object.fromEntries(Object.entries(all || {})
  .map(([k, v]) => [k, PRIVATE_HEADER.test(k) ? '[redacted]' : hideTokens(v).slice(0, 200)])
  // Cookies and sign-in headers aren't listed at all.
  .filter(([k]) => !/^(set-)?cookie2?$|^(proxy-)?authorization$/i.test(k)));

const argText = (a) => {
  if (a.type === 'string') return a.value;
  if (a.value !== undefined) return JSON.stringify(a.value);
  if (a.preview?.properties) return `{${a.preview.properties.map((p) => `${p.name}: ${p.value}`).join(', ')}}`;
  return a.description || a.unserializableValue || a.type;
};
const where = (frame) => (frame?.url ? ` (${plainUrl(frame.url).split('/').slice(-1)[0] || 'page'}:${frame.lineNumber + 1})` : '');

/** What the page has printed and thrown since it loaded. Chrome keeps it and tells a new connection. */
async function readConsole(cdp, { errorsOnly = false, clear = false } = {}) {
  const lines = [];
  const calls = [];
  const add = (time, level, text) => lines.push({ time, level, text: hideTokens(text).replace(/\s+/g, ' ').trim().slice(0, 500) });
  cdp.on('Runtime.consoleAPICalled', (p) => calls.push(p));
  cdp.on('Runtime.exceptionThrown', ({ timestamp, exceptionDetails: d }) => add(timestamp, 'error',
    `${d.text} ${String(d.exception?.description || d.exception?.value || '').split('\n')[0]}${where({ url: d.url, lineNumber: d.lineNumber })}`));
  cdp.on('Log.entryAdded', ({ entry }) => add(entry.timestamp, entry.level === 'warning' ? 'warn' : entry.level, `${entry.text}${entry.url ? ` ${entry.url}` : ''}`));
  await cdp.send('Runtime.enable');
  await cdp.send('Log.enable');
  await sleep(120);
  // Older messages name an object without saying what's in it, so ask, for the newest ones.
  await Promise.all(calls.slice(-60).flatMap((p) => p.args).filter((a) => a.type === 'object' && a.objectId && !a.preview && !['error', 'null'].includes(a.subtype))
    .slice(-60).map(async (a) => {
      const { result } = await cdp.send('Runtime.getProperties', { objectId: a.objectId, ownProperties: true }).catch(() => ({ result: [] }));
      const own = result.filter((x) => x.enumerable && x.value).slice(0, 8);
      if (own.length) a.preview = { properties: own.map((x) => ({ name: x.name, value: x.value.type === 'object' ? x.value.description : String(x.value.value ?? x.value.type) })) };
    }));
  for (const p of calls) add(p.timestamp, p.type === 'warning' ? 'warn' : p.type, p.args.map(argText).join(' ') + where(p.stackTrace?.callFrames?.[0]));
  if (clear) await Promise.all([cdp.send('Runtime.discardConsoleEntries'), cdp.send('Log.clear')]);
  return lines.filter((l) => !errorsOnly || ['error', 'assert'].includes(l.level)).sort((a, b) => a.time - b.time);
}

/** Watches requests as they happen, for `ms` or while the page reloads. */
async function watchRequests(cdp, { ms = 0, reload = false, withHeaders = false, waitForPageReady }) {
  const seen = new Map();
  cdp.on('Network.requestWillBeSent', (p) => seen.set(p.requestId, {
    method: p.request.method, url: p.request.url, kind: String(p.type || '').toLowerCase(), start: p.timestamp, status: null,
    ...(withHeaders ? { requestHeaders: headers(p.request.headers) } : {}),
  }));
  cdp.on('Network.responseReceived', (p) => {
    const r = seen.get(p.requestId);
    if (r) Object.assign(r, { status: p.response.status }, withHeaders ? { responseHeaders: headers(p.response.headers) } : {});
  });
  const end = (p, more) => { const r = seen.get(p.requestId); if (r) Object.assign(r, { ms: Math.round((p.timestamp - r.start) * 1000) }, more); };
  cdp.on('Network.loadingFinished', (p) => end(p));
  cdp.on('Network.loadingFailed', (p) => end(p, { failed: p.blockedReason || p.errorText || 'failed' }));
  await cdp.send('Network.enable');
  if (reload) {
    cdp.on('Page.javascriptDialogOpening', (p) => cdp.send('Page.handleJavaScriptDialog', { accept: p.type === 'alert' }).catch(() => {}));
    await cdp.send('Page.enable');
    await cdp.send('Page.reload');
    await sleep(300);
    await waitForPageReady(cdp, 20000, 800);
  }
  if (ms) await sleep(Math.min(Number(ms) || 0, 60000));
  return [...seen.values()].map(({ start, ...r }) => r);
}

module.exports = { readConsole, watchRequests, plainUrl };
