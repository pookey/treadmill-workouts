// Check-ins and photos: kept on the phone until they're safely on the server. Photos are only on the server after that.

export class ApiError extends Error { constructor(status, text) { super(text); this.status = status; } }

/// `token` may be null. Bytes or an object.
export async function call(method, path, { token, json, body } = {}) {
  let r;
  try {
    r = await fetch(`/api/${path}`, { method, cache: 'no-store', body: json ? JSON.stringify(json) : body,
      headers: { ...(token && { authorization: `Bearer ${token}` }), ...((json || body) && { 'content-type': json ? 'application/json' : 'application/octet-stream' }) } });
  } catch { throw new ApiError(0, "Can't reach the server. Check the connection."); }
  if (r.headers.get('content-type')?.startsWith('application/octet-stream') && r.ok) return new Uint8Array(await r.arrayBuffer());
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new ApiError(r.status, data.error || "That didn't work. Try again in a minute.");
  return data;
}

const wait = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
let opened;
function open() {
  return opened ||= (() => {
    const r = indexedDB.open('body-scan', 1);
    r.onupgradeneeded = () => { r.result.createObjectStore('items', { keyPath: 'key' }); r.result.createObjectStore('settings'); };
    return wait(r);
  })();
}
async function on(name, mode, work) {
  const t = (await open()).transaction(name, mode), done = new Promise((ok, no) => { t.oncomplete = ok; t.onerror = t.onabort = () => no(t.error); });
  const out = await wait(work(t.objectStore(name)));
  await done;
  return out;
}
export const setting = k => on('settings', 'readonly', s => s.get(k));
export const setSetting = (k, v) => on('settings', 'readwrite', s => s.put(v, k));
// An item: {key, bytes, tag: the server's, change: which change on this phone it is, until that's sent, gone: to be deleted there}
const item = k => on('items', 'readonly', s => s.get(k));
const items = () => on('items', 'readonly', s => s.getAll());
const putItem = i => on('items', 'readwrite', s => s.put(i));
const dropItem = k => on('items', 'readwrite', s => s.delete(k));

// Films go in a database of their own, in pieces: {key, bytes}. Each piece goes once it's on the server.
let films;
async function onFilms(mode, work) {
  const t = (await (films ||= (() => {
    const r = indexedDB.open('body-scan-films', 1);
    r.onupgradeneeded = () => r.result.createObjectStore('pieces');
    return wait(r);
  })())).transaction('pieces', mode), done = new Promise((ok, no) => { t.oncomplete = ok; t.onerror = t.onabort = () => no(t.error); });
  const out = await wait(work(t.objectStore('pieces')));
  await done;
  return out;
}
const pieces = () => onFilms('readonly', s => s.getAllKeys());
const PIECE = 2_500_000;
const filmKey = (id, arms, n) => `v_${id}_${arms}${String(n).padStart(2, '0')}`;

/// Everything on this phone.
export async function forget() {
  await onFilms('readwrite', s => s.clear()).catch(() => {});
  await on('items', 'readwrite', s => s.clear());
  await on('settings', 'readwrite', s => s.clear());
}

export const photoKey = (id, view, n) => `p_${id}_${view}${n}`;

/// One signed-in person's things. `account`: {name, token}.
export class Store {
  constructor(account) { this.account = account; }

  /// Every check-in on the phone, oldest first.
  async checkIns() {
    return (await items()).filter(i => i.key.startsWith('c_') && !i.gone).map(i => JSON.parse(new TextDecoder().decode(i.bytes))).sort((a, b) => a.date - b.date);
  }

  /// `photos`: {key: JPEG blob}, if there are new ones.
  async save(checkIn, photos = {}) {
    for (const [key, blob] of Object.entries(photos)) await this.#put(key, new Uint8Array(await blob.arrayBuffer()));
    await this.#put(`c_${checkIn.id}`, new TextEncoder().encode(JSON.stringify(checkIn)));
  }
  async #put(key, bytes) { await putItem({ tag: (await item(key))?.tag, key, bytes, change: crypto.randomUUID() }); }

  async remove(checkIn) {
    const photos = Object.entries(checkIn.photos || {}).flatMap(([view, n]) => Array.from({ length: n }, (_, i) => photoKey(checkIn.id, view, i)));
    const turns = (checkIn.turns || []).flatMap(t => Array.from({ length: t.pieces }, (_, i) => filmKey(checkIn.id, t.arms, i)));
    for (const key of turns) await onFilms('readwrite', s => s.delete(key));
    for (const key of [...photos, ...turns, `c_${checkIn.id}`]) await putItem({ key, bytes: null, change: crypto.randomUUID(), gone: true });
  }

  /// Keeps a film on the phone until it's sent. Gives how many pieces it's in.
  async keepFilm(id, arms, blob, before = 0) {
    const n = Math.ceil(blob.size / PIECE);
    if (n > 99) throw new Error('The video is too long to keep.');
    try {
      for (let i = 0; i < n; i++) {
        const bytes = new Uint8Array(await blob.slice(i * PIECE, (i + 1) * PIECE).arrayBuffer());
        await onFilms('readwrite', s => s.put(bytes, filmKey(id, arms, i)));
      }
    } catch {
      for (let i = 0; i < n; i++) await onFilms('readwrite', s => s.delete(filmKey(id, arms, i))).catch(() => {});
      throw new Error('There’s no room for the video on this phone.');
    }
    // What's left of a longer film that this one replaces.
    for (let i = n; i < before; i++) await putItem({ key: filmKey(id, arms, i), bytes: null, change: crypto.randomUUID(), gone: true });
    return n;
  }

  /// A film in one piece again, from the phone or from the server.
  async film(id, { arms, pieces, type }) {
    const parts = [];
    for (let i = 0; i < pieces; i++) {
      const key = filmKey(id, arms, i);
      parts.push(await onFilms('readonly', s => s.get(key)) ?? await call('GET', `items/${key}`, { token: this.account.token }));
    }
    return new Blob(parts, { type });
  }

  /// Sends films, apart from everything else, which mustn't wait for them. `left` hears how many pieces are still to go.
  sendFilms(left) { return this.sending ||= this.#sendFilms(left).finally(() => { this.sending = null; }); }

  async #sendFilms(left) {
    const { token } = this.account;
    for (let keys = await pieces(); keys.length; keys = await pieces()) {
      const key = keys[0];
      left(keys.length);
      const bytes = await onFilms('readonly', s => s.get(key));
      if (!bytes) continue;
      await call('PUT', `items/${key}`, { token, body: bytes });
      // Filmed again or deleted meanwhile?
      const now = await onFilms('readonly', s => s.get(key));
      if (!now) await call('DELETE', `items/${key}`, { token });
      else if (now.length === bytes.length && now.every((b, i) => b === bytes[i])) await onFilms('readwrite', s => s.delete(key));
    }
    left(0);
  }

  async photo(key) {
    return new Blob([(await item(key))?.bytes ?? await call('GET', `items/${key}`, { token: this.account.token })], { type: 'image/jpeg' });
  }

  /// Sends what's new here and fetches what's new there. True if check-ins changed here. Throws when it can't.
  sync() { return this.running ||= this.#sync().finally(() => { this.running = null; }); }

  async #sync() {
    const { token } = this.account;
    for (const { key } of (await items()).filter(i => i.change)) {
      const i = await item(key);
      if (!i?.change) continue;
      const tag = i.gone ? (await call('DELETE', `items/${key}`, { token }), null) : (await call('PUT', `items/${key}`, { token, body: i.bytes })).tag;
      const now = await item(key);
      if (now.change !== i.change) await putItem({ ...now, tag });  // changed meanwhile: next time
      else if (i.gone || key.startsWith('p_')) await dropItem(key);
      else await putItem({ key, bytes: i.bytes, tag });
    }
    const there = new Map((await call('GET', 'items', { token })).items.map(i => [i.key, i.tag])), here = new Map((await items()).map(i => [i.key, i]));
    let changed = false;
    for (const [key, tag] of there) {
      const mine = here.get(key);
      if (!key.startsWith('c_') || mine?.change || mine?.tag === tag) continue;
      await putItem({ key, tag, bytes: await call('GET', `items/${key}`, { token }) });
      changed = true;
    }
    for (const [key, i] of here) if (!i.change && !there.has(key)) { await dropItem(key); changed = true; }  // deleted on another phone
    return changed;
  }

  /// How many things haven't been sent.
  async waiting() { return (await items()).filter(i => i.change).length + (await pieces()).length; }
}
