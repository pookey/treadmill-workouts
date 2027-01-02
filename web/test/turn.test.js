import { readFileSync } from 'node:fs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { Shape } from '../site/js/body.js';
import { angles, measureTurn, quarters } from '../site/js/turn.js';

const read = p => JSON.parse(readFileSync(new URL(p, import.meta.url)));
/// The app's own made-up turn, and what the app measures on it.
const turn = read('../../macos/Tests/PadKitTests/Fixtures/body-turn.json'), app = read('turn.json');
/// Where the app's joint finder puts joints (BodyMeasurer.usualLevels).
const LEVELS = { front: [{ joints: ['leftShoulder', 'rightShoulder'], at: 0.200 }, { joints: ['leftHip', 'rightHip'], at: 0.446 }] };
const samples = () => turn.frames.map(f => {
  const pixels = new Uint8Array(turn.width * turn.height);
  let at = 0;
  f.runs.forEach((n, i) => { if (i % 2) pixels.fill(1, at, at + n); at += n; });
  return { time: f.time, shape: Shape.from({ width: turn.width, height: turn.height, pixels }), joints: Object.fromEntries(Object.entries(f.joints).map(([k, [x, y]]) => [k, { x, y }])) };
});
const who = { heightCm: turn.heightCm, sex: 'male' };

test('the same sizes from a turn as the iPhone app', () => {
  for (const arms of ['out', 'up']) {
    const r = measureTurn(samples(), arms, who, LEVELS);
    assert.deepEqual(Object.keys(r.sizes).sort(), Object.keys(app[arms]).sort());
    for (const [k, v] of Object.entries(app[arms])) assert.ok(Math.abs(r.sizes[k] - v) < 0.01, `${arms} ${k}: ${r.sizes[k]}, app ${v}`);
  }
});

test('counts the quarters, does without the head, and refuses half a turn', () => {
  const s = samples();
  assert.deepEqual([4, 12, 22, 32, 40].map(n => quarters(s.slice(0, n))), [0, 1, 2, 3, 4]);
  const cut = samples().map((f, i, all) => {
    if (Math.abs(Math.sin(2 * Math.PI * i / (all.length - 1))) < 0.5) return f;
    return { ...f, shape: f.shape.reframed(f.shape.top + 25, f.shape.height - 25) };
  });
  for (const k of ['waist', 'highHips', 'hips']) assert.ok(Math.abs(measureTurn(cut, 'up', who).sizes[k] - measureTurn(samples(), 'up', who).sizes[k]) < 0.5, k);
  assert.match(measureTurn(s.slice(0, 26), 'out', who).problem, /all the way round/);
  assert.match(measureTurn(s.slice(0, 10), 'out', who).problem, /Too little/);
});

test('standing still before and after is no part of the turn', () => {
  const at = (s, time) => ({ ...s, time }), first = samples()[0], last = samples().at(-1), step = 0.6;
  const all = [...Array.from({ length: 10 }, (_, i) => at(first, i * step)), ...samples().map(s => at(s, s.time - first.time + 10 * step))];
  const end = all.at(-1).time;
  for (let i = 1; i <= 12; i++) all.push(at(last, end + i * step));
  const a = angles(all), { PI } = Math;
  assert.ok(a.slice(0, 9).every(v => v < 0.1) && a.slice(-7).every(v => v > 2 * PI - 0.1), a.map(v => v.toFixed(2)).join(' '));
  const still = measureTurn(all, 'out', who).sizes, alone = measureTurn(samples(), 'out', who).sizes;
  for (const k of ['waist', 'highHips', 'hips']) assert.ok(Math.abs(still[k] - alone[k]) < 1, k);
});
