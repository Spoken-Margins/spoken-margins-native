import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Margin } from '../../shared/model.ts';
import { CrossingClock, dueMargins, firesByItself, GoingBack, MAX_PLAYING_STEP_SECONDS, reachableMoment } from './margin-autoplay.ts';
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

// A friend's Margin at or past the end of the listener's copy (the sender's closing Margin at the last second, a copy
// a few seconds shorter for its ads) was never crossed, so it never played: neither by Autoplay nor from a tapped start.
// Each row is one Margin on a copy of `duration` seconds; `reach` is where playback must find it.
const endTable: Array<{ name: string; at: number; duration: number | undefined; reach: number }> = [
  { name: 'anchored before the start', at: -2, duration: 180, reach: 0 },
  { name: 'at 0', at: 0, duration: 180, reach: 0 },
  { name: 'mid-episode', at: 90, duration: 180, reach: 90 },
  { name: 'one second before the end', at: 179, duration: 180, reach: 179 },
  { name: 'in the last second', at: 179.6, duration: 180, reach: 179 },
  { name: 'exactly at the duration', at: 180, duration: 180, reach: 179 },
  { name: 'past the duration', at: 185, duration: 180, reach: 179 },
  { name: 'a shorter copy than the sender’s', at: 3590, duration: 3540, reach: 3539 },
  { name: 'duration unknown (no metadata yet)', at: 185, duration: undefined, reach: 185 },
  { name: 'duration NaN', at: 185, duration: Number.NaN, reach: 185 },
  { name: 'a stream with no end', at: 185, duration: Number.POSITIVE_INFINITY, reach: 185 },
  { name: 'a copy shorter than the room', at: 0.6, duration: 0.5, reach: 0 },
];

for (const row of endTable) {
  test(`a Margin ${row.name} is reached at ${row.reach} s`, () => {
    assert.equal(reachableMoment(row.at, row.duration), row.reach);
    // Played normally over its reachable moment, it is crossed and fires.
    const from = Math.max(0, row.reach - 0.2);
    assert.deepEqual(ids(dueMargins([margin('m', row.at)], from, row.reach + 0.25, firesByItself, row.duration)), ['m']);
  });
}

test('a Margin past the end is reached on the copy’s length as it is now, after a change', () => {
  const clock = new CrossingClock();
  const m = [margin('end', 185)];
  clock.seeking(178.8);
  // The first length said 200 s: 185 is ahead.
  assert.deepEqual(ids(clock.update(m, 179.1, undefined, 200)), []);
  // The length is 180 s after all: the Margin is reached before the end.
  clock.seeking(178.8);
  assert.deepEqual(ids(clock.update(m, 179.1, undefined, 180)), ['end']);
});

test('several Margins at the end all fire, in their order', () => {
  const m = [margin('c', 185), margin('a', 179.5), margin('b', 180)];
  assert.deepEqual(ids(dueMargins(m, 178.9, 179.2, firesByItself, 180)), ['a', 'b', 'c']);
});

test('a seek past a Margin at the end still skips it, like any Margin', () => {
  assert.deepEqual(ids(dueMargins([margin('end', 180)], 170, 179.5, firesByItself, 180)), []);
});

test('going back from the end lets a Margin past the end play again', () => {
  const end = margin('end', 185);
  const back = new GoingBack();
  back.wentBack(180, 165);
  assert.equal(back.replays(end, 180), true);
  back.played(end, 180);
  assert.equal(back.replays(end, 180), false, 'once per going back');
  back.wentBack(180, 170);
  assert.equal(back.replays(end, 180), true);
});
