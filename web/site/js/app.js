// The pages. Nothing here knows how measuring works (body.js) or how things are kept (store.js).
import { measure, METHOD } from './body.js';
import './body3d.js';
import { canFilm, every, Film, watched } from './film.js';
import { askForMotion, Capture, load, Stopped, unload, Voice } from './capture.js';
import { call, forget, photoKey, setSetting, setting, Store } from './store.js';
import { helpPage, tapeHelp } from './help.js';
import { h } from './page.js';
import { PARTS, Trend } from './trend.js';
import { measureTurn, TURN_METHOD } from './turn.js';

const app = document.getElementById('app');
let store, profile, checkIns = [], trend = new Trend([]), note = '';

// MARK: Bits of page

const page = (...children) => { document.body.className = ''; app.replaceChildren(...children.flat().filter(Boolean)); scrollTo(0, 0); };
const back = (to, text = 'Back') => h('button.plain', { type: 'button', onclick: to }, `‹ ${text}`);
const day = t => new Date(t).toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric' });
const shortDay = t => new Date(t).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' });
const cm = v => `${v.toFixed(1)} cm`;
const signed = v => `${v > 0 ? '+' : '−'}${Math.abs(v).toFixed(1)}`;
const fatText = f => `${Math.round(f.low)}–${Math.round(f.high)}%`;
const number = s => { const v = parseFloat(String(s).replace(',', '.')); return Number.isFinite(v) ? v : null; };
const field = (label, props, hint) => h('label', {}, label, h('input', props), hint && h('small', {}, hint));
const sideField = (label, props) => h('label.side', {}, h('span', {}, label), h('input', { inputmode: 'decimal', autocomplete: 'off', ...props }));

/// A form that says what went wrong instead of doing nothing.
function form(button, submit, ...children) {
  const error = h('p.bad', { role: 'alert' }), go = h('button.main', { type: 'submit' }, button);
  return h('form', { onsubmit: async e => {
    e.preventDefault();
    error.textContent = '';
    go.disabled = true;
    try { await submit(Object.fromEntries(new FormData(e.target)), e.target); } catch (x) { error.textContent = x.message; } finally { go.disabled = false; }
  } }, children, error, go);
}

// MARK: Starting

const iPhone = /iPhone|iPad/.test(navigator.userAgent), installed = matchMedia('(display-mode: standalone)').matches || navigator.standalone;

async function start() {
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
  // A link from whoever runs this: #invite=… The part after # is never sent when the page is opened.
  const invite = new URLSearchParams(location.hash.slice(1)).get('invite');
  const account = await setting('account');
  if (location.hash === '#help') { await help(); return; }
  if (invite) { join(invite); return; }
  if (!account) { signIn(); return; }
  await enter(account);
}

/// Open to anyone, signed in or not: also at /#help.
async function help() {
  atHome = false;
  const leave = async () => {
    history.replaceState(null, '', '/');
    const account = store ? null : await setting('account');
    if (store) home(); else if (account) await enter(account); else signIn();
  };
  page(back(leave), h('h1', {}, 'How it works'), await helpPage().catch(e => h('p.bad', {}, e.message)));
}
window.addEventListener('hashchange', () => { if (location.hash === '#help') help(); });

async function enter(account) {
  await setSetting('account', account);
  await setSetting('name', account.name);
  history.replaceState(null, '', '/');
  store = new Store(account);
  navigator.storage?.persist?.().catch(() => {});
  await refresh();
  home();
  await sync();
}

async function refresh() {
  checkIns = await store.checkIns();
  trend = new Trend(checkIns);
  profile = await setting('profile') ?? checkIns.at(-1)?.profile ?? null;
}

let atHome = false;
async function sync() {
  try {
    const changed = await store.sync();
    const was = note;
    note = '';
    if (changed) await refresh();
    if (atHome && (changed || was)) home();
    sendFilms();
  } catch (e) {
    if (e.status === 401) { await forgetSession(); signIn('Sign in again to carry on. What you saved on this phone is still here.'); return; }
    const n = await store.waiting();
    note = n ? `${e.message} ${n === 1 ? 'One thing is' : `${n} things are`} saved on this phone and will be sent later.` : e.status ? e.message : '';
    if (atHome && note) home();
  }
}
/// Films are big, so they go last, and home says how far it is.
let filmsLeft = '';
function sendFilms() {
  const say = text => { filmsLeft = text; const p = document.getElementById('films'); if (p) p.textContent = text; };
  store.sendFilms(n => say(n ? `Sending your videos: ${n === 1 ? 'one piece' : `${n} pieces`} to go. Keep this page open for it.` : ''))
    .catch(() => say('Your videos are saved on this phone. They’ll be sent when you open this page again.'));
}
window.addEventListener('online', () => store && sync());
document.addEventListener('visibilitychange', () => { if (!document.hidden && store && atHome) sync(); });
const forgetSession = () => setSetting('account', null);

function installCard() {
  if (installed || !iPhone) return null;
  return h('.card', {}, h('h2', {}, 'Put it on your Home Screen'),
    h('p.quiet', {}, 'In Safari tap Share, then Add to Home Screen, and open it from there. It fills the screen and keeps you signed in.'));
}

const consent = () => h('.card', {}, h('h2', {}, 'Who can see your photos'),
  h('p', {}, 'Your photos, sizes and any videos are stored encrypted in the private cloud account of the person who sent you this link.'),
  h('p', {}, 'They can open your photos and videos, so that old ones can be measured again when the measuring gets better. Nobody else who uses this page can.'),
  h('p.quiet', {}, 'You can delete a check-in, or everything, at any time. Deleted photos and videos are gone for good within 30 days.'));

function join(invite) {
  atHome = false;
  page(h('h1', {}, 'Body Scan'), h('p.quiet', {}, 'Front and side photos show where your body is changing over months.'),
    consent(),
    form('Continue', async f => {
      if (f.password !== f.again) throw new Error("The two passwords aren't the same.");
      const a = await call('POST', 'join', { json: { invite, name: f.name.trim().toLowerCase(), password: f.password } });
      const before = await setting('name');
      if (before && before !== a.name) await forget();
      await enter(a);
    },
    field('Name to sign in with', { name: 'name', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false', required: true, pattern: ' *[A-Za-z0-9][A-Za-z0-9._\\-]{1,39} *' }, 'Letters and numbers, no spaces. If this link is for a new password, type the name you already have.'),
    field('Password', { name: 'password', type: 'password', autocomplete: 'new-password', required: true, minlength: '10' }, 'At least 10 characters. Let the phone suggest one and save it.'),
    field('Password again', { name: 'again', type: 'password', autocomplete: 'new-password', required: true }),
    h('label.tick', {}, h('input', { type: 'checkbox', required: true }), h('span', {}, "I'm happy for my photos to be stored like this."))),
    h('button.plain', { type: 'button', onclick: () => signIn() }, 'I already have an account'));
}

function signIn(why) {
  atHome = false;
  page(h('h1', {}, 'Body Scan'), why && h('p', {}, why), installCard(),
    form('Sign in', async f => {
      const name = f.name.trim().toLowerCase(), a = await call('POST', 'login', { json: { name, password: f.password } });
      const before = await setting('name');
      if (before && before !== a.name) await forget();
      await enter(a);
    },
    field('Name', { name: 'name', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false', required: true }),
    field('Password', { name: 'password', type: 'password', autocomplete: 'current-password', required: true })),
    h('p.quiet', {}, h('small', {}, 'You need a link to make an account. If you forgot the password, ask the person who sent it for a new link. Nothing is lost.')),
    h('button', { type: 'button', onclick: help }, 'How it works'));
}

// MARK: Home

function home() {
  atHome = true;
  const first = !checkIns.length, n = trend.repeats, photos = checkIns.filter(c => c.photos);
  const fat = trend.fat(), weight = trend.weight(), latest = checkIns.findLast(measured);
  page(
    h('.row', {}, h('h1', {}, 'Body Scan'), h('button.plain', { type: 'button', onclick: settings }, 'Settings')),
    note && h('p', { role: 'status' }, note), h('p.quiet', { id: 'films', role: 'status' }, filmsLeft), installCard(),
    first ? h('.card', {}, h('h2', {}, 'See where your body is changing'),
      h('p.quiet', {}, 'Take front and side photos every two to four weeks. Small changes get lost in the scatter between photos, and shape can’t tell muscle from fat. It isn’t medical advice.'),
      h('p.quiet', {}, 'Start with a tape measure and a set of photos on the same day or the day after. The tape sets the level, the photos show the change.'))
      : h('.card', {}, h('p.big', {}, trend.summary), trend.checkIns.length > 1 && h('small', {}, `Since ${day(trend.checkIns[0].date)}`)),
    h('button.main', { type: 'button', onclick: () => needProfile(before) }, 'Take photos'),
    h('.buttons', {}, h('button', { type: 'button', onclick: () => needProfile(() => tapeForm()) }, 'Add tape figures'),
      photos.length > 1 && h('button', { type: 'button', onclick: () => compare() }, 'Compare')),
    latest && h('button', { type: 'button', onclick: () => oneBody(latest, home) }, 'See your body in 3D'),
    h('button', { type: 'button', onclick: help }, 'How it works'),
    !first && n < 10 && h('.card', {}, h('h2', {}, 'Teach it how much your photos vary'),
      h('p.quiet', {}, `${n} of 10 check-ins close together. Do a few over two or three days, while your body hasn’t changed. ${n < 4 ? 'From four on, it goes by your own scatter instead of typical figures.' : 'It already goes by your own scatter; more make it surer.'}`)),
    Object.keys(PARTS).map(partCard),
    fat.length > 0 && h('.card', {}, h('.row', {}, h('h2', {}, 'Body fat, rough range'), h('span.num.big', {}, fatText(fat.at(-1)))),
      fat.length > 1 && chart({ ranges: fat, unit: '%' }),
      h('small', {}, 'From your waist, height and sex, and right about two times in three. Watch the direction, not the figure.')),
    weight.length > 0 && h('.card', {}, h('.row', {}, h('h2', {}, 'Weight'), h('span.num.big', {}, `${weight.at(-1).value.toFixed(1)} kg`)), weight.length > 1 && chart({ photo: weight, unit: ' kg' })),
    !first && h('h2', {}, 'Check-ins'),
    [...checkIns].reverse().map(c => h('button.item', { type: 'button', onclick: () => detail(c) }, h('span', {}, day(c.date), h('br'), h('small', {}, c.result ? 'Photos' : `${Object.keys(c.tape).length} by tape`)), '›')));
}

function partCard(part) {
  const p = PARTS[part], photo = p.photo ? trend.photo(part) : [], tape = trend.tape(part), f = trend.factors[part];
  if (!photo.length && !tape.length) return null;
  const change = trend.change(part), now = photo.at(-1) ?? tape.at(-1);
  return h('.card', {}, h('.row', {}, h('h2', {}, p.name), h('span.num.big', {}, cm(now.value))),
    change && h('p', {}, change.clear ? `${signed(change.delta)} cm since ${shortDay(change.since)}${change.by === 'tape' ? ', by tape' : ''}`
      : h('span.quiet', {}, `No clear change (under ${change.needed.toFixed(1)} cm can be ${change.by === 'tape' ? 'how the tape was held' : 'scatter'})`)),
    photo.length + tape.length > 1 && chart({ photo, tape, unit: ' cm' }),
    photo.length > 0 && tape.length > 0 && h('.key', {}, h('span', {}, h('i'), 'Photos'), h('span', {}, h('i.tape'), 'Tape')),
    f && !f.usable && h('small.bad', {}, 'The tape and the photos are far apart here. Check the tape figure for a typing mistake.'),
    f?.usable && h('small', {}, `Photos set to your tape${f.times > 1 ? `, averaged over ${f.times} times` : ''}.`),
    !p.photo && h('small', {}, 'By tape only: photos can’t show this well enough.'));
}

/// One unit, dates along the bottom. Touch or arrow keys show each figure.
function chart({ photo = [], tape = [], ranges = [], unit }) {
  const W = 340, H = 110, L = 38, R = 10, T = 12, B = 22, NS = 'http://www.w3.org/2000/svg';
  const s = (tag, a, text) => { const e = document.createElementNS(NS, tag); for (const k in a) e.setAttribute(k, a[k]); if (text !== undefined) e.textContent = text; return e; };
  const all = [...photo.map(p => ({ ...p, how: 'photos' })), ...tape.map(p => ({ ...p, how: 'tape' })), ...ranges].sort((a, b) => a.date - b.date);
  const values = ranges.length ? ranges.flatMap(r => [r.low, r.high]) : all.map(p => p.value);
  let lo = Math.min(...values), hi = Math.max(...values);
  const room = Math.max((hi - lo) * 0.15, 1);
  lo = Math.floor(lo - room); hi = Math.ceil(hi + room);
  const t0 = all[0].date, t1 = all.at(-1).date;
  const x = t => L + 8 + (t1 > t0 ? (t - t0) / (t1 - t0) : 0.5) * (W - L - R - 16), y = v => T + (hi - v) / (hi - lo) * (H - T - B);
  const say = p => `${shortDay(p.date)}: ${p.low === undefined ? `${p.value.toFixed(1)}${unit}` : fatText(p)}${photo.length && tape.length ? `, ${p.how}` : ''}`;
  const out = h('small.num', { role: 'status' }), svg = s('svg', { viewBox: `0 0 ${W} ${H}`, class: 'chart', tabindex: 0, role: 'img', 'aria-label': all.map(say).join('; ') });
  for (const v of [lo, hi]) svg.append(s('line', { class: 'grid', x1: L, x2: W - R, y1: y(v), y2: y(v) }), s('text', { x: L - 6, y: y(v) + 4, 'text-anchor': 'end' }, v));
  svg.append(s('text', { x: L, y: H - 4 }, shortDay(t0)));
  if (t1 - t0 > 86400000) svg.append(s('text', { x: W - R, y: H - 4, 'text-anchor': 'end' }, shortDay(t1)));
  const cross = s('line', { class: 'cross', y1: T, y2: H - B, visibility: 'hidden' });
  svg.append(cross);
  if (photo.length > 1) svg.append(s('polyline', { class: 'line', points: photo.map(p => `${x(p.date)},${y(p.value)}`).join(' ') }));
  for (const p of photo) svg.append(s('circle', { class: 'photo', cx: x(p.date), cy: y(p.value), r: 5 }));
  for (const p of tape) { const a = x(p.date), b = y(p.value); svg.append(s('path', { class: 'tape', d: `M${a} ${b - 6}L${a + 6} ${b}L${a} ${b + 6}L${a - 6} ${b}Z` })); }
  for (const r of ranges) svg.append(s('line', { class: 'range', x1: x(r.date), x2: x(r.date), y1: y(r.low), y2: y(r.high) }));
  let at = -1;
  const point = i => { at = i; const p = all[i]; cross.setAttribute('x1', x(p.date)); cross.setAttribute('x2', x(p.date)); cross.setAttribute('visibility', 'visible'); out.textContent = say(p); };
  const touch = e => {
    const r = svg.getBoundingClientRect(), k = Math.min(r.width / W, r.height / H), px = (e.clientX - r.left - (r.width - W * k) / 2) / k;
    point(all.reduce((m, p, i) => (Math.abs(x(p.date) - px) < Math.abs(x(all[m].date) - px) ? i : m), 0));
  };
  svg.addEventListener('pointerdown', touch);
  svg.addEventListener('pointermove', touch);
  svg.addEventListener('keydown', e => {
    const by = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
    if (by) { e.preventDefault(); point(Math.min(Math.max(at < 0 ? all.length - 1 : at + by, 0), all.length - 1)); }
  });
  return h('div', {}, svg, out);
}

// MARK: About you

const needProfile = then => (profile?.heightCm && profile?.sex ? then() : about(then));

function about(then) {
  atHome = false;
  let sex = profile?.sex;
  const pick = ['female', 'male'].map(s => h('button', { type: 'button', 'aria-pressed': String(sex === s), onclick: () => { sex = s; pick.forEach(b => b.setAttribute('aria-pressed', String(b === pick[s === 'female' ? 0 : 1]))); } }, s === 'female' ? 'Female' : 'Male'));
  page(back(home), h('h1', {}, 'About you'), form('Save', async f => {
    const height = number(f.height), age = number(f.age);
    if (!(height >= 120 && height <= 230)) throw new Error('Type your height in centimetres, between 120 and 230.');
    if (!sex) throw new Error('Choose female or male.');
    if (age !== null && !(age >= 18 && age <= 110)) throw new Error('This is made for adults. Check the age, or leave it empty.');
    profile = { heightCm: height, sex, ...(age && { age }) };
    await setSetting('profile', profile);
    then();
  },
  h('.card', {}, sideField('Height, cm', { name: 'height', value: profile?.heightCm ? String(profile.heightCm) : '', required: true }), h('small', {}, 'It sets the scale of the photos, so measure it if you can.')),
  h('div', { role: 'group', 'aria-label': 'Sex' }, h('.choice', {}, pick), h('small', {}, 'For the sizes and the body fat range.')),
  sideField('Age (optional)', { name: 'age', value: profile?.age ? String(profile.age) : '', inputmode: 'numeric' })));
}

function kilos(s) {
  const v = number(s);
  if (v !== null && !(v >= 30 && v <= 300)) throw new Error('Type your weight in kilograms, between 30 and 300.');
  return v;
}
const today = (t = Date.now()) => { const d = new Date(t); return new Date(d - d.getTimezoneOffset() * 60000).toISOString().slice(0, 10); };

/// New tape figures, or a check-in's own to correct.
function tapeForm(c) {
  atHome = false;
  const value = v => (v ? String(v) : '');
  page(back(c ? () => detail(c) : home), h('h1', {}, 'Tape figures'),
    h('p.quiet', {}, 'In centimetres. Leave out any you didn’t measure. A tape is easily a centimetre or two off, so they’re averaged over time.'), tapeHelp(),
    form('Save', async f => {
      const tape = {};
      for (const [part, p] of Object.entries(PARTS)) {
        const v = number(f[part]);
        if (v === null) continue;
        if (!(v >= 10 && v <= 250)) throw new Error(`${p.name}: type centimetres, between 10 and 250.`);
        tape[part] = v;
      }
      const weight = kilos(f.weight);
      if (!Object.keys(tape).length && !weight && !c?.result) throw new Error('Type at least one figure.');
      const when = f.date === today(c?.date) && c ? c.date : f.date === today() ? Date.now() : new Date(`${f.date}T12:00`).getTime();
      if (!(when <= Date.now() + 60000)) throw new Error('Choose today or an earlier day.');
      const { weightKg: _, ...rest } = c?.profile ?? profile;
      await saveCheckIn({ ...(c ?? { id: crypto.randomUUID(), result: null }), date: when, profile: { ...rest, ...(weight && { weightKg: weight }) }, tape });
      home();
    },
    h('label.side.wide', {}, h('span', {}, 'Day'), h('input', { type: 'date', name: 'date', value: today(c?.date), max: today(), required: true })),
    h('.card', {}, Object.entries(PARTS).map(([part, p]) => sideField(p.name, { name: part, value: value(c?.tape[part]) }))),
    sideField('Weight, kg', { name: 'weight', value: value(c?.profile.weightKg) })));
}

async function saveCheckIn(c, photos) {
  await store.save(c, photos);
  await refresh();
  sync();
}

// MARK: Photos

function before() {
  atHome = false;
  let front = true;
  const pick = ['Front', 'Back'].map((name, i) => h('button', { type: 'button', 'aria-pressed': String(!i), onclick: () => { front = !i; pick.forEach((b, j) => b.setAttribute('aria-pressed', String(i === j))); lens.textContent = lensText(); } }, name));
  const lensText = () => (front ? 'The screen faces you, so you can see yourself.' : 'Sharper, but the screen faces away. Go by the voice.');
  const lens = h('small', {}, lensText());
  const tips = [
    ['Stand the phone upright', 'Straight up, not leaning back, about waist high and 2 to 3 metres from where you’ll stand. Leave it there for both views.'],
    ['Wear fitted clothes, tie long hair up', 'Loose clothes and hair are measured as if they were you. Wear the same each time.'],
    ['Same place, light and time of day', 'A plain wall behind you works best, clear of door handles and furniture, with nobody else in view.'],
    ['Arms and legs apart', 'Leave a gap all the way down to your hands, with your feet slightly apart. For the side photos, let your arms hang straight down, with your hands on the sides of your thighs.'],
    ['Sound on', 'Turn silent mode off and the volume up. Once you’ve started, just follow the voice.'],
  ];
  load().catch(() => {});  // a head start
  page(back(home), h('h1', {}, 'Ten photos, hands-free'), h('.card', {}, h('ul.tips', {}, tips.map(([a, b]) => h('li', {}, h('strong', {}, a), h('span', {}, b))))),
    form('Start', async f => {
      const weight = kilos(f.weight), voice = new Voice();
      await askForMotion();
      await shoot({ ...profile, ...(weight && { weightKg: weight }) }, front, voice);
    },
    h('div', { role: 'group', 'aria-label': 'Camera' }, h('.choice', {}, pick), lens),
    sideField('Weight today, kg (optional)', { name: 'weight' })));
}

async function shoot(who, front, voice) {
  const video = h('video', { playsinline: true, muted: true, class: front ? 'mirror' : '' }), guide = h('canvas', { class: front ? 'mirror' : '', 'aria-hidden': 'true' });
  const count = h('.count', { 'aria-hidden': 'true' }), stage = h('.stage', {}, video, guide, count), words = h('strong', { 'aria-live': 'polite' }, 'Getting ready. The first time takes a minute.'), dots = h('span');
  const mute = h('button', { type: 'button', onclick: () => { voice.muted = !voice.muted; if (voice.muted) speechSynthesis?.cancel(); mute.textContent = voice.muted ? 'Voice on' : 'Voice off'; } }, 'Voice off');
  const last = checkIns.filter(c => c.result?.method === METHOD).at(-1)?.result;
  let drawn;
  const capture = new Capture({ video, voice, front, show: s => {
    stage.className = `stage${s.good ? ' good' : ''}${s.flash ? ' flash' : ''}`;
    words.textContent = s.message;
    count.textContent = s.count || '';
    dots.replaceChildren(s.view === 'front' ? 'Front ' : 'Side ', h('span.dots', { 'aria-label': `${s.taken} of 5` }, '●'.repeat(s.taken) + '○'.repeat(5 - s.taken)));
    if (drawn !== s.view && video.videoWidth) { drawn = s.view; drawGuide(guide, video, last?.[s.view]); }
  } });
  const quit = () => { capture.stop(); voice.close(); unload(); home(); };
  const hidden = () => { if (document.hidden) quit(); };
  document.addEventListener('visibilitychange', hidden);
  page(h('.buttons', {}, h('button', { type: 'button', onclick: quit }, 'Cancel'), mute), stage, h('.say', {}, words, dots));
  document.body.className = 'shooting';
  atHome = false;
  try {
    await load();
    const { frames, photos, seen } = await capture.run();
    words.textContent = 'All done';
    await voice.say('All done. You can come back to the phone.');
    const result = measure(frames, who);
    if (!result) throw new Error('The photos didn’t agree with each other, so nothing was measured. Keep still between beeps. A plain background and even light help most.');
    voice.close();
    unload();
    review(who, result, photos, seen);
  } catch (e) {
    capture.stop();
    if (e instanceof Stopped) return;
    voice.close();
    unload();
    page(back(home), h('h1', {}, 'No check-in this time'), h('p', {}, e.message), h('button.main', { type: 'button', onclick: before }, 'Try again'));
  } finally { document.removeEventListener('visibilitychange', hidden); }
}

/// Where you stood last time, faintly, so that it's easy to stand there again.
function drawGuide(canvas, video, rings) {
  const W = canvas.width = video.videoWidth, H = canvas.height = video.videoHeight, c = canvas.getContext('2d');
  if (!rings) return;
  c.strokeStyle = 'rgba(255,255,255,.55)';
  c.lineWidth = W / 220;
  c.setLineDash([W / 60, W / 90]);
  for (const ring of rings) { c.beginPath(); ring.forEach(([x, y]) => c.lineTo(W / 2 + x * H * 0.8, H * (0.92 - y * 0.8))); c.closePath(); c.stroke(); }
}

const table = rows => h('.card', {}, rows.map(([a, b]) => h('.row', {}, h('span', {}, a), h('span.num', {}, b))));

function review(who, result, photos, seen) {
  const c = { id: crypto.randomUUID(), date: Date.now(), profile: who, result, tape: {}, photos: { front: photos.front.length, side: photos.side.length }, seen };
  const t = new Trend([...checkIns, c]), missing = Object.entries(PARTS).filter(([p, v]) => v.photo && !result.sizes[p]).map(([, v]) => v.name.toLowerCase());
  page(h('h1', {}, 'Your sizes'), sizeTable(t, c),
    missing.length > 0 && h('p.quiet', {}, `Couldn’t be seen clearly: ${missing.join(', ')}. Arms and legs further apart helps.`),
    !Object.values(t.factors).some(f => f?.usable) && h('p.quiet', {}, 'These are typical for your outline. Add your tape figures within three days and they’ll be set to your own level.'),
    form('Save', async () => {
      await saveCheckIn(c, Object.fromEntries(['front', 'side'].flatMap(v => photos[v].map((b, i) => [photoKey(c.id, v, i), b]))));
      if (canFilm()) beforeTurns(c, true); else home();
    }),
    h('button', { type: 'button', onclick: before }, 'Take them again'), h('button.plain.danger', { type: 'button', onclick: home }, 'Throw away'));
}

// MARK: Turns on video

/// Right after the photos, or later from the check-in. The photos are safe by now, whatever happens here.
function beforeTurns(c, fresh) {
  atHome = false;
  let front = true;
  const pick = ['Front', 'Back'].map((name, i) => h('button', { type: 'button', 'aria-pressed': String(!i), onclick: () => { front = !i; pick.forEach((b, j) => b.setAttribute('aria-pressed', String(i === j))); } }, name));
  const tips = [
    ['Same clothes, phone in the same place', 'Stand a little further back than for the photos, so there’s room to turn.'],
    ['Turn slowly, on one spot', 'Once all the way round, in about thirty seconds. Small steps, without coming nearer.'],
    ['Then once more, hands behind your head', 'Arms hide the chest and hips for much of a turn. The voice says when.'],
  ];
  load().catch(() => {});
  page(!fresh && back(() => detail(c)), h('h1', {}, fresh ? 'Saved. Two slow turns as well?' : 'Two slow turns'),
    h('p.quiet', {}, 'This is a test, to find out whether video reads better than photos. It takes about two minutes and changes nothing in your check-in.'),
    h('.card', {}, h('ul.tips', {}, tips.map(([a, b]) => h('li', {}, h('strong', {}, a), h('span', {}, b))))),
    h('.card', {}, h('h2', {}, 'The videos are kept'),
      h('p.quiet', {}, 'Without sound, encrypted, in the same private cloud account as your photos. The person who sent you your link can open them, to measure them again. Deleting the check-in deletes them too, for good within 30 days.')),
    h('div', { role: 'group', 'aria-label': 'Camera' }, h('.choice', {}, pick)),
    h('button.main', { type: 'button', onclick: () => filmTurns(c, front, new Voice()) }, 'Film two turns'),
    h('button.plain', { type: 'button', onclick: () => { unload(); home(); } }, 'Not now'));
}

async function filmTurns(c, front, voice) {
  const video = h('video', { playsinline: true, muted: true, class: front ? 'mirror' : '' }), stage = h('.stage', {}, video);
  const words = h('strong', { 'aria-live': 'polite' }, 'Getting ready'), dots = h('span');
  const mute = h('button', { type: 'button', onclick: () => { voice.muted = !voice.muted; if (voice.muted) speechSynthesis?.cancel(); mute.textContent = voice.muted ? 'Voice on' : 'Voice off'; } }, 'Voice off');
  const film = new Film({ video, voice, front, arms: ['out', 'up'], show: s => {
    stage.className = `stage${s.good ? ' good' : ''}${s.filming ? ' filming' : ''}`;
    words.textContent = s.message;
    dots.replaceChildren(s.filming ? 'Filming ' : '', h('span.dots', { 'aria-label': `${s.quarters} of 4 quarters turned` }, '●'.repeat(s.quarters) + '○'.repeat(4 - s.quarters)));
  }, kept: async ({ arms, blob, seconds }) => {
    const pieces = await store.keepFilm(c.id, arms, blob, c.turns?.find(t => t.arms === arms)?.pieces);
    c = await saveTurn(c, { arms, pieces, type: blob.type, seconds, date: Date.now() });
  } });
  const leave = () => { film.stop(); voice.close(); unload(); home(); sync(); }, hidden = () => { if (document.hidden) leave(); };
  document.addEventListener('visibilitychange', hidden);
  page(h('.buttons', {}, h('button', { type: 'button', onclick: leave }, 'Cancel'), mute), stage, h('.say', {}, words, dots));
  document.body.className = 'shooting';
  atHome = false;
  let films;
  try {
    await load();
    films = await film.run();
    words.textContent = 'All done';
    await voice.say('All done. You can come back to the phone.');
  } catch (e) {
    film.stop();
    if (e instanceof Stopped) return;
    unload();
    page(back(home), h('h1', {}, 'No video this time'), h('p', {}, e.message), h('p', {}, 'Your photos and sizes are saved.'), h('button.main', { type: 'button', onclick: () => beforeTurns(c) }, 'Try again'));
    return;
  } finally { document.removeEventListener('visibilitychange', hidden); voice.close(); }

  // The films are safe. Measuring them is a bonus, and can be left.
  sync();
  await measureTurns(c, films.length > 1 ? 'Both turns are saved' : 'One turn is saved', films.map(f => ({ arms: f.arms, all: going => every(f, going) })));
}

/// Keeps a turn in the check-in as it is now: that may have changed since.
async function saveTurn(c, turn) {
  c = checkIns.find(x => x.id === c.id) ?? c;
  c = { ...c, turns: [...(c.turns || []).filter(t => t.arms !== turn.arms), turn] };
  await store.save(c);
  await refresh();
  return c;
}

/// `jobs`: [{arms, all: going => its samples}]. Whatever stops a turn from being measured is kept with it.
async function measureTurns(c, title, jobs) {
  let left = false;
  const say = h('p', { role: 'status' }, 'Getting ready to measure them.');
  page(h('h1', {}, title), say, h('button.main', { type: 'button', onclick: () => { left = true; unload(); home(); } }, 'Skip this'));
  const lock = await navigator.wakeLock?.request('screen').catch(() => null);
  const round = o => o && Object.fromEntries(Object.entries(o).map(([k, v]) => [k, Math.round(v * 100) / 100]));
  for (const [i, { arms, all }] of jobs.entries()) {
    const began = Date.now();
    let r;
    try {
      if (!left) await load();
      const seen = !left && await all(part => { say.textContent = `Measuring them: ${Math.round((i + part) / jobs.length * 100)}%. This can take a few minutes. You can skip it: the videos are kept.`; return !left; });
      if (!left && seen) r = { seen: seen.length, ...measureTurn(seen, arms, c.profile) };
    } catch (e) { if (!left) r = { problem: 'It couldn’t be measured.', error: String(e?.message ?? e).slice(0, 200) }; }
    if (left || !r) r = { problem: 'Measuring it was skipped.', skipped: true };
    // Only what the film itself is, without what an earlier go said.
    const now = (checkIns.find(x => x.id === c.id) ?? c).turns?.find(t => t.arms === arms);
    if (!now || !checkIns.some(x => x.id === c.id)) break;  // deleted meanwhile
    // An earlier result is worth more than a go that was skipped or went wrong.
    if (now.sizes && !r.sizes) continue;
    const { pieces, type, seconds, date } = now;
    c = await saveTurn(c, { arms, pieces, type, seconds, date, method: TURN_METHOD, took: Math.round((Date.now() - began) / 1000), ...r, sizes: round(r.sizes), asPhotos: round(r.asPhotos) });
  }
  lock?.release().catch(() => {});
  sync();
  if (left) return;
  unload();
  page(h('h1', {}, title), turnTable(c), h('button.main', { type: 'button', onclick: home }, 'Done'));
}

/// Turns without sizes, or measured an older way.
const unmeasured = c => (c.turns || []).filter(t => t.pieces && (t.method !== TURN_METHOD || t.skipped || t.error));

/// Photos beside the turns, both as measured: before the tape sets the level.
function turnTable(c) {
  const by = arms => c.turns?.find(t => t.arms === arms), cell = v => h('td', {}, v ? v.toFixed(1) : '–');
  const rows = Object.entries(PARTS).filter(([p]) => c.turns?.some(t => t.sizes?.[p]));
  return h('.card', {}, rows.length > 0 && h('table.turns', {}, h('tr', {}, ['cm', 'Photos', 'Arms out', 'Hands up'].map(t => h('th', { scope: 'col' }, t))),
    rows.map(([p, v]) => h('tr', {}, h('th', { scope: 'row' }, v.name), cell(c.result?.sizes[p]?.cm), cell(by('out')?.sizes?.[p]), cell(p === 'chest' || p === 'waist' || p === 'hips' || p === 'highHips' ? by('up')?.sizes?.[p] : null)))),
    c.turns?.filter(t => t.problem).map(t => h('p', {}, `${t.arms === 'out' ? 'Arms out' : 'Hands up'}: ${t.problem} The video is kept, so it can still be looked into.`)),
    c.turns?.some(t => !t.problem && !t.sizes) && h('p', {}, 'Not everything is measured yet. The videos are kept.'),
    h('small', {}, 'A test: video isn’t used in your sizes or trends yet. These are as measured, before the tape sets the level.'));
}

function sizeTable(t, c) {
  const rows = Object.entries(PARTS).flatMap(([part, p]) => { const r = p.photo && t.photo(part).find(x => x.id === c.id); return r ? [[p.name, cm(r.value)]] : []; });
  const fat = t.fat().find(x => x.id === c.id);
  return table([...rows, ...(fat ? [['Body fat, rough range', fatText(fat)]] : [])]);
}

/// A photo that stays off the screen until it's asked for. The middle shot of the five.
async function picture(c, view) {
  const url = URL.createObjectURL(await store.photo(photoKey(c.id, view, Math.min(2, c.photos[view] - 1))));
  const img = h('img', { alt: `${view === 'front' ? 'Front' : 'Side'} photo, ${day(c.date)}`, src: url });
  img.decode().catch(() => {}).finally(() => URL.revokeObjectURL(url));
  return img;
}

function detail(c) {
  atHome = false;
  const shown = h('div'), tape = Object.entries(PARTS).filter(([p]) => c.tape[p]).map(([p, v]) => [v.name, cm(c.tape[p])]);
  page(back(home), h('h1', {}, day(c.date)),
    c.profile.weightKg && table([['Weight', `${c.profile.weightKg.toFixed(1)} kg`]]),
    c.result && (c.result.method === METHOD ? sizeTable(trend, c) : h('p.quiet', {}, 'Measured an older way, so it isn’t compared.')),
    measured(c) && h('button', { type: 'button', onclick: () => oneBody(c, () => detail(c)) }, 'See it in 3D'),
    c.turns && h('h2', {}, 'From the videos'), c.turns && turnTable(c),
    unmeasured(c).length > 0 && h('button', { type: 'button', onclick: () => measureTurns(c, 'From the videos', unmeasured(c).map(t => ({ arms: t.arms, all: async going => watched(await store.film(c.id, t), t.seconds, going) }))) }, unmeasured(c).some(t => t.sizes) ? 'Measure the videos again' : 'Measure the videos'),
    tape.length > 0 && h('h2', {}, 'By tape'), tape.length > 0 && table(tape),
    c.photos && h('button', { type: 'button', onclick: async e => {
      e.target.disabled = true;
      try { shown.replaceChildren(h('.pair', {}, await Promise.all(['front', 'side'].map(v => picture(c, v))))); e.target.remove(); } catch (x) { shown.replaceChildren(h('p.bad', {}, x.message)); e.target.disabled = false; }
    } }, 'Show photos'), shown,
    c.photos && canFilm() && h('button', { type: 'button', onclick: () => beforeTurns(c) }, c.turns ? 'Film the turns again' : 'Film two turns'),
    h('button', { type: 'button', onclick: () => tapeForm(c) }, tape.length ? 'Change tape figures or weight' : 'Add tape figures or weight'),
    h('button.plain.danger', { type: 'button', onclick: () => sure('Delete this check-in?', 'Its sizes, photos and videos go from every phone now, and from the cloud for good within 30 days.', 'Delete', async () => { await store.remove(c); await refresh(); home(); sync(); }, () => detail(c)) }, 'Delete this check-in'));
}

function sure(title, text, yes, act, no) {
  page(h('h1', {}, title), h('p', {}, text), form(yes, act), h('button', { type: 'button', onclick: no }, 'Cancel'));
}

const look = c => ({ front: c.result.front, side: c.result.side });
const measured = c => c?.result?.method === METHOD;

/// One check-in as a 3D figure.
function oneBody(c, leave) {
  atHome = false;
  const figure = h('div'), parts = Object.entries(PARTS).flatMap(([key, p]) => { const r = p.photo && trend.photo(key).find(x => x.id === c.id); return r ? [{ key, name: p.name, size: r.value }] : []; });
  page(back(leave), h('h1', {}, 'Your body in 3D'), h('p.quiet', {}, day(c.date)), figure);
  threeD(figure, { sex: c.profile.sex, heightCm: c.profile.heightCm, parts, looks: [look(c)], single: true });
}

/// Two check-ins: the 3D figure, the outlines over each other, and the photos side by side.
function compare(a, b, view = 'front') {
  atHome = false;
  const all = checkIns.filter(c => c.photos || c.result);
  a ??= all[0]; b ??= all.at(-1);
  const choose = (now, set, label) => h('label', {}, label, h('select', { onchange: e => set(all[e.target.selectedIndex]) }, all.map(c => h('option', { selected: c === now }, day(c.date)))));
  const both = a !== b && a.result?.method === METHOD && b.result?.method === METHOD;
  const parts = !both ? [] : Object.entries(PARTS).flatMap(([key, p]) => {
    const r = p.photo ? trend.photo(key) : [], x = r.find(v => v.id === a.id), y = r.find(v => v.id === b.id);
    return x && y ? [{ key, name: p.name, before: x.value, after: y.value, needed: Math.max(trend.needed(key).cm, 1.96 * Math.hypot(x.error, y.error)) }] : [];
  });
  const figure = h('div'), photos = h('div.card');
  page(back(home), h('h1', {}, 'Compare'),
    h('.pair', {}, choose(a, c => compare(c, b, view), 'Earlier'), choose(b, c => compare(a, c, view), 'Later')),
    parts.length ? figure : h('p.quiet', {}, a === b ? 'Pick two different check-ins.' : 'These can’t be compared by size: one of them was measured an older way.'),
    both && h('.card', {}, h('h2', {}, 'Outlines'), h('.pair', {}, overlay('Front', a.result.front, b.result.front), overlay('Side', a.result.side, b.result.side)),
      h('p.quiet', {}, 'Filled is earlier, the line is later, both at the same height. Arms and feet held differently show up here too, so go by the sizes.')),
    a.photos && b.photos && photos);
  if (parts.length) threeD(figure, { sex: b.profile.sex, heightCm: b.profile.heightCm, parts, looks: [a, b].map(look) });
  if (a.photos && b.photos) show(view);

  function show(v) {
    view = v;
    const slot = (c, when) => { const f = h('figure', {}, h('p.quiet', {}, 'Loading…')); picture(c, v).then(i => f.replaceChildren(i, when), e => f.replaceChildren(h('p.bad', {}, e.message))); return f; };
    photos.replaceChildren(h('h2', {}, 'Photos'),
      h('.choice', {}, ['front', 'side'].map(x => h('button', { type: 'button', 'aria-pressed': String(x === v), onclick: () => show(x) }, x === 'front' ? 'Front' : 'Side'))),
      h('.pair', {}, slot(a, 'Earlier'), slot(b, 'Later')));
  }
}

/// One panel for as long as the page is open: browsers allow only a few 3D canvases.
let panel = null, figureData = null;
async function threeD(place, what) {
  try {
    if (!panel) {
      place.append(h('p.quiet', {}, 'Loading the 3D figure…'));
      figureData ??= fetch('/body3d.json').then(r => { if (!r.ok) throw new Error('The 3D figure couldn’t be loaded.'); return r.json(); });
      const data = await figureData;
      if (!panel) { const root = h('div'); panel = { root, view: new Body3D.Panel(root, data) }; }
    }
    if (!place.isConnected) return;  // another pair was picked meanwhile
    place.replaceChildren(panel.root);
    panel.view.show(what);
  } catch (e) { figureData = null; place.replaceChildren(h('p.bad', {}, e.message), table(what.parts.map(p => [p.name, what.single ? cm(p.size) : Math.abs(p.after - p.before) >= p.needed ? `${signed(p.after - p.before)} cm` : 'No clear change']))); }
}

function overlay(title, before, after) {
  const c = h('canvas.overlay', { width: 330, height: 600, role: 'img', 'aria-label': `${title} outlines. The sizes are listed above.` }), x = c.getContext('2d');
  const path = rings => { x.beginPath(); for (const ring of rings || []) { ring.forEach(([u, v], i) => x[i ? 'lineTo' : 'moveTo'](165 + u * 576, 588 - v * 576)); x.closePath(); } };
  path(before); x.fillStyle = 'rgba(255,255,255,.35)'; x.fill('evenodd');
  path(after); x.strokeStyle = '#3cc4ee'; x.lineWidth = 4; x.lineJoin = 'round'; x.stroke();
  return h('figure', {}, c, h('small', {}, title));
}

// MARK: Settings

async function settings() {
  atHome = false;
  const { name } = store.account;
  const out = async () => {
    const n = await store.waiting(), leave = async () => { await call('POST', 'logout', { token: store.account.token, json: {} }).catch(() => {}); await forget(); store = null; note = ''; signIn(); };
    if (n) sure('Sign out now?', 'Some of what you saved hasn’t been sent yet, and would be lost.', 'Sign out anyway', leave, settings); else await leave();
  };
  page(back(home), h('h1', {}, 'Settings'), h('p.quiet', {}, `Signed in as ${name}.`),
    h('button', { type: 'button', onclick: () => about(settings) }, 'Height, sex and age'), consent(),
    h('button', { type: 'button', onclick: out }, 'Sign out'),
    h('button.plain.danger', { type: 'button', onclick: () => sure('Delete everything?', 'Your account, every check-in, photo and video go for good, at once. This can’t be undone.', 'Delete everything', async () => {
      await call('DELETE', 'account', { token: store.account.token });
      await forget();
      store = null; checkIns = []; profile = null; note = '';
      signIn('Everything has been deleted.');
    }, settings) }, 'Delete everything'));
}

start().catch(e => page(h('h1', {}, 'Body Scan'), h('p', {}, 'This page couldn’t start. Private browsing may be on.'), h('small', {}, e.message)));
