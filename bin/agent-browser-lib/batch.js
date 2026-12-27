'use strict';

/** Commands a batch may run: everything that reads or uses a page, nothing that runs the browser itself. */
const ALLOWED = new Set(['open', 'navigate', 'login', 'snapshot', 'click', 'type', 'fill', 'select', 'check', 'uncheck', 'hover',
  'scroll', 'fill-otp', 'frame', 'press', 'wait', 'eval', 'screenshot', 'upload', 'downloads', 'tabs', 'form', 'query',
  'read-urls', 'notes', 'console', 'errors', 'network']);
// The ones that set something off, so what they changed is worth hearing about.
const EVENTS = new Set(['click', 'press', 'select', 'fill-otp']);
const MAX_STEPS = 50;

/**
 * Splits a step written as a command line. Quotes group words; ones that belong to a locator
 * (`text="Exact"`, `role=button[name="Save all"]`) stay in it.
 */
function splitStep(line) {
  const words = [];
  let word = null;
  let quote = null;
  let keep = false;
  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (quote) {
      if (ch === '\\' && quote === '"' && (line[i + 1] === '"' || line[i + 1] === '\\')) {
        word += (keep ? '\\' : '') + line[i + 1];
        i += 1;
      } else if (ch === quote) { if (keep) word += ch; quote = null; } else word += ch;
      continue;
    }
    if (/\s/.test(ch)) { if (word !== null) words.push(word); word = null; continue; }
    if ((ch === '"' || ch === "'") && (word === null || /[=[(]$/.test(word))) {
      quote = ch;
      keep = word !== null && !/^--[\w-]+=$/.test(word);
      word = (word ?? '') + (keep ? ch : '');
      continue;
    }
    word = (word ?? '') + ch;
  }
  if (quote) throw new Error(`A quote isn't closed in: ${line}`);
  if (word !== null) words.push(word);
  return words;
}

/** Steps from an array (command lines or lists of words), or from text: JSON, or one per line. */
function parseSteps(source) {
  let list = source;
  if (typeof source === 'string') {
    const text = source.trim();
    list = text.startsWith('[') ? JSON.parse(text) : text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
  }
  if (!Array.isArray(list) || !list.length) throw new Error('A batch needs at least one step, like: click text=Save');
  if (list.length > MAX_STEPS) throw new Error(`A batch takes up to ${MAX_STEPS} steps; this has ${list.length}.`);
  // Every step is checked before the first one runs.
  return list.map((step, i) => {
    if (typeof step !== 'string' && !(Array.isArray(step) && step.every((w) => ['string', 'number'].includes(typeof w)))) {
      throw new Error(`Step ${i + 1} should be a command line, like: fill label=Email "a@b.c"`);
    }
    const words = Array.isArray(step) ? step.map(String) : splitStep(step.replace(/^\s*agent-browser\s+/, ''));
    if (!ALLOWED.has(words[0])) throw new Error(`Step ${i + 1}: "${words[0] || ''}" can't be used in a batch.`);
    return words;
  });
}

/** What to call a step in the answer: never what was typed. */
function stepName([cmd, ...rest]) {
  if (cmd === 'type' || cmd === 'fill-otp') return cmd;
  return `${cmd} ${rest.slice(0, cmd === 'select' ? 2 : 1).join(' ')}`.trim().slice(0, 100);
}

/**
 * Runs steps in order and stops at the first that fails, so nothing is submitted half-filled
 * (`keepGoing` carries on). Filling and ticking answer briefly; clicks say what they changed.
 */
async function runBatch(steps, { keepGoing = false, changes = false, extra = [], run }) {
  const out = [];
  let failed = 0;
  let page = {};
  const lastEvent = steps.findLastIndex((s) => EVENTS.has(s[0]) || s.includes('--submit'));
  for (const [i, words] of steps.entries()) {
    const has = (flag) => words.some((w) => w === flag || w.startsWith(`${flag}=`));
    const event = EVENTS.has(words[0]) || has('--submit');
    const argv = [words[0], ...extra.filter((f) => !has(f.split('=')[0])), ...(event || changes ? [] : ['--no-changes=true']), ...words.slice(1)];
    const entry = { step: i + 1, do: stepName(words) };
    try {
      const { tabId, url, title, ...rest } = await run(argv, { brief: !changes && i !== lastEvent }) || {};
      if (url !== undefined && url !== page.url) Object.assign(entry, { url, title });
      if (url !== undefined) page = { tabId, url, title };
      Object.assign(entry, { ok: true }, rest);
      if (entry.changes) { delete entry.changes.url; delete entry.changes.title; }
      out.push(entry);
    } catch (err) {
      failed += 1;
      out.push({ ...entry, ok: false, error: String(err?.message || err), ...err?.details });
      if (!keepGoing) break;
    }
  }
  const left = steps.length - out.length;
  return { ok: failed === 0, ...(failed ? { failed } : {}), ...(left ? { notRun: left } : {}), ...page, steps: out };
}

module.exports = { parseSteps, splitStep, runBatch };
