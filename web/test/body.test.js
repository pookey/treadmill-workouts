import { readFileSync } from 'node:fs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { measure, outline, problem, Shape, bodyFat, METHOD } from '../site/js/body.js';
import { NEAR, PARTS, Trend } from '../site/js/trend.js';

export const cases = JSON.parse(readFileSync(new URL('fixtures.json', import.meta.url))).map(c => ({
  ...c,
  frames: c.frames.map(f => {
    const pixels = new Uint8Array(f.width * f.height);
    let at = 0;
    f.runs.forEach((n, i) => { if (i % 2) pixels.fill(1, at, at + n); at += n; });
    return { view: f.view, problem: f.problem ?? null, mask: { width: f.width, height: f.height, pixels }, joints: Object.fromEntries(Object.entries(f.joints).map(([k, [x, y]]) => [k, { x, y }])) };
  }),
}));

test('the same sizes as the iPhone app, from the same outlines', () => {
  for (const c of cases) {
    const r = measure(c.frames, c.profile);
    const got = Object.keys(r?.sizes ?? {});
    assert.deepEqual([...got].sort(), Object.keys(c.sizes).sort());
    for (const p of got) assert.ok(Math.abs(r.sizes[p].cm - c.sizes[p]) < 0.01, `${p}: ${r.sizes[p].cm}, app ${c.sizes[p]}`);
    if (c.bodyFat) assert.ok(Math.abs(r.bodyFat.value - c.bodyFat) < 0.01);
    if (c.frontPoints) assert.deepEqual([r.front, r.side].map(o => o.flat().length), [c.frontPoints, c.sidePoints]);
  }
});

test('the same photos are refused, for the same reasons', () => {
  const all = cases.flatMap(c => c.frames);
  assert.deepEqual(all.map(problem), all.map(f => f.problem));
  assert.ok(new Set(all.map(f => f.problem)).size > 4);
});

test('each limb on its own', () => {
  const { frames, profile } = cases[0], r = measure(frames, profile).sizes;
  for (const p of ['upperArm', 'thigh', 'calf']) for (const s of ['Left', 'Right']) assert.ok(Math.abs(r[p + s].cm - r[p].cm) < 1, p + s);
  assert.ok(r.forearmLeft.cm > 15 && r.forearmLeft.cm < 40);
  assert.ok(r.highHips.cm > 60 && r.highHips.cm < 130);
  // A thicker arm on the left of the photo is the person's right.
  const front = structuredClone(frames[0]), { width: w, height: h, pixels: px } = front.mask;
  for (let y = 0; y < h; y++) {
    const from = px.subarray(y * w, (y + 1) * w).indexOf(1);
    if (from > 0 && from < w / 2 - 75) px.fill(1, y * w + from - 3, y * w + from);
  }
  const wider = measure([front, frames[1]], profile).sizes;
  assert.ok(wider.upperArmRight.cm > r.upperArmRight.cm + 1);
  assert.ok(Math.abs(wider.upperArmLeft.cm - r.upperArmLeft.cm) < 0.3);
});

test('body fat is for adults, and women have their own formula', () => {
  assert.ok(Math.abs(bodyFat(80, { heightCm: 160, sex: 'female' }).value - 36) < 1e-9);
  assert.equal(bodyFat(80, { heightCm: 160, sex: 'female', age: 15 }), null);
});

const DAY = NEAR / 3, profile = { heightCm: 165, sex: 'female' };
const shot = (day, sizes) => ({ id: `p${day}`, date: day * DAY, profile, tape: {}, result: { method: METHOD, sizes: Object.fromEntries(Object.entries(sizes).map(([k, cm]) => [k, { cm, spread: 0.2, shots: 5 }])) } });
const tape = (day, t) => ({ id: `t${day}`, date: day * DAY, profile, tape: t, result: null });

test('tape sets the level of the photos, averaged, without bending the trend', () => {
  const t = new Trend([tape(0, { waist: 76 }), shot(1, { waist: 80 }), shot(30, { waist: 74 }), tape(31, { waist: 73.26 })]);
  assert.ok(Math.abs(t.factors.waist.k - (0.95 + 0.99) / 2) < 1e-9);
  const [a, b] = t.photo('waist');
  assert.ok(Math.abs(b.value / a.value - 74 / 80) < 1e-9);
  // Too long ago to compare, or a typing mistake.
  assert.equal(new Trend([tape(0, { waist: 76 }), shot(9, { waist: 80 })]).factors.waist, null);
  assert.equal(new Trend([tape(0, { waist: 7.6 }), shot(1, { waist: 80 })]).photo('waist')[0].value, 80);
});

test('a change counts once it is bigger than the scatter', () => {
  const t = new Trend([shot(0, { waist: 80, hips: 100 }), shot(30, { waist: 75, hips: 99 })]);
  assert.equal(t.change('waist').clear, true);
  assert.equal(t.change('hips').clear, false);
  assert.equal(t.summary, 'Waist down');
  const same = new Trend([80, 80.4, 79.8, 80.2].map((w, i) => shot(i / 2, { waist: w })));
  assert.equal(same.needed('waist').learned, true);
  assert.ok(same.needed('waist').cm < PARTS.waist.photo);
  const neck = new Trend([tape(0, { neck: 33 }), tape(20, { neck: 34.5 })]).change('neck');
  assert.deepEqual([neck.by, neck.clear], ['tape', true]);
});

test('the 3D figure has the sizes it is given, and small changes are drawn as none', async () => {
  await import('../site/js/body3d.js');
  const { Figure, PLACES, believable } = globalThis.Body3D, data = JSON.parse(readFileSync(new URL('../site/body3d.json', import.meta.url)));
  assert.deepEqual(Object.keys(PLACES).sort(), Object.keys(PARTS).filter(p => PARTS[p].photo).sort());
  const want = { chest: 104, waist: 97, highHips: 101, hips: 106, upperArmRight: 34, upperArmLeft: 32, forearmRight: 28, forearmLeft: 27, thighRight: 59, thighLeft: 57, calfRight: 39, calfLeft: 38 };
  for (const sex of ['male', 'female']) {
    const f = new Figure(data, sex), v = f.shape(want, 172);
    for (const k in want) assert.ok(Math.abs(f.size(v, k, 172) - want[k]) < 0.3, `${sex} ${k}: ${f.size(v, k, 172)}`);
    // An older check-in from the app, with only the averages.
    const old = f.shape({ chest: 104, waist: 97, hips: 106, upperArm: 33, thigh: 58, calf: 38 }, 172);
    assert.ok(Math.abs(f.size(old, 'thighLeft', 172) - 58) < 0.3 && old.every(Number.isFinite));
  }
  // Someone's own outlines change the shape, not the sizes. Facing the other way in the side photo is the same person.
  const c = cases[1], r = measure(c.frames, c.profile), f = new Figure(data, 'male'), turned = r.side.map(ring => ring.map(([x, y]) => [-x, y]));
  const own = f.own([{ front: r.front, side: r.side }]), mine = f.shape(want, 172, own), plain = f.shape(want, 172);
  for (const k in want) assert.ok(Math.abs(f.size(mine, k, 172) - want[k]) < 0.5, `${k}: ${f.size(mine, k, 172)}`);
  assert.ok(Math.max(...mine.map((v, i) => Math.abs(v - plain[i]))) > 1);
  const other = f.shape(want, 172, f.own([{ front: r.front, side: turned }]));
  assert.ok(Math.max(...mine.map((v, i) => Math.abs(v - other[i]))) < 0.01);
  assert.deepEqual(new Figure(data, 'male').shape(want, 172, own), mine);
  assert.equal(f.own([{}]), null);
  // Shoulders as high as in the outline, with the sizes as they were. Then there's nothing left to move.
  const tall = f.raised([{ front: r.front }]), low = tall.shape(want, 172, own);
  assert.notEqual(tall, f);
  assert.equal(tall.raised([{ front: r.front }]), tall);
  for (const k in want) assert.ok(Math.abs(tall.size(low, k, 172) - want[k]) < 0.5, `${k}: ${tall.size(low, k, 172)}`);
  assert.equal(f.raised([{}]), f);
  const { before, after } = believable([{ key: 'waist', before: 90, after: 88, needed: 3.8 }, { key: 'hips', before: 105, after: 100, needed: 2.9 }]);
  assert.deepEqual([before, after], [{ waist: 89, hips: 105 }, { waist: 89, hips: 100 }]);
});
