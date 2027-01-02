import test from 'node:test';
import assert from 'node:assert/strict';
import { call } from '../site/js/store.js';
import { invite, serve } from '../server/dev.mjs';

const { server, m, url } = await serve();
const real = globalThis.fetch;
globalThis.fetch = (path, o) => real(new URL(path, url), o);
test.after(() => server.close());

const id = '00000000-1111-2222-3333-444444444444', key = `c_${id}`, photo = new Uint8Array([0xff, 0xd8, 0xff, 1, 2, 3]);
const join = (word, name, password) => call('POST', 'join', { json: { invite: word, name, password } });
const login = (name, password) => call('POST', 'login', { json: { name, password } });
let a;

test('an account takes a link, which works once', async () => {
  invite(m, 'first');
  await assert.rejects(join('nope', 'sam', 'long password 1'), { status: 403 });
  await assert.rejects(join('first', 'sam', 'short'), /10 characters/);
  a = await join('first', 'sam', 'long password 1');
  await assert.rejects(join('first', 'other', 'long password 1'), { status: 403 });
  invite(m, 'second');
  await assert.rejects(join('second', 'sam', 'another password'), { status: 409 });
});

test('check-ins and photos come back, and nothing else gets in', async () => {
  await call('PUT', `items/${key}`, { token: a.token, body: '{"waist":76}' });
  await call('PUT', `items/p_${id}_front0`, { token: a.token, body: photo });
  assert.deepEqual([...await call('GET', `items/p_${id}_front0`, { token: a.token })], [...photo]);
  assert.equal((await call('GET', 'items', { token: a.token })).items.length, 2);
  await assert.rejects(call('PUT', `items/p_${id}_side0`, { token: a.token, body: '<script>' }), { status: 415 });
  await assert.rejects(call('PUT', `items/${key}`, { token: a.token, body: 'x' }), { status: 415 });
  const mp4 = new Uint8Array([0, 0, 0, 24, ...Buffer.from('ftypmp42'), 1, 2, 3]), film = `v_${id}_out`;
  await call('PUT', `items/${film}00`, { token: a.token, body: mp4 });
  await call('PUT', `items/${film}01`, { token: a.token, body: new Uint8Array([7, 8]) });
  await assert.rejects(call('PUT', `items/v_${id}_up00`, { token: a.token, body: photo }), { status: 415 });
  await assert.rejects(call('PUT', `items/v_${id}_side00`, { token: a.token, body: mp4 }), { status: 400 });
  for (const n of ['00', '01']) await call('DELETE', `items/${film}${n}`, { token: a.token });
  const kept = JSON.stringify([...m.items.values()]);
  for (const s of ['long password', a.token]) assert.ok(!kept.includes(s), s);
});

test('nobody gets at it without signing in, or from another account', async () => {
  for (const token of [undefined, 'x'.repeat(43)]) await assert.rejects(call('GET', 'items', { token }), { status: 401 });
  const c = await join('second', 'kim', 'long password 2');
  assert.deepEqual((await call('GET', 'items', { token: c.token })).items, []);
  await assert.rejects(call('GET', `items/${key}`, { token: c.token }), { status: 404 });
  for (const bad of ['c_x', '..%2Fsam', `${key}/x`, 'constructor']) assert.ok([400, 404].includes((await call('GET', `items/${bad}`, { token: c.token }).catch(e => e)).status), bad);
  await call('DELETE', 'account', { token: c.token });
  await assert.rejects(call('GET', 'items', { token: c.token }), { status: 401 });
  assert.equal((await call('GET', 'items', { token: a.token })).items.length, 2);
});

test('a reset link sets a new password for its own name, keeps the data and signs other phones out', async () => {
  invite(m, 'reset', 'sam');
  const r = await join('reset', 'someone-else', 'new password 3');
  assert.equal(r.name, 'sam');
  assert.equal((await call('GET', 'items', { token: r.token })).items.length, 2);
  await assert.rejects(call('GET', 'items', { token: a.token }), { status: 401 });
  await assert.rejects(login('sam', 'long password 1'), { status: 403 });
  const s = await login('sam', 'new password 3');
  await call('POST', 'logout', { token: s.token, json: {} });
  await assert.rejects(call('GET', 'items', { token: s.token }), { status: 401 });
});

test('guessing is stopped', async () => {
  const tries = [];
  for (let i = 0; i < 11; i++) tries.push((await login('sam', 'wrong').catch(e => e)).status);
  assert.deepEqual(tries, [...Array(10).fill(403), 429]);
  await assert.rejects(login('nobody', 'wrong'), { status: 403 });
});
