// "How it works". The words and the drawing are in help.json, which the iPhone app shows too.
import { h } from './page.js';

let words;
const load = () => (words ||= fetch('/help.json').then(r => { if (!r.ok) throw new Error(); return r.json(); }).catch(() => { words = null; throw new Error('This couldn’t be loaded. Check the connection and try again.'); }));
const steps = (list, kind = 'ol') => h(`${kind}.steps`, {}, list.map(s => h('li', {}, s)));

/// Where the tape goes, numbered as in the list below it.
function drawing({ rings, lines }, parts) {
  const NS = 'http://www.w3.org/2000/svg', s = (tag, a, text) => { const e = document.createElementNS(NS, tag); for (const k in a) e.setAttribute(k, a[k]); if (text) e.textContent = text; return e; };
  const svg = s('svg', { viewBox: '-34 -1 68 102', class: 'places', role: 'img', 'aria-label': 'Where the tape goes for each part' });
  svg.append(s('path', { class: 'body', d: rings.map(r => `M${r.map(([x, y]) => `${x * 100} ${y * 100}`).join('L')}Z`).join('') }));
  for (const l of lines) {
    const y = l.y * 100, n = parts.findIndex(p => p.part === l.part) + 1, left = l.from < 0;
    const x = left ? -31 : 31;
    svg.append(s('line', { class: 'lead', x1: left ? l.from * 100 : l.to * 100, x2: left ? -28 : 28, y1: y, y2: y }),
      s('line', { class: 'tape', x1: l.from * 100, x2: l.to * 100, y1: y, y2: y }), s('text', { x, y: y + 1.4, 'text-anchor': 'middle' }, String(n)));
  }
  return svg;
}

const tape = w => [steps(w.tape.before, 'ul'), drawing(w.figure, w.tape.parts),
  h('ol.parts', {}, w.tape.parts.map(p => h('li', {}, h('strong', {}, p.title), steps(p.steps, 'ul'))))];

/// Only the tape, to open beside the figures being typed in.
export function tapeHelp() {
  const inside = h('div'), d = h('details.card', { ontoggle: async () => {
    if (!d.open || inside.childElementCount) return;
    try { inside.replaceChildren(...tape(await load())); } catch (e) { inside.textContent = e.message; }
  } }, h('summary', {}, 'How to measure each one'), inside);
  return d;
}

export async function helpPage() {
  const w = await load();
  return [...w.intro.map(t => h('p', {}, t)),
    h('details.card', { open: true }, h('summary', {}, w.tape.title), tape(w), h('p', {}, w.tape.after.web)),
    ...w.sections.map(x => h('details.card', {}, h('summary', {}, x.title), steps(x.steps, 'ul'), x.note && h('p', {}, x.note)))];
}
