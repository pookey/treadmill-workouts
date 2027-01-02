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

/// Where an outline (closed rings, the person 1 tall, feet at 0) is body at a height: [[from, to], ...].
function spans(rings, y) {
  const x = [];
  for (const r of rings) for (let i = 0; i < r.length; i++) {
    const [a, b] = r[i], [c, d] = r[(i + 1) % r.length];
    if ((b > y) !== (d > y)) x.push(a + (c - a) * (y - b) / (d - b));
  }
  x.sort((a, b) => a - b);
  return Array.from({ length: x.length >> 1 }, (_, i) => [x[i * 2], x[i * 2 + 1]]);
}
const STEPS = Array.from({ length: 41 }, (_, i) => 0.10 + i * 0.02);  // ankles to chin
const limit = (v, by) => Math.min(Math.max(v, -by), by);
const mean = v => v.reduce((a, b) => a + b, 0) / v.length;
/// Without jumps from one step to the next.
const smooth = v => v.map((x, i) => ((v[i - 1] ?? x) + 2 * x + (v[i + 1] ?? x)) / 4);
/// Fills what isn't known (NaN) from above and below.
function bridged(v) {
  const known = v.flatMap((x, i) => (Number.isFinite(x) ? [i] : []));
  return v.map((x, i) => {
    if (Number.isFinite(x)) return x;
    const b = known.find(k => k > i), a = known.findLast(k => k < i);
    return a === undefined ? v[b] : b === undefined ? v[a] : v[a] + (v[b] - v[a]) * (i - a) / (b - a);
  });
}

/// How high the shoulders meet the neck, from how wide the body is from the front at a height. Null when it isn't clear.
function slope(wide) {
  const at = [0.20, 0.14].map(w => { for (let y = 0.88; y > 0.76; y -= 0.002) if (wide(y) > w) return y; return NaN; });
  return wide(0.88) < 0.12 && at.every(Number.isFinite) ? mean(at) : null;
}

class Figure {
  /// `raise`: how much higher the shoulders are than the standard figure's, as a share of the height.
  constructor(data, sex, raise = 0) {
    const { xyz, joints: j } = data.people[sex];
    this.tris = new Uint16Array(bytes(data.tris));
    this.weights = new Uint8Array(bytes(data.weights));
    this.base = Float32Array.from(new Int16Array(bytes(xyz)), v => v / 30000);
    this.count = this.base.length / 3;
    Object.assign(this, { data, sex });
    // The chin and the waist stay where they are, and what's between moves along.
    const up = y => y + between([[0.62, 0], [0.84, raise], [0.89, 0]], y);
    if (raise) for (let i = 1; i < this.base.length; i += 3) this.base[i] = up(this.base[i]);
    this.bones = [['r', 'shoulder', 'elbow', 'hand'], ['l', 'shoulder', 'elbow', 'hand'], ['r', 'upper-leg', 'knee', 'ankle'], ['l', 'upper-leg', 'knee', 'ankle']]
      .map(([s, ...n]) => n.map(k => { const [x, y, z] = j[`${s}-${k}`]; return [x, raise ? up(y) : y, z]; }));
    // How far along its limb each point is, and where the middle of the limb is there.
    this.along = this.bones.map((_, l) => {
      const out = new Float32Array(this.count * 4);
      for (let i = 0; i < this.count; i++) if (this.weights[i * 4 + l]) out.set(this.#nearest(l, this.#p(this.base, i)), i * 4);
      return out;
    });
  }

  #p(v, i) { return [v[i * 3], v[i * 3 + 1], v[i * 3 + 2]]; }

  #nearest(limb, p) {
    const [a, b, c] = this.bones[limb], t = (o, e) => dot(sub(p, o), sub(e, o)) / dot(sub(e, o), sub(e, o));
    const first = t(a, b), second = t(b, c), lower = first + second > 1;  // past the joint's bisector, near enough
    const k = lower ? Math.max(second, 0) : Math.min(first, 1), o = lower ? b : a, e = lower ? c : b;
    return [lower ? 1 + k : k, ...o.map((v, i) => v + (e[i] - v) * k)];
  }

  /// This figure with its shoulders as high as in the outlines of one or more check-ins: the average, as in own().
  raised(looks) {
    const middle = s => { const m = s.find(([a, b]) => a <= 0.01 && b >= -0.01); return m ? m[1] - m[0] : NaN; };
    const theirs = looks.map(l => (l.front ? slope(y => middle(spans(l.front, y))) : null)).filter(v => v !== null);
    const mine = this.shoulders ??= slope(y => this.#across(y));
    // Much further off than people differ, it's a raised arm or a bad outline.
    const by = theirs.length && mine ? mean(theirs) - mine : 0;
    return Math.abs(by) < 0.003 ? this : new Figure(this.data, this.sex, Math.min(Math.max(by, -0.045), 0.02));
  }

  /// How wide the body is from the front, arms included, without gaps from the middle.
  #across(y) {
    const s = [], T = this.tris, v = this.base;
    for (let t = 0; t < T.length; t += 3) {
      const x = [];
      for (let e = 0; e < 3; e++) {
        const a = T[t + e] * 3, b = T[t + (e + 1) % 3] * 3, p = v[a + 1], q = v[b + 1];
        if ((p > y) !== (q > y)) x.push(v[a] + (v[b] - v[a]) * (y - p) / (q - p));
      }
      if (x.length) s.push([Math.min(...x), Math.max(...x)]);
    }
    s.sort((a, b) => a[0] - b[0]);
    const whole = [];
    for (const [a, b] of s) { const last = whole.at(-1); if (last && a <= last[1] + 1e-4) last[1] = Math.max(last[1], b); else whole.push([a, b]); }
    const m = whole.find(([a, b]) => a <= 0 && b >= 0);
    return m ? m[1] - m[0] : NaN;
  }

  /// How a person's outlines differ from the plain figure at each height: `forward`, where the body is from front to
  /// back (posture); `deep`, how deep it is for its width (a stomach, a flat back); `full`, how full it is between the
  /// places with a size. `looks`: [{front, side}], the rings of one or more check-ins, averaged. Two bodies being
  /// compared share the result: how someone stands isn't a change in size. Null when there's nothing to go by.
  own(looks) {
    const mine = looks.map(l => this.#outlined(l)).filter(Boolean);
    if (!mine.length) return null;
    return Object.fromEntries(['forward', 'deep', 'full'].map(k => [k, smooth(STEPS.map((_, i) => mean(mine.map(m => m[k][i])))).map((v, i) => [STEPS[i], v])]));
  }

  #outlined({ front, side } = {}) {
    if (!front?.length || !side?.length) return null;
    const figure = this.#plain;
    // Feet point forward: the middle of the feet is ahead of the shins. From here on, forward is up.
    const feet = [0.01, 0.02, 0.03].flatMap(y => spans(side, y)).flat(), shin = spans(side, 0.16).flat();
    if (!feet.length || !shin.length) return null;
    const way = Math.min(...feet) + Math.max(...feet) >= Math.min(...shin) + Math.max(...shin) ? 1 : -1;
    const edges = STEPS.map(y => {
      // From the back to where the body ends: what's in front of a gap is an arm.
      const s = spans(side, y).map(r => r.map(v => v * way).sort((a, b) => a - b)).filter(([a, b]) => b - a > 0.03).sort((a, b) => a[0] - b[0]);
      return s[0] ?? [NaN, NaN];
    });
    // The legs stand where the figure's do.
    const legs = STEPS.flatMap((y, i) => (y > 0.15 && y < 0.41 && Number.isFinite(edges[i][0]) ? [(edges[i][0] + edges[i][1]) / 2 - figure[i].middle] : []));
    if (legs.length < 5) return null;
    const home = mean(legs), from = (i, e) => edges[i][e] - home - (figure[i].middle + (e ? 1 : -1) * figure[i].depth / 2);
    // Hands hang in front of the thighs and hips, so the front there comes from above and below. The back shows.
    // At the ankles the far foot makes the outline wider.
    const back = bridged(STEPS.map((y, i) => (y < 0.19 ? NaN : from(i, 0)))), ahead = bridged(STEPS.map((y, i) => (y < 0.19 || (y > 0.41 && y < 0.56) ? NaN : from(i, 1))));
    const shape = STEPS.map((y, i) => {
      const p = figure[i], depth = p.depth + ahead[i] - back[i];
      const mid = y > 0.47 && y < 0.69 ? spans(front, y).find(([a, b]) => a <= 0 && b >= 0) : null, wide = mid ? mid[1] - mid[0] : NaN;
      // Further up, the arms touch the body and count as width.
      const good = depth > 0.3 * p.depth && wide > 0.6 * p.width && wide < 1.7 * p.width;
      return good ? { deep: Math.log(depth / wide / (p.depth / p.width)), full: Math.log((depth + wide) / (p.depth + p.width)) } : { deep: NaN, full: NaN };
    });
    const torso = k => { const v = shape.map(s => s[k]); return v.some(Number.isFinite) ? bridged(v) : v.map(() => 0); };
    const at = (v, y) => between(STEPS.map((s, i) => [s, v[i]]), y), deep = torso('deep'), full = torso('full');
    const sizes = ['hips', 'highHips', 'waist', 'chest'].map(k => [PLACES[k].at, at(full, PLACES[k].at)]);
    const within = between.bind(null, [[0.45, 0], [0.50, 1], [0.84, 1], [0.88, 0]]);  // only the trunk
    // From the chest up there's no width to go by (the arms), so only the depth changes there.
    const high = y => between([[0.74, 0], [0.80, 1]], y), thick = i => limit(Math.log(Math.max(figure[i].depth + ahead[i] - back[i], 0.02) / figure[i].depth), 0.4);
    const mix = (y, low, top) => within(y) * ((1 - high(y)) * low + high(y) * top);
    return {
      forward: STEPS.map((_, i) => limit((ahead[i] + back[i]) / 2, 0.06)),
      deep: STEPS.map((y, i) => mix(y, limit(deep[i], 0.4), thick(i))),
      full: STEPS.map((y, i) => mix(y, limit(full[i] - between(sizes, y), 0.12), thick(i) / 2)),
    };
  }

  get #plain() { return this.extents ??= STEPS.map(y => this.#extent(y)); }

  /// The plain figure's own depth, its middle, and its width without the arms at a height.
  #extent(y) {
    const z = [], x = [], T = this.tris;
    for (let t = 0; t < T.length; t += 3) {
      const id = [T[t], T[t + 1], T[t + 2]];
      if (id.some(i => this.weights[i * 4] + this.weights[i * 4 + 1] >= 90)) continue;
      const q = id.map(i => this.#p(this.base, i));
      for (let e = 0; e < 3; e++) {
        const a = q[e], b = q[(e + 1) % 3];
        if ((a[1] > y) === (b[1] > y)) continue;
        const k = (y - a[1]) / (b[1] - a[1]);
        x.push(a[0] + (b[0] - a[0]) * k); z.push(a[2] + (b[2] - a[2]) * k);
      }
    }
    const a = Math.min(...z), b = Math.max(...z);
    return { middle: (a + b) / 2, depth: b - a, width: Math.max(...x) - Math.min(...x) };
  }

  /// The figure with these sizes (cm) at this height: positions in cm, feet at 0. `own`: what own() gave, if anything.
  shape(known, heightCm, own = null) {
    const sizes = filled(known);
    const scale = Object.fromEntries(Object.keys(PLACES).map(k => [k, 1]));
    let v;
    // Parts next to each other share a little, so it takes a few rounds.
    for (let n = 0; n < 7; n++) {
      v = this.#build(scale, heightCm, own);
      if (n === 6) break;
      for (const k in PLACES) if (sizes[k]) scale[k] *= sizes[k] / this.size(v, k, heightCm);
      if (!sizes.highHips) scale.highHips = (scale.waist + scale.hips) / 2;
      for (const side of ['Right', 'Left']) if (!sizes[`forearm${side}`]) scale[`forearm${side}`] = scale[`upperArm${side}`];
    }
    return v;
  }

  #build(s, heightCm, own) {
    const torso = [[0.44, s.hips], [0.505, s.hips], [0.565, s.highHips], [0.625, s.waist], [0.735, s.chest], [0.80, 1 + (s.chest - 1) * 0.5], [0.86, 1]];
    const part = (up, low, top = up) => [[0, top], [0.15, top], [0.4, up], [0.6, up], [1, 1 + (up + low - 2) * 0.4], [1.2, low], [1.4, low], [2, 1 + (low - 1) * 0.25]];
    const limbs = [part(s.upperArmRight, s.forearmRight), part(s.upperArmLeft, s.forearmLeft), part(s.thighRight, s.calfRight, s.hips), part(s.thighLeft, s.calfLeft, s.hips)];
    const out = new Float32Array(this.base.length);
    for (let i = 0; i < this.count; i++) {
      const p = this.#p(this.base, i), q = [...p];
      let rest = 1;
      for (let l = 0; l < 4; l++) {
        const w = this.weights[i * 4 + l] / 255;
        if (!w) continue;
        rest -= w;
        const a = i * 4, m = this.along[l], k = w * (between(limbs[l], m[a]) - 1);
        for (let d = 0; d < 3; d++) q[d] += k * (p[d] - m[a + 1 + d]);
      }
      const k = Math.max(rest, 0) * (between(torso, p[1]) - 1);
      q[0] += k * p[0]; q[2] += k * p[2];
      if (own) {
        // Deeper and narrower by the same share, round the middle of the body: the sizes stay with `s`.
        const w = Math.max(rest, 0), deep = w * between(own.deep, p[1]) / 2, full = w * between(own.full, p[1]), m = this.#middle(p[1]);
        q[0] *= Math.exp(full - deep); q[2] = m + (q[2] - m) * Math.exp(full + deep);
        const arm = (this.weights[i * 4] + this.weights[i * 4 + 1]) / 255;  // arms go with the shoulders
        q[2] += (1 - arm) * between(own.forward, p[1]) + arm * between(own.forward, 0.8);
      }
      for (let d = 0; d < 3; d++) out[i * 3 + d] = q[d] * heightCm;
    }
    return out;
  }

  #middle(y) {
    const i = Math.min(Math.max((y - STEPS[0]) / 0.02, 0), STEPS.length - 1), a = Math.floor(i), b = Math.min(a + 1, STEPS.length - 1);
    const figure = this.#plain;
    return figure[a].middle + (figure[b].middle - figure[a].middle) * (i - a);
  }

  /// The cut a tape would follow: {ring: [[x, y] in cm], middle, across}.
  cut(v, part, heightCm) {
    const { limb, at } = PLACES[part];
    let o = [0, at * heightCm, 0], n = [0, 1, 0];
    if (limb !== undefined) {
      const [a, b, c] = this.bones[limb], k = at > 1 ? at - 1 : at, [s, e] = at > 1 ? [b, c] : [a, b];
      o = s.map((x, i) => (x + (e[i] - x) * k) * heightCm);
      n = unit(sub(e, s));
    }
    const x = unit(cross(n, [0, 0, 1])), y = cross(x, n), W = this.weights, pts = [];
    const mine = i => limb === undefined ? W[i * 4] + W[i * 4 + 1] < 90 : W[i * 4 + limb] > 128;
    for (let t = 0; t < this.tris.length; t += 3) {
      const id = [this.tris[t], this.tris[t + 1], this.tris[t + 2]];
      const d = id.map(i => (v[i * 3] - o[0]) * n[0] + (v[i * 3 + 1] - o[1]) * n[1] + (v[i * 3 + 2] - o[2]) * n[2]);
      if ((d[0] > 0) === (d[1] > 0) && (d[1] > 0) === (d[2] > 0) || !id.every(mine)) continue;
      for (let e = 0; e < 3; e++) {
        const f = (e + 1) % 3;
        if ((d[e] > 0) === (d[f] > 0)) continue;
        const k = d[e] / (d[e] - d[f]), p = sub(this.#p(v, id[e]), o), q = sub(this.#p(v, id[f]), o), r = p.map((a, i) => a + (q[i] - a) * k);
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

/// How open to the light each point of a body is, for soft shadows under the chin, arms and between the fingers: how much
/// of what's above its skin it can see (the last of four numbers), and which way the open part lies (the first three).
/// The body is seen from all round as heights on a grid, and a point is hidden from a side when something there is higher.
/// Yields now and then, so a slow phone can draw meanwhile. Also gives the shadow on the floor, from the view from below.
function* openness(v, normals, tris, height, views = 40) {
  const S = 360, k = S / (1.3 * height), count = v.length / 3, sum = new Float32Array(count * 4), all = new Float32Array(count), floor = new Float32Array(S * S);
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
    const to = Float32Array.from(from, x => x * 2), times = new Float32Array(count).fill(2);
    for (let t = 0; t < tris.length; t++) {
      const a = tris[t], b = tris[t % 3 === 2 ? t - 2 : t + 1];
      times[a]++;
      for (let d = 0; d < 4; d++) to[a * 4 + d] += from[b * 4 + d];
    }
    for (let i = 0; i < to.length; i++) to[i] /= times[i >> 2];
    from = to;
    yield;
  }
  // The floor: dark and sharp where the feet touch it, faint and wide under the rest.
  const shade = (reach, blur, strength) => {
    let m = floor.map(h => strength * Math.exp(-h / (reach * height)));
    for (const [step, next] of [[1, S], [S, 1]]) for (let n = 0; n < 2; n++) {
      const o = new Float32Array(m.length), r = Math.round(blur * S);
      for (let line = 0; line < S; line++) for (let i = -r, run = 0; i < S; i++) {
        if (i + r < S) run += m[line * next + (i + r) * step];
        if (i - r > 0) run -= m[line * next + (i - r - 1) * step];
        if (i >= 0) o[line * next + i * step] = run / (2 * r + 1);
      }
      m = o;
    }
    return m;
  };
  const near = shade(0.012, 0.007, 1);
  yield;
  const mid = shade(0.05, 0.03, 0.8);
  yield;
  const wide = shade(0.6, 0.085, 0.75), side = S / 2, shadow = new Uint8Array(side * side);
  // Half the size is plenty for something this soft.
  for (let i = 0; i < shadow.length; i++) { const j = (i / side | 0) * 2 * S + i % side * 2; shadow[i] = 255 * (1 - (1 - near[j]) * (1 - mid[j]) * (1 - wide[j])); }
  return { open: Int8Array.from(from, x => Math.round(Math.min(Math.max(x, -1), 1) * 127)), shadow, side };
}

// The body. It turns in front of fixed lights, like on a turntable: a large soft one up on the left, a weak one from all
// round, and two from behind that draw the edges. Light is added up in linear values and turned into screen values last.
const LENS = 2.7;  // how far the camera is, in body heights: about an 85 mm portrait lens, so near hands don't look big
const VERTEX = `precision highp float;
attribute vec3 p, n; attribute vec4 o; attribute float d;
uniform mat3 r; uniform vec3 f; uniform vec4 s; uniform float soft;
varying vec3 N, V; varying vec4 O; varying float D;
void main() {
  vec3 e = r * (p - f);
  N = r * n; D = d; O = mix(vec4(N, 1.), vec4(r * o.xyz, o.w), soft); V = vec3(0., 0., s.w) - e;
  float far = s.w - e.z;
  gl_Position = vec4(e.xy * s.xy, far * 1.95 / s.w - 1.46, far / s.w);
}`;
const PIXEL = `#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
varying vec3 N, V; varying vec4 O; varying float D; uniform float shell, tint; uniform vec3 clay;
const vec3 KEY = vec3(-.62, .58, .53), LEFT = vec3(-.83, .18, -.53), RIGHT = vec3(.80, .28, -.53);
void main() {
  vec3 n = normalize(N), v = normalize(V);
  float face = clamp(dot(n, v), 0., 1.), edge = 1. - face, moved = abs(D);
  if (shell > .5) {
    if (moved < .05) discard;
    float a = (.05 + .80 * edge * edge) * smoothstep(.05, .5, moved);
    gl_FragColor = vec4(a); return;
  }
  float k = tint * .92 * (1. - exp(-max(moved - .05, 0.) * 2.6));  // stronger for more
  vec3 c = mix(clay, D < 0. ? vec3(.018, .30, .56) : vec3(.84, .235, .030), k);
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
    Object.assign(this, { ...HOME, zoom: 1, focus: null, show: 'both', soft: 0, spin: 0 });
    this.#start();
    canvas.addEventListener('webglcontextlost', e => { e.preventDefault(); this.ready = false; });
    canvas.addEventListener('webglcontextrestored', () => { this.#start(); if (this.bodies) this.set(...this.bodies); this.tape(this.ring); });
    this.#hands();
    this.sizer = new ResizeObserver(() => this.draw());
    this.sizer.observe(canvas);
  }

  /// Turning with a finger, the mouse or keys; zooming with two fingers, a trackpad, keys or two quick taps.
  #hands() {
    const c = this.canvas, held = new Map();
    let gap = 0, middle, tap = null, down = null;
    const pair = () => { const [a, b] = [...held.values()]; return [Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY), [(a.clientX + b.clientX) / 2, (a.clientY + b.clientY) / 2]]; };
    c.addEventListener('pointerdown', e => {
      this.move = null; this.spin = 0; this.held = true;
      held.set(e.pointerId, e); c.setPointerCapture(e.pointerId);
      down = held.size === 1 ? e : null;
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
    // The soft shadows take a moment: the body is drawn at once, and they fade in. Both bodies share them.
    if (this.shaded?.of !== after) {
      this.shaded = { of: after, work: openness(after, na, figure.tris, heightCm) };
      this.soft = 0;
      this.#fill('o', new Int8Array(after.length / 3 * 4));
    } else if (this.shaded.open) this.#shade();
    this.draw();
    this.#next();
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
    const dt = Math.min(now - (this.last ?? now - 16), 50), m = this.move;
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
    if (this.shaded?.work) {
      const until = performance.now() + 9;
      do {
        const { done, value } = this.shaded.work.next();
        if (done) { Object.assign(this.shaded, value, { work: null }); if (this.ready) this.#shade(); }
      } while (this.shaded.work && performance.now() < until);
      more = true;
    } else if (this.soft < 1 && this.ready && this.shaded) { draw = true; this.soft = Math.min(this.soft + dt / 350, 1); more ||= this.soft < 1; }
    if (draw) this.draw();
    this.last = more ? now : undefined;
    if (more) this.#next();
  }

  draw() {
    const gl = this.gl, c = this.canvas, wide = c.clientWidth, tall = c.clientHeight;
    if (!wide || !tall || !this.ready || gl.isContextLost()) return;
    const r = Math.min(devicePixelRatio || 1, 3, Math.sqrt(2.4e6 / (wide * tall))), w = Math.round(wide * r), h = Math.round(tall * r);
    if (c.width !== w || c.height !== h) { c.width = w; c.height = h; }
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
      use(this.look.body, { p: [p, 3], n: [n, 3], o: ['o', 4, gl.BYTE], d: ['d', 1] });
      gl.uniform1f(to.shell, shell); gl.uniform1f(to.tint, tint); gl.uniform1f(to.soft, this.soft);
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
    const { before, after } = believable(parts), f = (this.figures[sex] ||= new Figure(this.data, sex)).raised(looks), own = f.own(looks);
    Object.assign(this, { figure: f, heightCm, parts, single, before: f.shape(before, heightCm, own), after: single ? null : f.shape(after, heightCm, own) });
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
