'use strict';

/**
 * Locators, one syntax for every command that takes an element:
 *   @e12 (or e12, 12)   a ref from a snapshot
 *   role=button[name="Save"]   text=Approve   text="Exact"   label=Email   placeholder=Search
 *   #css .selectors
 *   main >> role=row >> nth=2 >> text=Edit   (each part looks inside the one before; nth counts from 0)
 */

const KINDS = ['role', 'text', 'label', 'placeholder', 'css', 'nth'];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** Splits on `>>`, but not inside quotes or [brackets]. */
function splitChain(source) {
  const parts = [''];
  let quote = null;
  let depth = 0;
  for (let i = 0; i < source.length; i += 1) {
    const ch = source[i];
    if (quote) {
      if (ch === '\\') { parts[parts.length - 1] += ch + (source[i + 1] ?? ''); i += 1; continue; }
      if (ch === quote) quote = null;
    } else if ((ch === '"' || ch === "'") && (depth > 0 || /[=(]\s*$/.test(parts[parts.length - 1]))) quote = ch;
    else if (ch === '[') depth += 1;
    else if (ch === ']') depth = Math.max(0, depth - 1);
    else if (depth === 0 && ch === '>' && source[i + 1] === '>') { parts.push(''); i += 1; continue; }
    parts[parts.length - 1] += ch;
  }
  return parts.map((p) => p.trim());
}

function unquote(raw) {
  const m = /^(["'])([\s\S]*)\1$/.exec(raw.trim());
  return m ? { value: m[2].replace(/\\(["'\\])/g, '$1'), exact: true } : { value: raw.trim() };
}

function parsePart(part) {
  if (!part) throw new Error('Empty part in locator.');
  if (/^@?e\d+$/i.test(part) || /^@\d+$/.test(part)) return { kind: 'ref', value: Number(part.replace(/\D/g, '')) };
  const m = /^([a-z]+)=([\s\S]*)$/.exec(part);
  if (!m || !KINDS.includes(m[1])) return { kind: 'css', value: part };
  const [, kind, rest] = m;
  if (!rest.trim()) throw new Error(`"${kind}=" needs a value.`);
  if (kind === 'css') return { kind, value: rest };
  if (kind === 'nth') {
    if (!/^-?\d+$/.test(rest.trim())) throw new Error('nth= takes a whole number (0 is the first).');
    return { kind, value: Number(rest) };
  }
  if (kind === 'role') {
    const r = /^\s*([a-z]+)\s*(?:\[\s*name\s*=\s*([\s\S]*?)\s*(?:\si)?\])?\s*$/i.exec(rest);
    if (!r) throw new Error(`Can't read "${part}". Try role=button[name="Save"].`);
    return { kind, value: r[1].toLowerCase(), ...(r[2] !== undefined ? { name: unquote(r[2]).value } : {}) };
  }
  return { kind, ...unquote(rest) };
}

function parseLocator(source) {
  const text = String(source ?? '').trim();
  if (!text) throw new Error('An element is required: a ref (@e12), role=, text=, label=, placeholder= or a CSS selector.');
  return splitChain(text).map(parsePart);
}

/** `--ref 12`, `--ref e12` and `--ref @e12` all name the same element. */
function refNumber(ref) {
  if (ref === null || ref === undefined || ref === '') return null;
  const m = /^@?e?(\d+)$/i.exec(String(ref).trim());
  if (!m) throw new Error(`"${ref}" isn't a ref. Use a number from the snapshot, like 12 or @e12.`);
  return Number(m[1]);
}

/** One locator from whichever of the ways a command was given. */
function targetFrom({ locator, ref, selector, text }) {
  const n = refNumber(ref);
  if (n !== null) return { parts: [{ kind: 'ref', value: n }], label: `ref=${n}` };
  if (locator) return { parts: parseLocator(locator), label: String(locator) };
  if (selector) return { parts: parseLocator(selector), label: String(selector) };
  if (text) return { parts: [{ kind: 'text', value: String(text) }], label: String(text) };
  return null;
}

const clean = (s) => String(s ?? '').replace(/\s+/g, ' ').trim().toLowerCase();

/** Chrome's node numbers for an element and everything in it, shadow roots included. */
async function idsWithin(scope, element) {
  const { node } = await scope.cdp.send('DOM.describeNode', { objectId: element.objectId, depth: -1, pierce: true });
  const ids = new Set();
  const walk = (n) => {
    ids.add(n.backendNodeId);
    for (const c of [...(n.children || []), ...(n.shadowRoots || [])]) walk(c);
  };
  walk(node);
  return ids;
}

// The whole tree, because Chrome's own search for a role never answers in a tab that's not in front.
const axTree = async (scope) => {
  await scope.document();
  return (await scope.cdp.send('Accessibility.getFullAXTree', scope.frameId ? { frameId: scope.frameId } : {})).nodes;
};

// Roles come from Chrome's accessibility tree, the same place snapshots get them.
async function byRole(scope, list, part) {
  const want = new Set(part.value === 'img' ? ['image', 'img'] : [part.value]);
  const starts = list ? (await scope.items(list)).slice(0, 25) : null;
  const [nodes, areas] = await Promise.all([axTree(scope), starts && Promise.all(starts.map((el) => idsWithin(scope, el)))]);
  const hits = nodes.filter((n) => !n.ignored && n.backendDOMNodeId && want.has(String(n.role?.value).toLowerCase())
    && (!areas || areas.some((ids) => ids.has(n.backendDOMNodeId))));
  let good = hits;
  if (part.name !== undefined) {
    const needle = clean(part.name);
    good = hits.filter((n) => clean(n.name?.value) === needle);
    if (!good.length) good = hits.filter((n) => clean(n.name?.value).includes(needle));
  }
  const ids = [...new Set(good.map((n) => n.backendDOMNodeId))].slice(0, 200);
  const found = await Promise.all(ids.map((backendNodeId) => scope.cdp.send('DOM.resolveNode', { backendNodeId })
    .then((r) => ({ objectId: r.object.objectId }), () => null)));
  return scope.handle('collect', ...found.filter(Boolean));
}

/** Every element the locator matches, as a list handle. */
async function findAll(scope, target) {
  let list = null;
  for (const part of target.parts) {
    list = part.kind === 'role' ? await byRole(scope, list, part) : await scope.handle('query', list, part);
  }
  return list;
}

/** The element to use: the first visible match (or the first). */
async function findOne(scope, target) {
  const list = await findAll(scope, target);
  const element = await scope.handle('pick', list);
  if (!element) return null;
  const { visible } = await scope.value('count', list);
  return { element, matches: visible };
}

function notReady(message, details) {
  return Object.assign(new Error(message), { details });
}

/**
 * Finds the element and waits (up to 1.5 s) for it to be usable: there, enabled, still, and for a
 * click not under something else. Says exactly what's in the way when it isn't.
 */
async function ready(scope, target, { verb = 'click', cover = false, force = false, waitMs = 1500 } = {}) {
  const deadline = Date.now() + waitMs;
  let last = null;
  for (;;) {
    const hit = await findOne(scope, target);
    let problem;
    if (!hit) problem = notReady(`Element not found for ${verb} (${target.label}).`);
    else {
      const state = await scope.value('probe', hit.element, { cover: cover && !force });
      const still = !state.shown || !last || String(last) === String(state.rect);
      last = state.rect;
      if (state.gone) problem = notReady(`Element went away before ${verb} (${target.label}).`);
      else if (force) return { ...hit, what: state.what };
      else if (state.disabled) problem = notReady(`${state.what} is disabled, so it can't be used yet.`, { disabled: true });
      else if (state.covered?.clipped) problem = notReady(`${state.what} is scrolled or clipped out of view, so a click wouldn't reach it. Scroll its container, or pass force to click anyway.`, { covered_by: { clipped: true } });
      else if (state.covered) {
        const c = state.covered;
        problem = notReady(`${state.what} is covered by ${c.role}${c.name ? ` "${c.name}"` : ''} (@e${c.ref}). Deal with that first, or pass force to click anyway.`,
          { covered_by: { role: c.role, name: c.name, ref: `e${c.ref}` } });
      } else if (!still) problem = notReady(`${state.what} is still moving.`);
      else return { ...hit, what: state.what };
    }
    if (Date.now() >= deadline) {
      // Something that never stops moving (a carousel) can still be used.
      if (/still moving\.$/.test(problem.message)) return hit;
      throw problem;
    }
    await sleep(100);
  }
}

module.exports = { axTree, idsWithin, parseLocator, targetFrom, refNumber, findAll, findOne, ready };
