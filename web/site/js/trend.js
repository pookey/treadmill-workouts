// What's tracked, and what has changed between check-ins. A check-in is
// {id, date (ms), profile, result: from the photos or null, tape: {part: cm}, tapeFat?}.
import { bodyFat, METHOD } from './body.js';

/// In the order of a measurement sheet. `photo`: worked out from photos; the rest are by tape only.
/// `photo` and `tape` are the smallest change worth believing, in cm, until your own repeats say better.
export const PARTS = {
  neck: { name: 'Neck', tape: 1 },
  shoulders: { name: 'Shoulders', tape: 2 },
  chest: { name: 'Chest', photo: 4, tape: 2 },
  upperArmRight: { name: 'Right upper arm', photo: 2.1, tape: 1 },
  upperArmLeft: { name: 'Left upper arm', photo: 2.1, tape: 1 },
  forearmRight: { name: 'Right forearm', photo: 1.6, tape: 1 },
  forearmLeft: { name: 'Left forearm', photo: 1.6, tape: 1 },
  waist: { name: 'Waist', photo: 3.8, tape: 2 },
  highHips: { name: 'Hips, top', photo: 4.1, tape: 2 },
  hips: { name: 'Hips, bottom', photo: 2.9, tape: 2 },
  thighRight: { name: 'Right thigh', photo: 2.3, tape: 1.5 },
  thighLeft: { name: 'Left thigh', photo: 2.3, tape: 1.5 },
  calfRight: { name: 'Right calf', photo: 1.4, tape: 1 },
  calfLeft: { name: 'Left calf', photo: 1.4, tape: 1 },
};

const DAY = 86400000;
/// Check-ins this close together are of the same body: any difference is scatter.
export const NEAR = 3 * DAY;
const REPEATS = 4;
const mean = v => v.reduce((a, b) => a + b, 0) / v.length;

export class Trend {
  constructor(all) {
    this.checkIns = [...all].sort((a, b) => a.date - b.date);
    this.photos = this.checkIns.filter(c => c.result?.method === METHOD);
    this.factors = {};
    for (const part of Object.keys(PARTS)) this.factors[part] = this.#factor(part);
  }

  /// How the tape and the photos differ for a part, over every time both were done within three days. One figure for
  /// all check-ins, so it sets the level and never bends the trend; a tape pulled tight once is averaged out.
  #factor(part) {
    const ratios = this.checkIns.filter(c => c.tape?.[part] > 0).flatMap(c => {
      const near = this.photos.filter(p => p.result.sizes[part] && Math.abs(p.date - c.date) <= NEAR).map(p => p.result.sizes[part].cm);
      return near.length ? [c.tape[part] / mean(near)] : [];
    });
    if (!ratios.length) return null;
    const k = mean(ratios);
    // Further apart than that is a typing mistake or the wrong place.
    return { k, times: ratios.length, usable: k > 0.75 && k < 1.33 };
  }

  #k(part) { const f = this.factors[part]; return f?.usable ? f.k : 1; }

  /// Oldest first: {id, date, value, error}.
  photo(part) {
    const k = this.#k(part);
    return this.photos.filter(c => c.result.sizes[part]).map(c => {
      const s = c.result.sizes[part];
      return { id: c.id, date: c.date, value: s.cm * k, error: (s.spread || 0) * k / Math.sqrt(s.shots) };
    });
  }

  tape(part) { return this.checkIns.filter(c => c.tape?.[part] > 0).map(c => ({ id: c.id, date: c.date, value: c.tape[part], error: 0 })); }

  /// Goes by the waist from the photos at the tape's level, or else by the tape.
  fat() {
    return this.checkIns.flatMap(c => {
      const s = c.result?.method === METHOD ? c.result.sizes.waist : null;
      const r = s ? bodyFat(s.cm * this.#k('waist'), c.profile) : c.tape?.waist ? bodyFat(c.tape.waist, c.profile, true) : null;
      return r ? [{ id: c.id, date: c.date, ...r }] : [];
    });
  }

  weight() { return this.checkIns.filter(c => c.profile.weightKg).map(c => ({ id: c.id, date: c.date, value: c.profile.weightKg, error: 0 })); }

  /// The smallest difference between two photo check-ins that repeats alone would give less than 1 time in 20.
  needed(part) {
    let squares = 0, freedom = 0;
    for (const c of clusters(this.photo(part))) {
      if (c.length < REPEATS) continue;
      const m = mean(c.map(r => r.value));
      squares += c.reduce((t, r) => t + (r.value - m) ** 2, 0);
      freedom += c.length - 1;
    }
    if (!freedom) return { cm: PARTS[part].photo, learned: false };
    const t = 1.96 + 2.37 / freedom + 2.8 / freedom ** 2;  // Student's t at 95%, near enough
    return { cm: Math.max(0.3, t * Math.sqrt(2 * squares / freedom)), learned: true };
  }

  get repeats() { return Math.max(0, ...clusters(this.photos).map(c => c.length)); }

  /// Since the first check-in with this part: {delta, needed, clear, by: 'photos' | 'tape'}, or null with only one.
  change(part) {
    for (const [by, r] of [['photos', PARTS[part].photo ? this.photo(part) : []], ['tape', this.tape(part)]]) {
      if (r.length < 2) continue;
      const a = r[0], b = r[r.length - 1], delta = b.value - a.value;
      const needed = by === 'tape' ? PARTS[part].tape : Math.max(this.needed(part).cm, 1.96 * Math.hypot(a.error, b.error));
      return { delta, needed, clear: Math.abs(delta) >= needed, by, since: a.date };
    }
    return null;
  }

  get summary() {
    if (!this.checkIns.length) return 'No check-ins yet';
    const c = Object.keys(PARTS).map(p => [SHORT[p.replace(/Right|Left/, '')], this.change(p)]).filter(([, v]) => v);
    if (!c.length) return 'First check-in done. The next one will show what changes.';
    const say = (up, word) => {
      const n = [...new Set(c.filter(([, v]) => v.clear && v.delta > 0 === up).map(([p]) => p))];
      return !n.length ? null : n.length > 5 ? `${n.length} places ${word}` : `${list(n)} ${word}`;
    };
    const s = [say(true, 'up'), say(false, 'down')].filter(Boolean).join('. ');
    return s ? s.replace(/(^|\. )([a-z])/g, (_, a, b) => a + b.toUpperCase()) : 'No clear change yet';
  }
}

const SHORT = { neck: 'neck', shoulders: 'shoulders', chest: 'chest', upperArm: 'upper arms', forearm: 'forearms', waist: 'waist', highHips: 'top of the hips', hips: 'hips', thigh: 'thighs', calf: 'calves' };
const list = w => (w.length < 2 ? w.join('') : `${w.slice(0, -1).join(', ')} and ${w[w.length - 1]}`);

function clusters(sorted) {
  const out = [];
  for (const r of sorted) {
    const last = out[out.length - 1];
    if (last && r.date - last[0].date <= NEAR) last.push(r); else out.push([r]);
  }
  return out;
}
