import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import { TASTERS } from './friend-end-tasters.data.ts';
import { COUNT, fnv1a, minutesFromStop, openingWords, passageUrl, pickTasters, type Taster } from './friend-end-tasters.ts';

const t = (pack: string, url: string): Taster => ({ pack, url, title: pack, source: pack, quote: 'one two three four five six seven eight nine ten', note: 'n', minutes: 10, startPercent: 50 });
const four = [
  t('a', 'https://a.example.com/p/one'),
  t('b', 'https://www.b.example.org/2026/12/two/'),
  t('c', 'https://c.example.net/three'),
  t('d', 'https://d.example.com/four'),
];

test('#6490: the web copy of the tasters is the site catalog’s (run scripts/gen_web_tasters.py after a change)', () => {
  const catalog = JSON.parse(readFileSync(new URL('../../../../Site/onboarding/catalog/v1/catalog.json', import.meta.url), 'utf8')) as {
    packs: { id: string; taster?: Omit<Taster, 'pack'> }[];
  };
  const fromSite = catalog.packs.filter((p) => p.taster).map((p) => ({ pack: p.id, ...p.taster! }));
  assert.deepEqual(TASTERS.map((x) => ({ ...x })), fromSite.map((x) => ({ pack: x.pack, url: x.url, title: x.title, source: x.source, quote: x.quote, note: x.note, minutes: x.minutes, startPercent: x.startPercent })));
  assert.ok(TASTERS.length >= COUNT);
});

test('#6490: the hash is SessionKit’s 32-bit FNV-1a (FriendEndTastersTests pins the same numbers)', () => {
  assert.equal(fnv1a(''), 2166136261);
  assert.equal(fnv1a('a'), 0xe40c292c);
});

test('#6490: two different tasters, the same pair for the same item, starting where the hash says', () => {
  for (const seed of ['item-1', 'x', 'abc']) {
    const picked = pickTasters(seed, undefined, [], four);
    assert.equal(picked.length, 2);
    assert.notEqual(picked[0]!.pack, picked[1]!.pack);
    assert.equal(picked[0]!.pack, four[fnv1a(seed) % 4]!.pack);
    assert.deepEqual(pickTasters(seed, undefined, [], four), picked);
  }
});

test('#6490: never the item’s own site, so never the item itself', () => {
  for (const seed of ['item-1', 'x', 'abc', 'zz', '']) {
    const picked = pickTasters(seed, 'https://B.example.org/other-post', [], four).map((x) => x.pack);
    assert.equal(picked.includes('b'), false, seed);
    assert.equal(picked.length, 2, seed);
  }
});

test('#6490: never a page the browser already has, however it was written', () => {
  const have = ['HTTPS://b.example.org/2026/12/two?utm_source=x#top', 'http://www.a.example.com/p/one/'];
  for (const seed of ['item-1', 'x', 'abc']) {
    assert.deepEqual(new Set(pickTasters(seed, undefined, have, four).map((x) => x.pack)), new Set(['c', 'd']), seed);
  }
  assert.deepEqual(pickTasters('s', undefined, four.slice(0, 3).map((x) => x.url), four).map((x) => x.pack), ['d']);
  assert.deepEqual(pickTasters('s', undefined, four.map((x) => x.url), four), []);
  assert.deepEqual(pickTasters('s', undefined, [], []), []);
});

test('#6490: the link opens at the passage: first and last four words as a text fragment, hyphens and commas escaped', () => {
  const url = passageUrl({ ...four[0]!, url: 'https://a.example.com/p/one#old', quote: 'Well-known  words, here: then a long middle part and the  very last one.' });
  assert.equal(url, 'https://a.example.com/p/one#:~:text=Well%2Dknown%20words%2C%20here%3A%20then,the%20very%20last%20one.');
  assert.equal(passageUrl({ ...four[0]!, quote: 'Short quote of six words.' }), 'https://a.example.com/p/one#:~:text=Short%20quote%20of%20six%20words.');
  // Curly apostrophes (three catalog quotes have them) are kept, percent-encoded.
  assert.match(passageUrl(TASTERS[0]!), /#:~:text=So%20how%20does%20anyone,and%20they%20go%20insane\.$/);
});

test('#6490: minutes from the passage', () => {
  assert.equal(minutesFromStop({ ...four[0]!, minutes: 20, startPercent: 49 }), 10);
  assert.equal(minutesFromStop({ ...four[0]!, minutes: 1, startPercent: 99 }), 1);
});

test('#6514: the card shows the passage\'s opening words, for a browser that opens the page at the top', () => {
  assert.equal(openingWords({ quote: 'one two three four five six seven eight nine ten' }), 'one two three four five six seven eight…');
  assert.equal(openingWords({ quote: '  Short  quote of six words. ' }), 'Short quote of six words.', 'a short quote whole, no …');
  assert.equal(openingWords({ quote: 'one two three four five six seven eight, nine' }), 'one two three four five six seven eight…', 'no comma before the …');
  assert.equal(openingWords(TASTERS[0]!), 'So how does anyone ever develop a value…');
  for (const taster of TASTERS) assert.ok(taster.quote.normalize('NFC').replace(/\s+/g, ' ').startsWith(openingWords(taster).replace(/…$/, '')), taster.pack);
});
