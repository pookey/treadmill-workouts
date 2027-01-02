#!/usr/bin/env node
// Measures the built 3D figure, man and woman, against published averages for adults, and looks for faults in the mesh.
//   node web/check-figure.mjs [worktree] [--json] [--strict]      (default worktree: the one this file is in)
// It reads <worktree>/web/site/body3d.json and runs <worktree>/web/site/js/body3d.js, builds each figure with no sizes
// asked for at the average adult height, and measures the points that come out. No libraries.
// Everything is a share of the person's height unless it says otherwise. Only published averages are in here: nobody's own sizes.
import { readFileSync, statSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, resolve } from 'node:path';

const args = process.argv.slice(2), flags = new Set(args.filter(a => a.startsWith('--')));
const root = resolve(args.find(a => !a.startsWith('--')) ?? resolve(dirname(fileURLToPath(import.meta.url)), '..'));
const file = `${root}/web/site/body3d.json`, data = JSON.parse(readFileSync(file));
await import(pathToFileURL(`${root}/web/site/js/body3d.js`).href);
const { Figure, PLACES } = globalThis.Body3D;

// ---- Where the numbers come from. `read`: read from the source while writing this. `memory`: the figure as the report is
// widely quoted, not re-read (the report's download was blocked here): check before relying on the last digit.
const SOURCES = {
  NH: 'NHANES 2015-2018, adults 20+: Fryar et al., Vital Health Stat 3(46), 2021. Height 175.3 / 161.3 cm. [read] https://stacks.cdc.gov/view/cdc/100478',
  LEO: 'NIOSH law-enforcement officers survey, 756 men and 218 women, dataset RD-1081-2024-0 (stature 1776.1 / 1651.1 mm). [read] https://cdc.gov/niosh/data/datasets/rd-1081-2024-0/files/LEO-anthropometry-detailed-measurements_NIOSH_508Compliant.pdf',
  A2: 'ANSUR II, US Army 2012: Gordon et al. 2014, NATICK/TR-15/007 (stature 1756 / 1629 mm). Acromial height 1440.7 / 1335.1 and acromion-radiale 335.2 / 311.2 [read]; span 1814 / 1658 and neck circumference 398 / 330 [memory]. https://apps.dtic.mil/sti/tr/pdf/ADA611869.pdf',
  A88: 'ANSUR 1988: Gordon et al. 1989, NATICK/TR-89/044. Menton to top of head 232 / 218 mm. [memory]',
  DC: 'Drillis & Contini 1966, as drawn in Winter, Biomechanics and Motor Control of Human Movement (4th ed., fig. 4.1): joint-to-joint lengths as shares of height, one set for both sexes. [memory]',
  K: 'Kendall et al., Muscles: Testing and Function: the plumb line of standard posture (ear over shoulder over hip, just ahead of the ankle). A standard, not an average. [memory]',
  T: 'A target this review set from the brief (relaxed, arms a little away, as in a check-in photo). Not a published figure.',
};
const HEIGHT = { male: 175.3, female: 161.3 };  // NH

/// [key, what, source, man, woman, lowest and highest allowed as a share of the published figure, or {lo, hi} outright]
const CHECKS = [
  ['headHeight', 'Head: chin to top', 'A88', 0.132, 0.134, [0.92, 1.08]],
  ['headWidth', 'Head width, above the ears', 'LEO', 0.0872, 0.0886, [0.93, 1.07]],
  ['headDepth', 'Head depth, brow to back', 'LEO', 0.1132, 0.1141, [0.93, 1.07]],
  ['headTall', 'Heads in the height', 'A88', 7.58, 7.46, [0.92, 1.08]],
  ['neckRound', 'Neck, round its narrowest', 'A2', 0.227, 0.203, [0.90, 1.10]],
  ['neckLong', 'Neck: chin down to shoulder top', 'A2', 0.048, 0.046, { lo: 0.030, hi: 0.065 }],
  ['shoulderTop', 'Shoulder top (acromion) height', 'A2', 0.820, 0.820, [0.975, 1.025]],
  ['shoulders', 'Shoulder width over the arms', 'LEO', 0.2895, 0.2738, [0.92, 1.10]],
  ['span', 'Arm span, arms straightened out', 'A2', 1.033, 1.018, [0.955, 1.035]],
  ['upperArm', 'Upper arm, shoulder top to elbow', 'A2', 0.1909, 0.1911, [0.93, 1.07]],
  ['forearm', 'Forearm, elbow to wrist joint', 'DC', 0.146, 0.146, [0.925, 1.08]],
  ['hand', 'Hand length, wrist to fingertip', 'LEO', 0.1089, 0.1076, [0.90, 1.06]],
  ['handWide', 'Hand width, without the thumb', 'LEO', 0.0507, 0.0483, [0.88, 1.12]],
  ['fingertip', 'Fingertip height, arm straight down', 'DC', 0.377, 0.377, [0.93, 1.08]],
  ['crotch', 'Crotch height', 'LEO', 0.4735, 0.4808, { lo: 0.455, hi: 0.495 }],
  ['hipJoint', 'Hip joint height', 'DC', 0.530, 0.530, [0.955, 1.03]],
  ['knee', 'Knee joint height', 'DC', 0.285, 0.285, [0.95, 1.05]],
  ['footLong', 'Foot length', 'LEO', 0.1515, 0.1475, [0.94, 1.06]],
  ['footWide', 'Foot width', 'LEO', 0.0592, 0.0582, [0.90, 1.10]],
  ['chestDeep', 'Chest: depth for its width', 'LEO', 0.755, 0.834, [0.85, 1.15]],
  ['headAhead', 'Head ahead of the shoulders', 'K', 0.010, 0.010, { lo: -0.006, hi: 0.023 }],
  ['lean', 'Head ahead of the ankles', 'K', 0.025, 0.025, { lo: 0.000, hi: 0.045 }],
  ['stance', 'Stance: ankles apart', 'T', 0.12, 0.12, { lo: 0.08, hi: 0.16 }],
  ['armOut', 'Upper arm out from the body, degrees', 'T', 15, 15, { lo: 8, hi: 22 }],
  ['elbowBend', 'Elbow bend, degrees', 'T', 15, 15, { lo: 5, hi: 25 }],
  ['handAhead', 'Wrist ahead of the hip joint', 'T', 0.02, 0.02, { lo: -0.02, hi: 0.05 }],
  ['toeOut', 'Feet turned out, degrees', 'T', 8, 8, { lo: 0, hi: 15 }],
];
/// Shown without a verdict: they follow the sizes someone gives, so there's no one right figure.
const INFO = [['chestWide', 'Chest width, cm'], ['chestDepth', 'Chest depth, cm'], ['waistWide', 'Waist width, cm'], ['waistDepth', 'Waist depth, cm'],
  ['hipsWide', 'Hips width, cm'], ['hipsDepth', 'Hips depth, cm'], ['shoulderHip', 'Shoulders for the hips'], ['neckHead', 'Neck width for the head'],
  ['jawHead', 'Jaw width for the head'], ['chinLedge', 'Chin off the throat, forward per cm up'], ['backOfHead', 'Back of head behind the neck'], ['crownBack', 'Top of head behind its middle']];

const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]], dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const len = a => Math.hypot(...a), unit = a => { const l = len(a) || 1; return a.map(v => v / l); };
const deg = r => r * 180 / Math.PI, span = v => Math.max(...v) - Math.min(...v), mean = v => v.reduce((a, b) => a + b, 0) / v.length;

function hull(p) {
  p = [...p].sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const turn = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const half = q => { const o = []; for (const v of q) { while (o.length > 1 && turn(o[o.length - 2], o[o.length - 1], v) <= 0) o.pop(); o.push(v); } o.pop(); return o; };
  return [...half(p), ...half([...p].reverse())];
}
const round = p => p.reduce((t, a, i) => t + Math.hypot(a[0] - p[(i + 1) % p.length][0], a[1] - p[(i + 1) % p.length][1]), 0);

/// The body as built: v in cm, T triangles, W the four limb weights.
function measure(sex) {
  const H = HEIGHT[sex], figure = new Figure(data, sex), v = figure.shape({}, H), T = figure.tris, W = figure.weights, n = v.length / 3;
  const P = i => [v[i * 3], v[i * 3 + 1], v[i * 3 + 2]], arm = i => (W[i * 4] + W[i * 4 + 1]) / 255, leg = i => (W[i * 4 + 2] + W[i * 4 + 3]) / 255;
  const J = figure.bones.map(b => b.map(p => p.map(x => x * H)));  // [right arm, left arm, right leg, left leg] x [top, middle, end]
  const m = {}, note = [];
  let floor = Infinity, top = -Infinity;
  for (let i = 0; i < n; i++) { floor = Math.min(floor, v[i * 3 + 1]); top = Math.max(top, v[i * 3 + 1]); }
  const tall = top - floor, share = cm => cm / tall;
  if (Math.abs(tall - H) > 0.3) note.push(`built ${tall.toFixed(1)} cm tall, asked for ${H}`);

  /// The cut at a height: [[x, z], [x, z]] pieces. `keep(i)`: which points count.
  const cut = (y, keep = () => true) => {
    const out = [];
    for (let t = 0; t < T.length; t += 3) {
      const id = [T[t], T[t + 1], T[t + 2]], p = [];
      if (!id.every(keep)) continue;
      for (let e = 0; e < 3; e++) {
        const a = id[e] * 3, b = id[(e + 1) % 3] * 3;
        if ((v[a + 1] > y) !== (v[b + 1] > y)) { const k = (y - v[a + 1]) / (v[b + 1] - v[a + 1]); p.push([v[a] + (v[b] - v[a]) * k, v[a + 2] + (v[b + 2] - v[a + 2]) * k]); }
      }
      if (p.length === 2) out.push(p);
    }
    return out;
  };
  const noArm = i => arm(i) < 90 / 255;
  const box = s => { const p = s.flat(); return p.length ? { wide: span(p.map(q => q[0])), deep: span(p.map(q => q[1])), back: Math.min(...p.map(q => q[1])), front: Math.max(...p.map(q => q[1])), round: round(hull(p)) } : null; };
  /// The front and back of the body on its middle line at a height.
  const middle = y => { const z = cut(y, noArm).flatMap(([a, b]) => [0, 0.25, 0.5, 0.75, 1].map(k => [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k])).filter(p => Math.abs(p[0]) < 0.006 * tall).map(p => p[1]); return z.length ? [Math.min(...z), Math.max(...z)] : null; };

  // ---- Head and neck. The chin (menton) is the underside of the jaw: where the front of the throat comes forward fastest on the way up.
  const step = 0.001 * tall, rows = [];
  for (let y = top - step / 2; y > floor + 0.74 * tall; y -= step) { const b = box(cut(y, noArm)), f = middle(y); if (b && f) rows.push({ y, ...b, mid: f[1], midBack: f[0] }); }
  const shoulderTop = Math.max(...Array.from({ length: n }, (_, i) => (arm(i) > 0.5 ? v[i * 3 + 1] : -Infinity)));
  const above = rows.filter(r => r.y > shoulderTop);
  let chin = NaN;
  if (above.length > 20) {
    const rise = i => (above[i - 4].mid - above[i + 4].mid) / (above[i - 4].y - above[i + 4].y);  // forward per cm up
    let best = 4;
    for (let i = 4; i < above.length - 4; i++) if (above[i].y < top - 0.07 * tall && rise(i) > rise(best)) best = i;
    chin = above[best].y;
    m.chinLedge = rise(best);  // how sharply the chin stands off the throat, forward per cm up
  }
  const headTall = top - chin, head = rows.filter(r => r.y > chin);
  m.headHeight = share(headTall); m.headTall = tall / headTall;
  const upper = head.filter(r => r.y > top - 0.45 * headTall), crown = head.filter(r => r.y > top - 0.38 * headTall);
  m.headWidth = share(Math.max(...crown.map(r => r.wide)));
  m.headDepth = share(Math.max(...upper.map(r => r.front)) - Math.min(...upper.map(r => r.back)));
  const neck = rows.filter(r => r.y < chin - 0.004 * tall && r.y > shoulderTop - 0.01 * tall), thin = neck.reduce((a, r) => (r.round < a.round ? r : a), neck[0] ?? {});
  m.neckRound = share(thin.round); m.neckLong = share(chin - shoulderTop); m.shoulderTop = share(shoulderTop - floor);
  m.neckHead = thin.wide / (m.headWidth * tall);
  const jaw = head.filter(r => r.y < chin + 0.22 * headTall && r.y > chin + 0.12 * headTall);
  m.jawHead = Math.max(...jaw.map(r => r.wide)) / (m.headWidth * tall);
  m.backOfHead = share(thin.back - Math.min(...head.map(r => r.back)));
  const headMid = (Math.max(...upper.map(r => r.front)) + Math.min(...upper.map(r => r.back))) / 2, cap = head.filter(r => r.y > top - 0.03 * headTall);
  m.crownBack = share(headMid - mean(cap.map(r => (r.front + r.back) / 2)));

  // ---- Arms. Joints are the figure's own, so they must follow the mesh.
  const shoulders = mean([J[0][0], J[1][0]].map(p => p[1])), all = cut(shoulders);
  m.shoulders = share(box(all).wide);
  const sides = [0, 1].map(l => {
    const [s, e, w] = J[l], up = len(sub(e, s)), fore = len(sub(w, e)), along = unit(sub(w, e)), fromTop = len(sub(e, [s[0], shoulderTop, s[2]]));
    const pts = []; for (let i = 0; i < n; i++) if (W[i * 4 + l] > 128 && dot(sub(P(i), w), along) > -0.01 * tall) pts.push(sub(P(i), w));
    const tip = pts.reduce((a, p) => (len(p) > len(a) ? p : a), [0, 0, 0]), long = len(tip), axis = unit(tip);
    // The palm's width at the knuckles, across the way the fingers lie side by side. A thumb that stands off the palm is
    // left out; one that lies flat against it is counted, so this can read a little wide.
    const off = p => { const k = dot(p, axis); return { k: k / long, q: sub(p, axis.map(a => a * k)) }; }, flat = pts.map(off);
    const main = q => { let c = [0, 0, 0, 0, 0, 0], a = unit([1, 0.7, 0.4]);
      const o = [0, 1, 2].map(d => mean(q.map(p => p[d]))); q = q.map(p => sub(p, o));
      for (const p of q) { c[0] += p[0] * p[0]; c[1] += p[0] * p[1]; c[2] += p[0] * p[2]; c[3] += p[1] * p[1]; c[4] += p[1] * p[2]; c[5] += p[2] * p[2]; }
      for (let k = 0; k < 80; k++) a = unit([c[0] * a[0] + c[1] * a[1] + c[2] * a[2], c[1] * a[0] + c[3] * a[1] + c[4] * a[2], c[2] * a[0] + c[4] * a[1] + c[5] * a[2]]);
      return a; };
    const fingers = flat.filter(p => p.k > 0.62 && p.k < 0.9).map(p => p.q);
    let wide = NaN;
    if (fingers.length > 8) {
      const a = main(fingers), b = cross(axis, a);
      // The narrowest of the bands round the knuckles: nearer the wrist the thumb joins in, further out the fingers spread.
      for (let from = 0.44; from < 0.535; from += 0.02) {
        const band = flat.filter(p => p.k > from && p.k < from + 0.08).map(p => p.q);
        if (band.length < 8) continue;
        const mid = band.map(p => dot(p, b)).sort((x, y) => x - y)[band.length >> 1];
        const x = band.filter(p => Math.abs(dot(p, b) - mid) < 0.012 * tall).map(p => dot(p, a)).sort((p, q) => p - q), groups = [[x[0]]];
        for (let i = 1; i < x.length; i++) if (x[i] - x[i - 1] > 0.007 * tall) groups.push([x[i]]); else groups.at(-1).push(x[i]);
        wide = Math.min(Number.isNaN(wide) ? Infinity : wide, Math.max(...groups.map(span)));
      }
    }
    const upDir = unit(sub(e, s));
    return { up, fromTop, fore, long, wide, reach: up + fore + long, out: deg(Math.atan2(Math.abs(e[0] - s[0]), s[1] - e[1])), bend: deg(Math.acos(Math.min(1, dot(upDir, along)))), tipAt: tip };
  });
  const both = k => mean(sides.map(s => s[k]));
  m.upperArm = share(both('fromTop')); m.forearm = share(both('fore')); m.hand = share(both('long')); m.handWide = share(both('wide'));
  m.span = share(Math.abs(J[0][0][0] - J[1][0][0]) + sides[0].reach + sides[1].reach);
  m.fingertip = share(shoulders - floor - both('reach'));
  m.armOut = both('out'); m.elbowBend = both('bend');
  m.handAhead = share(mean([J[0][2][2], J[1][2][2]]) - mean([J[2][0][2], J[3][0][2]]));

  // ---- Legs and feet.
  let crotch = Infinity;
  for (let t = 0; t < T.length; t += 3) for (let e = 0; e < 3; e++) {
    const a = P(T[t + e]), b = P(T[t + (e + 1) % 3]);
    if ((a[0] > 0) === (b[0] > 0)) continue;
    const y = a[1] + (b[1] - a[1]) * a[0] / (a[0] - b[0]);
    if (y > floor + 0.3 * tall && y < crotch) crotch = y;
  }
  m.crotch = share(crotch - floor); m.hipJoint = share(mean([J[2][0][1], J[3][0][1]]) - floor); m.knee = share(mean([J[2][1][1], J[3][1][1]]) - floor);
  m.stance = share(Math.abs(J[2][2][0] - J[3][2][0]));
  const feet = [2, 3].map(l => {
    const p = []; for (let i = 0; i < n; i++) if (W[i * 4 + l] > 128 && v[i * 3 + 1] < J[l][2][1]) p.push([v[i * 3], v[i * 3 + 2]]);
    const c = [mean(p.map(q => q[0])), mean(p.map(q => q[1]))]; let xx = 0, xz = 0, zz = 0;
    for (const q of p) { const a = q[0] - c[0], b = q[1] - c[1]; xx += a * a; xz += a * b; zz += b * b; }
    const t = Math.atan2(2 * xz, xx - zz) / 2, a = [Math.cos(t), Math.sin(t)], along = a[1] < 0 ? a.map(k => -k) : a;
    return { long: span(p.map(q => q[0] * along[0] + q[1] * along[1])), wide: span(p.map(q => q[0] * along[1] - q[1] * along[0])), out: deg(Math.atan2(along[0] * (l === 2 ? -1 : 1), along[1])) };
  });
  m.footLong = share(mean(feet.map(f => f.long))); m.footWide = share(mean(feet.map(f => f.wide))); m.toeOut = mean(feet.map(f => f.out));

  // ---- Trunk, where the app takes its sizes.
  for (const [k, at] of [['chest', PLACES.chest.at], ['waist', PLACES.waist.at], ['hips', PLACES.hips.at]]) { const b = box(cut(floor + at * tall, noArm)); m[`${k}Wide`] = b.wide; m[`${k}Depth`] = b.deep; }
  m.chestDeep = m.chestDepth / m.chestWide; m.shoulderHip = m.shoulders * tall / m.hipsWide;
  m.headAhead = share(headMid - mean([J[0][0][2], J[1][0][2]])); m.lean = share(headMid - mean([J[2][2][2], J[3][2][2]]));

  // ---- Do the joints still sit inside their limbs? (They go stale if the pose changes and the joints don't.)
  let stray = 0;
  for (let l = 0; l < 4; l++) for (const k of [1, 2]) {
    const j = J[l][k], d = unit(sub(J[l][k], J[l][k - 1])), near = [];
    for (let i = 0; i < n; i++) if (W[i * 4 + l] > 128 && Math.abs(dot(sub(P(i), j), d)) < 0.006 * tall) near.push(P(i));
    if (near.length) stray = Math.max(stray, len(sub([0, 1, 2].map(a => (Math.min(...near.map(p => p[a])) + Math.max(...near.map(p => p[a]))) / 2), j)));
  }
  m.jointsOff = stray;

  Object.assign(m, mesh(v, T, n, tall, { chin, wrists: [J[0][2], J[1][2]], ankle: mean([J[2][2][1], J[3][2][1]]), W }));
  // ---- The same side to side?
  const cell = 1.5, grid = new Map(), key = (x, y, z) => `${Math.floor(x / cell)},${Math.floor(y / cell)},${Math.floor(z / cell)}`;
  for (let i = 0; i < n; i++) { const k = key(...P(i)); (grid.get(k) ?? grid.set(k, []).get(k)).push(i); }
  let worst = 0, sum = 0;
  for (let i = 0; i < n; i++) {
    const p = P(i), q = [-p[0], p[1], p[2]]; let best = cell;
    for (let a = -1; a <= 1; a++) for (let b = -1; b <= 1; b++) for (let c = -1; c <= 1; c++) for (const j of grid.get(key(q[0] + a * cell, q[1] + b * cell, q[2] + c * cell)) ?? []) best = Math.min(best, len(sub(P(j), q)));
    worst = Math.max(worst, best); sum += best;
  }
  m.lopsided = worst; m.lopsidedMean = sum / n;

  // ---- Sizes asked for must come out (the tests ask for 0.5 cm), and a big body mustn't fold.
  const want = sex === 'male'
    ? { chest: 104, waist: 94, hips: 101, upperArmRight: 33, upperArmLeft: 33, forearmRight: 28, forearmLeft: 28, thighRight: 59, thighLeft: 59, calfRight: 38, calfLeft: 38 }
    : { chest: 96, waist: 82, hips: 104, upperArmRight: 29, upperArmLeft: 29, forearmRight: 24, forearmLeft: 24, thighRight: 60, thighLeft: 60, calfRight: 37, calfLeft: 37 };
  try {
    const got = figure.shape(want, H);
    m.sizeOff = Math.max(...Object.keys(want).map(k => Math.abs(figure.size(got, k, H) - want[k])));
    const big = figure.shape(Object.fromEntries(Object.entries(want).map(([k, x]) => [k, x * 1.3])), H), q = mesh(big, T, n, tall, null);
    m.bigFolds = q.folds; m.bigCrossing = q.crossing;
  } catch (e) { note.push(`shaping to sizes failed: ${e.message}`); }
  m.points = n; m.triangles = T.length / 3;
  return { m, note, tall };
}

/// Faults in the surface. `where`: the chin height and so on, to say which part a fault is in; null for the counts only.
function mesh(v, T, n, tall, where) {
  const P = i => [v[i * 3], v[i * 3 + 1], v[i * 3 + 2]], nt = T.length / 3, out = {};
  const normal = new Float64Array(nt * 3), edges = new Map();
  let slivers = 0, volume = 0, used = new Uint8Array(n);
  for (let t = 0; t < nt; t++) {
    const [a, b, c] = [T[t * 3], T[t * 3 + 1], T[t * 3 + 2]], p = P(a), q = P(b), r = P(c), m = cross(sub(q, p), sub(r, p)), area = len(m) / 2;
    used[a] = used[b] = used[c] = 1;
    normal.set(unit(m), t * 3); volume += dot(p, cross(q, r)) / 6;
    const l = [len(sub(q, p)), len(sub(r, q)), len(sub(p, r))].sort((x, y) => x - y);
    // Thinner than 1 in 25, or no area at all: shading breaks along these.
    if (area < 1e-7 * tall * tall || 2 * area / l[2] < l[2] / 25) slivers++;
    for (const [i, j] of [[a, b], [b, c], [c, a]]) { const k = i < j ? i * 65536 + j : j * 65536 + i; (edges.get(k) ?? edges.set(k, []).get(k)).push(i < j ? t : -t - 1); }
  }
  let open = 0, many = 0, wrongWay = 0, folds = 0, sharp = { head: 0, hands: 0, feet: 0, rest: 0 };
  const part = k => {
    if (!where) return 'rest';
    const a = Math.floor(k / 65536), p = P(a);
    if (p[1] > where.chin - 0.005 * tall) return 'head';
    if (where.W[a * 4 + 2] + where.W[a * 4 + 3] > 128 && p[1] < where.ankle * 1.3) return 'feet';
    if (where.W[a * 4] + where.W[a * 4 + 1] > 128 && where.wrists.some(w => len(sub(p, w)) < 0.125 * tall && p[1] < w[1] + 0.02 * tall)) return 'hands';
    return 'rest';
  };
  for (const [k, ts] of edges) {
    if (ts.length === 1) { open++; continue; }
    if (ts.length > 2) { many++; continue; }
    if ((ts[0] < 0) === (ts[1] < 0)) wrongWay++;
    const a = ts[0] < 0 ? -ts[0] - 1 : ts[0], b = ts[1] < 0 ? -ts[1] - 1 : ts[1], d = normal[a * 3] * normal[b * 3] + normal[a * 3 + 1] * normal[b * 3 + 1] + normal[a * 3 + 2] * normal[b * 3 + 2];
    if (d < -0.5) folds++;               // the surface doubles back on itself
    else if (d < 0.5) sharp[part(k)]++;  // a crease of more than 60 degrees
  }
  // Separate pieces.
  const of = Int32Array.from({ length: n }, (_, i) => i), find = i => { while (of[i] !== i) i = of[i] = of[of[i]]; return i; };
  for (let t = 0; t < nt; t++) { of[find(T[t * 3])] = find(T[t * 3 + 1]); of[find(T[t * 3 + 1])] = find(T[t * 3 + 2]); }
  const pieces = new Set(); for (let i = 0; i < n; i++) if (used[i]) pieces.add(find(i));
  // Triangles that pass through each other: ones that share no point.
  const cell = 0.012 * tall, grid = new Map(), lo = new Float64Array(nt * 3), hi = new Float64Array(nt * 3);
  for (let t = 0; t < nt; t++) {
    const p = [P(T[t * 3]), P(T[t * 3 + 1]), P(T[t * 3 + 2])];
    for (let d = 0; d < 3; d++) { lo[t * 3 + d] = Math.min(p[0][d], p[1][d], p[2][d]); hi[t * 3 + d] = Math.max(p[0][d], p[1][d], p[2][d]); }
    for (let x = Math.floor(lo[t * 3] / cell); x <= Math.floor(hi[t * 3] / cell); x++) for (let y = Math.floor(lo[t * 3 + 1] / cell); y <= Math.floor(hi[t * 3 + 1] / cell); y++) for (let z = Math.floor(lo[t * 3 + 2] / cell); z <= Math.floor(hi[t * 3 + 2] / cell); z++) {
      const k = (x + 512) * 1048576 + (y + 512) * 1024 + z + 512; (grid.get(k) ?? grid.set(k, []).get(k)).push(t);
    }
  }
  const through = (a, b, tri) => {  // does the line a-b pass through the triangle?
    const [p, q, r] = tri, e1 = sub(q, p), e2 = sub(r, p), d = sub(b, a), h = cross(d, e2), det = dot(e1, h);
    if (Math.abs(det) < 1e-12) return false;
    const s = sub(a, p), u = dot(s, h) / det; if (u < 1e-6 || u > 1 - 1e-6) return false;
    const g = cross(s, e1), w = dot(d, g) / det; if (w < 1e-6 || u + w > 1 - 1e-6) return false;
    const t = dot(e2, g) / det; return t > 1e-6 && t < 1 - 1e-6;
  };
  const seen = new Set(), crossAt = { head: 0, hands: 0, feet: 0, rest: 0 }; let crossing = 0;
  for (const list of grid.values()) for (let i = 0; i < list.length; i++) for (let j = i + 1; j < list.length; j++) {
    const a = list[i], b = list[j], k = a * 131072 + b;
    if (seen.has(k)) continue;
    let apart = false; for (let d = 0; d < 3; d++) if (lo[a * 3 + d] > hi[b * 3 + d] || lo[b * 3 + d] > hi[a * 3 + d]) apart = true;
    if (apart) continue;
    seen.add(k);
    const ia = [T[a * 3], T[a * 3 + 1], T[a * 3 + 2]], ib = [T[b * 3], T[b * 3 + 1], T[b * 3 + 2]];
    if (ia.some(x => ib.includes(x))) continue;
    const A = ia.map(P), B = ib.map(P);
    if ([0, 1, 2].some(e => through(A[e], A[(e + 1) % 3], B) || through(B[e], B[(e + 1) % 3], A))) { crossing++; crossAt[part(ia[0] * 65536)]++; }
  }
  Object.assign(out, { open, many, wrongWay, folds, slivers, crossing, pieces: pieces.size, unused: n - used.reduce((a, b) => a + b, 0), insideOut: volume <= 0 ? 1 : 0, bad: [...v].filter(x => !Number.isFinite(x)).length });
  if (where) Object.assign(out, { sharp, crossAt });
  return out;
}

// ---- The table.
const got = { male: measure('male'), female: measure('female') }, fails = [];
const range = (c, i) => (Array.isArray(c[5]) ? [c[3 + i] * c[5][0], c[3 + i] * c[5][1]] : [c[5].lo, c[5].hi]);
const show = x => (!Number.isFinite(x) ? '  ?  ' : Math.abs(x) >= 100 ? x.toFixed(0) : Math.abs(x) >= 5 ? x.toFixed(1) : x.toFixed(3));
const pad = (s, w) => String(s).padEnd(w), left = (s, w) => String(s).padStart(w);
const lines = [`${pad('', 37)}${pad('MAN', 41)}WOMAN`, `${pad('Measure (share of height)', 37)}${pad('built   average  allowed', 41)}${pad('built   average  allowed', 41)}source`];
for (const c of CHECKS) {
  let row = pad(c[1], 37);
  ['male', 'female'].forEach((sex, i) => {
    const x = got[sex].m[c[0]], [lo, hi] = range(c, i), ok = x >= lo && x <= hi;
    if (!ok) fails.push(`${sex} ${c[0]}`);
    row += pad(`${left(show(x), 5)} ${ok ? ' ok ' : x < lo ? 'LOW ' : Number.isFinite(x) ? 'HIGH' : ' ?? '} ${left(show(c[3 + i]), 6)}  ${show(lo)}-${show(hi)}`, 41);
  });
  lines.push(row + c[2]);
}
lines.push('', 'No verdict (these follow the sizes asked for, or have no published average):');
for (const [k, name] of INFO) lines.push(pad(name, 37) + ['male', 'female'].map(s => pad(left(show(got[s].m[k]), 5), 41)).join(''));
const MESH = [['points', 'Points (must stay under 65,000)', x => x < 65000], ['triangles', 'Triangles', () => true], ['open', 'Open edges (holes)', x => x === 0], ['many', 'Edges with 3+ triangles', x => x === 0],
  ['wrongWay', 'Triangles facing the wrong way', x => x === 0], ['insideOut', 'Inside out', x => x === 0], ['pieces', 'Separate pieces', x => x === 1], ['unused', 'Points no triangle uses', x => x === 0],
  ['slivers', 'Sliver or empty triangles', x => x === 0], ['folds', 'Folds (surface doubles back)', x => x === 0], ['crossing', 'Triangles passing through others', x => x === 0],
  ['bigFolds', 'Folds, sizes 30% bigger', x => x === 0], ['bigCrossing', 'Passing through, sizes 30% bigger', x => x === 0],
  ['lopsided', 'Left and right differ, worst cm', x => x < 0.1], ['jointsOff', 'Joint off the middle of its limb, cm', x => x < 2.5], ['sizeOff', 'Size asked for missed by, cm', x => x < 0.5],
  ['bad', 'Positions that are not numbers', x => x === 0]];
lines.push('', `${pad('Mesh, as built', 37)}${pad('MAN', 41)}WOMAN`);
for (const [k, name, fine] of MESH) lines.push(pad(name, 37) + ['male', 'female'].map(s => { const x = got[s].m[k], ok = fine(x); if (!ok) fails.push(`${s} ${k}`); return pad(`${left(Number.isInteger(x) ? x : show(x), 5)} ${ok ? ' ok ' : 'BAD '}`, 41); }).join(''));
for (const [k, name] of [['sharp', 'Creases over 60 degrees'], ['crossAt', 'Passing through, by part']]) lines.push(pad(name, 37) + ['male', 'female'].map(s => pad(Object.entries(got[s].m[k]).map(([p, x]) => `${p} ${x}`).join(', '), 41)).join(''));
const size = statSync(file).size;
if (size > 1.5e6) fails.push('file size');
lines.push(pad('body3d.json (at most 1.5 MB)', 37) + `${(size / 1e6).toFixed(2)} MB ${size > 1.5e6 ? 'BAD' : 'ok'}`);
for (const s of ['male', 'female']) for (const x of got[s].note) lines.push(`NOTE ${s}: ${x}`);
lines.push('', `${fails.length} outside the allowed range${fails.length ? ': ' + fails.join(', ') : ''}`, '', 'Sources:', ...Object.entries(SOURCES).map(([k, s]) => `  ${pad(k, 4)}${s}`));
if (flags.has('--json')) console.log(JSON.stringify({ root, heights: HEIGHT, male: got.male.m, female: got.female.m, fails }, null, 1));
else console.log(`${root}\n\n${lines.join('\n')}`);
if (flags.has('--strict') && fails.length) process.exit(1);
