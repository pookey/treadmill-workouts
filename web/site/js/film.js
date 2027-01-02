// Films slow turns on the spot, hands-free, one for each way to hold the arms, as in the iPhone app's Video Test. The
// outline is looked for while it films, as fast as the phone can, for the voice to know how far round it is. Stills are
// kept for the moments in between, and looked at afterwards. The film itself is kept to be measured better later.
import { look, Stopped } from './capture.js';
import { PROBLEMS, Shape } from './body.js';
import { quarters } from './turn.js';

const sleep = ms => new Promise(ok => setTimeout(ok, ms));
const MORE = { others: 'Only you should be in the picture. Move things next to you out of view.', sideways: 'Stand the phone upright.', up: 'Put your hands behind your head, elbows out.', room: 'Step back a little more, so there’s room to turn.' };
const LONGEST = 75, BITS = 5_000_000, STILL = 0.35;

const type = () => ['video/mp4', 'video/webm'].find(t => window.MediaRecorder?.isTypeSupported?.(t));
/// Whether this browser can film at all.
export const canFilm = () => !!type();

const sample = ({ frame, problem }, time) => (frame && problem !== 'nobody' && problem !== 'others' ? { time, shape: Shape.from(frame.mask), joints: frame.joints } : null);

/// A film's samples, with the stills for the moments it didn't get to look at while filming. `going` hears how far it
/// is, from 0 to 1, and stops it by giving false. Null then.
export async function every({ samples, stills }, going) {
  const out = [...samples], left = stills.filter(s => s.blob && !samples.some(x => Math.abs(x.time - s.time) < STILL / 2));
  for (const [i, s] of left.entries()) {
    if (going(i / left.length) === false) return null;
    const seen = sample(await look(await createImageBitmap(s.blob), 'front'), s.time);
    if (seen) out.push(seen);
  }
  return out.sort((a, b) => a.time - b.time);
}

/// The samples of a film kept earlier. `going` as in `every`.
export async function watched(blob, seconds, going) {
  const video = document.createElement('video'), url = URL.createObjectURL(blob), out = [], canvas = document.createElement('canvas');
  const until = (name, set) => new Promise((ok, no) => {
    const slow = setTimeout(() => no(new Error(`The video stopped at ${name}.`)), 20000), end = f => () => { clearTimeout(slow); f(); };
    video.addEventListener(name, end(ok), { once: true });
    video.addEventListener('error', end(() => no(new Error(video.error?.message || 'The video can’t be played here.'))), { once: true });
    set();
  });
  try {
    Object.assign(video, { muted: true, playsInline: true, preload: 'auto' });
    await until('loadeddata', () => { video.src = url; video.load(); });
    for (let time = 0.05; time < seconds; time += STILL) {
      if (going(time / seconds) === false) return null;
      // A film's own length is often missing or a little shorter.
      if (Number.isFinite(video.duration) && time > video.duration) break;
      await until('seeked', () => { video.currentTime = time; });
      canvas.width = Math.min(720, video.videoWidth);
      canvas.height = Math.round(canvas.width * video.videoHeight / video.videoWidth);
      canvas.getContext('2d').drawImage(video, 0, 0, canvas.width, canvas.height);
      const seen = sample(await look(await createImageBitmap(canvas), 'front'), time);
      if (seen) out.push(seen);
    }
    return out;
  } finally {
    video.removeAttribute('src');
    video.load();
    URL.revokeObjectURL(url);
  }
}

/// `show` gets {message, good, filming, quarters} as they change. run() gives [{arms, blob, seconds, samples, stills}] and hands
/// each to `kept` as soon as it's filmed. Throws Stopped after stop(), or an Error to show when nothing was filmed.
export class Film {
  constructor({ video, voice, front, arms, show, kept }) {
    Object.assign(this, { video, voice, front, arms, show, kept, state: {} });
    this.canvas = document.createElement('canvas');
  }

  stop() {
    this.stopped = true;
    if (this.recorder?.state === 'recording') this.recorder.stop();
    this.stream?.getTracks().forEach(t => t.stop());
    this.lock?.release().catch(() => {});
  }
  #check() { if (this.stopped) throw new Stopped(); }
  #tell(what) { this.show(this.state = { ...this.state, ...what }); }

  async run() {
    try {
      this.stream = await navigator.mediaDevices.getUserMedia({ audio: false, video: { facingMode: this.front ? 'user' : 'environment', width: { ideal: 1920 }, height: { ideal: 1080 } } });
    } catch { throw new Error('The camera couldn’t be started. Close other apps that use it and try again.'); }
    try {
      this.#check();
      this.video.srcObject = this.stream;
      await this.video.play();
      this.lock = await navigator.wakeLock?.request('screen').catch(() => null);
      const watching = this.#watch(), films = [];
      watching.catch(() => {});
      for (const arms of this.arms) {
        try {
          const film = await Promise.race([this.#turn(arms, films.length > 0), watching]);
          await this.kept(film);
          films.push(film);
        } catch (e) {
          // What's already filmed is kept.
          if (!films.length || e instanceof Stopped) throw e;
          break;
        }
      }
      this.stopped = true;
      await watching.catch(() => {});  // the look it's in the middle of
      return films;
    } finally { this.stop(); }
  }

  /// Looks at one picture after another for as long as it runs.
  async #watch() {
    while (!this.stopped) {
      const v = this.video, W = v.videoWidth, H = v.videoHeight;
      if (!W || v.readyState < 2) { await sleep(100); continue; }
      if (W > H) { this.#saw({ problem: 'sideways' }); await sleep(200); continue; }
      this.canvas.width = W; this.canvas.height = H;
      this.canvas.getContext('2d').drawImage(v, 0, 0);
      const at = performance.now(), seen = await look(await createImageBitmap(this.canvas), 'front');
      if (this.stopped) break;
      this.#saw({ ...seen, at });
    }
    throw new Stopped();
  }

  #saw({ frame, problem, at }) {
    if (this.samples) {
      const s = sample({ frame, problem }, (at - this.began) / 1000);
      if (!s) return;
      this.samples.push(s);
      // Never back: a shaky joint mustn't undo what's been done.
      this.#tell({ quarters: Math.max(this.state.quarters, quarters(this.samples)) });
      return;
    }
    if (!this.placing) return;
    if (this.placing === 'up' && frame) {
      const j = frame.joints, w = j.leftWrist ?? j.rightWrist;
      if (w && j.neck && w.y > j.neck.y + 0.08 * frame.mask.height) problem = 'up';
      // The photos' checks want arms hanging, with a gap beside the body.
      else if (['armsIn', 'broken', 'tilted'].includes(problem)) problem = null;
    }
    // Turning takes people nearer to the phone, until their head leaves the picture.
    if (!problem && Shape.from(frame.mask).height > 0.8 * frame.mask.height) problem = 'room';
    const good = !problem;
    if (good !== !!this.goodSince) this.goodSince = good ? Date.now() : 0;
    this.#tell({ good, message: good ? 'Hold still' : MORE[problem] || PROBLEMS[problem] });
  }

  /// Keeps a picture every so often, small, for after.
  async #still(canvas, stills) {
    const time = (performance.now() - this.began) / 1000, v = this.video;
    if (time - (stills.at(-1)?.time ?? -1) < STILL || v.readyState < 2) return;
    const still = { time };
    stills.push(still);
    canvas.width = Math.min(720, v.videoWidth);
    canvas.height = Math.round(canvas.width * v.videoHeight / v.videoWidth);
    canvas.getContext('2d').drawImage(v, 0, 0, canvas.width, canvas.height);
    still.blob = await new Promise(ok => canvas.toBlob(ok, 'image/jpeg', 0.9));
  }

  async #turn(arms, again) {
    this.goodSince = 0;
    const message = `Face the phone, ${arms === 'out' ? 'arms away from your sides' : 'hands behind your head and elbows out'}`;
    this.#tell({ message, good: false, filming: false, quarters: 0 });
    await this.voice.say(`${again ? 'Good. Once more. ' : ''}${message}${again ? '.' : ', with all of you in the picture.'}`);
    if (again) await sleep(2000);  // time to change the arms
    this.placing = arms;
    const since = Date.now();
    let said = since;
    while (!this.goodSince || Date.now() - this.goodSince < 1500) {
      await sleep(100);
      this.#check();
      if (Date.now() - since > 120000) { this.placing = null; throw new Error('There was no clear view of you. Check that the phone stands upright, about waist high, with all of you in the picture.'); }
      if (!this.goodSince && Date.now() - said > 9000 && !this.voice.busy) { said = Date.now(); this.voice.say(this.state.message); }
    }
    this.placing = null;

    const parts = [], recorder = this.recorder = new MediaRecorder(this.stream, { mimeType: type(), videoBitsPerSecond: BITS });
    recorder.ondataavailable = e => { if (e.data.size) parts.push(e.data); };
    const ended = new Promise(ok => { recorder.onstop = recorder.onerror = ok; });
    this.began = performance.now();
    this.samples = [];
    const stills = [], canvas = document.createElement('canvas'), keeping = setInterval(() => (this.stopped ? clearInterval(keeping) : this.#still(canvas, stills)), 100);
    recorder.start(1000);
    this.#tell({ filming: true, message: 'Turn slowly on the spot, all the way round' });
    await this.voice.say('Now turn slowly on the spot, all the way round, in about thirty seconds. Stay on the same spot, and keep your arms where they are.');
    let halfway = false, finished = 0;
    while (finished ? Date.now() - finished < 3500 : performance.now() - this.began < LONGEST * 1000) {
      await sleep(100);
      this.#check();
      if (recorder.state !== 'recording') break;
      if (this.state.quarters >= 2 && !halfway) { halfway = true; this.#tell({ message: 'Halfway, keep turning' }); this.voice.say('Halfway. Keep turning.'); }
      if (this.state.quarters === 4 && !finished) { finished = Date.now(); this.#tell({ message: 'Stop when you face the phone again' }); this.voice.say('Stop when you face me again, and stand still.'); }
    }
    const samples = this.samples, seconds = Math.round((performance.now() - this.began) / 100) / 10;
    this.samples = null;
    clearInterval(keeping);
    if (recorder.state === 'recording') recorder.stop();
    await Promise.race([ended, sleep(5000)]);
    this.#check();
    const blob = new Blob(parts, { type: recorder.mimeType || type() });
    if (!blob.size) throw new Error('The video couldn’t be saved on this phone.');
    this.#tell({ filming: false });
    return { arms, blob, seconds, samples, stills };
  }
}
