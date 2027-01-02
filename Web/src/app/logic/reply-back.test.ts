import assert from 'node:assert/strict';
import { test } from 'node:test';

import { episode } from '../../packet/fixtures.ts';
import { packetMarginId, readPacket } from '../../packet/read.ts';
import { TOO_MANY_MARGINS, writePacket } from '../../packet/write.ts';
import type { Margin } from '../../shared/model.ts';
import { cueFor } from './arrival.ts';
import {
  allPicked, candidateLabel, currentPicks, friendNames, nothingPickedReason, pickAll, pickedFromList, pickedMargins, preselected, replyBackOffer, nowCard,
  deliveryLine, savedFileNextStep, savedMarginCard, shareCaption, INTRO_SHARE_TITLE, selectAllLabel, selectAllTap, starredPicks, starredShareList, tooManyReason, whyNotShared,
} from './reply-back.ts';
import { senderNameHint, sendRefusedNextStep } from './share-send.ts';
import { shownStar, starTapWrites, withStar } from './star.ts';

const D1 = 'a'.repeat(64);
const D2 = 'b'.repeat(64);
const ep = 'ep';

const friend = (n: number, digest = D1, author = 'Ana', at = '2026-11-01T10:00:00Z', heard = false): Margin =>
  ({ id: packetMarginId(digest, `m${n}`), episodeId: ep, atSeconds: n * 10, createdAt: at, text: `friend ${n}`, author, ...(heard && { heard: true as const }) });
/** A friend's Margin already heard: "That was X's last Margin" needs every one heard (#5857). */
const heardFriend = (n: number): Margin => friend(n, D1, 'Ana', '2026-11-01T10:00:00Z', true);
const own = (id: string, at: string, extra: Partial<Margin> = {}): Margin =>
  ({ id, episodeId: ep, atSeconds: 5, createdAt: at, text: id, ...extra });
const ids = (list: Margin[]): string[] => list.map((m) => m.id);

test('no Margin of the listener since the friend\'s: no offer', () => {
  assert.equal(replyBackOffer([friend(1), friend(2)]), undefined);
  assert.equal(replyBackOffer([]), undefined);
  // Only the listener's own Margins, no friend: nothing to reply to.
  assert.equal(replyBackOffer([own('x', '2026-11-02T10:00:00Z')]), undefined);
  // A Margin made before the friend's first one is not "new".
  assert.equal(replyBackOffer([friend(1), own('old', '2026-10-01T10:00:00Z')]), undefined);
});

test('replies are picked, other new Margins are offered unpicked unless made since the page opened', () => {
  const reply = own('r', '2026-11-02T10:00:00Z', { replyToId: friend(1).id });
  const other = own('o', '2026-11-02T09:00:00Z');
  const offer = replyBackOffer([friend(1), other, reply]);
  assert.ok(offer);
  assert.deepEqual(ids(offer.replies), ['r']);
  assert.deepEqual(ids(offer.others), ['o']);
  assert.deepEqual(ids(offer.candidates), ['o', 'r']);
  assert.deepEqual([...preselected(offer)], ['r']);
  assert.equal(offer.title, 'Share replies with Ana');
});

test('#4107: with a reply in the list only the replies start ticked; with none, the Margins made since the page opened do', () => {
  const opened = Date.parse('2026-11-03T09:00:00Z');
  const reply = own('r', '2026-11-03T09:10:00Z', { replyToId: friend(1).id });
  const independent = own('i', '2026-11-03T09:20:00Z'); // made since the page opened, but not an answer
  const withReply = replyBackOffer([friend(1), reply, independent]);
  assert.ok(withReply);
  assert.deepEqual([...preselected(withReply, opened)], ['r'], 'the app\'s rule: a note that is not a reply is offered unticked');
  assert.deepEqual(ids(pickedMargins(withReply, preselected(withReply, opened))), ['r']);
  const without = replyBackOffer([friend(1), independent]);
  assert.ok(without);
  assert.deepEqual([...preselected(without, opened)], ['i'], 'no reply: the Margin made since the page opened stays ticked (#3784)');
  assert.deepEqual([...preselected(without)], [], 'and with no page time, nothing');
});

test('the friend\'s own Margins are never offered', () => {
  const offer = replyBackOffer([friend(1), friend(2), own('r', '2026-11-02T10:00:00Z', { replyToId: friend(2).id })]);
  assert.ok(offer);
  assert.deepEqual(ids(offer.candidates), ['r']);
  assert.deepEqual(ids(pickedMargins(offer, new Set([friend(1).id, 'r']))), ['r']);
});

test('a reply naming a packet that is not on this episode is only an other-new Margin', () => {
  const offer = replyBackOffer([friend(1), own('r', '2026-11-02T10:00:00Z', { replyToId: packetMarginId(D2, 'zz') })]);
  assert.ok(offer);
  assert.deepEqual(ids(offer.replies), []);
  assert.deepEqual(ids(offer.others), ['r']);
  // With no replies, every friend on the item is named.
  assert.equal(offer.title, 'Share your Margins with Ana');
});

test('the title names whom the replies answer, in reply order', () => {
  const margins = [
    friend(1, D1, 'Ana'), friend(2, D2, 'Ben'),
    own('r1', '2026-11-02T10:00:00Z', { replyToId: friend(2, D2, 'Ben').id }),
    own('r2', '2026-11-02T11:00:00Z', { replyToId: friend(1, D1, 'Ana').id }),
  ];
  assert.equal(replyBackOffer(margins)?.title, 'Share replies with Ben and Ana');
  // No replies: every friend, oldest first.
  assert.equal(replyBackOffer([friend(2, D2, 'Ben', '2026-11-01T11:00:00Z'), friend(1, D1, 'Ana'), own('o', '2026-11-03T10:00:00Z')])?.title, 'Share your Margins with Ana and Ben');
});

test('friendNames follows the app: none, one, two, three and more', () => {
  assert.equal(friendNames([]), 'your friend');
  assert.equal(friendNames(['A']), 'A');
  assert.equal(friendNames(['A', 'B']), 'A and B');
  assert.equal(friendNames(['A', 'B', 'C']), 'A, B and 1 other');
  assert.equal(friendNames(['A', 'B', 'C', 'D']), 'A, B and 2 others');
});

test('a friend with no name is "your friend", not a label', () => {
  const offer = replyBackOffer([friend(1, D1, 'Your friend'), own('o', '2026-11-02T10:00:00Z')]);
  assert.equal(offer?.title, 'Share your Margins with your friend');
  assert.equal(replyBackOffer([friend(1, D1, '  Ana  '), own('o', '2026-11-02T10:00:00Z')])?.title, 'Share your Margins with Ana');
});

test('an empty pick writes nothing', () => {
  const offer = replyBackOffer([friend(1), own('r', '2026-11-02T10:00:00Z', { replyToId: friend(1).id })]);
  assert.ok(offer);
  assert.deepEqual(pickedMargins(offer, new Set()), []);
});

test('the written packet holds only the picked Margins, and reads back as a reply', async () => {
  const mine = [
    own('r', '2026-11-02T10:00:00Z', { replyToId: friend(1).id, atSeconds: 70 }),
    own('o', '2026-11-02T09:00:00Z', { atSeconds: 30 }),
    own('p', '2026-11-02T11:00:00Z', { atSeconds: 90 }),
  ];
  const offer = replyBackOffer([friend(1), ...mine]);
  assert.ok(offer);
  const written = await writePacket(episode, pickedMargins(offer, new Set(['r', 'p'])), {});
  assert.equal(written.included.length, 2);
  const read = await readPacket(written.bytes);
  assert.deepEqual(read.margins.map((m) => m.text).sort(), ['p', 'r']);
  // The reply keeps its link to the friend's Margin, so Builds 32 and 34 import it as before.
  assert.equal(read.margins.find((m) => m.text === 'r')?.replyToId, friend(1).id);
  assert.equal(read.margins.find((m) => m.text === 'p')?.replyToId, undefined);
});

const SAVED = (who: string) => `Your Margin is saved. Share sends it to ${who}. You pick which of your Margins go.`;
const mine = own('mine', '2026-11-02T10:00:00Z');

test('saved card: an item of the listener\'s own gets nothing', () => {
  assert.equal(savedMarginCard([mine], undefined), undefined);
  assert.equal(savedMarginCard([], undefined), undefined);
});

test('saved card: a friend\'s item after a save says Share sends it to the friend, in the owner\'s words (2026-11-06)', () => {
  const margins = [friend(1), mine];
  assert.deepEqual(savedMarginCard(margins, cueFor(margins, 999, 'Ana')), { sentence: SAVED('Ana') });
  assert.deepEqual(savedMarginCard(margins, undefined), { sentence: SAVED('Ana') });
});

test('saved card: an unnamed sender reads "your friend", as the other cards do', () => {
  const margins = [friend(1, D1, 'your friend'), mine];
  assert.deepEqual(savedMarginCard(margins, undefined), { sentence: SAVED('your friend') });
  const blank = [friend(1, D1, '   '), mine];
  assert.deepEqual(savedMarginCard(blank, undefined), { sentence: SAVED('your friend') });
});

test('saved card: it replaces the after-last card; an episode that can\'t play keeps its own (the countdown is nowCard\'s)', () => {
  const margins = [friend(1), friend(9), mine];
  const countdown = cueFor(margins, 15, 'Ana');
  assert.equal(countdown?.kind, 'countdown');
  assert.deepEqual(savedMarginCard(margins, countdown), { sentence: SAVED('Ana') });
  const after = cueFor([heardFriend(1), heardFriend(9), mine], 999, 'Ana');
  assert.equal(after?.kind, 'after-last');
  assert.deepEqual(savedMarginCard(margins, after), { sentence: SAVED('Ana') });
  const failed = cueFor(margins, 15, 'Ana', { failed: true, heardWithoutEpisode: false });
  assert.equal(savedMarginCard(margins, failed), undefined);
});

// #4092: the saved sentence sits on top of the countdown, so Skip does not go missing after the listener's own Margin.
// The friend's Margins are at 10 s and 90 s (see `friend`); the lead-in is the 20 s before a Margin.
test('#4092 now card: after a save the sentence sits above the countdown and its Skip stays', () => {
  const margins = [friend(1), friend(9), mine];
  const rows = [
    { name: 'first Margin 10 s ahead, in its lead-in', time: 0, leadIn: true, skipTo: 9.7 },
    { name: 'next Margin 60 s ahead, outside the lead-in', time: 30, leadIn: false, skipTo: 70 },
  ];
  for (const row of rows) {
    const cue = cueFor(margins, row.time, 'Ana');
    assert.equal(cue?.kind, 'countdown', row.name);
    const card = nowCard(margins, cue, true);
    assert.equal(card.saved, SAVED('Ana'), row.name);
    assert.equal(card.cue, cue, `${row.name}: the countdown and its Skip are kept`);
    assert.equal(card.cue?.kind === 'countdown' && card.cue.leadIn, row.leadIn, row.name);
    assert.equal(card.cue?.kind === 'countdown' && card.cue.skip.to, row.skipTo, row.name);
    assert.deepEqual(nowCard(margins, cue, false), { cue }, `${row.name}: not saved is today's card`);
  }
});

test('#4092 now card: two Skips from the saved card still reach the Margin in two steps (2026-10-31)', () => {
  const margins = [friend(9), mine]; // the friend's Margin at 90 s
  const first = nowCard(margins, cueFor(margins, 0, 'Ana'), true).cue;
  assert.equal(first?.kind, 'countdown');
  if (first?.kind !== 'countdown') return;
  assert.equal(first.skip.to, 70, 'the first Skip lands 20 s before the Margin');
  const second = nowCard(margins, cueFor(margins, first.skip.to, 'Ana'), true).cue;
  assert.equal(second?.kind === 'countdown' && second.leadIn, true);
  assert.ok(second?.kind === 'countdown' && second.skip.to > 89 && second.skip.to <= 90, 'the second lands on the Margin, never past it');
});

test('#4092 now card: after the last Margin the sentence is alone; an episode that can\'t play keeps its card; no cue is the sentence alone', () => {
  const margins = [heardFriend(1), mine];
  const after = cueFor(margins, 999, 'Ana');
  assert.equal(after?.kind, 'after-last');
  assert.deepEqual(nowCard(margins, after, true), { saved: SAVED('Ana') });
  assert.deepEqual(nowCard(margins, after, false), { cue: after });
  const failed = cueFor(margins, 15, 'Ana', { failed: true, heardWithoutEpisode: false });
  assert.deepEqual(nowCard(margins, failed, true), { cue: failed });
  assert.deepEqual(nowCard(margins, undefined, true), { saved: SAVED('Ana') });
  assert.deepEqual(nowCard([mine], undefined, true), { cue: undefined }, 'an item of the listener\'s own gets nothing');
});

test('#3784: a Margin made since the page opened starts ticked, so Send is not greyed out; an older private note does not', () => {
  const opened = Date.parse('2026-11-03T09:00:00Z');
  const old = own('private', '2026-11-01T10:00:00Z'); // after the friend's Margins, before the page opened
  const mine = own('mine', '2026-11-03T09:30:00Z');
  const offer = replyBackOffer([friend(1, D1, 'Ana', '2026-10-30T10:00:00Z'), old, mine]);
  assert.ok(offer);
  assert.deepEqual(ids(offer.replies), []);
  assert.deepEqual([...preselected(offer, opened)], ['mine']);
  assert.deepEqual(ids(pickedMargins(offer, preselected(offer, opened))), ['mine']);
  assert.equal(nothingPickedReason(offer, 1), undefined);
  // With no page time, nothing but replies is ticked (the app's rule), so a private note is never ticked by accident.
  assert.deepEqual([...preselected(offer)], []);
  // The friend's own Margins are never offered, ticked or not.
  assert.ok(!offer.candidates.some((m) => m.author));
});

test('#3784: greyed buttons give a reason, and only when nothing is picked', () => {
  const offer = replyBackOffer([friend(1), own('mine', '2026-11-02T10:00:00Z')]);
  assert.match(nothingPickedReason(offer, 0) ?? '', /Tick at least one Margin/);
  assert.match(nothingPickedReason(undefined, 0) ?? '', /nothing to share/);
  assert.equal(nothingPickedReason(offer, 1), undefined);
  assert.equal(nothingPickedReason(undefined, 3), undefined);
});

test('#3784: after saving the file, the listener is told to send it, naming the friend', () => {
  const ana = replyBackOffer([friend(1), own('mine', '2026-11-02T10:00:00Z')]);
  assert.equal(savedFileNextStep(ana), 'Send this file to Ana in a message.');
  const two = replyBackOffer([friend(1, D1, 'Ana'), friend(2, D2, 'Ben'), own('mine', '2026-11-02T10:00:00Z')]);
  assert.equal(savedFileNextStep(two), 'Send this file to Ana and Ben in a message.');
  // A friend with no name is "your friend", never an empty hole in the sentence.
  const unnamed = replyBackOffer([{ ...friend(1), author: ' ' }, own('mine', '2026-11-02T10:00:00Z')]);
  assert.equal(savedFileNextStep(unnamed), 'Send this file to your friend in a message.');
});

test('#3902: a file holding an answer says how the friend can tell the listener it arrived, and never that silence means failure', () => {
  const answer = (id: string, parent: Margin): Margin => own(id, '2026-11-02T10:00:00Z', { replyToId: parent.id });
  const one = [friend(1), answer('r', friend(1))];
  assert.equal(deliveryLine(one, ['r']), 'Spoken Margins can’t see when Ana opens it. Newer versions of the app give Ana a button to tell you it arrived.');

  // Only the friends the written file answers are named: a friend it doesn't answer gets no button on their phone.
  const two = [friend(1), friend(2, D2, 'Ben'), answer('r', friend(1)), answer('s', friend(2, D2, 'Ben'))];
  assert.equal(deliveryLine(two, ['r']), 'Spoken Margins can’t see when Ana opens it. Newer versions of the app give Ana a button to tell you it arrived.');
  assert.equal(deliveryLine(two, ['r', 's']), 'Spoken Margins can’t see when Ana and Ben open it. Newer versions of the app give them a button to tell you it arrived.');

  const unnamed = [{ ...friend(1), author: ' ' }, answer('r', friend(1))];
  assert.equal(deliveryLine(unnamed, ['r']), 'Spoken Margins can’t see when your friend opens it. Newer versions of the app give your friend a button to tell you it arrived.');
});

test('#3902: no line when the file answers nobody the app would offer the button to', () => {
  const independent = own('o', '2026-11-02T10:00:00Z');
  const reply = own('r', '2026-11-02T10:00:00Z', { replyToId: friend(1).id });
  assert.equal(deliveryLine([friend(1), independent, reply], ['o']), undefined, 'the reply was left unticked');
  assert.equal(deliveryLine([friend(1), independent], ['o']), undefined, 'no reply at all');
  assert.equal(deliveryLine([friend(1), reply], []), undefined, 'nothing written');
  assert.equal(deliveryLine([independent], ['o']), undefined, 'no friend');
  assert.equal(deliveryLine([friend(1), own('x', '2026-11-02T10:00:00Z', { replyToId: packetMarginId(D2, 'zz') })], ['x']), undefined, 'the answered packet is not here');
  assert.equal(deliveryLine([{ ...friend(1), fromIntro: true }, reply], ['r']), undefined, 'an introduction link names no one (#4784)');
  assert.equal(deliveryLine([friend(1), reply], ['r'], true), undefined, 'a creator\'s audience link (#6012)');
});

test('#3784: a voice Margin row never reads "0:00"', () => {
  const clock = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
  const voice = (seconds: number | undefined): Margin => ({
    ...own('v', '2026-11-02T10:00:00Z'),
    text: undefined,
    ...(seconds === undefined ? {} : { voice: { durationSeconds: seconds } as NonNullable<Margin['voice']> }),
  });
  assert.equal(candidateLabel(voice(0), clock), 'Voice Margin');
  assert.equal(candidateLabel(voice(undefined), clock), 'Voice Margin');
  assert.equal(candidateLabel(voice(75), clock), 'Voice Margin, 1:15');
  assert.equal(candidateLabel(own('t', '2026-11-02T10:00:00Z', { text: 'my words' }), clock), 'my words');
});

// #4093: one button ticks every listed Margin, and unticks them when all are ticked. The panel calls `currentPicks` and
// `selectAllTap` itself, so these tests call the same two functions rather than a copy of their merge (#4319).
const ticks = (offer: NonNullable<ReturnType<typeof replyBackOffer>>, changed: Record<string, boolean>): Set<string> =>
  currentPicks(offer.candidates, changed, preselected(offer));
const tapAll = (offer: NonNullable<ReturnType<typeof replyBackOffer>>, changed: Record<string, boolean>): Record<string, boolean> =>
  selectAllTap(offer.candidates, changed, preselected(offer));
const manyOwn = (count: number, replies: number): Margin[] =>
  Array.from({ length: count }, (_, i) => own(`m${i}`, '2026-11-02T10:00:00Z', i < replies ? { replyToId: friend(1).id } : {}));

test('#4093 select all: all, then untick one, then the label reads right, then all again', () => {
  const offer = replyBackOffer([friend(1), ...manyOwn(4, 2)]); // two replies ticked, two older notes unticked
  assert.ok(offer);
  assert.equal(offer.candidates.length, 4);
  let changed: Record<string, boolean> = {};
  assert.equal(allPicked(offer.candidates, ticks(offer, changed)), false);
  assert.equal(selectAllLabel(allPicked(offer.candidates, ticks(offer, changed))), 'Select all', 'older notes are unticked by default');
  // Select all ticks the older notes too, as the listener's own act.
  changed = tapAll(offer, changed);
  assert.deepEqual(ids(pickedMargins(offer, ticks(offer, changed))), ids(offer.candidates));
  assert.equal(selectAllLabel(allPicked(offer.candidates, ticks(offer, changed))), 'Select none');
  // Untick one: the next tap is "Select all" again.
  changed = { ...changed, m3: false };
  assert.equal(selectAllLabel(allPicked(offer.candidates, ticks(offer, changed))), 'Select all');
  assert.equal(pickedMargins(offer, ticks(offer, changed)).length, 3);
  // Select all again ticks the one back; Select none then clears the list.
  changed = tapAll(offer, changed);
  assert.equal(allPicked(offer.candidates, ticks(offer, changed)), true);
  changed = tapAll(offer, changed);
  assert.equal(pickedMargins(offer, ticks(offer, changed)).length, 0);
  assert.equal(whyNotShared(offer, 0), nothingPickedReason(offer, 0));
});

test('#4093 select all: first-run reads "Select none"; taps alternate, and a double tap ends where the label says (burst)', () => {
  const offer = replyBackOffer([friend(1), ...manyOwn(3, 3)]); // three replies, all ticked by default
  assert.ok(offer);
  const start = ticks(offer, {});
  assert.equal(selectAllLabel(allPicked(offer.candidates, start)), 'Select none');
  // All ticked: one tap unticks everything (not "ticks all" again), the second ticks everything.
  const once = tapAll(offer, {});
  assert.equal(ticks(offer, once).size, 0);
  assert.equal(selectAllLabel(allPicked(offer.candidates, ticks(offer, once))), 'Select all');
  const twice = tapAll(offer, once);
  assert.deepEqual([...ticks(offer, twice)].sort(), [...start].sort());
});

test('#4093 select all: from a mix, the first tap ticks all and the second ticks none (burst)', () => {
  const offer = replyBackOffer([friend(1), ...manyOwn(4, 2)]); // two replies ticked, two older notes not
  assert.ok(offer);
  const start = ticks(offer, {});
  assert.equal(start.size, 2);
  const once = tapAll(offer, {});
  assert.equal(ticks(offer, once).size, 4, 'the first tap, from a mix, ticks every row');
  const twice = tapAll(offer, once);
  assert.equal(ticks(offer, twice).size, 0, 'the second tap clears every row, so a double tap from a mix leaves none');
  // A tick the listener made by hand counts as the panel shows it: one row off makes the next tap "all".
  assert.equal(ticks(offer, tapAll(offer, { ...once, m3: false })).size, 4);
});

test('#4093 select all: never ticks the friend\'s Margins, and an empty list is never "all picked"', () => {
  const offer = replyBackOffer([friend(1), friend(2), ...manyOwn(2, 1)]);
  assert.ok(offer);
  const all = pickAll(offer.candidates, true);
  assert.deepEqual(Object.keys(all).sort(), ids(offer.candidates).sort());
  assert.ok(!(friend(1).id in all) && !(friend(2).id in all));
  assert.deepEqual(ids(pickedMargins(offer, new Set(Object.keys(all)))), ids(offer.candidates));
  assert.equal(allPicked([], new Set()), false);
  assert.deepEqual(pickAll([], true), {});
});

test('#4093 more than 50 ticked: the writer\'s sentence is said before the tap; with no list nothing greys', () => {
  const offer = replyBackOffer([friend(1), ...manyOwn(51, 51)]);
  assert.ok(offer);
  assert.equal(offer.candidates.length, 51);
  const sentence = 'Spoken Margins shares up to 50 Margins at a time. Pick fewer, then share again.';
  assert.equal(tooManyReason(51), sentence);
  assert.equal(tooManyReason(50), undefined);
  assert.equal(tooManyReason(0), undefined);
  assert.equal(whyNotShared(offer, 51), sentence, 'select all on 51 candidates');
  assert.equal(whyNotShared(offer, 50), undefined);
  assert.equal(whyNotShared(offer, 0), 'Tick at least one Margin above to send it.', 'nothing ticked keeps its sentence');
  // No offer (nothing to untick): the writer's error toast stays the only notice.
  assert.equal(whyNotShared(undefined, 51), undefined);
  assert.equal(whyNotShared(undefined, 0), 'There is nothing to share yet.');
});

test('#4093 the writer refuses 51 Margins with the very sentence the panel shows', async () => {
  const margins = Array.from({ length: 51 }, (_, i) => ({ id: `w${i}`, episodeId: ep, atSeconds: i, createdAt: '2026-11-02T10:00:00Z', text: `w${i}` }));
  await assert.rejects(writePacket(episode, margins), (error: Error) => {
    assert.equal(error.message, tooManyReason(51));
    return true;
  });
});

// Stars (#4172): the app's rules, on the web's list. Replies decide when there are any; with none, any starred Margin means
// "only the starred ones"; with no offer at all, starring turns Share into a list of the listener's own Margins.
const star = (m: Margin): Margin => withStar(m, true);
const at = (n: number) => `2026-11-02T0${n}:00:00Z`;

test('#4172 first-run: nothing starred, every rule is today\'s', () => {
  const offer = replyBackOffer([friend(1), own('a', at(1)), own('b', at(2))]);
  assert.ok(offer);
  assert.deepEqual([...preselected(offer)], [], 'no page time: nothing ticked');
  assert.deepEqual([...preselected(offer, Date.parse(at(2)))], ['b'], 'the Margin made since the page opened stays ticked (#3784)');
  assert.equal(starredShareList([own('a', at(1)), own('b', at(2))]), undefined, 'no offer and no star: no list, every Margin is written');
});

test('#4172 a reply in the list: the replies decide, and a starred older note stays unticked (the reply-back default)', () => {
  const reply = own('r', at(3), { replyToId: friend(1).id });
  const offer = replyBackOffer([friend(1), star(own('old', at(1))), reply]);
  assert.ok(offer);
  assert.deepEqual(ids(offer.candidates), ['old', 'r']);
  assert.deepEqual([...preselected(offer, Date.parse(at(0)))], ['r']);
});

test('#4172 an offer with no reply: the starred rows start ticked and only those, whatever the page time', () => {
  const offer = replyBackOffer([friend(1), star(own('a', at(1))), own('b', at(2)), star(own('c', at(3))), own('d', at(4))]);
  assert.ok(offer);
  assert.deepEqual([...preselected(offer)].sort(), ['a', 'c']);
  assert.deepEqual([...preselected(offer, Date.parse(at(0)))].sort(), ['a', 'c'], 'made since the page opened, but not starred: unticked');
  assert.deepEqual(ids(pickedMargins(offer, preselected(offer))), ['a', 'c'], 'and only those are written');
});

test('#4172 no offer, a friend\'s episode: the list is the listener\'s own Margins, the starred one ticked, the friend\'s never listed', () => {
  // Made before the friend's first Margin, so the offer is empty.
  const older = (id: string, extra: Partial<Margin> = {}) => own(id, '2026-10-01T10:00:00Z', extra);
  const margins = [friend(1), friend(2), star(older('a')), older('b')];
  assert.equal(replyBackOffer(margins), undefined);
  const list = starredShareList(margins);
  assert.ok(list);
  assert.deepEqual(ids(list), ['a', 'b']);
  assert.deepEqual([...starredPicks(list)], ['a']);
  assert.deepEqual(ids(pickedFromList(list, new Set(['a', friend(1).id]))), ['a'], 'a friend\'s Margin never goes, whatever ids are passed');
});

test('#4172 no offer, the listener\'s own episode: two of four starred, so the list holds four and two start ticked', () => {
  const margins = [own('a', at(1)), star(own('b', at(2))), own('c', at(3)), star(own('d', at(4)))];
  const list = starredShareList(margins);
  assert.ok(list);
  assert.deepEqual(ids(list), ['a', 'b', 'c', 'd']);
  assert.deepEqual([...starredPicks(list)], ['b', 'd']);
});

test('#4172 the list is oldest first by when it was made, not where it sits in the audio', () => {
  const list = starredShareList([own('late', at(5), { atSeconds: 10 }), star(own('early', at(1), { atSeconds: 900 }))]);
  assert.deepEqual(ids(list ?? []), ['early', 'late']);
});

test('#4172 with an offer there is no second list: the offer decides', () => {
  assert.equal(starredShareList([friend(1), star(own('a', at(1)))]), undefined);
});

test('#4172 the greyed-out sentence is the same for a starred list as for a reply list', () => {
  const list = starredShareList([star(own('a', at(1))), own('b', at(2))]);
  assert.ok(list);
  assert.equal(whyNotShared(list, 0), 'Tick at least one Margin above to send it.');
  assert.equal(whyNotShared(list, 1), undefined);
  assert.equal(whyNotShared(undefined, 0), 'There is nothing to share yet.');
});

test('#4172 burst: a double tap on a star writes on then off, and the second tap follows the first, not the stored copy', () => {
  // The button flips at once and is held until the store agrees, so the second tap sees the first tap's flip.
  let pending: boolean | undefined;
  const writes: boolean[] = [];
  for (let tap = 0; tap < 2; tap += 1) {
    const next = starTapWrites(pending, false); // the stored Margin is still unstarred when both taps land
    writes.push(next);
    pending = next;
  }
  assert.deepEqual(writes, [true, false]);
  assert.equal(shownStar(pending, false), false, 'the button ends where it began');
  assert.deepEqual([starTapWrites(undefined, true), starTapWrites(true, true), starTapWrites(false, true)], [false, false, true]);
});

test('#4172 long-source: more than 50 starred all start ticked, and the limit sentence greys Send', () => {
  const many = Array.from({ length: 51 }, (_, i) => star(own(`m${i}`, `2026-11-02T10:${String(i).padStart(2, '0')}:00Z`, { atSeconds: i })));
  const list = starredShareList(many);
  assert.ok(list);
  assert.equal(starredPicks(list).size, 51);
  assert.equal(whyNotShared(list, starredPicks(list).size), TOO_MANY_MARGINS);
});

test('#4172 star two of four, share, and only those two are written: unstarred and a friend\'s are not', async () => {
  const margins = [friend(1), friend(2), own('a', '2026-10-01T01:00:00Z', { atSeconds: 5 }), star(own('b', '2026-10-01T02:00:00Z', { atSeconds: 6 })),
    own('c', '2026-10-01T03:00:00Z', { atSeconds: 7 }), star(own('d', '2026-10-01T04:00:00Z', { atSeconds: 8 }))];
  const list = starredShareList(margins);
  assert.ok(list);
  const written = await writePacket(episode, pickedFromList(list, starredPicks(list)), {});
  assert.deepEqual(written.included.length, 2);
  const read = await readPacket(written.bytes);
  assert.deepEqual(read.margins.map((m) => m.text).sort(), ['b', 'd']);
});

test('the title says Share and follows what the list holds (#3906)', () => {
  const reply = (id: string, to: Margin) => own(id, '2026-11-02T10:00:00Z', { replyToId: to.id });
  const ana = friend(1, D1, 'Ana'), ben = friend(2, D2, 'Ben');
  const other = own('o', '2026-11-03T10:00:00Z');
  const rows: [string, Margin[], string][] = [
    ['a linked reply', [ana, reply('r', ana)], 'Share replies with Ana'],
    ['a reply and another new Margin', [ana, reply('r', ana), other], 'Share replies with Ana'],
    ['only Margins that are not replies', [ana, other], 'Share your Margins with Ana'],
    ['replies to two friends', [ana, ben, reply('r1', ben), reply('r2', ana)], 'Share replies with Ben and Ana'],
    ['no reply, two friends', [ana, ben, other], 'Share your Margins with Ana and Ben'],
    ['a reply to a friend with no name', [friend(1, D1, 'Your friend'), reply('r', friend(1, D1, 'Your friend'))], 'Share replies with your friend'],
    ['no reply, a friend with no name', [friend(1, D1, 'Your friend'), other], 'Share your Margins with your friend'],
  ];
  for (const [label, margins, expected] of rows) assert.equal(replyBackOffer(margins)?.title, expected, label);
});

// #4784 slice 1: a friend's Margin from an introduction link is never named; every word on it stands without the sender.
const intro = (m: Margin): Margin => ({ ...m, fromIntro: true });
const everyIntroWord = (offer: NonNullable<ReturnType<typeof replyBackOffer>>, margins: Margin[]): string[] => [
  offer.title, shareCaption(offer), senderNameHint(offer.friendLabels, offer.intro), savedFileNextStep(offer) ?? '',
  savedMarginCard(margins, undefined)?.sentence ?? '',
  // Slice 2: the line when the browser refuses its share sheet names no one either.
  sendRefusedNextStep(offer),
];

test('#4784 an introduction link names no sender in any word the Share section shows', () => {
  const reply = (to: Margin) => own('r', '2026-11-02T10:00:00Z', { replyToId: to.id });
  const ana = intro(friend(1, D1, 'Ana'));
  const rows: [string, Margin[]][] = [
    ['a plain new Margin on an intro link', [ana, own('o', '2026-11-03T10:00:00Z')]],
    ['a reply on an intro link', [ana, reply(ana)]],
    ['a reply and a new Margin on an intro link', [ana, reply(ana), own('o', '2026-11-03T10:00:00Z')]],
  ];
  for (const [label, margins] of rows) {
    const offer = replyBackOffer(margins);
    assert.ok(offer, label);
    assert.equal(offer.intro, true, label);
    assert.equal(offer.title, INTRO_SHARE_TITLE, label);
    assert.deepEqual(offer.friendLabels, [], label);
    for (const words of everyIntroWord(offer, margins)) assert.ok(!words.includes('Ana'), `${label}: ${words}`);
    assert.equal(savedFileNextStep(offer), undefined, label);
  }
});

test('#4784 the intro words, branch by branch', () => {
  const margins = [intro(friend(1, D1, 'Ana')), own('o', '2026-11-03T10:00:00Z')];
  const offer = replyBackOffer(margins);
  assert.ok(offer);
  assert.equal(offer.title, 'Share your Margins');
  assert.equal(shareCaption(offer), 'Your Margins stay in this browser. Share them as a file with anyone you like. They open it in Spoken Margins and hear each one at its moment.');
  assert.equal(senderNameHint([], true), 'So whoever you share with knows who these are from. Kept in this browser.');
  assert.equal(savedMarginCard(margins, undefined)?.sentence, 'Your Margin is saved in this browser. It stays here unless you share it.');
  assert.equal(savedMarginCard(margins, { kind: 'unplayable' } as never), undefined, 'an unplayable episode still shows no saved card');
  // Slice 2: no "your friend" either when the browser refuses its share sheet.
  assert.equal(sendRefusedNextStep(offer), 'This browser wouldn’t open its share sheet. Tap Save as a file, then send the file in a message.');
  // Not an intro link: today's words, unchanged.
  const plain = replyBackOffer([friend(1, D1, 'Ana'), own('o', '2026-11-03T10:00:00Z')]);
  assert.ok(plain);
  assert.equal(plain.intro, false);
  assert.equal(shareCaption(plain), 'Share them as a file. Your friend opens it in Spoken Margins and hears each one at its moment.');
  assert.equal(shareCaption(undefined), shareCaption(plain));
  assert.equal(senderNameHint(['Ana']), 'So Ana knows who these are from. Kept in this browser.');
  assert.equal(senderNameHint(['Ana'], false), senderNameHint(['Ana']));
  assert.equal(sendRefusedNextStep(plain), 'This browser wouldn’t open its share sheet. Tap Save as a file, then send the file to Ana in a message.');
});

test('#4784 an introduction layer and a real friend on one episode: the words name only the real friend', () => {
  const ana = intro(friend(1, D1, 'Ana')), ben = friend(2, D2, 'Ben');
  const other = own('o', '2026-11-03T10:00:00Z');
  const rows: [string, Margin[], string][] = [
    ['new Margin', [ana, ben, other], 'Share your Margins with Ben'],
    ['a reply to the real friend', [ana, ben, own('r', '2026-11-02T10:00:00Z', { replyToId: ben.id })], 'Share replies with Ben'],
    ['a reply to the introduction only', [ana, ben, own('r', '2026-11-02T10:00:00Z', { replyToId: ana.id })], 'Share your Margins with Ben'],
    ['replies to both', [ana, ben, own('r1', '2026-11-02T10:00:00Z', { replyToId: ana.id }), own('r2', '2026-11-02T11:00:00Z', { replyToId: ben.id })], 'Share replies with Ben'],
  ];
  for (const [label, margins, expected] of rows) {
    const offer = replyBackOffer(margins);
    assert.equal(offer?.title, expected, label);
    assert.equal(offer?.intro, false, label);
    assert.ok(!offer?.title.includes('Ana'), label);
  }
});

test('#4784 a real friend only: nothing changes (intro false, titles as before)', () => {
  const ana = friend(1, D1, 'Ana');
  const offer = replyBackOffer([ana, own('r', '2026-11-02T10:00:00Z', { replyToId: ana.id })]);
  assert.equal(offer?.intro, false);
  assert.equal(offer?.title, 'Share replies with Ana');
});

test('#4675: when the link carried a reply part, the saved card names "Send to <sender>"; an intro link keeps its own words', () => {
  const margins = [friend(1), mine];
  assert.deepEqual(savedMarginCard(margins, undefined, { sender: 'Cole' }), {
    sentence: 'Your Margin is saved. Send to Cole sends it back. You pick which of your Margins go.',
  });
  assert.deepEqual(savedMarginCard(margins, undefined, { sender: undefined }), {
    sentence: 'Your Margin is saved. Send to your friend sends it back. You pick which of your Margins go.',
  });
  assert.deepEqual(nowCard(margins, undefined, true, { sender: 'Cole' }).saved, 'Your Margin is saved. Send to Cole sends it back. You pick which of your Margins go.');
  // Without a reply part, today's words, byte for byte.
  assert.deepEqual(savedMarginCard(margins, undefined), { sentence: SAVED('Ana') });
  const intro = [{ ...friend(1), fromIntro: true }, mine];
  assert.deepEqual(savedMarginCard(intro, undefined, { sender: 'Cole' }), { sentence: 'Your Margin is saved in this browser. It stays here unless you share it.' });
});

test('#6851: once every Margin of yours went back through the link, the saved sentence is gone; one still unsent keeps it', () => {
  const box = { sender: 'Cole' };
  const sent = own('s', '2026-11-02T10:00:00Z', { sentThrough: 'vectorvoice01' });
  const unsent = own('u', '2026-11-02T11:00:00Z');
  const said = 'Your Margin is saved. Send to Cole sends it back. You pick which of your Margins go.';
  assert.equal(savedMarginCard([friend(1), sent], undefined, box), undefined);
  assert.equal(nowCard([friend(1), sent], undefined, true, box).saved, undefined);
  assert.equal(savedMarginCard([friend(1), sent, unsent], undefined, box)?.sentence, said);
  // A link reopened with no reply part after the send: nothing is left to share either.
  assert.equal(savedMarginCard([friend(1), sent], undefined), undefined);
});
