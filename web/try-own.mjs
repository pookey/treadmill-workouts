// Temporary: node web/try-own.mjs <check-ins json> <out folder>. Plain and own-shaped figures against someone's outlines.
import { readFileSync, writeFileSync } from 'node:fs';
await import('./site/js/body3d.js');
const { Figure } = globalThis.Body3D, data = JSON.parse(readFileSync(new URL('./site/body3d.json', import.meta.url)));
let all = JSON.parse(readFileSync(process.argv[2])); all = (Array.isArray(all) ? all : all.checkIns).filter(c => c.result?.front && c.result?.side);
const pairs = o => (Array.isArray(o) ? Object.fromEntries(Array.from({ length: o.length / 2 }, (_, i) => [o[i * 2], o[i * 2 + 1]])) : o);
const rings = o => (o.rings ?? o).map(r => r.map(p => (Array.isArray(p) ? p : [p.x, p.y])));
const figs = {};
function sil(f, v, ax, H, arms) {
  const o = [];
  for (let y = 0.1; y < 0.9; y += 0.01) {
    let a = 1e9, b = -1e9;
    for (let t = 0; t < f.tris.length; t += 3) {
      const id = [0, 1, 2].map(e => f.tris[t + e]);
      if (!arms && id.some(i => f.weights[i * 4] + f.weights[i * 4 + 1] >= 90)) continue;
      for (let e = 0; e < 3; e++) { const i = id[e], j = id[(e + 1) % 3], p = v[i * 3 + 1] / H, q = v[j * 3 + 1] / H; if ((p > y) === (q > y)) continue; const x = (v[i * 3 + ax] + (v[j * 3 + ax] - v[i * 3 + ax]) * (y - p) / (q - p)) / H; a = Math.min(a, x); b = Math.max(b, x); }
    }
    o.push([y, a, b]);
  }
  return o;
}
function real(rs, sgn, mid) {
  const o = [];
  for (let y = 0.1; y < 0.9; y += 0.01) {
    const x = [];
    for (const r of rs) r.forEach(([a, b], i) => { const [c, d] = r[(i + 1) % r.length]; if ((b > y) !== (d > y)) x.push(sgn * (a + (c - a) * (y - b) / (d - b))); });
    x.sort((a, b) => a - b);
    let s = []; for (let i = 0; i + 1 < x.length; i += 2) s.push([x[i], x[i + 1]]);
    if (mid && y > 0.5) s = s.filter(([a, b]) => a <= 0 && b >= 0);
    o.push(s.length ? [y, s[0][0], s.at(-1)[1]] : [y, NaN, NaN]);
  }
  return o;
}
const home = s => { const v = s.filter(([y, a]) => y > 0.15 && y < 0.41 && Number.isFinite(a)).map(([, a, b]) => (a + b) / 2); return v.reduce((a, b) => a + b, 0) / v.length; };
const err = (p, q, lo, hi) => { const c = home(p) - home(q); let t = 0, n = 0; p.forEach(([y, a, b], i) => { if (y < lo || y > hi || !Number.isFinite(q[i][1])) return; t += Math.abs(a - c - q[i][1]) + Math.abs(b - c - q[i][2]); n += 2; }); return t / n; };
all.forEach((c, n) => {
  const sizes = Object.fromEntries(Object.entries(pairs(c.result.sizes)).map(([k, v]) => [k, v.cm])), H = c.profile.heightCm, f = figs[c.profile.sex] ||= new Figure(data, c.profile.sex);
  const look = { front: rings(c.result.front), side: rings(c.result.side) }, own = f.own([look]);
  const feet = real(look.side, 1).slice(0, 1), low = y => { const x = look.side.flatMap(r => r.filter(p => p[1] < y[1] && p[1] > y[0]).map(p => p[0])); return Math.min(...x) + Math.max(...x); };
  const way = low([0, 0.04]) >= low([0.14, 0.18]) ? 1 : -1;
  const S = real(look.side, way), F = real(look.front, 1, true), line = [`check-in ${n}`];
  const draw = [];
  for (const [name, o] of [['plain', null], ['own', own]]) {
    const v = f.shape(sizes, H, o), s = sil(f, v, 2, H), w = sil(f, v, 0, H);
    line.push(`${name}: side trunk ${(err(s, S, 0.56, 0.86) * H).toFixed(2)} cm, side hips and legs ${(err(s, S, 0.1, 0.56) * H).toFixed(2)}, front trunk ${(err(w, F, 0.5, 0.76) * H).toFixed(2)}`);
    draw.push([name, s, w]);
  }
  console.log(line.join(' | '));
  if (own) console.log('  forward', own.forward.filter((_, i) => i % 4 === 0).map(([y, v]) => `${y.toFixed(2)}:${(v * 100).toFixed(1)}`).join(' '), '\n  deep', own.deep.filter((_, i) => i % 3 === 0 && i > 14).map(([y, v]) => `${y.toFixed(2)}:${v.toFixed(2)}`).join(' '), '\n  full', own.full.filter((_, i) => i % 3 === 0 && i > 14).map(([y, v]) => `${y.toFixed(2)}:${v.toFixed(2)}`).join(' '));
  const poly = (rs, ox, sgn, off) => rs.map(r => `<polygon fill="#ccc" points="${r.map(([x, y]) => `${ox + (sgn * x - off) * 600},${620 - y * 600}`).join(' ')}"/>`).join('');
  const edge = (s, ox, col, off) => [1, 2].map(k => `<polyline fill="none" stroke="${col}" stroke-width="2" points="${s.map(r => `${ox + (r[k] - off) * 600},${620 - r[0] * 600}`).join(' ')}"/>`).join('');
  writeFileSync(`${process.argv[3]}/own-${n}.svg`, `<svg xmlns="http://www.w3.org/2000/svg" width="900" height="640"><rect width="900" height="640" fill="#fff"/>${poly(look.side, 200, way, home(S))}${poly(look.front, 600, 1, 0)}${draw.map(([name, s, w]) => edge(s, 200, name === 'own' ? 'green' : 'red', home(s)) + edge(w, 600, name === 'own' ? 'green' : 'red', 0)).join('')}</svg>`);
});
