#!/usr/bin/env python3
"""Checks that would catch a broken truth map or a rule that drifted from the app's.

    python3 test_core.py            (made-up text, no corpus)
    python3 test_core.py --work DIR (the same checks on real documents as well)
"""
import argparse, json, sys
from pathlib import Path
import numpy as np
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import core
from core import Copy, Truth, app_place, quote_check

STEMS = ['river', 'market', 'the', 'of', 'a', 'and', 'in', 'to', 'green', 'copper', 'letters', 'winter', 'Café', "don't", 'engine',
         'north', 'seven', 'quiet', 'harbour', 'paper', 'was', 'is', 'that', 'light', '1850', 'station', 'bridge', 'mill', 'song', 'field']


def made_up(rng, paragraphs=60):
    return [['body', ' '.join(str(rng.choice(STEMS)) + str(rng.choice(['', '', '', ',', '.'])) for _ in range(int(rng.integers(20, 90))))]
            for _ in range(paragraphs)]


def words_only(blocks):
    return Copy([[kind, text] for kind, text in blocks])


def edited(copy, rng, swap=0.01):
    """A copy with known edits. Returns (copy, map): passages deleted, moved and added, words swapped."""
    n, pieces, cursor = copy.n, [], 0
    while cursor < n:
        size = int(rng.integers(15, 120))
        pieces.append(list(range(cursor, min(n, cursor + size)))); cursor += size
    order = []
    moved = []
    for piece in pieces:
        roll = rng.random()
        if roll < 0.10:
            continue                                   # deleted
        if roll < 0.14 and len(piece) >= 25:
            moved.append(piece); continue
        order.append(piece)
    for piece in moved:
        order.insert(int(rng.integers(len(order) + 1)), piece)
    out, truth = [], np.full(n, -1)
    for piece in order:
        if rng.random() < 0.08:                        # added words, drawn from the text so that they look like it
            out += [copy.words[int(k)] for k in rng.integers(n, size=40)]
        for k in piece:
            if rng.random() < swap:
                out.append('zz%d' % rng.integers(10 ** 6))
            else:
                truth[k] = len(out); out.append(copy.words[k])
    return Copy([['body', ' '.join(out)]]), truth


def check_rule_matches_app(copy, other, rng, tries):
    names = {core.NOT_FOUND: quote_check.NOT_FOUND, core.AMBIGUOUS: quote_check.AMBIGUOUS, core.TOO_SHORT: quote_check.TOO_SHORT}
    for _ in range(tries):
        n = int(rng.integers(3, 15))
        quote = copy.quote(int(rng.integers(copy.n - n)), n)
        if rng.random() < 0.3:
            quote = quote.replace(' ', '', 1)
        place = app_place(other, quote)
        assert names.get(place if not isinstance(place, tuple) else None, quote_check.FOUND) == quote_check.check(other.text, quote), repr(quote)


def check_identity(copy, rng, tries):
    truth = Truth(copy, copy)
    assert np.array_equal(truth.sure, np.arange(copy.n)), 'identity map is not the identity'
    for _ in range(tries):
        n = int(rng.integers(3, 21))
        i = int(rng.integers(copy.n - n))
        # The raw slice, not `quote`: with its line breaks squeezed, a phrase that wraps at its true place and doesn't at
        # its twin is found once, at the twin. That is a fault of the app's first step, measured in run.py.
        place = app_place(copy, copy.text[copy.start[i]:copy.end[i + n - 1]], gate=False)
        assert truth.judge(i, n, place) in (core.RIGHT, core.AMBIGUOUS), (i, n, place)


def check_deletion(copy):
    a, b = copy.n // 3, copy.n // 3 + 150
    cut = Copy([['body', copy.text[:copy.start[a]]], ['body', copy.text[copy.start[b]:]]])
    truth = Truth(copy, cut)
    inside = [truth.share(i, 8) for i in range(a + 8, b - 16)]
    assert max(inside) < 0.5, 'a planted deletion must be absent'
    assert truth.share(a - 30, 8) == 1 and truth.share(b + 20, 8) == 1
    far = cut.n - 9 if a < cut.n // 2 else 1
    assert truth.judge((a + b) // 2, 8, (far, far + 8)) == core.WRONG, 'a placement of deleted words far away must be wrong'


def map_errors(copy, rng):
    """Shares of words the truth map gets wrong on known edits: (sent to the wrong word, missed, called sure though deleted)."""
    other, known = edited(copy, rng)
    sure, weak = core.align(copy.ids, other.ids)
    there = known >= 0
    return (float(np.mean((sure >= 0) & there & (sure != known))), float(np.mean(there & (sure < 0))), float(np.mean(~there & (sure >= 0))))


def check_near(rng):
    q = np.array([1, 2, 3, 4, 5]); t = np.array([9, 9, 1, 2, 7, 4, 5, 9, 1, 2, 3, 4, 5, 9])
    for k in range(10):
        core.VOCAB[f'#{k}']
    assert core.best_two(q, t, core.distances(q, t), 0, len(t)) == (0, 8, 13, 1)
    for _ in range(200):
        q, t = rng.integers(0, 8, int(rng.integers(1, 65))), rng.integers(0, 8, 300)
        assert np.array_equal(core.distances(q, t), core.sellers(q, t)[0])


def check_damage(copy, rng):
    for how in ('ocr', 'hyphen'):
        new, place = core.damaged_copy(copy, how, rng)
        same = np.mean([copy.words[k] == new.words[place[k]] for k in range(copy.n)])
        assert same > 0.8, (how, same)
        changed = [k for k in range(copy.n) if copy.words[k] != new.words[place[k]]]
        assert changed, how


if __name__ == '__main__':
    parser = argparse.ArgumentParser(); parser.add_argument("--work", type=Path); parser.add_argument("--rule-check", action="store_true")
    args = parser.parse_args()
    rng = np.random.default_rng(1)
    check_near(rng)
    copies = [('made up', words_only(made_up(rng)))]
    if args.work:
        manifest = json.loads((HERE / 'manifest.json').read_text())
        names = sorted(manifest)
        for name in [names[int(k)] for k in rng.choice(len(names), 12, replace=False)]:
            entry = manifest[name]['copies']
            copies.append((name, Copy.load(args.work / 'corpus' / entry[sorted(entry)[0]]['file'])))
    for name, copy in copies:
        check_identity(copy, rng, 300)
        check_deletion(copy)
        other, _ = edited(copy, rng)
        tries = 150 if copy.n < 20000 else 12
        if args.rule_check or not args.work: check_rule_matches_app(copy, copy, rng, tries); check_rule_matches_app(copy, other, rng, tries)
        check_damage(copy, rng)
        wrong, missed, false = map_errors(copy, rng)
        print(f'{name}: {copy.n} words; truth map on known edits: wrong word {wrong:.4%}, missed {missed:.3%}, sure though deleted {false:.3%}')
        if name != 'made up':     # the made-up text has 30 distinct words, far more repetitive than prose
            assert wrong < 0.003 and missed < 0.02 and false < 0.01
    print('ok')
