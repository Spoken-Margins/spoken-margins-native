import assert from 'node:assert/strict';
import { test } from 'node:test';

import { LANE_ORDER, againParts, idleText, insideSwapGuard, keepsLane, laneItem, statusLine, SWAP_GUARD_MS, type LaneKind } from './now-status.ts';

test('the lane draws the first item that applies, in the Design order', () => {
  assert.deepEqual([...LANE_ORDER], ['blocked', 'sent', 'answer', 'off', 'unplayable', 'landing', 'skip', 'next', 'again', 'done']);
  // Each item wins over every item after it.
  LANE_ORDER.forEach((kind, i) => {
    const facts = Object.fromEntries(LANE_ORDER.slice(i).map((k) => [k, true])) as Record<LaneKind, boolean>;
    assert.equal(laneItem(facts), kind);
  });
  assert.equal(laneItem({}), undefined);
  assert.equal(laneItem({ next: false, done: true }), 'done');
  // The answer row and Sent outrank the pill, which used to hide while they showed (#5802's one ask at a time).
  assert.equal(laneItem({ answer: true, next: true }), 'answer');
  assert.equal(laneItem({ sent: true, skip: true }), 'sent');
  // An answer row or Sent is never hidden under Margins off or Hear without the episode, so its 8 s run on screen.
  assert.equal(laneItem({ off: true, answer: true }), 'answer');
  assert.equal(laneItem({ unplayable: true, sent: true }), 'sent');
  // A file whose episode failed: Hear without the episode, not the landing offer's Play, which would fail (#3356).
  assert.equal(laneItem({ landing: true, unplayable: true }), 'unplayable');
});

test('the lane keeps its room on an episode with Margins or with Margins off, and not on one with none', () => {
  assert.equal(keepsLane(2, false, undefined), true);
  assert.equal(keepsLane(0, true, 'off'), true);
  assert.equal(keepsLane(0, false, undefined), false);
  assert.equal(keepsLane(0, false, 'landing'), true);
});

test('the status line picks by the Design order', () => {
  const all = {
    unplayable: 'This episode can’t play here.',
    playing: { who: 'Web fixture', words: 'Hi', deviceVoice: false, shownOnly: false },
    waiting: { whose: 'Web fixture’s', words: 'Hi' },
    answer: { who: 'Web fixture', at: '2:05', words: 'Hi' },
    sent: 'They’ll get it the next time they open Spoken Margins.',
    saved: 'Saved.',
    loading: true,
    lengthNote: 'Your copy is shorter.',
    idle: { friendCount: 2, sender: 'Web fixture', ownCount: 0, unheard: 2, quiet: false },
  };
  const order = ['unplayable', 'playing', 'waiting', 'answer', 'sent', 'saved', 'loading', 'length', 'idle'] as const;
  const keys = ['unplayable', 'playing', 'waiting', 'answer', 'sent', 'saved', 'loading', 'lengthNote', 'idle'] as const;
  order.forEach((kind, i) => {
    const facts = Object.fromEntries(keys.slice(i).map((k) => [k, all[k]]));
    assert.equal(statusLine(facts)?.kind, kind, kind);
  });
  assert.equal(statusLine({}), undefined);
});

test('a playing Margin says whose voice, and a written one read aloud says it is the device’s', () => {
  assert.deepEqual(statusLine({ playing: { who: 'Web fixture', words: 'hello', deviceVoice: false, shownOnly: false } }), {
    kind: 'playing', lead: 'Web fixture', join: 'speaker', text: 'hello',
  });
  assert.equal(statusLine({ playing: { who: 'Web fixture', words: 'hello', deviceVoice: true, shownOnly: false } })?.text, '(your device’s voice) hello');
  assert.deepEqual(statusLine({ playing: { who: 'Web fixture', words: 'hello', deviceVoice: false, shownOnly: true } }), {
    kind: 'playing', lead: 'Web fixture', join: 'colon', text: 'hello',
  });
  assert.equal(statusLine({ playing: { who: 'You', words: 'mine', deviceVoice: false, shownOnly: false } })?.lead, 'You');
  assert.deepEqual(statusLine({ playing: { who: 'Web fixture', words: 'x', deviceVoice: true, shownOnly: false, context: 'The episode before Web fixture’s Margin' } }), {
    kind: 'playing', lead: 'The episode before Web fixture’s Margin', join: 'speaker', text: '',
  });
});

test('a waiting clip, an answer and the unplayable sentence read as the Design says', () => {
  assert.deepEqual(statusLine({ waiting: { whose: 'Web fixture’s', words: 'Hi' } }), { kind: 'waiting', lead: 'Web fixture’s Margin is waiting', join: 'colon', text: 'Hi' });
  assert.deepEqual(statusLine({ answer: { who: 'Web fixture', at: '2:05', words: 'Hi' } }), { kind: 'answer', lead: 'Web fixture', join: 'space', text: '2:05: Hi' });
  assert.equal(statusLine({ unplayable: 'Can’t play.' })?.help, true);
});

test('the idle line counts Margins and agrees with the unheard badge', () => {
  const base = { friendCount: 2, sender: 'Web fixture', ownCount: 0, unheard: 2, quiet: false };
  assert.equal(idleText({ ...base, nextAt: '2:05' }), '2 Margins from Web fixture · next at 2:05');
  assert.equal(idleText({ ...base, unheard: 1 }), '2 Margins from Web fixture · 1 not heard yet');
  assert.equal(idleText({ ...base, unheard: 0 }), '2 Margins from Web fixture · all heard');
  assert.equal(idleText({ ...base, friendCount: 1, unheard: 0 }), '1 Margin from Web fixture · all heard');
  assert.equal(idleText({ ...base, quiet: true, nextAt: '2:05' }), '2 Margins from Web fixture · off for this listen');
  assert.equal(idleText({ ...base, friendCount: 0, ownCount: 2, unheard: 0, nextAt: '0:40' }), '2 of your Margins · next at 0:40');
  assert.equal(idleText({ ...base, friendCount: 0, ownCount: 1, unheard: 0 }), 'Your Margin');
  assert.equal(idleText({ ...base, friendCount: 0, ownCount: 0 }), undefined);
});

test('the swap guard ignores a tap for 500 ms after a swap, and never before one', () => {
  assert.equal(SWAP_GUARD_MS, 500);
  assert.equal(insideSwapGuard(1000, undefined), false);
  assert.equal(insideSwapGuard(1000, 1000), true);
  assert.equal(insideSwapGuard(1499, 1000), true);
  assert.equal(insideSwapGuard(1500, 1000), false);
  // A clock that went backwards (another time origin) never blocks.
  assert.equal(insideSwapGuard(900, 1000), false);
});

test('the second listen label lets the name alone give way', () => {
  assert.deepEqual(againParts('Ben (synthetic test)’s', 1), { before: 'Skip to ', name: 'Ben (synthetic test)', after: '’s Margins · 1 min' });
  assert.deepEqual(againParts('your', 3), { before: 'Skip to your ', after: 'Margins · 3 min' });
  assert.deepEqual(againParts('the', 2), { before: 'Skip to the ', after: 'Margins · 2 min' });
});
