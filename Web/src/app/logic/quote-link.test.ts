import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  ABOUT_HERE_NO_QUOTE_WORDS,
  ABOUT_HERE_WORDS,
  cardLabel,
  CANONICAL_QUOTE_PREFIX,
  cleanNote,
  diamonds,
  initialCardState,
  isQuoteLinkAddress,
  keptLinkNotes,
  linkNoteCount,
  linkNoteRows,
  linkNotesDigest,
  linkNotesKey,
  maySeekToFound,
  moreLine,
  foundMove,
  parseAt,
  parseQuoteLink,
  placementStep,
  quoteEpisodeAddress,
  quoteEyebrow,
  quoteRequestBody,
  quoteShown,
  readKeptLinkNotes,
  readLinkNotesKey,
  readQuoteAnswer,
  stateAfterAnswer,
  spokenClock,
  stateWords,
  type QuoteLink,
  type QuoteRefusal,
} from './quote-link.ts';

interface Case {
  name: string;
  link: string;
  expect?: { episode: string; by?: string; stops: Array<Record<string, unknown>> };
  refused?: QuoteRefusal;
}
const table = JSON.parse(readFileSync(new URL('../../../../Contracts/fixtures/quote-link/parse-cases.json', import.meta.url), 'utf8')) as { cases: Case[] };

test('every row of the shared parse table reads as SessionKit reads it', () => {
  assert.ok(table.cases.length >= 15);
  for (const row of table.cases) {
    const parsed = parseQuoteLink(row.link);
    if (row.refused) {
      assert.deepEqual(parsed, { ok: false, refusal: row.refused }, row.name);
      continue;
    }
    assert.ok(parsed.ok, `${row.name}: ${JSON.stringify(parsed)}`);
    const want = row.expect!;
    assert.equal(parsed.link.episode, want.episode, row.name);
    assert.equal(parsed.link.by, want.by, row.name);
    assert.deepEqual(parsed.link.stops, want.stops, row.name);
  }
});

test('the web app’s own /q is a quote link only for the origins it names', () => {
  const href = 'https://app.spokenmargins.com/q#episode=https%3A%2F%2Fexample.com%2Fa.mp3';
  assert.equal(isQuoteLinkAddress(href), false);
  assert.equal(isQuoteLinkAddress(href, ['https://app.spokenmargins.com']), true);
  assert.equal(isQuoteLinkAddress('https://app.spokenmargins.com/qq#x', ['https://app.spokenmargins.com']), false);
  assert.equal(isQuoteLinkAddress('http://spokenmargins.com/q#x'), false);
  assert.equal(isQuoteLinkAddress('https://SpokenMargins.com/q/#x'), true);
  assert.equal(isQuoteLinkAddress('not a link'), false);
  const parsed = parseQuoteLink(href, ['https://app.spokenmargins.com']);
  assert.deepEqual(parsed, { ok: true, link: { episode: 'https://example.com/a.mp3', stops: [] } });
});

test('the 2,000-character cap is measured on the site host, so the redirect to the web listener refuses nothing more', () => {
  const head = 'episode=https%3A%2F%2Fexample.com%2Fa.mp3&note=Why&pad=';
  const fragment = head + 'a'.repeat(2_000 - CANONICAL_QUOTE_PREFIX.length - head.length);
  assert.equal(`${CANONICAL_QUOTE_PREFIX}${fragment}`.length, 2_000);
  const app = ['https://app.spokenmargins.com'];
  // After `spokenmargins.com/q` redirects, the address is 4 characters longer; it still opens.
  assert.equal(parseQuoteLink(`https://app.spokenmargins.com/q#${fragment}`, app).ok, true);
  assert.deepEqual(parseQuoteLink(`https://app.spokenmargins.com/q#${fragment}a`, app), { ok: false, refusal: 'tooLong' });
});

test('at: seconds or a clock, anything else is no time', () => {
  const rows: Array<[string, number | undefined]> = [
    ['1390', 1_390_000], ['1390.5', 1_390_500], [' 23:10 ', 1_390_000], ['1:02:03', 3_723_000], ['90:00', 5_400_000],
    ['0', 0], ['12:75', undefined], ['-5', undefined], ['soon', undefined], ['', undefined], ['1:2:3:4', undefined],
    ['1.5:00', undefined], ['.', undefined], [':10', undefined], ['24:00:00', 86_400_000], ['24:00:01', undefined],
    ['１２', undefined], ['1e3', undefined],
  ];
  for (const [text, want] of rows) assert.equal(parseAt(text), want, JSON.stringify(text));
});

test('a note is one line, cut at a word to 140 characters', () => {
  assert.equal(cleanNote('  a\n b\tc  '), 'a b c');
  assert.equal(cleanNote('   '), undefined);
  const long = 'x'.repeat(200);
  assert.equal(cleanNote(long), `${'x'.repeat(139)}…`);
  // Characters as a person counts them: an emoji with a skin tone is one.
  const thumbs = '👍🏽'.repeat(150);
  assert.equal(Array.from(new Intl.Segmenter().segment(cleanNote(thumbs)!)).length, 140);
});

test('the card’s words: provenance hedged, the quote in curly quotes, the states', () => {
  assert.equal(quoteEyebrow('Claude'), 'Says it’s from Claude');
  assert.equal(quoteEyebrow(undefined), 'From a link');
  assert.equal(quoteShown('"Nobody expected it."'), '“Nobody expected it.”');
  assert.equal(quoteShown('“Nobody expected it.”'), '“Nobody expected it.”');
  assert.equal(quoteShown('plain words'), '“plain words”');
  assert.equal(stateWords({ kind: 'finding' }), 'Finding these words…');
  assert.equal(stateWords({ kind: 'found', startMs: 1_492_400 }), 'Starts at 24:52');
  assert.equal(stateWords({ kind: 'about-here', atMs: 1_390_000 }), ABOUT_HERE_WORDS);
  assert.equal(ABOUT_HERE_WORDS, 'About here. I couldn’t hear these words.');
  // Nothing to hear (a note-only link, a refused first quote): the plain words, as the app says them.
  assert.equal(stateWords({ kind: 'about-here', atMs: 1_390_000 }, false), ABOUT_HERE_NO_QUOTE_WORDS);
  assert.equal(ABOUT_HERE_NO_QUOTE_WORDS, 'About here.');
});

const QUOTE = 'nobody expected the batteries to carry texas that winter the grid operators had written them off';
const link = (stops: QuoteLink['stops']): QuoteLink => ({ episode: 'https://example.com/a.mp3', by: 'Claude', stops });

test('the first state: finding with a quote, about here with only a time, starts at 0:00 with neither, no card without stops', () => {
  assert.deepEqual(initialCardState(link([{ number: 1, atMs: 1_390_000, quote: QUOTE }])), { kind: 'finding' });
  assert.deepEqual(initialCardState(link([{ number: 1, atMs: 90_000, quoteRefused: true }])), { kind: 'about-here', atMs: 90_000 });
  assert.deepEqual(initialCardState(link([{ number: 1, note: 'n' }])), { kind: 'found', startMs: 0 });
  assert.equal(initialCardState(link([])), undefined);
});

test('link notes list stops 2 to 5 with "about" times; diamonds follow the card', () => {
  const stops = [
    { number: 1, atMs: 1_390_000, quote: QUOTE, note: 'first' },
    { number: 2, atMs: 1_865_000, note: 'Where the guest disagrees with her own 2019 paper.' },
    { number: 3, note: 'No time' },
    { number: 4, atMs: 2_860_000, quote: QUOTE },
  ];
  assert.deepEqual(linkNoteRows(stops), [
    { number: 2, when: 'about 31:05', atMs: 1_865_000, text: 'Where the guest disagrees with her own 2019 paper.' },
    { number: 3, text: 'No time' },
    { number: 4, when: 'about 47:40', atMs: 2_860_000, text: `“${QUOTE}”` },
  ]);
  assert.deepEqual(diamonds(stops, { kind: 'found', startMs: 1_492_000 }).map((d) => [d.number, d.atSeconds, d.dashed]), [
    [1, 1492, false], [2, 1865, false], [4, 2860, false],
  ]);
  assert.deepEqual(diamonds(stops, { kind: 'finding' }).map((d) => [d.number, d.atSeconds, d.dashed]), [
    [1, 1390, true], [2, 1865, false], [4, 2860, false],
  ]);
});

test('placement: the pinned copy is asked with no consent; a blocked hop needs the relay; anything else is about here', () => {
  const on = { relayAllowed: true, relayConfigured: true };
  const off = { relayAllowed: false, relayConfigured: true };
  assert.deepEqual(placementStep({ kind: 'copy', url: 'https://cdn.example/a.mp3' }, off), { kind: 'ask', url: 'https://cdn.example/a.mp3', copy: 'players' });
  assert.deepEqual(placementStep({ kind: 'blocked', original: 'https://track.example/a.mp3' }, off), { kind: 'offer-relay' });
  // The server follows the tracker to its own copy: the answer's time is in that copy, not the player's.
  assert.deepEqual(placementStep({ kind: 'blocked', original: 'https://track.example/a.mp3' }, on), { kind: 'ask', url: 'https://track.example/a.mp3', copy: 'servers' });
  assert.deepEqual(placementStep({ kind: 'failed' }, on), { kind: 'about-here' });
  // A build with no server can't ask anything.
  assert.deepEqual(placementStep({ kind: 'copy', url: 'https://cdn.example/a.mp3' }, { relayAllowed: true, relayConfigured: false }), { kind: 'about-here' });
});

test('the request carries the address, the quote, the guess and the length, never a note', () => {
  const body = JSON.parse(quoteRequestBody({ url: 'https://cdn.example/a.mp3', quote: QUOTE, atMs: 1_390_000, durationSeconds: 3_502.4 }));
  assert.deepEqual(body, { url: 'https://cdn.example/a.mp3', quote: QUOTE, atMs: 1_390_000, durationMs: 3_502_400 });
  assert.deepEqual(JSON.parse(quoteRequestBody({ url: 'u', quote: QUOTE, atMs: undefined, durationSeconds: Number.NaN })), { url: 'u', quote: QUOTE, atMs: 0 });
});

test('the answer: found only for a 200 with a time; busy, off, errors and nonsense are about here', () => {
  assert.deepEqual(readQuoteAnswer(200, { placed: true, startMs: 1_492_400 }), { placed: true, startMs: 1_492_400 });
  assert.deepEqual(readQuoteAnswer(200, { placed: false, reason: 'notHeard' }), { placed: false, reason: 'notHeard' });
  assert.deepEqual(readQuoteAnswer(429, { reason: 'busy' }), { placed: false, reason: 'busy' });
  assert.deepEqual(readQuoteAnswer(503, { error: 'disabled' }), { placed: false, reason: 'disabled' });
  assert.deepEqual(readQuoteAnswer(200, { placed: true }), { placed: false, reason: 'http-200' });
  assert.deepEqual(readQuoteAnswer(200, { placed: true, startMs: -1 }), { placed: false, reason: 'http-200' });
  assert.deepEqual(readQuoteAnswer(200, null), { placed: false, reason: 'http-200' });
  // The copy the server read comes back only as an address a page may play.
  assert.deepEqual(readQuoteAnswer(200, { placed: true, startMs: 5, audioUrl: 'https://cdn.example/final.mp3?t=1' }), { placed: true, startMs: 5, audioUrl: 'https://cdn.example/final.mp3?t=1' });
  for (const audioUrl of ['http://cdn.example/a.mp3', 'javascript:alert(1)', 'https://u:p@cdn.example/a.mp3', '/a.mp3', '', 7, `https://cdn.example/${'a'.repeat(5_000)}`]) {
    assert.deepEqual(readQuoteAnswer(200, { placed: true, startMs: 5, audioUrl }), { placed: true, startMs: 5 }, String(audioUrl).slice(0, 40));
  }
  assert.deepEqual(stateAfterAnswer({ placed: true, startMs: 5 }, 9), { kind: 'found', startMs: 5 });
  assert.deepEqual(stateAfterAnswer({ placed: false, reason: 'ambiguous' }, 9), { kind: 'about-here', atMs: 9 });
  // Play pressed before the answer: nothing jumps once the listener is listening.
  assert.deepEqual(stateAfterAnswer('played', 9), { kind: 'about-here', atMs: 9 });
  assert.equal(maySeekToFound(true), true);
  assert.equal(maySeekToFound(false), false);
});

test('a time in the server’s own copy moves the player to that copy first, or says about here', () => {
  const placed = { placed: true as const, startMs: 1_492_400 };
  // The player asked with its own copy: the time is in it.
  assert.deepEqual(foundMove(placed, 'players'), { kind: 'seek', startMs: 1_492_400 });
  assert.deepEqual(foundMove({ ...placed, audioUrl: 'https://cdn.example/b.mp3' }, 'players'), { kind: 'seek', startMs: 1_492_400 });
  // A tracker the browser couldn't follow: its dynamic ads may differ, so the player moves to the server's copy.
  assert.deepEqual(foundMove({ ...placed, audioUrl: 'https://cdn.example/b.mp3' }, 'servers'), { kind: 'swap-then-seek', url: 'https://cdn.example/b.mp3', startMs: 1_492_400 });
  // No copy named: a confident time would be in another copy.
  assert.deepEqual(foundMove(placed, 'servers'), { kind: 'about-here' });
  assert.deepEqual(foundMove({ placed: false, reason: 'notHeard' }, 'players'), { kind: 'about-here' });
  assert.deepEqual(foundMove({ placed: false, reason: 'notHeard' }, 'servers'), { kind: 'about-here' });
});

test('an Apple page or a post is a page to look up; any other address is the audio', () => {
  const isPage = (url: string) => url.includes('podcasts.apple.com');
  assert.deepEqual(quoteEpisodeAddress('https://podcasts.apple.com/us/podcast/x/id1?i=2', isPage), { pageUrl: 'https://podcasts.apple.com/us/podcast/x/id1?i=2' });
  assert.deepEqual(quoteEpisodeAddress('https://cdn.example/a.mp3', isPage), { audioUrl: 'https://cdn.example/a.mp3' });
});

test('kept notes read back field by field, and a broken row reads as none', () => {
  const kept = keptLinkNotes(link([{ number: 1, atMs: 1, quote: QUOTE }, { number: 2, note: 'n' }]), { kind: 'found', startMs: 7 }, '2026-12-18T00:00:00Z');
  assert.deepEqual(readKeptLinkNotes(JSON.parse(JSON.stringify(kept))), kept);
  assert.equal(readKeptLinkNotes(null), undefined);
  assert.equal(readKeptLinkNotes({ stops: 'x', keptAt: 'y' }), undefined);
  assert.deepEqual(readKeptLinkNotes({ stops: [{ number: 9 }, { number: 2, note: 3 }], keptAt: 'y' }), { stops: [{ number: 2 }], keptAt: 'y' });
});

test('kept notes list every stop, the first at the start the server found', () => {
  const stops = [{ number: 1, atMs: 1_390_000, quote: QUOTE }, { number: 2, atMs: 1_865_000, note: 'n' }];
  assert.deepEqual(linkNoteRows(stops, { includeFirst: true, firstStartMs: 1_492_000 }).map((r) => r.when), ['24:52', 'about 31:05']);
  assert.deepEqual(linkNoteRows(stops, { includeFirst: true }).map((r) => r.when), ['about 23:10', 'about 31:05']);
});

test('the card read aloud: the spoken clock, "from a link" without by, the plain about here with no quote', () => {
  assert.equal(spokenClock(1_492_400), '24 minutes 52');
  assert.equal(spokenClock(3_723_000), '1 hour 2 minutes 3');
  assert.equal(spokenClock(61_000), '1 minute 1');
  const withQuote = link([{ number: 1, atMs: 1, quote: QUOTE }]);
  assert.equal(cardLabel(withQuote, { kind: 'found', startMs: 1_492_000 }), `Quote the link says is from Claude: ${QUOTE}. Starts at 24 minutes 52.`);
  assert.equal(cardLabel(withQuote, { kind: 'about-here', atMs: 1 }), `Quote the link says is from Claude: ${QUOTE}. About here. Couldn’t hear these words.`);
  assert.equal(cardLabel({ episode: 'https://example.com/a.mp3', stops: [{ number: 1, atMs: 1, note: 'n' }] }, { kind: 'about-here', atMs: 1 }), 'Note from a link. About here.');
  assert.equal(cardLabel({ episode: 'https://example.com/a.mp3', stops: [{ number: 1, quote: QUOTE }] }, { kind: 'finding' }), `Quote from a link: ${QUOTE}. Finding these words.`);
});

test('the more line names the later stops and their times, as the app draws it', () => {
  const three = [{ number: 1, quote: QUOTE }, { number: 2, atMs: 1_865_000, note: 'a' }, { number: 3, atMs: 2_860_000, note: 'b' }];
  assert.equal(moreLine(three), '2 more link notes · 31:05, 47:40');
  assert.equal(moreLine(three, true), '2 more link notes');
  assert.equal(moreLine(three.slice(0, 2)), '1 more link note · 31:05');
  assert.equal(moreLine([{ number: 1, note: 'a' }, { number: 2, note: 'b' }, { number: 4, note: 'c' }]), '2 more link notes');
  assert.equal(moreLine([{ number: 1, note: 'a' }]), undefined);
  assert.equal(moreLine([]), undefined);
});

test('Keep counts and stores only the stops with a note, and names each link apart', () => {
  // quote2 of three words with no note2: refused, nothing to keep for it.
  const notes = link([{ number: 1, atMs: 1, quote: QUOTE, note: 'why' }, { number: 2, atMs: 5, quoteRefused: true }]);
  assert.equal(linkNoteCount(notes), 1);
  assert.deepEqual(keptLinkNotes(notes, undefined, 't').stops.map((stop) => stop.number), [1]);
  assert.equal(linkNoteCount(link([{ number: 1, quote: QUOTE }])), 0, 'no Keep for a link with no notes');

  const a = linkNotesDigest(notes);
  assert.match(a, /^[0-9a-f]{14}$/);
  assert.equal(linkNotesDigest(notes), a, 'the same link is the same row');
  assert.notEqual(linkNotesDigest({ ...notes, by: 'Other' }), a);
  assert.notEqual(linkNotesDigest(link([{ number: 1, atMs: 1, quote: QUOTE, note: 'why not' }, { number: 2, atMs: 5, quoteRefused: true }])), a);
  // The key keeps an episode id with colons whole.
  const episodeId = 'link:quote#https://a.example/ep.mp3';
  assert.deepEqual(readLinkNotesKey(linkNotesKey(episodeId, a)), { episodeId, digest: a });
  assert.equal(readLinkNotesKey(episodeId), undefined, 'a key with no digest reads as none');
  assert.equal(readLinkNotesKey(`:${a}`), undefined);
});
