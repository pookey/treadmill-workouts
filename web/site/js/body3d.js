// A plain 3D figure shaped to a person's sizes, and two of them laid over each other. The web page and the iPhone app
// (ios/WalkingPadHealth/Body/Body3DView.swift, in a web view) both run this file, so they always show the same thing.
// The app runs it as a plain script: no imports or exports. The figure (body3d.json) is made by web/make-figure.py.
{

const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const unit = a => { const l = Math.hypot(...a) || 1; return a.map(v => v / l); };
const bytes = s => { const t = atob(s), o = new Uint8Array(t.length); for (let i = 0; i < o.length; i++) o[i] = t.charCodeAt(i); return o.buffer; };

/// Where each size is taken: on the body by height (share of the whole, from the floor), on a limb by how far along it
/// is, as near as can be to where body.js measures it in the photos (0 shoulder or hip, 1 elbow or knee, 2 wrist or ankle). limb: 0 right arm, 1 left arm, 2 right leg, 3 left leg.
const PLACES = {
  chest: { at: 0.735 }, waist: { at: 0.60 }, highHips: { at: 0.56 }, hips: { at: 0.505 },
  upperArmRight: { limb: 0, at: 0.55 }, upperArmLeft: { limb: 1, at: 0.55 },
  forearmRight: { limb: 0, at: 1.25 }, forearmLeft: { limb: 1, at: 1.25 },
  thighRight: { limb: 2, at: 0.45 }, thighLeft: { limb: 3, at: 0.45 },
  calfRight: { limb: 2, at: 1.3 }, calfLeft: { limb: 3, at: 1.3 },
};

/// Between stops [[where, value], ...], smoothly.
function between(stops, v) {
  if (v <= stops[0][0]) return stops[0][1];
  for (let i = 1; i < stops.length; i++) {
    const [b, y] = stops[i], [a, x] = stops[i - 1];
    if (v <= b) { const t = (v - a) / (b - a); return x + (y - x) * t * t * (3 - 2 * t); }
  }
  return stops[stops.length - 1][1];
}
/// The same without levelling off at each stop: that would show as rings round a body that's much bigger than the figure.
/// As a table, like the next one.
function flowing(stops, end = 1) {
  const n = stops.length - 1, rise = stops.slice(1).map(([b, y], i) => (y - stops[i][1]) / (b - stops[i][0]));
  const way = stops.map((_, k) => { const a = rise[k - 1], b = rise[k]; return k && k < n && a * b > 0 ? 2 * a * b / (a + b) : 0; });
  let i = 0;
  return table(v => {
    if (v <= stops[0][0]) return stops[0][1];
    if (v >= stops[n][0]) return stops[n][1];
    while (v > stops[i + 1][0]) i++;
    const [a, x] = stops[i], [b, y] = stops[i + 1], h = b - a, t = (v - a) / h, u = 1 - t;
    return u * u * ((1 + 2 * t) * x + t * h * way[i]) + t * t * ((3 - 2 * t) * y - u * h * way[i + 1]);
  }, end);
}
/// The same as a table, for using at every point of the figure: goes from 0 to `end`.
function table(f, end = 1) {
  const n = 256, t = new Float32Array(n + 2);
  for (let i = 0; i < n + 2; i++) t[i] = f(i / n * end);
  return v => { const x = Math.min(Math.max(v / end, 0), 1) * n, i = x | 0; return t[i] + (t[i + 1] - t[i]) * (x - i); };
}

/// The outline a tape would follow: the convex hull of the first `n` points (x, y, x, y, ...), as their numbers in order. It goes from each
/// point to the one that has all the others on its left, like a string pulled round them.
const RING = new Int32Array(4096);
function hull(p, n) {
  let start = 0, many = 0;
  for (let i = 1; i < n; i++) if (p[i * 2] < p[start * 2] || (p[i * 2] === p[start * 2] && p[i * 2 + 1] < p[start * 2 + 1])) start = i;
  for (let at = start; n && many < n;) {
    RING[many++] = at;
    const x = p[at * 2], y = p[at * 2 + 1];
    let to = -1, dx = 0, dy = 0;
    for (let i = 0; i < n; i++) {
      const ex = p[i * 2] - x, ey = p[i * 2 + 1] - y, turn = dx * ey - dy * ex;
      if ((ex || ey) && (to < 0 || turn < 0 || (turn === 0 && ex * ex + ey * ey > dx * dx + dy * dy))) { to = i; dx = ex; dy = ey; }
    }
    if (to < 0 || (p[to * 2] === p[start * 2] && p[to * 2 + 1] === p[start * 2 + 1])) break;
    at = to;
  }
  return many;
}
/// Where the points of a cut are put, before the hull.
const CUT = new Float64Array(8192);

/// Check-ins from before the app told left from right have only the averages: each side gets that, and what nobody
/// measured goes along with the parts next to it.
function filled(known) {
  const s = { ...known };
  for (const k of ['upperArm', 'thigh', 'calf']) for (const side of ['Right', 'Left']) s[k + side] ??= known[k];
  return s;
}

const limit = (v, by) => Math.min(Math.max(v, -by), by);
const mean = v => v.reduce((a, b) => a + b, 0) / v.length;
/// The usual one of a few readings, leaving out what couldn't be read (NaN). With three or more, one bad photo has no say.
function usual(v) {
  const s = v.filter(Number.isFinite).sort((a, b) => a - b), n = s.length;
  return !n ? NaN : n < 3 ? mean(s) : (s[(n - 1) >> 1] + s[n >> 1]) / 2;
}
/// Without jumps from one step to the next.
const smooth = v => v.map((x, i) => ((v[i - 1] ?? x) + 2 * x + (v[i + 1] ?? x)) / 4);
/// Fills what isn't known (NaN) from above and below. All 0 when nothing is.
function bridged(v) {
  const known = v.flatMap((x, i) => (Number.isFinite(x) ? [i] : []));
  return v.map((x, i) => {
    if (Number.isFinite(x) || !known.length) return known.length ? x : 0;
    const b = known.find(k => k > i), a = known.findLast(k => k < i);
    return a === undefined ? v[b] : b === undefined ? v[a] : v[a] + (v[b] - v[a]) * (i - a) / (b - a);
  });
}
/// Solves a * x = b for a small symmetric matrix.
function solved(a, b) {
  const n = b.length, m = a.map((r, i) => [...r, b[i]]);
  for (let i = 0; i < n; i++) for (let j = i + 1; j < n; j++) { const k = m[j][i] / m[i][i]; for (let c = i; c <= n; c++) m[j][c] -= k * m[i][c]; }
  const x = Array(n).fill(0);
  for (let i = n - 1; i >= 0; i--) x[i] = (m[i][n] - m[i].reduce((t, v, j) => (j > i && j < n ? t + v * x[j] : t), 0)) / m[i][i];
  return x;
}

// MARK: Reading an outline
// Someone's outlines and the figure's own are read by the same rules, and only the differences count: a reading that is
// always a little high or low does no harm.

/// An outline is looked at row by row, this far apart (the person is 1 tall). Row i is at height i * ROW.
const ROW = 0.004, ROWS = 250;
const STEPS = Array.from({ length: 41 }, (_, i) => 0.10 + i * 0.02);  // ankles to chin
/// A soft curve along the steps' values. Going from step to step, however gently, would show as rings round the body.
const along = v => table(y => {
  const x = Math.min(Math.max((y - 0.10) / 0.02, 0), STEPS.length - 1), i = Math.floor(x), t = x - i, at = k => v[Math.min(Math.max(i + k, 0), STEPS.length - 1)];
  return ((1 - t) ** 3 * at(-1) + (3 * t ** 3 - 6 * t * t + 4) * at(0) + (1 + 3 * t + 3 * t * t - 3 * t ** 3) * at(1) + t ** 3 * at(2)) / 6;
});
const wide = r => r[1] - r[0], centre = r => (r[0] + r[1]) / 2;
const steps = (from, to) => Array.from({ length: Math.round((to - from) / ROW) + 1 }, (_, i) => from + i * ROW);

/// Where an outline (closed rings, feet at 0) is body in each row: [[from, to], ...].
function rowsOf(rings) {
  const x = Array.from({ length: ROWS }, () => []);
  for (const r of rings) for (let i = 0; i < r.length; i++) {
    const [a, b] = r[i], [c, d] = r[(i + 1) % r.length];
    for (let n = Math.max(Math.floor(Math.min(b, d) / ROW), 0); n < ROWS && n * ROW < Math.max(b, d); n++) {
      const y = n * ROW;
      if ((b > y) !== (d > y)) x[n].push(a + (c - a) * (y - b) / (d - b));
    }
  }
  return x.map(v => { v.sort((a, b) => a - b); return Array.from({ length: v.length >> 1 }, (_, i) => [v[i * 2], v[i * 2 + 1]]); });
}
const row = (rows, y) => rows[Math.min(Math.round(y / ROW), ROWS - 1)];
const turned = rows => rows.map(r => r.map(([a, b]) => [-b, -a]).reverse());

/// From the front: how wide the trunk is at each step, how far each leg is from the middle, and single things. NaN is not seen.
function readFront(rows) {
  const body = y => { const r = row(rows, y).find(([a, b]) => a <= 0.01 && b >= -0.01); return r ? wide(r) : NaN; };
  // Hands and arms hang further out than this, or are narrower than a thigh.
  const hips = y => { const r = row(rows, y).filter(s => Math.abs(centre(s)) < (wide(s) > 0.065 ? 0.12 : 0.08)); return r.length ? r.at(-1)[1] - r[0][0] : NaN; };
  const low = y => row(rows, y).filter(s => Math.abs(centre(s)) < 0.17 && wide(s) > 0.025);
  const legs = y => { const r = low(y); return r.length === 2 && r[0][1] < 0.03 && r[1][0] > -0.03 ? r : null; };
  // Both legs from outside to outside, also where they touch. Lower than any hand.
  const both = y => { const r = low(y); return r.length && r.length < 3 && r[0][0] < 0 && r.at(-1)[1] > 0 ? (r.at(-1)[1] - r[0][0]) / 2 : NaN; };
  // How low a hand hangs: down along the arm from beside the waist to where it ends. Not where it goes into the thigh.
  const hand = [-1, 1].map(side => {
    for (const from of [0.62, 0.58, 0.54]) {
      let n = Math.round(from / ROW), at = rows[n].filter(s => centre(s) * side > 0.09 && s[0] * s[1] > 0 && wide(s) < 0.1);
      if (!at.length) continue;
      for (; n > 60; n--) {
        const next = rows[n - 1].filter(r => at.some(s => r[0] < s[1] + 0.002 && r[1] > s[0] - 0.002));
        if (!next.length) return n * ROW;
        if (next.some(r => r[0] * r[1] <= 0 || wide(r) > 0.1)) return NaN;
        at = next;
      }
    }
    return NaN;
  });
  // How high the shoulders meet the neck, from how wide the body is.
  const at = [0.20, 0.14].map(w => steps(0.76, 0.88).findLast(y => body(y) > w) ?? NaN);
  const split = steps(0.34, 0.56), crotch = legs(split[0]) ? split.find(y => !legs(y)) ?? NaN : NaN;
  // How far the arms are held out: the line through their middle, from elbow to wrist or so.
  const arm = [-1, 1].map(side => {
    const p = steps(0.52, 0.70).flatMap(y => { const r = row(rows, y).filter(s => s[0] * s[1] > 0 && centre(s) * side > 0.1).at(side < 0 ? 0 : -1); return r ? [[y, centre(r) * side]] : []; });
    if (p.length < 15) return NaN;
    const my = mean(p.map(q => q[0])), mx = mean(p.map(q => q[1]));
    return -Math.atan(p.reduce((t, [y, x]) => t + (x - mx) * (y - my), 0) / p.reduce((t, [y]) => t + (y - my) ** 2, 0));
  });
  const neck = Math.min(...steps(0.82, 0.90).map(body).filter(Number.isFinite));
  return {
    // Where the legs have parted it's both of them. Higher up it's the one piece in the middle, as arms can be close beside it.
    width: STEPS.map(y => (y > 0.47 && y < 0.69 ? (y < 0.55 ? hips(y) : body(y)) : NaN)),
    apart: STEPS.map(y => { const r = y < 0.43 ? legs(y) : null; return r ? (centre(r[1]) - centre(r[0])) / 2 : NaN; }),
    thick: STEPS.map(y => { const r = y < 0.43 ? legs(y) : null; return r ? (wide(r[0]) + wide(r[1])) / 2 : NaN; }), both: STEPS.map(y => (y < 0.35 ? both(y) : NaN)), hand: usual(hand),
    shoulders: body(0.88) < 0.12 ? mean(at) : NaN, broad: Math.max(...steps(0.77, 0.82).map(body)), crotch, arm: usual(arm),
    neckWide: neck, headWide: Math.max(...steps(0.90, 0.98).map(body)),
  };
}

/// Which way someone stands from the side: above 0 when they face where x goes up. Several signs have a say, so that one that's
/// read wrong (long hair, something beside a foot) doesn't turn them round.
function facing(rows, core) {
  // A limb or the head is what's nearest to the middle of the trunk.
  const most = y => row(rows, y).reduce((a, r) => (wide(r) > 0.03 && (!a || Math.abs(centre(r) - core) < Math.abs(centre(a) - core)) ? r : a), null), say = (v, by) => (Number.isFinite(v) ? limit(v / by, 1) : 0);
  const mid = ys => mean(ys.map(most).filter(Boolean).map(centre)), leg = most(0.26);
  // Feet point forward from the leg they're under.
  const feet = leg ? [0.012, 0.02, 0.028].flatMap(y => row(rows, y).filter(r => r[0] < leg[1] + 0.03 && r[1] > leg[0] - 0.03)) : [];
  const toes = feet.length ? (Math.min(...feet.map(r => r[0])) + Math.max(...feet.map(r => r[1]))) / 2 - mid([0.10, 0.12]) : NaN;
  // Calves are behind the line from knee to ankle.
  const calf = (mid([0.28, 0.30]) + mid([0.10, 0.12])) / 2 - mid([0.19, 0.20, 0.21]);
  // A chin stands out over the throat, further than the back of the head over the neck. (A seat says too little.)
  const out = (side, top, low) => Math.max(...steps(...top).map(most).filter(Boolean).map(r => r[side] * (side ? 1 : -1))) - Math.min(...steps(...low).map(most).filter(Boolean).map(r => r[side] * (side ? 1 : -1)));
  const face = out(1, [0.88, 0.90], [0.84, 0.86]) - out(0, [0.88, 0.90], [0.84, 0.86]);
  return 1.5 * say(toes, 0.015) + say(calf, 0.01) + say(face, 0.02);
}

/// From the side: the back and the front of the body at each step. The front is ahead, whichever way they faced.
function readSide(rows) {
  // Something beside or behind them can be in the outline too. The body is what's near the middle of its own trunk.
  const core = usual(steps(0.45, 0.75).map(y => row(rows, y).reduce((a, r) => (!a || wide(r) > wide(a) ? r : a), null)).filter(Boolean).map(centre));
  if (!Number.isFinite(core)) return null;
  rows = rows.map(r => r.filter(([a, b]) => b > core - 0.07 && a < core + 0.07));
  if (facing(rows, core) < 0) rows = turned(rows);
  // From the back to where the body ends: what's in front of a gap is an arm.
  const edges = STEPS.map(y => row(rows, y).find(r => wide(r) > 0.03) ?? [NaN, NaN]);
  const head = steps(0.82, 0.98).map(y => row(rows, y).find(r => wide(r) > 0.03) ?? [NaN, NaN]), n = k => Math.round((k - 0.82) / ROW);
  // The chin is where the front falls back the most on the way down.
  let chin = NaN, most = 0.02;
  for (let i = n(0.845); i <= n(0.91); i++) { const d = head[i + 2][1] - head[i - 3][1]; if (d > most) { most = d; chin = 0.82 + i * ROW; } }
  const neck = head.slice(0, n(0.89)).map(wide).filter(Number.isFinite), deep = head.slice(n(0.945)).map(wide).filter(Number.isFinite);
  return { back: edges.map(e => e[0]), ahead: edges.map(e => e[1]), chin, neckDeep: Math.min(...neck), headDeep: Math.max(...deep) };
}

/// How much say the outlines have about where the legs part: loose clothes hang lower than the body, so several have more than one.
const agreed = photos => photos / (photos + 1.5);
/// Everything round there goes up or down by this much, and less and less towards the knees and the chest: any faster and the belly folds.
const forked = by => table(y => by * between([[0.27, 0], [0.46, 1], [0.49, 1], [0.72, 0]], y));

/// The usual of several readings, thing by thing.
function together(reads) {
  const r = reads.filter(Boolean);
  return r.length ? Object.fromEntries(Object.keys(r[0]).map(k => [k, Array.isArray(r[0][k]) ? r[0][k].map((_, i) => usual(r.map(x => x[k][i]))) : usual(r.map(x => x[k]))])) : null;
}

const NAMES = Object.keys(PLACES), spot = k => k.replace(/Right|Left/, '');
/// How far a size can be from what everything else says before it's doubted, and how far it's still drawn when it is, and a little MORE.
/// Chests, arms and calves differ most between people who are otherwise alike. Doubting a right size is worse than believing a wrong one.
const loose = k => /chest|arm|calf/i.test(k), far = k => (loose(k) ? 0.25 : 0.16), most = k => (loose(k) ? 0.15 : 0.1), MORE = 0.03;
const LIMBS = [['r', 'shoulder', 'elbow', 'hand'], ['l', 'shoulder', 'elbow', 'hand'], ['r', 'upper-leg', 'knee', 'ankle'], ['l', 'upper-leg', 'knee', 'ankle']];

const MESHES = new WeakMap();

/// The mesh in the file, and the one that's drawn: each of the first `split` faces becomes four (Catmull-Clark), so that it's round
/// close up without being big to download. {coarse: triangles, given: limb weights; tris, weights: the same for all the points; points: base => all the points}.
/// Plain loops over plain numbers, here and below: this is what someone waits for.
function refined(data) {
  const faces = new Uint16Array(bytes(data.faces)), given = new Uint8Array(bytes(data.weights)), n = given.length / 4, { split } = data, many = faces.length / 4;
  // Each edge of the faces that are split: its ends and the faces on both sides. Found by its lower end.
  const first = new Int32Array(n).fill(-1), next = new Int32Array(split * 4), ends = new Uint16Array(split * 8), by = new Int32Array(split * 8);
  let edges = 0;
  const edge = (p, q) => { const lo = p < q ? p : q, hi = p < q ? q : p; for (let e = first[lo]; e >= 0; e = next[e]) if (ends[e * 2 + 1] === hi) return e; return -1; };
  const corners = f => (faces[f * 4 + 3] === 65535 ? 3 : 4);
  for (let f = 0; f < split; f++) for (let i = 0, c = corners(f); i < c; i++) {
    const p = faces[f * 4 + i], q = faces[f * 4 + (i + 1) % c], e = edge(p, q);
    if (e >= 0) { by[e * 2 + 1] = f; continue; }
    const lo = Math.min(p, q);
    ends[edges * 2] = lo; ends[edges * 2 + 1] = Math.max(p, q); by[edges * 2] = by[edges * 2 + 1] = f; next[edges] = first[lo]; first[lo] = edges++;
  }
  const middle = n + edges, count = middle + split, coarse = new Uint16Array(many * 6), tris = new Uint16Array(many * 24);
  let c0 = 0, t0 = 0;
  const put = (a, b, c) => { tris[t0++] = a; tris[t0++] = b; tris[t0++] = c; };
  for (let f = 0; f < many; f++) {
    const c = corners(f), at = f * 4;
    for (let i = 1; i < c - 1; i++) { coarse[c0++] = faces[at]; coarse[c0++] = faces[at + i]; coarse[c0++] = faces[at + i + 1]; }
    if (f < split) {
      for (let i = 0; i < c; i++) { const p = faces[at + i], a = n + edge(p, faces[at + (i + 1) % c]), b = n + edge(p, faces[at + (i + c - 1) % c]); put(p, a, middle + f); put(p, middle + f, b); }
      continue;
    }
    // One that stays, next to one that doesn't: it gets the edge's new point too, so there's no gap.
    const r = [];
    for (let i = 0; i < c; i++) { const p = faces[at + i], e = edge(p, faces[at + (i + 1) % c]); r.push(p); if (e >= 0) r.push(n + e); }
    const o = Math.max(r.findIndex(p => p >= n), 0), k = r.length;
    for (let i = 1; i < k - 1; i++) put(r[o], r[(o + i) % k], r[(o + i + 1) % k]);
  }
  const faced = new Uint8Array(n), rim = new Uint8Array(n);
  for (let f = 0; f < split; f++) for (let i = 0; i < corners(f); i++) faced[faces[f * 4 + i]]++;
  for (let e = 0; e < edges; e++) if (by[e * 2] === by[e * 2 + 1]) rim[ends[e * 2]] = rim[ends[e * 2 + 1]] = 1;
  const points = x => {
    const D = x.length / n, out = new Float32Array(count * D), sum = new Float32Array(n * D);  // any number of values a point
    out.set(x);
    for (let f = 0; f < split; f++) {
      const c = corners(f), a = faces[f * 4] * D, b = faces[f * 4 + 1] * D, g = faces[f * 4 + 2] * D, h = c > 3 ? faces[f * 4 + 3] * D : 0, o = (middle + f) * D;
      for (let d = 0; d < D; d++) {
        const m = (x[a + d] + x[b + d] + x[g + d] + (c > 3 ? x[h + d] : 0)) / c;
        out[o + d] = m; sum[a + d] += m; sum[b + d] += m; sum[g + d] += m; if (c > 3) sum[h + d] += m;
      }
    }
    for (let e = 0; e < edges; e++) {
      const p = ends[e * 2] * D, q = ends[e * 2 + 1] * D, f = (middle + by[e * 2]) * D, g = (middle + by[e * 2 + 1]) * D, o = (n + e) * D;
      for (let d = 0; d < D; d++) { const two = x[p + d] + x[q + d]; sum[p + d] += two; sum[q + d] += two; out[o + d] = f === g ? two / 2 : (two + out[f + d] + out[g + d]) / 4; }
    }
    for (let p = 0; p < n; p++) if (faced[p] && !rim[p]) for (let d = p * D, k = faced[p]; d < p * D + D; d++) out[d] = (sum[d] / k + (k - 3) * x[d]) / k;
    return out;
  };
  // A new point belongs to a limb as much as the ones round it.
  const weights = new Uint8Array(count * 4);
  weights.set(given);
  for (let e = 0; e < edges; e++) for (let l = 0; l < 4; l++) weights[(n + e) * 4 + l] = (given[ends[e * 2] * 4 + l] + given[ends[e * 2 + 1] * 4 + l]) / 2;
  for (let f = 0; f < split; f++) for (let l = 0, c = corners(f); l < 4; l++) { let t = 0; for (let i = 0; i < c; i++) t += given[faces[f * 4 + i] * 4 + l]; weights[(middle + f) * 4 + l] = t / c; }
  return { coarse: coarse.slice(0, c0), given, tris: tris.slice(0, t0), weights, points };
}

/// For #rows: the small boxes, and how much is open in each, and the ends.
const MANY = 1024, open = new Int16Array(ROWS * (MANY + 1)), lo = new Float32Array(ROWS * (MANY + 1)), hi = new Float32Array(ROWS * (MANY + 1));

class Figure {
  /// The standard figure. `from` is for the ones made from it: what's different about them.
  constructor(data, sex, from = null) {
    if (from) { Object.assign(this, from); return; }
    const { xyz, joints: j, ways } = data.people[sex], whole = new Int16Array(bytes(xyz)), base = new Float32Array(whole.length);
    for (let i = 0; i < base.length; i++) base[i] = whole[i] / 30000;
    // Everything is worked out on the mesh as it is in the file, `coarse`, and only what's drawn has all the points.
    let mesh = MESHES.get(data);
    if (!mesh) MESHES.set(data, mesh = refined(data));
    const coarse = new Figure(null, null, { tris: mesh.coarse, weights: mesh.given, base, count: base.length / 3, bones: LIMBS.map(([s, ...n]) => n.map(k => j[`${s}-${k}`])), mesh, ways: null, fields: null, own: false, cuts: null });
    coarse.cuts = coarse.#edges(0.1);
    if (ways) coarse.ways = coarse.#waysOf(ways);
    return coarse.#finer();
  }

  /// This (coarse) figure with all its points.
  #finer() {
    const { tris, weights, points } = this.mesh, f = new Figure(null, null, { ...this, coarse: this, tris, weights, count: weights.length / 4, cuts: null, along: null, middles: null });
    // Worked out when it's needed: the standard figure is only a start for someone's own.
    let base = null;
    Object.defineProperty(f, 'base', { get: () => base ??= points(this.base), enumerable: true });
    return f;
  }

  /// How people differ (see ways() in make-figure.py): for each way, how far every point and joint moves. They're kept at some
  /// of the points, and the rest go along with the nearest of those on the same limb.
  #waysOf({ at, size, moves, joints }) {
    at = new Uint16Array(bytes(at)); moves = new Int16Array(bytes(moves));
    const n = this.count, m = at.length, many = size.length, W = this.weights, B = this.base, move = new Float32Array(n * 3 * many);
    // Points and kept points in boxes: for all the points in a box, only the kept ones in and next to it count.
    const BOX = 0.045, WIDE = 20, TALL = 26, place = (x, most) => Math.min(Math.max(Math.floor(x / BOX) + 1, 1), most - 2);
    const box = new Int32Array(n), held = Array.from({ length: WIDE * WIDE * TALL }, () => null), v = new Float32Array(m * many * 3);
    for (let i = 0; i < n; i++) box[i] = (place(B[i * 3 + 1], TALL) * WIDE + place(B[i * 3 + 2] + 0.45, WIDE)) * WIDE + place(B[i * 3] + 0.45, WIDE);
    for (let k = 0; k < m; k++) {
      (held[box[at[k]]] ??= []).push(k);
      for (let w = 0; w < many; w++) for (let d = 0; d < 3; d++) v[(k * many + w) * 3 + d] = moves[(w * m + k) * 3 + d] / 32767 * size[w];
    }
    const near = new Int32Array(m), far = new Float64Array(m), much = new Float64Array(m), x = new Float64Array(m * 7), who = new Int32Array(m), members = new Map();
    for (let i = 0; i < n; i++) { const l = members.get(box[i]); if (l) l.push(i); else members.set(box[i], [i]); }
    const gather = home => {
      let c = 0;
      for (let p = -1; p <= 1; p++) for (let q = -1; q <= 1; q++) for (let r = -1; r <= 1; r++) for (const k of held[home + (p * WIDE + q) * WIDE + r] || []) {
        const i = at[k], o = c * 7;
        who[c++] = k; x[o] = B[i * 3]; x[o + 1] = B[i * 3 + 1]; x[o + 2] = B[i * 3 + 2];
        for (let l = 0; l < 4; l++) x[o + 3 + l] = W[i * 4 + l] / 2550;
      }
      return c;
    };
    // Each counts by how near it is, where being on another limb is further away.
    const spread = (i, c) => {
      const X = B[i * 3], Y = B[i * 3 + 1], Z = B[i * 3 + 2], a = W[i * 4] / 2550, b = W[i * 4 + 1] / 2550, e = W[i * 4 + 2] / 2550, f = W[i * 4 + 3] / 2550;
      let least = 9, all = 0;
      for (let k = 0, o = 0; k < c; k++, o += 7) {
        const p = x[o] - X, q = x[o + 1] - Y, r = x[o + 2] - Z, s = x[o + 3] - a, t = x[o + 4] - b, u = x[o + 5] - e, g = x[o + 6] - f, d = p * p + q * q + r * r + s * s + t * t + u * u + g * g;
        far[k] = d;
        if (d < least) least = d;
      }
      let found = 0;
      for (let k = 0; k < c; k++) { const u = 1 - (far[k] - least) / 0.0008; if (u > 0) { near[found] = who[k]; all += much[found++] = u * u; } }
      const size = many * 3, o = i * size;
      for (let j = 0; j < found; j++) { const k = much[j] / all, t = near[j] * size; for (let d = 0; d < size; d++) move[o + d] += k * v[t + d]; }
    };
    for (const [home, mine] of members) { const c = gather(home); for (const i of mine) spread(i, c); }
    return { many, move, bones: LIMBS.map(([s, ...k]) => k.map(b => joints[`${s}-${b}`])) };
  }

  /// This figure with its points and joints moved by `f` ([x, y, z], the four limbs' shares) => [x, y, z].
  #moved(f) {
    const base = new Float32Array(this.base.length), W = this.weights;
    for (let i = 0; i < this.count; i++) base.set(f(this.#p(this.base, i), [W[i * 4] / 255, W[i * 4 + 1] / 255, W[i * 4 + 2] / 255, W[i * 4 + 3] / 255]), i * 3);
    return new Figure(null, null, { ...this, base, bones: this.bones.map((b, l) => b.map(p => f(p, [0, 1, 2, 3].map(k => +(k === l))))), along: null, middles: null });
  }

  /// This figure with so much of each way.
  #mixed(much) {
    const base = this.base.slice(), { move, many, bones: to } = this.ways;
    for (let w = 0; w < many; w++) { const k = much[w]; if (k) for (let i = 0, o = w * 3, n = base.length; i < n; i += 3, o += many * 3) { base[i] += k * move[o]; base[i + 1] += k * move[o + 1]; base[i + 2] += k * move[o + 2]; } }
    const bones = this.bones.map((b, l) => b.map((p, n) => p.map((v, d) => v + much.reduce((t, k, w) => t + k * to[l][n][w][d], 0))));
    return new Figure(null, null, { ...this, base, bones, along: null, middles: null });
  }

  #p(v, i) { return [v[i * 3], v[i * 3 + 1], v[i * 3 + 2]]; }

  /// How far along its limb each point is, and where the middle of the limb is there.
  get #alongs() {
    return this.along ??= this.bones.map(([a, b, c], l) => {
      const v = this.base, W = this.weights, out = new Float32Array(this.count * 4), [ax, ay, az] = a, [bx, by, bz] = b, [ux, uy, uz] = sub(b, a), [wx, wy, wz] = sub(c, b), uu = ux * ux + uy * uy + uz * uz, ww = wx * wx + wy * wy + wz * wz;
      for (let i = 0, n = this.count; i < n; i++) {
        if (!W[i * 4 + l]) continue;
        const x = v[i * 3], y = v[i * 3 + 1], z = v[i * 3 + 2], first = ((x - ax) * ux + (y - ay) * uy + (z - az) * uz) / uu, second = ((x - bx) * wx + (y - by) * wy + (z - bz) * wz) / ww, o = i * 4;
        if (first + second > 1) {  // past the joint's bisector, near enough
          const k = Math.max(second, 0);
          out[o] = 1 + k; out[o + 1] = bx + wx * k; out[o + 2] = by + wy * k; out[o + 3] = bz + wz * k;
        } else {
          const k = Math.min(first, 1);
          out[o] = k; out[o + 1] = ax + ux * k; out[o + 2] = ay + uy * k; out[o + 3] = az + uz * k;
        }
      }
      return out;
    });
  }

  // MARK: Fitting

  /// This figure shaped like one person, for shape(). `sizes`: one check-in's sizes in cm, or those of two being compared:
  /// they get one shape between them, as how someone stands isn't a change in size. `looks`: [{front, side}], the outlines of one or more
  /// check-ins. What isn't known, or looks wrong, stays as it is in the standard figure.
  fitted({ looks = [], sizes = [], heightCm }) {
    const front = together(looks.map(l => (l?.front?.length ? readFront(rowsOf(l.front)) : null)));
    const side = together(looks.map(l => (l?.side?.length ? readSide(rowsOf(l.side)) : null)));
    const all = sizes.map(filled), known = Object.fromEntries(NAMES.flatMap(k => { const v = all.map(s => s[k]).filter(Boolean); return v.length ? [[k, mean(v)]] : []; }));
    let f = this.coarse.#alike(known, all, heightCm, front, side, looks.length);
    if (front) f = f.#standing(front, side);
    if (front && side) f = f.#curved(known, heightCm, front, side, looks.length);
    f.own = !!(front && side);
    // How far a wider trunk pushes out the arms and the legs is part of the one shape too: an arm that only moved isn't bigger or smaller.
    f.start = f.#scales(known, heightCm, 0.003);
    f.carry = this.#carried(f.start);
    return f.#finer();
  }

  /// First the ways people differ: as much of each as explains the sizes and the outlines best, without going further from
  /// the standard than they make it.
  #alike(known, all, heightCm, front, side, photos) {
    if (!this.ways) return this;
    const n = this.ways.many;
    // How much everything that can be read changes with each way. The same for everyone, so it's worked out once.
    const mine = this.reads ??= this.#simple(), each = this.changes ??= Array.from({ length: n }, (_, w) => { const r = this.#mixed(Array.from({ length: n }, (_, i) => +(i === w))).#simple(); return Object.fromEntries(Object.entries(r).map(([k, v]) => [k, v.map((x, i) => x - mine[k][i])])); });
    let much = Array(n).fill(0), f = this, likely = null;
    for (let round = 0; round < 2; round++) {
      const now = f.#simple(), look = front && readFront(f.#rows(0));
      // The last unknown: clothes make an outline bigger all over.
      const a = Array.from({ length: n + 1 }, (_, i) => Array.from({ length: n + 1 }, (_, j) => (i === j ? (i < n ? 1 : 625) : 0))), b = [...much.map(v => -v), 0];
      const A0 = a.map(r => [...r]), B0 = [...b];
      const add = (off, off1, usual, clothes = 0) => {  // off: how far off, in the same unit as `usual`, how far off is normal
        if (!Number.isFinite(off)) return;
        const w = 1 / (usual * usual * (1 + (off / usual / 2.5) ** 2)), j = [...each.map(off1), clothes];  // what's far off counts less: it's probably wrong
        for (let i = 0; i <= n; i++) { b[i] += w * j[i] * off; for (let k = 0; k <= n; k++) a[i][k] += w * j[i] * j[k]; }
      };
      if (side) STEPS.forEach((y, i) => { if ((y > 0.19 && y < 0.41) || (y > 0.56 && y < 0.86)) add(side.ahead[i] - side.back[i] - now.depth[i], e => e.depth[i], y < 0.63 ? 0.02 : 0.012, now.depth[i]); });
      if (front) {
        STEPS.forEach((y, i) => add(front.width[i] - look.width[i], e => e.width[i], 0.012, now.width[i]));
        // Clothes and stance move the crotch by several cm from photo to photo.
        add(front.crotch - look.crotch, e => e.high[0], Math.hypot(0.012, 0.025 / Math.sqrt(photos)));
        add(front.shoulders - look.shoulders, e => e.high[1], 0.01);
      }
      // Sizes last: each is first compared with what all but that one say (left and right together, as they're taped the same way).
      const size = (k, i, cm) => add(cm / heightCm - now.size[i], e => e.size[i], 0.015 * now.size[i]);
      const A = a.map(r => [...r]), B = [...b], sure = new Set(NAMES.filter(k => known[k]).map(spot));
      const back = (A, B) => A.forEach((r, i) => { a[i] = [...r]; b[i] = B[i]; });
      const others = one => NAMES.filter(k => known[k] && sure.has(spot(k)) && spot(k) !== one);
      // How far off `one` is from what's said of it ({place: cm}). 1: as far as is believed.
      const off = is => ({ is, off: Math.max(...Object.keys(is).flatMap(k => all.map(s => (s[k] ? Math.abs(s[k] / is[k] - 1) / far(k) : 0)))) });
      const only = (one, f) => Object.fromEntries(NAMES.flatMap((k, i) => (known[k] && spot(k) === one ? [[k, f(i) * heightCm]] : [])));
      // What the other sizes say it is, together with what's in A and B.
      const said = (one, A, B) => {
        back(A, B);
        for (const k of others(one)) size(k, NAMES.indexOf(k), known[k]);
        const by = solved(a, b);
        return off(only(one, i => now.size[i] + each.reduce((t, e, w) => t + e.size[i] * by[w], 0)));
      };
      // What it is when this is the standard figure, only bigger or smaller.
      const scaled = one => { const by = usual(others(one).map(k => known[k] / heightCm / mine.size[NAMES.indexOf(k)])); return off(only(one, i => mine.size[i] * by)); };
      likely = {};
      // Only ever one: when more don't fit, this is someone who's built differently. Any one of these is enough to believe a size: the
      // outlines and the other sizes, the other sizes alone (the outline may be bad), or the same share as the others. Only
      // limbs are doubted: how big a stomach is can't be told from the rest.
      const doubted = () => {
        let worst = { off: 1 };
        if (sure.size > 3) for (const one of sure) {
          if (PLACES[one]) continue;
          let s = scaled(one);
          for (const [A1, B1] of front ? [[A0, B0], [A, B]] : [[A0, B0]]) if (s.off > worst.off) { const t = said(one, A1, B1); if (t.off < s.off) s = t; }
          if (s.off > worst.off) worst = { ...s, one };
        }
        return worst;
      }, worst = doubted();
      likely = {};
      if (worst.one) { sure.delete(worst.one); if (!doubted().one) likely = worst.is; }
      back(A, B);
      const drawn = f.#drawn(known, heightCm, likely);
      NAMES.forEach((k, i) => { if (known[k]) size(k, i, drawn[k]); });
      const by = solved(a, b);
      much = much.map((v, i) => limit(v + by[i], 3.2));
      f = this.#mixed(much);
    }
    f.likely = likely;
    return f;
  }

  /// The sizes to draw. One that's far from what the outlines and all the other sizes say was most likely taped somewhere else, such as
  /// at the very top of the leg: the figure goes on towards it ever more slowly, and never further than MORE beyond `most`.
  #drawn(sizes, heightCm, likely = this.likely) {
    if (!likely) return sizes;
    return Object.fromEntries(Object.entries(sizes).map(([k, cm]) => {
      const is = likely[k] ?? cm, off = cm / is - 1, over = Math.abs(off) - most(k);
      return [k, over > 0 ? is * (1 + Math.sign(off) * (most(k) + MORE * over / (over + MORE))) : cm];
    }));
  }

  /// Where the legs part, also when they touch further down.
  #crotch(v) {
    const E = this.cuts.body;
    let low = 1;
    for (let i = 0; i < E.length; i += 2) { const a = E[i] * 3, b = E[i + 1] * 3; if ((v[a] > 0) !== (v[b] > 0)) { const y = Math.min(v[a + 1], v[b + 1]); if (y > 0.3 && y < low) low = y; } }
    return low;
  }

  /// What's quick to measure on the figure itself, without the arms.
  #simple() {
    const e = this.#extents(this.base);
    return { size: NAMES.map(k => this.size(this.base, k, 1)), depth: e.map(s => s.depth), width: e.map(s => s.width), high: [this.#crotch(this.base), this.bones[0][0][1]] };
  }

  /// Where the figure is body in each row, from the front (axis 0) or from the side (axis 2, without the arms).
  #rows(axis) {
    // Each row is a line of small boxes. A triangle covers a few, and keeps its exact ends in the first and last.
    const rows = [], T = this.tris, v = this.base, W = this.weights; 
    open.fill(0); lo.fill(9); hi.fill(-9);
    for (let t = 0; t < T.length; t += 3) {
      if (axis && W[T[t] * 4] + W[T[t] * 4 + 1] >= 90) continue;
      const a = T[t] * 3, b = T[t + 1] * 3, c = T[t + 2] * 3, ya = v[a + 1], yb = v[b + 1], yc = v[c + 1], xa = v[a + axis], xb = v[b + axis], xc = v[c + axis];
      for (let n = Math.max(Math.ceil(Math.min(ya, yb, yc) / ROW), 0), most = Math.max(ya, yb, yc); n < ROWS && n * ROW <= most; n++) {
        const y = n * ROW;
        let from = 9, to = -9;
        if ((ya > y) !== (yb > y)) { const x = xa + (xb - xa) * (y - ya) / (yb - ya); from = to = x; }
        if ((yb > y) !== (yc > y)) { const x = xb + (xc - xb) * (y - yb) / (yc - yb); if (x < from) from = x; if (x > to) to = x; }
        if ((yc > y) !== (ya > y)) { const x = xc + (xa - xc) * (y - yc) / (ya - yc); if (x < from) from = x; if (x > to) to = x; }
        if (to < from) continue;
        const o = n * (MANY + 1), p = o + Math.min(Math.max(((from + 0.512) * 1000) | 0, 0), MANY - 1), q = o + Math.min(Math.max(((to + 0.512) * 1000) | 0, 0), MANY - 1);
        open[p]++; open[q + 1]--;
        if (from < lo[p]) lo[p] = from;
        if (to > hi[q]) hi[q] = to;
      }
    }
    for (let n = 0; n < ROWS; n++) {
      const r = [];
      for (let i = n * (MANY + 1), end = i + MANY, deep = 0, from = 0; i <= end; i++) {
        const was = deep;
        deep += open[i];
        if (!was && deep) from = lo[i]; else if (was && !deep) r.push([from, hi[i - 1]]);
      }
      rows.push(r);
    }
    return rows;
  }

  /// Then how they stand and what the ways leave over: shoulders, neck and head, how far the arms are out and how wide the legs stand.
  /// Each only as far as people really differ: more than that is a bad outline.
  #standing(front, side) {
    let f = this;
    const off = (theirs, mine, most, far = most * 2.5) => { const d = theirs - mine; return Number.isFinite(d) && Math.abs(d) < far ? limit(d, most) : 0; };
    const ratio = (theirs, mine, most, far) => Math.exp(off(Math.log(theirs), Math.log(mine), most, far));
    // Arms first: how they hang has a say in how wide the shoulders look.
    let seen = readFront(f.#rows(0));
    const arm = off(front.arm, seen.arm, 0.25, 0.5);
    if (arm) { f = f.#turnedArms(arm); seen = readFront(f.#rows(0)); }
    const where = f.#rows(2), now = { front: seen, side: readSide(where) };
    const raise = off(front.shoulders, now.front.shoulders, 0.02, 0.06), broad = off(front.broad, now.front.broad, 0.03, 0.08) / 2;
    const chin = off(side?.chin, now.side?.chin, 0.02, 0.03) * 0.6, c = now.side?.chin || 0.875, head = (1 - c - chin) / (1 - c);
    // Heads and necks differ less than hair and collars make it look, so they go most of the way, not all. Hair never makes a head smaller.
    const near1 = v => Math.min(Math.max(v, 0.96), 1.03);  // a face stretched any further looks odd
    const headWide = near1(Math.sqrt(ratio(front.headWide, now.front.headWide, 0.12, 0.3)) / Math.sqrt(head)), headDeep = near1(Math.sqrt(ratio(side?.headDeep, now.side?.headDeep, 0.12, 0.3)) / Math.sqrt(head));
    const neckWide = ratio(front.neckWide, now.front.neckWide, 0.15, 0.25) ** 0.6, neckDeep = ratio(side?.neckDeep, now.side?.neckDeep, 0.15, 0.25) ** 0.6;
    const up = table(y => between([[0.62, 0], [0.80, raise], [0.84, raise], [c, chin], [1, 0]], y));
    const out = table(y => between([[0.70, 0], [0.80, broad], [0.83, broad], [0.86, 0]], y)), skull = table(y => between([[c - 0.03, 0], [c + 0.005, 1]], y));
    const neck = table(y => between([[0.82, 0], [0.845, 1], [c - 0.025, 1], [c - 0.003, 0]], y));
    const centreAt = y => { const r = row(where, y).find(s => wide(s) > 0.02); return r ? centre(r) : 0; };
    const nape = centreAt(c - 0.03), face = centreAt(0.94), mid = table(y => between([[c - 0.03, nape], [c + 0.005, face]], y));
    f = f.#moved(([x, y, z], w) => {
      const a = w[0] + w[1], s = skull(y), k = neck(y), sx = 1 + s * (head * headWide - 1) + k * (neckWide - 1), sz = 1 + s * (head * headDeep - 1) + k * (neckDeep - 1);
      if (a >= 1) return [x + Math.sign(x) * broad, y + raise, z];  // arms go with the shoulders, and keep their length
      const o = mid(y), side = limit(x / 0.08, 1), rest = [x * sx + side * out(y), y + up(y), o + (z - o) * sz];
      return [rest[0] + a * (x + side * broad - rest[0]), rest[1] + a * (y + raise - rest[1]), rest[2] + a * (z - rest[2])];
    });
    return Number.isFinite(front.hand) ? f.#bentArms(front.hand) : f;
  }

  /// With the hands as low as they are in the outline: a third of it is how long the arms are, and the rest is the elbows, which bend forwards.
  #bentArms(low) {
    let f = this;
    const tip = f => { let y = 1; for (let i = 0; i < f.count; i++) if (f.weights[i * 4] + f.weights[i * 4 + 1] > 200) y = Math.min(y, f.base[i * 3 + 1]); return y; };
    const top = this.bones[0][0][1], now = tip(this), long = 1 - limit((low - now) / 3 / (top - now), 0.04);
    f = f.#moved((p, w) => { const l = w[0] > w[1] ? 0 : 1, o = this.bones[l][0], k = 1 + w[l] * (long - 1); return p.map((v, d) => o[d] + (v - o[d]) * k); });
    const [, e, h] = f.bones[0], down = e[1] - tip(f), ahead = (h[2] - e[2]) * down / (e[1] - h[1]), is = Math.atan2(ahead, down);
    const by = Math.min(Math.max(Math.acos(limit((e[1] - low) / Math.hypot(down, ahead), 1)) - is, -Math.max(is, 0)), 0.5);
    const at = f.bones.slice(0, 2).map(([a, b, c]) => ({ o: b, n: unit(unit(sub(b, a)).map((v, d) => v + unit(sub(c, b))[d])) }));
    return f.#moved((p, w) => {
      const l = w[0] > w[1] ? 0 : 1, { o, n } = at[l], d = sub(p, o), t = Math.min(Math.max(dot(d, n) / 0.06 + 0.5, 0), 1), k = w[l] * t * t * (3 - 2 * t);
      if (!k) return p;
      const a = by * k, cos = Math.cos(a), sin = Math.sin(a);
      return [p[0], o[1] + d[1] * cos + d[2] * sin, o[2] + d[2] * cos - d[1] * sin];
    });
  }

  /// With both arms turned outwards at the shoulder by this much.
  #turnedArms(by) {
    const [r, l] = [this.bones[0][0], this.bones[1][0]];
    return this.#moved((p, w) => {
      for (const [o, k] of [[r, -by * w[0]], [l, by * w[1]]]) {
        if (!k) continue;
        const x = p[0] - o[0], y = p[1] - o[1], c = Math.cos(k), s = Math.sin(k);
        p = [o[0] + x * c - y * s, o[1] + x * s + y * c, p[2]];
      }
      return p;
    });
  }

  /// Last, with the sizes as they are: where the body is from front to back (`forward`: posture), how deep it is for its
  /// width (`deep`: a stomach, a flat back), how full it is between the places with a size (`full`), and where the legs are (`apart`).
  #curved(known, heightCm, front, side, photos) {
    let f = new Figure(null, null, { ...this });
    const zero = STEPS.map(() => 0), fields = { forward: zero, deep: zero, full: zero, apart: zero, leg: zero };
    let broad = 0, fork = 0, raise = 0, oval = 0;
    const plain = this.#extents(this.base), [halfX, halfZ, midZ] = [e => e.width / 2, e => e.depth / 2, e => e.middle].map(g => along(plain.map(g)));
    const within = STEPS.map(y => between([[0.45, 0], [0.50, 1], [0.84, 1], [0.88, 0]], y));  // only the trunk
    const high = STEPS.map(y => between([[0.72, 0], [0.78, 1]], y));  // from the chest up the arms are in the way, so there's only the depth
    // The size least sure of all is the one at the top of the hips. When it doesn't fit the outline, the depth does and the width gives
    // way: less deep there than above and below would show as a hollow.
    // Older check-ins don't have that size at all: then both are as in the outline.
    const yields = STEPS.map(y => between([[0.50, 0], [0.54, 1], [0.58, 1], [0.62, 0]], y));
    const made = () => new Figure(null, null, { ...this, start: f.start, fields: { ...Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, along(v)])), fork: forked(fork), broad, raise, halfX, halfZ, midZ, oval: table(y => oval * between([[0.48, 0], [0.54, 1], [0.58, 1], [0.64, 0]], y)), lift: table(y => raise * between([[0.68, 0], [0.80, 1], [0.84, 1], [0.88, 0]], y)), out: table(y => broad * between([[0.70, 0], [0.80, 1], [0.83, 1], [0.86, 0]], y)) } });
    for (let round = 0; round < 2; round++) {
      f.start = f.#scales(known, heightCm, 0.003);
      const shaped = f.#build(new Float32Array(this.base.length), f.start, 1), e = f.#extents(shaped), at = (v, y) => between(STEPS.map((s, i) => [s, v[i]]), y);
      // The legs stand where the figure's do.
      const legs = STEPS.flatMap((y, i) => (y > 0.15 && y < 0.41 && Number.isFinite(side.back[i]) ? [(side.back[i] + side.ahead[i]) / 2 - e[i].middle] : []));
      if (legs.length < 5) break;
      const home = mean(legs), from = (v, i, k) => v[i] - home - (e[i].middle + k * e[i].depth / 2);
      // At the ankles the far foot makes the outline wider.
      const back = bridged(STEPS.map((y, i) => (y < 0.19 ? NaN : from(side.back, i, -1))));
      // Hands hang in front of the thighs and hips, so the front there comes from above and below. But the size round them is
      // known, so wider than the figure also means less deep: halfway between the two. And never further out than what's seen.
      const seen = STEPS.map((y, i) => (y < 0.19 ? NaN : from(side.ahead, i, 1))), thick = i => back[i] - limit(front.width[i] - e[i].width, 0.02);
      const above = bridged(STEPS.map((y, i) => (y < 0.41 || y > 0.63 ? seen[i] : y < 0.56 ? NaN : Number.isFinite(thick(i)) ? Math.min(seen[i], thick(i) + 0.02) : seen[i])));
      const ahead = smooth(above.map((v, i) => (STEPS[i] > 0.41 && STEPS[i] < 0.56 ? Math.min(Number.isFinite(thick(i)) ? v + (thick(i) - v) * (1 - yields[i]) / 2 : v, Number.isFinite(seen[i]) ? seen[i] : v) : v)));
      const ratio = STEPS.map((_, i) => [Math.log(Math.max(e[i].depth + ahead[i] - back[i], 0.3 * e[i].depth) / e[i].depth), front.width[i] > 0.7 * e[i].width && front.width[i] < 1.4 * e[i].width ? Math.log(front.width[i] / e[i].width) : NaN]);
      const gives = ratio.map(([d, w], i) => (round && known.highHips && Number.isFinite(w) ? w - yields[i] * (d * e[i].depth / e[i].width + w)
        : !known.highHips && yields[i] ? Math.min(w, 0.05) : w));  // much wider than between the waist and the hips is a hand
      const deep = bridged(ratio.map(([d], i) => d - gives[i])), full = bridged(ratio.map(([d, w], i) => (d + (known.highHips ? w : gives[i])) / 2));
      // What doesn't fit at a place with a size stays, as the size counts there. Without one the outline does.
      const sizes = ['hips', 'highHips', 'waist', 'chest'].map(k => [PLACES[k].at, k !== 'highHips' || known.highHips ? at(full, PLACES[k].at) : 0]);
      const mix = (i, low, top) => within[i] * ((1 - high[i]) * low + high[i] * top), add = (k, v, most) => { fields[k] = fields[k].map((x, i) => limit(x + v[i], most)); };
      add('forward', smooth(ahead.map((a, i) => (a + back[i]) / 2)), 0.06);
      add('deep', smooth(STEPS.map((_, i) => mix(i, deep[i], ratio[i][0]))), 0.35);
      add('full', smooth(STEPS.map((y, i) => mix(i, full[i] - between(sizes, y), ratio[i][0] / 2))), 0.12);
      const mine = readFront(new Figure(null, null, { ...this, base: shaped }).#rows(0));
      // Where the legs touch, how far apart they are comes from their outsides.
      const legsOff = STEPS.map((y, i) => (Number.isFinite(front.apart[i] - mine.apart[i]) ? front.apart[i] - mine.apart[i] : front.both[i] - mine.both[i]));
      // Legs are straight, so the whole leg leans in or out: small bends in the outline are clothes, or a foot.
      const stance = legsOff.flatMap((d, i) => (Number.isFinite(d) && STEPS[i] > 0.13 ? [[STEPS[i], d]] : []));
      if (stance.length > 5) {
        const my = mean(stance.map(q => q[0])), mx = mean(stance.map(q => q[1])), lean = stance.reduce((t, [y, d]) => t + (y - my) * (d - mx), 0) / (stance.reduce((t, [y]) => t + (y - my) ** 2, 0) + 0.01);
        add('apart', STEPS.map(y => (mx + lean * (y - my)) * between([[0.38, 1], [0.54, 0]], y)), 0.045);
      }
      // How thick they are between the sizes.
      add('leg', smooth(bridged(STEPS.map((y, i) => (y < 0.13 ? 0 : y > 0.43 ? 0 : Math.log(front.thick[i] / mine.thick[i]))))), 0.12);
      // The shoulders once more: the sizes have moved the arms.
      const d = (front.broad - mine.broad) / 2;
      if (Math.abs(d) < 0.05) broad = limit(broad + d, 0.025);
      // How high they are, now that they're that wide.
      const higher = front.shoulders - mine.shoulders;
      if (Math.abs(higher) < 0.05) raise = limit(raise + higher, 0.02);
      // And where the legs part. In an outline that's where they touch, which is never above where they really part.
      const up = front.crotch - mine.crotch, most = front.crotch - f.#crotch(shaped);
      if (Math.abs(up) < 0.06) fork = limit(fork + (up > 0 ? Math.max(Math.min(up, most), 0) : Math.max(up, Math.min(most, 0))) * agreed(photos), 0.03);
      f = made();
    }
    // body.js works that size out as an oval as wide and as deep as the outline, and bodies are a little squarer than that: as drawn
    // they'd be too thin for it. So first the corners go off (`oval`, 0 to 1). Then what's left of a hollow from front to back, unless
    // the outline has one too: deeper makes it less wide, as the size round it stays.
    for (let round = 0; known.highHips && round < 4; round++) {
      f.start = f.#scales(known, heightCm, 0.003);
      const e = f.#extents(f.#build(new Float32Array(this.base.length), f.start, 1)), d = e.map(s => s.depth);
      const less = d.map((v, i) => {
        if (STEPS[i] < 0.49 || STEPS[i] > 0.63) return 0;
        let flat = v;
        for (let a = 1; a < 4; a++) for (let b = 1; b < 4; b++) flat = Math.max(flat, d[i - a] + (d[i + b] - d[i - a]) * a / (a + b));
        const theirs = side.ahead[i] - side.back[i];
        return Math.log(Math.max(Math.min(flat, Number.isFinite(theirs) ? theirs : flat), v) / v) * (1 + v / e[i].width);
      });
      const thin = mean(STEPS.flatMap((y, i) => (y > 0.53 && y < 0.59 ? [(less[i] / (1 + d[i] / e[i].width) + (Number.isFinite(front.width[i]) ? limit(Math.log(front.width[i] / e[i].width), 0.1) : 0)) / 2] : [])));
      if (thin > 0.005 && oval < 1 && round < 2) { oval = Math.min(oval + thin * 20, 1); f = made(); continue; }
      if (Math.max(...less) < 0.01) break;
      fields.deep = fields.deep.map((v, i) => limit(v + less[i], 0.5));
      f = made();
    }
    return f;
  }

  /// A figure's depth, its middle, and its width at each step, without the arms.
  #extents(v) {
    const E = this.cuts.body, n = STEPS.length, x0 = new Float32Array(n).fill(9), x1 = new Float32Array(n).fill(-9), z0 = new Float32Array(n).fill(9), z1 = new Float32Array(n).fill(-9);
    for (let i = 0; i < E.length; i += 2) {
      const a = E[i] * 3, b = E[i + 1] * 3, p = v[a + 1], q = v[b + 1], lo = p < q ? p : q, hi = p < q ? q : p;
      for (let k = Math.max(Math.floor((lo - 0.1) / 0.02) + 1, 0); k < n && 0.1 + k * 0.02 <= hi; k++) {
        const m = (0.1 + k * 0.02 - p) / (q - p), x = v[a] + (v[b] - v[a]) * m, z = v[a + 2] + (v[b + 2] - v[a + 2]) * m;
        if (x < x0[k]) x0[k] = x;
        if (x > x1[k]) x1[k] = x;
        if (z < z0[k]) z0[k] = z;
        if (z > z1[k]) z1[k] = z;
      }
    }
    return STEPS.map((_, k) => ({ width: x1[k] - x0[k], depth: z1[k] - z0[k], middle: (z0[k] + z1[k]) / 2 }));
  }

  // MARK: Sizes

  /// The figure with these sizes (cm) at this height: positions in cm, feet at 0.
  shape(known, heightCm) { return this.#build(new Float32Array(this.count * 3), this.#scales(known, heightCm), heightCm); }

  /// How much wider each place has to be for these sizes.
  #scales(known, heightCm, close = 0.0005) {
    const sizes = this.#drawn(filled(known), heightCm), scale = { ...(this.start || Object.fromEntries(NAMES.map(k => [k, 1]))) };
    // One without the top of the hips has it between the waist and the hips, like the one it's compared with.
    const top = this.start ? 2 * this.start.highHips / (this.start.waist + this.start.hips) : 1;
    const { some } = this.cuts ??= this.#edges(0.04), v = new Float32Array(this.count * 3);
    // Parts next to each other share a little, so it takes a few rounds, with only the points round the cuts.
    for (let n = 0; n < 7; n++) {
      this.#build(v, scale, heightCm, some);
      let off = 0;
      for (const k of NAMES) if (sizes[k]) { const by = sizes[k] / this.size(v, k, heightCm); scale[k] *= by; off = Math.max(off, Math.abs(by - 1)); }
      if (!sizes.highHips) scale.highHips = top * (scale.waist + scale.hips) / 2;
      for (const side of ['Right', 'Left']) if (!sizes[`forearm${side}`]) scale[`forearm${side}`] = scale[`upperArm${side}`];
      if (off < close) break;
    }
    return scale;
  }

  /// A wider trunk carries the arms out with it, and wider hips the top of the legs.
  #carried(s) { return { arm: (s.chest - 1) * 0.07, hip: (s.hips - 1) * Math.abs(this.bones[2][0][0]) }; }

  #build(out, s, heightCm, some = null) {
    // From one place to the next, without steps. Above the chest it goes back to the figure's own.
    const torso = flowing([[0.44, s.hips], ...['hips', 'highHips', 'waist', 'chest'].map(k => [PLACES[k].at, s[k]]), [0.80, 1 + (s.chest - 1) * 0.6], [0.87, 1]]), shoulder = 1 + (s.chest - 1) * 0.6;
    // A limb is mostly muscle and fat in its thick parts, and bone at the joints: those change less.
    // The top goes along with the trunk, so that one that grew next to one that shrank has no edge between them.
    const part = (up, low, top) => flowing([[0, top], [0.43, up], [0.57, up], [1, 1 + (up + low - 2) * 0.3], [1.2, low], [1.4, low], [2, 1 + (low - 1) * 0.3]], 2);
    const limbs = [part(s.upperArmRight, s.forearmRight, shoulder), part(s.upperArmLeft, s.forearmLeft, shoulder), part(s.thighRight, s.calfRight, s.hips), part(s.thighLeft, s.calfLeft, s.hips)];
    // Hands and feet are a little bigger on a bigger body, all over.
    const ends = [s.forearmRight, s.forearmLeft, s.calfRight, s.calfLeft].map(k => (k - 1) * 0.15);
    const own = this.#carried(s), { arm, hip } = this.carry || own, armTop = own.arm - arm, hipTop = own.hip - hip, ankle = this.bones[2][2][1], top = this.bones[2][0][1];
    const { base, weights: W, fields } = this, along = this.#alongs, n = some ? some.length : this.count, mid = fields && this.#middle;
    for (let c = 0; c < n; c++) {
      const i = some ? some[c] : c, a = i * 4, x = base[i * 3], y = base[i * 3 + 1], z = base[i * 3 + 2];
      let rest = 1, X = x, Y = y, Z = z, arms = 0;
      for (let l = 0; l < 4; l++) {
        if (!W[a + l]) continue;
        const w = W[a + l] / 255, m = along[l], t = m[a], side = l & 1 ? 1 : -1;
        rest -= w;
        const k = w * (limbs[l](t) * (fields && l > 1 ? 1 + fields.leg(y) : 1) - 1), u = Math.min(Math.max((t - 1.9) / 0.25, 0), 1), end = u * u * (3 - 2 * u), e = this.bones[l][2], g = end * w * ends[l], r = (1 - end) * k;
        // From the wrist or ankle on, evenly round that joint, with the soles on the floor.
        X += r * (x - m[a + 1]) + g * (x - e[0]); Y += r * (y - m[a + 2]) + (l < 2 ? g * (y - e[1]) : 0); Z += r * (z - m[a + 3]) + g * (z - e[2]);
        // What one of two bodies has more or less of that fades out along the limb.
        const f = t < 0.5 ? (1 - t * 2) * (1 - t * 2) * (1 + 4 * t) : 0;
        if (l < 2) { arms += w; X += side * w * (arm + f * armTop + (fields ? fields.broad : 0)); } else X += side * w * (f * hipTop + hip * Math.min(Math.max((y - ankle) / (top - ankle), 0), 1) + (fields ? fields.apart(y) : 0));
      }
      if (rest < 0) rest = 0;
      // Where the sizes are taken doesn't go along when the crotch moves.
      const fork = fields ? fields.fork(y) : 0, to = y + fork, k = rest * (torso(to) - 1);
      X += k * x; Z += k * z;
      const oval = fields ? rest * fields.oval(to) : 0;
      if (oval) {
        // What's outside an oval as wide and as deep as the body there goes in towards it.
        const m = fields.midZ(y), r = Math.hypot(x / fields.halfX(y), (z - m) / fields.halfZ(y));
        if (r > 1) { const by = oval * (1 / r - 1) * torso(to); X += by * x; Z += by * (z - m); }
      }
      if (fields) X += rest * fields.out(to) * Math.min(Math.max(x / 0.08, -1), 1);
      if (fields) {
        // Deeper and narrower by the same share, round the middle of the body: the sizes stay with `s`.
        const deep = rest * fields.deep(to) / 2, full = rest * fields.full(to), m = mid(to);
        X *= Math.exp(full - deep); Z = m + (Z - m) * Math.exp(full + deep);
        Z += (1 - arms) * fields.forward(to) + arms * fields.forward(0.8);  // arms go with the shoulders
      }
      if (fields) Y += (1 - arms) * (fork + fields.lift(y)) + arms * fields.raise;
      out[i * 3] = X * heightCm; out[i * 3 + 1] = Y * heightCm; out[i * 3 + 2] = Z * heightCm;
    }
    return out;
  }

  /// The middle of the body from front to back, by height.
  get #middle() {
    if (this.middles) return this.middles;
    if (this.coarse) return this.middles = this.coarse.#middle;
    const e = this.#extents(this.base);
    return this.middles = along(e.map(s => s.middle));
  }

  /// The edges that can come near each place's cut (within `by` of it), two points each, and those of the whole body without the arms
  /// (`body`). `some`: all the points near a cut.
  #edges(by) {
    const W = this.weights, T = this.tris, v = this.base, n = this.count, near = new Uint16Array(n), out = NAMES.map(() => []), body = [], all = [];
    const planes = NAMES.map((k, p) => { const { o, n: [a, b, c] } = this.#plane(k); return { limb: PLACES[k].limb ?? -1, bit: 1 << p, a, b, c, at: o[0] * a + o[1] * b + o[2] * c }; });
    const mark = (i, { a, b, c, at, bit }) => { const d = v[i * 3] * a + v[i * 3 + 1] * b + v[i * 3 + 2] * c - at; if (d < by && d > -by) near[i] |= bit; };
    const ofLimb = [-1, 0, 1, 2, 3].map(l => planes.filter(p => p.limb === l));
    for (let i = 0; i < n; i++) {
      if (W[i * 4] + W[i * 4 + 1] < 90) for (const p of ofLimb[0]) mark(i, p);
      for (let l = 0; l < 4; l++) if (W[i * 4 + l] > 128) for (const p of ofLimb[l + 1]) mark(i, p);
    }
    // An edge is in two triangles, once in each direction: one of them will do.
    for (let t = 0; t < T.length; t++) {
      const a = T[t], b = T[t % 3 === 2 ? t - 2 : t + 1];
      if (a > b) continue;
      const m = near[a] & near[b];
      if (m) for (let p = 0; p < out.length; p++) if (m >> p & 1) out[p].push(a, b);
      if (!this.coarse && W[a * 4] + W[a * 4 + 1] < 90 && W[b * 4] + W[b * 4 + 1] < 90) body.push(a, b);
    }
    for (let i = 0; i < n; i++) if (near[i]) all.push(i);
    return { ...Object.fromEntries(NAMES.map((k, p) => [k, Uint16Array.from(out[p])])), body: Uint16Array.from(body), some: Uint16Array.from(all) };
  }

  /// Where a cut is, the person 1 tall: a point and the way it faces.
  #plane(part) {
    const { limb, at } = PLACES[part];
    if (limb === undefined) return { o: [0, at, 0], n: [0, 1, 0] };
    const [a, b, c] = this.bones[limb], k = at > 1 ? at - 1 : at, [s, e] = at > 1 ? [b, c] : [a, b];
    return { o: s.map((x, i) => x + (e[i] - x) * k), n: unit(sub(e, s)) };
  }

  /// The cut a tape would follow: {ring: [[x, y] in cm], middle, across}.
  cut(v, part, heightCm) {
    const n = hull(CUT, this.#cross(v, part, heightCm));
    return { ring: Array.from(RING.subarray(0, n), i => [CUT[i * 2], CUT[i * 2 + 1]]), middle: this.#plane(part).o.map(x => x * heightCm) };
  }

  /// How long the tape would be.
  size(v, part, heightCm) {
    const n = hull(CUT, this.#cross(v, part, heightCm));
    let long = 0;
    for (let i = 0; i < n; i++) { const a = RING[i] * 2, b = RING[(i + 1) % n] * 2; long += Math.sqrt((CUT[a] - CUT[b]) ** 2 + (CUT[a + 1] - CUT[b + 1]) ** 2); }
    return long;
  }

  /// Puts where the edges go through a place's cut into CUT, and says how many.
  #cross(v, part, heightCm) {
    const plane = this.#plane(part), n = plane.n, o = plane.o, x = unit(cross(n, [0, 0, 1])), y = cross(x, n), E = (this.cuts ??= this.#edges(0.04))[part];
    const [n0, n1, n2] = n, [x0, x1, x2] = x, [y0, y1, y2] = y, at = dot(o, n) * heightCm, ox = dot(o, x) * heightCm, oy = dot(o, y) * heightCm;
    let many = 0;
    for (let i = 0; i < E.length && many < 4096; i += 2) {
      const a = E[i] * 3, b = E[i + 1] * 3, p = v[a] * n0 + v[a + 1] * n1 + v[a + 2] * n2 - at, q = v[b] * n0 + v[b + 1] * n1 + v[b + 2] * n2 - at;
      if ((p > 0) === (q > 0)) continue;
      const k = p / (p - q), r0 = v[a] + (v[b] - v[a]) * k, r1 = v[a + 1] + (v[b + 1] - v[a + 1]) * k, r2 = v[a + 2] + (v[b + 2] - v[a + 2]) * k;
      CUT[many * 2] = r0 * x0 + r1 * x1 + r2 * x2 - ox; CUT[many++ * 2 + 1] = r0 * y0 + r1 * y1 + r2 * y2 - oy;
    }
    return many;
  }

  normals(v) {
    const n = new Float32Array(v.length), T = this.tris;
    for (let t = 0; t < T.length; t += 3) {
      const [a, b, c] = [T[t], T[t + 1], T[t + 2]], p = this.#p(v, a), m = cross(sub(this.#p(v, b), p), sub(this.#p(v, c), p));
      for (const i of [a, b, c]) for (let d = 0; d < 3; d++) n[i * 3 + d] += m[d];
    }
    for (let i = 0; i < n.length; i += 3) n.set(unit([n[i], n[i + 1], n[i + 2]]), i);
    return n;
  }
}

/// How open to the light each point of a body is, for soft shadows under the chin, arms and between the fingers: how much
/// of what's above its skin it can see (the last of four numbers), and which way the open part lies (the first three).
/// The body is seen from all round as heights on a grid, and a point is hidden from a side when something there is higher.
/// Worked out on the mesh as it is in the file, and spread from there to all the points. Yields after every bit of work, so
/// a slow phone can draw meanwhile. Also gives the shadow on the floor, from the view from below.
function* openness(v, normals, { mesh: { coarse: tris, points, given } }, height, views = 40) {
  const S = 360, k = S / (1.3 * height), count = given.length / 4, sum = new Float32Array(count * 4), all = new Float32Array(count), floor = new Float32Array(S * S);
  const top = new Float32Array(S * S), low = new Float32Array(S * S), X = new Float32Array(count), Y = new Float32Array(count), Z = new Float32Array(count);
  const off = 0.0028 * height;  // starts a little above the skin, or the skin would shade itself
  for (let n = 0; n < views; n++) {
    // Evenly over half a ball: each view also serves for the opposite one. The first is straight up.
    const up = 1 - n / views, a = n * 2.39996, flat = Math.sqrt(1 - up * up), w = [flat * Math.cos(a), up, flat * Math.sin(a)];
    const x = unit(cross(Math.abs(w[1]) > 0.9 ? [0, 0, 1] : [0, 1, 0], w)), y = cross(w, x), mid = y[1] * height / 2;
    for (let i = 0, j = 0; i < count; i++, j += 3) {
      X[i] = (v[j] * x[0] + v[j + 1] * x[1] + v[j + 2] * x[2]) * k + S / 2;
      Y[i] = (v[j] * y[0] + v[j + 1] * y[1] + v[j + 2] * y[2] - mid) * k + S / 2;
      Z[i] = v[j] * w[0] + v[j + 1] * w[1] + v[j + 2] * w[2];
    }
    top.fill(-1e9); low.fill(1e9);
    for (let t = 0; t < tris.length; t += 3) {
      if (t % 4500 === 0) yield;
      const a = tris[t], b = tris[t + 1], c = tris[t + 2], ax = X[a], ay = Y[a], bx = X[b], by = Y[b], cx = X[c], cy = Y[c];
      const area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
      if (!area) continue;
      const y0 = Math.max(Math.ceil(Math.min(ay, by, cy)), 0), y1 = Math.min(Math.floor(Math.max(ay, by, cy)), S - 1);
      const x0 = Math.max(Math.ceil(Math.min(ax, bx, cx)), 0), x1 = Math.min(Math.floor(Math.max(ax, bx, cx)), S - 1);
      for (let q = y0; q <= y1; q++) for (let p = x0; p <= x1; p++) {
        const f = ((p - ax) * (cy - ay) - (q - ay) * (cx - ax)) / area, g = ((bx - ax) * (q - ay) - (by - ay) * (p - ax)) / area;
        if (f < 0 || g < 0 || f + g > 1) continue;
        const z = Z[a] + (Z[b] - Z[a]) * f + (Z[c] - Z[a]) * g, i = q * S + p;
        if (z > top[i]) top[i] = z;
        if (z < low[i]) low[i] = z;
      }
    }
    if (!n) for (let i = 0; i < floor.length; i++) floor[i] = low[i] < 1e8 ? Math.max(low[i], 0) : Infinity;
    const soft = 1 / (0.005 * height);
    for (let i = 0, j = 0; i < count; i++, j += 3) {
      if (i % 2000 === 0) yield;
      const nx = normals[j], ny = normals[j + 1], nz = normals[j + 2], c = nx * w[0] + ny * w[1] + nz * w[2], side = c < 0 ? -1 : 1, lit = c * side;
      const px = X[i] + (nx * x[0] + ny * x[1] + nz * x[2]) * off * k, py = Y[i] + (nx * y[0] + ny * y[1] + nz * y[2]) * off * k;
      const p = Math.floor(px), q = Math.floor(py), fx = px - p, fy = py - q;
      if (p < 0 || q < 0 || p > S - 2 || q > S - 2) continue;
      const z = (Z[i] + c * off) * side, map = c < 0 ? low : top, o = q * S + p;
      const free = at => { const d = (map[at] * side - z) * soft; return d < 0 ? 1 : d > 1 ? 0 : 1 - d; };
      const open = lit * ((free(o) * (1 - fx) + free(o + 1) * fx) * (1 - fy) + (free(o + S) * (1 - fx) + free(o + S + 1) * fx) * fy);
      all[i] += lit;
      for (let d = 0; d < 3; d++) sum[i * 4 + d] += open * w[d] * side;
      sum[i * 4 + 3] += open;
    }
    yield;
  }
  for (let i = 0; i < count; i++) {
    const o = i * 4, l = Math.hypot(sum[o], sum[o + 1], sum[o + 2]);
    for (let d = 0; d < 3; d++) sum[o + d] = l > 1e-6 ? sum[o + d] / l : normals[i * 3 + d];
    sum[o + 3] /= all[i] || 1;
  }
  yield;
  // Evened out with the points next to it: there are only so many views.
  let from = sum;
  for (let n = 0; n < 2; n++) {
    const to = new Float32Array(from.length), times = new Float32Array(count).fill(2);
    for (let i = 0; i < to.length; i++) to[i] = from[i] * 2;
    for (let t = 0; t < tris.length; t++) {
      if (t % 9000 === 0) yield;
      const a = tris[t], b = tris[t % 3 === 2 ? t - 2 : t + 1];
      times[a]++;
      for (let d = 0; d < 4; d++) to[a * 4 + d] += from[b * 4 + d];
    }
    for (let i = 0; i < to.length; i++) to[i] /= times[i >> 2];
    from = to;
    yield;
  }
  let open;
  for (let d = 0; d < 4; d++) {
    const one = new Float32Array(count);
    for (let i = 0; i < count; i++) one[i] = Math.min(Math.max(from[i * 4 + d], -1), 1) * 127;
    const all = points(one);
    open ||= new Int8Array(all.length * 4);
    for (let i = 0; i < all.length; i++) open[i * 4 + d] = Math.min(Math.max(Math.round(all[i]), -127), 127);
    yield;
  }
  // The floor: dark and sharp where the feet touch it, faint and wide under the rest.
  const shade = function* (reach, blur, strength) {
    let m = new Float32Array(S * S);
    for (let i = 0; i < m.length; i++) if (floor[i] < Infinity) m[i] = strength * Math.exp(-floor[i] / (reach * height));
    yield;
    for (const [step, next] of [[1, S], [S, 1]]) for (let n = 0; n < 2; n++) {
      const o = new Float32Array(m.length), r = Math.round(blur * S);
      for (let line = 0; line < S; line++) for (let i = -r, run = 0; i < S; i++) {
        if (i + r < S) run += m[line * next + (i + r) * step];
        if (i - r > 0) run -= m[line * next + (i - r - 1) * step];
        if (i >= 0) o[line * next + i * step] = run / (2 * r + 1);
      }
      m = o;
      yield;
    }
    return m;
  };
  const near = yield* shade(0.012, 0.007, 1), mid = yield* shade(0.05, 0.03, 0.8), wide = yield* shade(0.6, 0.085, 0.75), side = S / 2, shadow = new Uint8Array(side * side);
  // Half the size is plenty for something this soft.
  for (let i = 0; i < shadow.length; i++) { const j = (i / side | 0) * 2 * S + i % side * 2; shadow[i] = 255 * (1 - (1 - near[j]) * (1 - mid[j]) * (1 - wide[j])); }
  return { open, shadow, side };
}

/// How much each point moved, evened out over the skin for some 6 cm round it. Point by point it's uneven (a fold moves less
/// than what's next to it), and between two sizes it turns quickly: as colours, that gave blotches and straight edges.
function* spread(moved, { coarse: tris, points, given }, rounds = 50) {
  const count = given.length / 4, share = new Float32Array(count).fill(1);
  for (let t = 0; t < tris.length; t++) share[tris[t]]++;
  for (let i = 0; i < count; i++) share[i] = 1 / share[i];
  let from = moved.slice(0, count), to = new Float32Array(count);
  for (let n = 0; n < rounds; n++) {
    to.set(from);
    for (let t = 0; t < tris.length; t += 3) {
      const a = tris[t], b = tris[t + 1], c = tris[t + 2];
      to[a] += from[b]; to[b] += from[c]; to[c] += from[a];
    }
    for (let i = 0; i < count; i++) to[i] *= share[i];
    [from, to] = [to, from];
    yield;
  }
  const all = points(from);
  yield;
  return all;
}

// The body. It turns in front of fixed lights, like on a turntable: a large soft one up on the left, a weak one from all
// round, and two from behind that draw the edges. Light is added up in linear values and turned into screen values last.
const LENS = 2.7;  // how far the camera is, in body heights: about an 85 mm portrait lens, so near hands don't look big
const VERTEX = `precision highp float;
attribute vec3 p, n; attribute vec4 o; attribute float d, c;
uniform mat3 r; uniform vec3 f; uniform vec4 s; uniform float soft;
varying vec3 N, V; varying vec4 O; varying float D, C;
void main() {
  vec3 e = r * (p - f);
  N = r * n; D = d; C = c; O = mix(vec4(N, 1.), vec4(r * o.xyz, o.w), soft); V = vec3(0., 0., s.w) - e;
  float far = s.w - e.z;
  gl_Position = vec4(e.xy * s.xy, far * 1.95 / s.w - 1.46, far / s.w);
}`;
const PIXEL = `#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying vec3 N, V; varying vec4 O; varying float D, C; uniform float shell, tint; uniform vec3 clay;
const vec3 KEY = vec3(-.62, .58, .53), LEFT = vec3(-.83, .18, -.53), RIGHT = vec3(.80, .28, -.53);
void main() {
  vec3 n = normalize(N), v = normalize(V);
  float face = clamp(dot(n, v), 0., 1.), edge = 1. - face, moved = abs(D), much = abs(C);
  if (shell > .5) {
    if (moved < .05) discard;
    float a = (.05 + .80 * edge * edge) * smoothstep(.05, .5, moved);
    gl_FragColor = vec4(a); return;
  }
  float k = tint * much * much / ((much + .05) * (much + .17));  // stronger for more, and it comes in gently
  vec3 c = mix(clay, C < 0. ? vec3(.018, .30, .56) : vec3(.84, .235, .030), k);
  vec3 way = normalize(O.xyz + n * .001);
  float open = clamp(O.w, 0., 1.);
  // Soft shadow from the big light: how far it's inside the open part of what this point sees.
  float rim = sqrt(1. - open), clear = smoothstep(rim - .65, rim + .30, dot(way, KEY));
  // Light goes a little way into skin and clay, so it reaches round, red furthest.
  vec3 wrap = vec3(.20, .15, .125);
  vec3 big = max((dot(n, KEY) + wrap) / (1. + wrap), 0.) * mix(.12, 1., clear);
  vec3 around = mix(vec3(.088, .078, .070), vec3(.16, .172, .188), .5 + .5 * mix(n, way, .5).y);
  // In a fold, light comes off the skin next to it too, so it's warmer there and never black.
  vec3 fold = open / (1. - c * .75 * (1. - open)); fold *= mix(open, 1., .35);
  float back = max(dot(n, LEFT) + .25, 0.) * .55 + max(dot(n, RIGHT) + .25, 0.) * .85;
  vec3 light = c * (big * vec3(1.55, 1.46, 1.35) + around * fold + back * vec3(.50, .56, .62) * open);
  float fresnel = pow(edge, 4.), shine = pow(max(dot(n, normalize(KEY + v)), 0.), 22.);
  light += shine * .055 * clear + (fresnel * .22 * open) * (.35 + back) * vec3(.9, .97, 1.);
  // Bright parts ease off instead of going flat white.
  light = light * (1. + light * .16) / (1. + light * .62);
  gl_FragColor = vec4(pow(light, vec3(1. / 2.2)) + (fract(sin(dot(gl_FragCoord.xy, vec2(12.99, 78.23))) * 437.58) - .5) / 255., 1.);
}`;
const POOL = 0.6;  // how far the light on the floor reaches, in body heights
// The floor: a pool of light with the body's shadow in it, fading out into the page.
const FLOOR = `precision highp float; attribute vec2 p; uniform mat3 r; uniform vec3 f; uniform vec4 s; uniform float size; varying vec2 P;
void main() { vec3 e = r * (vec3(p.x, 0., p.y) * size - f); float far = s.w - e.z; P = p; gl_Position = vec4(e.xy * s.xy, far * 1.95 / s.w - 1.46, far / s.w); }`;
const SHADE = `#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying vec2 P; uniform sampler2D shadow; uniform float show, dark;
void main() {
  float far = length(P), pool = 1. - smoothstep(0., 1., far); pool *= pool;
  float s = far < 1. ? texture2D(shadow, vec2(-P.x, P.y) * ${(POOL / 1.3).toFixed(5)} + .5).r * dark * (1. - smoothstep(.6, 1., far)) : 0.;
  float noise = (fract(sin(dot(gl_FragCoord.xy, vec2(12.99, 78.23))) * 437.58) - .5) / 255.;
  float a = show * max(s * .85, pool * .20 * (1. - s));
  gl_FragColor = vec4(vec3(.80, .84, .81) * pool * .20 * (1. - s) * show + noise * step(.01, a), a);
}`;
// The tape round the part that was picked.
const TAPE = `precision highp float; attribute vec3 p, n; uniform mat3 r; uniform vec3 f; uniform vec4 s; varying float L;
void main() { vec3 e = r * (p - f); float far = s.w - e.z; L = (r * n).z; gl_Position = vec4(e.xy * s.xy, far * 1.95 / s.w - 1.46, far / s.w); }`;
const GREEN = `precision mediump float; varying float L; void main() { gl_FragColor = vec4(vec3(.25, .86, .50) * (.55 + .45 * max(L, 0.)), 1.); }`;

const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const HOME = { yaw: -0.5, pitch: 0.07 };  // turned a little: it shows depth, and a body seen dead on looks flat

class Viewer {
  constructor(canvas) {
    this.canvas = canvas;
    const gl = this.gl = canvas.getContext('webgl', { antialias: true, alpha: true });
    if (!gl) throw new Error('This browser can’t draw in 3D.');
    Object.assign(this, { ...HOME, zoom: 1, focus: null, show: 'both', soft: 0, paint: 0, spin: 0 });
    this.#start();
    canvas.addEventListener('webglcontextlost', e => { e.preventDefault(); this.ready = false; });
    canvas.addEventListener('webglcontextrestored', () => { this.#start(); if (this.bodies) this.set(...this.bodies); this.tape(this.ring); });
    this.#hands();
    this.sizer = new ResizeObserver(() => { const now = `${canvas.clientWidth} ${canvas.clientHeight}`; if (now !== this.drawn) this.draw(); });
    this.sizer.observe(canvas);
  }

  /// Turning with a finger, the mouse or keys; zooming with two fingers, a trackpad, keys or two quick taps.
  #hands() {
    const c = this.canvas, held = new Map();
    let gap = 0, middle, tap = null, down = null, start;
    const pair = () => { const [a, b] = [...held.values()]; return [Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY), [(a.clientX + b.clientX) / 2, (a.clientY + b.clientY) / 2]]; };
    c.addEventListener('pointerdown', e => {
      this.move = null; this.spin = 0; this.held = true;
      held.set(e.pointerId, e); c.setPointerCapture(e.pointerId);
      down = held.size === 1 ? e : null; start = [this.yaw, this.pitch];
      if (held.size === 2) [gap, middle] = pair();
    });
    const up = e => {
      if (!held.delete(e.pointerId)) return;
      if (held.size) { gap = 0; down = null; this.spin = 0; return; }
      this.held = false;
      if (e.type === 'pointerup' && down && Math.hypot(e.clientX - down.clientX, e.clientY - down.clientY) < 8 && e.timeStamp - down.timeStamp < 300) {
        if (tap && e.timeStamp - tap.timeStamp < 350 && Math.hypot(e.clientX - tap.clientX, e.clientY - tap.clientY) < 30) {
          tap = null;
          return this.zoom > 1.1 ? this.go({ zoom: 1, focus: null }) : this.go({ zoom: 3, focus: this.#under(e.clientX, e.clientY) });
        }
        tap = e;
      }
      if (this.zoom < 1.15 && this.zoom !== 1) return this.go({ zoom: 1, focus: null });
      // The page scrolls instead: what moved before that was clear goes back.
      if (e.type === 'pointercancel' && down) { [this.yaw, this.pitch] = start; this.#wake(); }
      // Held still before letting go: it stays there.
      if (e.type === 'pointercancel' || calm() || e.timeStamp - this.turned > 60) this.spin = 0;
      if (this.spin) this.#wake();
    };
    for (const t of ['pointerup', 'pointercancel']) c.addEventListener(t, up);
    c.addEventListener('pointermove', e => {
      const was = held.get(e.pointerId);
      if (!was) return;
      held.set(e.pointerId, e);
      if (held.size > 1) {
        const [g, m] = pair();
        if (gap) this.#pinch(g / gap, middle, m);
        [gap, middle] = [g, m];
        return;
      }
      // Slower when close, so a part stays under the finger.
      const by = (e.clientX - was.clientX) * 0.01 / Math.sqrt(this.zoom), dt = Math.max(e.timeStamp - was.timeStamp, 1);
      this.yaw += by;
      this.spin = this.spin * 0.4 + Math.min(Math.max(by / dt, -0.004), 0.004) * 0.6;
      this.turned = e.timeStamp;
      this.pitch = Math.min(1.2, Math.max(-0.35, this.pitch + (e.clientY - was.clientY) * 0.006 / Math.sqrt(this.zoom)));
      this.#wake();
    });
    // One finger up or down scrolls the page. Two are for the figure, and never zoom the page.
    c.addEventListener('touchstart', e => { if (e.touches.length > 1) e.preventDefault(); }, { passive: false });
    c.addEventListener('gesturestart', e => e.preventDefault());
    c.addEventListener('wheel', e => { if (e.ctrlKey) { e.preventDefault(); this.move = null; const at = [e.clientX, e.clientY]; this.#pinch(Math.exp(-e.deltaY * 0.01), at, at); } }, { passive: false });
    c.addEventListener('keydown', e => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      const turn = { ArrowLeft: -0.3, ArrowRight: 0.3 }[e.key], zoom = { '+': 1.4, '=': 1.4, '-': 1 / 1.4 }[e.key];
      if (!turn && !zoom && e.key !== '0') return;
      e.preventDefault();
      if (turn) this.go({ yaw: (this.move?.end.yaw ?? this.yaw) + turn }); else if (zoom) this.zoomBy(zoom); else this.go({ ...HOME, zoom: 1, focus: null });
    });
  }

  #start() {
    const gl = this.gl, program = (vertex, pixel) => {
      const p = gl.createProgram();
      for (const [type, text] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, pixel]]) {
        const s = gl.createShader(type);
        gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(p, s);
        if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) throw new Error(`The 3D view couldn’t start. ${gl.getShaderInfoLog(s)}`);
      }
      gl.linkProgram(p);
      if (!gl.getProgramParameter(p, gl.LINK_STATUS) && !gl.isContextLost()) throw new Error(`The 3D view couldn’t start. ${gl.getProgramInfoLog(p)}`);
      const list = (n, count, place) => Object.fromEntries(Array.from({ length: gl.getProgramParameter(p, count) || 0 }, (_, i) => gl[n](p, i).name).map(k => [k, gl[place](p, k)]));
      return { p, at: list('getActiveAttrib', gl.ACTIVE_ATTRIBUTES, 'getAttribLocation'), to: list('getActiveUniform', gl.ACTIVE_UNIFORMS, 'getUniformLocation') };
    };
    this.ready = false;
    this.buffers = {};
    this.texture = null;
    this.look = { body: program(VERTEX, PIXEL), floor: program(FLOOR, SHADE), tape: program(TAPE, GREEN) };
    this.#fill('floor', new Float32Array([-1, -1, -1, 1, 1, -1, 1, 1]));
    gl.enable(gl.DEPTH_TEST); gl.enable(gl.CULL_FACE); gl.depthFunc(gl.LEQUAL);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
  }

  #fill(name, data, kind = this.gl.ARRAY_BUFFER) {
    const gl = this.gl;
    this.buffers[name] ||= gl.createBuffer();
    gl.bindBuffer(kind, this.buffers[name]); gl.bufferData(kind, data, gl.STATIC_DRAW);
  }

  /// Two bodies from the same figure, in cm. `times` draws the difference that many times as big.
  set(figure, before, after, heightCm, times = 1) {
    this.bodies = [figure, before, after, heightCm, times];
    this.height = heightCm;
    const one = before === after;
    if (times !== 1) before = before.map((v, i) => after[i] + (v - after[i]) * times);
    const na = figure.normals(after), nb = one ? na : figure.normals(before), d = new Float32Array(after.length / 3);
    for (let i = 0; i < d.length; i++) for (let k = 0; k < 3; k++) d[i] += (after[i * 3 + k] - before[i * 3 + k]) * na[i * 3 + k] / times;
    for (const [n, v] of Object.entries({ bp: before, bn: nb, ap: after, an: na, d })) this.#fill(n, v);
    this.#fill('tris', figure.tris, this.gl.ELEMENT_ARRAY_BUFFER);
    this.tris = figure.tris.length;
    this.ready = true;
    // The soft shadows take a moment: the body is drawn at once, and they fade in. Both bodies share them. On another
    // body with the same points the last ones stay until then: they hardly differ.
    // So do the colours: they're the same however big the differences are drawn.
    const old = this.shaded, kept = old?.open?.length === d.length * 4 ? old : null, same = old?.of === after && old.from === this.bodies[1];
    if (!same) this.shaded = { open: kept?.open, shadow: kept?.shadow, side: kept?.side, of: after, from: this.bodies[1], work: this.#later(one ? null : d, after, na, figure, heightCm) };
    if (kept) this.#shade(); else { this.soft = 0; this.#fill('o', new Int8Array(d.length * 4)); }
    this.#fill('c', this.shaded.colours ?? new Float32Array(d.length));
    if (!this.shaded.colours) this.paint = 0;
    this.draw();
    this.last = performance.now();
    this.#next();
  }

  /// What takes longer than a picture may: first the colours, then the soft shadows.
  *#later(moved, body, normals, figure, heightCm) {
    const mine = this.shaded;
    if (moved) { const c = mine.colours = yield* spread(moved, figure.mesh); if (this.ready) this.#fill('c', c); yield; }
    Object.assign(mine, yield* openness(body, normals, figure, heightCm));
    if (this.ready) this.#shade();
  }

  #shade() {
    const gl = this.gl, { open, shadow, side } = this.shaded;
    this.#fill('o', open);
    this.texture ||= gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.texture);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.LUMINANCE, side, side, 0, gl.LUMINANCE, gl.UNSIGNED_BYTE, shadow);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
  }

  /// A tape round the body: {ring: [[x, y, z] in cm], out: [the way out at each], along: the way across the tape}, or null.
  tape(ring) {
    this.ring = ring;
    if (ring && !this.gl.isContextLost()) {
      const p = [], n = [], half = this.height * 0.0028, { along } = ring;
      for (let i = 0; i <= ring.ring.length; i++) {
        const q = ring.ring[i % ring.ring.length], o = ring.out[i % ring.ring.length];
        for (const s of [-half, half]) { p.push(...q.map((v, k) => v + along[k] * s + o[k] * 0.35)); n.push(...o); }
      }
      this.#fill('tp', new Float32Array(p)); this.#fill('tn', new Float32Array(n));
      this.links = p.length / 3;
    }
    this.#wake();
  }

  zoomBy(k) {
    const zoom = Math.min(8, Math.max(1, (this.move?.end.zoom ?? this.zoom) * k));
    this.go(zoom < 1.1 ? { zoom: 1, focus: null } : { zoom });
  }

  get #whole() { return [0, this.height * 0.487, 0]; }

  /// Screen pixels for a cm.
  get #scale() { return this.canvas.clientHeight / this.height * 0.90 * this.zoom * Math.min(1, this.canvas.clientWidth / this.canvas.clientHeight / 0.54); }

  /// Moves what's looked at, by pixels right and down on the screen.
  #shift(x, y, from = this.focus || this.#whole) {
    const k = 1 / this.#scale, [sy, cy, sp, cp] = [Math.sin(this.yaw), Math.cos(this.yaw), Math.sin(this.pitch), Math.cos(this.pitch)];
    const p = [from[0] + (cy * x - sy * sp * y) * k, from[1] - cp * y * k, from[2] + (sy * x + cy * sp * y) * k], r = this.height * 0.3;
    return [Math.min(Math.max(p[0], -r), r), Math.min(Math.max(p[1], 0), this.height), Math.min(Math.max(p[2], -r), r)];
  }

  /// The place in the body under a point of the screen.
  #under(x, y) { const b = this.canvas.getBoundingClientRect(); return this.#shift(x - b.left - b.width / 2, y - b.top - b.height / 2); }

  /// Zooms by `k` with what was under `from` now under `to`.
  #pinch(k, from, to) {
    const b = this.canvas.getBoundingClientRect(), mid = [b.left + b.width / 2, b.top + b.height / 2];
    const held = this.#shift(from[0] - mid[0], from[1] - mid[1]);
    this.zoom = Math.min(8, Math.max(1, this.zoom * k));
    this.focus = this.#shift(mid[0] - to[0], mid[1] - to[1], held);
    if (this.zoom === 1) this.focus = null;
    this.#wake();
  }

  /// Back to how it starts, at once: for another body.
  home() { Object.assign(this, { ...HOME, zoom: 1, focus: null, move: null, spin: 0 }); this.tape(null); }

  /// Turns and moves to a view: {yaw, pitch, zoom, focus: [x, y, z] in cm or null for the whole body}.
  go(to) {
    const from = { yaw: this.yaw, pitch: this.pitch, zoom: this.zoom }, end = { ...from, ...to };
    const a = this.focus || this.#whole, b = to.focus === undefined ? a : to.focus || this.#whole;
    end.yaw = from.yaw + Math.atan2(Math.sin(end.yaw - from.yaw), Math.cos(end.yaw - from.yaw));  // the short way round
    this.spin = 0;
    this.move = { from, end, a, b, whole: to.focus === null, t: 0, long: calm() ? 1 : 450 + 120 * Math.abs(end.yaw - from.yaw) };
    this.#wake();
  }

  /// Draws at the next chance, however often it's asked before that.
  #wake() { this.stale = true; this.#next(); }
  #next() { this.frame ||= requestAnimationFrame(t => this.#tick(t)); }

  /// One step of whatever moves. When nothing does, nothing is drawn.
  #tick(now) {
    this.frame = 0;
    const gap = now - (this.last ?? now - 16), dt = Math.min(gap, 50), m = this.move;
    // Where drawing can't keep up, it's coarser while it moves, and sharp again when it stops.
    this.late = Math.min(Math.max((this.late || 0) + (gap > 120 ? 3 : gap > 30 ? 1 : -0.02), 0), 4);
    this.slow = this.late > 2 || this.slow && this.late > 0;
    let more = false, draw = this.stale;
    this.stale = false;
    if (m) {
      draw = true;
      m.t += dt;
      const t = Math.min(m.t / m.long, 1), k = t < 0.5 ? 4 * t ** 3 : 1 - (2 - 2 * t) ** 3 / 2;
      for (const n of ['yaw', 'pitch']) this[n] = m.from[n] + (m.end[n] - m.from[n]) * k;
      this.zoom = m.from.zoom * (m.end.zoom / m.from.zoom) ** k;  // evenly to the eye
      this.focus = m.a.map((v, i) => v + (m.b[i] - v) * k);
      if (t < 1) more = true; else { this.move = null; if (m.whole) this.focus = null; }
    }
    if (this.spin && !m && !this.held) {
      draw = true;
      const keep = Math.exp(-dt / 260);
      this.yaw += this.spin * 260 * (1 - keep);
      this.spin = Math.abs(this.spin) < 0.00006 ? 0 : this.spin * keep;
      more ||= !!this.spin;
    }
    const made = this.shaded;
    if (made?.work) {
      const until = performance.now() + 7;
      while (made.work && performance.now() < until) if (made.work.next().done) made.work = null;
      more = true;
    }
    for (const [k, done] of [['paint', made?.colours], ['soft', made?.open]]) if (done && this[k] < 1 && this.ready) { draw = true; this[k] = this.slow ? 1 : Math.min(this[k] + dt / 350, 1); more ||= this[k] < 1; }  // fading in takes pictures a slow phone hasn't got
    if (draw) this.draw(this.slow && (more || this.held) ? 1.25 : 3);
    if (this.rough && !more && !this.held) this.#wake();
    this.last = more ? now : undefined;
    if (more) this.#next();
  }

  /// `most`: the most pixels to draw for each of the page's.
  draw(most = 3) {
    const gl = this.gl, c = this.canvas, wide = c.clientWidth, tall = c.clientHeight;
    if (!wide || !tall || !this.ready || gl.isContextLost()) return;
    this.rough = most < Math.min(devicePixelRatio || 1, 3);
    const r = Math.min(devicePixelRatio || 1, most, Math.sqrt(2.4e6 / (wide * tall))), w = Math.round(wide * r), h = Math.round(tall * r);
    if (c.width !== w || c.height !== h) { c.width = w; c.height = h; }
    this.drawn = `${wide} ${tall}`;
    this.stale = false;
    gl.viewport(0, 0, w, h);
    gl.depthMask(true); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    const [sy, cy, sp, cp] = [Math.sin(this.yaw), Math.cos(this.yaw), Math.sin(this.pitch), Math.cos(this.pitch)];
    const R = [cy, sy * sp, -sy * cp, 0, cp, sp, sy, -cy * sp, cy * cp];  // column by column
    const f = this.focus || this.#whole, scale = this.#scale, lens = [2 * scale / wide, 2 * scale / tall, 0, LENS * this.height];
    let to, used = [];
    const use = ({ p, at, to: t }, from) => {
      gl.useProgram(p); to = t;
      gl.uniformMatrix3fv(to.r, false, R); gl.uniform3fv(to.f, f); gl.uniform4fv(to.s, lens);
      for (const a of used) gl.disableVertexAttribArray(a);
      used = Object.entries(from).map(([name, [buffer, size, kind = gl.FLOAT]]) => {
        gl.bindBuffer(gl.ARRAY_BUFFER, this.buffers[buffer]); gl.enableVertexAttribArray(at[name]); gl.vertexAttribPointer(at[name], size, kind, kind !== gl.FLOAT, 0, 0);
        return at[name];
      });
    };
    const body = (p, n, shell, tint) => {
      use(this.look.body, { p: [p, 3], n: [n, 3], o: ['o', 4, gl.BYTE], d: ['d', 1], c: ['c', 1] });
      gl.uniform1f(to.shell, shell); gl.uniform1f(to.tint, tint * this.paint); gl.uniform1f(to.soft, this.soft);
      gl.uniform3fv(to.clay, CLAY);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.buffers.tris);
      gl.drawElements(gl.TRIANGLES, this.tris, gl.UNSIGNED_SHORT, 0);
    };
    // The camera's height over the floor: from below there's no floor to see.
    const above = f[1] + sp * LENS * this.height;
    gl.enable(gl.BLEND); gl.depthMask(false);
    if (this.texture && above > 0) {
      gl.disable(gl.CULL_FACE);
      use(this.look.floor, { p: ['floor', 2] });
      gl.uniform1f(to.size, this.height * POOL); gl.uniform1f(to.show, this.soft * Math.min(above / this.height * 4, 1)); gl.uniform1f(to.dark, 1); gl.uniform1i(to.shadow, 0);
      gl.bindTexture(gl.TEXTURE_2D, this.texture);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      gl.enable(gl.CULL_FACE);
    }
    gl.disable(gl.BLEND); gl.depthMask(true);
    if (this.show === 'before') body('bp', 'bn', 0, 0); else body('ap', 'an', 0, this.show === 'both' ? 1 : 0);
    if (this.ring && this.show !== 'before') {
      gl.disable(gl.CULL_FACE);
      use(this.look.tape, { p: ['tp', 3], n: ['tn', 3] });
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, this.links);
      gl.enable(gl.CULL_FACE);
    }
    if (this.show !== 'both') return;
    // Only the front of the shell: first where it is, then how it looks.
    gl.colorMask(false, false, false, false); body('bp', 'bn', 1, 0); gl.colorMask(true, true, true, true);
    gl.enable(gl.BLEND); gl.depthMask(false);
    body('bp', 'bn', 1, 0);
  }
}
const CLAY = [0.285, 0.243, 0.210];  // a warm stone: between people's skins, and nobody's in particular

/// The sizes to draw two check-ins with, from [{key, before, after, needed}]: where the change is too small to be sure of,
/// both get the same size.
function believable(parts) {
  const before = {}, after = {};
  for (const p of parts) {
    const clear = Math.abs(p.after - p.before) >= p.needed, same = (p.before + p.after) / 2;
    before[p.key] = clear ? p.before : same; after[p.key] = clear ? p.after : same;
  }
  return { before, after };
}

/// Where a part is on the figure. An average of left and right is shown on the right.
const place = key => (PLACES[key] ? key : `${key}Right`);

function h(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) if (k.startsWith('on')) e.addEventListener(k.slice(2), v); else e.setAttribute(k, v);
  e.append(...children);
  return e;
}

/// One body or the whole comparison of two, put into `root`: the figure, its buttons, a cut through one part, and the sizes
/// or what changed.
/// `data` is body3d.json. Call show({sex, heightCm, looks, parts: [{key, name, before, after, needed}]}) with sizes in
/// cm, and `looks` the outlines: [{front, side}]. With `single`, it shows one body: parts are [{key, name, size}].
class Panel {
  constructor(root, data) {
    this.data = data;
    this.figures = {};
    this.part = 'waist';
    const button = (text, act, props = {}) => h('button', { type: 'button', onclick: act, ...props }, text);
    this.canvas = h('canvas', { tabindex: 0, role: 'img', 'aria-label': '3D figure. Drag, or press the left and right arrow keys, to turn it. Pinch, or press plus and minus, to zoom.' });
    this.badge = h('span', { class: 'b3-badge', hidden: '' }, 'Differences drawn 3× bigger');
    this.stage = h('div', { class: 'b3-stage' }, this.canvas, this.badge, h('div', { class: 'b3-zoom' },
      button('+', () => this.view.zoomBy(1.4), { 'aria-label': 'Zoom in' }),
      button('−', () => (this.view.zoom < 1.5 ? this.view.go({ zoom: 1, focus: null }) : this.view.zoomBy(1 / 1.4)), { 'aria-label': 'Zoom out' })));
    this.which = h('div', { class: 'b3-set' }, ...[['before', 'Earlier'], ['both', 'Both'], ['after', 'Later']].map(([v, t]) => button(t, () => this.#which(v), { 'data-v': v })));
    const turn = h('div', { class: 'b3-set' }, ...[['Angle', HOME.yaw], ['Front', 0], ['Side', -Math.PI / 2], ['Back', Math.PI]].map(([t, yaw]) => button(t, () => this.view.go({ yaw, pitch: HOME.pitch, zoom: 1, focus: null }))));
    this.times = h('input', { type: 'checkbox', onchange: () => this.#draw() });
    const mark = (c, t) => h('span', {}, h('i', { class: c }), t);
    /// Only for two bodies.
    this.two = [h('div', { class: 'b3-key' }, mark('was', 'Earlier, as a shell'), mark('less', 'Smaller now'), mark('more', 'Bigger now')), h('label', {}, this.times, 'Draw differences 3× bigger')];
    this.title = h('h2');
    this.head = h('h2');
    this.foot = h('p', { class: 'b3-soft' });
    this.cut = h('canvas', { role: 'img', class: 'b3-cut' });
    this.about = h('p', { class: 'b3-soft' });
    this.sum = h('p', { class: 'b3-soft' });
    this.list = h('div', { class: 'b3-list' });
    root.classList.add('b3');
    // Nothing to see before show(): which buttons there are depends on it.
    this.root = root;
    root.style.visibility = 'hidden';
    root.replaceChildren(
      h('section', {}, this.which, this.stage, turn,
        ...this.two),
      h('section', {}, this.title, this.cut, this.about),
      h('section', {}, this.head, this.sum, this.list),
      this.foot);
    this.view = new Viewer(this.canvas);
    this.#which('both');
    this.sizer = new ResizeObserver(() => this.#slice());
    this.sizer.observe(this.cut);
  }

  show({ sex, heightCm, parts, looks = [], single = false }) {
    this.root.style.visibility = '';
    if (single) parts = parts.map(p => ({ ...p, before: p.size, after: p.size, needed: 1 }));
    const { before, after } = believable(parts), f = (this.figures[sex] ||= new Figure(this.data, sex)).fitted({ looks, sizes: [before, after], heightCm }), own = f.own;
    Object.assign(this, { figure: f, heightCm, parts, single, before: f.shape(before, heightCm), after: single ? null : f.shape(after, heightCm) });
    this.after ??= this.before;
    for (const e of [this.which, ...this.two]) e.hidden = single;
    if (single) this.times.checked = false;
    this.#which(single ? 'after' : 'both');
    const n = parts.filter(clear).length;
    this.head.textContent = single ? 'Sizes' : 'What changed';
    this.sum.textContent = single ? 'Pick one to look closer.' : n ? `${n} of ${parts.length} places changed clearly. Pick one to look closer.` : 'No clear change, so the two bodies are drawn the same.';
    this.foot.textContent = [
      own ? `Shaped to your sizes and to your outlines from the front and side. In between it’s a standard figure, and so are the face, hands and feet.${single ? '' : ' Both have the same posture and curves, so that standing differently doesn’t look like a change.'}`
        : 'A standard figure shaped to your sizes, so the posture, the face and the curve of the stomach aren’t yours.',
      single ? '' : 'Where a change is smaller than photos can reliably show, both bodies are drawn the same.',
      'Shape can’t tell muscle from fat.'].filter(Boolean).join(' ');
    this.list.replaceChildren(...parts.map(p => h('button', { type: 'button', 'data-k': p.key, onclick: () => this.#closer(p.key) },
      h('span', {}, p.name), ...(single ? [h('span', {}, `${p.size.toFixed(1)} cm`)] : [
        h('span', { class: clear(p) ? tone(p) : 'b3-soft' }, clear(p) ? `${Math.abs(p.after - p.before).toFixed(1)} cm ${tone(p) === 'less' ? 'smaller' : 'bigger'}` : 'No clear change'),
        h('small', {}, `${p.before.toFixed(1)} to ${p.after.toFixed(1)} cm`)]))));
    this.view.home();
    this.#draw();
    this.#pick(parts.some(p => p.key === this.part) ? this.part : parts[0]?.key);
  }

  #draw() {
    const times = this.times.checked ? 3 : 1;
    this.badge.hidden = times === 1;
    if (this.figure) this.view.set(this.figure, this.before, this.after, this.heightCm, times);
  }

  #which(v) {
    this.view.show = v;
    for (const b of this.which.children) b.setAttribute('aria-pressed', String(b.dataset.v === v));
    this.view.draw();
  }

  #closer(key) {
    this.#pick(key);
    const { ring, middle } = this.figure.cut(this.after, place(key), this.heightCm);
    this.view.tape(this.#round(ring, middle, place(key)));
    this.view.go({ focus: middle, zoom: 2.6, pitch: 0.25 });
    // On a phone the figure is above the list.
    const { top, bottom } = this.stage.getBoundingClientRect();
    if (top < 0 || bottom > innerHeight) this.stage.scrollIntoView({ block: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
  }

  /// A cut's outline back in its place on the body, for a tape: in the same directions as Figure.cut.
  #round(ring, middle, key) {
    if (ring.length < 3) return null;
    const { limb, at } = PLACES[key], [a, b, c] = this.figure.bones[limb] ?? [];
    const along = limb === undefined ? [0, 1, 0] : unit(at > 1 ? sub(c, b) : sub(b, a)), x = unit(cross(along, [0, 0, 1])), y = cross(x, along);
    const to = ([p, q]) => x.map((v, i) => v * p + y[i] * q), mid = [0, 1].map(i => mean(ring.map(q => q[i])));
    return { along, ring: ring.map(q => to(q).map((v, i) => v + middle[i])), out: ring.map(q => unit(to([q[0] - mid[0], q[1] - mid[1]]))) };
  }

  #pick(key) {
    const p = this.parts.find(x => x.key === key);
    if (!p) return;
    this.part = key;
    for (const b of this.list.children) b.setAttribute('aria-pressed', String(b.dataset.k === key));
    this.title.textContent = `${p.name}, cut through`;
    this.about.textContent = this.single ? `${p.size.toFixed(1)} cm round. Seen from above, with the front at the bottom.` : clear(p) ? `Seen from above, at true scale, with the front at the bottom. White is earlier, ${tone(p) === 'less' ? 'blue' : 'orange'} is later.`
      : `The photos read ${Math.abs(p.after - p.before).toFixed(1)} cm ${tone(p) === 'less' ? 'less' : 'more'}, but it takes ${p.needed.toFixed(1)} cm to be sure, so both are drawn the same.`;
    this.#slice();
  }

  #slice() {
    const c = this.cut, w = c.clientWidth, H = c.clientHeight, d = Math.min(devicePixelRatio || 1, 2), p = this.parts?.find(x => x.key === this.part);
    if (!p || !w) return;
    c.width = w * d; c.height = H * d;
    const x = c.getContext('2d'), rings = [this.before, this.after].map(v => this.figure.cut(v, place(p.key), this.heightCm).ring), all = rings.flat();
    const lo = [0, 1].map(i => Math.min(...all.map(q => q[i]))), hi = [0, 1].map(i => Math.max(...all.map(q => q[i])));
    const k = Math.min((w - 24) / (hi[0] - lo[0]), (H - 24) / (hi[1] - lo[1]));
    const path = ring => { x.beginPath(); for (const q of ring) x.lineTo(w / 2 + (q[0] - (lo[0] + hi[0]) / 2) * k, H / 2 + (q[1] - (lo[1] + hi[1]) / 2) * k); x.closePath(); };
    const line = (ring, colour, wide) => { path(ring); x.strokeStyle = colour; x.lineWidth = wide; x.stroke(); };
    x.scale(d, d); x.lineJoin = 'round';
    path(rings[1]); x.fillStyle = '#2b332f'; x.fill();
    if (clear(p)) line(rings[0], '#fff', 2);
    line(rings[1], this.single ? '#35c46f' : !clear(p) ? '#a3afa9' : tone(p) === 'less' ? '#3cc4ee' : '#ffa04d', 3);
    c.setAttribute('aria-label', this.single ? `${p.name}: ${p.size.toFixed(1)} cm` : `${p.name}: ${p.before.toFixed(1)} cm earlier, ${p.after.toFixed(1)} cm later`);
  }
}
const clear = p => Math.abs(p.after - p.before) >= p.needed;
const tone = p => (p.after < p.before ? 'less' : 'more');

globalThis.Body3D = { Figure, Viewer, Panel, believable, PLACES };
}
