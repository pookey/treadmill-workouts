// Sizes around the body from a front and a side outline. The same sums as the iPhone app
// (macos/Sources/PadKit/Body), and checked against it: see web/test.
//
// A mask is {width, height, pixels}: one byte a pixel, row by row from the top left, not 0 = person.
// A frame is {view: 'front' | 'side', mask, joints}: joints are {x, y} in mask pixels, by name.
// A profile is {heightCm, sex: 'male' | 'female', age?, weightKg?}.

/// Limbs are the average of left and right.
const AVERAGED = ['upperArm', 'chest', 'waist', 'hips', 'thigh', 'calf'];
/// Each limb on its own, and the top of the hips. Left and right are the person's own.
const EACH = ['highHips', ...['upperArm', 'forearm', 'thigh', 'calf'].flatMap(p => [`${p}Right`, `${p}Left`])];

/// Goes up when the browser measures differently: sizes from two methods are never compared.
export const METHOD = 'web-1';

const mean = v => (v.length ? v.reduce((a, b) => a + b, 0) / v.length : null);
const median = v => (v.length ? [...v].sort((a, b) => a - b)[v.length >> 1] : null);
const width = r => r.to - r.from;
const middle = r => (r.from + r.to) / 2;
const holds = (r, c) => r.from <= c && c < r.to;

/// The person in a mask as runs of pixels, row by row from crown to feet. Specks away from the body are left out.
export class Shape {
  static from({ width: w, height: h, pixels: p }) {
    const all = [];
    for (let y = 0; y < h; y++) {
      const start = y * w, end = start + w;
      let x = start;
      while (x < end) {
        while (x < end && !p[x]) x++;
        if (x >= end) break;
        const a = x;
        while (x < end && p[x]) x++;
        all.push({ row: y, from: a - start, to: x - start });  // `to` is one past the end
      }
    }
    if (!all.length) return null;
    // Join runs that touch from one row to the next; the biggest piece is the person.
    const parent = all.map((_, i) => i);
    const root = i => { while (parent[i] !== i) { parent[i] = parent[parent[i]]; i = parent[i]; } return i; };
    let above = 0;
    for (let i = 0; i < all.length; i++) {
      while (above < i && all[above].row < all[i].row - 1) above++;
      for (let j = above; j < i && all[j].row === all[i].row - 1; j++) {
        if (all[j].from < all[i].to && all[i].from < all[j].to) parent[root(j)] = root(i);
      }
    }
    const size = new Map();
    all.forEach((r, i) => size.set(root(i), (size.get(root(i)) || 0) + width(r)));
    let best = -1, most = 0;
    for (const [k, n] of size) if (n > most) { best = k; most = n; }
    const kept = all.filter((_, i) => root(i) === best);
    // A single row or two of hair or noise isn't the crown: start and end at two pixels or more.
    const wide = kept.filter(r => width(r) > 1);
    if (!wide.length || wide[wide.length - 1].row <= wide[0].row) return null;
    const s = new Shape();
    s.top = wide[0].row;
    s.rows = Array.from({ length: wide[wide.length - 1].row - s.top + 1 }, () => []);
    for (const r of kept) s.rows[r.row - s.top]?.push({ from: r.from, to: r.to });
    s.height = s.rows.length;
    s.maskWidth = w; s.maskHeight = h; s.pixels = most;
    s.left = kept.reduce((m, r) => Math.min(m, r.from), w);
    s.right = kept.reduce((m, r) => Math.max(m, r.to), 0);
    s.levels = [];
    return s;
  }

  /// Head and feet are in the photo, and big enough to measure.
  get isWhole() { return this.height >= 150 && this.top > 0 && this.top + this.height < this.maskHeight; }

  /// The same person with crown and feet somewhere else, also outside the photo.
  reframed(top, height) {
    return Object.assign(new Shape(), this, { top, height, rows: Array.from({ length: height }, (_, y) => this.rows[y + top - this.top] ?? []) });
  }

  level(v) {
    if (!this.levels.length) return v;
    const stops = [{ usual: 0, here: 0 }, ...this.levels, { usual: 1, here: 1 }];
    let i = stops.findIndex(s => v <= s.usual);
    i = Math.max(1, i < 0 ? stops.length - 1 : i);
    const a = stops[i - 1], b = stops[i];
    return a.here + (b.here - a.here) * (v - a.usual) / (b.usual - a.usual);
  }

  /// Rows from `a` to `b` percent of the way from crown to feet.
  band(a, b) {
    const at = v => Math.min(Math.trunc(this.level(v / 100) * this.height), this.height);
    const lo = Math.max(at(a), 0), out = [];
    for (let y = lo; y < at(b); y++) out.push(y);
    return out;
  }

  /// The body's width just above the hips.
  waistWidth(c) {
    return median(this.band(40, 46).map(y => this.rows[y].find(r => holds(r, c))).filter(Boolean).map(width));
  }

  /// From one side of the hips or thighs to the other in a row, also where the legs have parted. Arms and hands
  /// that stand clear are left out. `usual` is the width just above.
  acrossHips(y, c, usual) {
    const mine = this.rows[y].filter(r => Math.abs(middle(r) - c) < usual / 2);
    return mine.length ? Math.max(...mine.map(r => r.to)) - Math.min(...mine.map(r => r.from)) : null;
  }

  /// Gaps in the outline with body all round them, as a share of the body.
  get holes() {
    const w = this.right - this.left + 2, h = this.height + 2;  // a clear edge all round, to walk in from
    const done = new Uint8Array(w * h);
    let body = 0, outside = 1;
    this.rows.forEach((runs, y) => runs.forEach(r => {
      const a = (y + 1) * w - this.left + 1;
      done.fill(1, a + r.from, a + r.to);
    }));
    for (const v of done) body += v;
    const next = [0];
    done[0] = 1;
    while (next.length) {
      const i = next.pop(), x = i % w;
      for (const [j, ok] of [[i - 1, x > 0], [i + 1, x < w - 1], [i - w, i >= w], [i + w, i < w * (h - 1)]]) {
        if (ok && !done[j]) { done[j] = 1; outside++; next.push(j); }
      }
    }
    return (w * h - outside - body) / Math.max(body, 1);
  }

  /// Which way someone standing sideways looks in the photo, by their feet: toes reach further from the shin than heels.
  get facesRight() {
    const h = this.height, at = v => Math.trunc(v * h);
    const shins = this.rows.slice(at(0.78), at(0.86)).filter(r => r.length).map(r => (r[0].from + r[r.length - 1].to) / 2);
    const feet = this.rows.slice(at(0.86)).flat();
    if (!shins.length || !feet.length) return true;
    return (Math.min(...feet.map(r => r.from)) + Math.max(...feet.map(r => r.to))) / 2 >= median(shins);
  }

  /// Something sticking out behind someone standing sideways, between the shoulder blades and the thighs: a door
  /// handle, furniture or a hand. A back and a bottom curve gently; this is short, or starts suddenly.
  get bumpBehind() {
    const h = this.height, right = this.facesRight, at = v => Math.trunc(v * h);
    // How far back the body reaches in each row.
    const back = this.rows.map(r => (!r.length ? -this.maskWidth : right ? -r[0].from : r[r.length - 1].to));
    const half = at(0.03), step = Math.max(1, at(0.012)), around = (v, y, pick) => pick(...v.slice(Math.max(y - half, 0), y + half + 1));
    // Without anything shorter than 6% of the height.
    const least = back.map((_, y) => around(back, y, Math.min));
    for (let y = at(0.26); y < at(0.64); y++) {
      if (Math.abs(back[y + step] - back[y]) > 0.025 * h || back[y] - around(least, y, Math.max) > 0.016 * h) return true;
    }
    return false;
  }

  /// The middle of the body, left to right: the middle of the widest run between the ribs and the hips.
  get centre() {
    const m = this.band(34, 46).map(y => this.widest(y)).filter(Boolean).map(middle);
    return m.length ? median(m) : (this.left + this.right) / 2;
  }

  widest(y) { return this.rows[y].reduce((a, r) => (!a || width(r) > width(a) ? r : a), null); }

  /// The arms in the front view, from the armpit down: the first row each shows apart from the body, and its run in each row.
  arms(c) {
    const speck = 0.012 * this.height, limit = Math.trunc(0.02 * this.height), out = [];
    for (const onRight of [false, true]) {
      let found = [];
      for (const y of this.band(22, 55)) {
        const torso = this.rows[y].find(r => holds(r, c));
        if (!torso) continue;
        const near = this.rows[y]
          .filter(r => width(r) >= speck && (onRight ? r.from >= torso.to : r.to <= torso.from))
          .reduce((a, r) => (!a || Math.abs(middle(r) - c) < Math.abs(middle(a) - c) ? r : a), null);
        if (near) found.push({ row: y, run: near });
        else if (found.length < limit) found = [];  // a fold in the clothes, not the armpit
      }
      if (found.length > Math.trunc(this.height / 10)) out.push({ from: found[0].row, runs: found });
    }
    return out;
  }
}

// MARK: Measuring

/// How far x moves for each row down, by least squares.
function slope(p) {
  const my = mean(p.map(q => q[0])), mx = mean(p.map(q => q[1]));
  let over = 0, d = 0;
  for (const [y, x] of p) { over += (y - my) * (x - mx); d += (y - my) * (y - my); }
  return d > 0 ? over / d : 0;
}

/// Widths as a share of the person's height in the photo, by band: percent of the way from crown to feet.
export function front(s) {
  const h = s.height, speck = 0.012 * h, c = s.centre, above = s.waistWidth(c);
  const out = { torso: {}, legs: {}, calf: {}, arm: null, sides: [{}, {}] };  // sides: as in the photo, left first
  for (const b of [24, 28, 32, 36, 40, 44, 48, 50, 52]) {
    const w = s.band(b, b + 4).map(y => {
      // The legs part near the lowest of these: always both of them, never one.
      if (b >= 48 && above !== null) return s.acrossHips(y, c, above);
      const r = s.rows[y].find(q => holds(q, c) && width(q) >= speck);
      return r ? width(r) : null;
    }).filter(v => v !== null);
    if (w.length) out.torso[b] = mean(w) / h;
  }
  const legs = mean(s.band(66, 70).map(y => s.rows[y].filter(r => Math.abs(middle(r) - c) < 0.2 * h).reduce((t, r) => t + width(r), 0)));
  if (legs !== null) out.legs[66] = legs / h;
  // Each leg on its own, only where they stand apart.
  const each = s.band(66, 70).map(y => s.rows[y].filter(r => Math.abs(middle(r) - c) < 0.2 * h && width(r) >= speck)).filter(r => r.length === 2);
  if (each.length > 0.02 * h) [0, 1].forEach(i => { out.sides[i].leg = mean(each.map(r => width(r[i]))) / h; });
  for (const b of [72, 76]) {
    const both = [-1, 1].map(side => mean(s.band(b, b + 4).map(y => s.rows[y]
      .filter(r => (middle(r) - c) * side > 0.01 * h && !holds(r, c) && width(r) >= speck)
      .reduce((a, r) => (!a || Math.abs(middle(r) - c) < Math.abs(middle(a) - c) ? r : a), null))
      .filter(Boolean).map(width)));
    both.forEach((v, i) => { if (v !== null) (out.sides[i].calf ||= {})[b] = v / h; });
    const sides = both.filter(v => v !== null);
    if (sides.length) out.calf[b] = mean(sides) / h;
  }
  // The first 6% of the height below the armpit, corrected for the arm's slant.
  const across = part => {
    const k = slope(part.map(r => [r.row, middle(r.run)]));
    return mean(part.map(r => width(r.run))) / Math.sqrt(1 + k * k);
  };
  const arms = s.arms(c).map(arm => {
    const mine = out.sides[middle(arm.runs[0].run) > c ? 1 : 0];
    // The forearm's widest stretch: 20 to 40% of the way from the armpit to the fingertips.
    const n = arm.runs.length, at = k => Math.floor(k * n / 20);
    if (n > 40) mine.forearm = mean([4, 5, 6, 7].map(k => across(arm.runs.slice(at(k), at(k + 1)))).sort((a, b) => a - b).slice(1, 3)) / h;
    const part = arm.runs.filter(r => r.row - arm.from < 0.06 * h);
    if (part.length <= 8) return null;
    const v = across(part);
    mine.arm = v / h;
    return v;
  }).filter(v => v !== null);
  if (arms.length) out.arm = mean(arms) / h;
  const high = s.band(42, 46).map(y => s.rows[y].find(r => holds(r, c))).filter(Boolean).map(width);
  if (high.length) out.high = mean(high) / h;
  return out;
}

export function side(s) {
  const depth = {};
  for (const b of [24, 28, 32, 36, 42, 44, 50, 52, 58]) {
    const w = s.band(b, b + 4).map(y => s.widest(y)).filter(Boolean).map(width);
    if (w.length) depth[b] = mean(w) / s.height;
  }
  return { depth };
}

/// cm = sum of factor x width in cm + height x perCm + base (+ male for men). Fitted for the iPhone app on
/// Amazon's BodyM set (CC BY-NC 4.0). Anything outside `possible` isn't a person's: something went wrong.
const FITS = {
  upperArm: { arm: 2.928, perCm: 0.0166, male: 0.94, base: 0.35, possible: [15, 65] },
  chest: { torso: { 24: 0.451, 28: 0.048, 32: 0.062, 36: 0.568 }, depth: { 24: 1.415, 32: 0.064, 36: 0.328 }, perCm: -0.0057, male: 0.93, base: 14.61, possible: [60, 180] },
  waist: { torso: { 36: 0.423, 40: 1.470, 44: 0.432 }, depth: { 36: 0.618, 44: 0.327 }, perCm: -0.0768, male: 4.80, base: 3.96, possible: [45, 200] },
  hips: { torso: { 44: 0.781, 48: 0.669, 52: 0.452 }, depth: { 44: 0.524, 52: 0.378 }, perCm: -0.0036, male: 1.54, base: 14.33, possible: [60, 200] },
  thigh: { torso: { 50: 0.801 }, legs: { 66: 0.741 }, depth: { 50: 0.161, 58: 0.063 }, perCm: 0.0353, male: 0.49, base: -4.75, possible: [30, 110] },
  // Fitted the same way.
  forearm: { arm: 1.846, perCm: 0.031, male: 1.01, base: 3.29, possible: [13, 50] },
  calf: { calf: { 72: 0.718, 76: 1.776 }, perCm: 0.0328, male: -0.05, base: 4.84, possible: [20, 75] },
};

export function sizes(f, s, p) {
  const out = fitted(f, s, p, AVERAGED);
  // The same sums with one limb's widths. Facing the camera, the person's right is on the left of the photo.
  f.sides.forEach((one, i) => {
    const name = i ? 'Left' : 'Right';
    const own = { torso: f.torso, legs: one.leg === undefined ? {} : { 66: 2 * one.leg }, calf: one.calf || {}, arm: one.arm };
    for (const [part, cm] of Object.entries(fitted(own, s, p, ['upperArm', 'thigh', 'calf']))) out[part + name] = cm;
    const { forearm } = fitted({ ...own, arm: one.forearm }, s, p, ['forearm']);
    if (forearm) out[`forearm${name}`] = forearm;
  });
  // No fit for the top of the hips (the set has no such size): round an oval as wide and as deep as the body there.
  if (f.high && s.depth[42]) {
    const a = f.high * p.heightCm / 2, b = s.depth[42] * p.heightCm / 2, k = 3 * ((a - b) / (a + b)) ** 2;
    out.highHips = Math.PI * (a + b) * (1 + k / (10 + Math.sqrt(4 - k)));
  }
  return out;
}

function fitted(f, s, p, parts) {
  const out = {};
  for (const part of parts) {
    const fit = FITS[part];
    let cm = fit.base + fit.perCm * p.heightCm + (p.sex === 'male' ? fit.male : 0), whole = true;
    for (const [factors, widths] of [[fit.torso, f.torso], [fit.legs, f.legs], [fit.calf, f.calf], [fit.depth, s.depth], [fit.arm && { arm: fit.arm }, { arm: f.arm ?? undefined }]]) {
      for (const [band, k] of Object.entries(factors || {})) {
        if (widths[band] === undefined) whole = false; else cm += k * widths[band] * p.heightCm;
      }
    }
    if (whole && cm >= fit.possible[0] && cm <= fit.possible[1]) out[part] = cm;
  }
  return out;
}

/// The joints' levels, the middle one of the shots: a single photo's joints can be a little off.
export function levels(shots, usualLevels) {
  return (usualLevels?.[shots[0]?.frame.view] || []).flatMap(u => {
    const found = shots.map(({ frame, shape }) =>
      mean(u.joints.map(j => frame.joints[j]).filter(Boolean).map(p => (p.y - shape.top) / shape.height))).filter(v => v !== null);
    const here = median(found);
    // Further off than any phone or posture explains is a joint in the wrong place.
    return here !== null && Math.abs(here - u.at) < 0.05 ? [{ usual: u.at, here }] : [];
  });
}

/// Shots of one view whose widths agree. Empty when most of them don't.
function agreeing(shots) {
  if (shots.length <= 2) return shots.map((_, i) => i);
  const bands = [...new Set(shots.flatMap(Object.keys))].map(b => [b, median(shots.map(s => s[b]).filter(v => v !== undefined))]);
  const kept = shots.flatMap((s, i) => (bands.every(([b, m]) => s[b] !== undefined && Math.abs(s[b] / m - 1) < 0.08) ? [i] : []));
  return kept.length * 2 > shots.length ? kept : [];
}

/// The top of the hips has no say in which shots count.
const appDepth = ({ 42: _, ...rest }) => rest;

/// Body fat from the waist and height: the relative fat mass formula (Woolcott & Bergman, Scientific Reports 2018).
/// Percent, with a range that's right about two times in three. Null outside what it was made for.
export function bodyFat(waistCm, p, fromTape = false) {
  if (!(waistCm > 0) || !(p.heightCm >= 100 && p.heightCm <= 230) || (p.age ?? 30) < 18) return null;
  const v = (p.sex === 'male' ? 64 : 76) - 20 * p.heightCm / waistCm;
  if (!(v >= 4 && v <= 60)) return null;
  const off = fromTape ? 4 : 4.5;
  return { value: v, low: Math.max(v - off, 2), high: v + off };
}

/// The shots that agree, averaged: {sizes: {part: {cm, spread, shots}}, bodyFat, front, side, method}. Null unless at
/// least one front and one side photo show a whole person. A part that can't be seen is left out.
/// `usualLevels` says where the joint finder puts joints in someone standing in front of a level phone.
export function measure(frames, p, usualLevels = null) {
  if (!(p.heightCm >= 100 && p.heightCm <= 230)) return null;
  const views = ['front', 'side'].map(v => {
    const shots = frames.filter(f => f.view === v).map(frame => ({ frame, shape: Shape.from(frame.mask) })).filter(s => s.shape?.isWhole);
    const l = levels(shots, usualLevels);
    shots.forEach(s => { s.shape.levels = l; });
    const read = shots.map(s => (v === 'front' ? front(s.shape) : side(s.shape)));
    return agreeing(read.map(r => r.torso || appDepth(r.depth))).map(i => ({ shape: shots[i].shape, read: read[i] }));
  });
  const [f, s] = views;
  if (!f.length || !s.length) return null;
  const shots = Array.from({ length: Math.max(f.length, s.length) }, (_, i) => sizes(f[i % f.length].read, s[i % s.length].read, p));
  const found = {};
  for (const part of [...AVERAGED, ...EACH]) {
    const v = shots.map(x => x[part]).filter(x => x !== undefined);
    if (!v.length) continue;
    const m = mean(v);
    found[part] = { cm: m, spread: v.length > 1 ? Math.sqrt(v.reduce((t, x) => t + (x - m) * (x - m), 0) / (v.length - 1)) : null, shots: v.length };
  }
  if (!Object.keys(found).length) return null;
  return { sizes: found, bodyFat: found.waist ? bodyFat(found.waist.cm, p) : null, front: outline(f[0].shape), side: outline(s[0].shape), method: METHOD };
}

// MARK: Checking a photo

export const PROBLEMS = {
  nobody: "I can't see you. Step in front of the camera.",
  tooClose: 'Step back a little.',
  tooFar: 'Come a little closer.',
  cutOff: 'Move so your head, hands and feet are all in the picture.',
  armsIn: "Hold your arms further out, so there's a gap all the way down to your hands.",
  notFacing: 'Turn to face the camera.',
  notSideways: 'Turn sideways to the camera.',
  armsMoved: 'Let your arms hang straight down, with your hands resting on the sides of your thighs.',
  behind: 'Something behind you is touching your outline. Step clear of it, and keep your hands off your back.',
  tilted: "Stand up straight, and check the phone isn't leaning.",
  broken: "I can't make out all of you. Try more even light, or a plainer background.",
};

/// The first thing to put right (a key of PROBLEMS), or null when the photo can be measured.
export function problem({ view, mask, joints: j = {} }) {
  const s = Shape.from(mask);
  if (!s || s.pixels * 100 <= mask.width * mask.height) return 'nobody';
  const atTop = s.top === 0, atBottom = s.top + s.height >= s.maskHeight, share = s.height / s.maskHeight;
  if ((atTop && atBottom) || share > 0.97) return 'tooClose';
  if (atTop || atBottom || s.left === 0 || s.right >= s.maskWidth) return 'cutOff';
  if (share < 0.5 || s.height < 150) return 'tooFar';

  const h = s.height;
  if (!matches(s, j)) return 'broken';
  const arms = s.arms(s.centre), l = j.leftShoulder, r = j.rightShoulder;
  const across = l && r ? Math.abs(l.x - r.x) / h : null;
  if (view === 'front') {
    // Facing the camera, the shoulder joints are about a fifth of your height apart.
    if (across !== null && across < 0.13) return 'notFacing';
    if (across !== null && Math.abs(l.y - r.y) > 0.12 * Math.abs(l.x - r.x)) return 'tilted';
    if (arms.length < 2) return s.right - s.left < 0.2 * h ? 'notFacing' : 'armsIn';
    if (touching(s, arms, j)) return 'armsIn';
    // Leaning: the neck well to one side of the hips.
    if (j.neck && j.leftHip && j.rightHip) {
      const up = (j.leftHip.y + j.rightHip.y) / 2 - j.neck.y;
      if (up > 0 && Math.abs(j.neck.x - (j.leftHip.x + j.rightHip.x) / 2) > 0.12 * up) return 'tilted';
    }
  } else {
    if (across !== null ? across > 0.12 : arms.length === 2) return 'notSideways';
    const arm = hang(s, j);
    if (arm && !arm.loose) return 'armsMoved';
    if (s.bumpBehind) return 'behind';
  }
  return s.holes > 0.012 ? 'broken' : null;
}

/// Whether the outline holds the joints that were found. When it has lost the head or a shoulder, what's left
/// can still look like a whole, shorter person.
function matches(s, j) {
  const h = s.height, near = 0.03 * h;
  if (j.neck) { const v = (j.neck.y - s.top) / h; if (v < 0.08 || v > 0.27) return false; }
  const ankles = [j.leftAnkle, j.rightAnkle].filter(Boolean).map(p => p.y);
  if (ankles.length) { const v = (Math.max(...ankles) - s.top) / h; if (v < 0.8 || v > 1) return false; }
  return ['leftShoulder', 'rightShoulder', 'leftHip', 'rightHip', 'leftKnee', 'rightKnee'].every(name => {
    const p = j[name];
    if (!p) return true;
    const y = Math.trunc(p.y) - s.top, n = Math.trunc(near);
    for (let row = Math.max(y - n, 0); row <= Math.max(y + n, 0) && row < h; row++) {
      if (s.rows[row].some(r => r.from - near < p.x && p.x < r.to + near)) return true;
    }
    return false;
  });
}

/// How far the near arm's elbow and wrist are in front of the line from shoulder to hip in the side view, as shares of
/// the height. Behind is below zero. Null when the arm wasn't found.
export function hang(s, j) {
  const right = s.facesRight, near = right ? 'right' : 'left';  // looking right in the photo, the right arm is the near one
  const shoulder = j[`${near}Shoulder`], hip = j[`${near}Hip`], e = j[`${near}Elbow`], w = j[`${near}Wrist`];
  if (!shoulder || !hip || !e || hip.y <= shoulder.y) return null;
  const ahead = p => (p.x - shoulder.x - (hip.x - shoulder.x) * (p.y - shoulder.y) / (hip.y - shoulder.y)) * (right ? 1 : -1) / s.height;
  const elbow = ahead(e), wrist = w ? ahead(w) : null;
  // The upper arm is the back edge of the chest, and the hand the front edge of the hips: an arm that moves changes both.
  return { elbow, wrist, loose: elbow >= -0.05 && elbow <= 0.03 && (wrist ?? 0) >= -0.05 && (wrist ?? 0) <= 0.08 };
}

/// An arm, a hand or its shadow joined to the body in the front view: it would count as waist, hips or thigh.
function touching(s, arms, j) {
  const h = s.height, c = s.centre;
  for (const arm of arms) {
    const onRight = middle(arm.runs[0].run) > c;
    const wrist = [j.leftWrist, j.rightWrist].filter(Boolean).find(p => (p.x > c) === onRight);
    const end = Math.min(wrist ? Math.trunc(wrist.y) - s.top : Math.trunc(0.45 * h), Math.trunc(0.54 * h));
    if (arm.from > 0.38 * h) return true;
    if (end > arm.from && arm.runs.filter(r => r.row < end).length < 0.9 * (end - arm.from)) return true;
  }
  // Hands against the thighs: suddenly wider than just above. Real hips widen gradually.
  const above = s.waistWidth(c);
  if (above === null) return false;
  const across = (a, b) => median(s.band(a, b).map(y => s.acrossHips(y, c, above)).filter(v => v !== null)) ?? 0;
  for (let v = 44; v < 56; v++) if (across(v + 3, v + 4) > 1.15 * across(v, v + 1)) return true;
  return false;
}

// MARK: The outline

/// Rings round the body for comparing check-ins: the person is 1 tall, feet at y = 0, crown at y = 1, and x = 0 at the
/// middle of the hips. [[x, y], ...] for each ring.
export function outline(s) {
  // Every pixel edge with the person on one side, walked with the person on the right.
  const W = s.maskWidth + 1, next = new Map();
  const edge = (ax, ay, bx, by) => { const k = ay * W + ax; if (!next.has(k)) next.set(k, []); next.get(k).push(by * W + bx); };
  const on = (runs, x) => runs.some(r => holds(r, x));
  for (let y = 0; y <= s.height; y++) {
    const above = y > 0 ? s.rows[y - 1] : [], below = y < s.height ? s.rows[y] : [];
    const cuts = [...new Set([...above, ...below].flatMap(r => [r.from, r.to]))].sort((a, b) => a - b);
    for (let i = 0; i + 1 < cuts.length; i++) {
      const [a, b] = [cuts[i], cuts[i + 1]], up = on(above, a), down = on(below, a);
      if (down && !up) edge(a, y, b, y);
      if (up && !down) edge(b, y, a, y);
    }
    for (const r of below) { edge(r.from, y + 1, r.from, y); edge(r.to, y, r.to, y + 1); }
  }
  const h = s.height, hips = s.band(46, 52).map(y => s.widest(y)).filter(Boolean).map(middle), mid = mean(hips) ?? s.centre;
  const rings = [];
  for (const start of [...next.keys()].sort((a, b) => a - b)) {
    while (next.get(start)?.length) {
      const loop = [];
      let at = start;
      do { loop.push([at % W, Math.floor(at / W)]); at = next.get(at)?.pop(); } while (at !== undefined && at !== start);
      const n = loop.length;
      const area = Math.abs(loop.reduce((t, a, i) => { const b = loop[(i + 1) % n]; return t + a[0] * b[1] - b[0] * a[1]; }, 0)) / 2;
      if (area <= 0.0003 * h * h) continue;  // a pinhole
      // Halfway along each edge takes the stairs out of a slope.
      rings.push(simplified(loop.map((a, i) => { const b = loop[(i + 1) % n]; return [((a[0] + b[0]) / 2 - mid) / h, 1 - (a[1] + b[1]) / 2 / h]; }), 0.0012));
    }
  }
  return rings;
}

/// Leaves out points that are less than `d` off the line between their neighbours (Douglas-Peucker).
function simplified(p, d) {
  if (p.length <= 8) return p;
  const keep = new Uint8Array(p.length), half = p.length >> 1, todo = [[0, half], [half, p.length - 1]];
  keep[0] = keep[half] = keep[p.length - 1] = 1;
  while (todo.length) {
    const [a, b] = todo.pop();
    const dx = p[b][0] - p[a][0], dy = p[b][1] - p[a][1], len = Math.max(Math.hypot(dx, dy), 1e-9);
    let far = d, at = -1;
    for (let i = a + 1; i < b; i++) {
      const off = Math.abs((p[i][0] - p[a][0]) * dy - (p[i][1] - p[a][1]) * dx) / len;
      if (off > far) { far = off; at = i; }
    }
    if (at > 0) { keep[at] = 1; todo.push([a, at], [at, b]); }
  }
  return p.filter((_, i) => keep[i]).map(q => q.map(v => Math.round(v * 1e4) / 1e4));
}
