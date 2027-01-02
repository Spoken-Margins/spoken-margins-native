import assert from 'node:assert/strict';
import { test } from 'node:test';
import { decodeHashes, hashes, makeClip } from './fingerprint.ts';
import { parseLayout, secondsAtByte } from './mp3-layout.ts';
import { newProgress, placeMargins, type PlacementRequest } from './placer.ts';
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
  const file = fakeMP3([{ source: EPISODE, firstFrame: 0, frames: episodeFrames }]);
  const report = await placeMargins(requests, {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
    byteBudget: 1_200_000,
  });
  assert.equal(report.outcomes.get('a')!.kind, 'placed');
  assert.deepEqual(report.outcomes.get('b'), { kind: 'notPlaced', reason: 'byte_budget' });
  assert.ok(report.bytesFetched <= 1_200_000);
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

// #7283: two Margins that aren't in this copy, ahead of five that are. Each absent one read every window, about 12 MB,
// and the present ones were never looked for.
test('Margins absent from this copy do not use up the search of later ones', async () => {
  const file = fakeMP3([
    { source: AD_A, firstFrame: 0, frames: frames(45) },
    { source: EPISODE, firstFrame: 0, frames: episodeFrames },
  ]);
  const ad = makeClip(sources.get(AD_B)!.subarray(0, 8 * 8000), 0)!;
  const absent = (id: string, at: number): PlacementRequest => ({ ...request(id, at), hashes: decodeHashes(ad.hashes)! });
  const present = [400, 450, 500, 550, 580];
  const report = await placeMargins([absent('x', 300), absent('y', 310), ...present.map((s) => request(`m${s}`, s))], {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
  });
  for (const s of present) assert.equal(report.outcomes.get(`m${s}`)!.kind, 'placed', `m${s}`);
  assert.equal(report.outcomes.get('x')!.kind, 'notPlaced');
  assert.equal(report.outcomes.get('y')!.kind, 'notPlaced');
  assert.ok(report.bytesFetched <= 24 * 1024 * 1024);
});

test('a scan cut short goes on without reading the same bytes again', async () => {
  const file = fakeMP3([{ source: EPISODE, firstFrame: 0, frames: episodeFrames }]);
  const requests = [30, 200, 400].map((s) => request(`m${s}`, s));
  const progress = newProgress();
  let log: string[] = [];
  const seen: string[] = [];
  const options = {
    totalBytes: file.length,
    fetch: (start: number, end: number) => {
      log.push(`${start}-${end}`);
      return rangeFetch(file)(start, end);
    },
    decode: fakeDecode(sources),
    progress,
  };
  const first = await placeMargins(requests, { ...options, byteBudget: 2_200_000 });
  assert.equal(first.stopReason, 'byte_budget');
  assert.deepEqual([...progress.found.keys()].sort(), ['m200', 'm30']);
  const earlier = new Set(log);
  log = [];

  const second = await placeMargins(requests, { ...options, byteBudget: 2_200_000, onPlaced: (id) => seen.push(id) });
  assert.equal(second.stopReason, null);
  assert.deepEqual(seen, ['m400']);
  assert.equal([...second.outcomes.values()].filter((o) => o.kind === 'placed').length, 3);
  assert.deepEqual(log.filter((r) => earlier.has(r)), []);

  const third = await placeMargins(requests, options);
  assert.equal(third.bytesFetched, 0);
  assert.deepEqual(third.outcomes, second.outcomes);
});

test('a shift wider than the middle window is still learned with many Margins', async () => {
  const file = fakeMP3([
    { source: AD_A, firstFrame: 0, frames: frames(120) },
    { source: AD_A, firstFrame: 0, frames: frames(80) },
    { source: EPISODE, firstFrame: 0, frames: episodeFrames },
  ]);
  const report = await placeMargins([30, 80, 130, 180, 230, 280, 330, 380, 430, 480].map((s) => request(`m${s}`, s)), {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
  });
  assert.ok([...report.outcomes.values()].some((o) => o.kind === 'placed'));
  assert.ok(report.bytesFetched <= 24 * 1024 * 1024);
});

// A mid-episode advert between two of many Margins: the ones after it must not be lost to searches at the old place.
test('Margins after a mid-episode advert still place when there are many', async () => {
  const at = frames(250);
  const file = fakeMP3([
    { source: EPISODE, firstFrame: 0, frames: at },
    { source: AD_A, firstFrame: 0, frames: frames(60) },
    { source: EPISODE, firstFrame: at, frames: episodeFrames - at },
  ]);
  const times = Array.from({ length: 20 }, (_, i) => 30 + i * 27);
  const report = await placeMargins(times.map((s) => request(`m${String(s).padStart(3, '0')}`, s)), {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
  });
  assert.equal([...report.outcomes.values()].filter((o) => o.kind === 'placed').length, times.length);
});

test('a Margin placed by a cancelled scan while this one ran is still handed over', async () => {
  const progress = newProgress();
  const seen: string[] = [];
  const file = fakeMP3([{ source: EPISODE, firstFrame: 0, frames: episodeFrames }]);
  let planted = false;
  const report = await placeMargins([request('a', 30), request('b', 200)], {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    progress,
    onPlaced: (id) => seen.push(id),
    decode: async (bytes) => {
      if (!planted) {
        planted = true;
        progress.found.set('b', { listenerMediaTimeMs: 200_000, votes: 20, rivalVotes: 1, shiftSeconds: 0 });
        progress.searched.set('b', [[0, file.length]]);
      }
      return fakeDecode(sources)(bytes);
    },
  });
  assert.equal(report.outcomes.get('b')!.kind, 'placed');
  assert.deepEqual(seen.sort(), ['a', 'b']);
});

// A pre-roll wider than the middle window: the first Margin still learns it, and every Margin places.
test('a wide pre-roll is learned by the first Margin and all place', async () => {
  const file = fakeMP3([
    { source: AD_A, firstFrame: 0, frames: frames(60) },
    { source: AD_A, firstFrame: 0, frames: frames(60) },
    { source: EPISODE, firstFrame: 0, frames: episodeFrames },
  ]);
  const times = Array.from({ length: 12 }, (_, i) => 200 + i * 30);
  const report = await placeMargins(times.map((s) => request(`m${s}`, s)), {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
  });
  assert.equal([...report.outcomes.values()].filter((o) => o.kind === 'placed').length, times.length);
});

test('a shift of one frame does not read a window again', async () => {
  const file = fakeMP3([
    { source: AD_A, firstFrame: 0, frames: 1 },
    { source: EPISODE, firstFrame: 0, frames: episodeFrames },
  ]);
  const ad = makeClip(sources.get(AD_B)!.subarray(0, 8 * 8000), 292_000)!;
  const report = await placeMargins([{ ...request('x', 300), hashes: decodeHashes(ad.hashes)! }, request('m', 400)], {
    totalBytes: file.length,
    fetch: rangeFetch(file),
    decode: fakeDecode(sources),
    byteBudget: 9_000_000,
  });
  assert.equal(report.outcomes.get('m')!.kind, 'placed');
  assert.ok(report.bytesFetched < 7_000_000, `${report.bytesFetched}`);
});
