// Finding an episode again in its show's feed after its audio address stopped loading (#6545): the matcher's table of
// neighbouring inputs, and the feed read's four answers, `not-listed` never said of a feed cut short.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { Episode } from '../shared/model.ts';
import { matchInFeed } from './apple-feed.ts';
import { lookInShowFeed } from './apple.ts';
import { NeedsRelayConsent } from './read.ts';
import type { FetchLike } from './search.ts';

const item = (title: string, extra: Partial<Episode> = {}): Episode => ({ id: title, showId: 's', title, audioUrl: `https://cdn.example/${encodeURIComponent(title)}.mp3`, ...extra });

test('the matcher finds an episode by guid first, else by one title (of the same day), never a guess', () => {
  const feed = [
    item('Ep 1', { guid: 'abc-1', publishedAt: '2026-12-01T10:00:00Z' }),
    item('Ep 2', { guid: 'ABC-2', publishedAt: '2026-12-08T10:00:00Z' }),
    item('Twin', { guid: 't1', publishedAt: '2026-11-01T10:00:00Z' }),
    item('Twin', { guid: 't2', publishedAt: '2026-11-08T10:00:00Z' }),
    item('Café talk', { guid: 'c1' }),
    item('x'.repeat(600), { guid: 'long' }),
  ];
  const rows: Array<[string, Parameters<typeof matchInFeed>[1], string]> = [
    ['guid exact', { title: 'Renamed', guid: 'abc-1' }, 'found:Ep 1'],
    ['guid with surrounding whitespace', { title: 'Renamed', guid: '  abc-1\n' }, 'found:Ep 1'],
    ['guid differing in case is another guid', { title: 'Nothing like it', guid: 'abc-2' }, 'none'],
    ['guid gone, title still listed', { title: 'Ep 2', guid: 'old-guid' }, 'found:Ep 2'],
    ['title NFC vs NFD', { title: 'Cafe\u0301 talk' }, 'found:Café talk'],
    ['title in another case and spacing', { title: '  ep   1 ' }, 'found:Ep 1'],
    ['lookalike title on another day', { title: 'Ep 1', publishedAt: '2026-12-02T10:00:00Z' }, 'ambiguous'],
    ['same day, another hour', { title: 'Ep 1', publishedAt: '2026-12-01T23:00:00Z' }, 'found:Ep 1'],
    ['empty title: nothing compared, never "not listed"', { title: '' }, 'ambiguous'],
    ['punctuation-only title', { title: '?!' }, 'ambiguous'],
    ['very long title, cut by the sender at 500', { title: 'x'.repeat(500) }, 'found:' + 'x'.repeat(600)],
    ['two items with one title, no day', { title: 'Twin' }, 'ambiguous'],
    ['two items with one title, the day tells them apart', { title: 'Twin', publishedAt: 'Sun, 08 Nov 2026 22:00:00 GMT' }, 'found:Twin'],
    ['an RFC 822 day of a listed item', { title: 'Ep 2', publishedAt: 'Tue, 08 Dec 2026 01:00:00 +0000' }, 'found:Ep 2'],
    ['two items with one title, neither on the day', { title: 'Twin', publishedAt: '2026-10-01T10:00:00Z' }, 'ambiguous'],
    ['not in the feed at all', { title: 'Ep 3', guid: 'abc-3' }, 'none'],
  ];
  for (const [name, identity, expected] of rows) {
    const match = matchInFeed(feed, identity);
    const got = match.kind === 'found' ? `found:${match.episode.title}` : match.kind;
    assert.equal(got, expected, name);
  }
  // The day of a found twin is checked against that item's own day.
  const found = matchInFeed(feed, { title: 'Twin', publishedAt: '2026-11-08T01:00:00Z' });
  assert.equal(found.kind === 'found' && found.episode.guid, 't2');
});

const rss = (items: string, closed = true) =>
  `<?xml version="1.0"?><rss version="2.0"><channel><title>Show</title>${items}${closed ? '</channel></rss>' : ''}`;
const rssItem = (title: string, guid: string, url: string) =>
  `<item><title>${title}</title><guid>${guid}</guid><pubDate>Mon, 01 Dec 2026 10:00:00 GMT</pubDate><enclosure url="${url}" type="audio/mpeg" length="1"/></item>`;
const serving = (body: string, status = 200): FetchLike => async () => new Response(body, { status });

const FEED = 'https://feeds.example/show.rss';

test('a feed that lists the episode at a new address names it', async () => {
  const look = await lookInShowFeed(FEED, { title: 'Ep 1', guid: 'g1' }, { fetch: serving(rss(rssItem('Ep 1', 'g1', 'https://cdn.example/new.mp3'))) });
  assert.deepEqual(look.kind === 'found' && look.audio.audioUrl, 'https://cdn.example/new.mp3');
});

test('a feed read whole without the episode says not listed', async () => {
  const look = await lookInShowFeed(FEED, { title: 'Ep 1', guid: 'g1' }, { fetch: serving(rss(rssItem('Ep 9', 'g9', 'https://cdn.example/9.mp3'))) });
  assert.equal(look.kind, 'not-listed');
});

test('a feed cut short is never not listed, and a title found in it is not trusted', async () => {
  const cut = rss(rssItem('Ep 9', 'g9', 'https://cdn.example/9.mp3'), false);
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1', guid: 'g1' }, { fetch: serving(cut) })).kind, 'unsure');
  const cutWithTitle = rss(rssItem('Ep 1', 'other', 'https://cdn.example/1.mp3'), false);
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1', guid: 'g1' }, { fetch: serving(cutWithTitle) })).kind, 'unsure');
  // Its own guid is the episode's, wherever in the feed it is.
  const cutWithGuid = rss(rssItem('Ep 1', 'g1', 'https://cdn.example/1.mp3'), false);
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1', guid: 'g1' }, { fetch: serving(cutWithGuid) })).kind, 'found');
});

test('two items with the title, or a page that is not a feed, can\'t say', async () => {
  const twins = rss(rssItem('Ep 1', 'a', 'https://cdn.example/a.mp3').replace('<pubDate>Mon, 01 Dec 2026 10:00:00 GMT</pubDate>', '') + rssItem('Ep 1', 'b', 'https://cdn.example/b.mp3').replace('<pubDate>Mon, 01 Dec 2026 10:00:00 GMT</pubDate>', ''));
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: serving(twins) })).kind, 'unsure');
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: serving('<html><body>Moved</body></html>') })).kind, 'unsure');
});

test('a feed that can\'t be read now fails, and one the browser can\'t read asks before our server is used', async () => {
  const offline: FetchLike = async () => {
    throw new TypeError('Failed to fetch');
  };
  // A thrown read looks like a CORS block in a browser: without the listener's OK it goes no further.
  await assert.rejects(lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: offline, relayBase: 'https://relay.example' }), NeedsRelayConsent);
  // With the OK, a server that can't be reached is a failure that may pass, never "not listed".
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: offline, consent: true, relayBase: 'https://relay.example' })).kind, 'failed');
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: serving('nope', 500) })).kind, 'failed');
  // A feed that never answers ends at the limit.
  const never: FetchLike = () => new Promise(() => undefined);
  assert.equal((await lookInShowFeed(FEED, { title: 'Ep 1' }, { fetch: never, timeoutMs: 20 })).kind, 'failed');
});
