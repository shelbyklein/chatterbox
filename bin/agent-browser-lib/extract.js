'use strict';

/** `name=h2,price=.price,url=a@href` -> [[key, selector, attribute]…]; `.` alone is the row itself. */
function parseFields(source) {
  if (!source) return null;
  return String(source).split(/,(?=\s*[\w -]+=)/).map((part) => {
    const at = part.indexOf('=');
    const key = part.slice(0, at).trim();
    const spec = part.slice(at + 1).trim();
    if (at < 1 || !key || !spec) throw new Error(`Can't read the field "${part.trim()}". Try name=h2 or url=a@href.`);
    const m = /^(.*?)@([\w-]+)$/.exec(spec);
    return m ? [key, m[1].trim(), m[2]] : [key, spec, null];
  });
}

/** Splits pages into ones the open site can fetch itself and ones that need a tab. */
function sortUrls(urls, here) {
  const list = [...new Set(urls.map((raw) => {
    let u;
    try { u = new URL(raw, /^https?:/.test(here) ? here : undefined); } catch { throw new Error(`"${raw}" isn't a web address.`); }
    if (!/^https?:$/.test(u.protocol)) throw new Error(`Only web pages can be read, not ${u.protocol}`);
    return u.href;
  }))];
  const origin = /^https?:/.test(here) ? new URL(here).origin : null;
  return { list, same: list.filter((u) => new URL(u).origin === origin) };
}

/** Runs `job` over `items`, a few at a time, keeping their order. */
async function inParallel(items, width, job) {
  const out = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(width, items.length) }, async () => {
    while (next < items.length) { const i = next; next += 1; out[i] = await job(items[i]); }
  }));
  return out;
}

module.exports = { parseFields, sortUrls, inParallel };
