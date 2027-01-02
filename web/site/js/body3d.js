// A plain 3D figure shaped to a person's sizes, and two of them laid over each other. The web page and the iPhone app
// (ios/WalkingPadHealth/Body/Body3DView.swift, in a web view) both run this file, so they always show the same thing.
// The app runs it as a plain script: no imports or exports. The figure (body3d.json) is made by web/make-figure.py.
{

const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const unit = a => { const l = Math.hypot(...a) || 1; return a.map(v => v / l); };
const bytes = s => Uint8Array.from(atob(s), c => c.charCodeAt(0)).buffer;

/// Where each size is taken: on the body by height (share of the whole, from the floor), on a limb by how far along it
/// is (0 shoulder or hip, 1 elbow or knee, 2 wrist or ankle). limb: 0 right arm, 1 left arm, 2 right leg, 3 left leg.
const PLACES = {
  chest: { at: 0.735 }, waist: { at: 0.625 }, highHips: { at: 0.565 }, hips: { at: 0.505 },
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
/// The same as a table, for using at every point of the figure: goes from 0 to `end`.
function table(f, end = 1) {
  const n = 256, t = Float32Array.from({ length: n + 2 }, (_, i) => f(i / n * end));
  return v => { const x = Math.min(Math.max(v / end, 0), 1) * n, i = x | 0; return t[i] + (t[i + 1] - t[i]) * (x - i); };
}

/// The outline a tape would follow: the convex hull.
function hull(p) {
  p.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const turn = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const half = q => { const o = []; for (const v of q) { while (o.length > 1 && turn(o[o.length - 2], o[o.length - 1], v) <= 0) o.pop(); o.push(v); } o.pop(); return o; };
  return [...half(p), ...half([...p].reverse())];
}
const round = p => p.reduce((t, a, i) => t + Math.hypot(a[0] - p[(i + 1) % p.length][0], a[1] - p[(i + 1) % p.length][1]), 0);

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
  // Hands hang further out than this.
  const hips = y => { const r = row(rows, y).filter(s => Math.abs(centre(s)) < 0.12); return r.length ? r.at(-1)[1] - r[0][0] : NaN; };
  const legs = y => { const r = row(rows, y).filter(s => Math.abs(centre(s)) < 0.17 && wide(s) > 0.025); return r.length === 2 && r[0][1] < 0.03 && r[1][0] > -0.03 ? r : null; };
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
    width: STEPS.map(y => (y > 0.47 && y < 0.69 ? hips(y) : NaN)), apart: STEPS.map(y => { const r = y < 0.43 ? legs(y) : null; return r ? (centre(r[1]) - centre(r[0])) / 2 : NaN; }),
    shoulders: body(0.88) < 0.12 ? mean(at) : NaN, broad: Math.max(...steps(0.77, 0.82).map(body)), crotch, arm: usual(arm),
    neckWide: neck, headWide: Math.max(...steps(0.90, 0.98).map(body)),
  };
}

/// From the side: the back and the front of the body at each step. The front is ahead, whichever way they faced.
function readSide(rows) {
  const reach = y => { const r = row(rows, y); return r.length ? [r[0][0], r.at(-1)[1]] : []; };
  // Feet point forward: the middle of the feet is ahead of the shins.
  const feet = [0.012, 0.02, 0.028].flatMap(reach), shin = reach(0.16);
  if (!feet.length || !shin.length) return null;
  if (Math.min(...feet) + Math.max(...feet) < shin[0] + shin[1]) rows = turned(rows);
  // From the back to where the body ends: what's in front of a gap is an arm.
  const edges = STEPS.map(y => row(rows, y).find(r => wide(r) > 0.03) ?? [NaN, NaN]);
  const head = steps(0.82, 0.98).map(y => row(rows, y).find(r => wide(r) > 0.03) ?? [NaN, NaN]), n = k => Math.round((k - 0.82) / ROW);
  // The chin is where the front falls back the most on the way down.
  let chin = NaN, most = 0.02;
  for (let i = n(0.845); i <= n(0.91); i++) { const d = head[i + 2][1] - head[i - 3][1]; if (d > most) { most = d; chin = 0.82 + i * ROW; } }
  const neck = head.slice(0, n(0.90)).map(wide).filter(Number.isFinite), deep = head.slice(n(0.90)).map(wide).filter(Number.isFinite);
  return { back: edges.map(e => e[0]), ahead: edges.map(e => e[1]), chin, neckDeep: Math.min(...neck), headDeep: Math.max(...deep) };
}

/// The usual of several readings, thing by thing.
function together(reads) {
  const r = reads.filter(Boolean);
  return r.length ? Object.fromEntries(Object.keys(r[0]).map(k => [k, Array.isArray(r[0][k]) ? r[0][k].map((_, i) => usual(r.map(x => x[k][i]))) : usual(r.map(x => x[k]))])) : null;
}

const NAMES = Object.keys(PLACES);
const LIMBS = [['r', 'shoulder', 'elbow', 'hand'], ['l', 'shoulder', 'elbow', 'hand'], ['r', 'upper-leg', 'knee', 'ankle'], ['l', 'upper-leg', 'knee', 'ankle']];

class Figure {
  /// The standard figure. `from` is for the ones fitted() makes: what's different about them.
  constructor(data, sex, from = null) {
    if (from) { Object.assign(this, from); return; }
    const { xyz, joints: j, ways } = data.people[sex];
    this.tris = new Uint16Array(bytes(data.tris));
    this.weights = new Uint8Array(bytes(data.weights));
    this.base = Float32Array.from(new Int16Array(bytes(xyz)), v => v / 30000);
    this.count = this.base.length / 3;
    this.bones = LIMBS.map(([s, ...n]) => n.map(k => j[`${s}-${k}`]));
    this.ways = ways ? this.#waysOf(ways) : [];
    this.fields = null;
    this.own = false;
  }

  /// How people differ (see ways() in make-figure.py): for each way, how far every point and joint moves. They're kept at some
  /// of the points, and the rest go along with the nearest of those on the same limb.
  #waysOf({ at, size, moves, joints }) {
    at = new Uint16Array(bytes(at)); moves = new Int16Array(bytes(moves));
    const n = this.count, m = at.length, W = this.weights, B = this.base, out = size.map(() => new Float32Array(n * 3));
    const order = Array.from(at, (_, i) => i).sort((a, b) => B[at[a] * 3 + 1] - B[at[b] * 3 + 1]), level = Float32Array.from(order, i => B[at[i] * 3 + 1]);
    const near = new Int32Array(10), far = new Float64Array(10);
    for (let i = 0; i < n; i++) {
      const y = B[i * 3 + 1];
      let lo = 0, hi = m, c = 0;
      while (lo < hi) { const k = (lo + hi) >> 1; if (level[k] < y) lo = k + 1; else hi = k; }
      far.fill(9);
      // Outwards from the same height, until the height alone is further than the tenth nearest.
      for (let a = lo - 1, b = lo; a >= 0 || b < m;) {
        const up = b < m && (a < 0 || level[b] - y < y - level[a]), k = up ? b++ : a--, gap = (level[k] - y) ** 2;
        if (gap > far[9]) break;
        const q = at[order[k]];
        let d = gap + (B[q * 3] - B[i * 3]) ** 2 + (B[q * 3 + 2] - B[i * 3 + 2]) ** 2;
        for (let l = 0; l < 4; l++) d += ((W[q * 4 + l] - W[i * 4 + l]) / 2550) ** 2;
        if (d >= far[9]) continue;
        for (c = 9; c > 0 && far[c - 1] > d; c--) { far[c] = far[c - 1]; near[c] = near[c - 1]; }
        far[c] = d; near[c] = order[k];
      }
      const least = far[0];
      let all = 0;
      for (c = 0; c < 10; c++) all += far[c] = Math.exp(-(far[c] - least) / 0.000288);
      for (let w = 0; w < size.length; w++) for (let d = 0; d < 3; d++) {
        let v = 0;
        for (c = 0; c < 10; c++) v += far[c] * moves[(w * m + near[c]) * 3 + d];
        out[w][i * 3 + d] = v / all / 32767 * size[w];
      }
    }
    return out.map((move, w) => ({ move, bones: LIMBS.map(([s, ...k]) => k.map(b => joints[`${s}-${b}`][w])) }));
  }

  /// This figure with its points and joints moved by `f` ([x, y, z], the four limbs' shares) => [x, y, z].
  #moved(f) {
    const base = new Float32Array(this.base.length), W = this.weights;
    for (let i = 0; i < this.count; i++) base.set(f(this.#p(this.base, i), [W[i * 4] / 255, W[i * 4 + 1] / 255, W[i * 4 + 2] / 255, W[i * 4 + 3] / 255]), i * 3);
    return new Figure(null, null, { ...this, base, bones: this.bones.map((b, l) => b.map(p => f(p, [0, 1, 2, 3].map(k => +(k === l))))), along: null, middles: null });
  }

  /// This figure with so much of each way.
  #mixed(much) {
    const base = this.base.slice();
    much.forEach((k, w) => { const m = this.ways[w].move; for (let i = 0; i < base.length; i++) base[i] += k * m[i]; });
    const bones = this.bones.map((b, l) => b.map((p, n) => p.map((v, d) => v + much.reduce((t, k, w) => t + k * this.ways[w].bones[l][n][d], 0))));
    return new Figure(null, null, { ...this, base, bones, along: null, middles: null });
  }

  #p(v, i) { return [v[i * 3], v[i * 3 + 1], v[i * 3 + 2]]; }

  /// How far along its limb each point is, and where the middle of the limb is there.
  get #alongs() {
    return this.along ??= this.bones.map((bone, l) => {
      const out = new Float32Array(this.count * 4), [a, b, c] = bone, u = sub(b, a), v = sub(c, b), uu = dot(u, u), vv = dot(v, v);
      for (let i = 0; i < this.count; i++) {
        if (!this.weights[i * 4 + l]) continue;
        const p = this.#p(this.base, i), first = dot(sub(p, a), u) / uu, second = dot(sub(p, b), v) / vv;
        const lower = first + second > 1, k = lower ? Math.max(second, 0) : Math.min(first, 1), o = lower ? b : a, d = lower ? v : u;  // past the joint's bisector, near enough
        out[i * 4] = lower ? 1 + k : k;
        for (let e = 0; e < 3; e++) out[i * 4 + 1 + e] = o[e] + d[e] * k;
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
    let f = this.#alike(known, heightCm, front, side, looks.length);
    if (front) f = f.#standing(front, side);
    if (front && side) f = f.#curved(known, heightCm, front, side);
    f.own = !!(front && side);
    return f;
  }

  /// First the ways people differ: as much of each as explains the sizes and the outlines best, without going further from
  /// the standard than they make it.
  #alike(known, heightCm, front, side, photos) {
    const n = this.ways.length;
    if (!n) return this;
    // How much everything that can be read changes with each way. The same for everyone, so it's worked out once.
    const mine = this.reads ??= this.#simple(), each = this.changes ??= this.ways.map((_, w) => { const r = this.#mixed(this.ways.map((_, i) => +(i === w))).#simple(); return Object.fromEntries(Object.entries(r).map(([k, v]) => [k, v.map((x, i) => x - mine[k][i])])); });
    let much = Array(n).fill(0), f = this;
    for (let round = 0; round < 3; round++) {
      const now = f.#simple(), look = front || side ? f.#looks() : null;
      // The last unknown: clothes make an outline bigger all over.
      const a = Array.from({ length: n + 1 }, (_, i) => Array.from({ length: n + 1 }, (_, j) => (i === j ? (i < n ? 1 : 625) : 0))), b = [...much.map(v => -v), 0];
      const add = (off, off1, usual, clothes = 0) => {  // off: how far off, in the same unit as `usual`, how far off is normal
        if (!Number.isFinite(off)) return;
        const w = 1 / (usual * usual * (1 + (off / usual / 2.5) ** 2)), j = [...each.map(off1), clothes];  // what's far off counts less: it's probably wrong
        for (let i = 0; i <= n; i++) { b[i] += w * j[i] * off; for (let k = 0; k <= n; k++) a[i][k] += w * j[i] * j[k]; }
      };
      NAMES.forEach((k, i) => { if (known[k]) add(known[k] / heightCm - now.size[i], e => e.size[i], 0.015 * now.size[i]); });
      if (side) STEPS.forEach((y, i) => { if ((y > 0.19 && y < 0.41) || (y > 0.56 && y < 0.86)) add(side.ahead[i] - side.back[i] - now.depth[i], e => e.depth[i], y < 0.63 ? 0.02 : 0.012, now.depth[i]); });
      if (front) {
        STEPS.forEach((y, i) => add(front.width[i] - look.front.width[i], e => e.width[i], 0.012, now.width[i]));
        // Clothes and stance move the crotch by several cm from photo to photo.
        add(front.crotch - look.front.crotch, e => e.high[0], Math.hypot(0.012, 0.025 / Math.sqrt(photos)));
        add(front.shoulders - look.front.shoulders, e => e.high[1], 0.01);
      }
      const by = solved(a, b);
      much = much.map((v, i) => limit(v + by[i], 3.2));
      f = this.#mixed(much);
    }
    return f;
  }

  /// What's quick to measure on the figure itself, without the arms.
  #simple() {
    const e = this.#extents(this.base);
    let low = 1;
    for (let i = 0, T = this.tris, v = this.base; i < T.length; i += 3) {
      const a = T[i] * 3, b = T[i + 1] * 3, c = T[i + 2] * 3;
      if ((v[a] > 0) !== (v[b] > 0) || (v[b] > 0) !== (v[c] > 0)) { const y = Math.min(v[a + 1], v[b + 1], v[c + 1]); if (y > 0.3 && y < low) low = y; }
    }
    return { size: NAMES.map(k => this.size(this.base, k, 1)), depth: e.map(s => s.depth), width: e.map(s => s.width), high: [low, this.bones[0][0][1]] };
  }

  /// The figure's own outlines, read like someone's.
  #looks() { return { front: readFront(this.#rows(0)), side: readSide(this.#rows(2)) }; }

  /// Where the figure is body in each row, from the front (axis 0) or from the side (axis 2, without the arms).
  #rows(axis) {
    const rows = Array.from({ length: ROWS }, () => []), T = this.tris, v = this.base, W = this.weights;
    for (let t = 0; t < T.length; t += 3) {
      if (axis && W[T[t] * 4] + W[T[t] * 4 + 1] >= 90) continue;
      const a = T[t] * 3, b = T[t + 1] * 3, c = T[t + 2] * 3, lo = Math.min(v[a + 1], v[b + 1], v[c + 1]), hi = Math.max(v[a + 1], v[b + 1], v[c + 1]);
      for (let n = Math.max(Math.ceil(lo / ROW), 0); n < ROWS && n * ROW <= hi; n++) {
        const y = n * ROW;
        let from = 9, to = -9;
        for (let e = 0; e < 3; e++) {
          const p = e ? (e > 1 ? c : b) : a, q = e ? (e > 1 ? a : c) : b;
          if ((v[p + 1] > y) === (v[q + 1] > y)) continue;
          const x = v[p + axis] + (v[q + axis] - v[p + axis]) * (y - v[p + 1]) / (v[q + 1] - v[p + 1]);
          if (x < from) from = x;
          if (x > to) to = x;
        }
        if (to >= from) rows[n].push([from, to]);
      }
    }
    return rows.map(r => {
      const whole = [];
      r.sort((a, b) => a[0] - b[0]);
      for (const s of r) { const last = whole.at(-1); if (last && s[0] <= last[1] + 1e-4) last[1] = Math.max(last[1], s[1]); else whole.push([s[0], s[1]]); }
      return whole;
    });
  }

  /// Then how they stand and what the ways leave over: shoulders, neck and head, how far the arms are out and how wide the legs stand.
  /// Each only as far as people really differ: more than that is a bad outline.
  #standing(front, side) {
    let f = this;
    const off = (theirs, mine, most, far = most * 2.5) => { const d = theirs - mine; return Number.isFinite(d) && Math.abs(d) < far ? limit(d, most) : 0; };
    const ratio = (theirs, mine, most, far) => Math.exp(off(Math.log(theirs), Math.log(mine), most, far));
    // Arms first: how they hang has a say in how wide the shoulders look.
    const arm = off(front.arm, f.#looks().front.arm, 0.25, 0.5);
    if (arm) f = f.#turnedArms(arm);
    let now = f.#looks();
    const raise = off(front.shoulders, now.front.shoulders, 0.02, 0.06), broad = off(front.broad, now.front.broad, 0.03, 0.08) / 2;
    const chin = off(side?.chin, now.side?.chin, 0.02, 0.03) * 0.6, c = now.side?.chin || 0.875, head = (1 - c - chin) / (1 - c);
    // Heads and necks differ less than hair and collars make it look, so they go most of the way, not all. Hair never makes a head smaller.
    const headWide = Math.min(Math.sqrt(ratio(front.headWide, now.front.headWide, 0.12, 0.3)) / Math.sqrt(head), 1.03), headDeep = Math.min(Math.sqrt(ratio(side?.headDeep, now.side?.headDeep, 0.12, 0.3)) / Math.sqrt(head), 1.03);
    const neckWide = ratio(front.neckWide, now.front.neckWide, 0.15, 0.25) ** 0.6, neckDeep = ratio(side?.neckDeep, now.side?.neckDeep, 0.15, 0.25) ** 0.6;
    const up = table(y => between([[0.62, 0], [0.80, raise], [0.84, raise], [c, chin], [1, 0]], y));
    const out = table(y => between([[0.70, 0], [0.80, broad], [0.83, broad], [0.86, 0]], y)), skull = table(y => between([[c - 0.02, 0], [c + 0.02, 1]], y));
    const neck = table(y => between([[0.82, 0], [0.85, 1], [c - 0.01, 1], [c + 0.02, 0]], y));
    const where = f.#rows(2), mid = table(y => { const r = row(where, Math.max(y, 0.78)).find(s => wide(s) > 0.02); return r ? centre(r) : 0; });
    return f.#moved(([x, y, z], w) => {
      const a = w[0] + w[1], s = skull(y), k = neck(y), sx = 1 + s * (head * headWide - 1) + k * (neckWide - 1), sz = 1 + s * (head * headDeep - 1) + k * (neckDeep - 1);
      if (a >= 1) return [x + Math.sign(x) * broad, y + raise, z];  // arms go with the shoulders, and keep their length
      const o = mid(y), side = limit(x / 0.08, 1), rest = [x * sx + side * out(y), y + up(y), o + (z - o) * sz];
      return [rest[0] + a * (x + side * broad - rest[0]), rest[1] + a * (y + raise - rest[1]), rest[2] + a * (z - rest[2])];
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
  #curved(known, heightCm, front, side) {
    let f = new Figure(null, null, { ...this });
    const zero = STEPS.map(() => 0), fields = { forward: zero, deep: zero, full: zero, apart: zero };
    const within = STEPS.map(y => between([[0.45, 0], [0.50, 1], [0.84, 1], [0.88, 0]], y));  // only the trunk
    const high = STEPS.map(y => between([[0.72, 0], [0.78, 1]], y));  // from the chest up the arms are in the way, so there's only the depth
    for (let round = 0; round < 2; round++) {
      const shaped = f.shape(known, heightCm).map(v => v / heightCm), e = f.#extents(shaped), at = (v, y) => between(STEPS.map((s, i) => [s, v[i]]), y);
      // The legs stand where the figure's do.
      const legs = STEPS.flatMap((y, i) => (y > 0.15 && y < 0.41 && Number.isFinite(side.back[i]) ? [(side.back[i] + side.ahead[i]) / 2 - e[i].middle] : []));
      if (legs.length < 5) break;
      const home = mean(legs), from = (v, i, k) => v[i] - home - (e[i].middle + k * e[i].depth / 2);
      // At the ankles the far foot makes the outline wider.
      const back = bridged(STEPS.map((y, i) => (y < 0.19 ? NaN : from(side.back, i, -1))));
      // Hands hang in front of the thighs and hips, and only the back shows. But the size round them is known, so wider than
      // the figure means less deep. Wrists can be in front a little higher up, too.
      const ahead = bridged(STEPS.map((y, i) => {
        if (y < 0.19) return NaN;
        const seen = from(side.ahead, i, 1), w = front.width[i] - e[i].width, most = back[i] - limit(w, 0.02);
        return y < 0.41 || y > 0.63 ? seen : y < 0.47 || Number.isNaN(w) ? NaN : y < 0.56 ? most : Math.min(seen, most + 0.012);
      }));
      const ratio = STEPS.map((_, i) => [Math.log(Math.max(e[i].depth + ahead[i] - back[i], 0.3 * e[i].depth) / e[i].depth), front.width[i] > 0.7 * e[i].width && front.width[i] < 1.4 * e[i].width ? Math.log(front.width[i] / e[i].width) : NaN]);
      const deep = bridged(ratio.map(([d, w]) => d - w)), full = bridged(ratio.map(([d, w]) => (d + w) / 2));
      const sizes = ['hips', 'highHips', 'waist', 'chest'].map(k => [PLACES[k].at, at(full, PLACES[k].at)]);
      const mix = (i, low, top) => within[i] * ((1 - high[i]) * low + high[i] * top), add = (k, v, most) => { fields[k] = fields[k].map((x, i) => limit(x + v[i], most)); };
      add('forward', smooth(ahead.map((a, i) => (a + back[i]) / 2)), 0.06);
      add('deep', smooth(STEPS.map((_, i) => mix(i, deep[i], ratio[i][0]))), 0.35);
      add('full', smooth(STEPS.map((y, i) => mix(i, full[i] - between(sizes, y), ratio[i][0] / 2))), 0.12);
      const apart = f.#apart(shaped), legsOff = STEPS.map((y, i) => front.apart[i] - apart[i]);
      if (legsOff.filter(Number.isFinite).length > 8) add('apart', smooth(smooth(bridged(legsOff))).map((v, i) => v * between([[0.40, 1], [0.54, 0]], STEPS[i])), 0.045);
      f = new Figure(null, null, { ...this, fields: Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, table(y => (y > 0.9 ? v.at(-1) : between(STEPS.map((s, i) => [s, v[i]]), y)))])) });
    }
    return f;
  }

  /// How far the middle of a leg is from the middle of the body at each step.
  #apart(v) {
    const lo = STEPS.map(() => 9), hi = STEPS.map(() => -9), W = this.weights;
    for (let i = 0; i < this.count; i++) {
      const n = Math.round((v[i * 3 + 1] - 0.1) / 0.02);
      if (W[i * 4 + 3] > 200 && n >= 0 && n < STEPS.length) { lo[n] = Math.min(lo[n], v[i * 3]); hi[n] = Math.max(hi[n], v[i * 3]); }
    }
    return lo.map((a, i) => (hi[i] > a && STEPS[i] < 0.43 ? (a + hi[i]) / 2 : NaN));
  }

  /// A figure's depth, its middle, and its width at each step, without the arms.
  #extents(v) {
    const T = this.tris, W = this.weights, e = STEPS.map(() => [9, -9, 9, -9]);
    for (let t = 0; t < T.length; t += 3) {
      const a = T[t] * 3, b = T[t + 1] * 3, c = T[t + 2] * 3;
      if (W[T[t] * 4] + W[T[t] * 4 + 1] >= 90) continue;
      const lo = Math.min(v[a + 1], v[b + 1], v[c + 1]), hi = Math.max(v[a + 1], v[b + 1], v[c + 1]);
      for (let n = Math.max(Math.ceil((lo - 0.1) / 0.02), 0); n < STEPS.length && STEPS[n] <= hi; n++) {
        const y = STEPS[n], s = e[n];
        for (let k = 0; k < 3; k++) {
          const p = k ? (k > 1 ? c : b) : a, q = k ? (k > 1 ? a : c) : b;
          if ((v[p + 1] > y) === (v[q + 1] > y)) continue;
          const m = (y - v[p + 1]) / (v[q + 1] - v[p + 1]), x = v[p] + (v[q] - v[p]) * m, z = v[p + 2] + (v[q + 2] - v[p + 2]) * m;
          s[0] = Math.min(s[0], x); s[1] = Math.max(s[1], x); s[2] = Math.min(s[2], z); s[3] = Math.max(s[3], z);
        }
      }
    }
    return e.map(([a, b, c, d]) => ({ width: b - a, depth: d - c, middle: (c + d) / 2 }));
  }

  // MARK: Sizes

  /// The figure with these sizes (cm) at this height: positions in cm, feet at 0.
  shape(known, heightCm) {
    const sizes = filled(known), scale = Object.fromEntries(NAMES.map(k => [k, 1]));
    const some = [...new Set(NAMES.flatMap(k => Array.from(this.#near(k), t => [this.tris[t], this.tris[t + 1], this.tris[t + 2]]).flat()))], v = new Float32Array(this.base.length);
    // Parts next to each other share a little, so it takes a few rounds, with only the points round the cuts.
    for (let n = 0; n < 7; n++) {
      this.#build(v, scale, heightCm, some);
      for (const k of NAMES) if (sizes[k]) scale[k] *= sizes[k] / this.size(v, k, heightCm);
      if (!sizes.highHips) scale.highHips = (scale.waist + scale.hips) / 2;
      for (const side of ['Right', 'Left']) if (!sizes[`forearm${side}`]) scale[`forearm${side}`] = scale[`upperArm${side}`];
    }
    return this.#build(v, scale, heightCm);
  }

  #build(out, s, heightCm, some = null) {
    // From one place to the next, without steps. Above the chest it goes back to the figure's own.
    const torso = table(y => between([[0.44, s.hips], [0.505, s.hips], [0.565, s.highHips], [0.625, s.waist], [0.735, s.chest], [0.80, 1 + (s.chest - 1) * 0.6], [0.87, 1]], y));
    // A limb is mostly muscle and fat in its thick parts, and bone at the joints: those change less.
    const part = (up, low, top = up) => table(k => between([[0, top], [0.15, top], [0.4, up], [0.6, up], [1, 1 + (up + low - 2) * 0.3], [1.2, low], [1.4, low], [2, 1 + (low - 1) * 0.3]], k), 2);
    const limbs = [part(s.upperArmRight, s.forearmRight), part(s.upperArmLeft, s.forearmLeft), part(s.thighRight, s.calfRight, s.hips), part(s.thighLeft, s.calfLeft, s.hips)];
    // Hands and feet are a little bigger on a bigger body, all over.
    const ends = [s.forearmRight, s.forearmLeft, s.calfRight, s.calfLeft].map(k => (k - 1) * 0.15);
    // A wider trunk carries the arms out with it, and wider hips the top of the legs.
    const arm = (torso(0.77) - 1) * 0.085, hip = (s.hips - 1) * Math.abs(this.bones[2][0][0]), ankle = this.bones[2][2][1], top = this.bones[2][0][1];
    const { base, weights: W, fields } = this, along = this.#alongs, n = some ? some.length : this.count, mid = fields && this.#middle;
    for (let c = 0; c < n; c++) {
      const i = some ? some[c] : c, a = i * 4, x = base[i * 3], y = base[i * 3 + 1], z = base[i * 3 + 2];
      let rest = 1, X = x, Y = y, Z = z, arms = 0;
      for (let l = 0; l < 4; l++) {
        if (!W[a + l]) continue;
        const w = W[a + l] / 255, m = along[l], t = m[a], side = l & 1 ? 1 : -1;
        rest -= w;
        const k = w * (limbs[l](t) - 1), u = Math.min(Math.max((t - 1.9) / 0.25, 0), 1), end = u * u * (3 - 2 * u), e = this.bones[l][2], g = end * w * ends[l], r = (1 - end) * k;
        // From the wrist or ankle on, evenly round that joint, with the soles on the floor.
        X += r * (x - m[a + 1]) + g * (x - e[0]); Y += r * (y - m[a + 2]) + (l < 2 ? g * (y - e[1]) : 0); Z += r * (z - m[a + 3]) + g * (z - e[2]);
        if (l < 2) { arms += w; X += side * w * arm; } else X += side * w * (hip * Math.min(Math.max((y - ankle) / (top - ankle), 0), 1) + (fields ? fields.apart(y) : 0));
      }
      if (rest < 0) rest = 0;
      const k = rest * (torso(y) - 1);
      X += k * x; Z += k * z;
      if (fields) {
        // Deeper and narrower by the same share, round the middle of the body: the sizes stay with `s`.
        const deep = rest * fields.deep(y) / 2, full = rest * fields.full(y), m = mid(y);
        X *= Math.exp(full - deep); Z = m + (Z - m) * Math.exp(full + deep);
        Z += (1 - arms) * fields.forward(y) + arms * fields.forward(0.8);  // arms go with the shoulders
      }
      out[i * 3] = X * heightCm; out[i * 3 + 1] = Y * heightCm; out[i * 3 + 2] = Z * heightCm;
    }
    return out;
  }

  /// The middle of the body from front to back, by height.
  get #middle() {
    if (this.middles) return this.middles;
    const e = this.#extents(this.base);
    return this.middles = table(y => between(STEPS.map((s, i) => [s, e[i].middle]), y));
  }

  /// The triangles that can come near a place's cut: where each starts in `tris`. Worked out once, generously.
  #near(part) {
    this.cuts ??= {};
    return this.cuts[part] ??= (() => {
      const { limb } = PLACES[part], W = this.weights, T = this.tris, v = this.base, out = [], { o, n } = this.#plane(part);
      const mine = i => (limb === undefined ? W[i * 4] + W[i * 4 + 1] < 90 : W[i * 4 + limb] > 128);
      for (let t = 0; t < T.length; t += 3) {
        const i = T[t] * 3;
        if (Math.abs((v[i] - o[0]) * n[0] + (v[i + 1] - o[1]) * n[1] + (v[i + 2] - o[2]) * n[2]) < 0.07 && mine(T[t]) && mine(T[t + 1]) && mine(T[t + 2])) out.push(t);
      }
      return Uint32Array.from(out);
    })();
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
    const plane = this.#plane(part), o = plane.o.map(x => x * heightCm), n = plane.n;
    const x = unit(cross(n, [0, 0, 1])), y = cross(x, n), pts = [], T = this.tris;
    const off = i => (v[i * 3] - o[0]) * n[0] + (v[i * 3 + 1] - o[1]) * n[1] + (v[i * 3 + 2] - o[2]) * n[2];
    for (const t of this.#near(part)) {
      const a = off(T[t]), b = off(T[t + 1]), c = off(T[t + 2]);
      if ((a > 0) === (b > 0) && (b > 0) === (c > 0)) continue;
      const d = [a, b, c];
      for (let e = 0; e < 3; e++) {
        const f = (e + 1) % 3;
        if ((d[e] > 0) === (d[f] > 0)) continue;
        const k = d[e] / (d[e] - d[f]), p = sub(this.#p(v, T[t + e]), o), q = sub(this.#p(v, T[t + f]), o), r = p.map((a, i) => a + (q[i] - a) * k);
        pts.push([dot(r, x), dot(r, y)]);
      }
    }
    return { ring: hull(pts), middle: o };
  }

  size(v, part, heightCm) { return round(this.cut(v, part, heightCm).ring); }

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

const VERTEX = `attribute vec3 p, n; attribute float d; uniform mat4 m; uniform mat3 r; varying vec3 N; varying float D;
void main() { N = r * n; D = d; gl_Position = m * vec4(p, 1.); }`;
const PIXEL = `precision mediump float; varying vec3 N; varying float D; uniform float shell, tint;
void main() {
  vec3 n = normalize(N); float edge = 1. - abs(n.z);
  if (shell > .5) { if (abs(D) < .05) discard; gl_FragColor = vec4(1., 1., 1., (.20 + .65 * edge * edge) * smoothstep(.05, .5, abs(D))); return; }
  vec3 c = vec3(.60, .63, .61);
  float k = tint * smoothstep(.05, .9, abs(D));
  c = mix(c, D < 0. ? vec3(.16, .72, .90) : vec3(1., .58, .22), k);
  float light = .30 + .62 * max(dot(n, normalize(vec3(-.45, .55, .75))), 0.) + .22 * max(dot(n, normalize(vec3(.8, .1, .3))), 0.);
  gl_FragColor = vec4(c * light, 1.);
}`;

class Viewer {
  constructor(canvas) {
    this.canvas = canvas;
    const gl = this.gl = canvas.getContext('webgl', { antialias: true, alpha: true });
    if (!gl) throw new Error('This browser can’t draw in 3D.');
    Object.assign(this, { yaw: -0.5, pitch: 0.05, zoom: 1, focus: null, show: 'both', now: null });
    this.#start();
    canvas.addEventListener('webglcontextlost', e => e.preventDefault());
    canvas.addEventListener('webglcontextrestored', () => { this.#start(); if (this.bodies) this.set(...this.bodies); });
    const held = new Map();
    let gap = 0;
    canvas.addEventListener('pointerdown', e => { held.set(e.pointerId, e); canvas.setPointerCapture(e.pointerId); gap = 0; });
    for (const t of ['pointerup', 'pointercancel']) canvas.addEventListener(t, e => { held.delete(e.pointerId); gap = 0; });
    canvas.addEventListener('pointermove', e => {
      const was = held.get(e.pointerId);
      if (!was) return;
      held.set(e.pointerId, e);
      if (held.size > 1) {
        const [a, b] = [...held.values()], g = Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY);
        if (gap) this.zoomBy(g / gap);
        gap = g;
        return;
      }
      this.yaw += (e.clientX - was.clientX) * 0.01;
      this.pitch = Math.min(1.2, Math.max(-0.6, this.pitch + (e.clientY - was.clientY) * 0.006));
      this.draw();
    });
    canvas.addEventListener('wheel', e => { if (e.ctrlKey) { e.preventDefault(); this.zoomBy(Math.exp(-e.deltaY * 0.01)); } }, { passive: false });
    canvas.addEventListener('keydown', e => {
      const k = { ArrowLeft: -0.2, ArrowRight: 0.2 }[e.key];
      if (k) { e.preventDefault(); this.yaw += k; this.draw(); }
    });
    this.sizer = new ResizeObserver(() => this.draw());
    this.sizer.observe(canvas);
  }

  #start() {
    const gl = this.gl, program = gl.createProgram();
    for (const [type, text] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, PIXEL]]) {
      const s = gl.createShader(type);
      gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(program, s);
    }
    gl.linkProgram(program); gl.useProgram(program);
    this.at = Object.fromEntries(['p', 'n', 'd'].map(k => [k, gl.getAttribLocation(program, k)]));
    this.to = Object.fromEntries(['m', 'r', 'shell', 'tint'].map(k => [k, gl.getUniformLocation(program, k)]));
    this.buffers = {};
    gl.enable(gl.DEPTH_TEST); gl.enable(gl.CULL_FACE);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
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
    if (times !== 1) before = before.map((v, i) => after[i] + (v - after[i]) * times);
    const nb = figure.normals(before), na = figure.normals(after), d = new Float32Array(after.length / 3);
    for (let i = 0; i < d.length; i++) for (let k = 0; k < 3; k++) d[i] += (after[i * 3 + k] - before[i * 3 + k]) * na[i * 3 + k] / times;
    for (const [n, v] of Object.entries({ bp: before, bn: nb, ap: after, an: na, d })) this.#fill(n, v);
    this.#fill('tris', figure.tris, this.gl.ELEMENT_ARRAY_BUFFER);
    this.tris = figure.tris.length;
    this.draw();
  }

  zoomBy(k) { this.zoom = Math.min(8, Math.max(1, this.zoom * k)); this.draw(); }

  /// Turns and moves to a view: {yaw, pitch, zoom, focus: [x, y, z] in cm or null for the whole body}.
  go(to) {
    const end = { yaw: this.yaw, pitch: this.pitch, zoom: this.zoom, ...to }, from = { yaw: this.yaw, pitch: this.pitch, zoom: this.zoom };
    const whole = [0, this.height / 2, 0], a = this.focus || whole, b = to.focus === undefined ? a : to.focus || whole;
    end.yaw = from.yaw + Math.atan2(Math.sin(end.yaw - from.yaw), Math.cos(end.yaw - from.yaw));  // the short way round
    cancelAnimationFrame(this.moving);
    const t0 = performance.now(), long = matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 450;
    const step = now => {
      const t = long ? Math.min((now - t0) / long, 1) : 1, k = t <= 0 ? 0 : 1 - (1 - t) ** 3;
      for (const n in from) this[n] = from[n] + (end[n] - from[n]) * k;
      this.focus = a.map((v, i) => v + (b[i] - v) * k);
      this.draw();
      if (t < 1) this.moving = requestAnimationFrame(step);
    };
    step(long ? t0 : t0 + 1);
  }

  draw() {
    const gl = this.gl, c = this.canvas, r = Math.min(devicePixelRatio || 1, 2);
    const w = Math.round(c.clientWidth * r), h = Math.round(c.clientHeight * r);
    if (!w || !h || !this.tris || gl.isContextLost()) return;
    if (c.width !== w || c.height !== h) { c.width = w; c.height = h; }
    gl.viewport(0, 0, w, h);
    gl.depthMask(true); gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    const [sy, cy, sp, cp] = [Math.sin(this.yaw), Math.cos(this.yaw), Math.sin(this.pitch), Math.cos(this.pitch)];
    const R = [cy, sy * sp, -sy * cp, 0, cp, sp, sy, -cy * sp, cy * cp];  // column by column
    const f = this.focus || [0, this.height / 2, 0], turn = p => [0, 1, 2].map(i => R[i] * p[0] + R[3 + i] * p[1] + R[6 + i] * p[2]);
    const o = turn(f), sY = 2 * 0.94 / this.height * this.zoom * Math.min(1, w / h / 0.5), sX = sY * h / w, sZ = -1 / (this.height * 1.2);
    const M = [0, 1, 2].flatMap(k => [R[k * 3] * sX, R[k * 3 + 1] * sY, R[k * 3 + 2] * sZ, 0]).concat([-o[0] * sX, -o[1] * sY, -o[2] * sZ, 1]);
    gl.uniformMatrix4fv(this.to.m, false, M); gl.uniformMatrix3fv(this.to.r, false, R);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.buffers.tris);
    const body = (p, n, shell, tint) => {
      for (const [a, b, size] of [['p', p, 3], ['n', n, 3], ['d', 'd', 1]]) {
        gl.bindBuffer(gl.ARRAY_BUFFER, this.buffers[b]); gl.enableVertexAttribArray(this.at[a]); gl.vertexAttribPointer(this.at[a], size, gl.FLOAT, false, 0, 0);
      }
      gl.uniform1f(this.to.shell, shell); gl.uniform1f(this.to.tint, tint);
      gl.drawElements(gl.TRIANGLES, this.tris, gl.UNSIGNED_SHORT, 0);
    };
    gl.disable(gl.BLEND); gl.depthMask(true);
    if (this.show === 'before') return body('bp', 'bn', 0, 0);
    body('ap', 'an', 0, this.show === 'both' ? 1 : 0);
    if (this.show !== 'both') return;
    gl.enable(gl.BLEND); gl.depthMask(false);
    body('bp', 'bn', 1, 0);
  }
}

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
    this.canvas = h('canvas', { tabindex: 0, role: 'img', 'aria-label': '3D figure. Drag, or press the left and right arrow keys, to turn it.' });
    this.badge = h('span', { class: 'b3-badge', hidden: '' }, 'Differences drawn 3× bigger');
    this.stage = h('div', { class: 'b3-stage' }, this.canvas, this.badge, h('div', { class: 'b3-zoom' },
      button('+', () => this.view.zoomBy(1.4), { 'aria-label': 'Zoom in' }),
      button('−', () => (this.view.zoom < 1.5 ? this.view.go({ zoom: 1, focus: null }) : this.view.zoomBy(1 / 1.4)), { 'aria-label': 'Zoom out' })));
    this.which = h('div', { class: 'b3-set' }, ...[['before', 'Earlier'], ['both', 'Both'], ['after', 'Later']].map(([v, t]) => button(t, () => this.#which(v), { 'data-v': v })));
    const turn = h('div', { class: 'b3-set' }, ...[['Front', 0], ['Side', -Math.PI / 2], ['Back', Math.PI]].map(([t, yaw]) => button(t, () => this.view.go({ yaw, pitch: 0.05, zoom: 1, focus: null }))));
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
    this.view.go({ focus: this.figure.cut(this.after, place(key), this.heightCm).middle, zoom: 2.6, pitch: 0.25 });
    // On a phone the figure is above the list.
    const { top, bottom } = this.stage.getBoundingClientRect();
    if (top < 0 || bottom > innerHeight) this.stage.scrollIntoView({ block: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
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
