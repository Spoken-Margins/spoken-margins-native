// A friend's Margins never leave this browser under the listener's name (#6183): not through Share's "Save as a file"
// when there is no reply offer or starred list, and not through a backup and its restore. Each test writes the real
// packet and reads the bytes back with the real packet reader, because the packet has one sender for every Margin in it.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { episode, show } from '../../packet/fixtures.ts';
import { packetMarginId, readPacket } from '../../packet/read.ts';
import { writePacket } from '../../packet/write.ts';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { buildBackup, byAuthor, packetsToOpen, type WritePacket } from './backup.ts';
import { placeImport, unnamedAuthorFor } from './import.ts';
import { marginsToShare, ONLY_FRIEND_MARGINS, replyBackOffer, starredShareList, whyNotShared } from './reply-back.ts';

const fixtures = new URL('../../../../Contracts/fixtures/web-packets/', import.meta.url);
const recorded = readFileSync(new URL('audio/voice-fragmented.mp4', fixtures));
const MAYA_PACKET = 'c'.repeat(64);

/** Maya's voice Margin as opening her packet stores it: a packet id, her name as the author, real AAC. */
const mayaVoice = (): Margin => ({
  id: packetMarginId(MAYA_PACKET, 'm1'), episodeId: episode.id, atSeconds: 120, createdAt: '2026-12-10T10:00:00Z', text: 'Maya says listen here.',
  author: 'Maya', voice: { blob: new Blob([recorded], { type: 'audio/mp4' }), mimeType: 'audio/mp4', durationSeconds: 2.9 },
});
/** A Margin of Robin's own, made before Maya's packet was opened. */
const robinOlder = (): Margin => ({ id: 'robin-1', episodeId: episode.id, atSeconds: 60, createdAt: '2026-12-01T10:00:00Z', text: 'Robin\'s own note.' });

/** What Share writes for an episode with no ticks changed, as ShareMargins computes it. */
function shareNow(margins: Margin[]): Margin[] {
  const offer = replyBackOffer(margins);
  const starred = starredShareList(margins);
  return marginsToShare(margins, offer, starred, new Set());
}

/** The real writer, as services.ts wires it: the fourth argument is the packet's sender. */
const write: WritePacket = async (ep: Episode, margins: readonly Margin[], sh?: Show, sender?: string) => {
  const written = await writePacket(ep, margins, { ...(sh && { show: sh }), ...(sender && { sender }) });
  return { bytes: written.bytes, fileName: written.fileName, mimeType: written.mimeType, contentDigest: written.contentDigest, included: written.included };
};

test('only a friend\'s voice Margin on the episode: Save as a file writes nothing and says why, in the app\'s words', async () => {
  const margins = [mayaVoice()];
  assert.equal(replyBackOffer(margins), undefined, 'no Margin of Robin\'s own: no offer');
  const toWrite = shareNow(margins);
  assert.deepEqual(toWrite, [], 'Maya\'s Margin is never written');
  assert.equal(whyNotShared(undefined, toWrite.length, margins), ONLY_FRIEND_MARGINS);
  // The words are the iPhone app's (ItemShareStart.onlyFriendMarginsMessage), not the web's own.
  const swift = readFileSync(new URL('../../../../Packages/SessionKit/Sources/SessionKit/ItemShareStart.swift', import.meta.url), 'utf8');
  assert.ok(swift.includes(ONLY_FRIEND_MARGINS), 'same sentence as the app');
});

test('no Margins at all keeps "nothing to share yet"', () => {
  assert.equal(whyNotShared(undefined, 0, []), 'There is nothing to share yet.');
});

test('a friend\'s voice Margin and an older Margin of the listener\'s own: the file holds only the listener\'s, with no voice of Maya\'s', async () => {
  const margins = [mayaVoice(), robinOlder()];
  assert.equal(replyBackOffer(margins), undefined, 'Robin\'s Margin is older than Maya\'s: no offer');
  const toWrite = shareNow(margins);
  assert.deepEqual(toWrite.map((m) => m.id), ['robin-1']);
  assert.equal(whyNotShared(undefined, toWrite.length, margins), undefined);
  const written = await writePacket(episode, toWrite, { show, sender: 'Robin' });
  const read = await readPacket(written.bytes);
  assert.equal(read.sender, 'Robin');
  assert.deepEqual(read.margins.map((m) => m.text), ['Robin\'s own note.']);
  assert.equal(read.margins.some((m) => m.voice !== undefined), false, 'Maya\'s voice is not in Robin\'s file');
});

test('byAuthor keeps the listener\'s own first and gives each friend, and a blank-named friend, a group of their own', () => {
  const blank: Margin = { ...mayaVoice(), id: 'x', author: ' ' };
  const groups = byAuthor([mayaVoice(), robinOlder(), blank]);
  assert.deepEqual(groups.map(([sender, list]) => [sender, list.length]), [[undefined, 1], ['Maya', 1], ['Your friend', 1]]);
  assert.deepEqual(byAuthor([mayaVoice()]).map(([sender]) => sender), ['Maya'], 'no empty group for the listener');
});

test('backup and restore of a mixed episode keep Maya\'s Margin hers, and Save as a file afterwards writes only Robin\'s', async () => {
  const backup = await buildBackup({ episodes: [episode], shows: [show], margins: [mayaVoice(), robinOlder()] }, write);
  assert.equal(backup.inPackets, 2);
  assert.deepEqual(backup.failed, []);

  // Restore into an empty browser, packet by packet, as import.tsx does for Restore a backup.
  let shows: Show[] = [];
  let episodes: Episode[] = [];
  let stored: Margin[] = [];
  const packets = await packetsToOpen(backup.file!.bytes, backup.file!.name);
  assert.equal(packets.length, 2, 'one packet per author');
  for (const packet of packets) {
    assert.equal(packet.archived, true);
    const read = await readPacket(packet.bytes);
    const placed = placeImport(read, shows, episodes, '2026-12-14T00:00:00Z', stored, { unnamedAuthor: unnamedAuthorFor('backup'), backup: true });
    if (placed.show) shows = [...shows, placed.show];
    if (placed.newEpisode) episodes = [...episodes.filter((e) => e.id !== placed.episode.id), placed.episode];
    stored = [...stored, ...placed.margins];
  }
  assert.equal(episodes.length, 1, 'both packets land on one episode');
  const maya = stored.find((m) => m.text === 'Maya says listen here.');
  const robin = stored.find((m) => m.text === 'Robin\'s own note.');
  assert.equal(maya?.author, 'Maya', 'restored, Maya\'s Margin is still hers');
  assert.ok(maya?.voice, 'with her voice');
  assert.equal(robin?.author, undefined, 'Robin\'s own stays unsigned');

  const toWrite = shareNow(stored);
  assert.deepEqual(toWrite.map((m) => m.text), ['Robin\'s own note.']);
  const read = await readPacket((await writePacket(episodes[0]!, toWrite, { sender: 'Robin' })).bytes);
  assert.deepEqual(read.margins.map((m) => m.text), ['Robin\'s own note.']);
  assert.equal(read.margins.some((m) => m.voice !== undefined), false);
});
