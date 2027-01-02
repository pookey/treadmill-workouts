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
  const figures = Object.fromEntries(['male', 'female'].map(s => [s, new Figure(data, s)])), worst = (a, b) => a.reduce((m, v, i) => Math.max(m, Math.abs(v - b[i])), 0);
  const right = (f, v, sizes, cm, what) => { assert.ok(v.every(Number.isFinite), what); for (const k in sizes) assert.ok(Math.abs(f.size(v, k, cm) - sizes[k]) < 0.5, `${what} ${k}: ${f.size(v, k, cm)}, not ${sizes[k]}`); };
  for (const sex of ['male', 'female']) {
    right(figures[sex], figures[sex].shape(want, 172), want, 172, sex);
    // Slim to heavy, without outlines.
    for (const k of [0.78, 1, 1.3]) {
      const sizes = Object.fromEntries(Object.entries(want).map(([p, v]) => [p, v * k])), f = figures[sex].fitted({ sizes: [sizes], heightCm: 172 });
      right(f, f.shape(sizes, 172), sizes, 172, `${sex} x ${k}`);
      assert.equal(f.own, false);
    }
    // A big or small body, all in the same shares, is nobody's wrong tape: every size is drawn as it is.
    for (const k of [0.78, 0.9, 1.1, 1.2, 1.3]) for (const cm of [160, 185]) {
      const sizes = Object.fromEntries(Object.entries(want).map(([p, v]) => [p, v * k]));
      assert.deepEqual(figures[sex].fitted({ sizes: [sizes], heightCm: cm }).likely, {}, `${sex} x ${k}, ${cm} cm`);
    }
    // An older check-in from the app, with only the averages.
    const old = { chest: 104, waist: 97, hips: 106, upperArm: 33, thigh: 58, calf: 38 }, f = figures[sex].fitted({ sizes: [old], heightCm: 172 });
    right(f, f.shape(old, 172), { chest: 104, thighLeft: 58, upperArmRight: 33 }, 172, `${sex}, averages`);
  }
  // Someone's own outlines change the shape, not the sizes. Facing the other way in the side photo is the same person.
  const c = cases[1], r = measure(c.frames, c.profile), look = { front: r.front, side: r.side }, man = figures.male, flip = { front: r.front, side: r.side.map(ring => ring.map(([x, y]) => [-x, y])) };
  const fit = (looks, sizes = [want]) => man.fitted({ looks, sizes, heightCm: 172 });
  const mine = fit([look]), body = mine.shape(want, 172), plain = fit([]).shape(want, 172);
  assert.equal(mine.own, true);
  right(mine, body, want, 172, 'own outlines');
  assert.ok(worst(body, plain) > 1);
  assert.ok(worst(body, fit([flip]).shape(want, 172)) < 0.3);
  // The second time gives the same, and doesn't change the first.
  assert.deepEqual(fit([look]).shape(want, 172), body);
  assert.deepEqual(mine.shape(want, 172), body);
  // Two check-ins share one shape: where the sizes are the same, so are the bodies.
  const less = { ...want, waist: 90 }, two = fit([look, flip], [want, less]), a1 = two.shape(want, 172), b1 = two.shape(less, 172);
  right(two, b1, less, 172, 'later');
  for (let i = 0; i < a1.length; i += 3) if (a1[i + 1] < 60 || a1[i + 1] > 145) assert.ok(Math.abs(a1[i] - b1[i]) + Math.abs(a1[i + 2] - b1[i + 2]) < 0.35, `${a1[i + 1]} cm up`);
  // Outlines with something wrong never make a body that isn't a person's: what's wrong is left out or limited.
  const bent = f => ({ front: r.front.map(g => g.map(p => f(...p))), side: r.side.map(g => g.map(p => f(...p))) });
  const bad = {
    nothing: {}, empty: { front: [], side: [] }, 'only the front': { front: r.front }, 'only the side': { side: r.side }, 'front and side swapped': { front: r.side, side: r.front },
    'a dress': { front: [[[-0.15, 0], [0.15, 0], [0.12, 0.8], [0.05, 1], [-0.05, 1], [-0.12, 0.8]]], side: r.side }, 'arms in': { front: measure(cases[3].frames, cases[3].profile).front, side: r.side },
    'twice as wide': bent((x, y) => [x * 2, y]), 'half as wide': bent((x, y) => [x / 2, y]), 'cut off at the knees': bent((x, y) => [x, Math.max((y - 0.27) / 0.73, 0)]), 'no head': bent((x, y) => [x, Math.min(y / 0.85, 1)]), leaning: bent((x, y) => [x + 0.3 * y, y]),
  };
  for (const [what, l] of Object.entries(bad)) {
    const f = fit([l]), v = f.shape(want, 172);
    right(f, v, want, 172, what);
    assert.ok(worst(v, plain) < 18, `${what}: ${worst(v, plain)} cm off`);
  }
  // A tape round the very top of the leg isn't the middle of the thigh. The figure goes only part of the way there, and no other size suffers.
  const thigh = by => ({ ...want, thighRight: 59 * by, thighLeft: 57 * by });
  for (const looks of [[look], []]) {
    const f = fit(looks, [thigh(1.35)]), v = f.shape(thigh(1.35), 172), { thighRight, thighLeft, ...rest } = want, drawn = f.size(v, 'thighRight', 172);
    right(f, v, rest, 172, 'thigh taped too high');
    assert.ok(drawn > 59 && drawn < 59 * 1.27, `drawn as ${drawn}`);
    // One that's only on the big side is believed.
    right(fit(looks, [thigh(1.08)]), fit(looks, [thigh(1.08)]).shape(thigh(1.08), 172), thigh(1.08), 172, 'big thighs');
  }
  // Feet near the camera look bigger and lower: that's not another body.
  const near = g => g.map(([x, y]) => [y < 0.08 ? x * 1.05 : x, ((y < 0.08 ? 0.08 - (0.08 - y) * 1.05 : y) + 0.004) / 1.004]);
  assert.ok(worst(fit([{ front: r.front.map(near), side: r.side.map(near) }]).shape(want, 172), body) < 1.5);
  // One bad check-in of three has little say.
  assert.ok(worst(fit([look, look, bad['twice as wide']]).shape(want, 172), body) < 1);
  const { before, after } = believable([{ key: 'waist', before: 90, after: 88, needed: 3.8 }, { key: 'hips', before: 105, after: 100, needed: 2.9 }]);
  assert.deepEqual([before, after], [{ waist: 89, hips: 105 }, { waist: 89, hips: 100 }]);
});
