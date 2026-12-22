// The look-up after a failed load (#6545): which source is asked, what each answer does, and the feed address a friend's
// packet carries so the look-up has somewhere to go.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode, Margin, Show } from '../../shared/model.ts';
import { readPacket } from '../../packet/read.ts';
import { writePacket } from '../../packet/write.ts';
import { writtenMargins } from '../../packet/fixtures.ts';
import type { PacketRead } from '../ports.ts';
import { cueFor } from './arrival.ts';
import { EPISODE_NOT_LISTED } from './episode-failure.ts';
import { recheckSource, recheckStep, sameAddress } from './episode-recheck.ts';
import { placeImport, sharedShowFor } from './import.ts';

const followed: Show = { id: 'feed:https://feeds.example/show.rss', kind: 'podcast', title: 'Show', feedUrl: 'https://feeds.example/show.rss', followedAt: 'T0' };
const holder = sharedShowFor('Sam', 'T0');
const APPLE = 'https://podcasts.apple.com/us/podcast/x/id1445582279?i=1000427709574';
const base: Episode = { id: 'e', showId: holder.id, title: 'Ep 1', audioUrl: 'https://cdn.example/old.mp3', audioOrigin: 'podcast-enclosure' };

test('the one source asked: the followed show, then the packet’s feed, then Apple’s page, else none', () => {
  const shows = [followed, holder];
  assert.deepEqual(recheckSource({ ...base, showId: followed.id, sourceFeedUrl: 'https://other.example/feed' }, shows), { kind: 'feed', feedUrl: followed.feedUrl });
  assert.deepEqual(recheckSource({ ...base, sourceFeedUrl: 'https://feeds.example/named.rss', pageUrl: APPLE }, shows), { kind: 'feed', feedUrl: 'https://feeds.example/named.rss' });
  assert.deepEqual(recheckSource({ ...base, pageUrl: APPLE }, shows), { kind: 'apple', pageUrl: APPLE });
  assert.equal(recheckSource({ ...base, pageUrl: 'https://example.com/episode-1' }, shows), undefined);
  assert.equal(recheckSource(base, shows), undefined);
  // A holder's empty feed, a feed that is not an address, and a Substack voice never send the page to a feed.
  assert.equal(recheckSource({ ...base, sourceFeedUrl: 'not an address' }, shows), undefined);
  assert.equal(recheckSource({ ...base, sourceFeedUrl: 'ftp://feeds.example/x' }, shows), undefined);
  assert.equal(recheckSource({ ...base, audioOrigin: 'substack-voiceover', sourceFeedUrl: 'https://x.substack.com/feed' }, shows), undefined);
});

test('what each answer does: a new address plays, the same one or no answer is today’s failure, a feed without it says so', () => {
  const old = 'https://cdn.example/old.mp3';
  assert.deepEqual(recheckStep({ kind: 'found', audioUrl: 'https://cdn.example/new.mp3' }, old), { kind: 'switch', audioUrl: 'https://cdn.example/new.mp3' });
  assert.deepEqual(recheckStep({ kind: 'found', audioUrl: old }, old), { kind: 'unplayable' });
  // An http enclosure is played as https: the same address.
  assert.deepEqual(recheckStep({ kind: 'found', audioUrl: old }, 'http://cdn.example/old.mp3'), { kind: 'unplayable' });
  assert.deepEqual(recheckStep({ kind: 'not-listed' }, old), { kind: 'not-listed' });
  assert.deepEqual(recheckStep({ kind: 'unsure' }, old), { kind: 'unplayable' });
  assert.deepEqual(recheckStep({ kind: 'failed' }, old), { kind: 'unplayable' });
  assert.equal(sameAddress('https://a.example/x.mp3?t=1', 'https://a.example/x.mp3?t=2'), false);
  assert.equal(sameAddress(undefined, 'https://a.example/x.mp3'), false);
});

test('a show that no longer lists the episode says so, before and after the Margins are heard', () => {
  const margin: Margin = { id: 'm', episodeId: 'e', atSeconds: 30, createdAt: 'T', text: 'hi', author: 'Sam' };
  const cue = cueFor([margin], 0, 'Sam', { failed: true, heardWithoutEpisode: false, notListed: true });
  assert.equal(cue?.kind === 'unplayable' && cue.sentence, EPISODE_NOT_LISTED);
  assert.equal(cue?.kind === 'unplayable' && cue.button, 'Hear Sam’s Margins');
  const done = cueFor([margin], 0, 'Sam', { failed: true, heardWithoutEpisode: true, notListed: true });
  assert.equal(done?.kind === 'unplayable-done' && done.sentence, EPISODE_NOT_LISTED);
  // Without the feed's word, today's sentence.
  const today = cueFor([margin], 0, 'Sam', { failed: true, heardWithoutEpisode: false });
  assert.notEqual(today?.kind === 'unplayable' && today.sentence, EPISODE_NOT_LISTED);
});

const read = (episode: PacketRead['episode']): PacketRead => ({ contentDigest: 'd'.repeat(64), sender: 'Sam', episode, margins: [], textMarginCount: 0, percentMargins: [], pageMargins: [] });

test('the packet’s feed is kept on a friend’s episode, and on a copy already here that had none', () => {
  const packet = read({ title: 'Ep 1', guid: 'g1', audioUrl: 'https://cdn.example/old.mp3', audioOrigin: 'podcast-enclosure', sourceFeedUrl: 'https://feeds.example/show.rss' });
  const fresh = placeImport(packet, [], [], 'NOW');
  assert.equal(fresh.episode.sourceFeedUrl, 'https://feeds.example/show.rss');
  const kept: Episode = { id: 'shared:Sam#g1', showId: 'shared:Sam', title: 'Ep 1', guid: 'g1', audioUrl: 'https://cdn.example/old.mp3' };
  const again = placeImport(packet, [holder], [kept], 'NOW');
  assert.equal(again.newEpisode, true);
  assert.equal(again.episode.sourceFeedUrl, 'https://feeds.example/show.rss');
  // One it has is never replaced, and nothing is stored when nothing changed.
  const has = placeImport(packet, [holder], [{ ...kept, sourceFeedUrl: 'https://feeds.example/first.rss' }], 'NOW');
  assert.equal(has.newEpisode, false);
  assert.equal(has.episode.sourceFeedUrl, 'https://feeds.example/first.rss');
});

test('a reply from a friend’s episode names the feed their packet named, and the reader keeps it', async () => {
  const episode: Episode = { id: 'shared:Sam#g1', showId: 'shared:Sam', title: 'Ep 1', guid: 'g1', audioUrl: 'https://cdn.example/new.mp3', audioOrigin: 'podcast-enclosure', sourceFeedUrl: 'https://feeds.example/show.rss' };
  const written = await writePacket(episode, writtenMargins(), {});
  const back = await readPacket(written.bytes);
  assert.equal(back.item.source?.canonicalURL, 'https://feeds.example/show.rss');
  assert.equal(back.item.source?.sourceType, 'podcast_feed');
  assert.equal(back.episode.sourceFeedUrl, 'https://feeds.example/show.rss');
  // A followed show's own feed wins.
  const own = await readPacket((await writePacket(episode, writtenMargins(), { show: followed })).bytes);
  assert.equal(own.episode.sourceFeedUrl, followed.feedUrl);
  // A private-looking feed link is never written into a packet.
  const privateFeed = await readPacket((await writePacket({ ...episode, sourceFeedUrl: 'https://feeds.example/show.rss?token=abcdef0123456789abcdef' }, writtenMargins(), {})).bytes);
  assert.equal(privateFeed.item.source, undefined);
});
