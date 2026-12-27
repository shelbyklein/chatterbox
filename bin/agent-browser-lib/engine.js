'use strict';

/**
 * The one function agent-browser runs inside a page (sent as source with each call, so nothing is
 * left behind but the `data-ab-ref` numbers). `op` picks what to do; elements travel as handles.
 */
function engine(op, ...args) {
  const norm = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
  const low = (s) => norm(s).toLowerCase();
  const parentOf = (n) => n.assignedSlot || n.parentElement || n.getRootNode?.()?.host || null;
  const inside = (outer, n) => {
    for (let e = n; e; e = parentOf(e)) if (e === outer) return true;
    return false;
  };
  const closest = (n, sel) => {
    for (let e = n; e; e = parentOf(e)) if (e.matches?.(sel)) return e;
    return null;
  };
  // The document (or element) and every open shadow root under it.
  const rootsUnder = (start) => {
    const out = [start];
    for (let i = 0; i < out.length; i += 1) {
      if (out[i].shadowRoot) out.push(out[i].shadowRoot);
      for (const el of out[i].querySelectorAll('*')) if (el.shadowRoot) out.push(el.shadowRoot);
    }
    return [...new Set(out)];
  };
  const all = (start, sel) => rootsUnder(start).flatMap((r) => [...r.querySelectorAll(sel)]);
  const style = (el) => getComputedStyle(el);
  const visible = (el) => {
    const s = style(el);
    if (s.visibility === 'hidden' || s.display === 'none') return false;
    const r = el.getBoundingClientRect();
    return (r.width > 0 && r.height > 0)
      || (s.display === 'contents' && [...el.children].some(visible));
  };
  const tagOf = (el) => el.tagName.toLowerCase();
  const typeOf = (el) => (tagOf(el) === 'input' ? (el.type || 'text').toLowerCase() : '');
  const isField = (el) => ['input', 'textarea', 'select'].includes(tagOf(el));
  const labelText = (el) => {
    const by = norm(el.getAttribute('aria-labelledby'));
    if (by) {
      const t = norm(by.split(' ').map((id) => el.getRootNode().getElementById?.(id)?.textContent || '').join(' '));
      if (t) return t;
    }
    const aria = norm(el.getAttribute('aria-label'));
    if (aria) return aria;
    return norm([...(el.labels || [])].map((l) => l.innerText || l.textContent).join(' '));
  };
  const nameOf = (el) => (labelText(el) || norm(el.placeholder)
    || norm(['button', 'submit', 'reset'].includes(typeOf(el)) ? el.value : '')
    || norm(isField(el) ? '' : el.innerText || el.textContent)
    || norm(el.getAttribute('title') || el.getAttribute('alt') || el.getAttribute('name'))).slice(0, 80);
  // Passwords, one-time codes and card details: their values never leave the page.
  const sensitive = (el) => {
    if (typeOf(el) === 'password') return true;
    if (!isField(el)) return false;
    if (tagOf(el) === 'input' && el.maxLength === 1) return true; // one box of a code
    const auto = low(el.getAttribute('autocomplete'));
    if (/one-time-code|current-password|new-password|\bcc-/.test(auto)) return true;
    const hints = [el.name, el.id, el.getAttribute('aria-label'), el.placeholder, labelText(el)].join(' ');
    return /passw(or)?d|passcode|\botp\b|one.?time.?(code|pass)|verification.?code|security.?code|\bcv[vc]2?\b|card.?(number|no\b)|\bcc.?(num|number)\b|\bssn\b/i.test(hints);
  };
  const INTERACTIVE = 'a[href],button,input,select,textarea,summary,label,[onclick],[contenteditable=""],[contenteditable="true"],[role="button"],[role="link"],[role="tab"],[role="checkbox"],[role="radio"],[role="switch"],[role="menuitem"],[role="menuitemcheckbox"],[role="menuitemradio"],[role="option"],[role="treeitem"],[role="combobox"],[role="textbox"]';

  // Refs stay with their element between snapshots; a copy the page made of a tagged element
  // gets a number of its own.
  const tag = (els) => {
    const owner = new Map();
    let max = 0;
    for (const el of all(document, '[data-ab-ref]')) {
      const n = el.getAttribute('data-ab-ref');
      if (!owner.has(n)) owner.set(n, el);
      max = Math.max(max, Number(n) || 0);
    }
    return els.map((el) => {
      const had = el.getAttribute('data-ab-ref');
      if (had !== null && owner.get(had) === el) return Number(had);
      max += 1;
      el.setAttribute('data-ab-ref', String(max));
      owner.set(String(max), el);
      return max;
    });
  };
  const describe = (el) => {
    const role = el.getAttribute('role') || ({ a: 'link', summary: 'button', select: 'combobox' })[tagOf(el)] || tagOf(el);
    const name = nameOf(el);
    return `${role}${name ? ` "${name}"` : ''}`;
  };
  // Better matches first: the whole text, then part of it.
  const rank = (els, textOf, seg) => {
    if (seg.exact) return els.filter((el) => textOf(el) === norm(seg.value));
    const needle = low(seg.value);
    const whole = els.filter((el) => low(textOf(el)) === needle);
    return whole.length ? whole : els.filter((el) => low(textOf(el)).includes(needle));
  };
  const byText = (start, seg) => {
    const needle = seg.exact ? norm(seg.value) : low(seg.value);
    const read = (el) => {
      const t = ['button', 'submit', 'reset'].includes(typeOf(el)) ? el.value : el.textContent;
      return seg.exact ? norm(t) : low(t);
    };
    const skip = new Set(['script', 'style', 'noscript', 'template', 'head', 'title']);
    const hits = [];
    const walk = (el) => {
      if (skip.has(tagOf(el)) || !read(el).includes(needle)) return false;
      let deeper = false;
      for (const c of el.children) deeper = walk(c) || deeper;
      if (!deeper && (!seg.exact || read(el) === needle)) hits.push(el);
      return deeper || hits[hits.length - 1] === el;
    };
    for (const root of rootsUnder(start)) for (const c of root === document ? [document.body] : root.children) if (c) walk(c);
    if (!(start instanceof Document) && !hits.length && read(start).includes(needle)) hits.push(start);
    const whole = hits.filter((el) => read(el) === needle);
    const good = whole.length ? whole : hits;
    const usable = (el) => Boolean(closest(el, INTERACTIVE));
    return [...good.filter(usable), ...good.filter((el) => !usable(el))];
  };

  const setNative = (el, value) => {
    const proto = { textarea: HTMLTextAreaElement, select: HTMLSelectElement }[tagOf(el)] || HTMLInputElement;
    const setter = Object.getOwnPropertyDescriptor(proto.prototype, 'value')?.set;
    if (setter) setter.call(el, value); else el.value = value;
  };
  const fire = (el, ...types) => types.forEach((t) => el.dispatchEvent(new Event(t, { bubbles: true, composed: true })));
  const press = (el) => {
    const r = el.getBoundingClientRect();
    const at = { bubbles: true, composed: true, cancelable: true, button: 0, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
    el.dispatchEvent(new PointerEvent('pointerdown', { ...at, pointerId: 1, isPrimary: true }));
    el.dispatchEvent(new MouseEvent('mousedown', at));
    el.dispatchEvent(new PointerEvent('pointerup', { ...at, pointerId: 1, isPrimary: true }));
    el.dispatchEvent(new MouseEvent('mouseup', at));
    el.click();
  };
  const deepPoint = (x, y) => {
    let hit = document.elementFromPoint(x, y);
    while (hit?.shadowRoot) {
      const next = hit.shadowRoot.elementFromPoint(x, y);
      if (!next || next === hit) break;
      hit = next;
    }
    return hit;
  };
  // What sits on top of el, or null when some part of it can be clicked.
  const coverOf = (el) => {
    const box = [...el.getClientRects()].find((r) => r.width > 0 && r.height > 0);
    if (!box) return null;
    const mine = closest(el, 'label');
    const points = [[0.5, 0.5], [0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]]
      .map(([x, y]) => [box.left + box.width * x, box.top + box.height * y])
      .filter(([x, y]) => x >= 0 && y >= 0 && x < innerWidth && y < innerHeight);
    if (!points.length) return { clipped: true };
    let blocker = null;
    for (const [x, y] of points) {
      const hit = deepPoint(x, y);
      if (!hit) continue;
      if (inside(el, hit) || (mine && inside(mine, hit)) || [...(el.labels || [])].some((l) => inside(l, hit))) return null;
      if (inside(hit, el)) {
        if (style(el).pointerEvents === 'none' || hit === document.documentElement || hit === document.body) {
          // Nothing is over it; the click goes to an ancestor.
          if (style(el).pointerEvents === 'none') return null;
          blocker = blocker || { clipped: true };
          continue;
        }
        blocker = blocker || { clipped: true, by: hit };
        continue;
      }
      if (!blocker || blocker.clipped) blocker = { by: hit };
    }
    return blocker;
  };
  const DIALOG = 'dialog,[role="dialog"],[role="alertdialog"],[aria-modal="true"]';
  const coverName = (hit) => {
    let el = closest(hit, DIALOG);
    if (!el) {
      // A backdrop usually belongs to the dialog that's open with it.
      el = closest(hit, INTERACTIVE + ',header,nav,footer,[role],[aria-label],[id]') || hit;
      if (!isField(el) && ['fixed', 'absolute'].includes(style(hit).position)) {
        const open = all(document, DIALOG).filter(visible).pop();
        if (open) el = open;
      }
    }
    const dialog = el.matches(DIALOG);
    const heading = dialog ? norm(el.querySelector('h1,h2,h3,[role="heading"]')?.innerText) : '';
    const role = el.getAttribute('role') || ({ a: 'link', header: 'header', nav: 'navigation', dialog: 'dialog' })[tagOf(el)] || (dialog ? 'dialog' : tagOf(el));
    const name = (labelText(el) || heading || norm(el.innerText) || norm(el.id)).slice(0, 60);
    return { role, name, ref: tag([el])[0] };
  };
  const isOn = (el) => (typeOf(el) === 'checkbox' || typeOf(el) === 'radio'
    ? el.checked : (el.getAttribute('aria-checked') ?? el.getAttribute('aria-pressed') ?? el.getAttribute('aria-selected')) === 'true');
  const isDisabled = (el) => el.matches(':disabled') || Boolean(closest(el, '[aria-disabled="true"]'));

  switch (op) {
    case 'query': { // (elements to look in or null, segment) -> elements
      const [from, seg] = args;
      const starts = from || [document];
      let found;
      if (seg.kind === 'nth') found = [starts.at(seg.value)].filter(Boolean);
      else if (seg.kind === 'ref') found = all(document, `[data-ab-ref="${Number(seg.value)}"]`).slice(0, 1);
      else {
        found = starts.flatMap((start) => {
          if (seg.kind === 'css') return all(start, seg.value);
          if (seg.kind === 'text') {
            const hits = byText(start, seg);
            // An icon button's words are only in its label.
            return hits.length ? hits : rank(all(start, INTERACTIVE), nameOf, seg);
          }
          if (seg.kind === 'placeholder') return rank(all(start, '[placeholder]'), (el) => norm(el.placeholder), seg);
          if (seg.kind === 'label') {
            return rank(all(start, 'input:not([type="hidden"]),select,textarea,button,[contenteditable="true"],[role]')
              .filter((el) => labelText(el)), labelText, seg);
          }
          return [];
        });
      }
      return [...new Set(found)];
    }
    case 'collect': return args.filter(Boolean);
    case 'pick': { // (elements) -> the first visible one, or the first
      return args[0].find(visible) || args[0][0] || null;
    }
    case 'count': return { total: args[0].length, visible: args[0].filter(visible).length };
    case 'probe': { // (element, {hidden, cover}) -> is it ready to be used?
      const [el, want] = args;
      if (!el.isConnected) return { gone: true };
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
      const r = el.getBoundingClientRect();
      const out = { disabled: isDisabled(el), shown: visible(el), rect: [r.left, r.top, r.width, r.height].map(Math.round), what: describe(el) };
      if (want?.cover && out.shown) {
        const c = coverOf(el);
        if (c) out.covered = c.by && !c.clipped ? coverName(c.by) : { clipped: true };
      }
      return out;
    }
    case 'click': {
      const [el] = args;
      const r = el.getBoundingClientRect();
      const out = {
        found: true,
        tag: tagOf(el),
        text: norm(isField(el) && !['button', 'submit', 'reset'].includes(typeOf(el)) ? nameOf(el) : el.innerText || el.value || el.getAttribute('aria-label')).slice(0, 80),
        x: Math.round(r.left + r.width / 2),
        y: Math.round(r.top + r.height / 2),
      };
      el.focus?.();
      el.click();
      return out;
    }
    case 'fill': { // (element, text, clear)
      let [el, value, clear] = args;
      if (tagOf(el) === 'label' && el.control) el = el.control;
      if (!isField(el) && !el.isContentEditable) {
        // A wrapper stands for its field only when there's no doubt which one.
        const fields = el.querySelectorAll('input:not([type="hidden"]),textarea,[contenteditable="true"]');
        if (fields.length === 1) [el] = fields;
      }
      const t = tagOf(el);
      el.focus();
      if (t === 'input' || t === 'textarea') {
        setNative(el, clear ? value : (el.value || '') + value);
        fire(el, 'input', 'change');
      } else if (el.isContentEditable) {
        el.textContent = clear ? value : (el.textContent || '') + value;
        fire(el, 'input');
      } else return { editable: false, tag: t };
      return { editable: true, tag: t, type: (el.type || '').toLowerCase() };
    }
    case 'select': { // (element, values) native <select>; {custom:true} for anything else
      const [el, values] = args;
      if (tagOf(el) !== 'select') return { custom: true, expanded: el.getAttribute('aria-expanded') === 'true' };
      const opts = [...el.options];
      const chosen = [];
      for (const v of values) {
        const o = opts.find((x) => x.value === v) || opts.find((x) => norm(x.label) === norm(v))
          || opts.find((x) => low(x.label) === low(v)) || opts.find((x) => low(x.label).includes(low(v)));
        if (!o) return { missing: v, options: opts.map((x) => norm(x.label)).slice(0, 40) };
        if (o.disabled) return { disabled: norm(o.label) };
        chosen.push(o);
      }
      if (el.multiple) opts.forEach((o) => { o.selected = chosen.includes(o); });
      else setNative(el, chosen[0].value), (el.selectedIndex = opts.indexOf(chosen[0]));
      fire(el, 'input', 'change');
      return { selected: chosen.map((o) => norm(o.label)) };
    }
    case 'focus': args[0].focus?.(); return true;
    case 'press': press(args[0]); return true;
    case 'option': { // (text) -> the open list's matching option
      const list = all(document, '[role="option"],[role="menuitem"],[role="menuitemradio"],[role="treeitem"]').filter(visible);
      return rank(list, (el) => norm(el.innerText || el.getAttribute('aria-label')), { value: args[0] })[0] || null;
    }
    case 'options': return all(document, '[role="option"],[role="menuitem"],[role="menuitemradio"],[role="treeitem"]').filter(visible)
      .map((el) => norm(el.innerText || el.getAttribute('aria-label'))).slice(0, 40);
    case 'check': { // (element, wanted) -> state after
      let [el, want] = args;
      const control = '[role="checkbox"],[role="radio"],[role="switch"],[aria-pressed],input[type="checkbox"],input[type="radio"]';
      if (tagOf(el) === 'label' && el.control) el = el.control;
      if (!el.matches(control)) el = closest(el, control) || el.querySelector(control) || el;
      if (!el.matches(control)) return { notCheckable: describe(el) };
      const was = isOn(el);
      if (was !== want) {
        el.focus?.();
        el.click();
      }
      return { was, name: nameOf(el), ref: tag([el])[0] };
    }
    case 'isOn': { const [el] = all(document, `[data-ab-ref="${args[0]}"]`); return el ? isOn(el) : null; }
    case 'otp': { // (code, element or null)
      const [code, given] = args;
      const usable = (el) => visible(el) && !el.disabled && !el.readOnly;
      const single = (el) => el.maxLength === 1 && usable(el);
      const inputs = all(document, 'input:not([type="hidden"])').filter(usable);
      const from = given ? (isField(given) ? given : given.querySelector('input')) : null;
      let boxes = [];
      const anchor = from || inputs.find(single);
      if (anchor && single(anchor)) {
        for (let scope = parentOf(anchor); scope && boxes.length < code.length; scope = parentOf(scope)) {
          boxes = [...scope.querySelectorAll('input')].filter(single);
        }
      }
      if (boxes.length >= code.length) {
        [...code].forEach((ch, i) => {
          boxes[i].focus();
          setNative(boxes[i], ch);
          fire(boxes[i], 'input', 'change');
        });
        return { filled: code.length, boxes: boxes.length };
      }
      const one = from || inputs.find((el) => low(el.getAttribute('autocomplete')) === 'one-time-code')
        || inputs.find((el) => typeOf(el) !== 'password' && el.maxLength !== 1 && sensitive(el));
      if (!one || (one.maxLength > 0 && one.maxLength < code.length)) return null;
      one.focus();
      setNative(one, code);
      fire(one, 'input', 'change');
      return { filled: code.length, boxes: 1 };
    }
    case 'scroll': { // (direction, pixels or null, element or null)
      const [dir, px, el] = args;
      if (el && !dir) { el.scrollIntoView({ block: 'center', behavior: 'instant' }); return { y: Math.round(scrollY) }; }
      const canScroll = (e) => e && e.scrollHeight > e.clientHeight + 4 && /auto|scroll/.test(style(e).overflowY);
      let box = el || deepPoint(innerWidth / 2, innerHeight / 2);
      while (box && !canScroll(box)) box = parentOf(box);
      box = box || document.scrollingElement;
      const page = box.clientHeight || innerHeight;
      const by = px || Math.round(page * 0.85);
      const top = { up: box.scrollTop - by, down: box.scrollTop + by, top: 0, bottom: box.scrollHeight }[dir];
      box.scrollTo({ top, behavior: 'instant' });
      return { y: Math.round(box.scrollTop), max: Math.max(0, Math.round(box.scrollHeight - box.clientHeight)) };
    }
    case 'modals': { // -> what an open modal limits the page to, or []
      const open = all(document, DIALOG).filter(visible);
      const mid = deepPoint(innerWidth / 2, innerHeight / 2);
      const top = open.filter((el) => el.matches('dialog:modal') || el.getAttribute('aria-modal') === 'true' || (mid && inside(el, mid)));
      if (!top.length) return [];
      const front = top.filter((el) => mid && inside(el, mid)).pop() || top[top.length - 1];
      // Menus and lists a dialog opens are often drawn outside it.
      const lists = all(document, '[role="listbox"],[role="menu"]').filter((el) => visible(el) && !inside(front, el) && ['fixed', 'absolute'].includes(style(el).position));
      return [front, ...lists];
    }
    case 'clickables': { // things that act like buttons but don't say so
      const out = [];
      for (const root of rootsUnder(document)) {
        for (const el of root.querySelectorAll('div,span,li,td,tr,p,img,svg,i,section,article,h1,h2,h3,h4')) {
          if (out.length >= 80) return out;
          if (closest(el, INTERACTIVE) && !el.hasAttribute('onclick')) continue;
          if (!el.hasAttribute('onclick')) {
            if (style(el).cursor !== 'pointer') continue;
            const up = parentOf(el);
            if (up && style(up).cursor === 'pointer') continue;
          }
          if (visible(el)) out.push(el);
        }
      }
      return out;
    }
    case 'tag': { // (…elements or null) -> facts for the snapshot
      const els = args.map((el) => (el?.nodeType === 1 ? el : null));
      const refs = tag(els.filter(Boolean));
      return els.map((el) => {
        if (!el) return null;
        const t = tagOf(el);
        const secret = sensitive(el);
        const type = typeOf(el);
        const out = { ref: refs.shift(), tag: t, shown: visible(el) };
        if (type) out.type = type;
        if (secret) out.secret = true;
        if (isField(el) && !['checkbox', 'radio', 'button', 'submit', 'reset', 'file', 'image'].includes(type)) {
          const v = t === 'select' ? norm(el.selectedOptions[0]?.label) : String(el.value || '');
          out.value = secret ? (v ? '[redacted]' : '') : norm(v).slice(0, 80);
        }
        if (t === 'select') out.options = [...el.options].slice(0, 12).map((o) => norm(o.label).slice(0, 40)), (out.more = Math.max(0, el.options.length - 12));
        if (t === 'a') out.href = el.getAttribute('href') || '';
        out.text = norm(isField(el) ? '' : el.innerText).slice(0, 80);
        return out;
      });
    }
    case 'legacy': { // the original snapshot: text plus up to 120 elements
      const [root, limit] = args;
      const seen = [];
      for (const el of root.querySelectorAll('a[href], button, input, textarea, select, [role="button"], [role="link"], [role="textbox"], [role="tab"], [contenteditable="true"]')) {
        if (!visible(el) || Number(style(el).opacity) === 0) continue;
        seen.push(el);
        if (seen.length >= 120) break;
      }
      const refs = tag(seen);
      const elements = seen.map((el, i) => {
        const t = tagOf(el);
        const type = typeOf(el) || null;
        const parentLabel = el.closest('label');
        const label = el.getAttribute('aria-label') || el.placeholder
          || (el.id && document.querySelector('label[for="' + CSS.escape(el.id) + '"]')?.innerText)
          || parentLabel?.innerText
          || el.innerText || (sensitive(el) ? '' : el.value) || el.title || el.name || '';
        const item = { ref: refs[i], tag: t, ...(type ? { type } : {}), label: norm(label).slice(0, 80) };
        if (t === 'a' && el.getAttribute('href')) item.href = el.getAttribute('href');
        if (el.name) item.name = el.name;
        if (el.id) item.id = el.id;
        if (isField(el)) item.value = sensitive(el) ? (el.value ? '[redacted]' : '') : String(el.value || '').slice(0, 80);
        return item;
      });
      const text = (root.innerText || '').replace(/\n{3,}/g, '\n\n').trim();
      return { url: location.href, title: document.title, text: text.slice(0, limit), truncated: text.length > limit, elements };
    }
    case 'info': return { url: location.href, title: document.title };
    case 'bodyHas': return low(document.body?.innerText).includes(low(args[0]));
    case 'quiet': { // resolves once the page has stopped changing for a moment
      const [still, limit] = args;
      return new Promise((resolve) => {
        let timer;
        const done = (settled) => { watch.disconnect(); clearTimeout(timer); clearTimeout(cap); resolve(settled); };
        const again = () => { clearTimeout(timer); timer = setTimeout(() => done(true), still); };
        const watch = new MutationObserver(again);
        const cap = setTimeout(() => done(false), limit);
        watch.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
        again();
      });
    }
    default: throw new Error(`Unknown page step ${op}`);
  }
}

module.exports = { ENGINE: engine.toString() };
