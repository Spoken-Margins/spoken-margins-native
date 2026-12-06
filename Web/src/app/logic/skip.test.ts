// The skip length's rules (#3576): which stored values count, and how a Media Session seek picks its offset.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readSettings } from '../store/schema.ts';
import { DEFAULT_SKIP_SECONDS, SKIP_CHOICES, isSkipChoice, seekOffset } from './skip.ts';

test('the choices are 5, 10, 15 and 30 seconds, and 15 is the default', () => {
  assert.deepEqual([...SKIP_CHOICES], [5, 10, 15, 30]);
  assert.equal(DEFAULT_SKIP_SECONDS, 15);
  assert.equal(readSettings([]).skipSeconds, 15);
});

test('a stored length reads back only when it is one of the choices', () => {
  for (const n of [5, 10, 15, 30]) assert.equal(readSettings([{ key: 'skipSeconds', value: n }]).skipSeconds, n);
  for (const value of [7, 0, -5, 60, 10.5, '10', Number.NaN, Number.POSITIVE_INFINITY, null, true, [10], { n: 10 }]) {
    assert.equal(readSettings([{ key: 'skipSeconds', value }]).skipSeconds, 15, `stored ${String(value)}`);
  }
});

test('isSkipChoice accepts only the offered numbers', () => {
  assert.equal(isSkipChoice(10), true);
  assert.equal(isSkipChoice(7), false);
  assert.equal(isSkipChoice('10'), false);
  assert.equal(isSkipChoice(undefined), false);
});

test('a Media Session seek uses the browser offset when usable, else the chosen length', () => {
  assert.equal(seekOffset({ seekOffset: 20 }, 10), 20);
  assert.equal(seekOffset({ seekOffset: 2.5 }, 10), 2.5);
  assert.equal(seekOffset({ seekOffset: 0 }, 10), 10);
  assert.equal(seekOffset({ seekOffset: -5 }, 10), 10);
  assert.equal(seekOffset({ seekOffset: Number.NaN }, 10), 10);
  assert.equal(seekOffset({ seekOffset: Number.POSITIVE_INFINITY }, 10), 10);
  assert.equal(seekOffset({ seekOffset: null }, 10), 10);
  assert.equal(seekOffset({}, 5), 5);
  assert.equal(seekOffset(undefined, 30), 30);
});
