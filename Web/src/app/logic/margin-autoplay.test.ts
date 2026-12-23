import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Margin } from '../../shared/model.ts';
import { CrossingClock, dueMargins, firesByItself, GoingBack, MAX_PLAYING_STEP_SECONDS, playsAfterOthers, landingWithin, copyLength, isRealEnd, marginClock, AFTER_OTHERS_WORDS } from './margin-autoplay.ts';
import { cueFor } from './arrival.ts';

const margin = (id: string, atSeconds: number, author: string | null = 'Sam'): Margin => ({
  id,
  episodeId: 'e',
  atSeconds,
  createdAt: '2026-10-31T10:00:00Z',
  ...(author !== null && { author }),
});
const ids = (list: Margin[]) => list.map((m) => m.id);

test('a Margin fires when playback crosses its moment, once', () => {
  const m = [margin('a', 42)];
  assert.deepEqual(ids(dueMargins(m, 41.6, 41.9)), []);
  assert.deepEqual(ids(dueMargins(m, 41.9, 42.2)), ['a']);
  assert.deepEqual(ids(dueMargins(m, 42.2, 42.5)), []);
});

test('starting to play exactly on a Margin plays it', () => {
  assert.deepEqual(ids(dueMargins([margin('a', 42)], 42, 42.25)), ['a']);
});

test('skipping forward past a Margin does not fire it', () => {
  const m = [margin('a', 42)];
  assert.deepEqual(ids(dueMargins(m, 30, 45)), []);
  assert.deepEqual(ids(dueMargins(m, 41, 41 + MAX_PLAYING_STEP_SECONDS + 0.1)), []);
});

test('no previous time fires nothing', () => {
  assert.deepEqual(dueMargins([margin('a', 42)], undefined, 42.1), []);
});

test('a backward step fires nothing, and playing over the Margin again fires it again', () => {
  const m = [margin('a', 42)];
  assert.deepEqual(dueMargins(m, 60, 40), []);
  assert.deepEqual(ids(dueMargins(m, 41.9, 42.1)), ['a']);
});

test('a step that crosses two Margins gives them in order', () => {
  const m = [margin('b', 42.8), margin('a', 42.1), margin('far', 90)];
  assert.deepEqual(ids(dueMargins(m, 42, 43)), ['a', 'b']);
});

test('the listener’s own Margins never fire by themselves', () => {
  const m = [margin('mine', 42, null), margin('blank', 42, '')];
  assert.equal(firesByItself(m[0]), false);
  assert.deepEqual(dueMargins(m, 41.9, 42.2), []);
});

test('a seek that lands on a Margin plays it, even when the first update after the seek is already past it (#3254)', () => {
  const m = [margin('a', 42)];
  const clock = new CrossingClock();
  clock.seeking(42);
  // A slow machine: the clock ran on before the first update, and 'playing' arrives after it.
  assert.deepEqual(ids(clock.update(m, 42.4)), ['a']);
  const late = new CrossingClock();
  late.seeking(42);
  late.playing(42.3);
  assert.deepEqual(ids(late.update(m, 42.5)), ['a']);
});

test('the clock fires nothing for a new episode until it has played, then counts from where it started', () => {
  const m = [margin('a', 0.1)];
  const clock = new CrossingClock();
  clock.seeking(30);
  clock.reset();
  assert.deepEqual(clock.update(m, 0.2), []);
  const fresh = new CrossingClock();
  fresh.playing(0);
  assert.deepEqual(ids(fresh.update(m, 0.25)), ['a']);
});

test('a seek forward past a Margin, then playing on, does not fire it; a seek back before it does', () => {
  const m = [margin('a', 42)];
  const clock = new CrossingClock();
  clock.playing(30);
  clock.seeking(50);
  assert.deepEqual(clock.update(m, 50.25), []);
  clock.seeking(41);
  assert.deepEqual(ids(clock.update(m, 42.1)), ['a']);
});

// #4472: the countdown's Skip, then playback, as the player feeds the clock: the seek's landing, then a time update
// every quarter second. Every row's Margin fires once, at its moment. The crossing logic was not why a Margin waited
// after "Skip to just before" (the browser refused the clip, player.tsx), and these rows keep it that way.
test('after either Skip, playback reaching the next friend Margin fires it once, for every kind and spacing (#4472)', () => {
  const voice = { blob: new Blob([]), mimeType: 'audio/mp4', durationSeconds: 3 };
  const spoken = (id: string, at: number, extra: Partial<Margin> = {}): Margin => ({ ...margin(id, at), voice, ...extra });
  const written = (id: string, at: number, extra: Partial<Margin> = {}): Margin => ({ ...margin(id, at), text: `Words ${id}.`, ...extra });
  const rows: Array<{ name: string; margins: Margin[]; from: number; skip: RegExp }> = [
    { name: 'spoken, far ahead', margins: [spoken('t', 300)], from: 100, skip: /^Skip to just before/ },
    { name: 'written, read aloud', margins: [written('t', 300)], from: 100, skip: /^Skip to just before/ },
    { name: 'spoken with placeholder words', margins: [spoken('t', 300, { text: 'Voice Margin at 5:00 in Episode, 31 Oct 2026' })], from: 100, skip: /^Skip to just before/ },
    { name: 'landing exactly 20 s before', margins: [spoken('t', 300)], from: 278.9, skip: /^Skip to just before/ },
    { name: 'inside the lead-in', margins: [spoken('t', 300)], from: 285, skip: /^Skip to Sam now/ },
    { name: 'the first of several', margins: [spoken('t', 60), spoken('b', 200), spoken('c', 400)], from: 0, skip: /^Skip to just before/ },
    { name: 'the last of several', margins: [spoken('a', 60), spoken('b', 200), spoken('t', 400)], from: 250, skip: /^Skip to just before/ },
    { name: 'one second after another', margins: [spoken('a', 299), spoken('t', 300)], from: 100, skip: /^Skip to just before/ },
    { name: 'past a silent written one', margins: [written('s', 290, { readAloud: false }), spoken('t', 300)], from: 100, skip: /^Skip to just before/ },
    { name: 'at a fraction of a second', margins: [spoken('t', 300.987)], from: 100, skip: /^Skip to just before/ },
  ];
  for (const row of rows) {
    const cue = cueFor(row.margins, row.from, 'Sam');
    assert.equal(cue?.kind, 'countdown', row.name);
    if (cue?.kind !== 'countdown') continue;
    assert.match(cue.skip.label, row.skip, row.name);
    const clock = new CrossingClock();
    clock.playing(row.from);
    clock.seeking(cue.skip.to);
    const target = row.margins.find((m) => m.id === 't')!;
    const fired: string[] = [];
    for (let now = cue.skip.to; now < target.atSeconds + 2; now += 0.25) fired.push(...ids(clock.update(row.margins, now)));
    assert.equal(fired.filter((id) => id === 't').length, 1, row.name);
  }
});

test('a Margin made at the playhead while paused does not fire when playback resumes (audit 3 on #4505)', () => {
  const clock = new CrossingClock();
  const everything = () => true;
  const before = [margin('old', 300)];
  clock.playing(10);
  assert.deepEqual(ids(clock.update(before, 10.25, everything)), []);
  // Record pauses at 10.25 and saves the listener's own Margin there; then playback resumes.
  const after = [...before, margin('recorded', 10.25, null)];
  clock.playing(10.25);
  assert.deepEqual(ids(clock.update(after, 10.5, everything)), []);
  // Rewinding over it later is the listener asking to hear it again: it fires.
  clock.seeking(10);
  assert.deepEqual(ids(clock.update(after, 10.3, everything)), ['recorded']);
});

test('a friend’s Margin that appears mid-play still fires on its moment', () => {
  const clock = new CrossingClock();
  clock.playing(10);
  assert.deepEqual(ids(clock.update([], 10.25, () => true)), []);
  assert.deepEqual(ids(clock.update([margin('placed', 10.3)], 10.5, () => true)), ['placed']);
});

test('going back over a friend’s Margin lets it play again, once per going back (#5688)', () => {
  const friend = margin('f', 30);
  const later = margin('g', 125);
  const own = margin('o', 40, null);
  const back = new GoingBack();
  // Played straight through: nothing was gone back over.
  assert.equal(back.replays(friend), false);
  // The 15-second back, the scrubber, Play after the end: from 52 back to 27.
  back.wentBack(52, 27);
  assert.equal(back.replays(friend), true);
  assert.equal(back.replays(later), false, 'a Margin past where playback had been is not gone back over');
  assert.equal(back.replays(own), false, 'the listener’s own Margins still wait for a tap');
  back.played(friend);
  assert.equal(back.replays(friend), false, 'it played again once');
  // Going back again lets it play again.
  back.wentBack(60, 10);
  assert.equal(back.replays(friend), true);
  // A new episode starts with nothing gone back over.
  back.clear();
  assert.equal(back.replays(friend), false);
});

test('only a move to an earlier place is going back', () => {
  const friend = margin('f', 30);
  const back = new GoingBack();
  back.wentBack(10, 50);
  back.wentBack(undefined, 0);
  back.wentBack(Number.NaN, 0);
  back.wentBack(30, 30);
  assert.equal(back.replays(friend), false);
  // A finished episode opened again starts at 0: from its saved place, everything before it.
  back.wentBack(178, 0);
  assert.equal(back.replays(friend), true);
});

test('a seek that lands exactly on a friend’s Margin goes back over it, a little short or not (#5714)', () => {
  const friend = margin('f', 30);
  // A timeline tick or a Margin tapped in the list moves to the Margin's own moment: the listener asked to hear it.
  for (const landing of [30, 29.7, 29]) {
    const back = new GoingBack();
    back.wentBack(45, landing);
    assert.equal(back.replays(friend), true, `landing at ${landing}`);
  }
  // Landing past it is not going back over it.
  const back = new GoingBack();
  back.wentBack(45, 30.2);
  assert.equal(back.replays(friend), false);
});

test('Reply on a heard friend’s Margin at 0:00, then Play, does not sound it again (#5714)', () => {
  // Reply pauses where the listener is and moves nowhere (#5802), so nothing was gone back over: Play gives a tone.
  const atStart = margin('s', 0);
  const back = new GoingBack();
  back.wentBack(180, 0);
  assert.equal(back.replays(atStart), true, 'a new listen from 0:00 replays it once');
  back.played(atStart);
  // Heard; the listener is at 0:06 when they tap Reply, answers, and plays on: no move, so no replay.
  assert.equal(back.replays(atStart), false);
  // Played on forward from where Reply paused: still not gone back over.
  back.wentBack(6, 6.4);
  assert.equal(back.replays(atStart), false);
});

test('a replayed friend’s Margin plays again only after a going back that covers it', () => {
  const friend = margin('f', 30);
  const back = new GoingBack();
  back.wentBack(52, 27);
  back.played(friend);
  back.wentBack(80, 40);
  assert.equal(back.replays(friend), false, 'going back to after it leaves it heard');
  back.wentBack(80, 30);
  assert.equal(back.replays(friend), true, 'landing on it goes back over it');
});

test('a start from 0:00 counts a friend’s Margin at 0:00 too', () => {
  const atStart = margin('s', 0);
  const back = new GoingBack();
  back.wentBack(180, 0);
  assert.equal(back.replays(atStart), true);
});

test('the clock says where playback last was', () => {
  const clock = new CrossingClock();
  assert.equal(clock.position, undefined);
  clock.playing(4);
  assert.equal(clock.position, 4);
  clock.update([], 5.2);
  assert.equal(clock.position, 5.2);
  clock.seeking(1);
  assert.equal(clock.position, 1);
});

// A friend's Margin at or past the end of the listener's copy never played (#6556). The rule now is the app's
// (SharedMarginPrompts.plan): a friend's Margin before 0, with no usable time, or past the end of a copy whose length is
// known plays after the others when the episode really ends; every other Margin keeps its own moment, and the end
// crosses what is left up to and including it. Each row is one Margin on a copy `duration` seconds long.
const endTable: Array<{ name: string; at: number; duration: number | undefined; after: boolean; own?: boolean }> = [
  { name: 'before the start', at: -2, duration: 180, after: true },
  { name: 'before the start, length unknown', at: -2, duration: undefined, after: true },
  { name: 'with no usable time', at: Number.NaN, duration: 180, after: true },
  { name: 'at 0', at: 0, duration: 180, after: false },
  { name: 'mid-episode', at: 90, duration: 180, after: false },
  { name: 'in the last second', at: 179.6, duration: 180, after: false },
  { name: 'exactly at the end', at: 180, duration: 180, after: false },
  { name: 'past the end', at: 185, duration: 180, after: true },
  { name: 'past the end of a copy shorter than the sender’s', at: 3590, duration: 3540, after: true },
  { name: 'past the end, length unknown', at: 185, duration: undefined, after: false },
  { name: 'past the end, length NaN', at: 185, duration: Number.NaN, after: false },
  { name: 'on an endless stream', at: 185, duration: Number.POSITIVE_INFINITY, after: false },
  // The app applies the rule to a friend's Margins only; the listener's own never play after the others.
  { name: 'of your own, past the end', at: 185, duration: 180, after: false, own: true },
  { name: 'of your own, before the start', at: -2, duration: 180, after: false, own: true },
];

for (const row of endTable) {
  test(`a Margin ${row.name} ${row.after ? 'plays after the others' : 'keeps its moment'}`, () => {
    const m = margin('m', row.at, row.own ? null : 'Sam');
    assert.equal(playsAfterOthers(m, copyLength(row.duration)), row.after);
    assert.equal(marginClock(m, copyLength(row.duration)) === AFTER_OTHERS_WORDS, row.after);
  });
}

test('the copy’s length never reads shorter than where playback has got', () => {
  assert.equal(copyLength(170, 175), 175);
  assert.equal(copyLength(180, 175), 180);
  assert.equal(copyLength(undefined, 175), undefined);
  assert.equal(copyLength(Number.NaN), undefined);
  assert.equal(copyLength(Number.POSITIVE_INFINITY), undefined);
});

test('only the real end plays the Margins after the others', () => {
  // Played to the end of a 180 s copy.
  assert.equal(isRealEnd({ at: 180, longest: 180, wasPlaying: true }), true);
  assert.equal(isRealEnd({ at: 179.2, longest: 180, wasPlaying: true }), true);
  // A download cut off at 20:00 of 60:00 fires `ended` at 20:00.
  assert.equal(isRealEnd({ at: 1200, longest: 3600, wasPlaying: true }), false);
  // A seek onto the end of a finished episode while paused (reopening it).
  assert.equal(isRealEnd({ at: 180, longest: 180, wasPlaying: false }), false);
  // The estimate was corrected downwards, 185 to 180: that is the end.
  assert.equal(isRealEnd({ at: 180, longest: 185, duration: 180, wasPlaying: true }), true);
  // A cut-off download whose reported length drops with it is still not the end.
  assert.equal(isRealEnd({ at: 1200, longest: 3600, duration: 1200, wasPlaying: true }), false);
  // No known length: no end to compare with.
  assert.equal(isRealEnd({ at: 180, longest: undefined, wasPlaying: true }), false);
});

test('after a length corrected downwards, a Margin past the new end plays at the end', () => {
  const clock = new CrossingClock();
  clock.seeking(178);
  clock.playing(178);
  assert.deepEqual(ids(clock.ended([margin('m', 182)], 180, () => true, 180)), ['m']);
});

test('a Margin in the last second plays at its own moment, from a tick that lands on it too', () => {
  // The Timeline tick seeks to the Margin's stored time; the next update crosses it there.
  const clock = new CrossingClock();
  clock.seeking(179.6);
  assert.deepEqual(ids(clock.update([margin('m', 179.6)], 179.85, undefined, 180)), ['m']);
  assert.deepEqual(ids(dueMargins([margin('m', 179.6)], 179.4, 179.7, firesByItself, 180)), ['m']);
});

test('a Margin that plays after the others is never crossed on the way', () => {
  assert.deepEqual(ids(dueMargins([margin('past', 185), margin('before', -2)], 0, 0.25, firesByItself, 180)), []);
  assert.deepEqual(ids(dueMargins([margin('past', 185)], 179.6, 179.9, firesByItself, 180)), []);
});

test('the end crosses what is left up to and including it, then those after the others in the order they were left', () => {
  const clock = new CrossingClock();
  clock.seeking(179.5);
  assert.deepEqual(ids(clock.update([], 179.75, undefined, 180)), []);
  const list = [margin('past2', 190), margin('end', 180), margin('last', 179.9), margin('past1', 185), margin('before', -2), margin('mid', 90)];
  // The app gives every Margin after the others one position (.max), so they keep the order they came in.
  assert.deepEqual(ids(clock.ended(list, 180)), ['last', 'end', 'past2', 'past1', 'before']);
});

test('the end at the time playback stopped, not a length the browser reported', () => {
  const clock = new CrossingClock();
  clock.seeking(179.5);
  assert.deepEqual(ids(clock.ended([margin('end', 179.8), margin('past', 179.95)], 179.8, firesByItself, 179.8)), ['end', 'past']);
});

test('a jump to the end crosses nothing on the way, but those after the others still play', () => {
  const clock = new CrossingClock();
  clock.seeking(150);
  assert.deepEqual(ids(clock.ended([margin('end', 180), margin('past', 185)], 180)), ['past']);
});

test('the listener’s own Margin past the end does not play after the others', () => {
  const clock = new CrossingClock();
  clock.seeking(179.8);
  assert.deepEqual(ids(clock.ended([margin('own', 186, null), margin('friend', 185)], 180, () => true)), ['friend']);
});

test('a length that grows after load never moves a Margin playback already reached (an MP3 estimated short)', () => {
  // The browser first says 170 s; the file is 180 s. Playback reaches the Margin at 175 while the length still says 170.
  const m = [margin('m', 175)];
  assert.deepEqual(ids(dueMargins(m, 174.9, 175.1, firesByItself, 170)), ['m']);
  // Every screen reads the same length: where playback has got counts, so the row says 2:55, not "after the others".
  assert.equal(marginClock(m[0], copyLength(170, 175.1)), '2:55');
  assert.equal(playsAfterOthers(m[0], copyLength(180)), false);
});

// #6556: where a move the page was asked to make lands. Rows: before the start, 0, mid-episode, the last second, exactly
// at the end, past it (less and more than a lead-in), unknown and endless lengths, a copy shorter than a lead-in.
test('a move into the last second or past the end lands a lead-in before the end', () => {
  const rows: Array<[number, number | undefined, number]> = [
    [-5, 180, -5],
    [0, 180, 0],
    [90, 180, 90],
    [178.9, 180, 178.9],
    [179, 180, 160],
    [180, 180, 160],
    [185, 180, 160],
    [600, 180, 160],
    [600, undefined, 600],
    [600, Number.POSITIVE_INFINITY, 600],
    [600, Number.NaN, 600],
    [30, 12, 0],
  ];
  for (const [at, length, lands] of rows) assert.equal(landingWithin(at, length, 20), lands, `${at} on ${length}`);
});
