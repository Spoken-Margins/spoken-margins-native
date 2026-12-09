import assert from 'node:assert/strict';
import { test } from 'node:test';
import { makeClip } from '../../shared/landmark/fingerprint.ts';
import { placeMargins } from '../../shared/landmark/placer.ts';
import { lcgTones } from '../../shared/landmark/synthetic.ts';
import { fakeDecode, fakeMP3, rangeFetch, SAMPLES_PER_FRAME_8K } from '../../shared/landmark/test-mp3.ts';
import { recordLandmark } from './landmark-record.ts';
import { placementRequests } from './landmark-place.ts';
import type { Margin } from '../../shared/model.ts';

const EPISODE = 1;
const AD = 2;
const episode = lcgTones(4321, 300); // five minutes
const sources = new Map([[EPISODE, episode], [AD, lcgTones(99, 60)]]);
const frames = (seconds: number) => Math.round((seconds * 8000) / SAMPLES_PER_FRAME_8K);
const episodeFrames = Math.floor(episode.length / SAMPLES_PER_FRAME_8K);
// The sender's copy: an ID3 tag, an Info frame, the episode with no ads.
const senderFile = fakeMP3([{ source: EPISODE, firstFrame: 0, frames: episodeFrames }], { id3Bytes: 1500, infoFrame: true });
const decode = fakeDecode(sources);

function recorder(file: Uint8Array, log?: Array<[number, number]>) {
  const read = rangeFetch(file);
  return async (start: number, end: number) => {
    log?.push([start, end]);
    return read(start, end);
  };
}

test('the clips are the 8 seconds before the Margin and the 8 after, cut from two small ranges of the copy', async () => {
  const log: Array<[number, number]> = [];
  const t = 100;
  const landmark = await recordLandmark(t, { totalBytes: senderFile.length, fetch: recorder(senderFile, log), decode });
  assert.ok(landmark);
  const expectedBefore = makeClip(episode.subarray((t - 8) * 8000, t * 8000), (t - 8) * 1000);
  const expectedAfter = makeClip(episode.subarray(t * 8000, (t + 8) * 8000), t * 1000);
  assert.deepEqual(landmark.clip, expectedBefore);
  assert.deepEqual(landmark.after, expectedAfter);
  assert.equal(log.length, 2, 'the layout prefix and one range');
  const fetched = log.reduce((n, [a, b]) => n + (b - a), 0);
  assert.ok(fetched < 2 * 1024 * 1024 && fetched < senderFile.length / 5, `fetched ${fetched} of ${senderFile.length}`);
});

test('recorded clips place the Margin in a friend’s copy with an ad the sender never heard', async () => {
  const t = 150;
  const landmark = await recordLandmark(t, { totalBytes: senderFile.length, fetch: recorder(senderFile), decode });
  assert.ok(landmark);
  // 30 s: the first ±20 s window holds the before clip but not all of the after clip, so the wider one must place it.
  const listenerFile = fakeMP3(
    [{ source: AD, firstFrame: 0, frames: frames(30) }, { source: EPISODE, firstFrame: 0, frames: episodeFrames }],
    { id3Bytes: 900 },
  );
  const margin: Margin = { id: 'm1', episodeId: 'e', atSeconds: t, createdAt: '2026-12-09T00:00:00Z', author: 'Ada', landmark };
  const report = await placeMargins(placementRequests([margin]), { totalBytes: listenerFile.length, fetch: rangeFetch(listenerFile), decode });
  const outcome = report.outcomes.get('m1');
  assert.equal(outcome?.kind, 'placed');
  const adSeconds = (frames(30) * SAMPLES_PER_FRAME_8K) / 8000;
  assert.ok(outcome?.kind === 'placed' && Math.abs(outcome.listenerMediaTimeMs / 1000 - (t + adSeconds)) < 0.1, JSON.stringify(outcome));
});

test('a Margin near the start or end gets what the copy has', async () => {
  const opts = { totalBytes: senderFile.length, fetch: recorder(senderFile), decode };
  assert.equal(await recordLandmark(2.5, opts), null, 'under 3 seconds before it');
  const early = await recordLandmark(5, opts);
  assert.ok(early);
  assert.equal(early.clip.clipStartMs, 0);
  assert.ok(early.clip.clipEndMs >= 4990 && early.clip.clipEndMs <= 5000, String(early.clip.clipEndMs));
  const end = episodeFrames * SAMPLES_PER_FRAME_8K / 8000;
  const late = await recordLandmark(end - 2, opts);
  assert.ok(late);
  assert.equal(late.after, undefined, 'under 3 seconds after it: no after clip');
  const nearlyEnd = await recordLandmark(end - 5, opts);
  assert.ok(nearlyEnd?.after, 'the 5 seconds left make an after clip');
});

test('no clips from a copy that is not a constant-bitrate MP3, a failed fetch or decode, or past the budget', async () => {
  const notMP3 = new Uint8Array(500_000).map((_, i) => (i * 7) & 0x7f);
  const base = { totalBytes: senderFile.length, fetch: recorder(senderFile), decode };
  assert.equal(await recordLandmark(100, { ...base, totalBytes: notMP3.length, fetch: recorder(notMP3) }), null, 'not MP3');
  assert.equal(await recordLandmark(100, { ...base, fetch: async () => { throw new TypeError('Failed to fetch'); } }), null, 'CORS');
  assert.equal(await recordLandmark(100, { ...base, decode: async () => { throw new Error('EncodingError'); } }), null, 'decode');
  assert.equal(await recordLandmark(100, { ...base, byteBudget: 100_000 }), null, 'budget');
  assert.equal(await recordLandmark(100, { ...base, totalBytes: 1000 }), null, 'tiny');
  assert.equal(await recordLandmark(Number.NaN, base), null, 'NaN');
});
