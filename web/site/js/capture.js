// A check-in: five front and five side photos, taken hands-free by voice. The same steps as the iPhone app.
import { PROBLEMS } from './body.js';

const SHOTS = 5;
/// Leaning more than about 5 degrees any way: what's nearer the camera comes out bigger, so sizes shift.
const LEAN = 0.09;
const MORE = { others: 'Only you should be in the picture. Move things next to you out of view.', sideways: 'Stand the phone upright.', leaning: 'The phone is leaning. Stand it up straight.' };
const sleep = ms => new Promise(ok => setTimeout(ok, ms));
export class Stopped extends Error {}

let worker, loading, lost = () => {};
/// Loads the models: about 50 MB the first time, kept after that.
export function load() {
  return loading ||= new Promise((ok, no) => {
    const fail = text => { worker?.terminate(); worker = null; loading = null; no(new Error(text)); };
    worker = new Worker(new URL('./worker.js', import.meta.url), { type: 'module' });
    worker.onerror = e => { lost(new Error(`Measuring stopped. ${e.message || ''}`.trim())); fail("The measuring part couldn't start on this browser. Update the phone and try again."); };
    worker.onmessage = ({ data }) => { if (data.kind === 'ready') ok(); else fail("The measuring part couldn't be downloaded. Check the connection and try again."); };
    worker.postMessage({ kind: 'load' });
  });
}
/// Gives its memory back.
export function unload() { worker?.terminate(); worker = loading = null; lost(new Stopped()); }

/// What one picture shows: {frame, problem}. The picture is used up.
export function look(picture, view) {
  return new Promise((ok, no) => {
    // Whoever waits hears when the worker goes: otherwise it would wait for ever.
    lost = no;
    if (!worker) { no(new Stopped()); return; }
    worker.onmessage = ({ data }) => (data.kind === 'look' ? ok(data) : no(new Error('Something went wrong while measuring. Try again.')));
    worker.postMessage({ kind: 'look', picture, view }, [picture]);
  });
}

/// Spoken instructions and beeps: there's nobody at the screen to read.
export class Voice {
  constructor() {
    this.muted = false;
    // Both only work on a phone when started from a tap.
    this.sound = new (window.AudioContext || window.webkitAudioContext)();
    this.sound.resume();
    if (window.speechSynthesis) speechSynthesis.speak(new SpeechSynthesisUtterance(' '));
  }
  get busy() { return !!window.speechSynthesis?.speaking; }
  say(text) {
    if (this.muted || !window.speechSynthesis) return sleep(1500);
    speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(text);
    u.lang = 'en-GB';
    return Promise.race([new Promise(ok => { u.onend = u.onerror = ok; speechSynthesis.speak(u); }), sleep(2500 + text.length * 90)]);
  }
  beep(hz, seconds) {
    if (this.muted) return;
    const o = this.sound.createOscillator(), g = this.sound.createGain(), t = this.sound.currentTime;
    o.frequency.value = hz;
    g.gain.setValueAtTime(0.4, t);
    g.gain.exponentialRampToValueAtTime(0.001, t + seconds);
    o.connect(g).connect(this.sound.destination);
    o.start(); o.stop(t + seconds);
  }
  close() { window.speechSynthesis?.cancel(); this.sound.close(); }
}

/// Call from a tap: an iPhone asks first.
export async function askForMotion() {
  try { if (window.DeviceMotionEvent?.requestPermission) await DeviceMotionEvent.requestPermission(); } catch { /* without it, only the check on leaning is missing */ }
}

/// Runs one check-in. `show` gets {view, taken, message, good, count, flash} as they change. Gives
/// {frames, photos: {front: [blob], side: [blob]}, seen}; throws Stopped after stop(), or an Error that can be shown.
export class Capture {
  constructor({ video, voice, front, show }) {
    Object.assign(this, { video, voice, front, show });
    this.canvas = document.createElement('canvas');
    this.latest = null;
  }

  stop() {
    this.stopped = true;
    this.stream?.getTracks().forEach(t => t.stop());
    this.lock?.release().catch(() => {});
    window.removeEventListener('devicemotion', this.onMotion);
  }

  #check() { if (this.stopped) throw new Stopped(); }

  async run() {
    try {
      this.stream = await navigator.mediaDevices.getUserMedia({ audio: false, video: { facingMode: this.front ? 'user' : 'environment', width: { ideal: 1920 }, height: { ideal: 1080 } } });
    } catch (e) {
      throw new Error(e.name === 'NotAllowedError' ? "The camera isn't allowed. Allow it for this page in the phone's settings, then try again." : "The camera couldn't be started. Close other apps that use it and try again.");
    }
    if (this.stopped) { this.stop(); throw new Stopped(); }
    this.video.srcObject = this.stream;
    await this.video.play();
    this.lock = await navigator.wakeLock?.request('screen').catch(() => null);
    this.onMotion = ({ accelerationIncludingGravity: g }) => {
      const all = g && Math.hypot(g.x, g.y, g.z);
      this.lean = all ? { x: g.x / all, z: g.z / all } : null;
    };
    window.addEventListener('devicemotion', this.onMotion);

    const watching = this.#watch();
    watching.catch(() => {});
    try {
      const frames = [], photos = { front: [], side: [] }, seen = [];
      for (const view of ['front', 'side']) {
        const text = view === 'front' ? 'Face the phone and step back until all of you is in view.' : 'Turn left, so your right shoulder points at the phone. Look straight ahead, and let your arms hang straight down, with your hands on the sides of your thighs. Then stand still.';
        this.view = view; this.latest = null; this.trouble = null; this.instructing = true;
        this.#tell({ view, taken: 0, message: text, good: false });
        await Promise.race([this.voice.say(text), watching]);
        if (view === 'side') await sleep(2500);
        this.#check();
        this.instructing = false;
        for (const look of await Promise.race([this.#shots(view), watching])) {
          frames.push(look.frame);
          photos[view].push(look.blob);
          seen.push({ view, lean: look.lean, joints: Object.fromEntries(Object.entries(look.frame.joints).map(([k, p]) => [k, [Math.round(p.x), Math.round(p.y)]])) });
        }
      }
      return { frames, photos, seen };
    } finally { this.stop(); }
  }

  #tell(what) { this.show(this.state = { ...this.state, ...what }); }

  /// Looks at one picture after another for as long as it runs.
  async #watch() {
    while (!this.stopped) {
      const v = this.video, W = v.videoWidth, H = v.videoHeight;
      if (!W || v.readyState < 2) { await sleep(100); continue; }
      this.canvas.width = W; this.canvas.height = H;
      this.canvas.getContext('2d').drawImage(v, 0, 0);
      const view = this.view, shot = this.wanted, lean = this.lean, at = Date.now();
      let seen;
      if (W > H) seen = { problem: 'sideways' };
      else {
        seen = await look(await createImageBitmap(this.canvas), view);
        if (lean && (Math.abs(lean.x) > LEAN || Math.abs(lean.z) > LEAN)) seen.problem = 'leaning';
      }
      if (this.stopped) break;
      if (view !== this.view) continue;
      if (shot && !seen.problem) seen.blob = await new Promise(ok => this.canvas.toBlob(ok, 'image/jpeg', 0.9));
      this.#saw({ ...seen, lean: lean && [lean.x, lean.z].map(n => Math.round(n * 1000) / 1000), at });
      if (shot) { this.wanted = false; this.took?.(seen.blob ? { ...seen, lean: this.latest.lean } : null); }
      if (!seen.frame) await sleep(200);
    }
    throw new Stopped();
  }

  #saw(look) {
    this.latest = look;
    const good = !look.problem, now = Date.now();
    if (good !== !!this.goodSince) this.goodSince = good ? now : 0;
    if (this.instructing) { this.#tell({ good }); return; }
    const taken = this.state.taken;
    if (good) { this.trouble = null; this.#tell({ good, message: taken ? `Hold still, ${SHOTS - taken} more` : 'Hold still' }); return; }
    const text = MORE[look.problem] || PROBLEMS[look.problem];
    this.#tell({ good, message: text });
    if (this.trouble?.text !== text) this.trouble = { text, since: now, said: 0 };
    // Said once it's been there for a moment, and again only now and then.
    if (now - this.trouble.since > 1000 && now - this.trouble.said > 9000 && !this.voice.busy) { this.trouble.said = now; this.voice.say(text); }
  }

  get #fresh() { return this.goodSince && Date.now() - this.latest.at < 4000; }

  async #shots(view) {
    const out = [];
    let since = Date.now();
    while (out.length < SHOTS) {
      await sleep(100);
      this.#check();
      if (Date.now() - since > 180000) throw new Error('There was no clear view of you for a while. Check that the phone stands upright, about waist high, with all of you in the picture.');
      if (!this.#fresh || Date.now() - this.goodSince < 700) continue;
      if (!out.length && !await this.#count()) continue;
      const look = await new Promise(ok => { this.took = ok; this.wanted = true; });
      this.#check();
      if (!look) continue;
      out.push(look);
      since = Date.now();
      this.voice.beep(1320, 0.2);
      this.#tell({ taken: out.length, flash: true });
      await sleep(150);
      this.#tell({ flash: false });
      await sleep(500);
    }
    return out;
  }

  /// 3, 2, 1. False if the person moved out of place meanwhile.
  async #count() {
    while (this.voice.busy) await sleep(100);
    try {
      for (const n of [3, 2, 1]) {
        this.#tell({ count: n });
        this.voice.beep(880, 0.12);
        for (let i = 0; i < 9; i++) { await sleep(100); this.#check(); if (!this.#fresh) return false; }
      }
      return true;
    } finally { this.#tell({ count: null }); }
  }
}
