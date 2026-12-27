'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { axTree, idsWithin, targetFrom, findOne } = require('./locators.js');

const CONTROLS = new Set(['button', 'link', 'textbox', 'searchbox', 'combobox', 'checkbox', 'radio', 'switch', 'slider',
  'spinbutton', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'treeitem', 'listbox', 'popupbutton',
  'date', 'datetime', 'inputtime', 'colorwell', 'disclosuretriangle', 'togglebutton', 'iframe', 'iframepresentational']);
const LANDMARKS = new Set(['dialog', 'alertdialog', 'alert', 'status', 'heading', 'navigation', 'main', 'region', 'form',
  'search', 'table', 'grid', 'row', 'columnheader', 'rowheader', 'cell', 'gridcell', 'image', 'img', 'figure', 'article',
  'tabpanel', 'group', 'radiogroup', 'toolbar', 'menu', 'tree', 'progressbar', 'meter']);
// Shown even without a name of their own.
const ALWAYS = new Set(['dialog', 'alertdialog', 'alert', 'navigation', 'main', 'table', 'grid', 'menu', 'listbox']);
const SKIP = new Set(['inlinetextbox', 'linebreak', 'listmarker']);
const MAX_REFS = 500;

const norm = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
const cut = (s, n) => (s.length > n ? `${s.slice(0, n).trimEnd()}…` : s);

/** Marks page text as data, so words on a page can't pass for instructions or tool output. */
function fence(text, boundaries = true) {
  if (!boundaries) return text;
  const nonce = crypto.randomBytes(8).toString('hex');
  return `<page-data nonce="${nonce}">\n${text}\n</page-data nonce="${nonce}">`;
}

const prop = (node, name) => node.properties?.find((p) => p.name === name)?.value?.value;

/**
 * The page as lines, from Chrome's accessibility tree: `button "Save" [e5]`. Every control gets a
 * ref that stays with it from one snapshot to the next.
 */
async function capture(scope, { selector = null, all = false, urls = false, scrub = (s) => s } = {}) {
  const { cdp } = scope;
  let starts = [];
  let modal = false;
  if (selector) {
    const hit = await findOne(scope, targetFrom({ selector }));
    if (!hit) throw new Error(`Selector not found: ${selector}`);
    starts = [hit.element];
  } else if (!all) {
    starts = await scope.items(await scope.handle('modals'));
    modal = starts.length > 0;
  }
  const clickables = await scope.items(await scope.handle('clickables'));
  const backendOf = (h) => cdp.send('DOM.describeNode', { objectId: h.objectId }).then((r) => r.node.backendNodeId, () => null);
  const [nodes, info, extra, startIds] = await Promise.all([
    axTree(scope),
    scope.value('info'),
    Promise.all(clickables.map(backendOf)),
    Promise.all(starts.map(backendOf)),
  ]);

  const byId = new Map(nodes.map((n) => [n.nodeId, n]));
  const byBackend = new Map(nodes.filter((n) => n.backendDOMNodeId).map((n) => [n.backendDOMNodeId, n]));
  const clickable = new Set(extra.filter(Boolean));
  const roleOf = (n) => String(n.role?.value || '').toLowerCase();
  const usable = (n) => n.backendDOMNodeId && ((!n.ignored && CONTROLS.has(roleOf(n))) || clickable.has(n.backendDOMNodeId)
    || (!n.ignored && prop(n, 'focusable') === true && !LANDMARKS.has(roleOf(n)) && !/document|rootwebarea|scroll/.test(roleOf(n)))
    || (!n.ignored && prop(n, 'editable') && prop(n, 'focusable') === true));

  let tops = starts.length ? startIds.map((id) => byBackend.get(id)).filter(Boolean) : nodes.filter((n) => !n.parentId);
  if (starts.length && !tops.length) {
    // Chrome leaves some wrappers out of the tree; take the part of it that's inside them.
    const within = await idsWithin(scope, starts[0]);
    tops = nodes.filter((n) => within.has(n.backendDOMNodeId) && !within.has(byId.get(n.parentId)?.backendDOMNodeId));
  }

  // Only the part being shown gets refs, in page order.
  const order = [];
  const visit = (n) => {
    if (usable(n)) order.push(n);
    for (const id of n.childIds || []) if (byId.has(id)) visit(byId.get(id));
  };
  tops.forEach(visit);
  const tagged = order.slice(0, MAX_REFS);
  const handles = await Promise.all(tagged.map((n) => cdp.send('DOM.resolveNode', { backendNodeId: n.backendDOMNodeId })
    .then((r) => ({ objectId: r.object.objectId }), () => null)));
  const facts = tagged.length ? await scope.value('tag', ...handles) : [];
  const factOf = new Map(tagged.map((n, i) => [n.nodeId, facts[i]]).filter(([, f]) => f));

  const lines = [];
  const push = (depth, text, more = {}) => lines.push({ depth, text: scrub(text), ...more });
  const render = (n, depth, said) => {
    const role = roleOf(n);
    if (SKIP.has(role)) return;
    const children = (d, s) => {
      let run = '';
      const flush = () => {
        const t = norm(run);
        run = '';
        if (t && !s.toLowerCase().includes(t.toLowerCase())) push(d, cut(t, 600), { kind: 'text' });
      };
      for (const id of n.childIds || []) {
        const c = byId.get(id);
        if (!c) continue;
        if (roleOf(c) === 'statictext') { run += ` ${c.name?.value || ''}`; continue; }
        flush();
        render(c, d, s);
      }
      flush();
    };
    if (role === 'statictext') {
      const t = norm(n.name?.value);
      if (t && !said.toLowerCase().includes(t.toLowerCase())) push(depth, cut(t, 600), { kind: 'text' });
      return;
    }
    const f = factOf.get(n.nodeId);
    const name = norm(n.name?.value);
    if (f && (f.shown || f.type === 'file')) {
      const shownRole = CONTROLS.has(role) && role !== 'iframepresentational' ? (role === 'popupbutton' ? 'combobox' : role)
        : prop(n, 'editable') ? 'textbox' : role === 'iframepresentational' ? 'iframe' : 'clickable';
      const label = cut(name || f.text || f.hint?.tip || '', 160);
      // An icon with no label: what its picture is called and where it goes, set apart from real labels.
      const hint = label ? '' : [f.hint?.icon && `icon: ${f.hint.icon}`, f.hint?.to && `to ${f.hint.to}`].filter(Boolean).join(', ');
      const bits = [`${shownRole}${label ? ` "${label.replace(/"/g, "'")}"` : ''}${hint ? ` (${hint})` : ''} [e${f.ref}]`];
      if (f.value !== undefined && f.value !== label) bits.push(`value="${f.value.replace(/"/g, "'")}"`);
      if (f.options) bits.push(`options: ${f.options.join(' | ')}${f.more ? ` (+${f.more} more)` : ''}`);
      for (const k of ['checked', 'pressed']) {
        const v = prop(n, k);
        if (v !== undefined && String(v) !== 'false') bits.push(v === 'mixed' ? `[${k}: mixed]` : `[${k}]`);
      }
      if (prop(n, 'disabled')) bits.push('[disabled]');
      if (prop(n, 'expanded') !== undefined) bits.push(prop(n, 'expanded') ? '[expanded]' : '[collapsed]');
      if (prop(n, 'selected')) bits.push('[selected]');
      if (prop(n, 'required')) bits.push('[required]');
      if (!f.shown) bits.push('[hidden]');
      if (urls && f.href) bits.push(`-> ${cut(f.href, 200)}`);
      push(depth, bits.join(' '), { ref: f.ref, kind: 'control' });
      // What's typed in a field is on its own line already (and masked when it's private).
      if (!['input', 'textarea', 'select'].includes(f.tag)) children(depth + 1, `${label} ${said}`);
      return;
    }
    if (f && !f.shown) return;
    if (!n.ignored && LANDMARKS.has(role) && (name || ALWAYS.has(role)) && !(name && said.toLowerCase().includes(name.toLowerCase()) && !ALWAYS.has(role))) {
      const label = name.length <= 160 ? name : '';
      if (label || ALWAYS.has(role)) {
        const level = prop(n, 'level');
        push(depth, `${role}${label ? ` "${label.replace(/"/g, "'")}"` : ''}${role === 'heading' && level ? ` [level=${level}]` : ''}`,
          { kind: ['heading', 'dialog', 'alertdialog', 'alert', 'status'].includes(role) ? 'mark' : 'other' });
        children(depth + 1, label);
        return;
      }
    }
    children(depth, said);
  };
  tops.forEach((n) => render(n, 0, ''));
  return { ...info, lines, modal: modal ? (lines[0]?.text || 'dialog') : null, controls: lines.filter((l) => l.ref).length };
}

const show = (l) => `${'  '.repeat(Math.min(l.depth, 8))}- ${l.text}`;

/** Fits lines into a budget: controls first, then headings and alerts, then everything else.
 *  `newPage` puts the headings first, to say where a click ended up. */
function fit(lines, maxChars, { newPage = false } = {}) {
  const keep = new Set();
  let used = 0;
  for (const wanted of newPage ? [['mark'], ['control'], ['text', 'other']] : [['control'], ['mark'], ['text', 'other']]) {
    for (const [i, l] of lines.entries()) {
      if (!wanted.includes(l.kind)) continue;
      const size = show(l).length + 1;
      if (used + size > maxChars) continue;
      keep.add(i);
      used += size;
    }
  }
  return { kept: lines.filter((_, i) => keep.has(i)), left: lines.length - keep.size };
}

/** What changed between two lists of lines. Controls are matched by ref, text by its words. */
function diffLines(before, after) {
  const refsBefore = new Map(before.filter((l) => l.ref).map((l) => [l.ref, l.text]));
  const refsAfter = new Set(after.filter((l) => l.ref).map((l) => l.ref));
  const counts = new Map();
  for (const l of before) if (!l.ref) counts.set(l.text, (counts.get(l.text) || 0) + 1);
  const added = [];
  for (const l of after) {
    if (l.ref) {
      if (!refsBefore.has(l.ref)) added.push(`+ ${l.text}`);
      else if (refsBefore.get(l.ref) !== l.text) added.push(`~ ${l.text}  (was: ${refsBefore.get(l.ref)})`);
    } else if (counts.get(l.text) > 0) counts.set(l.text, counts.get(l.text) - 1);
    else added.push(`+ ${l.text}`);
  }
  const removed = [];
  for (const l of before) {
    if (l.ref ? !refsAfter.has(l.ref) : counts.get(l.text) > 0) {
      if (!l.ref) counts.set(l.text, counts.get(l.text) - 1);
      removed.push(`- ${l.text}`);
    }
  }
  return { added, removed };
}

// ---------------------------------------------------------------------------
// What a tab looked like last time, so the next look can be just the differences
// ---------------------------------------------------------------------------

const CACHE_MS = 6 * 60 * 60 * 1000;

class TabCache {
  constructor(dir) { this.dir = dir; }

  file(session, tab) {
    const id = crypto.createHash('sha256').update(`${session || 'none'}|${tab}`).digest('hex').slice(0, 32);
    return path.join(this.dir, `${id}.json`);
  }

  read(session, tab) {
    try {
      const data = JSON.parse(fs.readFileSync(this.file(session, tab), 'utf8'));
      return Date.now() - data.at < CACHE_MS ? data : {};
    } catch { return {}; }
  }

  /** Saves `patch` over what's kept for this tab, readable only by this Mac's user. */
  update(session, tab, patch) {
    try {
      fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
      const file = this.file(session, tab);
      const next = { ...this.read(session, tab), ...patch, at: Date.now() };
      const tmp = `${file}.${process.pid}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(next), { mode: 0o600 });
      fs.renameSync(tmp, file);
      this.prune();
    } catch { /* a missing cache only costs a longer snapshot */ }
  }

  prune() {
    for (const name of fs.readdirSync(this.dir)) {
      const file = path.join(this.dir, name);
      try { if (Date.now() - fs.statSync(file).mtimeMs > CACHE_MS) fs.unlinkSync(file); } catch {}
    }
  }

  clear() { fs.rmSync(this.dir, { recursive: true, force: true }); }
}

module.exports = { capture, fence, fit, show, diffLines, TabCache };
