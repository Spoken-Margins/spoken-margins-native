import assert from 'node:assert/strict';
import { test } from 'node:test';

import { characterCount } from './swift.ts';
import { boundedTitle, packetTitle, TITLE_MAX_SCALARS, UNTITLED } from './title.ts';
import { titlesAgree } from './title-agree.ts';

const scalars = (text: string): number => [...text].length;
const graphemes = (text: string): string[] => [...new Intl.Segmenter('en', { granularity: 'grapheme' }).segment(text)].map((s) => s.segment);

// The app's neighbouring inputs (SharedItemTitleTests, #6445): every row's cut is at most 500 scalars, never splits a
// character, and a title of 500 or fewer characters is sent exactly as it was.
const rows: Array<[string, string]> = [
  ['exactly 500 scalars', 'a'.repeat(500)],
  ['501 scalars', 'a'.repeat(501)],
  ['600 words', 'word '.repeat(120)],
  ['500 NFD accents', 'e\u0301'.repeat(500)],
  ['600 NFD accents', 'e\u0301'.repeat(600)],
  ['Devanagari conjuncts', '\u0915\u094D\u0937'.repeat(600)],
  ['ZWJ emoji', '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}'.repeat(600)],
  ['flags', '\u{1F1FA}\u{1F1F8}'.repeat(600)],
  ['tabs and newlines', `${'Long title\t\n  '.repeat(60)}end`],
  ['whitespace only', ' \t\n'.repeat(400)],
];

for (const [name, title] of rows) {
  test(`a packet title from ${name} passes every reader's count and splits no character`, () => {
    const sent = packetTitle(title);
    if (sent !== title) assert.ok(scalars(sent) <= TITLE_MAX_SCALARS, `${name}: ${scalars(sent)} scalars`);
    assert.ok(characterCount(sent) >= 1 && characterCount(sent) <= 500, name);
    assert.ok(sent.trim() !== '', name);
    if (characterCount(title) <= 500) {
      assert.equal(sent, title, `${name}: sent unchanged`);
    } else if (sent !== UNTITLED) {
      const whole = graphemes(title.normalize('NFC'));
      for (const part of graphemes(sent)) assert.ok(part === ' ' || whole.includes(part), `${name}: ${JSON.stringify(part)} is a whole character`);
    }
    assert.equal(boundedTitle(boundedTitle(title)), boundedTitle(title), `${name}: idempotent`);
  });
}

test('a title of 500 characters is sent as it is, however many scalars it holds', () => {
  const accents = 'e\u0301'.repeat(500);
  assert.equal(characterCount(accents), 500);
  assert.equal(packetTitle(accents), accents);
});

test('a long title is cut at the most whole characters within 500 scalars', () => {
  assert.equal(packetTitle('a'.repeat(501)), 'a'.repeat(500));
  // Five scalars per family: 100 families fit, the 101st doesn't.
  const family = '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}';
  assert.equal(packetTitle(family.repeat(600)), family.repeat(100));
  assert.equal(packetTitle('\u0915\u094D\u0937'.repeat(600)), '\u0915\u094D\u0937'.repeat(166));
  assert.equal(packetTitle('\u{1F1FA}\u{1F1F8}'.repeat(600)), '\u{1F1FA}\u{1F1F8}'.repeat(250));
  // NFD accents compose first: 600 é become 600 one-scalar characters, cut to 500.
  assert.equal(packetTitle('e\u0301'.repeat(600)), '\u00e9'.repeat(500));
});

test('NFD and NFC copies of one long title, or one with doubled spaces, are cut alike', () => {
  const nfc = `${'Caf\u00e9 \u00e9conomie '.repeat(50)}end`;
  const nfd = nfc.normalize('NFD');
  assert.equal(boundedTitle(nfd), boundedTitle(nfc));
  assert.equal(boundedTitle(nfc.replaceAll(' ', '  ')), boundedTitle(nfc));
});

test('a blank title is sent as Untitled', () => {
  assert.equal(packetTitle(''), UNTITLED);
  assert.equal(packetTitle(' \t\n'.repeat(400)), UNTITLED);
});

test('a cut title agrees with the full one; titles that differ before the cut do not', () => {
  const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();
  const full = `${'A long episode title '.repeat(40)}the end`;
  assert.ok(titlesAgree(boundedTitle(full), full, same));
  assert.ok(titlesAgree(full, boundedTitle(full), same));
  assert.ok(titlesAgree('Short', 'short', same), 'whole titles agree as before');
  assert.ok(!titlesAgree('Short', 'Other', same));
  assert.ok(!titlesAgree(`B${full}`, full, same));
});
