import assert from 'node:assert/strict';
import { test } from 'node:test';
import { encodeHashes } from '../../shared/landmark/fingerprint.ts';
import type { Margin, MarginLandmark } from '../../shared/model.ts';
import { arrivedLengthNote, cueFor } from './arrival.ts';
import { isPlaced, keepingLandmark, placedTimes, placementRequests, withoutPlacement, withPlacedTimes } from './landmark-place.ts';
import { dueMargins } from './margin-autoplay.ts';

const hashes = encodeHashes([{ key: 1, frame: 2 }, { key: 3, frame: 4 }]);
const landmark = (atMs: number, after = true): MarginLandmark => ({
  clip: { clipStartMs: atMs - 8000, clipEndMs: atMs, hashes },
  ...(after && { after: { clipStartMs: atMs, clipEndMs: atMs + 8000, hashes } }),
});
const friend = (id: string, at: number, extra: Partial<Margin> = {}): Margin => ({
  id, episodeId: 'e', atSeconds: at, createdAt: '2026-12-09T00:00:00Z', author: 'Ada', text: `Margin ${id}`,
  copyLengthSeconds: 1800, landmark: landmark(at * 1000), ...extra,
});
const own: Margin = { id: 'mine', episodeId: 'e', atSeconds: 300, createdAt: '2026-12-09T00:00:00Z', text: 'Mine', landmark: landmark(300_000) };

test('placement asks for the friend’s Margins with clips only, at the sender’s time', () => {
  const placedOne = { ...friend('b', 200), atSeconds: 260, senderAtSeconds: 200 };
  const requests = placementRequests([friend('a', 100), placedOne, friend('c', 50, { landmark: undefined }), own,
    friend('bad', 400, { landmark: { clip: { clipStartMs: 0, clipEndMs: 8000, hashes: '!!' } } })]);
  assert.deepEqual(requests.map((r) => [r.marginId, r.senderMediaTimeMs, r.clipEndMs, r.after?.clipStartMs]), [
    ['a', 100_000, 100_000, 100_000],
    ['b', 200_000, 200_000, 200_000],
  ]);
  assert.equal(requests[0].hashes.length, 2);
});

test('placed friend’s Margins read at the placed time everywhere; the rest keep the sender’s', () => {
  const stored = [friend('a', 100), friend('b', 200), own];
  const placed = placedTimes(new Map([
    ['a', { kind: 'placed' as const, listenerMediaTimeMs: 145_000, votes: 40, rivalVotes: 2 }],
    ['b', { kind: 'notPlaced' as const, reason: 'not_found' }],
    ['mine', { kind: 'placed' as const, listenerMediaTimeMs: 1_000, votes: 40, rivalVotes: 2 }],
  ]));
  const seen = withPlacedTimes(stored, placed);
  const [a, b, mine] = seen;
  assert.equal(a.atSeconds, 145);
  assert.equal(a.senderAtSeconds, 100);
  assert.equal(b, stored[1], 'not placed: unchanged');
  assert.equal(mine, stored[2], 'the listener’s own Margin is never moved');
  assert.equal(withPlacedTimes(stored, new Map()), stored, 'nothing placed: the same array');
  // Autoplay's crossing fires the placed Margin at its placed time, not the sender's.
  assert.deepEqual(dueMargins(seen, 99, 101).map((m) => m.id), []);
  assert.deepEqual(dueMargins(seen, 144, 146).map((m) => m.id), ['a']);
  // The countdown counts to the placed time.
  const cue = cueFor(seen.filter((m) => m.author), 140, 'Ada');
  assert.equal(cue?.kind, 'countdown');
  assert.ok(cue?.kind === 'countdown' && cue.clock === '0:05', JSON.stringify(cue));
});

test('a placed Margin drops the copy-length note; an unplaced one keeps it, and equal lengths prove nothing', () => {
  const stored = [friend('a', 100), friend('b', 200)];
  const seen = withPlacedTimes(stored, new Map([['a', 145]]));
  // The listener's copy is 75 seconds longer than the sender's.
  const listenerLength = 1875;
  assert.equal(arrivedLengthNote(seen[0], seen, listenerLength), undefined);
  assert.match(arrivedLengthNote(seen[1], seen, listenerLength) ?? '', /^Your copy is about 75 seconds longer than Ada’s/);
  assert.equal(cueFor(seen, 120, 'Ada', { failed: false, heardWithoutEpisode: false, measuredLengthSeconds: listenerLength })?.kind, 'countdown');
  const atA = cueFor(seen, 120, 'Ada', { failed: false, heardWithoutEpisode: false, measuredLengthSeconds: listenerLength });
  assert.ok(atA?.kind === 'countdown' && atA.lengthNote === undefined, 'countdown to the placed Margin: no note');
  const atB = cueFor(seen, 170, 'Ada', { failed: false, heardWithoutEpisode: false, measuredLengthSeconds: listenerLength });
  assert.ok(atB?.kind === 'countdown' && atB.lengthNote !== undefined, 'countdown to the unplaced Margin: the note');
  // Same length, not placed: not counted as placed.
  assert.equal(isPlaced(stored[0]), false);
});

test('what is kept is always the sender’s time: placement never reaches storage or a packet', () => {
  const seen = withPlacedTimes([friend('a', 100)], new Map([['a', 145]]))[0];
  const kept = withoutPlacement(seen);
  assert.equal(kept.atSeconds, 100);
  assert.equal('senderAtSeconds' in kept, false);
  assert.equal(withoutPlacement(own), own);
});

test('a rewrite from an older copy keeps clips recorded since, unless it moved', () => {
  const stored = { ...own };
  const older = { ...own, text: 'Edited' };
  delete older.landmark;
  assert.deepEqual(keepingLandmark(older, stored).landmark, own.landmark);
  assert.equal(keepingLandmark({ ...older, atSeconds: 301 }, stored).landmark, undefined);
  assert.equal(keepingLandmark(older, undefined).landmark, undefined);
});
