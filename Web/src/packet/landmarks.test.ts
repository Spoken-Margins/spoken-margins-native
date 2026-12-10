import assert from 'node:assert/strict';
import { test } from 'node:test';
import { encodeHashes } from '../shared/landmark/fingerprint.ts';
import type { Margin, MarginLandmark } from '../shared/model.ts';
import { episode, show, writtenMargins } from './fixtures.ts';
import { readPacket } from './read.ts';
import { withArtifactBody, withLayer } from './resign.ts';
import { writePacket } from './write.ts';
import { readZip } from './zip.ts';

const unlimited = { totalBytes: Infinity, compressionRatio: Infinity, entryBytes: () => Infinity };
const text = new TextDecoder();
const PATH = 'artifacts/landmark-fingerprints.json';
const options = { show, sender: 'Web fixture', packageId: 'package-web-landmarks', createdAt: new Date('2026-12-09T12:00:00.000Z') };
const hashes = encodeHashes([{ key: 0x123456, frame: 7 }, { key: 0xabcdef, frame: 40 }]);
const landmark = (atMs: number, after = true): MarginLandmark => ({
  clip: { clipStartMs: atMs - 8000, clipEndMs: atMs, hashes },
  ...(after && { after: { clipStartMs: atMs, clipEndMs: atMs + 8000, hashes } }),
});

function withClips(): Margin[] {
  const [w1, w2] = writtenMargins();
  return [{ ...w1, landmark: landmark(65_000) }, { ...w2, landmark: landmark(600_400, false) }];
}

async function files(bytes: Uint8Array) {
  const entries = await readZip(bytes, unlimited);
  return { entries, manifest: JSON.parse(text.decode(entries.get('manifest.json'))) };
}

test('a Margin with clips writes the optional landmark part, and the friend’s Margins read them back', async () => {
  const written = await writePacket(episode, withClips(), options);
  const { entries, manifest } = await files(written.bytes);
  const descriptor = manifest.artifacts.find((a: { kind: string }) => a.kind === 'landmark_fingerprints');
  assert.deepEqual(
    { id: descriptor.id, schemaVersion: descriptor.schemaVersion, path: descriptor.path, required: descriptor.required },
    { id: 'landmark-fingerprints', schemaVersion: 'spoken-margins.landmark-fingerprints.v1', path: PATH, required: false },
  );
  assert.deepEqual(manifest.requiredCapabilities, ['spoken-margins.commentary-layer.v1'], 'no new required capability');
  const body = JSON.parse(text.decode(entries.get(PATH)));
  assert.equal(body.id, 'landmark-fingerprints');
  assert.equal(body.schemaVersion, 'spoken-margins.landmark-fingerprints.v1');
  assert.equal(body.algorithm, 'sm-landmark-v1');
  assert.deepEqual(body.margins, [
    { packageScopedId: 'margin-0001', clip: landmark(65_000).clip, after: landmark(65_000).after },
    { packageScopedId: 'margin-0002', clip: landmark(600_400).clip },
  ]);

  const read = await readPacket(written.bytes, { episodeId: episode.id });
  assert.deepEqual(read.margins.map((m) => m.landmark), [landmark(65_000), landmark(600_400, false)]);
});

test('a packet with no clips is byte for byte what it was, and a placed time never goes out', async () => {
  const plain = await writePacket(episode, writtenMargins(), options);
  assert.equal((await files(plain.bytes)).entries.has(PATH), false);
  // A friend's Margin read at its placed time on this copy is written at the sender's time.
  const placed = writtenMargins().map((m) => ({ ...m, atSeconds: m.atSeconds + 45, senderAtSeconds: m.atSeconds }));
  const again = await writePacket(episode, placed, options);
  assert.deepEqual(again.bytes, plain.bytes);
});

async function readWithPart(body: string): Promise<Margin[]> {
  const written = await writePacket(episode, withClips(), options);
  return (await readPacket(await withArtifactBody(written.bytes, PATH, body), { episodeId: episode.id })).margins;
}

test('a part the reader can’t use is skipped and the Margins still import', async () => {
  const good = (margins: unknown[]) => JSON.stringify({ id: 'landmark-fingerprints', schemaVersion: 'spoken-margins.landmark-fingerprints.v1', algorithm: 'sm-landmark-v1', margins });
  const cases: Array<[string, string]> = [
    ['not JSON', '{nope'],
    ['not an object', '[]'],
    ['unknown algorithm', JSON.stringify({ id: 'landmark-fingerprints', schemaVersion: 'spoken-margins.landmark-fingerprints.v1', algorithm: 'sm-landmark-v2', margins: [] })],
    ['id does not match', JSON.stringify({ id: 'other', schemaVersion: 'spoken-margins.landmark-fingerprints.v1', algorithm: 'sm-landmark-v1', margins: [{ packageScopedId: 'margin-0001', clip: landmark(65_000).clip }] })],
    ['a wrong shape anywhere', good([{ packageScopedId: 'margin-0001', clip: landmark(65_000).clip }, { packageScopedId: 'margin-0002', clip: { clipStartMs: '1', clipEndMs: 2, hashes } }])],
    ['over 500 entries', good(Array.from({ length: 501 }, () => ({ packageScopedId: 'margin-0001', clip: landmark(65_000).clip })))],
  ];
  for (const [name, body] of cases) {
    const margins = await readWithPart(body);
    assert.equal(margins.length, 2, name);
    assert.deepEqual(margins.map((m) => m.landmark), [undefined, undefined], name);
  }
});

test('an entry out of bounds is dropped whole; the first usable entry per Margin wins', async () => {
  const body = (margins: unknown[]) => JSON.stringify({ id: 'landmark-fingerprints', schemaVersion: 'spoken-margins.landmark-fingerprints.v1', algorithm: 'sm-landmark-v1', margins });
  const ok = landmark(65_000);
  const rows: Array<[string, unknown, boolean]> = [
    ['in bounds', { clip: ok.clip, after: ok.after }, true],
    ['after null', { clip: ok.clip, after: null }, true],
    ['too short', { clip: { ...ok.clip, clipStartMs: 63_000 } }, false],
    ['exactly 3 s', { clip: { ...ok.clip, clipStartMs: 62_000 } }, true],
    ['too long', { clip: { ...ok.clip, clipStartMs: 34_000 } }, false],
    ['exactly 30 s', { clip: { ...ok.clip, clipStartMs: 35_000 } }, true],
    ['negative start', { clip: { clipStartMs: -1000, clipEndMs: 7000, hashes } }, false],
    ['hashes not base64', { clip: { ...ok.clip, hashes: '***' } }, false],
    ['hashes not whole', { clip: { ...ok.clip, hashes: 'AAAA' } }, false],
    ['no hashes', { clip: { ...ok.clip, hashes: '' } }, false],
    ['too many hashes', { clip: { ...ok.clip, hashes: encodeHashes(Array.from({ length: 4001 }, (_, i) => ({ key: i, frame: i }))) } }, false],
    ['bad after drops the entry', { clip: ok.clip, after: { ...ok.after!, clipEndMs: 66_000 } }, false],
  ];
  for (const [name, entry, kept] of rows) {
    const margins = await readWithPart(body([{ packageScopedId: 'margin-0001', ...(entry as object) }]));
    assert.equal(margins[0].landmark !== undefined, kept, name);
  }
  const first = await readWithPart(body([
    { packageScopedId: 'margin-0001', clip: { ...ok.clip, hashes: '' } },
    { packageScopedId: 'margin-0001', clip: ok.clip },
    { packageScopedId: 'margin-0001', clip: { ...ok.clip, clipStartMs: 60_000 } },
    { packageScopedId: 'margin-9999', clip: ok.clip },
  ]));
  assert.deepEqual(first[0].landmark, { clip: ok.clip });
  assert.equal(first[1].landmark, undefined);
});

test('an unknown version of the part is skipped; a required one is a newer app’s, as the app says', async () => {
  const written = await writePacket(episode, withClips(), options);
  const newer = await withLayer(written.bytes, () => undefined, (manifest) => {
    for (const d of manifest.artifacts as { kind: string; schemaVersion: string }[]) if (d.kind === 'landmark_fingerprints') d.schemaVersion = 'spoken-margins.landmark-fingerprints.v2';
  });
  const read = await readPacket(newer, { episodeId: episode.id });
  assert.deepEqual(read.margins.map((m) => m.landmark), [undefined, undefined]);
  const required = await withLayer(written.bytes, () => undefined, (manifest) => {
    for (const d of manifest.artifacts as { kind: string; required: boolean }[]) if (d.kind === 'landmark_fingerprints') d.required = true;
  });
  await assert.rejects(readPacket(required, { episodeId: episode.id }), (error: Error & { code?: string }) => /newer|required/i.test(`${error.message} ${error.code ?? ''}`));
});

test('an undeclared landmark file is still refused', async () => {
  const written = await writePacket(episode, writtenMargins(), options);
  const entries = await readZip(written.bytes, unlimited);
  entries.set(PATH, new TextEncoder().encode('{}'));
  const { writeZip } = await import('./zip.ts');
  const tampered = await writeZip([...entries].map(([path, data]) => ({ path, data, deflate: true })));
  await assert.rejects(readPacket(tampered, { episodeId: episode.id }));
});
