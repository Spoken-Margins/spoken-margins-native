#!/usr/bin/env python3
"""Check stop quotes the way Spoken Margins places them (#6472).

An AI that writes stops for Spoken Margins can run this on the text it has open, before it sends them:

    python3 quote_check.py ARTICLE.txt "First quote, copied exactly" "Second quote"
    python3 quote_check.py ARTICLE.txt --quotes QUOTES.txt     (one quote per line)
    python3 quote_check.py - "A quote" < ARTICLE.txt           (the text on standard input)

It prints one line per quote: `found`, `not found`, `ambiguous` (the words occur in more than one place) or `too short`
(under 24 characters, which the app drops before it looks), then the quote. Send only the quotes it finds. Exit codes: 0 every quote was found, 1 one was not, 2 the command line is wrong.

Standard library only: no network, no server, nothing to install.

The rule is the app's, ported from `StopLayerReply.read` (SessionKit) and `PortableArticleAnchorResolver.resolve` and
`StopLayerPlan.placement` (SessionKitSharing), under `Packages/SessionKit/Sources/`. That Swift code is the authority; this follows it, never the other way
round. `Contracts/fixtures/quote-check/cases.json` is the table both sides are tested on, so they can't drift apart.
In order:

0. The quote is trimmed and cut to its first 1,000 characters; under 24 characters it is too short.
1. The quote, trimmed, occurs exactly once in the text: found.
2. Otherwise its words (runs of letters and digits, case and accents folded) occur in that order: once is found, more
   than once is ambiguous. Punctuation, quote marks, dashes and spacing between the words don't matter.
3. When the words occur nowhere, its letters and digits alone (every space and mark dropped, at least 12 of them) are
   looked for, for a copy that lost or gained word breaks. Only one hit counts; anything else is not found.

The text checked is the AI's copy. The listener's phone may hold a slightly different one (a paywall, a PDF's text
layer), so a quote found here is likely, not certain, to be found there.
"""
from __future__ import annotations

import argparse
import sys
import unicodedata
from pathlib import Path

FOUND = 'found'
NOT_FOUND = 'not found'
AMBIGUOUS = 'ambiguous'
TOO_SHORT = 'too short'

# StopLayerReply.minQuoteCharacters and maxQuoteCharacters, counted in characters as Swift counts them.
MIN_QUOTE_CHARACTERS = 24
MAX_QUOTE_CHARACTERS = 1_000

# PortableArticleAnchorResolver.compactMatchMinimumLength: a shorter letter run lands inside unrelated words too easily.
COMPACT_MINIMUM_LETTERS = 12


def _is_word_char(char: str) -> bool:
    """`[\\p{L}\\p{N}]`: a letter or a number of any script."""
    return unicodedata.category(char)[0] in 'LN'


def _fold(text: str) -> str:
    """Case and accents folded, as Foundation's `.caseInsensitive, .diacriticInsensitive` folding and `lowercased()`."""
    decomposed = unicodedata.normalize('NFD', text)
    stripped = ''.join(c for c in decomposed if unicodedata.category(c) != 'Mn')
    return unicodedata.normalize('NFC', stripped).casefold()


def _tokens(text: str) -> list[str]:
    """The folded runs of letters and digits (`normalizedTokens`)."""
    tokens: list[str] = []
    start = None
    for index, char in enumerate(text):
        if _is_word_char(char):
            if start is None:
                start = index
        elif start is not None:
            tokens.append(_fold(text[start:index]))
            start = None
    if start is not None:
        tokens.append(_fold(text[start:]))
    return tokens


def _clusters(text: str) -> list[str]:
    """Characters as Swift counts them, near enough: a base character with the combining marks after it."""
    clusters: list[str] = []
    for char in text:
        if clusters and unicodedata.category(char)[0] == 'M':
            clusters[-1] += char
        else:
            clusters.append(char)
    return clusters


def _cluster_is_word_char(cluster: str) -> bool:
    return _is_word_char(cluster[0])


def _letters(clusters: list[str]) -> list[tuple[str, int]]:
    """Each folded letter or digit with the cluster it came from (`CompactLetterIndex.letters`)."""
    result: list[tuple[str, int]] = []
    for position, cluster in enumerate(clusters):
        if not all(unicodedata.category(c)[0] in 'LMN' for c in cluster):
            continue
        for letter in _fold(cluster):
            if _is_word_char(letter):
                result.append((letter, position))
    return result


def _letter_runs(clusters: list[str]) -> int:
    runs = 0
    in_run = False
    for cluster in clusters:
        is_word = _cluster_is_word_char(cluster)
        if is_word and not in_run:
            runs += 1
        in_run = is_word
    return runs


def _exact_count(quote: str, text: str) -> int:
    count = 0
    cursor = 0
    while True:
        found = text.find(quote, cursor)
        if found < 0:
            return count
        count += 1
        cursor = found + len(quote)


def _token_count(quote: str, text: str) -> int:
    needle = _tokens(quote)
    haystack = _tokens(text)
    if not needle or len(haystack) < len(needle):
        return 0
    width = len(needle)
    return sum(1 for start in range(len(haystack) - width + 1) if haystack[start:start + width] == needle)


def _compact_count(quote: str, text: str) -> int:
    """Hits of the quote's letters with every break dropped, stopping at two (`compactLetterMatches`)."""
    quote_clusters = _clusters(quote)
    needle = [letter for letter, _ in _letters(quote_clusters)]
    if len(needle) < COMPACT_MINIMUM_LETTERS:
        return 0
    source = _clusters(text)
    haystack = _letters(source)
    if len(haystack) < len(needle):
        return 0
    quote_runs = _letter_runs(quote_clusters)
    letters_only = [letter for letter, _ in haystack]
    hits = 0
    for start in range(len(haystack) - len(needle) + 1):
        if letters_only[start:start + len(needle)] != needle:
            continue
        first = haystack[start][1]
        last = haystack[start + len(needle) - 1][1] + 1
        starts_inside_word = first > 0 and _cluster_is_word_char(source[first - 1])
        ends_inside_word = last < len(source) and _cluster_is_word_char(source[last])
        # Where the copy breaks its words the way the quote does, the word search would have found it, so a hit that
        # starts or ends inside a word is letters lining up by chance.
        if not (starts_inside_word or ends_inside_word) or _letter_runs(source[first:last]) != quote_runs:
            hits += 1
            if hits > 1:
                break
    return hits


def check(text: str, quote: str) -> str:
    """`found`, `not found`, `ambiguous` or `too short`: what Spoken Margins does with this quote as a stop in `text`."""
    # Only the quote is made NFC (`StopLayerReply.cleanQuote`). The text stays as it is: Foundation's `range(of:)`
    # treats composed and decomposed accents as equal, so only the exact search compares an NFC copy of it.
    quote = unicodedata.normalize('NFC', quote).strip()
    if not quote:
        return NOT_FOUND
    clusters = _clusters(quote)
    if len(clusters) < MIN_QUOTE_CHARACTERS:
        return TOO_SHORT
    quote = ''.join(clusters[:MAX_QUOTE_CHARACTERS]).strip()
    if _exact_count(quote, unicodedata.normalize('NFC', text)) == 1:
        return FOUND
    words = _token_count(quote, text)
    if words == 1:
        return FOUND
    if words > 1:
        return AMBIGUOUS
    return FOUND if _compact_count(quote, text) == 1 else NOT_FOUND


def _read_text(path: str) -> str:
    if path == '-':
        return sys.stdin.read()
    return Path(path).read_text(encoding='utf-8')


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description='Check stop quotes the way Spoken Margins places them: found, not found, ambiguous or too short.')
    parser.add_argument('text', help='the text the quotes come from, as a UTF-8 file; - reads standard input')
    parser.add_argument('quotes', nargs='*', help='the quotes, each copied exactly')
    parser.add_argument('--quotes', dest='quotes_file', metavar='FILE', help='a UTF-8 file of quotes, one per line')
    args = parser.parse_args(argv)
    quotes = list(args.quotes)
    try:
        if args.quotes_file:
            quotes += [line for line in Path(args.quotes_file).read_text(encoding='utf-8').splitlines() if line.strip()]
        text = _read_text(args.text)
    except (OSError, UnicodeDecodeError) as error:
        print(f'quote_check: {error}', file=sys.stderr)
        return 2
    if not quotes:
        parser.print_usage(sys.stderr)
        print('quote_check: give at least one quote', file=sys.stderr)
        return 2
    results = [(check(text, quote), quote) for quote in quotes]
    for result, quote in results:
        print(f'{result}\t{quote.strip()}')
    return 0 if all(result == FOUND for result, _ in results) else 1


if __name__ == '__main__':
    sys.exit(main())
