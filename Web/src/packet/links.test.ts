import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { sendableEpisodeLinks, shareableLink } from './links.ts';

// #6555: the table the app's ShareableLinkPolicySharedTableTests and the packet reader's test read too.
test('every row of the shared link table', () => {
  const table = JSON.parse(readFileSync(new URL('../../../Contracts/fixtures/link-policy/shareable-links.json', import.meta.url), 'utf8')) as {
    shareable: string[]; private: string[];
  };
  assert.ok(table.shareable.length > 100 && table.private.length > 200);
  assert.deepEqual(table.shareable.filter((link) => shareableLink(link) !== link), [], 'public links withheld');
  assert.deepEqual(table.private.filter((link) => shareableLink(link) !== undefined), [], 'private links let through');
});

// The app's AutomaticSourceAccessTests rows (#5340) on the web (#6555).
test('an episode of a private feed keeps its page and guid, never its audio or feed link', () => {
  const page = 'https://example.com/show/episode-12';
  const audio = 'https://media.example.com/episode-12.mp3';
  const feed = 'https://subscribers.transistor.fm/db5ca9723b4f91';
  const whole = { pageUrl: page, audioUrl: audio, guid: 'show-ep-12' };
  assert.deepEqual(sendableEpisodeLinks(whole, feed), { pageUrl: page, guid: 'show-ep-12' });
  for (const link of [audio, 'HTTPS://MEDIA.example.com/episode-12.mp3#t=3', 'https://media.example.com/episode%2D12.mp3', 'http://media.example.com/episode-12.mp3', feed]) {
    assert.deepEqual(sendableEpisodeLinks({ pageUrl: link, audioUrl: audio, guid: link }, feed), {}, link);
  }
  for (const open of ['https://feeds.transistor.fm/the-caffeine-show', 'https://me.example.org/podcast.xml', '', undefined]) {
    assert.deepEqual(sendableEpisodeLinks(whole, open), whole, `${open}`);
    assert.deepEqual(sendableEpisodeLinks({ audioUrl: audio, guid: audio }, open), { audioUrl: audio, guid: audio }, `${open}, no page`);
  }
});

test('Substack audio goes only when the show\'s feed is known and public (#6555)', () => {
  const audio = 'https://api.substack.com/feed/podcast/171717/5b2d8e0c9a7f4e1d8c3b6a5f2e9d0c7b.mp3';
  const paid = 'https://api.substack.com/feed/podcast/424242/private/0f9e8d7c6b5a49382716051423324150.rss';
  const all = { pageUrl: audio, audioUrl: audio, guid: audio };
  assert.equal(shareableLink(audio), audio);
  for (const feed of ['https://api.substack.com/feed/podcast/424242.rss', 'https://name.substack.com/feed']) assert.deepEqual(sendableEpisodeLinks(all, feed), all, feed);
  for (const feed of [paid, '', undefined, 'not a feed']) assert.deepEqual(sendableEpisodeLinks(all, feed), {}, `${feed}`);
  const page = 'https://name.substack.com/p/episode-12';
  assert.deepEqual(sendableEpisodeLinks({ pageUrl: page, audioUrl: audio, guid: 'substack:post:171717' }, undefined), { pageUrl: page, guid: 'substack:post:171717' });
});

// #6277: the same rule as ShareableLinkPolicyTests.testWordSlugsWithNumbersAreShareableButHyphenatedTokensAreNot.
test('a word slug with a number in it is shareable, a hyphenated token is not', () => {
  for (const link of [
    'https://blog.aifutures.org/p/analyzing-sb-27-keeping-human-control',
    'https://example.com/2026/12/what-we-learned-from-the-2024-election-polls',
    'https://www.yahoo.com/news/biden-says-he-will-not-run-153512345.html',
    'https://www.wsj.com/articles/some-title-words-here-1449792007',
  ]) {
    assert.equal(shareableLink(link), link, link);
  }
  for (const link of [
    'https://example.com/feed/aB3xQ9-zK2mP7-vL4nR8-tY6wE1-uI5oA0.rss',
    'https://example.com/feed/deadbeef12-34cafe56-78babe90-12345678ab.rss',
    'https://example.com/feed.rss?s=Zk9xQ2hT-b2tlbjEy-MzQ1Njc4-OTBhYmNk',
    'https://example.com/feed/abcdefghij1234567890klmnopqrstuv-wxyz.rss',
    'https://example.com/feed.rss?s=analyzing-sb-27-keeping-human-control',
    'https://en.wikipedia.org/wiki/Finance#The_2008_financial_crisis_and_aftermath',
  ]) {
    assert.equal(shareableLink(link), undefined, link);
  }
});

// #6458: the relay's Go port (research/B4/server/internal/relay/shareable.go) reads the same table, so the server
// never keeps a link the web would call private.
test('every row of the shared link-policy table', async () => {
  const { readFile } = await import('node:fs/promises');
  const table = JSON.parse(
    await readFile(new URL('../../../Contracts/fixtures/link-policy/shareable-links.json', import.meta.url), 'utf8'),
  ) as { shareable: string[]; private: string[] };
  for (const link of table.shareable) assert.equal(shareableLink(link), link, `shareable: ${link}`);
  for (const link of table.private) assert.equal(shareableLink(link), undefined, `private: ${link}`);
});
