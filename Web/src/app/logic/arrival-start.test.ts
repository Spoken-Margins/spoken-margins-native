// The arrival's suggested start says how far in the friend's Margin is (#5801).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { howFarIn, startWithUnheardLabel } from './arrival-start.ts';
import type { Row } from './margins-control-center.ts';

const row = (id: string, sender: string, hearing: Row['hearing'], timeMs: number, depth = 0): Row => ({
  id, depth, sender, hearing, words: 'w', leadIn: null, timeMs, startHereMs: Math.max(0, timeMs - 20_000), starred: false, note: null, parentId: null,
});

test('how far in reads at a glance, minutes rounding down', () => {
  const table: Array<[number, string]> = [
    [0, '0 sec'], [40_000, '40 sec'], [59_999, '59 sec'], [60_000, '1 min'], [119_000, '1 min'],
    [20 * 60_000 + 30_000, '20 min'], [59 * 60_000 + 59_000, '59 min'], [3_600_000, '1 hr'], [3_900_000, '1 hr 5 min'], [-5, '0 sec'],
  ];
  for (const [ms, words] of table) assert.equal(howFarIn(ms), words, String(ms));
});

test('one friend, one unheard Margin: their name, singular, and the distance', () => {
  assert.equal(startWithUnheardLabel([row('a', 'Cole', 'unheard', 90_000)], 90_000), 'Start 1 min in, with Cole’s Margin');
});

test('one friend, several unheard: plural; heard and own rows do not count', () => {
  const rows = [row('y', 'You', 'yours', 10_000), row('h', 'Cole', 'heard', 20_000), row('a', 'Cole', 'unheard', 20 * 60_000), row('b', 'Cole', 'unheard', 30 * 60_000)];
  assert.equal(startWithUnheardLabel(rows, 20 * 60_000), 'Start 20 min in, with Cole’s Margins');
});

test('two friends, or no name: unheard Margins', () => {
  assert.equal(startWithUnheardLabel([row('a', 'Cole', 'unheard', 90_000), row('b', 'Sam', 'unheard', 95_000)], 90_000), 'Start 1 min in, with unheard Margins');
  assert.equal(startWithUnheardLabel([row('a', '', 'unheard', 90_000)], 90_000), 'Start 1 min in, with unheard Margins');
});

test('a Margin in the first seconds needs no distance', () => {
  assert.equal(startWithUnheardLabel([row('a', 'Cole', 'unheard', 3000)], 3000), 'Start with Cole’s Margin');
});
