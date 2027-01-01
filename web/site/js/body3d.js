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

class Figure {
  constructor(data, sex) {
    const { xyz, joints: j } = data.people[sex];
    this.tris = new Uint16Array(bytes(data.tris));
    this.weights = new Uint8Array(bytes(data.weights));
    this.base = Float32Array.from(new Int16Array(bytes(xyz)), v => v / 30000);
    this.count = this.base.length / 3;
    this.bones = [['r', 'shoulder', 'elbow', 'hand'], ['l', 'shoulder', 'elbow', 'hand'], ['r', 'upper-leg', 'knee', 'ankle'], ['l', 'upper-leg', 'knee', 'ankle']]
      .map(([s, ...n]) => n.map(k => j[`${s}-${k}`]));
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

  /// The figure with these sizes (cm) at this height: positions in cm, feet at 0.
  shape(known, heightCm) {
    const sizes = filled(known);
    const scale = Object.fromEntries(Object.keys(PLACES).map(k => [k, 1]));
    let v;
    // Parts next to each other share a little, so it takes a few rounds.
    for (let n = 0; n < 7; n++) {
      v = this.#build(scale, heightCm);
      if (n === 6) break;
      for (const k in PLACES) if (sizes[k]) scale[k] *= sizes[k] / this.size(v, k, heightCm);
      if (!sizes.highHips) scale.highHips = (scale.waist + scale.hips) / 2;
      for (const side of ['Right', 'Left']) if (!sizes[`forearm${side}`]) scale[`forearm${side}`] = scale[`upperArm${side}`];
    }
    return v;
  }

  #build(s, heightCm) {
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
      for (let d = 0; d < 3; d++) out[i * 3 + d] = q[d] * heightCm;
    }
    return out;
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

/// The whole comparison, put into `root`: the figure, its buttons, a cut through one part, and what changed.
/// `data` is body3d.json. Call show({sex, heightCm, parts: [{key, name, before, after, needed}]}) with sizes in cm.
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
    const key = (c, t) => h('span', {}, h('i', { class: c }), t);
    this.times = h('input', { type: 'checkbox', onchange: () => this.#draw() });
    this.title = h('h2');
    this.cut = h('canvas', { role: 'img', class: 'b3-cut' });
    this.about = h('p', { class: 'b3-soft' });
    this.sum = h('p', { class: 'b3-soft' });
    this.list = h('div', { class: 'b3-list' });
    root.classList.add('b3');
    root.replaceChildren(
      h('section', {}, this.which, this.stage, turn,
        h('div', { class: 'b3-key' }, key('was', 'Earlier, as a shell'), key('less', 'Smaller now'), key('more', 'Bigger now')),
        h('label', {}, this.times, 'Draw differences 3× bigger')),
      h('section', {}, this.title, this.cut, this.about),
      h('section', {}, h('h2', {}, 'What changed'), this.sum, this.list),
      h('p', { class: 'b3-soft' }, 'A standard figure shaped to your sizes, so the posture, the face and the curve of the stomach aren’t yours. Where a change is smaller than photos can reliably show, both bodies are drawn the same. Shape can’t tell muscle from fat.'));
    this.view = new Viewer(this.canvas);
    this.#which('both');
    this.sizer = new ResizeObserver(() => this.#slice());
    this.sizer.observe(this.cut);
  }

  show({ sex, heightCm, parts }) {
    const { before, after } = believable(parts), f = this.figures[sex] ||= new Figure(this.data, sex);
    Object.assign(this, { figure: f, heightCm, parts, before: f.shape(before, heightCm), after: f.shape(after, heightCm) });
    const n = parts.filter(clear).length;
    this.sum.textContent = n ? `${n} of ${parts.length} places changed clearly. Pick one to look closer.` : 'No clear change, so the two bodies are drawn the same.';
    this.list.replaceChildren(...parts.map(p => h('button', { type: 'button', 'data-k': p.key, onclick: () => this.#closer(p.key) },
      h('span', {}, p.name),
      h('span', { class: clear(p) ? tone(p) : 'b3-soft' }, clear(p) ? `${Math.abs(p.after - p.before).toFixed(1)} cm ${tone(p) === 'less' ? 'smaller' : 'bigger'}` : 'No clear change'),
      h('small', {}, `${p.before.toFixed(1)} to ${p.after.toFixed(1)} cm`))));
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
    this.about.textContent = clear(p) ? `Seen from above, at true scale, with the front at the bottom. White is earlier, ${tone(p) === 'less' ? 'blue' : 'orange'} is later.`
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
    line(rings[1], !clear(p) ? '#a3afa9' : tone(p) === 'less' ? '#3cc4ee' : '#ffa04d', 3);
    c.setAttribute('aria-label', `${p.name}: ${p.before.toFixed(1)} cm earlier, ${p.after.toFixed(1)} cm later`);
  }
}
const clear = p => Math.abs(p.after - p.before) >= p.needed;
const tone = p => (p.after < p.before ? 'less' : 'more');

globalThis.Body3D = { Figure, Viewer, Panel, believable, PLACES };
}
