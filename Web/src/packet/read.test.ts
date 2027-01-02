import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';

import { PACKET_MESSAGES, PacketError } from './errors.ts';
import { voiceMargins, writeVoice, writeWritten } from './fixtures.ts';
import { readPacket } from './read.ts';
import { withLayer } from './resign.ts';
import { listZip, readZip, writeZip } from './zip.ts';

const root = new URL('../../../', import.meta.url);
const examples = new URL('Contracts/examples/packets/', root);
const kit = new URL('docs/sharing-test-kit/packets/', root);
const webWritten = new URL('Contracts/fixtures/web-packets/web-written.spokenmargins', root);
const load = (url: URL): Uint8Array => new Uint8Array(readFileSync(url));

const expectations = JSON.parse(readFileSync(new URL('expectations.json', examples), 'utf8')).packets as Record<string, { swift: string }>;

for (const [name, expected] of Object.entries(expectations)) {
  const imports = expected.swift.startsWith('imports');
  test(`${name}: ${imports ? 'imports' : 'refused'}, as the app does`, async () => {
    const reading = readPacket(load(new URL(name, examples)), { fileName: name });
    if (imports) {
      const result = await reading;
      assert.ok(result.margins.length + result.textMargins.length > 0);
    } else {
      await assert.rejects(reading, (error: unknown) => {
        assert.ok(error instanceof PacketError, String(error));
        assert.equal(error.message, PACKET_MESSAGES[error.outcome]);
        return true;
      });
    }
  });
}

test('a packet changed after it was exported is refused by its digest, before anything else reads the change (#7266)', async () => {
  const entries = await readZip(load(webWritten), { totalBytes: Infinity, compressionRatio: Infinity, entryBytes: () => Infinity });
  assert.ok(entries.has('preview.md'));
  const files = [...entries].map(([path, data]) => ({ path, data: path === 'preview.md' ? new Uint8Array([...data, 10]) : data, deflate: false }));
  await assert.rejects(readPacket(await writeZip(files)), { detail: 'the packet changed after it was exported' });
});

test('every example packet is listed in expectations.json', () => {
  const files = readdirSync(examples).filter((f) => f.endsWith('.spokenmargins'));
  assert.deepEqual(files.sort(), Object.keys(expectations).sort());
});

test('the app-made podcast packet reads into timed Margins and its episode', async () => {
  const result = await readPacket(load(new URL('podcast-reference.spokenmargins', examples)));
  assert.equal(result.episode.itemType, 'podcast');
  assert.ok(result.episode.title);
  assert.ok(result.margins.length > 0);
  for (const margin of result.margins) {
    assert.equal(margin.episodeId, `packet:${result.contentDigest}`);
    assert.ok(margin.atSeconds >= 0);
    assert.match(margin.id, /^packet:[0-9a-f]{64}:/);
  }
  assert.equal(result.textMargins.length, 0);
});

test('the app-made article packet reads into text Margins', async () => {
  const result = await readPacket(load(new URL('article-reference.spokenmargins', examples)), { episodeId: 'mine' });
  assert.equal(result.margins.length, 0);
  assert.ok(result.textMargins.length > 0);
  assert.ok(result.textMargins.every((m) => m.text.length > 0));
});

for (const name of readdirSync(kit).filter((f) => f.endsWith('.spokenmargins'))) {
  test(`sharing test kit ${name} imports`, async () => {
    const result = await readPacket(load(new URL(name, kit)));
    if (result.item.itemType === 'podcast') {
      assert.ok(result.margins.length > 0);
      const voiced = result.margins.filter((m) => m.voice);
      for (const margin of voiced) {
        assert.equal(margin.voice?.mimeType, 'audio/mp4');
        assert.ok((margin.voice?.durationSeconds ?? 0) > 0);
      }
    } else {
      assert.ok(result.textMargins.length > 0);
    }
  });
}

test('the Build 34 reply packet reads its reply link', async () => {
  const bytes = load(new URL('Packages/SessionKit/Tests/SessionKitTests/Fixtures/build34-reply-packet.spokenmargins', root));
  const result = await readPacket(bytes);
  const all = [...result.margins, ...result.textMargins];
  assert.ok(all.some((m) => m.replyToId?.startsWith('packet:')));
});

// --- damaged inputs: each refused with one plain message --------------------------------------------------------

async function refusedAs(promise: Promise<unknown>, outcome: string): Promise<void> {
  await assert.rejects(promise, (error: unknown) => {
    assert.ok(error instanceof PacketError, String(error));
    assert.equal(error.outcome, outcome, error.detail);
    assert.equal(error.message, PACKET_MESSAGES[error.outcome as keyof typeof PACKET_MESSAGES]);
    return true;
  });
}

const podcast = (): Uint8Array => load(new URL('podcast-reference.spokenmargins', examples));

test('a truncated zip is damaged', async () => {
  const bytes = podcast();
  await refusedAs(readPacket(bytes.subarray(0, Math.floor(bytes.length / 2))), 'damaged');
});

test('a file with the wrong extension is not a packet', async () => {
  await refusedAs(readPacket(podcast(), { fileName: 'margins.zip' }), 'notAPacket');
  await refusedAs(readPacket(podcast(), { fileName: 'margins.spokenmargins.txt' }), 'notAPacket');
});

test('something that is not a zip is not a packet', async () => {
  await refusedAs(readPacket(new TextEncoder().encode('hello')), 'notAPacket');
});

async function rezip(bytes: Uint8Array, change: (entries: Map<string, Uint8Array>) => void): Promise<Uint8Array> {
  const entries = await readZip(bytes, { totalBytes: Infinity, compressionRatio: Infinity, entryBytes: () => Infinity });
  change(entries);
  return writeZip([...entries].map(([path, data]) => ({ path, data, deflate: !path.startsWith('assets/') })));
}

test('an entry that climbs out of the packet is refused', async () => {
  const bytes = await rezip(podcast(), (entries) => entries.set('../outside.json', new TextEncoder().encode('{}')));
  assert.ok(listZip(bytes).some((e) => e.path === '../outside.json'));
  await refusedAs(readPacket(bytes), 'damaged');
  const absolute = await rezip(podcast(), (entries) => entries.set('/etc/passwd', new Uint8Array([1])));
  await refusedAs(readPacket(absolute), 'damaged');
});

test('an oversized voice asset is too large', async () => {
  const big = new Uint8Array(20 * 1024 * 1024 + 1);
  const bytes = await rezip(podcast(), (entries) => entries.set('assets/audio/huge.m4a', big));
  await refusedAs(readPacket(bytes), 'tooLarge');
});

test('a zip bomb is refused before it inflates', async () => {
  const bomb = new Uint8Array(4 * 1024 * 1024);
  const bytes = await writeZip([{ path: 'artifacts/bomb.json', data: bomb, deflate: true }], Infinity);
  await refusedAs(readPacket(bytes), 'damaged');
});

test('an undeclared extra entry is refused', async () => {
  const bytes = await rezip(podcast(), (entries) => entries.set('artifacts/extra.json', new TextEncoder().encode('{}')));
  await refusedAs(readPacket(bytes), 'damaged');
});

test('a written Margin the sender asked not to be read aloud carries that into the web model (#3445)', async () => {
  const bytes = await writeWritten().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => { records[0].readAloud = false; });
  const result = await readPacket(edited);
  assert.equal(result.margins.length, 2);
  assert.equal(result.margins[0].readAloud, false);
  assert.equal(result.margins[1].readAloud, undefined, 'a Margin without the key is read aloud as before');
  assert.ok(result.margins[0].text, 'the words still come through');
});

test('readAloud true or null leaves a Margin read aloud; another type is refused, as the app does (#3445)', async () => {
  const bytes = await writeWritten().then((w) => w.bytes);
  for (const value of [true, null]) {
    const edited = await withLayer(bytes, (records) => { records[0].readAloud = value; });
    const result = await readPacket(edited);
    assert.equal(result.margins[0].readAloud, undefined, `readAloud ${JSON.stringify(value)}`);
  }
  for (const value of ['false', 0, 1, {}]) {
    const edited = await withLayer(bytes, (records) => { records[0].readAloud = value; });
    await refusedAs(readPacket(edited), 'doesNotMatch');
  }
});

test('readAloud false on a voice Margin is ignored: the sender\'s own voice still plays (#3445)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => { for (const r of records) r.readAloud = false; });
  const result = await readPacket(edited);
  const voices = result.margins.filter((m) => m.voice);
  assert.ok(voices.length > 0 && voiceMargins().length > 0);
  assert.ok(voices.every((m) => m.readAloud === undefined));
});

// #4421: the app anchors a Margin on an article to the article's words, with how far through it the sender was. The
// web has no map from the words to a voice, so it keeps that percent to place the Margin on the voice that plays it.
test('a Margin on an article’s words, with its rough place, comes through whole and waits to be placed (#4421)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => {
    records.forEach((record, i) => {
      record.anchor = { anchorType: 'text', startChar: 10 * i, endChar: 10 * i + 5, exactText: 'a sentence', prefix: 'Before.', suffix: 'After.', roughPercent: 20 + i, machineEvidenceAssetIds: [] };
    });
  });
  const result = await readPacket(edited);
  assert.equal(result.margins.length, 0, 'none has a time of its own');
  assert.equal(result.textMargins.length, result.percentMargins.length, 'every one of them can be placed');
  assert.ok(result.percentMargins.length > 0);
  result.percentMargins.forEach(({ margin, percent }, i) => {
    assert.equal(percent, 20 + i);
    assert.equal(margin.atSeconds, 0);
    assert.match(margin.id, /^packet:[0-9a-f]{64}:/);
  });
  const voiced = result.percentMargins.filter((p) => p.margin.voice);
  assert.ok(voiced.length > 0, 'the sender’s voice clip is kept');
  for (const { margin } of voiced) {
    assert.equal(margin.voice?.mimeType, 'audio/mp4');
    assert.ok((margin.voice?.durationSeconds ?? 0) > 0);
  }
});

test('a Margin on an article’s words with no rough place stays a text Margin only (#4421)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => {
    for (const record of records) record.anchor = { anchorType: 'text', exactText: 'a sentence', machineEvidenceAssetIds: [] };
  });
  const result = await readPacket(edited);
  assert.equal(result.margins.length, 0);
  assert.ok(result.textMargins.length > 0);
  assert.equal(result.percentMargins.length, 0);
});

// #5265: the card a browser shows when it can't play a text's Margins lists every one of them, with its voice, its
// words and the quote it sits on, whether or not it carries a rough place. `percentMargins` doesn't move.
test('every Margin on the words is a page Margin, with its voice, words and quote; percent Margins are unchanged (#5265)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => {
    records.forEach((record, i) => {
      record.anchor = i === 0
        ? { anchorType: 'text', exactText: 'the quoted sentence', prefix: 'Words before.', roughPercent: 40, machineEvidenceAssetIds: [] }
        : { anchorType: 'text', prefix: 'Only the words before.', machineEvidenceAssetIds: [] };
    });
  });
  const result = await readPacket(edited);
  assert.ok(result.textMargins.length >= 2, 'the fixture has at least two Margins');
  assert.equal(result.pageMargins.length, result.textMargins.length, 'every text Margin is listed');
  const [first, second] = result.pageMargins;
  assert.equal(first.percent, 40);
  assert.equal(first.quote, 'the quoted sentence');
  assert.equal(first.margin.leadIn, 'Words before.');
  assert.equal(second.percent, undefined, 'one with no rough place is listed too');
  assert.equal(second.quote, undefined);
  assert.equal(second.margin.leadIn, 'Only the words before.');
  assert.equal(second.margin.atSeconds, 0);
  assert.equal(second.margin.text, result.textMargins[1].text);
  assert.ok(result.pageMargins.some((p) => p.margin.voice && p.margin.voice.durationSeconds > 0), 'the voice clip is kept');
  // Only the one with a place is placed by percent, exactly as before.
  assert.deepEqual(result.percentMargins.map((p) => p.percent), [40]);
  assert.equal(result.percentMargins[0].margin, first.margin);
});

test('a timed Margin is never a page Margin (#5265)', async () => {
  const timed = await readPacket(podcast());
  assert.equal(timed.pageMargins.length, 0);
  assert.ok(timed.margins.length > 0);
});

test('a timed Margin is never a percent Margin, and a text anchor’s own percent beats the item length (#4421)', async () => {
  const timed = await readPacket(podcast());
  assert.equal(timed.percentMargins.length, 0);
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => {
    for (const record of records) record.anchor = { anchorType: 'text', exactText: 'x', roughPercent: 50, machineEvidenceAssetIds: [] };
  });
  const result = await readPacket(edited);
  assert.ok(result.percentMargins.every((p) => p.percent === 50 && p.margin.atSeconds === 0));
});

test('a Margin\u2019s leadInMs comes through in seconds; absent or null means the usual run-up (#4171)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, (records) => { records[0].leadInMs = 60_000; if (records[1]) records[1].leadInMs = null; });
  const result = await readPacket(edited);
  assert.equal(result.margins[0].leadInSeconds, 60);
  if (result.margins[1]) assert.equal(result.margins[1].leadInSeconds, undefined, 'null is no length');
  const plain = await readPacket(bytes);
  assert.equal(plain.margins[0].leadInSeconds, undefined, 'a Margin without the key keeps each run-up\u2019s own length');
});

test('leadInMs is clamped to 0-300000 ms, and 0 stays 0 (#4171)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const rows: Array<[number, number]> = [[0, 0], [5_000, 5], [300_000, 300], [300_001, 300], [9_000_000, 300], [-1, 0], [-9_000, 0]];
  for (const [ms, seconds] of rows) {
    const edited = await withLayer(bytes, (records) => { records[0].leadInMs = ms; });
    const result = await readPacket(edited);
    assert.equal(result.margins[0].leadInSeconds, seconds, `leadInMs ${ms}`);
  }
});

test('leadInMs of another type is refused, as the app does (#4171)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  for (const value of ['60000', true, false, 1.5, {}, [60000]]) {
    const edited = await withLayer(bytes, (records) => { records[0].leadInMs = value; });
    await refusedAs(readPacket(edited), 'doesNotMatch');
  }
});

test('the corpus packet with leadInMs 60000 imports with a minute of run-up (#4171)', async () => {
  const bytes = new Uint8Array(readFileSync(new URL('../../../Contracts/examples/packets/lead-in-per-margin.spokenmargins', import.meta.url)));
  const result = await readPacket(bytes);
  assert.ok(result.margins.some((m) => m.leadInSeconds === 60) || result.percentMargins.some((m) => m.margin.leadInSeconds === 60));
});

test('a podcast packet puts the sender\u2019s copy length on each timed Margin, and only a usable one (#4614)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const edited = await withLayer(bytes, () => {}, (manifest) => { (manifest.item as { durationMs: number }).durationMs = 1_946_018; });
  const result = await readPacket(edited);
  assert.ok(result.margins.length > 0);
  for (const margin of result.margins) assert.equal(margin.copyLengthSeconds, 1946.018);
  for (const bad of [undefined, 0]) {
    const other = await withLayer(bytes, () => {}, (manifest) => {
      const item = manifest.item as { durationMs?: number };
      if (bad === undefined) delete item.durationMs; else item.durationMs = bad;
    });
    const read = await readPacket(other);
    for (const margin of read.margins) assert.equal(margin.copyLengthSeconds, undefined, `durationMs ${bad}`);
  }
});

test('a percent Margin never carries a copy length, even when the packet has one (#4614)', async () => {
  const bytes = await writeVoice().then((w) => w.bytes);
  const percent = await withLayer(bytes, (records) => {
    for (const record of records) record.anchor = { anchorType: 'text', exactText: 'x', roughPercent: 50, machineEvidenceAssetIds: [] };
  }, (manifest) => { (manifest.item as { durationMs: number }).durationMs = 1_946_018; });
  const result = await readPacket(percent);
  assert.ok(result.percentMargins.length > 0);
  for (const { margin } of result.percentMargins) assert.equal(margin.copyLengthSeconds, undefined);
});
