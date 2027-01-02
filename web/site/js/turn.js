// Sizes from someone turning once on the spot in front of the camera. Being tried out beside the photos: nothing in
// the trends uses it yet. The same sums as the iPhone app (macos/Sources/PadKit/Body/BodyTurn.swift), which also says
// why they work, and checked against it: see web/test.
//
// A sample is {time: seconds, shape: Shape, joints: {name: {x, y}}}.
import { front, levels, side, sizes } from './body.js';

/// As `BodyTurn.method`: goes up when a turn measures differently.
export const TURN_METHOD = 2;

const FEWEST = 24;
const width = r => r.to - r.from;
const median = v => [...v].sort((a, b) => a - b)[v.length >> 1];
const sum = v => v.reduce((a, b) => a + b, 0);

// MARK: How far round

/// How far apart the shoulders look, as a share of the height. Sideways, one often isn't found: that counts as none.
export function across(j) {
  const all = Object.values(j), l = j.leftShoulder, r = j.rightShoulder;
  if (all.length < 5) return null;
  if (!l || !r) return 0;
  const ys = all.map(p => p.y), tall = Math.max(...ys) - Math.min(...ys);
  return tall > 0 ? Math.abs(l.x - r.x) / tall : null;
}

/// Facing, sideways, back, sideways, facing: [from, to (past the end)] of each in turn, as far as the turn has got.
function phases(u) {
  const out = [];
  let start = 0, last = 0;
  u.forEach((v, i) => {
    const wide = out.length % 2 === 0;
    if (wide ? v > 0.8 : v < 0.5) last = i;
    else if (last >= start && (wide ? v < 0.5 : v > 0.8)) { out.push([start, last + 1]); start = last = i; }
  });
  if (u.length && last >= start && (out.length % 2 === 0 ? u[start] > 0.8 : u[u.length - 1] < 0.8)) out.push([start, last + 1]);
  return out;
}

/// The shoulders' width as a share of their widest, without jumps shorter than half a second or so.
function widths(a, t) {
  const smooth = a.map((_, i) => {
    let from = i, to = i;
    while (from > 0 && t[i] - t[from - 1] < 0.65) from--;
    while (to < a.length - 1 && t[to + 1] - t[i] < 0.65) to++;
    return median(a.slice(from, to + 1));
  });
  const widest = [...smooth].sort((x, y) => x - y)[Math.min(smooth.length - 1, Math.trunc(smooth.length * 0.9))];
  return widest > 0 ? smooth.map(v => Math.min(v / widest, 1)) : smooth;
}

const shoulders = samples => samples.map(s => ({ time: s.time, a: across(s.joints) })).filter(s => s.a !== null);

/// Quarters of the turn done so far, 0 to 4. Starts from facing the camera.
export function quarters(samples) {
  const seen = shoulders(samples);
  return seen.length < 5 ? 0 : Math.min(Math.max(phases(widths(seen.map(s => s.a), seen.map(s => s.time))).length - 1, 0), 4);
}

/// Each sample's direction in radians: 0 facing, pi with the back to the camera, 2 pi facing again. Null if not once round.
export function angles(samples) {
  const seen = shoulders(samples);
  if (seen.length < 12) return null;
  const t = seen.map(s => s.time), u = widths(seen.map(s => s.a), t), p = phases(u), { PI } = Math;
  if (p.length < 5) return null;
  // The middle of each phase is known; between them, the shoulders' width says how far.
  const known = [[t[0], 0], ...[1, 2, 3].map(q => [(t[p[q][0]] + t[p[q][1] - 1]) / 2, q * PI / 2]), [t[t.length - 1], 2 * PI]], mids = known.map(k => k[0]);
  t.forEach((time, k) => {
    if (!(u[k] > 0.35 && u[k] < 0.9)) return;
    const off = Math.acos(u[k]), part = Math.max(mids.findLastIndex(m => m <= time), 0);
    known.push([time, [off, PI - off, PI + off, 2 * PI - off][Math.min(part, 3)]]);
  });
  known.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const angle = rising(known.map(k => k[1]));
  return samples.map(s => {
    const j = known.findIndex(k => k[0] >= s.time);
    if (j < 0) return angle[angle.length - 1];
    if (!j) return angle[0];
    const a = known[j - 1][0], b = known[j][0];
    return b > a ? angle[j - 1] + (angle[j] - angle[j - 1]) * (s.time - a) / (b - a) : angle[j];
  });
}

/// The nearest run of numbers that never falls: nobody turns back.
function rising(v) {
  const blocks = [], mean = b => b.sum / b.n;
  for (const x of v) {
    blocks.push({ sum: x, n: 1 });
    while (blocks.length > 1 && mean(blocks[blocks.length - 2]) > mean(blocks[blocks.length - 1])) {
      const b = blocks.pop(), a = blocks[blocks.length - 1];
      a.sum += b.sum; a.n += b.n;
    }
  }
  return blocks.flatMap(b => Array(b.n).fill(mean(b)));
}

// MARK: Sizes

/// Percent of the way from crown to feet.
const BANDS = { chest: [25, 28], waist: [37, 41], highHips: [42, 46], hips: [48, 52] };

/// `arms`: 'out', away from the sides, or 'up', hands behind the head. Gives {sizes, asPhotos, frames}, or {problem} to show.
export function measureTurn(samples, arms, p, usualLevels = null) {
  const few = { problem: 'Too little of it showed all of you, from head to feet.' }, round = { problem: 'It didn’t see you turn all the way round.' };
  // Which way round comes from every moment, also those with the head out of the picture.
  const all = angles(samples), measurable = framed(samples);
  if (measurable.length < FEWEST) return few;
  if (!all) return round;
  const angle = measurable.map(f => all[f.index]), seen = placed(measurable.map(f => ({ ...samples[f.index], ...f })), angle);
  if (!seen) return few;

  // One set of levels for the whole turn, from the moments facing the camera.
  const near = (v, i) => Math.abs(v(angle[i])) > 0.9;
  const l = levels(seen.filter((_, i) => near(Math.cos, i)).map(s => ({ frame: { view: 'front', joints: s.joints }, shape: s.shape })), usualLevels);
  seen.forEach(s => { s.shape.levels = l; });

  // The photos' sums: everything within about 25 degrees of facing, turned away or sideways.
  const fronts = [], sides = [];
  seen.forEach((s, i) => {
    if (near(Math.cos, i)) {
      const f = front(s.shape);
      if (Math.cos(angle[i]) < 0) f.sides.reverse();  // from behind, the person's right is on the right
      fronts.push(f);
    } else if (near(Math.sin, i)) sides.push(side(s.shape).depth);
  });
  if (!fronts.length || !sides.length) return round;
  const depth = { depth: middles(sides) }, asPhotos = middles(fronts.map(f => sizes(f, depth, p))), out = { ...asPhotos };
  if (arms === 'up') for (const k of ['chest', 'upperArm', 'upperArmRight', 'upperArmLeft', 'forearmRight', 'forearmLeft']) delete out[k];

  for (const [part, band] of Object.entries(BANDS)) {
    if (part === 'chest' && arms !== 'up') continue;
    const w = seen.flatMap(({ shape: s }, i) => {
      const c = s.centre, above = part === 'hips' ? s.waistWidth(c) : null, rows = [];
      for (let y = Math.trunc(band[0] / 100 * s.height); y < Math.trunc(band[1] / 100 * s.height); y++) {
        const r = above === null ? s.rows[y].find(q => q.from <= c && c < q.to) : null, v = above === null ? r && width(r) : s.acrossHips(y, c, above);
        if (v) rows.push(v);
      }
      return rows.length ? [[angle[i], sum(rows) / rows.length / s.height]] : [];
    });
    const m = meanWidth(w);
    if (m === null) delete out[part]; else out[part] = Math.PI * m * p.heightCm;
  }
  return { sizes: out, asPhotos, frames: seen.length };
}

/// The moments that can be measured: where the neck is, and how far the ankles are below it. Side-on, often only the
/// near shoulder is found, which looks higher than the far one; so the neck comes from the moments just before and
/// after that show both, and the ankles too. Feet out of the picture don't do, and neither does a stoop.
function framed(samples) {
  const mid = (a, b) => samples.flatMap(({ time, joints: j }) => (j[a] && j[b] ? [[time, (j[a].y + j[b].y) / 2]] : []));
  const necks = mid('leftShoulder', 'rightShoulder'), ankles = mid('leftAnkle', 'rightAnkle');
  if (necks.length < 12 || ankles.length < 12) return [];
  const neck = steady(necks), ankle = steady(ankles);
  return samples.flatMap(({ time: t, shape: s }, index) => {
    if (!s || s.height < 150 || s.top + s.height >= s.maskHeight) return [];
    const n = at(t, neck), span = at(t, ankle) - n, here = necks.find(p => p[0] === t);
    return span > 0.5 * s.height && span < s.height && !(here && Math.abs(here[1] - n) > 0.06 * span) ? [{ index, neck: n, span }] : [];
  });
}

/// Without what lasts shorter than half a second or so.
function steady(v) {
  return v.map(([t]) => {
    const near = v.filter(p => Math.abs(p[0] - t) < 0.65).map(p => p[1]).sort((a, b) => a - b), n = near.length;
    return [t, (near[(n - 1) >> 1] + near[n >> 1]) / 2];
  });
}

function at(t, v) {
  const j = v.findIndex(p => p[0] >= t);
  if (j < 0) return v[v.length - 1][1];
  if (!j || v[j][0] <= v[j - 1][0]) return v[j][1];
  return v[j - 1][1] + (v[j][1] - v[j - 1][1]) * (t - v[j - 1][0]) / (v[j][0] - v[j - 1][0]);
}

/// Crown and feet by the joints. People come nearer as they turn, until their head leaves the picture; an elbow can be
/// higher than the crown; and toes pointing at the camera look lower than they are. So how far the crown is above the
/// neck, and the soles below the ankles, comes from the moments facing the camera that show all of it.
function placed(f, angle) {
  const whole = f.filter((s, i) => Math.cos(angle[i]) > 0.9 && s.shape.isWhole);
  if (whole.length < 3) return null;
  const above = median(whole.map(s => (s.neck - s.shape.top) / s.span)), below = median(whole.map(s => (s.shape.top + s.shape.height - s.neck) / s.span));
  return f.map(s => ({ ...s, shape: s.shape.reframed(Math.round(s.neck - above * s.span), Math.round((above + below) * s.span)) }));
}

/// The middle value for each key that's there in most of them.
function middles(all) {
  const out = {};
  for (const k of new Set(all.flatMap(Object.keys))) {
    const v = all.map(a => a[k]).filter(x => x !== undefined).sort((a, b) => a - b), n = v.length;
    if (n * 2 > all.length) out[k] = n % 2 ? v[n >> 1] : (v[n / 2 - 1] + v[n / 2]) / 2;
  }
  return out;
}

/// The width averaged over every direction, from [[angle, width], ...]. An arm in front of or behind the body can only
/// add to the width: what sticks out above the curve counts half, and what sticks out far not at all.
export function meanWidth(w) {
  if (w.length < FEWEST) return null;
  const rows = w.map(([a]) => [1, Math.cos(2 * a), Math.sin(2 * a), Math.cos(4 * a)]), n = w.length;
  // Someone who pauses shouldn't count for more in that direction.
  const share = w.map((_, i) => Math.min(Math.max((w[Math.min(i + 1, n - 1)][0] - w[Math.max(i - 1, 0)][0]) / 2, 0.01), 0.3));
  let say = Array(n).fill(1), mean = 0;
  for (let k = 0; k < 30; k++) {
    const fit = solved(rows, w.map(x => x[1]), say.map((s, i) => s * share[i]));
    if (!fit) return null;
    mean = fit[0];
    const off = w.map((x, i) => x[1] - sum(fit.map((f, j) => f * rows[i][j]))), below = off.filter(o => o < 0).map(o => -o);
    if (!below.length) break;
    const far = Math.max(6 * median(below), 0.02 * mean);
    say = off.map(o => { const v = o / far; return Math.abs(v) < 1 ? (1 - v * v) ** 2 * (o > 0 ? 0.5 : 1) : o > 0 ? 0 : 0.05; });
  }
  return mean;
}

/// Weighted least squares.
function solved(x, y, w) {
  const n = x[0].length, a = Array.from({ length: n }, () => Array(n + 1).fill(0));
  x.forEach((r, k) => { for (let i = 0; i < n; i++) { for (let j = 0; j < n; j++) a[i][j] += w[k] * r[i] * r[j]; a[i][n] += w[k] * r[i] * y[k]; } });
  for (let i = 0; i < n; i++) {
    let p = i;
    for (let r = i + 1; r < n; r++) if (Math.abs(a[r][i]) > Math.abs(a[p][i])) p = r;
    if (Math.abs(a[p][i]) < 1e-9) return null;
    [a[i], a[p]] = [a[p], a[i]];
    for (let r = 0; r < n; r++) if (r !== i) { const k = a[r][i] / a[i][i]; for (let c = i; c <= n; c++) a[r][c] -= k * a[i][c]; }
  }
  return a.map((r, i) => r[n] / r[i]);
}
