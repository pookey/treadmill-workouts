// The body scan's store: accounts, check-ins and their photos. `db` and `files` are passed in, so it runs without AWS too.
import { createHash, randomBytes, scrypt, timingSafeEqual } from 'node:crypto';
import { promisify } from 'node:util';

const DAY = 86400, SESSION = 180 * DAY, TRIES = 10, TRIES_FOR = 15 * 60, BIGGEST = 4_000_000, MOST = 20000;
const NAME = /^[a-z0-9][a-z0-9._-]{1,39}$/;
/// A check-in, one of its photos, or a piece of one of its films: those are too big to come in one go.
const KEY = /^(c_[0-9a-f-]{36}|p_[0-9a-f-]{36}_(front|side)[0-9]|v_[0-9a-f-]{36}_(out|up)[0-9]{2})$/;

const hash = s => createHash('sha256').update(s).digest('base64url');
const stretch = (password, salt) => promisify(scrypt)(password.normalize('NFC'), Buffer.from(salt, 'base64url'), 32, { N: 2 ** 16, r: 8, p: 1, maxmem: 2 ** 27 }).then(b => b.toString('base64url'));
const same = (a, b) => { const x = Buffer.from(a), y = Buffer.from(b); return x.length === y.length && timingSafeEqual(x, y); };
/// Starts like an MP4 or a WebM. Only a film's first piece shows it.
const film = b => b?.length > 12 && (b.toString('latin1', 4, 8) === 'ftyp' || b.readUInt32BE(0) === 0x1a45dfa3);
const json = b => { try { return typeof JSON.parse(b.toString()) === 'object'; } catch { return false; } };
class Refused extends Error { constructor(status, text) { super(text); this.status = status; } }
const need = (ok, status, text) => { if (!ok) throw new Refused(status, text); };

/// db: get(pk), put(item, {ifNew}) -> false if it's there, take(pk) -> the item, once only, add(pk, field, ttl) -> new count, delete(pk)
/// files: list(prefix) -> [{key, tag}], get(key) -> Buffer | null, put(key, Buffer) -> tag, delete(key), clear(prefix)
export function api({ db, files, now = () => Math.floor(Date.now() / 1000) }) {
  const live = async pk => { const i = await db.get(pk); return i && (!i.ttl || i.ttl > now()) ? i : null; };

  async function session(user) {
    const token = randomBytes(32).toString('base64url');
    await db.put({ pk: `session#${hash(token)}`, name: user.name, uid: user.uid, since: user.epoch, ttl: now() + SESSION });
    return token;
  }

  async function who(headers) {
    const token = /^Bearer ([\w-]{43})$/.exec(headers.authorization || '')?.[1];
    const s = token && await live(`session#${hash(token)}`), user = s && await db.get(`user#${s.name}`);
    // A new password signs every other phone out.
    need(user && user.uid === s.uid && user.epoch === s.since, 401, 'Sign in again.');
    return { ...user, session: `session#${hash(token)}` };
  }

  const text = (v, pattern) => { need(typeof v === 'string' && pattern.test(v), 400, 'Something was missing.'); return v; };
  const INVITE = 'That link has been used or has run out. Ask for a new one.';

  async function newPassword(user, password) {
    need(typeof password === 'string' && password.length >= 10 && password.length <= 200, 400, 'Use at least 10 characters.');
    user.salt = randomBytes(16).toString('base64url');
    user.auth = await stretch(password, user.salt);
    user.epoch = randomBytes(6).toString('hex');
  }

  const routes = {
    /// With a link from whoever runs this: a new account, or a new password where the link was made for a name.
    async 'POST join'({ body }) {
      need(typeof body.invite === 'string' && body.invite.length < 100, 403, INVITE);
      const pk = `invite#${hash(body.invite)}`, invite = await live(pk);
      need(invite, 403, INVITE);
      const name = invite.name || text(body.name, NAME), old = await db.get(`user#${name}`);
      need(!invite.name === !old, invite.name ? 403 : 409, invite.name ? INVITE : 'That name is taken.');
      const user = old || { pk: `user#${name}`, name, uid: randomBytes(12).toString('hex') };
      await newPassword(user, body.password);
      need(await db.take(pk), 403, INVITE);
      need(await db.put(user, { ifNew: !old }), 409, 'That name is taken.');
      await db.delete(`tries#${name}`);
      return { name, token: await session(user) };
    },

    async 'POST login'({ body }) {
      const name = text(body.name, NAME), password = text(body.password, /^[^]{1,200}$/);
      need(await db.add(`tries#${name}`, 'n', now() + TRIES_FOR, now()) <= TRIES, 429, 'Too many tries. Wait 15 minutes.');
      const user = await db.get(`user#${name}`);
      // As slow for a name that isn't there.
      const auth = await stretch(password, user?.salt ?? 'AAAAAAAAAAAAAAAAAAAAAA');
      need(user && same(auth, user.auth), 403, 'Wrong name or password.');
      await db.delete(`tries#${name}`);
      return { name, token: await session(user) };
    },

    async 'POST logout'({ headers }) { await db.delete((await who(headers)).session); return {}; },

    async 'DELETE account'({ headers }) {
      const user = await who(headers);
      await files.clear(`${user.uid}/`);
      await db.delete(user.pk);
      return {};
    },

    async 'GET items'({ headers, key }) {
      const user = await who(headers);
      if (!key) return { items: (await files.list(`${user.uid}/`)).map(f => ({ key: f.key.slice(user.uid.length + 1), tag: f.tag })) };
      const bytes = await files.get(`${user.uid}/${text(key, KEY)}`);
      need(bytes, 404, 'Not there.');
      return bytes;
    },

    async 'PUT items'({ headers, key, bytes }) {
      const user = await who(headers);
      text(key, KEY);
      const right = { c: () => json(bytes), p: () => bytes?.[0] === 0xff && bytes[1] === 0xd8, v: () => !key.endsWith('00') || film(bytes) };
      need(right[key[0]](), 415, 'Not a check-in, a photo or a film.');
      need(bytes?.length > 0 && bytes.length <= BIGGEST, 413, 'Too big.');
      need((await files.list(`${user.uid}/`)).length < MOST, 507, 'Full.');
      return { tag: await files.put(`${user.uid}/${key}`, bytes) };
    },

    async 'DELETE items'({ headers, key }) { const user = await who(headers); await files.delete(`${user.uid}/${text(key, KEY)}`); return {}; },
  };

  /// {method, path, headers (lower case), bytes} -> {status, body: object | Buffer}
  return async ({ method, path, headers, bytes }) => {
    try {
      const [, what, key, more] = /^\/api\/(\w+)(?:\/([\w-]+))?(\/.*)?$/.exec(path) || [];
      const route = !more && Object.hasOwn(routes, `${method} ${what}`) && routes[`${method} ${what}`];
      need(route, 404, 'Not there.');
      let body = {};
      if (method === 'POST') {
        // Another site can't send this type without asking first.
        need(/^application\/json/.test(headers['content-type'] || ''), 415, 'JSON only.');
        try { body = JSON.parse(bytes?.length < 10_000 ? bytes.toString() : ''); } catch { body = null; }
        need(body && typeof body === 'object', 400, 'Something was missing.');
      }
      return { status: 200, body: await route({ headers, key, body, bytes }) };
    } catch (e) {
      if (e instanceof Refused) return { status: e.status, body: { error: e.message } };
      console.error(e?.name, e?.message);
      return { status: 500, body: { error: "That didn't work. Try again in a minute." } };
    }
  };
}
