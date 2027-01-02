import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { PacketError } from '../../packet/errors.ts';
import { episode, show, writtenMargins } from '../../packet/fixtures.ts';
import { readPacket } from '../../packet/read.ts';
import { writePacket } from '../../packet/write.ts';
import { listZip, readZip, writeZip } from '../../packet/zip.ts';
import { placeImport, unnamedAuthorFor } from './import.ts';
import type { Episode, Margin } from '../../shared/model.ts';
import { voicePlaceholder } from '../../shared/placeholder.ts';
import { backupSource, backupSummary, buildBackup, withMissing, isBackupArchive, MARGINS_PER_PACKET, packetsInBackup, packetsToOpen, uniqueName, type WritePacket } from './backup.ts';

const fixtures = new URL('../../../../Contracts/fixtures/web-packets/', import.meta.url);

/** The real writer, pinned the way the committed fixtures were written, so digests compare. */
const write: WritePacket = async (ep, margins, sh) => {
  const written = await writePacket(ep, margins, {
    ...(sh && { show: sh }),
    sender: 'Web fixture',
    packageId: 'package-web-fixture-written',
    createdAt: new Date('2026-10-30T12:00:00.000Z'),
  });
  return { bytes: written.bytes, fileName: written.fileName, mimeType: written.mimeType, contentDigest: written.contentDigest, included: written.included, ...(written.notice && { notice: written.notice }) };
};

const second: Episode = { ...episode, id: 'episode-two', title: 'Episode 2', guid: 'example-episode-guid-2', audioUrl: 'https://example.com/podcast/episode-2.mp3' };
const recorded = readFileSync(new URL('audio/voice-fragmented.mp4', fixtures));
/** A voice Margin with no words: real AAC, as every web recording is. */
const voiceOnly = (id: string, episodeId: string, at: number): Margin => ({
  id, episodeId, atSeconds: at, createdAt: '2026-10-30T11:00:00Z',
  voice: { blob: new Blob([recorded], { type: 'audio/mp4' }), mimeType: 'audio/mp4', durationSeconds: 2.9 },
});
const unlimited = { totalBytes: Infinity, compressionRatio: Infinity, entryBytes: () => Infinity };
const describe = (error: unknown) => (error instanceof Error ? error.message : String(error));

test('one episode backs up as a .zip holding the very packet the iPhone app’s import test reads (#4226)', async () => {
  const result = await buildBackup({ episodes: [episode], shows: [show], margins: writtenMargins() }, write, new Date(2026, 9, 30));
  assert.equal(result.file?.name, 'Spoken-Margins-backup-2026-10-30.zip');
  assert.equal(result.file?.mimeType, 'application/zip');
  assert.deepEqual(listZip(result.file!.bytes).map((e) => e.path), ['Episode-1-example-episode.spokenmargins']);
  // packetsToOpen says it came out of a .zip; only Restore a backup makes it the listener's own.
  const opened = await packetsToOpen(result.file!.bytes, result.file!.name);
  assert.deepEqual(opened.map((p) => [p.name, p.archived]), [['Episode-1-example-episode.spokenmargins', true]]);
  // web-written.spokenmargins is what SessionKit's WebPacketImportTests opens through the app's reader, the
  // check that Builds 32 and 34 import web packets. Same content digest: the same packet.
  const committed = await readPacket(new Uint8Array(readFileSync(new URL('web-written.spokenmargins', fixtures))));
  const backedUp = await readPacket(opened[0]!.bytes);
  assert.equal(backedUp.contentDigest, committed.contentDigest);
  assert.deepEqual(backupSummary(result, describe), { text: 'Backed up 2 Margins from 1 episode as Spoken-Margins-backup-2026-10-30.zip.', problem: false });
});

test('several episodes, a voice Margin with no words and a long episode go in one zip, nothing dropped', async () => {
  const many: Margin[] = Array.from({ length: MARGINS_PER_PACKET + 3 }, (_, i) => ({
    id: `n${i}`, episodeId: second.id, atSeconds: i * 10, createdAt: '2026-10-30T11:00:00Z', text: `Margin ${i}`,
  }));
  const margins = [...writtenMargins(), voiceOnly('v-a', episode.id, 75), ...many];
  const result = await buildBackup({ episodes: [episode, second], shows: [show], margins }, write, new Date(2026, 9, 30, 21, 5));
  assert.equal(result.file?.name, 'Spoken-Margins-backup-2026-10-30.zip');
  assert.equal(result.file?.mimeType, 'application/zip');
  assert.deepEqual(listZip(result.file!.bytes).map((e) => e.path), [
    'Episode-1-example-episode.spokenmargins',
    'Episode-2.spokenmargins',
    'Episode-2-2.spokenmargins',
  ]);
  assert.equal(result.inPackets, 3 + MARGINS_PER_PACKET + 3);
  assert.equal(result.episodes, 2);

  // Every packet in it opens, and between them they hold every Margin once, the voice one with placeholder words.
  const packets = await packetsInBackup(result.file!.bytes);
  assert.deepEqual(packets.map((p) => p.name), ['Episode-1-example-episode.spokenmargins', 'Episode-2.spokenmargins', 'Episode-2-2.spokenmargins']);
  const texts: string[] = [];
  for (const packet of packets) texts.push(...(await readPacket(packet.bytes)).margins.map((m) => m.text ?? ''));
  assert.equal(texts.length, result.inPackets);
  assert.equal(new Set(texts).size, texts.length);
  assert.ok(texts.includes(voicePlaceholder({ atSeconds: 75, title: episode.title, recordedAt: new Date('2026-10-30T11:00:00Z') })));

  assert.deepEqual(backupSummary(result, describe), {
    text: 'Backed up 56 Margins from 2 episodes as Spoken-Margins-backup-2026-10-30.zip.',
    problem: false,
  });
});

test('a packet that can’t be written, or a Margin with no episode, is named as not backed up', async () => {
  const failing: WritePacket = async (ep, ms, sh) => {
    if (ep.id === second.id) throw new PacketError('cannotShare', 'title', 'This episode’s title is too long to share.');
    return write(ep, ms, sh);
  };
  const orphan: Margin = { id: 'o', episodeId: 'gone', atSeconds: 1, createdAt: 'T', text: 'Orphan' };
  const margins = [...writtenMargins(), { id: 's', episodeId: second.id, atSeconds: 5, createdAt: 'T', text: 'On two' }, orphan];
  const result = await buildBackup({ episodes: [episode, second], shows: [show], margins }, failing);
  assert.equal(result.inPackets, 2);
  assert.equal(result.unplaced, 1);
  assert.deepEqual(result.failed.map((f) => [f.title, f.margins]), [['Episode 2', 1]]);
  const summary = backupSummary(result, describe);
  assert.equal(summary.problem, true);
  assert.match(summary.text, /1 Margin on “Episode 2” couldn’t be backed up\. This episode’s title is too long to share\./);
  assert.match(summary.text, /1 Margin isn’t linked to an episode in this browser, so it wasn’t backed up\./);
});

test('a Margin the writer leaves out of its packet is counted as not backed up', async () => {
  // The writer trims by Swift's rules; a margin of only a zero-width space passes JavaScript's trim but not Swift's.
  const dropping: WritePacket = async (ep, ms, sh) => {
    const written = await write(ep, ms.slice(0, 1), sh);
    return { ...written, notice: '1 Margin has no transcript and wasn’t included.' };
  };
  const result = await buildBackup({ episodes: [episode], shows: [show], margins: writtenMargins() }, dropping);
  assert.deepEqual(result.failed.map((f) => [f.title, f.margins]), [[episode.title, 1]]);
  assert.equal(backupSummary(result, describe).problem, true);
});

test('nothing to back up says so; voice Margins without words back up as a packet the apps open', async () => {
  const none = await buildBackup({ episodes: [episode], shows: [show], margins: [] }, write);
  assert.equal(none.file, undefined);
  assert.deepEqual(backupSummary(none, describe), { text: 'Nothing was backed up.', problem: true });
  const voices = await buildBackup({ episodes: [episode], shows: [], margins: [voiceOnly('a', episode.id, 3), voiceOnly('b', episode.id, 3)] }, write, new Date(2026, 9, 30));
  assert.equal(voices.file?.name, 'Spoken-Margins-backup-2026-10-30.zip');
  assert.equal(voices.inPackets, 2);
  assert.deepEqual(voices.failed, []);
  const read = await readPacket((await packetsInBackup(voices.file!.bytes))[0]!.bytes);
  assert.equal(read.margins.length, 2);
  assert.ok(read.margins.every((m) => m.voice && m.text?.startsWith('Voice Margin at 0:03 in “Episode 1 (example episode)”, recorded ')));
  assert.deepEqual(backupSummary(voices, describe), { text: 'Backed up 2 Margins from 1 episode as Spoken-Margins-backup-2026-10-30.zip.', problem: false });
});

test('an older backup’s loose voice audio is skipped when reading it', async () => {
  const packet = (await write(episode, writtenMargins(), show)).bytes;
  const zip = await writeZip([
    { path: 'Episode-1-example-episode.spokenmargins', data: packet, deflate: false },
    { path: 'Voice Margins without words/Episode-1-example-episode at 1-15.m4a', data: new Uint8Array(recorded), deflate: false },
  ]);
  assert.deepEqual((await packetsInBackup(zip)).map((p) => p.name), ['Episode-1-example-episode.spokenmargins']);
});

test('names stay unique without regard to case, and only .zip files are read as backups', () => {
  const taken = new Set<string>();
  assert.equal(uniqueName('A.spokenmargins', taken), 'A.spokenmargins');
  assert.equal(uniqueName('a.SPOKENMARGINS', taken), 'a-2.SPOKENMARGINS');
  assert.equal(uniqueName('A.spokenmargins', taken), 'A-3.spokenmargins');
  assert.equal(uniqueName('noext', taken), 'noext');
  assert.equal(uniqueName('noext', taken), 'noext-2');
  assert.equal(isBackupArchive('Spoken-Margins-backup-2026-10-30.ZIP'), true);
  assert.equal(isBackupArchive('Episode.spokenmargins'), false);
  assert.equal(isBackupArchive(undefined), false);
});

test('a backup opens as its packets from every way in, named or not; a packet or other file opens as itself', async () => {
  const two: Margin = { id: 'b1', episodeId: second.id, atSeconds: 4, createdAt: '2026-10-30T11:00:00Z', text: 'Two' };
  const backup = await buildBackup({ episodes: [episode, second], shows: [show], margins: [...writtenMargins(), two] }, write);
  const zip = backup.file!.bytes;
  const names = ['Episode-1-example-episode.spokenmargins', 'Episode-2.spokenmargins'];
  // Picked, dropped or shared to the installed app: the name says it is a backup.
  assert.deepEqual((await packetsToOpen(zip, 'Spoken-Margins-backup-2026-10-30.zip')).map((p) => p.name), names);
  // Opened with the Android app through an opaque content address: no name, so its contents say so.
  assert.deepEqual((await packetsToOpen(zip, undefined)).map((p) => p.name), names);

  assert.ok((await packetsToOpen(zip, undefined)).every((p) => p.archived));
  const bare = (await write(episode, writtenMargins(), show)).bytes;
  for (const name of ['Episode-1.spokenmargins', undefined]) {
    const opened = await packetsToOpen(bare, name);
    assert.equal(opened.length, 1, 'a packet is not a backup, though both are zips');
    assert.equal(opened[0]!.bytes, bare);
    assert.equal(opened[0]!.name, name);
    assert.equal(opened[0]!.archived, false, 'a packet on its own came out of no .zip');
  }
  const junk = new Uint8Array([1, 2, 3]);
  assert.deepEqual(await packetsToOpen(junk, 'x.zip'), [{ name: 'x.zip', bytes: junk, archived: false }]);
  assert.deepEqual(await packetsToOpen(junk, undefined), [{ name: undefined, bytes: junk, archived: false }]);
});

test('a backup never carries the name typed for sharing: the listener\'s own Margins are written with no sender (#4107)', async () => {
  // The same wiring as services.ts: the fourth argument becomes the packet's sender, as it does for Share. Only a friend's
  // Margins are signed, with the friend's name (#6183); the listener's own never are.
  const senders: Array<string | undefined> = [];
  const wired = async (...args: Parameters<WritePacket>) => {
    const [ep, margins, sh, sender] = args;
    senders.push(sender);
    const written = await writePacket(ep, margins, { ...(sh && { show: sh }), ...(sender && { sender }) });
    return { bytes: written.bytes, fileName: written.fileName, mimeType: written.mimeType, contentDigest: written.contentDigest, included: written.included };
  };
  const result = await buildBackup({ episodes: [episode], shows: [show], margins: writtenMargins() }, wired);
  assert.deepEqual(senders, [undefined]);
  assert.equal((await readPacket((await packetsInBackup(result.file!.bytes))[0]!.bytes)).sender, undefined);
});

test('a backup keeps the audio link of a private feed\'s episode, so the restored episode plays; a sent packet leaves it out (#6555)', async () => {
  // The same wiring as Settings.tsx and services.ts: the backup's fifth argument reaches the writer as its purpose.
  const purposes: unknown[] = [];
  const wired: WritePacket = async (ep, margins, sh, sender, purpose) => {
    purposes.push(purpose);
    const written = await writePacket(ep, margins, { ...(sh && { show: sh }), ...(sender && { sender }), ...(purpose && { purpose }) });
    return { bytes: written.bytes, fileName: written.fileName, mimeType: written.mimeType, contentDigest: written.contentDigest, included: written.included };
  };
  const paid = { ...show, feedUrl: 'https://subscribers.transistor.fm/a1b2c3d4e5f6a7' };
  const result = await buildBackup({ episodes: [episode], shows: [paid], margins: writtenMargins() }, wired);
  assert.deepEqual(purposes, ['backup']);
  const restored = await readPacket((await packetsInBackup(result.file!.bytes))[0]!.bytes);
  assert.equal(restored.episode.audioUrl, episode.audioUrl, 'the backup keeps the audio link');
  assert.equal(restored.episode.pageUrl, episode.pageUrl);
  assert.equal(restored.episode.guid, episode.guid);

  const sent = await readPacket((await writePacket(episode, writtenMargins(), { show: paid })).bytes);
  assert.equal(sent.episode.audioUrl, undefined, 'a packet for a friend still leaves it out');
  assert.equal(sent.episode.pageUrl, episode.pageUrl);
});

test('a backup writes every Margin, starred or not, and carries no star: a restored Margin comes back unstarred (#4172)', async () => {
  const margins = writtenMargins().map((m, i) => (i === 0 ? { ...m, starred: true as const } : m));
  const result = await buildBackup({ episodes: [episode], shows: [show], margins }, write);
  assert.equal(result.inPackets, margins.length);
  const plain = await buildBackup({ episodes: [episode], shows: [show], margins: writtenMargins() }, write);
  assert.deepEqual(result.file!.bytes, plain.file!.bytes, 'the same bytes with and without the star');
  const restored = await readPacket((await packetsInBackup(result.file!.bytes))[0]!.bytes);
  assert.equal(restored.margins.length, margins.length);
  for (const m of restored.margins) assert.equal('starred' in m, false);
});

test('a restored backup keeps no copy length: a Margin made on a 1913 s copy never gains the newest Margin’s 1946.018 s (#4175)', async () => {
  const own = (id: string, at: number, createdAt: string, copyLengthSeconds: number): Margin => ({ id, episodeId: episode.id, atSeconds: at, createdAt, text: `Margin ${id}.`, copyLengthSeconds });
  const a = own('a', 600, '2026-11-22T10:00:00Z', 1913);
  const b = own('b', 1200, '2026-11-22T11:00:00Z', 1946.018);
  const backup = await buildBackup({ episodes: [episode], shows: [show], margins: [a, b] }, write);
  const [packet] = await packetsToOpen(backup.file!.bytes, 'Spoken-Margins-backup-2026-11-22.zip');
  const read = await readPacket(packet!.bytes, { episodeId: episode.id });
  // The reader still derives the packet's length for every Margin; the arrival decides whether to keep it.
  const restored = placeImport(read, [show], [episode], undefined, [], { unnamedAuthor: unnamedAuthorFor('backup'), backup: true }).margins;
  assert.deepEqual(restored.map((m) => m.copyLengthSeconds), [undefined, undefined]);
  const again = await writePacket(episode, restored.filter((m) => m.atSeconds === 600), { show, sender: 'Web fixture', packageId: 'package-restore', createdAt: new Date('2026-11-22T12:00:00.000Z') });
  assert.equal(JSON.parse(new TextDecoder().decode((await readZip(again.bytes, unlimited)).get('manifest.json'))).item.durationMs, 1_800_000);
  // A packet opened on its own is a friend's: it keeps the sender's length.
  const friends = placeImport(read, [show], [episode], undefined, [], { unnamedAuthor: unnamedAuthorFor('file') }).margins;
  assert.deepEqual(friends.map((m) => m.copyLengthSeconds), [1946.018, 1946.018]);
});

test('a backup takes its Margins from the store, and keeps an episode the store never kept (#7240)', () => {
  const margin = (id: string, text: string): Margin => ({ id, episodeId: episode.id, atSeconds: 1, createdAt: '2026-12-01T10:00:00Z', text }) as Margin;
  const memory = { shows: [show], episodes: [episode], margins: [margin('a', 'stale words')], library: {}, positions: [], dismissed: {} };
  const stored = { shows: [], episodes: [], margins: [margin('a', 'new words'), margin('b', 'other tab')], library: {}, positions: [], dismissed: {} };
  const source = backupSource(memory, stored);
  assert.deepEqual(source.margins.map((m) => m.text), ['new words', 'other tab']);
  assert.deepEqual(source.episodes, [episode]);
  assert.deepEqual(withMissing(memory, stored).margins.map((m) => m.text), ['stale words', 'other tab']);
});
