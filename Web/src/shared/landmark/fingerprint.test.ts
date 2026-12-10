import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { buildIndex, decodeHashes, encodeHashes, hashes, isConfident, makeClip, match } from './fingerprint.ts';
import { lcgSequence, lcgTones } from './synthetic.ts';

interface Fixture {
  generator: string;
  algorithm: string;
  clips: { name: string; seed: number; seconds: number; hashCount: number; hashes: string }[];
  matches: {
    name: string;
    clip: { seed: number; seconds: number };
    haystack: { seed: number; seconds: number }[];
    expectedFrame: number | null;
    expectConfident: boolean;
  }[];
}
const fixture = JSON.parse(
  readFileSync(new URL('../../../../Contracts/fixtures/landmark-fingerprint/cases.json', import.meta.url), 'utf8'),
) as Fixture;
const keyOf = (h: { key: number; frame: number }) => `${h.key}:${h.frame}`;

test('the shared clips give the hashes the app gives (at least 97% in common)', () => {
  assert.equal(fixture.algorithm, 'sm-landmark-v1');
  assert.ok(fixture.clips.length >= 3);
  for (const clip of fixture.clips) {
    const expected = new Set(decodeHashes(clip.hashes)!.map(keyOf));
    const mine = hashes(lcgTones(clip.seed, clip.seconds)).map(keyOf);
    const common = mine.filter((k) => expected.has(k)).length;
    assert.ok(common >= 0.97 * expected.size, `${clip.name}: ${common} of ${expected.size}`);
    assert.ok(Math.abs(mine.length - clip.hashCount) <= 0.03 * clip.hashCount, clip.name);
  }
});

test('the shared match cases land where the table says, and an absent clip is never confident', () => {
  for (const row of fixture.matches) {
    const found = match(hashes(lcgTones(row.clip.seed, row.clip.seconds)), buildIndex(hashes(lcgSequence(row.haystack))));
    assert.equal(!!found && isConfident(found), row.expectConfident, row.name);
    if (row.expectedFrame !== null) assert.ok(Math.abs(found!.frame - row.expectedFrame) <= 2, `${row.name}: ${found!.frame}`);
  }
});

test('hashes survive the packet form, and a broken form is refused', () => {
  const list = hashes(lcgTones(3, 8));
  assert.deepEqual(decodeHashes(encodeHashes(list)), list);
  assert.equal(decodeHashes('AAAA'), null); // 3 bytes: not a whole hash
  assert.equal(decodeHashes('%%%'), null);
});

test('a quieter, noisier copy is still found, and ads that are not in the episode are never placed', () => {
  const episode = lcgSequence([{ seed: 21, seconds: 60 }]);
  const listener = new Float32Array(episode.length + 8000 * 30);
  const ad = lcgTones(99, 30);
  listener.set(ad, 0);
  let state = 7;
  for (let i = 0; i < episode.length; i++) {
    state = (Math.imul(1664525, state) + 1013904223) >>> 0;
    listener[ad.length + i] = episode[i] * 0.4 + ((state % 2001) - 1000) / 1000 * 0.02;
  }
  const index = buildIndex(hashes(listener));
  for (const at of [5, 20, 41]) {
    const clip = hashes(episode.subarray(at * 8000, (at + 8) * 8000));
    const found = match(clip, index)!;
    assert.ok(isConfident(found), `clip at ${at}s`);
    assert.ok(Math.abs(found.frame * 256 / 8000 - (30 + at)) < 0.1, `clip at ${at}s landed at ${found.frame}`);
  }
  const episodeIndex = buildIndex(hashes(episode));
  for (const seed of [500, 501, 502, 503, 504]) {
    const found = match(hashes(lcgTones(seed, 8)), episodeIndex);
    assert.ok(!found || !isConfident(found), `foreign clip ${seed}`);
  }
});

test('a clip under three seconds is not made', () => {
  assert.equal(makeClip(lcgTones(1, 2), 0), null);
  const clip = makeClip(lcgTones(1, 8), 12_000)!;
  assert.equal(clip.clipStartMs, 12_000);
  assert.equal(clip.clipEndMs, 20_000);
});
