import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode, Show } from '../../shared/model.ts';
import type { EpisodeHit } from '../../sources/search.ts';
import { minutes } from '../format.ts';
import { isFollowed, refollowWrites } from './follow-state.ts';
import { storeMirrorFirst } from './search-episode.ts';
import { searchEpisodeOpen, searchSections } from './search-results.ts';

const NOW = '2026-12-06T18:00:00.000Z';
const FEED = 'https://feeds.test/hard-fork.rss';

function hit(extra: Partial<EpisodeHit> = {}): EpisodeHit {
  return {
    trackId: 1,
    title: 'Trump’s Mission',
    showName: 'Hard Fork',
    feedUrl: FEED,
    audioUrl: 'https://media.test/jensen.mp3',
    guid: 'guid-1',
    pageUrl: 'https://podcasts.apple.com/us/podcast/x/id1?i=1',
    durationSeconds: 3840,
    publishedAt: '2026-11-30T10:00:00Z',
    showItunesId: 1528594034,
    artworkUrl: 'https://art.test/600.jpg',
    tier: 0,
    ...extra,
  };
}
const followedShow: Show = { id: `feed:${FEED}`, kind: 'podcast', title: 'Hard Fork', feedUrl: FEED, followedAt: '2026-11-01T00:00:00Z' };

test('a stored episode, matched by guid or by audio address, opens as it is and nothing is written', () => {
  const stored: Episode = { id: `feed:${FEED}#guid-1`, showId: followedShow.id, title: 'Trump', guid: 'guid-1', audioUrl: 'https://other.test/a.mp3' };
  assert.deepEqual(searchEpisodeOpen([followedShow], [stored], hit(), NOW), { openId: stored.id });
  const byAudio: Episode = { id: 'feed:x#a', showId: followedShow.id, title: 'Trump', audioUrl: 'https://media.test/jensen.mp3' };
  assert.deepEqual(searchEpisodeOpen([followedShow], [byAudio], hit({ guid: undefined }), NOW), { openId: byAudio.id });
});

test('a friend\'s copy under a "Shared by" holder is the one opened, with its Margins', () => {
  const holder: Show = { id: 'shared:sam', kind: 'podcast', title: 'Shared by Sam', feedUrl: '', followedAt: NOW };
  const friends: Episode = { id: 'shared:sam#1', showId: holder.id, title: 'Trump', guid: 'guid-1' };
  assert.deepEqual(searchEpisodeOpen([holder], [friends], hit(), NOW), { openId: 'shared:sam#1' });
});

test('a stored show with the same feed gets the new episode, and no show is written', () => {
  const unfollowed: Show = { ...followedShow, id: 'feed:https://FEEDS.test/hard-fork.rss/', feedUrl: 'https://FEEDS.test/hard-fork.rss/', unfollowedAt: NOW };
  for (const stored of [followedShow, unfollowed]) {
    const plan = searchEpisodeOpen([stored], [], hit(), NOW);
    assert.equal(plan.show, undefined);
    assert.equal(plan.episode?.showId, stored.id);
    assert.equal(plan.openId, plan.episode?.id);
  }
});

test('nothing stored: an unfollowed show and the episode, with the ids a feed read gives', () => {
  const plan = searchEpisodeOpen([], [], hit(), NOW);
  assert.deepEqual(plan.show, {
    id: `feed:${FEED}`,
    kind: 'podcast',
    title: 'Hard Fork',
    feedUrl: FEED,
    followedAt: '',
    unfollowedAt: NOW,
    artworkUrl: 'https://art.test/600.jpg',
    itunesId: 1528594034,
  });
  assert.equal(isFollowed(plan.show as Show), false);
  assert.equal(plan.openId, `feed:${FEED}#guid-1`);
  assert.deepEqual(plan.episode, {
    id: `feed:${FEED}#guid-1`,
    showId: `feed:${FEED}`,
    title: 'Trump’s Mission',
    audioUrl: 'https://media.test/jensen.mp3',
    audioOrigin: 'podcast-enclosure',
    guid: 'guid-1',
    pageUrl: 'https://podcasts.apple.com/us/podcast/x/id1?i=1',
    durationSeconds: 3840,
    publishedAt: '2026-11-30T10:00:00Z',
  });
  assert.equal(searchEpisodeOpen([], [], hit({ guid: undefined }), NOW).openId, `feed:${FEED}#https://media.test/jensen.mp3`);
});

test('following the show later keeps the one episode, matched by guid or by enclosure, and follows it', () => {
  const cases: Array<{ name: string; tapped: EpisodeHit; feedEpisode: Episode }> = [
    {
      name: 'same guid, another id',
      tapped: hit(),
      feedEpisode: { id: `feed:${FEED}#other-id`, showId: `feed:${FEED}`, title: 'Trump’s Mission', guid: 'guid-1', audioUrl: 'https://cdn.test/jensen.mp3' },
    },
    {
      name: 'no guid on the hit, same enclosure',
      tapped: hit({ guid: undefined }),
      feedEpisode: { id: `feed:${FEED}#guid-from-feed`, showId: `feed:${FEED}`, title: 'Trump’s Mission', guid: 'guid-from-feed', audioUrl: 'https://media.test/jensen.mp3' },
    },
  ];
  for (const { name, tapped, feedEpisode } of cases) {
    const plan = searchEpisodeOpen([], [], tapped, NOW);
    const read = { show: { ...followedShow, followedAt: NOW }, episodes: [feedEpisode] };
    const writes = refollowWrites(plan.show as Show, [plan.episode as Episode], read, '2026-12-07T00:00:00.000Z');
    const ids = new Set([plan.episode?.id, ...writes.episodes.map((e) => e.id)]);
    assert.deepEqual([...ids], [plan.episode?.id], name);
    assert.equal(isFollowed(writes.show), true, name);
    assert.equal(writes.show.followedAt, '2026-12-07T00:00:00.000Z', name);
  }
});

test('the mirror is written before the store, and a failed write is told without rejecting', async () => {
  const order: string[] = [];
  let told: unknown;
  const done = storeMirrorFirst(
    () => order.push('mirror'),
    async () => {
      order.push('write');
      throw new Error('quota');
    },
    (error) => {
      told = error;
    },
  );
  assert.deepEqual(order, ['mirror', 'write']);
  await done;
  assert.equal((told as Error).message, 'quota');
});

test('both sections are capped at 3 shows and 5 episodes until Show all; a lone section is not', () => {
  const shows = Array.from({ length: 9 }, (_, i): Show => ({ ...followedShow, id: `s${i}`, feedUrl: `https://f.test/${i}` }));
  const episodes = Array.from({ length: 11 }, (_, i) => hit({ trackId: i }));
  const both = searchSections({ shows, episodes, showsFirst: true }, new Set());
  assert.deepEqual(both.map((s) => [s.key, s.rows.length, s.moreCount]), [['shows', 3, 6], ['episodes', 5, 6]]);
  const episodesFirst = searchSections({ shows, episodes, showsFirst: false }, new Set(['episodes']));
  assert.deepEqual(episodesFirst.map((s) => [s.key, s.rows.length, s.moreCount]), [['episodes', 11, undefined], ['shows', 3, 6]]);
  const lone = searchSections({ shows: [], episodes, showsFirst: true }, new Set());
  assert.deepEqual(lone.map((s) => [s.key, s.rows.length, s.moreCount]), [['episodes', 11, undefined]]);
  assert.deepEqual(searchSections({ shows: shows.slice(0, 3), episodes: episodes.slice(0, 5), showsFirst: true }, new Set()).map((s) => s.moreCount), [undefined, undefined]);
});

test('lengths: whole hours read "1 h", not "1 h 0 min"', () => {
  assert.equal(minutes(0), '');
  assert.equal(minutes(30), '1 min');
  assert.equal(minutes(3600), '1 h');
  assert.equal(minutes(7200), '2 h');
  assert.equal(minutes(3840), '1 h 4 min');
});
