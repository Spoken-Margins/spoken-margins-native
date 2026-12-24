import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { PacketError } from './errors.ts';
import { appParent, episode, show, voiceMargins, writeAnswerArticle, writeAnswerNoAddress, writeAnswerNoAddressSecond, writePlaceholder, writeReplyFromShared, writeReplyHolderTitled, writeReplyNamed, writeReplyUnnamed, writeVoice, writeWritten, writtenMargins } from './fixtures.ts';
import { packetMarginId, readPacket } from './read.ts';
import { packetTitle } from './title.ts';
import { conversationId, sharedWords, writePacket } from './write.ts';
import type { Margin } from '../shared/model.ts';
import { voicePlaceholder } from '../shared/placeholder.ts';
import { listZip, readZip } from './zip.ts';

const fixtures = new URL('../../../Contracts/fixtures/web-packets/', import.meta.url);
const load = (name: string): Uint8Array => new Uint8Array(readFileSync(new URL(name, fixtures)));
const unlimited = { totalBytes: Infinity, compressionRatio: Infinity, entryBytes: () => Infinity };

test('the committed web fixtures are what the writer writes now', async () => {
  for (const [name, write] of [
    ['web-written.spokenmargins', writeWritten], ['web-voice.spokenmargins', writeVoice], ['web-voice-placeholder.spokenmargins', writePlaceholder],
    ['web-reply.spokenmargins', writeReplyNamed], ['web-reply-unnamed.spokenmargins', writeReplyUnnamed],
    ['web-reply-from-shared.spokenmargins', writeReplyFromShared], ['web-reply-holder-titled.spokenmargins', writeReplyHolderTitled],
    ['web-answer-no-address.spokenmargins', writeAnswerNoAddress],
    ['web-answer-article.spokenmargins', writeAnswerArticle],
    ['web-answer-no-address-second.spokenmargins', writeAnswerNoAddressSecond],
  ] as const) {
    const committed = await readPacket(load(name));
    const fresh = await write();
    assert.equal(fresh.contentDigest, committed.contentDigest, `${name}: regenerate with node Web/src/packet/fixtures.ts`);
  }
});

test('the web replies to the app\'s packet name its digest, and the conversation artifact is optional (#4107, B2)', async () => {
  const parent = await appParent();
  for (const [name, sender] of [['web-reply.spokenmargins', 'Web fixture'], ['web-reply-unnamed.spokenmargins', undefined]] as const) {
    const files = await readZip(load(name), unlimited);
    const manifest = JSON.parse(new TextDecoder().decode(files.get('manifest.json')));
    assert.deepEqual(manifest.requiredCapabilities, ['spoken-margins.commentary-layer.v1'], `${name}: a reply needs no new capability`);
    const conversation = manifest.artifacts.find((a: { kind: string }) => a.kind === 'conversation');
    assert.equal(conversation?.required, false, `${name}: an older build reads the replies as plain Margins`);
    assert.equal(manifest.senderDisplayLabel, sender, name);
    const replies = JSON.parse(new TextDecoder().decode(files.get('artifacts/margin-conversation.json'))).replies;
    assert.deepEqual(replies.map((r: { packageScopedId: string }) => r.packageScopedId), ['margin-0001', 'margin-0002']);
    for (const reply of replies) {
      assert.equal(reply.parentPackageDigest, parent.contentDigest, `${name}: names the packet Ana's app wrote`);
      assert.equal(reply.parentPackageScopedId, 'a-1');
    }
  }
});

test('a written-only packet round-trips through the reader', async () => {
  const written = await writeWritten();
  const read = await readPacket(written.bytes, { fileName: written.fileName, episodeId: episode.id });
  assert.equal(written.fileName, 'Episode-1-example-episode.spokenmargins');
  assert.deepEqual(read.margins.map((m) => [m.atSeconds, m.text, m.author]), [
    [65, 'A written Margin from the web, 1:05 in.', 'Web fixture'],
    [600.4, 'Another at ten minutes.', 'Web fixture'],
  ]);
  assert.equal(read.episode.guid, episode.guid);
  assert.equal(read.episode.audioUrl, episode.audioUrl);
  assert.equal(read.episode.pageUrl, episode.pageUrl);
  assert.equal(read.episode.showTitle, show.title);
  assert.equal(read.episode.durationSeconds, 1800);
  assert.equal(read.item.itemType, 'podcast');
});

test('the archive is laid out as the app writes it', async () => {
  const { bytes } = await writeVoice();
  const entries = listZip(bytes);
  assert.deepEqual(entries.map((e) => e.path), [
    'manifest.json', 'preview.md', 'artifacts/commentary-layer.json', 'assets/audio/margin-0002-original.m4a',
  ]);
  assert.deepEqual(entries.map((e) => e.method), [8, 8, 8, 0]);
  const files = await readZip(bytes, unlimited);
  const manifest = JSON.parse(new TextDecoder().decode(files.get('manifest.json')));
  assert.equal(manifest.itemTransport.kind, 'reference');
  assert.deepEqual(manifest.requiredCapabilities, ['spoken-margins.commentary-layer.v1']);
  assert.match(manifest.createdAt, /^2026-10-30T12:00:00\.000Z$/);
  const layer = JSON.parse(new TextDecoder().decode(files.get('artifacts/commentary-layer.json')));
  assert.deepEqual(layer.interjections[1].anchor, { anchorType: 'media', machineEvidenceAssetIds: [], mediaTimeMs: 125250, roughPercent: 6 });
  assert.equal(layer.interjections[1].createdAt, '2026-10-30T11:02:00Z');
});

test('a voice Margin travels as a plain AAC m4a with its length', async () => {
  const read = await readPacket((await writeVoice()).bytes);
  const voiced = read.margins.find((m) => m.voice);
  assert.ok(voiced?.voice);
  assert.equal(voiced.voice.mimeType, 'audio/mp4');
  assert.ok(Math.abs(voiced.voice.durationSeconds - 2.97) < 0.05, String(voiced.voice.durationSeconds));
  const m4a = new Uint8Array(await voiced.voice.blob.arrayBuffer());
  assert.equal(String.fromCharCode(...m4a.subarray(8, 12)), 'M4A ');
  assert.equal(voiced.text, 'This is a web Margin, recorded for the packet test.');
});

test('a voice Margin with no words travels with placeholder words in its transcript (#3025)', async () => {
  const [text, voice] = voiceMargins();
  for (const words of ['  ', undefined]) {
    const written = await writePacket(episode, [text, { ...voice, text: words }]);
    assert.deepEqual(written.included, [text.id, voice.id]);
    assert.deepEqual(written.leftOut, []);
    assert.equal(written.notice, undefined);
    const read = await readPacket(written.bytes);
    const voiced = read.margins.find((m) => m.voice);
    assert.ok(voiced?.voice, 'the voice audio travels');
    const expected = voicePlaceholder({ atSeconds: voice.atSeconds, title: episode.title, recordedAt: new Date(voice.createdAt) });
    assert.equal(voiced.text, expected);
    assert.match(expected, /^Voice Margin at 2:05 in “Episode 1 \(example episode\)”, recorded \d{1,2} Oct 2026$/);
  }
  // A packet of only that Margin is written too, rather than refused.
  const alone = await writePacket(episode, [{ ...voice, text: undefined }]);
  assert.deepEqual(alone.included, [voice.id]);
  // No new key: the record and its representation have the same keys as a voice Margin with its own words.
  const firstRecord = async (bytes: Uint8Array) => {
    const files = await readZip(bytes, unlimited);
    return JSON.parse(new TextDecoder().decode(files.get('artifacts/commentary-layer.json'))).interjections[0];
  };
  const keys = (record: Record<string, unknown>): string[] => Object.keys(record).sort();
  const own = await firstRecord((await writePacket(episode, [voice])).bytes);
  const placed = await firstRecord(alone.bytes);
  assert.deepEqual(keys(placed), keys(own));
  assert.deepEqual(keys(placed.representations[0]), keys(own.representations[0]));
  assert.equal(placed.representations[0].kind, 'original_audio_and_text');
});

test('a voice Margin keeps its own words over the placeholder', () => {
  const [, voice] = voiceMargins();
  assert.equal(sharedWords(voice, episode.title), 'This is a web Margin, recorded for the packet test.');
  assert.equal(sharedWords({ ...voice, text: '  Mine.  ' }, episode.title), 'Mine.');
  assert.equal(sharedWords({ ...writtenMargins()[0], text: ' ' }, episode.title), '', 'a written Margin gets no placeholder');
});

test('a written Margin with no words is still left out with the app notice', async () => {
  const [text] = voiceMargins();
  const empty = { ...writtenMargins()[0], id: 'empty', text: '  ' };
  const written = await writePacket(episode, [text, empty]);
  assert.deepEqual(written.included, [text.id]);
  assert.deepEqual(written.leftOut, ['empty']);
  assert.equal(written.notice, "1 Margin has no transcript and wasn't included.");
  await assert.rejects(writePacket(episode, [{ ...empty, text: undefined }]), (error: unknown) =>
    error instanceof PacketError && error.outcome === 'cannotShare');
});

test('Opus voice is never written', async () => {
  const opus = readFileSync(new URL('audio/voice-opus.mp4', fixtures));
  const margin = { ...writtenMargins()[0], voice: { blob: new Blob([opus]), mimeType: 'audio/mp4', durationSeconds: 1 } };
  await assert.rejects(writePacket(episode, [margin]), (error: unknown) => error instanceof PacketError && error.outcome === 'cannotShare');
});

test('without a public link the item travels as recipient-supplied', async () => {
  const privateEpisode = { ...episode, pageUrl: undefined, audioUrl: 'https://www.patreon.com/file?h=1&i=2' };
  const read = await readPacket((await writePacket(privateEpisode, writtenMargins())).bytes);
  assert.equal(read.item.canonicalURL, undefined);
  assert.equal(read.item.enclosureURL, undefined);
  assert.equal(read.episode.guid, episode.guid);
});

test('a packet never carries the show\'s feed link, and a private feed\'s episode sends no audio link (#6555)', async () => {
  const feeds = { public: 'https://feeds.transistor.fm/the-caffeine-show', private: 'https://subscribers.transistor.fm/db5ca9723b4f91' };
  const noPage = { ...episode, pageUrl: episode.audioUrl };
  for (const [name, feedUrl, sent, page, audio] of [
    ['public feed', feeds.public, episode, episode.pageUrl, episode.audioUrl],
    ['private feed', feeds.private, episode, episode.pageUrl, undefined],
    ['public feed, the audio stands in for the page', feeds.public, noPage, episode.audioUrl, episode.audioUrl],
    ['private feed, the audio stands in for the page', feeds.private, noPage, undefined, undefined],
  ] as const) {
    const { bytes } = await writePacket(sent, writtenMargins(), { show: { ...show, feedUrl } });
    const files = await readZip(bytes, unlimited);
    for (const [path, data] of files) assert.ok(!new TextDecoder().decode(data).includes('transistor.fm'), `${name}: ${path} names the feed`);
    const { item } = await readPacket(bytes);
    assert.deepEqual([item.source, item.canonicalURL, item.enclosureURL], [undefined, page, audio], name);
    assert.deepEqual([item.episodeGUID, item.showTitle], [episode.guid, show.title], `${name}: the friend still matches the episode`);
    const manifest = JSON.parse(new TextDecoder().decode(files.get('manifest.json')));
    assert.equal(manifest.itemTransport.kind, page ? 'reference' : 'recipient_supplied', name);
    assert.deepEqual(manifest.requiredCapabilities, ['spoken-margins.commentary-layer.v1'], name);
  }
});

test('a reply to an imported Margin carries its link, which reads back', async () => {
  const parent = await readPacket(load('web-written.spokenmargins'));
  const parentId = parent.margins[0].id;
  const reply = { ...writtenMargins()[1], id: 'r1', replyToId: parentId };
  const read = await readPacket((await writePacket(episode, [writtenMargins()[0], reply])).bytes);
  assert.equal(read.margins[1].replyToId, parentId);
  assert.equal(read.margins[0].replyToId, undefined);
  assert.equal(parentId, packetMarginId(parent.contentDigest, 'margin-0001'));
});

test('a reply to a reply stays in the conversation of its parent (Build 34 reply packet)', async () => {
  const bytes = new Uint8Array(readFileSync(new URL('../../../Packages/SessionKit/Tests/SessionKitTests/Fixtures/build34-reply-packet.spokenmargins', import.meta.url)));
  const parent = await readPacket(bytes);
  const [parentId, thread] = Object.entries(parent.conversationIds)[0];
  const reply = { ...writtenMargins()[0], replyToId: parentId };
  const written = await writePacket(episode, [reply], { conversationIds: parent.conversationIds });
  const files = await readZip(written.bytes, unlimited);
  const conversation = JSON.parse(new TextDecoder().decode(files.get('artifacts/margin-conversation.json')));
  assert.equal(conversation.replies[0].conversationId, thread);
});

test('a reply to a Margin that starts a conversation gets the id the app derives', async () => {
  // MarginConversation.swift conversationId(rootedAt:), worked by hand with shasum for "<64 zeros>\nmargin-0001".
  const digest = '0'.repeat(64);
  assert.equal(await conversationId(digest, 'margin-0001'), 'conversation-d6f8e22049d6b209862922cb12c73972');
});

test('more than 50 Margins is refused', async () => {
  const many = Array.from({ length: 51 }, (_, i) => ({ ...writtenMargins()[0], id: `m${i}`, atSeconds: i }));
  await assert.rejects(writePacket(episode, many), (error: unknown) => error instanceof PacketError && error.outcome === 'cannotShare');
});

test('a starred Margin writes the very bytes an unstarred one does: a star never enters a packet (#4172)', async () => {
  const pinned = { packageId: 'package-star-check', createdAt: new Date('2026-11-13T12:00:00.000Z') };
  const plain = writtenMargins();
  const starred = plain.map((m) => ({ ...m, starred: true as const }));
  const a = await writePacket(episode, plain, pinned);
  const b = await writePacket(episode, starred, pinned);
  assert.deepEqual(b.bytes, a.bytes);
  assert.equal(b.contentDigest, a.contentDigest);
});

test('heard and the lead-in text write the very bytes a Margin without them does: neither enters a packet (part of #3216)', async () => {
  const pinned = { packageId: 'package-heard-check', createdAt: new Date('2026-11-17T12:00:00.000Z') };
  const plain = writtenMargins();
  const marked = plain.map((m) => ({ ...m, heard: true as const, leadIn: 'the words just before it' }));
  const a = await writePacket(episode, plain, pinned);
  const b = await writePacket(episode, marked, pinned);
  assert.deepEqual(b.bytes, a.bytes);
  assert.equal(b.contentDigest, a.contentDigest);
});

const written = async (margins: Margin[]) => {
  const { bytes } = await writePacket(episode, margins, { show, sender: 'Web fixture', packageId: 'package-copy-length', createdAt: new Date('2026-11-22T12:00:00.000Z') });
  const files = await readZip(bytes, unlimited);
  const manifest = JSON.parse(new TextDecoder().decode(files.get('manifest.json')));
  const layer = JSON.parse(new TextDecoder().decode(files.get('artifacts/commentary-layer.json')));
  return { bytes, manifest, percents: layer.interjections.map((i: { anchor: { roughPercent?: number } }) => i.anchor.roughPercent) };
};
const own = (id: string, atSeconds: number, createdAt: string, copyLengthSeconds?: number): Margin => ({
  id, episodeId: episode.id, atSeconds, createdAt, text: `Margin ${id}.`, ...(copyLengthSeconds !== undefined && { copyLengthSeconds }),
});

test('a Margin’s copyLengthSeconds never becomes its own key: the packet carries it only as the item’s durationMs (#4175)', async () => {
  const { bytes } = await written([own('a', 60, '2026-11-22T10:00:00Z', 1946.018)]);
  const entries = await readZip(bytes, unlimited);
  for (const [path, data] of entries) assert.equal(/copyLength/i.test(new TextDecoder().decode(data)), false, path);
});

test('the packet’s durationMs is the copy length of the newest own Margin that has one, else the episode’s (#4175)', async () => {
  // Two loads: an older Margin on a 1913 s copy, a newer one on a 1946.018 s copy.
  const two = await written([own('old', 600, '2026-11-22T10:00:00Z', 1913), own('new', 1200, '2026-11-22T11:00:00Z', 1946.018)]);
  assert.equal(two.manifest.item.durationMs, 1946018);
  // The order the Margins arrive in does not matter, and an unmeasured newer Margin does not hide a measured older one.
  const reordered = await written([own('new', 1200, '2026-11-22T11:00:00Z'), own('old', 600, '2026-11-22T10:00:00Z', 1913)]);
  assert.equal(reordered.manifest.item.durationMs, 1913000);
  // None measured: the episode's own length, as before.
  const none = await written([own('a', 600, '2026-11-22T10:00:00Z')]);
  assert.equal(none.manifest.item.durationMs, 1_800_000);
  // The packet reads back with each timed Margin carrying that length.
  const back = await readPacket(two.bytes, { episodeId: episode.id });
  for (const m of back.margins) assert.equal(m.copyLengthSeconds, 1946.018);
});

test('each Margin’s roughPercent is of the copy it was made on, else of the packet’s length (#4175)', async () => {
  // 600 s is 31% of 1913 s but 30% of 1946.018 s; the unmeasured one uses the packet's 1946.018 s.
  const result = await written([own('old', 600, '2026-11-22T10:00:00Z', 1913), own('new', 600, '2026-11-22T11:00:00Z', 1946.018), own('bare', 600, '2026-11-22T11:30:00Z')]);
  assert.deepEqual(result.percents, [31, 30, 30]);
});

test('a friend’s Margin, a Margin with no words and a bad length never set the packet’s length (#4175)', async () => {
  const friend: Margin = { ...own('friend', 300, '2026-11-22T12:00:00Z', 9999), author: 'Cole' };
  const wordless: Margin = { ...own('empty', 400, '2026-11-22T13:00:00Z', 7777), text: '' };
  const result = await written([own('mine', 600, '2026-11-22T10:00:00Z', 1913), friend, wordless]);
  assert.equal(result.manifest.item.durationMs, 1913000);
  for (const bad of [0, -5, Number.NaN, Number.POSITIVE_INFINITY]) {
    const ignored = await written([own('mine', 600, '2026-11-22T10:00:00Z', bad)]);
    assert.equal(ignored.manifest.item.durationMs, 1_800_000, `copyLengthSeconds ${bad}`);
  }
});

test('the newest own Margin’s length wins whatever order they arrive in: a tie goes to the later id (#4175)', async () => {
  const a = own('a', 100, '2026-11-22T10:00:00Z', 1913);
  const b = own('b', 200, '2026-11-22T10:00:00Z', 1946.018);
  assert.equal((await written([a, b])).manifest.item.durationMs, 1946018);
  assert.equal((await written([b, a])).manifest.item.durationMs, 1946018);
});

test('an episode whose title is over 500 characters shares, cut by the app\'s rule, and reads back (#6455)', async () => {
  const titles = [
    `${'A very long episode title '.repeat(25)}end`,
    'e\u0301'.repeat(600),
    '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}'.repeat(600),
    ' \t'.repeat(300),
  ];
  for (const title of titles) {
    const written = await writePacket({ ...episode, title }, writtenMargins(), { show, sender: 'Web fixture', packageId: 'package-long-title', createdAt: new Date('2026-10-30T12:00:00.000Z') });
    const read = await readPacket(written.bytes, { fileName: written.fileName, episodeId: episode.id });
    assert.equal(read.item.title, packetTitle(title.trim()));
    assert.ok([...read.item.title].length <= 500, 'at most 500 code points, the schema\'s count');
    assert.equal(read.margins.length, 2);
  }
});

test('an episode title of 500 characters is sent exactly as before', async () => {
  const title = 'a'.repeat(500);
  const written = await writePacket({ ...episode, title }, writtenMargins(), { show, sender: 'Web fixture', packageId: 'package-500-title', createdAt: new Date('2026-10-30T12:00:00.000Z') });
  const read = await readPacket(written.bytes, { fileName: written.fileName, episodeId: episode.id });
  assert.equal(read.item.title, title);
});
