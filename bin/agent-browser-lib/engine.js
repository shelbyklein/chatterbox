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
  // What an icon-only control seems to be: a tooltip on it or its picture, else words from the
  // icon's own name (`#icons-search`, `bell.svg`, `fa-trash`) and where a link goes.
  const NOT_WORDS = /^(icons?|ico|ic|svg|png|gif|jpe?g|webp|imgs?|images?|glyphs?|glyphicons?|octicons?|fa|fas|far|fal|fab|fad|bi|mdi|ti|ri|ph|lucide|feather|material|symbols?|outlined?|round(ed)?|solid|regular|light|duotone|filled?|sprites?|btns?|buttons?|links?|wrapper|container|inner|svgr?epo|com|xs|sm|md|lg|xl|fw|spin|small|medium|large|default|react|aria|radix|ember|mui|root|\d+x?|\d+px)$/;
  const iconWords = (s) => {
    const out = [];
    for (const part of String(s ?? '').split(/[^A-Za-z0-9]+/)) {
      if ((/\d/.test(part) && part.length >= 5) || /^[0-9a-f]{8,}$/i.test(part)) continue; // a build's fingerprint
      const bits = part.replace(/([a-z\d])([A-Z])/g, '$1 $2').split(' ');
      if (bits.length > 2 && part.length / bits.length < 3) continue;
      out.push(...bits.map((b) => b.toLowerCase()).filter((b) => b.length > 1 && !NOT_WORDS.test(b)));
    }
    return [...new Set(out)].slice(0, 5).join(' ').slice(0, 40);
  };
  const ICON_CLASS = /(^|[-_])(icons?|ico|fa|bi|mdi|ti|ri|ph|lucide|feather|glyphicon|octicon)([-_]|$)|[a-z]Icon|^Icon[A-Z]/;
  const ACTS = /(^|[-_])(close|dismiss|menu|hamburger|search|next|prev|previous|play|pause|delete|remove|edit|share|settings|more|expand|collapse|back|forward)([-_]|$)/i;
  const hintOf = (el) => {
    if (isField(el) && typeOf(el) !== 'image') return {};
    const under = [...el.querySelectorAll('*')].slice(0, 60);
    const inner = under.some((c) => c.matches(INTERACTIVE)) ? [] : under.filter((c) => visible(c.ownerSVGElement || c) && style(c).display !== 'none'); // controls inside speak for themselves
    const parts = [el, ...inner];
    const TIPS = ['title', 'aria-label', 'alt', 'data-tooltip', 'data-tip', 'data-title', 'data-original-title', 'data-bs-original-title', 'data-tippy-content', 'data-tooltip-content'];
    for (const n of parts) {
      const tip = TIPS.map((a) => norm(n.getAttribute(a))).find((t) => t && !/^[#.]/.test(t));
      if (tip) return { tip: tip.slice(0, 80) };
      const title = tagOf(n) === 'svg' && norm(n.querySelector('title')?.textContent);
      if (title) return { tip: title.slice(0, 80) };
    }
    const classes = (n, like) => [...n.classList].filter((c) => like.test(c)).join(' ');
    const picture = (n) => {
      const t = tagOf(n);
      const ref = t === 'use' ? n.getAttribute('href') || n.getAttribute('xlink:href') : '';
      const src = ['img', 'input'].includes(t) ? n.getAttribute('src') || '' : '';
      return [ref.split('#')[1], ...['data-icon', 'data-lucide', 'data-feather'].map((a) => n.getAttribute(a)),
        /^(data|blob):/.test(src) ? '' : src.split(/[?#]/)[0].split('/').pop(),
        ['svg', 'img', 'i'].includes(t) ? n.id : '', classes(n, ICON_CLASS)];
    };
    let icon = '';
    for (const n of [...inner, el]) {
      icon = picture(n).map(iconWords).find(Boolean) || '';
      if (icon) break;
    }
    icon = icon || iconWords(classes(el, ACTS)) || iconWords(el.id);
    const out = icon ? { icon } : {};
    const href = tagOf(el) === 'a' ? el.getAttribute('href') || '' : '';
    if (href && !/^(#|javascript:)/i.test(href)) {
      try {
        const u = new URL(href, document.baseURI);
        const to = !/^https?:$/.test(u.protocol) ? u.protocol.slice(0, -1)
          : u.origin !== location.origin ? u.host + u.pathname
            : u.pathname === location.pathname && u.search ? u.search : u.pathname;
        out.to = to.replace(/[\s"'()[\]<>]+/g, ' ').slice(0, 48);
      } catch { /* not an address */ }
    }
    return out;
  };
  const nameOf = (el) => (labelText(el) || norm(el.placeholder)
    || norm(['button', 'submit', 'reset'].includes(typeOf(el)) ? el.value : '')
    || norm(isField(el) ? '' : el.innerText || el.textContent)
    || norm(el.getAttribute('title') || el.getAttribute('alt') || el.getAttribute('name'))
    || (({ tip, icon }) => tip || icon || '')(hintOf(el))).slice(0, 80);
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

  // What an open modal limits the page to: the dialog, and any menus drawn outside it. Or [].
  const openModals = () => {
    const open = all(document, DIALOG).filter(visible);
    const mid = deepPoint(innerWidth / 2, innerHeight / 2);
    const top = open.filter((el) => el.matches('dialog:modal') || el.getAttribute('aria-modal') === 'true' || (mid && inside(el, mid)));
    if (!top.length) return [];
    const front = top.filter((el) => mid && inside(el, mid)).pop() || top[top.length - 1];
    const lists = all(document, '[role="listbox"],[role="menu"]').filter((el) => visible(el) && !inside(front, el) && ['fixed', 'absolute'].includes(style(el).position));
    return [front, ...lists];
  };

  // Readable text of a document (`live`: it's laid out, so what's hidden is left out): headings, lists and table rows keep their lines.
  const BLOCK = /^(address|article|blockquote|dd|details|dialog|div|dl|dt|fieldset|figcaption|figure|footer|form|h[1-6]|header|hr|li|main|ol|p|pre|section|summary|table|tr|ul)$/;
  const TIGHT = /^(li|tr|dt|dd|div|summary|figcaption)$/; // one line each, no gap between
  const readable = (root, live) => {
    const skip = new Set(['script', 'style', 'noscript', 'template', 'svg', 'nav', 'footer', 'aside', 'iframe', 'select', 'head']);
    let out = '';
    const checks = live && style(root).visibility === 'visible'; // asked for by name, a hidden part is read anyway
    const walk = (n) => {
      if (n.nodeType === 3 && checks && n.parentElement && style(n.parentElement).visibility !== 'visible') return;
      if (n.nodeType === 3) { out += n.data.replace(/\s+/g, ' '); return; }
      if (n.nodeType !== 1) return;
      const t = n.tagName.toLowerCase();
      if (t === 'ul' && n !== root && n.querySelectorAll('a[hreflang]').length > 4) return; // the page in other languages
      if (n !== root && (skip.has(t) || n.hidden || n.getAttribute('aria-hidden') === 'true' || (live && style(n).display === 'none'))) return;
      if (t === 'br') { out += '\n'; return; }
      const block = BLOCK.test(t);
      const line = () => { if (block && !(TIGHT.test(t) && /\n ?$/.test(out))) out += '\n'; };
      line();
      if (/^h[1-6]$/.test(t)) out += `${'#'.repeat(Number(t[1]))} `;
      if (t === 'li') out += '- ';
      for (const c of (n.shadowRoot || n).childNodes) walk(c);
      if (t === 'td' || t === 'th') out += ' | ';
      line();
    };
    walk(root);
    return out.replace(/[ \t\u00a0]+/g, ' ').replace(/ ?\n ?/g, '\n').replace(/(\|)\s*\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
  };
  const readDoc = (doc, selector, live) => {
    // Parts on show first; hidden ones only when there's nothing else.
    const find = (sel) => {
      const found = [...doc.querySelectorAll(sel)];
      const on = live ? found.filter((el) => el.checkVisibility({ visibilityProperty: true })) : found;
      return on.length ? on : found;
    };
    if (selector) return find(selector).map((el) => readable(el, live)).filter(Boolean).join('\n');
    const [main] = find('main,[role="main"],article');
    const text = main ? readable(main, live) : '';
    return text.length > 200 || !doc.body ? text : readable(doc.body, live);
  };

  // Reads a fetched page the way it would look: laid out with its own styles in an off-screen frame
  // where nothing can run, so closed menus and dialogs are left out. Null when it can't be done.
  const readLaidOut = async (doc, url, selector) => {
    const copy = doc.cloneNode(true);
    copy.querySelectorAll('script,noscript,iframe,frame,object,embed,img,picture,video,audio,meta[http-equiv],link:not([rel~="stylesheet" i])').forEach((n) => n.remove());
    if (!copy.querySelector('base[href]')) {
      const base = copy.createElement('base');
      base.href = url;
      copy.head.prepend(base);
    }
    // This page's rules cover the frame too: its styles need this page's pass, not their own.
    const pass = [...document.querySelectorAll('style[nonce],link[nonce],script[nonce]')].find((n) => n.nonce)?.nonce;
    if (pass) copy.querySelectorAll('style,link').forEach((n) => n.setAttribute('nonce', pass));
    const frame = document.createElement('iframe');
    frame.setAttribute('sandbox', 'allow-same-origin'); // and no allow-scripts
    frame.setAttribute('aria-hidden', 'true');
    frame.tabIndex = -1;
    frame.style.cssText = `position:fixed!important;left:-20000px!important;top:0!important;width:${innerWidth}px!important;height:${innerHeight}px!important;border:0!important;pointer-events:none!important`;
    try {
      const loaded = new Promise((resolve) => { frame.onload = resolve; setTimeout(resolve, 4000); });
      frame.srcdoc = `<!doctype html>${copy.documentElement.outerHTML}`;
      document.documentElement.append(frame);
      await loaded;
      const shown = frame.contentDocument;
      // Strict pages ignore styles written on an element unless a script sets them.
      shown?.querySelectorAll('[style]').forEach((n) => { if (n.style && !n.style.length) n.style.cssText = n.getAttribute('style'); });
      return shown?.body && shown.URL === 'about:srcdoc' ? readDoc(shown, selector, true) : null;
    } catch { return null; } finally { frame.remove(); }
  };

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
    case 'modals': return openModals();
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
        if (!out.text && !labelText(el)) out.hint = hintOf(el);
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
        if (!item.label) {
          const { tip, icon } = hintOf(el);
          if (tip) item.label = tip;
          else if (icon) item.icon = icon;
        }
        if (t === 'a' && el.getAttribute('href')) item.href = el.getAttribute('href');
        if (el.name) item.name = el.name;
        if (el.id) item.id = el.id;
        if (isField(el)) item.value = sensitive(el) ? (el.value ? '[redacted]' : '') : String(el.value || '').slice(0, 80);
        return item;
      });
      const text = (root.innerText || '').replace(/\n{3,}/g, '\n\n').trim();
      return { url: location.href, title: document.title, text: text.slice(0, limit), truncated: text.length > limit, elements };
    }
    case 'form': { // (element or null, everything) -> one entry per control
      const [from, every] = args;
      const starts = from ? [from] : (every ? [document] : (openModals().length ? openModals() : [document]));
      const KIND = 'input:not([type="hidden"]),select,textarea,button,[contenteditable=""],[contenteditable="true"],[role="checkbox"],[role="radio"],[role="switch"],[role="combobox"],[role="textbox"],[role="spinbutton"],[role="slider"],[role="listbox"]';
      const isButton = (el) => tagOf(el) === 'button' || ['button', 'submit', 'reset', 'image'].includes(typeOf(el));
      const found = [...new Set(starts.flatMap((r) => (r.matches?.(KIND) ? [r, ...all(r, KIND)] : all(r, KIND))))]
        .filter((el) => isField(el) || !el.querySelector('input:not([type="hidden"]),select,textarea')) // a wrapper's own field speaks for it
        .filter((el) => every || ((visible(el) || typeOf(el) === 'file')
          && (!isButton(el) || el.getAttribute('role') || (el.form && el.type === 'submit'))));
      const refs = tag(found);
      return found.map((el, i) => {
        const role = el.getAttribute('role');
        const type = isField(el) ? (tagOf(el) === 'input' ? typeOf(el) : tagOf(el)) : role || (tagOf(el) === 'button' ? 'button' : 'textbox');
        const secret = sensitive(el);
        const on = ['checkbox', 'radio'].includes(typeOf(el)) || ['checkbox', 'radio', 'switch'].includes(role);
        const item = { ref: `e${refs[i]}`, label: nameOf(el), type };
        const legend = norm(el.closest('fieldset')?.querySelector('legend')?.innerText) || (type === 'radio' ? el.name : '');
        if (legend) item.group = legend.slice(0, 80);
        if (on) item.checked = isOn(el);
        else if (!isButton(el)) {
          const v = tagOf(el) === 'select' ? [...el.selectedOptions].map((o) => norm(o.label)).join(', ')
            : typeOf(el) === 'file' ? [...el.files].map((f) => f.name).join(', ')
              : isField(el) ? el.value : el.innerText;
          item.value = secret ? (v ? '[redacted]' : '') : norm(v).slice(0, 200);
        }
        if (tagOf(el) === 'select') {
          item.options = [...el.options].slice(0, 30).map((o) => norm(o.label).slice(0, 60));
          if (el.options.length > 30) item.moreOptions = el.options.length - 30;
          if (el.multiple) item.multiple = true;
        }
        if (el.required || el.getAttribute('aria-required') === 'true') item.required = true;
        if (isDisabled(el)) item.disabled = true;
        if (el.readOnly) item.readOnly = true;
        if (el.getAttribute('aria-invalid') === 'true' || el.matches(':user-invalid')) {
          const says = norm((el.getAttribute('aria-errormessage') || el.getAttribute('aria-describedby') || '').split(/\s+/)
            .map((id) => (id && el.getRootNode().getElementById?.(id)?.innerText) || '').join(' '));
          item.problem = (says || el.validationMessage || 'invalid').slice(0, 160);
        }
        if (!visible(el)) item.hidden = true;
        return item;
      });
    }
    case 'rows': { // (elements, [[key, selector, attribute]…] or null, limit) -> { rows, total }
      const [els, fields, limit] = args;
      const read = (el, attr) => {
        if (!el) return null;
        if (attr) {
          if (attr === 'value' && isField(el)) return sensitive(el) ? (el.value ? '[redacted]' : '') : el.value;
          if (['href', 'src'].includes(attr) && el.getAttribute(attr) !== null) return String(el[attr] ?? el.getAttribute(attr));
          return el.getAttribute(attr);
        }
        return norm(isField(el) ? (sensitive(el) ? '[redacted]' : el.value) : el.innerText ?? el.textContent).slice(0, 500);
      };
      const tables = els.length && els.every((el) => el.matches('table,[role="table"],[role="grid"]'));
      if (tables && !fields) {
        const out = [];
        for (const t of els) {
          const native = tagOf(t) === 'table' && t.rows.length > 0;
          const rows = native ? [...t.rows] : all(t, '[role="row"]');
          const cells = (r) => (native ? [...r.cells] : all(r, '[role="columnheader"],[role="rowheader"],[role="cell"],[role="gridcell"]'));
          const isHead = (r) => (native && r.closest('thead')) || (cells(r).length > 0 && cells(r).every((c) => tagOf(c) === 'th' || c.getAttribute('role') === 'columnheader'));
          const heads = rows.filter(isHead);
          const head = heads[heads.length - 1] || null;
          // Each row's values by column. A cell that spans rows counts for every row it covers, so
          // the ones after it stay under their own headings; one that spans columns fills the first.
          const grid = new Map();
          let below = [];
          for (const r of rows) {
            const own = cells(r);
            const line = [];
            const next = [];
            const carry = () => {
              for (let up = below[line.length]; up; up = below[line.length]) {
                if (up.left > 1) next[line.length] = { ...up, left: up.left - 1 };
                line.push(up.value);
              }
            };
            for (const c of own) {
              carry();
              const down = native ? (c.rowSpan === 0 ? rows.length : c.rowSpan) : Number(c.getAttribute('aria-rowspan')) || 1;
              const wide = Math.min((native ? c.colSpan : Number(c.getAttribute('aria-colspan'))) || 1, 50);
              for (let k = 0; k < wide; k += 1) {
                const value = k ? '' : read(c);
                if (down > 1) next[line.length] = { value, left: down - 1 };
                line.push(value);
              }
            }
            carry();
            below = next;
            grid.set(r, line);
          }
          const spread = (r) => grid.get(r);
          const names = [];
          for (const [i, n] of (head ? spread(head) : []).entries()) {
            const base = n || `column ${i + 1}`;
            let name = base;
            for (let k = 2; names.includes(name); k += 1) name = `${base} ${k}`;
            names.push(name);
          }
          for (const r of rows) {
            if (heads.includes(r) || (native && r.closest('tfoot')) || !cells(r).length) continue;
            const values = spread(r);
            out.push(Object.fromEntries(values.map((v, i) => [names[i] || `column ${i + 1}`, v])));
          }
        }
        return { total: out.length, rows: out.slice(0, limit) };
      }
      const seen = els.filter((el) => visible(el) || fields);
      return {
        total: seen.length,
        rows: seen.slice(0, limit).map((el) => {
          if (!fields) {
            const link = el.matches('a[href]') ? el : el.querySelector('a[href]');
            return { text: read(el), ...(link ? { url: link.href } : {}) };
          }
          return Object.fromEntries(fields.map(([key, sel, attr]) => [key, read(sel && sel !== '.' ? el.querySelector(sel) : el, attr)]));
        }),
      };
    }
    case 'read': { // (selector, limit) -> this page as text
      const text = document.contentType.includes('html') ? readDoc(document, args[0], true) : (document.body?.innerText || '');
      return { url: location.href, title: document.title, type: document.contentType, length: text.length, text: text.slice(0, args[1]) };
    }
    case 'fetch': { // (urls, selector, limit) -> the same for pages of this site, without leaving this one
      const [urls, selector, limit] = args;
      return Promise.all(urls.map(async (url) => {
        try {
          const res = await fetch(url, { credentials: 'include', signal: AbortSignal.timeout(15000) });
          const type = (res.headers.get('content-type') || '').split(';')[0];
          if (!/html|xml|json|^text\//.test(type)) return { url: res.url, status: res.status, type, text: '', length: 0 };
          const body = await res.text();
          if (!type.includes('html')) return { url: res.url, status: res.status, type, length: body.length, text: body.slice(0, limit) };
          const doc = new DOMParser().parseFromString(body, 'text/html');
          const text = await readLaidOut(doc, res.url, selector) ?? readDoc(doc, selector, false);
          // Nearly empty but full of scripts: the page draws itself, so it has to be opened.
          const drawn = text.length < 200 && doc.scripts.length > 0;
          return { url: res.url, status: res.status, title: doc.title, type, length: text.length, text: text.slice(0, limit), ...(drawn ? { drawn } : {}) };
        } catch (err) { return { url, failed: String(err?.message || err) }; }
      }));
    }
    case 'timings': return performance.getEntriesByType('resource')
      .map((e) => ({ url: e.name, kind: e.initiatorType, status: e.responseStatus || null, ms: Math.round(e.duration), size: e.transferSize || 0 }));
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
