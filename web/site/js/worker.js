// Finds the person in a picture: joints, then the outline. Runs here, on the phone, off the main thread.
// Two small open models: MoveNet (joints, Apache 2.0) and MODNet (outline, Apache 2.0). See fetch-vendor.sh.
import * as ort from '../vendor/ort.wasm.min.mjs';
import { problem, Shape } from './body.js';

ort.env.wasm.numThreads = 1;
ort.env.wasm.wasmPaths = new URL('../vendor/', import.meta.url).href;
ort.env.logLevel = 'error';

/// Rows in the outlines handed on, as in the iPhone app.
const MASK = 640;
const JOINTS = ['nose', null, null, 'leftEar', 'rightEar', 'leftShoulder', 'rightShoulder', 'leftElbow', 'rightElbow', 'leftWrist', 'rightWrist',
  'leftHip', 'rightHip', 'leftKnee', 'rightKnee', 'leftAnkle', 'rightAnkle'];
const canvas = (w, h) => new OffscreenCanvas(w, h).getContext('2d', { willReadFrequently: true });
const small = canvas(192, 192), crop = canvas(384, 512);
let pose, matte;

async function load() {
  const get = async name => {
    const r = await fetch(new URL(`../vendor/${name}`, import.meta.url));
    if (!r.ok) throw new Error(`${name}: ${r.status}`);
    return ort.InferenceSession.create(new Uint8Array(await r.arrayBuffer()), { executionProviders: ['wasm'] });
  };
  pose = await get('movenet.onnx');
  matte = await get('modnet.onnx');
}

/// Joints in picture pixels. Only the ones it's sure enough of.
async function joints(picture, W, H) {
  const s = 192 / Math.max(W, H), dx = (192 - W * s) / 2, dy = (192 - H * s) / 2;
  small.fillStyle = '#000';
  small.fillRect(0, 0, 192, 192);
  small.drawImage(picture, dx, dy, W * s, H * s);
  const px = small.getImageData(0, 0, 192, 192).data, input = new Int32Array(192 * 192 * 3);
  for (let i = 0, j = 0; i < px.length; i += 4) { input[j++] = px[i]; input[j++] = px[i + 1]; input[j++] = px[i + 2]; }
  const out = (await pose.run({ input: new ort.Tensor('int32', input, [1, 192, 192, 3]) })).output_0.data;
  const found = {};
  JOINTS.forEach((name, i) => {
    if (name && out[i * 3 + 2] > 0.3) found[name] = { x: (out[i * 3 + 1] * 192 - dx) / s, y: (out[i * 3] * 192 - dy) / s };
  });
  return found;
}

/// The part of the picture to look for the outline in: the person, as big as will fit.
function box(j, W, H) {
  const head = [j.nose, j.leftEar, j.rightEar].filter(Boolean).map(p => p.y), feet = [j.leftAnkle, j.rightAnkle].filter(Boolean).map(p => p.y);
  const xs = Object.values(j).map(p => p.x);
  let h = H, y = 0;
  if (head.length && feet.length) {
    const tall = (Math.max(...feet) - Math.min(...head)) / 0.86;
    if (tall > 0.3 * H) { h = tall * 1.16; y = Math.min(...head) - 0.15 * tall; }
  }
  h = Math.max(h, (Math.max(...xs) - Math.min(...xs)) * 1.25 / 0.75);
  return { x: (Math.max(...xs) + Math.min(...xs)) / 2 - h * 0.375, y, w: h * 0.75, h };
}

async function look(picture, view) {
  const W = picture.width, H = picture.height, w = Math.round(MASK * W / H), k = MASK / H;
  const mask = { width: w, height: MASK, pixels: new Uint8Array(w * MASK) };
  const found = await joints(picture, W, H);
  if (Object.keys(found).length < 6) return { frame: { view, mask, joints: {} }, problem: 'nobody' };

  const b = box(found, W, H);
  crop.fillStyle = '#808080';
  crop.fillRect(0, 0, 384, 512);
  crop.drawImage(picture, -b.x * 384 / b.w, -b.y * 512 / b.h, W * 384 / b.w, H * 512 / b.h);
  const px = crop.getImageData(0, 0, 384, 512).data, n = 384 * 512, input = new Float32Array(n * 3);
  for (let i = 0; i < n; i++) { input[i] = px[i * 4] / 127.5 - 1; input[i + n] = px[i * 4 + 1] / 127.5 - 1; input[i + 2 * n] = px[i * 4 + 2] / 127.5 - 1; }
  const a = (await matte.run({ input: new ort.Tensor('float32', input, [1, 3, 512, 384]) })).output.data;

  // Back to the picture's place, smoothly: an edge falls between two pixels.
  for (let y = 0; y < MASK; y++) {
    const v = ((y + 0.5) / k - b.y) * 512 / b.h - 0.5, y0 = Math.floor(v);
    if (y0 < 0 || y0 > 510) continue;
    for (let x = 0; x < w; x++) {
      const u = ((x + 0.5) / k - b.x) * 384 / b.w - 0.5, x0 = Math.floor(u);
      if (x0 < 0 || x0 > 382) continue;
      const i = y0 * 384 + x0, fx = u - x0, fy = v - y0;
      const m = (a[i] * (1 - fx) + a[i + 1] * fx) * (1 - fy) + (a[i + 384] * (1 - fx) + a[i + 385] * fx) * fy;
      if (m > 0.5) mask.pixels[y * w + x] = 1;
    }
  }
  const scaled = {};
  for (const [name, p] of Object.entries(found)) scaled[name] = { x: p.x * k, y: p.y * k };
  if (scaled.leftShoulder && scaled.rightShoulder) {
    scaled.neck = { x: (scaled.leftShoulder.x + scaled.rightShoulder.x) / 2, y: (scaled.leftShoulder.y + scaled.rightShoulder.y) / 2 };
  }
  const frame = { view, mask, joints: scaled };
  return { frame, problem: problem(frame) ?? (crowded(mask) ? 'others' : null) };
}

/// Someone or something else big was lifted out too.
function crowded(mask) {
  const s = Shape.from(mask);
  return mask.pixels.reduce((t, v) => t + v, 0) > 1.15 * s.pixels;
}

let ready;
self.onmessage = async ({ data }) => {
  try {
    await (ready ||= load());
    if (data.kind === 'load') { self.postMessage({ kind: 'ready' }); return; }
    const t = performance.now(), seen = await look(data.picture, data.view);
    data.picture.close();
    self.postMessage({ kind: 'look', id: data.id, ms: performance.now() - t, ...seen }, [seen.frame.mask.pixels.buffer]);
  } catch (e) {
    ready = null;
    self.postMessage({ kind: 'error', id: data.id, text: String(e?.message || e) });
  }
};
