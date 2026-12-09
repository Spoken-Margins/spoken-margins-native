import assert from 'node:assert/strict';
import { test } from 'node:test';
import { decodeHashes, hashes, makeClip } from './fingerprint.ts';
import { parseLayout, secondsAtByte } from './mp3-layout.ts';
import { placeMargins, type PlacementRequest } from './placer.ts';
import { lcgTones } from './synthetic.ts';
import { fakeDecode, fakeMP3, FRAME_BYTES, rangeFetch, SAMPLES_PER_FRAME_8K } from './test-mp3.ts';

const FRAMES_PER_SECOND = 8000 / SAMPLES_PER_FRAME_8K; // 27.78 frames, 36 ms each
const EPISODE = 1;
const AD_A = 2;
const AD_B = 3;
const episode = lcgTones(1234, 600); // ten minutes
const sources = new Map([
  [EPISODE, episode],
  [AD_A, lcgTones(777, 120)],
  [AD_B, lcgTones(888, 120)],
]);
const frames = (seconds: number) => Math.round(seconds * FRAMES_PER_SECOND);
const episodeFrames = Math.floor(episode.length / SAMPLES_PER_FRAME_8K);

// The sender's copy has no ads, the listener's a 45 s pre-roll and a 75 s mid-roll at about 5 minutes.
const midroll = frames(300);
const listenerFile = fakeMP3(
  [
    { source: AD_A, firstFrame: 0, frames: frames(45) },
    { source: EPISODE, firstFrame: 0, frames: midroll },
    { source: AD_B, firstFrame: 0, frames: frames(75) },
    { source: EPISODE, firstFrame: midroll, frames: episodeFrames - midroll },
  ],
  { id3Bytes: 2000, infoFrame: true },
);
const midrollSeconds = (midroll * SAMPLES_PER_FRAME_8K) / 8000;
const listenerTime = (senderSeconds: number) =>
  senderSeconds + (frames(45) * SAMPLES_PER_FRAME_8K) / 8000 + (senderSeconds >= midrollSeconds ? (frames(75) * SAMPLES_PER_FRAME_8K) / 8000 : 0);

function request(id: string, senderSeconds: number): PlacementRequest {
  const end = senderSeconds * 8000;
  const clip = makeClip(episode.subarray(end - 8 * 8000, end), (senderSeconds - 8) * 1000)!;
  const after = makeClip(episode.subarray(end, end + 8 * 8000), senderSeconds * 1000);
  return {
    marginId: id,
    senderMediaTimeMs: senderSeconds * 1000,
    clipStartMs: clip.clipStartMs,
    clipEndMs: clip.clipEndMs,
    hashes: decodeHashes(clip.hashes)!,
    after: after && { clipStartMs: after.clipStartMs, clipEndMs: after.clipEndMs, hashes: decodeHashes(after.hashes)! },
  };
}

test('the layout skips the ID3 tag and the Info frame, and times bytes by the bitrate', () => {
  const parsed = parseLayout(listenerFile.subarray(0, 65536));
  assert.equal(parsed.kind, 'layout');
  if (parsed.kind !== 'layout') return;
  assert.equal(parsed.layout.audioStart, 2010 + FRAME_BYTES);
  assert.equal(parsed.layout.header.bitrate, 128000);
  assert.equal(secondsAtByte(parsed.layout, parsed.layout.audioStart + 16000), 1);
});

test('Margins after a pre-roll and a mid-roll land in the listener copy, first to last, from a few ranges', async () => {
  const requests = [request('a', 30), request('b', 200), request('c', 299), request('d', 420), request('e', 590)];
  const report = await placeMargins(requests, {
    totalBytes: listenerFile.length,
    fetch: rangeFetch(listenerFile),
    decode: fakeDecode(sources),
  });
  assert.equal(report.stopReason, null);
  for (const r of requests) {
    const outcome = report.outcomes.get(r.marginId)!;
    assert.equal(outcome.kind, 'placed', r.marginId);
    if (outcome.kind !== 'placed') continue;
    const want = listenerTime(r.senderMediaTimeMs / 1000) * 1000;
    assert.ok(Math.abs(outcome.listenerMediaTimeMs - want) <= 80, `${r.marginId}: ${outcome.listenerMediaTimeMs} vs ${want}`);
  }
  assert.ok(report.bytesFetched < listenerFile.length, `fetched ${report.bytesFetched} of ${listenerFile.length}`);
});

test('each Margin is handed over as soon as it is placed, first to last', async () => {
  const requests = [request('a', 30), request('b', 200), request('c', 420)];
  const seen: string[] = [];
  const report = await placeMargins(requests, {
    totalBytes: listenerFile.length,
    fetch: rangeFetch(listenerFile),
    decode: fakeDecode(sources),
    onPlaced: (id, ms) => {
      seen.push(id);
      assert.ok(ms >= 0);
    },
  });
  assert.deepEqual(seen, ['a', 'b', 'c']);
  assert.equal([...report.outcomes.values()].filter((o) => o.kind === 'placed').length, 3);
});

test('a Margin just after an ad in the sender copy is not placed on the same ad elsewhere, and the rest still place', async () => {
  // In the sender's copy ad B ends at 100 s, where the Margin is; the listener's copy plays ad B at its mid-roll.
  const adClip = makeClip(sources.get(AD_B)!.subarray(0, 8 * 8000), 92_000)!;
  const requests = [
    request('a', 60),
    { ...request('ad', 100), clipStartMs: 92_000, clipEndMs: 100_000, hashes: decodeHashes(adClip.hashes)! },
    request('b', 400),
  ];
  const report = await placeMargins(requests, { totalBytes: listenerFile.length, fetch: rangeFetch(listenerFile), decode: fakeDecode(sources) });
  assert.equal(report.outcomes.get('a')!.kind, 'placed');
  assert.deepEqual(report.outcomes.get('ad'), { kind: 'notPlaced', reason: 'clips_disagree' });
  assert.equal(report.outcomes.get('b')!.kind, 'placed');
});

test('a shift the first window only half covers is placed from the wider window, not given up', async () => {
  const preroll = frames(30);
  const file = fakeMP3([
    { source: AD_A, firstFrame: 0, frames: preroll },
    { source: EPISODE, firstFrame: 0, frames: episodeFrames },
  ]);
  const report = await placeMargins([request('a', 150)], { totalBytes: file.length, fetch: rangeFetch(file), decode: fakeDecode(sources) });
  const outcome = report.outcomes.get('a')!;
  assert.equal(outcome.kind, 'placed');
  if (outcome.kind === 'placed') assert.ok(Math.abs(outcome.listenerMediaTimeMs - (150 + (preroll * SAMPLES_PER_FRAME_8K) / 8000) * 1000) <= 80);
});

test('a file whose bitrate changes partway is not scanned at all', async () => {
  const changing = fakeMP3([{ source: EPISODE, firstFrame: 0, frames: episodeFrames }], {
    bitrateIndexAt: (i) => (i > episodeFrames / 2 ? 10 : 9),
  });
  const report = await placeMargins([request('a', 30)], { totalBytes: changing.length, fetch: rangeFetch(changing), decode: fakeDecode(sources) });
  assert.equal(report.stopReason, 'bitrate_not_constant');
  assert.deepEqual(report.outcomes.get('a'), { kind: 'notPlaced', reason: 'bitrate_not_constant' });
});

test('the scan stops at the byte budget and leaves the rest at the sender time', async () => {
  const requests = [request('a', 30), request('b', 500)];
  const report = await placeMargins(requests, {
    totalBytes: listenerFile.length,
    fetch: rangeFetch(listenerFile),
    decode: fakeDecode(sources),
    byteBudget: 4_000_000,
  });
  assert.equal(report.outcomes.get('a')!.kind, 'placed');
  assert.deepEqual(report.outcomes.get('b'), { kind: 'notPlaced', reason: 'byte_budget' });
  assert.ok(report.bytesFetched <= 4_000_000);
});

test('a file that is not MP3, or a host that refuses ranges, places nothing', async () => {
  const notMP3 = new Uint8Array(200_000).fill(7);
  const report = await placeMargins([request('a', 30)], { totalBytes: notMP3.length, fetch: rangeFetch(notMP3), decode: fakeDecode(sources) });
  assert.deepEqual(report.outcomes.get('a'), { kind: 'notPlaced', reason: 'no_mpeg_layer3_frame' });
  const refused = await placeMargins([request('a', 30)], {
    totalBytes: listenerFile.length,
    fetch: async () => {
      throw new Error('403');
    },
    decode: fakeDecode(sources),
  });
  assert.deepEqual(refused.outcomes.get('a'), { kind: 'notPlaced', reason: 'fetch_failed' });
  void hashes;
});
