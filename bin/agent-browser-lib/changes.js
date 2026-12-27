'use strict';

const { capture, fence, diffLines, fit, show } = require('./snapshot.js');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const FULL = { lines: 40, chars: 2500 };
const BRIEF = { lines: 12, chars: 800 };

/** `POST /api/comments`: never the query's values, which can carry tokens. */
function requestLabel(method, url, pageUrl) {
  try {
    const u = new URL(url);
    const host = u.host === new URL(pageUrl).host ? '' : u.host;
    return `${method} ${host}${u.pathname.slice(0, 120)}${u.search ? '?…' : ''}`;
  } catch { return `${method} (request)`; }
}

/**
 * Does something on the page and reports what came of it: where the page went, which elements and
 * text appeared, changed or left, the requests it sent, and any pop-up it raised.
 */
async function withChanges(scope, { report = true, brief = false, minWait = 350, boundaries = true, acceptDialog = false, scrub, waitForPageReady }, action) {
  const { root } = scope;
  const room = brief ? BRIEF : FULL;
  const off = [];
  const dialogs = [];
  const requests = new Map();
  let loading = false;
  let navigated = false;
  let mainFrame = null;
  let recording = false;

  await root.send('Page.getFrameTree').then((r) => { mainFrame = r.frameTree.frame.id; }, () => {});
  // A page's own pop-up freezes it until answered. Closing one never agrees to anything unless asked to.
  off.push(root.on('Page.javascriptDialogOpening', (p) => {
    const accept = p.type === 'alert' || acceptDialog;
    const entry = { type: p.type, message: scrub(String(p.message || '')).slice(0, 300), answered: accept ? (p.type === 'alert' ? 'closed' : 'OK') : 'Cancel' };
    dialogs.push(entry);
    root.send('Page.handleJavaScriptDialog', { accept }).catch(() => { entry.answered = 'by the open Agent Browser window'; });
  }));
  off.push(root.on('Page.frameStartedLoading', (p) => { if (p.frameId === mainFrame) loading = true; }));
  off.push(root.on('Page.frameStoppedLoading', (p) => { if (p.frameId === mainFrame) loading = false; }));
  off.push(root.on('Page.frameNavigated', (p) => { if (!p.frame.parentId) navigated = true; }));

  let before = null;
  const clients = [...new Set([root, scope.cdp])];
  if (report) {
    for (const c of clients) {
      const key = (id) => `${clients.indexOf(c)}:${id}`;
      off.push(c.on('Network.requestWillBeSent', (p) => {
        if (recording && ['XHR', 'Fetch'].includes(p.type)) requests.set(key(p.requestId), { method: p.request.method, url: p.request.url });
      }));
      off.push(c.on('Network.responseReceived', (p) => { const r = requests.get(key(p.requestId)); if (r) r.status = p.response.status; }));
      off.push(c.on('Network.loadingFinished', (p) => { const r = requests.get(key(p.requestId)); if (r) r.done = true; }));
      off.push(c.on('Network.loadingFailed', (p) => { const r = requests.get(key(p.requestId)); if (r) { r.done = true; r.status = r.status || 'failed'; } }));
    }
    await Promise.all(clients.map((c) => c.send('Network.enable').catch(() => {})));
    before = await capture(scope, { all: true, scrub }).catch(() => null);
  }
  const start = before || await scope.value('info').catch(() => ({}));

  try {
    recording = true;
    const result = await action();

    const began = Date.now();
    await sleep(Math.min(minWait, 150));
    while (Date.now() - began < 1500 && !loading && !navigated) {
      const calm = await scope.value('quiet', 150, 1500).catch(() => null);
      if (calm === null) break; // the page is being replaced
      const busy = [...requests.values()].some((r) => !r.done);
      if (calm && !busy && Date.now() - began >= minWait) break;
      await sleep(50);
    }
    const slow = Date.now() + 10000;
    while (loading && Date.now() < slow) await sleep(100);
    await waitForPageReady(root, 10000, 150);
    recording = false;
    if (navigated) scope.forget();

    let changes;
    if (report || dialogs.length) changes = {};
    if (report) {
      const after = await capture(scope, { all: true, scrub }).catch(() => null);
      if (after) {
        if (after.url !== start.url) changes.url = after.url;
        if (after.title !== start.title) changes.title = after.title;
        if (navigated || !before) {
          const { kept, left } = fit(after.lines, room.chars, { newPage: true });
          const lines = kept.slice(0, room.lines);
          changes.newPage = true;
          changes.page = fence(lines.map(show).join('\n'), boundaries);
          const more = left + kept.length - lines.length;
          if (more) changes.more = `${more} more lines; take a snapshot for the rest`;
        } else {
          const { added, removed } = diffLines(before.lines, after.lines);
          const lines = [];
          let used = 0;
          for (const l of [...added, ...removed]) {
            if (lines.length >= room.lines || used + l.length > room.chars) break;
            lines.push(l);
            used += l.length + 1;
          }
          if (lines.length) changes.page = fence(lines.join('\n'), boundaries);
          const more = added.length + removed.length - lines.length;
          if (more) changes.more = `${more} more changes; take a snapshot to see them`;
        }
      } else changes.note = "Couldn't read the page afterward; take a snapshot.";
      // Things sent (POST and so on) and failures come before plain reads.
      const list = [...requests.values()].sort((a, b) => (a.method === 'GET') - (b.method === 'GET'));
      const labels = [...new Set(list.map((r) => scrub(`${requestLabel(r.method, r.url, start.url)} -> ${r.status || 'pending'}`)))];
      if (labels.length) changes.requests = labels.slice(0, 8).concat(labels.length > 8 ? [`+${labels.length - 8} more`] : []);
      if (!Object.keys(changes).length && !dialogs.length) changes.note = 'Nothing on the page changed.';
    }
    if (dialogs.length) changes.dialogs = dialogs;
    return { result, changes };
  } finally {
    off.forEach((stop) => stop());
  }
}

module.exports = { withChanges };
