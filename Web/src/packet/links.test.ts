import assert from 'node:assert/strict';
import { test } from 'node:test';
import { shareableLink } from './links.ts';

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
