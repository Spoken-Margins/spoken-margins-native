import assert from 'node:assert/strict';
import { test } from 'node:test';

import { APP_INVITE_KEY, APP_OFFER_KEY, APP_OFFER_WORDS, answerLeft, canRunApp, markOfferSeen, offerAfter, type InviteStorage } from './app-invite.ts';
import { GET_APP_LINK } from './arrival.ts';

const memory = (): InviteStorage & { items: Map<string, string> } => {
  const items = new Map<string, string>();
  return { items, getItem: (k) => items.get(k) ?? null, setItem: (k, v) => { items.set(k, v); } };
};
const last = { moment: 'last-margin', inApp: false } as const;
const sent = { moment: 'answer-sent', inApp: false } as const;

test('#5802: the card reaches a friend who never replied: the sender’s last Margin brings it, and marks it seen', () => {
  const s = memory();
  assert.equal(offerAfter(s, last), true);
  assert.equal(s.items.has(APP_OFFER_KEY), true);
});

test('#5802: a sent answer brings it too, whichever comes first, and only once', () => {
  const s = memory();
  assert.equal(offerAfter(s, sent), true);
  assert.equal(offerAfter(s, last), false);
  const t = memory();
  assert.equal(offerAfter(t, last), true);
  assert.equal(offerAfter(t, sent), false);
});

test('#5802: a friend who saw #4671’s after-reply card still sees the new card once (new key)', () => {
  const s = memory();
  s.setItem(APP_INVITE_KEY, '1');
  assert.equal(offerAfter(s, last), true);
});

test('#5802: once seen or dismissed it does not come back', () => {
  const s = memory();
  markOfferSeen(s);
  assert.equal(offerAfter(s, last), false);
});

test('#5802: inside the Android app it never shows', () => {
  assert.equal(offerAfter(memory(), { ...last, inApp: true }), false);
});

test('#5802: with storage blocked (no storage, or one that throws) it still shows, and nothing throws', () => {
  assert.equal(offerAfter(undefined, last), true);
  const throwing: InviteStorage = { getItem: () => { throw new Error('blocked'); }, setItem: () => { throw new Error('blocked'); } };
  assert.equal(offerAfter(throwing, last), true);
  assert.doesNotThrow(() => markOfferSeen(throwing));
});

test('#4671, #4675: a reply shared, saved or sent through the box is an answer that left; a cancel, a refusal or one’s own Margins are not', () => {
  for (const outcome of ['shared', 'saved', 'sent'] as const) assert.equal(answerLeft(true, outcome), true, outcome);
  for (const outcome of ['cancelled', 'refused'] as const) assert.equal(answerLeft(true, outcome), false, outcome);
  assert.equal(answerLeft(false, 'shared'), false);
});

test('#5802: Get the app only where the app runs: iPhone or iPad on iOS 26+, or a desktop; not Android or an older iPhone', () => {
  const iphone26 = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1';
  const iphone18 = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1';
  const ipad26 = 'Mozilla/5.0 (iPad; CPU OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1';
  const chromeIos = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/143.0 Mobile/15E148 Safari/604.1';
  const android = 'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0 Mobile Safari/537.36';
  const mac = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';
  const windows = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0 Safari/537.36';
  assert.equal(canRunApp(iphone26), true);
  assert.equal(canRunApp(ipad26), true);
  assert.equal(canRunApp(chromeIos), true);
  assert.equal(canRunApp(mac), true);
  assert.equal(canRunApp(windows), true);
  assert.equal(canRunApp(iphone18), false);
  assert.equal(canRunApp(android), false);
  assert.equal(canRunApp(''), true);
  // Safari 26 freezes the OS at 18_6 in its user agent; only Version/26 tells the release (#5802 audit). Chrome on iOS
  // shows no Version, so an iPhone on 18 or later counts as able and the join page explains; an older OS number is real.
  const safari26 = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1';
  const ipadSafari26 = 'Mozilla/5.0 (iPad; CPU OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1';
  const chromeFrozen = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/143.0 Mobile/15E148 Safari/604.1';
  const chromeIos17 = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/143.0 Mobile/15E148 Safari/604.1';
  const safari17 = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.7 Mobile/15E148 Safari/604.1';
  assert.equal(canRunApp(safari26), true);
  assert.equal(canRunApp(ipadSafari26), true);
  assert.equal(canRunApp(chromeFrozen), true);
  assert.equal(canRunApp(chromeIos17), false);
  assert.equal(canRunApp(safari17), false);
});

test('#5802: the card’s words name the friend’s result; Get the app goes to the join page', () => {
  assert.equal(APP_OFFER_WORDS.title, 'Leave Margins on your own podcasts and articles');
  assert.equal(APP_OFFER_WORDS.href, GET_APP_LINK.href);
  assert.equal(APP_OFFER_WORDS.tapAgain('Maya'), 'After installing, open Maya’s link again.');
  assert.equal(APP_OFFER_WORDS.tapAgain('your friend'), 'After installing, open your friend’s link again.');
});
