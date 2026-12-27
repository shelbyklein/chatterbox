'use strict';

const fs = require('node:fs');
const path = require('node:path');

const MAX_BYTES = 8 * 1024;

/** `https://www.Example.com/x` -> `example.com`; on this Mac, the port says which app it is. */
function noteHost(source) {
  const raw = String(source || '').trim();
  let u;
  try { u = new URL(/^[a-z][a-z0-9+.-]*:\/\//i.test(raw) ? raw : (/^(localhost|127\.0\.0\.1)\b/i.test(raw) ? `http://${raw}` : `https://${raw}`)); } catch {
    throw new Error(`"${raw}" isn't a site. Use its address, like example.com or localhost:3000.`);
  }
  const local = ['localhost', '127.0.0.1'].includes(u.hostname);
  if (!u.hostname || (u.protocol !== 'https:' && !(local && u.protocol === 'http:'))) throw new Error('Notes are kept for https sites and localhost only.');
  return local ? `localhost:${u.port || (u.protocol === 'https:' ? 443 : 80)}` : `${u.hostname.toLowerCase().replace(/^www\./, '')}${u.port ? `:${u.port}` : ''}`;
}

/** Refuses anything that looks like a password, code, key or token, or is one of the saved ones. */
function checkPrivate(text, secrets) {
  const looks = secrets.some((s) => text.includes(s))
    || /\b(pass(word|code|phrase)?|pwd|pin|otp|token|secret|api[ _-]?key|2fa code)\b\s*[:=]\s*\S/i.test(text)
    || /\b(pass(word|code|phrase)?|pwd|pin|otp|token|secret|api[ _-]?key|2fa code)\s+is\s+["'`]?(?=\S*[\d!@#$%^&*])\S{4,}/i.test(text)
    || /\bbearer\s+[\w.-]{8,}|\beyJ[\w-]{10,}\.|-----BEGIN|:\/\/[^/\s:]+:[^/\s@]+@/i.test(text)
    || (text.match(/[A-Za-z0-9_+/=-]{24,}/g) || []).some((w) => /\d/.test(w) && /[a-z]/.test(w) && /[A-Z]/.test(w));
  if (looks) throw new Error('That looks like it holds a password, code or key. Notes are plain text, so keep those in Chatterbox → Settings → Secrets.');
}

class SiteNotes {
  constructor(dir, secrets) { Object.assign(this, { dir, secrets }); }

  file(host) { return path.join(this.dir, `${encodeURIComponent(host)}.txt`); }

  get(host) { try { return fs.readFileSync(this.file(host), 'utf8').trim(); } catch { return ''; } }

  stamp(host) { try { return fs.statSync(this.file(host)).mtimeMs; } catch { return 0; } }

  set(host, text) {
    const body = String(text || '').trim();
    if (!body) throw new Error('A note needs some words. To remove a site\'s notes use rm.');
    checkPrivate(body, this.secrets());
    if (Buffer.byteLength(body) > MAX_BYTES) throw new Error(`Notes for a site can be up to ${MAX_BYTES / 1024} KB. Rewrite them shorter with set.`);
    fs.mkdirSync(this.dir, { recursive: true, mode: 0o700 });
    const tmp = `${this.file(host)}.${process.pid}.tmp`;
    fs.writeFileSync(tmp, `${body}\n`, { mode: 0o600 });
    fs.renameSync(tmp, this.file(host));
    return body;
  }

  append(host, text) {
    const line = String(text || '').trim();
    if (!line) throw new Error('A note needs some words.');
    const had = this.get(host);
    if (had.includes(line)) return had;
    return this.set(host, `${had}${had ? '\n' : ''}- ${line} (${new Date().toLocaleDateString('en-CA')})`);
  }

  remove(host) { const had = Boolean(this.get(host)); fs.rmSync(this.file(host), { force: true }); return had; }

  list() {
    let names = [];
    try { names = fs.readdirSync(this.dir).filter((n) => n.endsWith('.txt')); } catch {}
    return names.sort().map((n) => {
      const site = decodeURIComponent(n.slice(0, -4));
      return { site, lines: this.get(site).split('\n').length };
    });
  }
}

module.exports = { SiteNotes, noteHost };
