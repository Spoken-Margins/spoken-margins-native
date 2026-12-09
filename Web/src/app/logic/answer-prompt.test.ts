import assert from 'node:assert/strict';
import { test } from 'node:test';

import type { Margin } from '../../shared/model.ts';
import type { InviteStorage } from './app-invite.ts';
import { ANSWERED_KEY, ANSWER_OFFERS_KEY, answerWords, countOffer, countsAsSeen, hasAnswered, markAnswered, offersSeen, shouldOffer, type OfferState } from './answer-prompt.ts';

const memory = (): InviteStorage & { items: Map<string, string> } => {
  const items = new Map<string, string>();
  return { items, getItem: (k) => items.get(k) ?? null, setItem: (k, v) => { items.set(k, v); } };
};
const maya: Margin = { id: 'packet:abc:margin-0001', episodeId: 'ep', atSeconds: 60, createdAt: '2026-12-01T00:00:00Z', text: 'Listen to this', author: 'Maya' };
const state = (over: Partial<OfferState> = {}): OfferState => ({
  margin: maya, how: 'finished', episodeId: 'ep', quiet: false, composing: false, anotherPlaying: false, hidden: false, ...over,
});

test('#5802: the first and second Margins heard are offered; the third is not', () => {
  const s = memory();
  assert.equal(shouldOffer(state(), s), true);
  countOffer(s);
  assert.equal(shouldOffer(state(), s), true);
  countOffer(s);
  assert.equal(offersSeen(s), 2);
  assert.equal(shouldOffer(state(), s), false);
});

test('#5802: never after an answer, even with offers left', () => {
  const s = memory();
  markAnswered(s);
  assert.equal(hasAnswered(s), true);
  assert.equal(s.items.has(ANSWERED_KEY), true);
  assert.equal(shouldOffer(state(), s), false);
});

test('#5802: only a Margin heard to its end: skipped, stopped and failed ones are not offered', () => {
  for (const how of ['skipped', 'stopped', 'error'] as const) assert.equal(shouldOffer(state({ how }), memory()), false, how);
});

test('#5802: the listener’s own Margin and an introduction link’s are not offered', () => {
  const { author: _author, ...own } = maya;
  assert.equal(shouldOffer(state({ margin: own }), memory()), false);
  assert.equal(shouldOffer(state({ margin: { ...maya, fromIntro: true } }), memory()), false);
});

test('#5802: another item’s Margin, a quiet listen, an open composer, a Margin already sounding or a hidden page: no offer', () => {
  assert.equal(shouldOffer(state({ episodeId: 'other' }), memory()), false);
  assert.equal(shouldOffer(state({ episodeId: undefined }), memory()), false);
  assert.equal(shouldOffer(state({ quiet: true }), memory()), false);
  assert.equal(shouldOffer(state({ composing: true }), memory()), false);
  assert.equal(shouldOffer(state({ anotherPlaying: true }), memory()), false);
  assert.equal(shouldOffer(state({ hidden: true }), memory()), false);
});

test('#5802: a row cut before 3 s on screen does not count; one seen for 3 s does', () => {
  assert.equal(countsAsSeen(2999), false);
  assert.equal(countsAsSeen(3000), true);
});

test('#5802: junk or blocked storage counts as no offers seen and never answered, and nothing throws', () => {
  const s = memory();
  s.setItem(ANSWER_OFFERS_KEY, 'lots');
  assert.equal(offersSeen(s), 0);
  const throwing: InviteStorage = { getItem: () => { throw new Error('blocked'); }, setItem: () => { throw new Error('blocked'); } };
  assert.equal(shouldOffer(state(), throwing), true);
  assert.doesNotThrow(() => countOffer(throwing));
  assert.doesNotThrow(() => markAnswered(throwing));
  assert.equal(shouldOffer(state(), undefined), true);
});

test('#5802: the words say Answer, Answering and Send to the sender, by name or as "your friend"', () => {
  const w = answerWords('Maya');
  assert.equal(w.title, 'Answer Maya');
  assert.equal(w.panelTitle, 'Answering Maya');
  assert.equal(w.send, 'Send to Maya');
  assert.equal(w.speakLabel, 'Answer Maya out loud');
  assert.equal(w.typeLabel, 'Type an answer to Maya');
  assert.equal(w.announce, 'Maya’s Margin ended. Answer Maya: speak or type.');
  assert.equal(answerWords('your friend').announce, 'Your friend’s Margin ended. Answer your friend: speak or type.');
});
