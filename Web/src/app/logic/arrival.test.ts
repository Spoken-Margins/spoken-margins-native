import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode, Margin, PlaybackPosition } from '../../shared/model.ts';
import type { PacketRead } from '../ports.ts';
import {
  ARRIVAL_WORDS,
  LEAD_IN_SECONDS,
  START_EARLIER_SECONDS,
  arrivalFacts,
  arrivedLengthNote,
  countdownClock,
  countdownSpoken,
  friendMargins,
  cueFor,
  marginsSeconds,
  playableArticleMargins,
  readsAloud,
  senderInitial,
  senderName,
  speakingLine,
  stopsPlayback,
  writtenIntro,
  readingIntro,
  readingNote,
} from './arrival.ts';
import { arrivalResumeAt, playHint } from './arrival-page.ts';

const voice = (seconds: number) => ({ blob: new Blob(['x']), mimeType: 'audio/mp4', durationSeconds: seconds });
const margin = (id: string, atSeconds: number, opts: { spoken?: boolean; author?: string | null; copyLengthSeconds?: number; heard?: true } = {}): Margin => ({
  id,
  episodeId: 'e',
  atSeconds,
  createdAt: '2026-11-02T10:00:00Z',
  text: `words ${id}`,
  ...(opts.spoken && { voice: voice(40) }),
  ...(opts.author !== null && { author: opts.author ?? 'Cole' }),
  ...(opts.copyLengthSeconds !== undefined && { copyLengthSeconds: opts.copyLengthSeconds }),
  ...(opts.heard && { heard: true as const }),
});
/** The same Margins, every one heard on this copy (#5857: "That was X's last Margin" needs them all heard). */
const heardAll = (list: Margin[]): Margin[] => list.map((m) => ({ ...m, heard: true as const }));

test('the sender leads; no name reads "your friend"; the initial is a letter, never the markup of a hostile name', () => {
  assert.equal(senderName('Cole'), 'Cole');
  assert.equal(senderName('  Cole  '), 'Cole');
  assert.equal(senderName(undefined), 'your friend');
  assert.equal(senderName('   '), 'your friend');
  assert.equal(senderInitial('cole'), 'C');
  assert.equal(senderInitial('École'), 'É');
  assert.equal(senderInitial('😀 Cole'), '😀');
  assert.equal(senderInitial(undefined), '•');
  // A label that only stands in for a missing name is no name: the circle must not say "S" beside "your friend" (#4107).
  for (const label of ['Someone', '  SOMEONE ', 'Your friend', 'Unsigned sender', 'Imported collection', '']) assert.equal(senderInitial(label), '•', label);
  // A name is data: it passes through untouched, for React to draw as text.
  assert.equal(senderName('<img src=x onerror=alert(1)>'), '<img src=x onerror=alert(1)>');
});

test('"Margin" is explained in two versions, by whether any is written (2026-11-02 call)', () => {
  const spoken = arrivalFacts('Cole', [margin('a', 760, { spoken: true }), margin('b', 900, { spoken: true })]);
  assert.equal(spoken.explanation, 'A Margin is a voice note Cole left at a moment in this episode.');
  const mixed = arrivalFacts('Cole', [margin('a', 760, { spoken: true }), margin('b', 900)]);
  assert.equal(mixed.explanation, 'A Margin is a note Cole left at a moment in this episode. You’ll hear each one there.');
  assert.equal(arrivalFacts(undefined, [margin('a', 1, { spoken: true })]).explanation, 'A Margin is a voice note your friend left at a moment in this episode.');
});

test('the count line says how many and about how long', () => {
  const three = [margin('a', 1, { spoken: true }), margin('b', 2), margin('c', 3, { spoken: true })];
  // 40 + 8 + 40 = 88 seconds
  assert.equal(arrivalFacts('Cole', three).countLine, '3 Margins · about 1 min');
  assert.equal(arrivalFacts('Cole', [margin('a', 1)]).countLine, '1 Margin · under a minute');
  const long = Array.from({ length: 5 }, (_, i) => margin(`m${i}`, i * 100, { spoken: true }));
  assert.equal(arrivalFacts('Cole', long).countLine, '5 Margins · about 3 min');
});

test('the countdown reads in minutes while far off and in clock seconds in the last minute', () => {
  assert.equal(countdownClock(11 * 60 + 28), '12 min');
  assert.equal(countdownClock(61), '2 min');
  assert.equal(countdownClock(60), '1 min');
  assert.equal(countdownClock(59), '0:59');
  assert.equal(countdownClock(20), '0:20');
  assert.equal(countdownClock(0.2), '0:01');
  assert.equal(countdownClock(-3), '0:00');
  assert.equal(countdownSpoken(11 * 60), '11 minutes');
  assert.equal(countdownSpoken(60), '1 minute');
  assert.equal(countdownSpoken(20), 'less than a minute');
});

test('far from the first Margin, Skip lands 20 seconds before it; inside the lead-in, Skip goes straight to it', () => {
  const m = [margin('a', 760), margin('b', 1500), margin('c', 2400)];
  const far = cueFor(m, 72, 'Cole');
  assert.equal(far?.kind, 'countdown');
  if (far?.kind !== 'countdown') return;
  assert.equal(far.label, 'Cole’s first Margin in');
  assert.equal(far.clock, '12 min');
  assert.equal(far.skip.label, 'Skip to just before Cole');
  assert.equal(far.skip.to, 760 - LEAD_IN_SECONDS);
  assert.equal(far.leadIn, false);

  const near = cueFor(m, 760 - LEAD_IN_SECONDS, 'Cole');
  if (near?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(near.clock, '0:20');
  assert.equal(near.leadIn, true);
  assert.equal(near.skip.label, 'Skip to Cole now');
  // A hair before the moment, so playback crosses it and the Margin fires.
  assert.ok(near.skip.to < 760 && near.skip.to > 759);
});

test('the pair of Skips is reachable from the start: the first lands inside the lead-in, so the second shows', () => {
  const m = [margin('a', 760)];
  const first = cueFor(m, 0, 'Cole');
  if (first?.kind !== 'countdown') return assert.fail('no countdown');
  const second = cueFor(m, first.skip.to, 'Cole');
  if (second?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(second.leadIn, true);
  assert.equal(second.skip.label, 'Skip to Cole now');
});

test('first, next, last, then a pointer at the player’s own Margin buttons', () => {
  const m = heardAll([margin('a', 100), margin('b', 400), margin('c', 800)]);
  const label = (t: number) => {
    const cue = cueFor(m, t, 'Cole');
    return cue?.kind === 'countdown' ? cue.label : cue?.kind;
  };
  assert.equal(label(0), 'Cole’s first Margin in');
  assert.equal(label(150), 'Cole’s next Margin in');
  assert.equal(label(450), 'Cole’s last Margin in');
  assert.equal(label(801), 'after-last');
  assert.equal(label(100.2), 'Cole’s next Margin in', 'the one just crossed is no longer upcoming');
  const only = cueFor([margin('only', 100)], 0, 'Cole');
  assert.equal(only?.kind === 'countdown' ? only.label : '', 'Cole’s Margin in');
});

test('the listener’s own Margins get no countdown; only a friend’s do', () => {
  assert.equal(cueFor([margin('mine', 100, { author: null })], 0, 'Cole'), undefined);
  assert.equal(cueFor([], 0, 'Cole'), undefined);
  const mixed = [margin('mine', 50, { author: null }), margin('theirs', 100)];
  assert.equal(cueFor(mixed, 0, 'Cole')?.kind, 'countdown');
});

test('while a Margin is heard the card names who, which, and how many', () => {
  const m = [margin('a', 100, { spoken: true }), margin('b', 400), margin('c', 800, { spoken: true })];
  assert.deepEqual(speakingLine(m[0], m, 'Cole'), { title: 'Cole is speaking', position: '1 of 3' });
  assert.deepEqual(speakingLine(m[1], m, 'Cole'), { title: 'Cole wrote this', position: '2 of 3' });
  assert.equal(writtenIntro('Cole'), 'Cole wrote:');
  assert.equal(writtenIntro(undefined), 'Your friend wrote:');
  // An import with no sender name stores "Your friend"; it reads the same in the middle of a sentence.
  assert.equal(senderName('Your friend'), 'your friend');
  // #4107: every stand-in for a missing name reads the same, in any case, spacing or accents.
  for (const label of ['Someone', ' someone ', 'SOMEONE', 'Unsigned sender', 'unsigned  sender', 'Imported collection', 'Your  Friend', 'Yoür friend']) {
    assert.equal(senderName(label), 'your friend', label);
  }
  // A Margin whose own author only stands in for a name falls back to the packet's sender, as a blank author does.
  const standIn = cueFor([margin('a', 760, { author: 'Someone' })], 0, 'Cole');
  assert.ok(standIn?.kind === 'countdown' && standIn.label === 'Cole’s Margin in' && standIn.skip.label === 'Skip to just before Cole');
  assert.equal(senderName('Someone Else'), 'Someone Else', 'a name that starts with a stand-in is a name');
  assert.deepEqual(speakingLine({ ...m[1], author: 'Your friend' }, m, undefined), { title: 'Your friend wrote this', position: '2 of 3' });
  const unnamed = cueFor([margin('a', 760, { author: 'Your friend' })], 0, 'Your friend');
  assert.ok(unnamed?.kind === 'countdown' && unnamed.label === 'Your friend’s Margin in' && unnamed.skip.label === 'Skip to just before your friend');
});

test('the listener’s own Margin, played from a start or by Autoplay, is never read or titled as a friend’s (audit 4 on #4505)', () => {
  const written = margin('mine', 400, { author: null });
  const spoken = margin('mine-voice', 500, { author: null, spoken: true });
  const friends = [margin('a', 100, { spoken: true }), written, spoken];
  assert.equal(readingIntro(written), 'You wrote:');
  assert.equal(readingNote(written), 'Your device’s voice is reading your words.');
  assert.deepEqual(speakingLine(written, friends, 'Cole'), { title: 'You wrote this', position: '' });
  assert.deepEqual(speakingLine(spoken, friends, 'Cole'), { title: 'Your Margin is playing', position: '' });
  // A friend's still reads as theirs, a blank sender as "Your friend".
  assert.equal(readingIntro(margin('b', 400)), 'Cole wrote:');
  assert.equal(readingIntro(margin('c', 400, { author: 'Your friend' })), 'Your friend wrote:');
  assert.equal(readingNote(margin('b', 400)), 'Your device’s voice is reading Cole’s words.');
});

test('each failure says what happened and one thing to do, and none names a takedown or a server code', () => {
  for (const [name, words] of Object.entries(ARRIVAL_WORDS)) {
    const text = typeof words === 'function' ? words('Cole') : words;
    assert.doesNotMatch(text, /not_found|expired_or_removed|disabled|HTTP|\b40\d\b|\b50\d\b|taken down|removed/i, name);
  }
  assert.match(ARRIVAL_WORDS.off, /send the Margins as a file/);
  assert.doesNotMatch(ARRIVAL_WORDS.off, /try again/i, 'links switched off will not change in a minute');
});

test('with two friends on one episode, the countdown names whose Margin is next', () => {
  const m = [margin('a', 100, { author: 'Cole' }), margin('b', 400, { author: 'Dee' })];
  const cue = cueFor(m, 150, 'Cole');
  assert.ok(cue?.kind === 'countdown' && cue.label.startsWith('Dee’s') && cue.skip.label === 'Skip to just before Dee');
});

test('a written Margin is read aloud unless the sender asked it not to be; a voice Margin always plays (#3445)', () => {
  const written = margin('w', 10);
  const silent: Margin = { ...margin('s', 20), readAloud: false };
  assert.equal(readsAloud(written), true);
  assert.equal(readsAloud(silent), false);
  // A voice Margin is the sender's own audio; the key never silences it.
  assert.equal(readsAloud({ ...margin('v', 30, { spoken: true }), readAloud: false }), false, 'not read by the browser: it plays its clip');
  assert.equal(readsAloud(margin('v2', 30, { spoken: true })), false);
});

test('a Margin that is not read aloud adds no reading time, and still counts as a Margin (#3445)', () => {
  const read = margin('a', 10);
  const silent: Margin = { ...margin('b', 20), readAloud: false };
  assert.ok(marginsSeconds([read]) > 0);
  assert.equal(marginsSeconds([silent]), 0);
  assert.match(arrivalFacts('Cole', [read, silent]).countLine, /^2 Margins/);
  // The silent Margin is still a friend's Margin: it shows, and it counts in "N of M".
  assert.equal(friendMargins([read, silent]).length, 2);
});

test('the countdown and its Skip pass a Margin that is not read aloud (#3445)', () => {
  const silent: Margin = { ...margin('s', 300), readAloud: false };
  const spoken = margin('v', 600, { spoken: true });
  assert.equal(stopsPlayback(silent), false);
  assert.equal(stopsPlayback(spoken), true);
  assert.equal(stopsPlayback(margin('w', 10)), true);
  // At 0:00 the next stop is the voice Margin at 10:00, not the silent one at 5:00.
  const cue = cueFor([silent, spoken], 0, 'Cole');
  assert.ok(cue && cue.kind === 'countdown');
  assert.equal(cue.skip.to, 600 - LEAD_IN_SECONDS);
  assert.match(cue.label, /^Cole’s Margin in$/, 'one Margin to wait for, so no "first"');
  // Past the voice Margin, only the silent one is behind: nothing is left to count down to.
  assert.equal(cueFor([silent, ...heardAll([spoken])], 700, 'Cole')?.kind, 'after-last', 'the silent one unheard holds nothing back');
  // Only silent Margins: nothing to wait for, no card.
  assert.equal(cueFor([silent], 0, 'Cole'), undefined);
  assert.equal(cueFor([silent], 0, 'Cole', { failed: true, heardWithoutEpisode: false }), undefined);
  // The count in "3 of 3" still includes it.
  assert.equal(speakingLine(silent, [silent, spoken], 'Cole').position, '1 of 2');
});

// #3798: the Arrival's hint and the Library row said two different places for the same episode.
const own: Episode = { id: 'e1', showId: 's', title: 'T', guid: 'g-1', audioUrl: 'https://media.example.com/1.mp3', durationSeconds: 600 };
const packet = (episode: PacketRead['episode']): PacketRead => ({ contentDigest: 'd'.repeat(64), episode, margins: [], textMarginCount: 0, percentMargins: [], pageMargins: [] });
const at = (seconds: number, episodeId = 'e1'): PlaybackPosition => ({ episodeId, seconds, updatedAt: '2026-11-08T10:00:00Z' });

test('Play starts where the Library says Resume at, and the hint says so', () => {
  const read = packet({ title: 'T', guid: 'g-1' });
  assert.equal(arrivalResumeAt(read, [own], [at(4)]), 4);
  assert.equal(playHint('Cole', 4), 'Picks up at 0:04. Cole’s Margins play when the episode reaches them.');
  assert.equal(playHint('Cole', 125), 'Picks up at 2:05. Cole’s Margins play when the episode reaches them.');
});

test('Play starts at the beginning for a new, unmatched, finished or zero-position episode', () => {
  const read = packet({ title: 'T', guid: 'g-1' });
  assert.equal(arrivalResumeAt(read, [own], []), undefined, 'never started');
  assert.equal(arrivalResumeAt(read, [own], [at(0)]), undefined, 'a zero position is not started');
  assert.equal(arrivalResumeAt(read, [own], [at(590)]), undefined, 'within the last 15 seconds counts as finished');
  assert.equal(arrivalResumeAt(read, [own], [at(300, 'other')]), undefined, 'another episode’s place');
  assert.equal(arrivalResumeAt(packet({ title: 'New', guid: 'g-9' }), [own], [at(4)]), undefined, 'not in the Library');
  assert.equal(arrivalResumeAt(packet({ title: 'T', audioUrl: own.audioUrl }), [own], [at(4)]), 4, 'matched by audio address');
  assert.equal(playHint('Cole'), 'Starts at the beginning. Cole’s Margins play when the episode reaches them.');
});

// #4421: article Margins play on the post's voice, which only a Substack post (or an episode with its own audio) has.
test('article Margins are playable for a Substack post and for an episode with audio, and for nothing else', () => {
  const percentMargins = [{ percent: 30, margin: { id: 'm', episodeId: 'e', atSeconds: 0, createdAt: 'T' } }];
  const read = (episode: PacketRead['episode']): PacketRead => ({ ...packet(episode), percentMargins });
  assert.equal(playableArticleMargins(read({ title: 'T', pageUrl: 'https://writer.substack.com/p/a-post' })).length, 1);
  assert.equal(playableArticleMargins(read({ title: 'T', pageUrl: 'https://open.substack.com/pub/writer/p/a-post?r=x' })).length, 1);
  assert.equal(playableArticleMargins(read({ title: 'T', pageUrl: 'https://writer.example.com/p/a-post' })).length, 1, 'a publication on its own domain keeps /p/');
  assert.equal(playableArticleMargins(read({ title: 'T', audioUrl: 'https://media.example.com/1.mp3' })).length, 1);
  assert.equal(playableArticleMargins(read({ title: 'T', pageUrl: 'https://example.com/essays/on-listening' })).length, 0, 'an ordinary article has no voice to look up');
  assert.equal(playableArticleMargins(read({ title: 'T' })).length, 0);
  assert.equal(playableArticleMargins(packet({ title: 'T', pageUrl: 'https://writer.substack.com/p/a-post' })).length, 0, 'no Margins to play');
});

// #4171: the sender's own run-up, and "Start a minute earlier".
const withLeadIn = (m: Margin, seconds: number): Margin => ({ ...m, leadInSeconds: seconds });

test('a Margin with its own run-up: the first Skip lands that far before it, and the lead-in starts there (#4171)', () => {
  const m = [withLeadIn(margin('a', 760), 60)];
  const far = cueFor(m, 100, 'Cole');
  if (far?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(far.skip.label, 'Skip to just before Cole');
  assert.equal(far.skip.to, 700, 'a minute before, not 20 seconds');
  assert.equal(far.leadIn, false);

  const inside = cueFor(m, 700, 'Cole');
  if (inside?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(inside.leadIn, true, '60 seconds out is inside a 60-second run-up');
  assert.equal(inside.skip.label, 'Skip to Cole now');
  assert.equal(inside.leadInLeft, 1);
  assert.ok(Math.abs(cueFor(m, 730, 'Cole')!.kind === 'countdown' ? (cueFor(m, 730, 'Cole') as { leadInLeft: number }).leadInLeft - 0.5 : 9) < 1e-9, 'the bar drains over the run-up');
});

test('a Margin without a run-up of its own keeps the 20 seconds, and a shorter one lands closer (#4171)', () => {
  const plain = cueFor([margin('a', 760)], 100, 'Cole');
  if (plain?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(plain.skip.to, 760 - LEAD_IN_SECONDS);
  const short = cueFor([withLeadIn(margin('a', 760), 5)], 100, 'Cole');
  if (short?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(short.skip.to, 755);
  assert.equal(cueFor([withLeadIn(margin('a', 760), 5)], 700, 'Cole')?.kind === 'countdown' && (cueFor([withLeadIn(margin('a', 760), 5)], 700, 'Cole') as { leadIn: boolean }).leadIn, false, '20 seconds out is outside a 5-second run-up');
});

test('a run-up of 0 never makes the first Skip land on the Margin itself, and its bar does not divide by zero (#4171)', () => {
  const zero = cueFor([withLeadIn(margin('a', 760), 0)], 100, 'Cole');
  if (zero?.kind !== 'countdown') return assert.fail('no countdown');
  assert.ok(zero.skip.to < 760 && zero.skip.to > 759, 'a hair before, so the Margin fires');
  const inside = cueFor([withLeadIn(margin('a', 760), 0)], 759.2, 'Cole');
  if (inside?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(inside.leadIn, true);
  assert.equal(inside.leadInLeft, 0);
  assert.ok(Number.isFinite(inside.leadInLeft));
});

test('the run-up of the next Margin counts, not the first one\u2019s (#4171)', () => {
  const m = [withLeadIn(margin('a', 100), 60), margin('b', 1000)];
  const after = cueFor(m, 200, 'Cole');
  if (after?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(after.skip.to, 1000 - LEAD_IN_SECONDS, 'the second Margin has no length of its own');
});

test('Start a minute earlier is offered inside the lead-in only, and goes a minute back (#4171)', () => {
  const m = [margin('a', 760)];
  const far = cueFor(m, 100, 'Cole');
  if (far?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(far.startEarlier, undefined, 'further out it would not be a longer run-up');
  const inside = cueFor(m, 745, 'Cole');
  if (inside?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(inside.leadIn, true);
  assert.equal(inside.startEarlier?.to, 745 - START_EARLIER_SECONDS);
});

test('Start a minute earlier stops at the start of the episode, and is not offered where it would go nowhere (#4171)', () => {
  const m = [margin('a', 10)];
  const early = cueFor(m, 5, 'Cole');
  if (early?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(early.leadIn, true);
  assert.equal(early.startEarlier?.to, 0, 'a Margin at 0:10 with a minute asked for starts at 0');
  const atStart = cueFor(m, 0.4, 'Cole');
  if (atStart?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(atStart.startEarlier, undefined, 'less than a second to go back is no button');
});

test('Start a minute earlier follows the Margin\u2019s own run-up (#4171)', () => {
  const m = [withLeadIn(margin('a', 760), 120)];
  const inside = cueFor(m, 650, 'Cole');
  if (inside?.kind !== 'countdown') return assert.fail('no countdown');
  assert.equal(inside.leadIn, true, '110 seconds out is inside a 2-minute run-up');
  assert.equal(inside.startEarlier?.to, 590);
});

// The copy-length note on the countdown card (#4614, Design PR 3). #4614's own pair: the sender's copy 1,946.018 s, the
// web copy 1,913 s.
const notEpisodeFailed = { failed: false, heardWithoutEpisode: false };
const countdownNote = (cue: ReturnType<typeof cueFor>): string | undefined => (cue?.kind === 'countdown' ? cue.lengthNote : undefined);

test('a copy 33 seconds shorter than the sender’s gets the note with the sender’s name (#4614)', () => {
  const m = [margin('a', 300, { copyLengthSeconds: 1946.018 })];
  assert.equal(
    countdownNote(cueFor(m, 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 1913 })),
    'Your copy is about 35 seconds shorter than Cole’s, so Margins may be that far off.',
  );
});

test('no note while the player has no length yet, and none for equal or near-equal copies', () => {
  const m = [margin('a', 300, { copyLengthSeconds: 1946.018 })];
  assert.equal(countdownNote(cueFor(m, 0, 'Cole', notEpisodeFailed)), undefined, 'no length yet');
  assert.equal(countdownNote(cueFor(m, 0, 'Cole')), undefined, 'no episode state at all');
  assert.equal(countdownNote(cueFor(m, 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 1946.018 })), undefined, 'equal');
  assert.equal(countdownNote(cueFor(m, 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 1940 })), undefined, 'within 10 seconds');
  assert.equal(countdownNote(cueFor(m, 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: Infinity })), undefined, 'a stream that reports Infinity');
});

test('a Margin with no sender length (imported before the note, or a packet without durationMs) gets no note', () => {
  assert.equal(countdownNote(cueFor([margin('a', 300)], 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 1913 })), undefined);
});

test('two senders on one episode: each countdown carries the note for the Margin that is next', () => {
  const m = [
    margin('a', 100, { author: 'Cole', copyLengthSeconds: 1946.018 }),
    margin('b', 400, { author: 'Dana', copyLengthSeconds: 1800 }),
  ];
  const episode = { ...notEpisodeFailed, measuredLengthSeconds: 1913 };
  assert.equal(countdownNote(cueFor(m, 0, 'Cole', episode)), 'Your copy is about 35 seconds shorter than Cole’s, so Margins may be that far off.');
  assert.equal(countdownNote(cueFor(m, 200, 'Cole', episode)), 'Your copy is about 115 seconds longer than Dana’s, so Margins may be that far off.');
  assert.equal(arrivedLengthNote(m[0], m, 1913), 'Your copy is about 35 seconds shorter than Cole’s, so Margins may be that far off.');
  assert.equal(arrivedLengthNote(m[1], m, 1913), 'Your copy is about 115 seconds longer than Dana’s, so Margins may be that far off.');
});

test('the note under a playing Margin: never for the listener’s own, none without lengths, the card’s own name for a stand-in author', () => {
  const friend = margin('a', 300, { copyLengthSeconds: 1946.018 });
  assert.equal(arrivedLengthNote(margin('mine', 300, { author: null, copyLengthSeconds: 1946.018 }), [friend], 1913), undefined, 'own Margin');
  assert.equal(arrivedLengthNote(friend, [friend], undefined), undefined, 'no length yet');
  assert.equal(arrivedLengthNote(margin('b', 300), [margin('b', 300)], 1913), undefined, 'no sender length');
  const standIn = margin('c', 300, { author: 'Someone', copyLengthSeconds: 1946.018 });
  assert.equal(arrivedLengthNote(standIn, [standIn], 1913), 'Your copy is about 35 seconds shorter than your friend’s, so Margins may be that far off.');
});

test('far apart copies say they may not line up; a longer copy says longer', () => {
  const far = countdownNote(cueFor([margin('a', 300, { copyLengthSeconds: 1800 })], 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 600 }));
  assert.equal(far, 'Your copy is about 20 minutes shorter than Cole’s, so Margins may not line up.');
  const longer = countdownNote(cueFor([margin('a', 300, { copyLengthSeconds: 1946.018 })], 0, 'Cole', { ...notEpisodeFailed, measuredLengthSeconds: 1976.118 }));
  assert.equal(longer, 'Your copy is about 30 seconds longer than Cole’s, so Margins may be that far off.');
});

test('a name that stands in for a missing one reads "your friend’s" in the note', () => {
  const m = [margin('a', 300, { author: 'Someone', copyLengthSeconds: 1946.018 })];
  assert.equal(
    countdownNote(cueFor(m, 0, undefined, { ...notEpisodeFailed, measuredLengthSeconds: 1913 })),
    'Your copy is about 35 seconds shorter than your friend’s, so Margins may be that far off.',
  );
});

test('the after-last and unplayable cards carry no note', () => {
  const m = [margin('a', 300, { copyLengthSeconds: 1946.018, heard: true })];
  const episode = { ...notEpisodeFailed, measuredLengthSeconds: 1913 };
  assert.equal(cueFor(m, 400, 'Cole', episode)?.kind, 'after-last');
  assert.equal('lengthNote' in (cueFor(m, 400, 'Cole', episode) ?? {}), false);
  const failed = cueFor(m, 0, 'Cole', { failed: true, heardWithoutEpisode: false, measuredLengthSeconds: 1913 });
  assert.equal(failed?.kind, 'unplayable');
  assert.equal('lengthNote' in (failed ?? {}), false);
});

// #5857: after a "Margins later" listen the end said "That was Ada's last Margin" for Margins never heard.
test('#5857 past the last Margin: "after-last" only once every Margin that stops playback was heard', () => {
  const silent: Margin = { ...margin('s', 50), readAloud: false };
  const rows: { name: string; margins: Margin[]; who?: string; kind: string | undefined }[] = [
    { name: 'none heard (a quiet listen)', margins: [margin('a', 100), margin('b', 400)], kind: undefined },
    { name: 'first heard, last unheard (scrubbed past)', margins: [margin('a', 100, { heard: true }), margin('b', 400)], kind: undefined },
    { name: 'last heard, first unheard (tones ignored, then one tapped)', margins: [margin('a', 100), margin('b', 400, { heard: true })], kind: undefined },
    { name: 'all heard', margins: heardAll([margin('a', 100), margin('b', 400)]), kind: 'after-last', who: 'Cole' },
    { name: 'a silent written one unheard, the others heard', margins: [silent, ...heardAll([margin('a', 100), margin('b', 400, { spoken: true })])], kind: 'after-last', who: 'Cole' },
    {
      name: 'two senders, all heard: names the last one’s sender',
      margins: heardAll([margin('a', 100, { author: 'Cole' }), margin('b', 400, { author: 'Ada' })]),
      kind: 'after-last',
      who: 'Ada',
    },
    { name: 'two senders, the other sender’s unheard', margins: [margin('a', 100, { author: 'Cole' }), margin('b', 400, { author: 'Ada', heard: true })], kind: undefined },
  ];
  for (const row of rows) {
    const cue = cueFor(row.margins, 900, 'Cole');
    assert.equal(cue?.kind, row.kind, row.name);
    if (row.who && cue?.kind === 'after-last') assert.equal(cue.who, row.who, row.name);
  }
  // Before the last Margin nothing changes: unheard or heard, the countdown counts.
  assert.equal(cueFor([margin('a', 100), margin('b', 400)], 200, 'Cole')?.kind, 'countdown');
});

test('#6556 "after-last" is reached once a Margin past the end of the copy was heard', () => {
  const past = (heard: boolean) => [margin('a', 100, { heard: true }), margin('b', 700, { heard })];
  const episode = { failed: false, heardWithoutEpisode: false, copyLengthSeconds: 600 };
  assert.equal(cueFor(past(true), 600, 'Cole', episode)?.kind, 'after-last');
  assert.notEqual(cueFor(past(false), 600, 'Cole', episode)?.kind, 'after-last');
  assert.equal(cueFor(past(true), 50, 'Cole', episode)?.kind, 'countdown', 'one still comes before it');
});
