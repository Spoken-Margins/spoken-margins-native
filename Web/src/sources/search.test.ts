import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFixture } from './fixtures.ts';
import { episodeTier, SearchError, searchEpisodes, searchPodcasts, searchShowsAndEpisodes, searchWords, showFromItunesResult, showTier, type EpisodeHit } from './search.ts';

function slug(query: string): string {
  return query.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
}

function normalize(text: string): string {
  return text.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status });
}

test('asks the iTunes Search API for podcasts, with the term encoded', async () => {
  const urls: string[] = [];
  await searchPodcasts('  rock & roll/2  ', {
    fetch: async (url) => {
      urls.push(url);
      return json({ results: [] });
    },
  });
  assert.equal(urls.length, 1);
  const url = new URL(urls[0] as string);
  assert.equal(url.origin + url.pathname, 'https://itunes.apple.com/search');
  assert.equal(url.searchParams.get('media'), 'podcast');
  assert.equal(url.searchParams.get('term'), 'rock & roll/2');
});

test('an empty term asks nothing', async () => {
  const result = await searchPodcasts('   ', {
    fetch: async () => {
      throw new Error('should not be called');
    },
  });
  assert.deepEqual(result, []);
});

test('serial.json maps to Shows with feed, author, artwork and iTunes id', async () => {
  const body = readFixture('podcast-search/itunes-responses/serial.json');
  const shows = await searchPodcasts('serial', { fetch: async () => new Response(body) });
  assert.equal(shows.length, 15);
  const first = shows[0];
  assert.equal(first?.title, 'Serial');
  assert.equal(first?.kind, 'podcast');
  assert.equal(first?.feedUrl, 'https://feeds.simplecast.com/PpzWFGhg');
  assert.equal(first?.author, 'Serial Productions & The New York Times');
  assert.equal(first?.itunesId, 917918570);
  assert.equal(first?.id, 'itunes:917918570');
  assert.ok(first?.artworkUrl?.includes('600x600'));
  assert.equal(new Set(shows.map((s) => s.id)).size, shows.length);
});

test('the expected show comes first for at least 45 of the 50 recorded queries (the fixture list\'s own bar)', async () => {
  const list = JSON.parse(readFixture('podcast-search/test-names.json')) as {
    names: Array<{ query: string; expectedTitle: string }>;
  };
  assert.equal(list.names.length, 50);
  let hits = 0;
  for (const { query, expectedTitle } of list.names) {
    const body = readFixture(`podcast-search/itunes-responses/${slug(query)}.json`);
    const shows = await searchPodcasts(query, { fetch: async () => new Response(body) });
    assert.ok(shows.length > 0, `${query}: some results`);
    if (normalize(shows[0]?.title ?? '').startsWith(normalize(expectedTitle))) hits += 1;
  }
  assert.ok(hits >= 45, `only ${hits} of 50 put the expected show first`);
});

test('every recorded response maps without throwing, and every Show has a feed and a title', async () => {
  const list = JSON.parse(readFixture('podcast-search/test-names.json')) as { names: Array<{ query: string }> };
  for (const { query } of list.names) {
    const body = readFixture(`podcast-search/itunes-responses/${slug(query)}.json`);
    for (const show of await searchPodcasts(query, { fetch: async () => new Response(body) })) {
      assert.ok(show.title && /^https?:\/\//.test(show.feedUrl), `${query}: ${show.title}`);
    }
  }
});

test('awkward results: no feed, not a podcast, odd URLs, duplicates, missing fields', async () => {
  const shows = await searchPodcasts('x', {
    fetch: async () =>
      json({
        results: [
          { kind: 'podcast', collectionId: 1, collectionName: 'Good', feedUrl: 'https://a.example/feed' },
          { kind: 'podcast', collectionId: 2, collectionName: 'No feed' },
          { kind: 'podcast', collectionId: 3, collectionName: 'Bad feed', feedUrl: 'javascript:alert(1)' },
          { kind: 'song', collectionId: 4, collectionName: 'A song', feedUrl: 'https://s.example/feed' },
          { kind: 'podcast', collectionId: 1, collectionName: 'Good again', feedUrl: 'https://a.example/feed' },
          { kind: 'podcast', collectionId: 5, trackName: 'Track name only', feedUrl: 'http://b.example/feed' },
          { kind: 'podcast', collectionId: 6, collectionName: '   ', feedUrl: 'https://c.example/feed' },
          { collectionId: 7, collectionName: 'No kind field', feedUrl: 'https://d.example/feed' },
          null,
          'junk',
          { kind: 'podcast', collectionName: 'No id', feedUrl: 'https://e.example/feed' },
        ],
      }),
  });
  assert.deepEqual(
    shows.map((s) => s.title),
    ['Good', 'Track name only', 'No kind field', 'No id'],
  );
  assert.equal(shows[3]?.id, 'feed:https://e.example/feed');
  assert.equal(shows[3]?.itunesId, undefined);
});

test('failures are reported, not swallowed', async () => {
  await assert.rejects(searchPodcasts('x', { fetch: async () => json({}, 503) }), SearchError);
  await assert.rejects(searchPodcasts('x', { fetch: async () => new Response('<html>') }), SearchError);
  assert.deepEqual(await searchPodcasts('x', { fetch: async () => json({ results: 'nope' }) }), []);
  assert.deepEqual(await searchPodcasts('x', { fetch: async () => json(null) }), []);
});

test('showFromItunesResult leaves followedAt empty, since a search hit is not followed', () => {
  const show = showFromItunesResult({ kind: 'podcast', collectionId: 9, collectionName: 'N', feedUrl: 'https://n.example/f' });
  assert.equal(show?.followedAt, '');
});

// ---------- Episode search (#5510) ----------

const EPISODE_FIXTURE = 'podcast-search/itunes-episode-responses/hard-fork-jensen-huang.json';
const SHOW_FIXTURE = 'podcast-search/itunes-responses/serial.json';

function routed(answers: { shows: () => Response; episodes: () => Response }, urls: string[] = []) {
  return async (url: string) => {
    urls.push(url);
    return new URL(url).searchParams.get('entity') === 'podcastEpisode' ? answers.episodes() : answers.shows();
  };
}

const baseHit = {
  wrapperType: 'podcastEpisode',
  kind: 'podcast-episode',
  trackId: 1,
  trackName: 'An episode',
  collectionName: 'A show',
  collectionId: 9,
  feedUrl: 'https://feeds.test/show.rss',
  episodeUrl: 'https://media.test/one.mp3',
  episodeGuid: 'guid-1',
  trackViewUrl: 'https://podcasts.apple.com/us/podcast/an-episode/id9?i=1&uo=4',
  releaseDate: '2026-11-30T10:00:00Z',
  trackTimeMillis: 3_840_000,
};

async function episodesOf(results: unknown[], term = 'episode'): Promise<EpisodeHit[]> {
  return searchEpisodes(term, { fetch: async () => json({ results }) });
}

test('the recorded episode answer decodes 7 hits, ranked by tier with Apple\'s order kept inside each', async () => {
  const body = readFixture(EPISODE_FIXTURE);
  const urls: string[] = [];
  const result = await searchShowsAndEpisodes('hard fork jensen huang', {
    fetch: routed({ shows: () => json({ results: [] }), episodes: () => new Response(body) }, urls),
  });
  const episodeUrl = new URL(urls.find((u) => u.includes('entity=podcastEpisode')) as string);
  assert.equal(episodeUrl.searchParams.get('media'), 'podcast');
  assert.equal(episodeUrl.searchParams.get('term'), 'hard fork jensen huang');
  assert.equal(result.episodes.length, 7);
  assert.deepEqual(
    result.episodes.map((h) => h.title.split(/[,:|]/)[0]?.split(' ').slice(0, 2).join(' ')),
    ["Trump's Mission", 'AI Stocks', 'News Block', 'Jensen Huang\'s', 'K.T. McFarland', 'Jensen Huang', 'How A.I.'],
  );
  assert.deepEqual(result.episodes.map((h) => h.tier), [0, 1, 1, 1, 1, 1, 2]);
  assert.equal(result.showsFirst, false);
  const first = result.episodes[0];
  assert.equal(first?.showName, 'Hard Fork');
  assert.equal(first?.guid, '08090338-7e87-4299-bb2f-48c0c3571314');
  assert.equal(first?.feedUrl, 'https://feeds.simplecast.com/6HKOhNgS');
  assert.ok(first?.audioUrl.startsWith('https://'));
  assert.ok(first?.pageUrl && !first.pageUrl.includes('uo='));
});

test('episode hits: what is kept and what is dropped', async () => {
  assert.equal((await episodesOf([baseHit])).length, 1);
  assert.deepEqual(await episodesOf([{ ...baseHit, episodeUrl: undefined }]), [], 'no episodeUrl');
  assert.deepEqual(await episodesOf([{ ...baseHit, episodeUrl: 'ftp://media.test/one.mp3' }]), [], 'non-http episodeUrl');
  assert.deepEqual(await episodesOf([{ ...baseHit, feedUrl: undefined }]), [], 'no feedUrl');
  assert.deepEqual(await episodesOf([{ ...baseHit, collectionName: '' }]), [], 'no collectionName');
  assert.deepEqual(await episodesOf([{ ...baseHit, kind: 'podcast' }]), [], 'a show, not an episode');
  assert.deepEqual(await episodesOf([]), []);
  const [hit] = await episodesOf([baseHit]);
  assert.equal(hit?.pageUrl, 'https://podcasts.apple.com/us/podcast/an-episode/id9?i=1');
  assert.equal(hit?.durationSeconds, 3840);
  assert.equal(hit?.showItunesId, 9);
  assert.equal((await episodesOf([baseHit, { ...baseHit, trackName: 'Again' }])).length, 1, 'duplicate trackId');
  assert.equal((await episodesOf([baseHit, { ...baseHit, trackId: 2, feedUrl: 'http://feeds.test/show.rss/' }])).length, 1, 'same guid and feed');
  assert.equal((await episodesOf([baseHit, { ...baseHit, trackId: 2, feedUrl: 'https://other.test/feed' }])).length, 2, 'same guid, another feed');
});

test('searchWords folds apostrophes, possessives, accents and percent, and drops stop words', () => {
  assert.deepEqual(searchWords("Huang's"), ['huang']);
  assert.deepEqual(searchWords('Huang’s'), ['huang']);
  assert.deepEqual(searchWords('Café'), ['cafe']);
  assert.deepEqual(searchWords('50%'), ['50', 'percent']);
  assert.deepEqual(searchWords('The Show'), []);
  assert.deepEqual(searchWords("  Don't  STOP "), ['dont', 'stop']);
  assert.deepEqual(searchWords(''), []);
});

test('one search failing leaves the other\'s results; both failing, or one failing with the other empty, throws', async () => {
  const shows = () => new Response(readFixture(SHOW_FIXTURE));
  const episodes = () => new Response(readFixture(EPISODE_FIXTURE));
  const refused = await searchShowsAndEpisodes('serial', { fetch: routed({ shows, episodes: () => json({}, 403) }) });
  assert.equal(refused.shows.length, 15);
  assert.deepEqual(refused.episodes, []);
  assert.equal(refused.episodesFailed, true);
  const badJson = await searchShowsAndEpisodes('serial', { fetch: routed({ shows, episodes: () => new Response('<html>') }) });
  assert.equal(badJson.episodesFailed, true);
  assert.equal(badJson.shows.length, 15);
  const showsDown = await searchShowsAndEpisodes('hard fork jensen huang', { fetch: routed({ shows: () => json({}, 500), episodes }) });
  assert.deepEqual(showsDown.shows, []);
  assert.equal(showsDown.episodes.length, 7);
  assert.equal(showsDown.episodesFailed, false);
  await assert.rejects(searchShowsAndEpisodes('x', { fetch: routed({ shows: () => json({}, 500), episodes: () => json({}, 403) }) }), SearchError);
  await assert.rejects(searchShowsAndEpisodes('x', { fetch: routed({ shows: () => json({}, 500), episodes: () => json({ results: [] }) }) }), SearchError);
});

test('shows go first when a show matches the words, or when only stop words were typed', async () => {
  const showAnswer = () => json({ results: [{ kind: 'podcast', collectionId: 1, collectionName: 'Hard Fork', feedUrl: 'https://feeds.test/hf.rss' }] });
  const episodes = () => new Response(readFixture(EPISODE_FIXTURE));
  assert.equal((await searchShowsAndEpisodes('hard fork', { fetch: routed({ shows: showAnswer, episodes }) })).showsFirst, true);
  assert.equal((await searchShowsAndEpisodes('the show', { fetch: routed({ shows: showAnswer, episodes }) })).showsFirst, true);
  assert.equal((await searchShowsAndEpisodes('jensen huang', { fetch: routed({ shows: showAnswer, episodes }) })).showsFirst, false);
  assert.equal(showTier({ title: 'Hard Fork' }, searchWords('hard fork')), 0);
  assert.equal(showTier({ title: 'Hard Fork', author: 'The New York Times' }, searchWords('hard fork times')), 1);
  assert.equal(episodeTier({ title: 'How A.I. Is Transforming Mathematics', showName: 'Hard Fork' }, searchWords('hard fork jensen huang')), 2);
});
