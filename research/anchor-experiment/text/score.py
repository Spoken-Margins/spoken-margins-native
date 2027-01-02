"""Score the rules on the measured quotes. Thresholds are picked on TUNE documents; see `run.py`."""
import itertools, json, re
from pathlib import Path
import numpy as np
import core
from core import AMBIGUOUS, NEAR, NOT_FOUND, RIGHT, TOO_SHORT, UNCERTAIN, WRONG, Copy, Truth
import run
from run import CONDITIONS, HERE, KINDS, LENGTHS, LONGEST, PAIRS, POLICIES, split, work_of

OUTCOMES = ['right', 'near', 'wrong', 'ambiguous', 'not_found']
WRONG_COST = 20      # fixed before any result was seen: one wrong placement undoes twenty right ones
MIDDLE = (6, 12)     # the owner's guess


class Table(dict):
    def pick(self, mask):
        return Table({k: v[mask] for k, v in self.items()})

    @property
    def size(self):
        return len(self['n'])


def load(work):
    parts, names, pairs = [], [], []
    for path in sorted((work / 'features').glob('*.npz')):
        name, pair = path.name[:-4].split('.')
        part = dict(np.load(path))
        parts.append(part); names += [name] * len(part['n']); pairs += [pair] * len(part['n'])
    table = Table({k: np.concatenate([p[k] for p in parts]) for k in parts[0]})
    table['name'], table['pair'] = np.array(names), np.array(pairs)
    table['type'] = np.array([p.split('-')[0] for p in pairs])
    table['work'] = np.array([work_of(n) for n in names])
    sides = {n: split(n) for n in set(names)}
    table['split'] = np.array([sides[n] for n in names])
    table['condition'] = np.array(CONDITIONS)[table['condition'].astype(int)]
    stats = {}
    for line in open(work / 'pairs.jsonl'):
        name, pair, stat = json.loads(line); stats[name, pair] = stat
    # Only books are split on this: two Gutenberg files of one title may be different texts (old spelling, a revised edition).
    kept = {k: v['still_there'] if k[1].startswith('book') else 1.0 for k, v in stats.items()}
    table['kept'] = np.array([kept[n, p] for n, p in zip(names, pairs)])
    return table, stats


# --- rules: each takes the table and returns an outcome code per quote --------------------------------------------

def given(ok, outcome, otherwise=NOT_FOUND):
    return np.where(ok, outcome, otherwise)


def cap(t, share):
    return np.floor(share * t['n'] + 1e-9)


def app(t):
    return t['app']


def app_any_length(t):
    return t['app_free']


def words(t):
    return t['words']


def packet(t):
    return t['packet']


def app_repeats_stay_ambiguous(t):
    """The app's rule without its first step's override: words that occur twice stay ambiguous however they are punctuated."""
    return np.where((t['app'] > 0) & (t['hits'] > 1), AMBIGUOUS, t['app'])


def near(t, share, lead):
    """(c) The nearest stretch, when few enough words differ and the next best place is `lead` words worse."""
    close = t['near_d'] <= cap(t, share)
    return np.where(~close, NOT_FOUND, np.where(t['near_2'] - t['near_d'] >= lead, t['near_judge'], AMBIGUOUS))


def near_with_before(t, share, lead):
    """(e) Near match of the 8 words before and the quote as one run."""
    close = t['long_d'] <= np.floor(share * t['long_n'] + 1e-9)
    return np.where(~close, NOT_FOUND, np.where(t['long_2'] - t['long_d'] >= lead, t['long_judge'], AMBIGUOUS))


def near_hint(t, hint, share, lead, reach):
    """(d) The same inside a window round the claimed position, and nowhere else."""
    close = (t[f'{hint}_in_d'] <= cap(t, share)) & (t[f'{hint}_in_d'] < 99)
    return np.where(~close, NOT_FOUND, np.where(t[f'{hint}_in_2'] - t[f'{hint}_in_d'] >= lead, t[f'{hint}_in_judge'], AMBIGUOUS))


def hint_breaks_ties(t, hint, reach):
    """(d) The app's rule; when the words repeat, the repeat nearest the claimed position if no other is half as near."""
    nearest = (t[f'{hint}_gap'] <= reach) & (t[f'{hint}_gap2'] >= 2 * np.maximum(t[f'{hint}_gap'], reach / 2))
    return np.where((t['app'] == AMBIGUOUS) & nearest, t[f'{hint}_judge'], t['app'])


def hint_checks(t, hint, reach):
    """(d) As above, and a single hit is refused when it is further than `reach` from the claimed position."""
    base = hint_breaks_ties(t, hint, reach)
    gap = np.where(t['hits'] == 1, t[f'{hint}_gap'], t[f'{hint}_near_gap'])
    return np.where((t['app'] > 0) & (gap > reach), NOT_FOUND, base)


def context_breaks_ties(t, least, lead):
    """(e) The app's rule; repeats are told apart by the 8 words before the quote."""
    return np.where((t['app'] == AMBIGUOUS) & (t['ctx'] >= least) & (t['ctx_lead'] >= lead), t['ctx_judge'], t['app'])


def context_checks(t, least, lead):
    """(e) As above, and a single hit is refused when too few of those 8 words come before it."""
    base = context_breaks_ties(t, least, lead)
    here = np.where(t['hits'] == 1, t['ctx'], t['near_ctx'])
    return np.where((t['app'] > 0) & (here < least), NOT_FOUND, base)


def careful(t, share, lead, context, bits, hint=None, reach=None):
    """(f) Near match whose place is confirmed by the words before it, and whose words are rare enough to mean something."""
    base = near(t, share, lead)
    ok = (t['near_ctx'] >= context) & (t['near_bits'] >= bits)
    if hint:
        ok &= t[f'{hint}_near_gap'] <= reach
    return np.where((base > 0) & ~ok, NOT_FOUND, base)


def two_step(t, share, lead, context, bits):
    """(f) The app's placement when the words before the quote agree, else the careful near match."""
    here = np.where(t['hits'] == 1, t['ctx'], t['near_ctx'])
    return np.where((t['app_free'] > 0) & (here >= context), t['app_free'], careful(t, share, lead, context, bits))


def layered(t, share, lead, context):
    """(f) The words once: place them, if at least `context` of the 8 words before agree. Otherwise the 8 words before and the quote, nearly.

    Added after the first look at TEST, which showed exact words and near matches fail in different places. Its settings come from TUNE.
    """
    exact = app_repeats_stay_ambiguous(t)
    here = np.where(t['hits'] == 1, t['ctx'], t['near_ctx'])
    return np.where((exact > 0) & (here >= context), exact, near_with_before(t, share, lead))


GRID = {
    'layered': (layered, dict(share=[.1, .15, .2, .25, .3, .35, .4, .45], lead=[1, 2, 3, 4, 5, 6], context=[0, .125, .25, .375, .5])),
    'near': (near, dict(share=[0, .1, .15, .2, .25, .34, .4, .5], lead=[1, 2, 3, 4])),
    'near_with_before': (near_with_before, dict(share=[.1, .15, .2, .25, .3, .34, .4, .45, .5], lead=[1, 2, 3, 4, 5])),
    'context_breaks_ties': (context_breaks_ties, dict(least=[.25, .375, .5, .625, .75], lead=[.125, .25, .375, .5])),
    'context_checks': (context_checks, dict(least=[.125, .25, .375, .5, .625, .75], lead=[.125, .25, .375, .5])),
    'careful': (careful, dict(share=[.1, .15, .2, .25, .34, .4, .5], lead=[1, 2, 3], context=[.25, .375, .5, .625, .75], bits=[-99, 0, 10, 20, 30])),
    'two_step': (two_step, dict(share=[.1, .15, .2, .25, .34, .4, .5], lead=[1, 2, 3], context=[.25, .375, .5, .625, .75], bits=[-99, 0, 10, 20, 30])),
}
for hint, (_, window) in run.HINTS.items():
    reaches = [window / 5, window / 3, window / 2, window]
    GRID[f'hint_breaks_ties_{hint}'] = (hint_breaks_ties, dict(hint=[hint], reach=reaches))
    GRID[f'hint_checks_{hint}'] = (hint_checks, dict(hint=[hint], reach=reaches))
    GRID[f'near_in_window_{hint}'] = (near_hint, dict(hint=[hint], share=[0, .1, .2, .25, .34], lead=[1, 2, 3], reach=[window]))
    GRID[f'careful_{hint}'] = (careful, dict(share=[.1, .2, .25, .34, .4, .5], lead=[1, 2], context=[.125, .25, .375, .5], bits=[-99, 10, 20], hint=[hint], reach=reaches))
FIXED = {'app': app, 'app_any_length': app_any_length, 'exact_words': words, 'app_packet_context': packet,
         'app_repeats_stay_ambiguous': app_repeats_stay_ambiguous}


def worth(t, outcome, cost=WRONG_COST):
    """Mean over the three kinds of text of (right - cost x wrong), among quotes the truth map is sure of."""
    scores = []
    for kind in np.unique(t['type']):
        m = (t['type'] == kind) & (outcome != UNCERTAIN)
        scores.append(np.mean(outcome[m] == RIGHT) - cost * np.mean(outcome[m] == WRONG))
    return float(np.mean(scores))


def tune(t):
    """Best settings on TUNE: random places, 6 to 12 words, every kind of damage, each condition weighing the same."""
    t = t.pick((t['split'] == 'tune') & (t['policy'] == 'random') & (t['n'] >= MIDDLE[0]) & (t['n'] <= MIDDLE[1]))
    by = [t.pick(t['condition'] == c) for c in CONDITIONS]
    chosen = {}
    for name, (rule, options) in GRID.items():
        best = max((tuple(v) for v in itertools.product(*options.values())),
                   key=lambda v: np.mean([worth(b, rule(b, **dict(zip(options, v)))) for b in by]))
        chosen[name] = dict(zip(options, best))
        if name in ('layered', 'near_with_before'):      # the same rules for an owner to whom a wrong place costs ten times more
            strict = max((tuple(v) for v in itertools.product(*options.values())),
                         key=lambda v: np.mean([worth(b, rule(b, **dict(zip(options, v))), 10 * WRONG_COST) for b in by]))
            chosen[name + '_strict'] = {**dict(zip(options, strict)), 'rule': name}
        chosen[name]['tune_worth'] = round(float(np.mean([worth(b, rule(b, **dict(zip(options, best)))) for b in by])), 4)
    return chosen


def rules(chosen):
    table = dict(FIXED)
    for name, (rule, _) in GRID.items():
        settings = {k: v for k, v in chosen[name].items() if k != 'tune_worth'}
        table[name] = lambda t, rule=rule, settings=settings: rule(t, **settings)
    for name in [k for k in chosen if k.endswith('_strict')]:
        settings = {k: v for k, v in chosen[name].items() if k != 'rule'}
        table[name] = lambda t, rule=GRID[chosen[name]['rule']][0], settings=settings: rule(t, **settings)
    return table


# --- intervals ----------------------------------------------------------------------------------------------------

DRAWS = 1000


def rates(works, outcome, draws=DRAWS):
    """Rates with 95% intervals from resampling whole documents. Uncertain quotes are left out and counted."""
    sure = outcome != UNCERTAIN
    codes = {'right': [RIGHT], 'near': [NEAR], 'wrong': [WRONG], 'ambiguous': [AMBIGUOUS], 'not_found': [NOT_FOUND, TOO_SHORT]}
    documents, at = np.unique(works, return_inverse=True)
    n = np.bincount(at[sure], minlength=len(documents)).astype(float)
    result = {'n': int(sure.sum()), 'documents': len(documents), 'left_out_uncertain': int((~sure).sum())}
    if not result['n']:
        return result
    picks = np.random.default_rng(7).integers(0, len(documents), (draws, len(documents)))
    total = n[picks].sum(1)
    for name, which in codes.items():
        count = np.bincount(at[sure & np.isin(outcome, which)], minlength=len(documents)).astype(float)
        sample = count[picks].sum(1) / np.maximum(total, 1)
        low, high = np.percentile(sample, [2.5, 97.5])
        if count.sum() == 0:
            high = 1 - 0.05 ** (1 / result['n'])     # no event: the 95% bound for independent quotes, so optimistic
        result[name] = round(100 * count.sum() / n.sum(), 3)
        if name in ('right', 'wrong'):
            result[name] = [result[name], round(100 * low, 3), round(100 * high, 3)]
    result['wrong_count'] = int(np.sum(outcome == WRONG))
    # The gloomiest reading: every quote the truth map could not call was placed wrong.
    result['wrong_if_uncertain_are_wrong'] = round(100 * float(np.mean((outcome == WRONG) | ~sure)), 3)
    return result


def wrong_kinds(t, outcome):
    """Why the wrong ones are wrong, by what is known about the quote in the text it came from."""
    bad = t.pick(outcome == WRONG)
    gone, twice = bad['share'] < 0.5, bad['source_hits'] > 1
    kinds = {'passage gone, a repeat of its words is left': gone & twice,
             'passage gone, words were unique, but a near repeat is left': gone & ~twice & (bad['source_second'] <= 2),
             'passage gone, words were unique, nothing within 2 words of them': gone & ~twice & (bad['source_second'] > 2),
             'passage there, its words changed or broken, a repeat still matches': ~gone & twice,
             'passage there, words were unique in the source': ~gone & ~twice}
    documents, counts = np.unique(bad['name'], return_counts=True)
    top = np.argsort(counts)[::-1][:5]
    return {'wrong': bad.size, 'documents': len(documents), 'most': {str(documents[k]): int(counts[k]) for k in top},
            'why': {k: int(v.sum()) for k, v in kinds.items()},
            'block': {k: v for j, k in enumerate(KINDS) if (v := int(np.sum(bad['kind'] == j)))}}


def proportion(works, hit, draws=DRAWS):
    documents, at = np.unique(works, return_inverse=True)
    n, k = np.bincount(at).astype(float), np.bincount(at, weights=hit.astype(float))
    picks = np.random.default_rng(7).integers(0, len(documents), (draws, len(documents)))
    low, high = np.percentile(k[picks].sum(1) / n[picks].sum(1), [2.5, 97.5])
    return [round(100 * k.sum() / n.sum(), 3), round(100 * low, 3), round(100 * high, 3)]


# --- uniqueness in the text the quote came from ---------------------------------------------------------------------

def uniqueness(work):
    rows = [r for r in json.loads((work / 'repeats.json').read_text())]
    result = {}
    groups = {'wiki': lambda r: r['copy'] == 'now', 'paper': lambda r: r['copy'] == 'xml', 'paper_pdf_text': lambda r: r['copy'] == 'pdf',
              'book': lambda r: r['copy'] == 'a'}
    everything = lambda r: r['copy'] != 'pdf'
    sizes = {'under_6k_words': (0, 6000), '6k_to_15k': (6000, 15000), '15k_to_60k': (15000, 60000), 'over_60k': (60000, 10 ** 9)}
    for name, which in {**groups, 'all_web_and_books': everything,
                        **{k: (lambda r, lo=lo, hi=hi: everything(r) and lo <= r['words'] < hi) for k, (lo, hi) in sizes.items()}}.items():
        some = [r for r in rows if which(r) and split(r['name']) == 'test']
        if not some:
            continue
        entry = {'documents': len(some), 'median_words': int(np.median([r['words'] for r in some])), 'repeated_percent': {}, 'repeated_by_kind': {}}
        for n in map(str, LENGTHS):
            windows = np.array([r['by_length'][n]['windows'] for r in some], float); again = np.array([r['by_length'][n]['repeated'] for r in some], float)
            picks = np.random.default_rng(7).integers(0, len(some), (DRAWS, len(some)))
            share = again / windows       # every document weighs the same, as a listener meets documents, not words
            entry['repeated_percent'][n] = [round(100 * x, 3) for x in (share.mean(), *np.percentile(share[picks].mean(1), [2.5, 97.5]))]
            kinds = {k: sum(r['by_length'][n][k] for r in some) for k in [*KINDS, 'numbers']}
            entry['repeated_by_kind'][n] = {k: v for k, v in kinds.items() if v}
        entry['kind_words'] = {k: v for k in KINDS if (v := sum(r['kind_words'][k] for r in some))}
        for q in ('0.99', '0.999'):
            needed = [r['shortest'][q] or 999 for r in some]
            entry[f'words_for_{q}'] = {'median': float(np.median(needed)), 'p90': float(np.percentile(needed, 90)), 'max': int(max(needed)),
                                       'worst': max(some, key=lambda r: r['shortest'][q] or 999)['name']}
            entry[f'documents_reaching_{q}_by_length'] = {str(n): sum(x <= n for x in needed) for n in LENGTHS}
        total = np.mean([np.array(r['unique_at']) / sum(r['unique_at']) for r in some], axis=0)
        running = np.cumsum(total)
        entry['shortest_unique_quote'] = {k: int(np.searchsorted(running, v)) for k, v in
                                          {'median': .5, 'p95': .95, 'p99': .99, 'p99.9': .999}.items()}
        entry['shortest_unique_quote']['max_counted'] = int(max(np.flatnonzero(r['unique_at']).max() for r in some))
        result[name] = entry
    return result


# --- everything ------------------------------------------------------------------------------------------------------

def score(args):
    table, stats = load(args.work)
    chosen = tune(table)
    all_rules = rules(chosen)
    test = table.pick(table['split'] == 'test')
    result = {'about': {'wrong_cost': WRONG_COST, 'split': 'sha256 of the document id, 30% TUNE, 70% TEST; every number below is TEST unless it says tune',
                        'rates': '[percent, 95% low, 95% high], intervals from resampling documents', 'lengths': LENGTHS},
              'corpus': {}, 'chosen_on_tune': chosen, 'uniqueness_in_the_same_text': uniqueness(args.work)}
    for pair in PAIRS:
        here = [(n, s) for (n, p), s in stats.items() if p == pair]
        result['corpus'][pair] = {side: {'documents': len(x), 'median_words': int(np.median([s['words'][0] for _, s in x])),
                                         'words_still_there_percent': [round(100 * float(v), 1) for v in np.percentile([s['still_there'] for _, s in x], [0, 50, 100])]}
                                  for side in ('tune', 'test') if (x := [(n, s) for n, s in here if split(n) == side])}
    random = test.pick(test['policy'] == 'random')
    clean = random.pick(random['condition'] == 'clean')
    groups = {p: lambda t, p=p: t['pair'] == p for p in PAIRS if p != 'book-editions'}
    groups['book-same-text'] = lambda t: (t['pair'] == 'book-editions') & (t['kept'] >= 0.9)
    groups['book-other-text'] = lambda t: (t['pair'] == 'book-editions') & (t['kept'] < 0.9)
    groups['all'] = lambda t: t['kept'] >= 0.9
    result['placement'] = {}
    for rule, place in all_rules.items():
        outcome, entry = place(clean), {}
        for group, which in groups.items():
            inside = which(clean)
            entry[group] = {str(n): rates(clean['work'][m], outcome[m]) for n in LENGTHS if (m := inside & (clean['n'] == n)).any()}
            m = inside & (clean['n'] >= 6) & (clean['n'] <= 12)
            entry[group]['6-12'] = rates(clean['work'][m], outcome[m]) if m.any() else {}
        result['placement'][rule] = entry
    damaged = random.pick(np.isin(random['pair'], [p for p in PAIRS if PAIRS[p][3]]) & (random['kept'] >= 0.9))
    result['damage'] = {}
    for rule, place in all_rules.items():
        outcome, entry = place(damaged), {}
        for condition in CONDITIONS:
            inside = damaged['condition'] == condition
            entry[condition] = {str(n): rates(damaged['work'][m], outcome[m]) for n in LENGTHS if (m := inside & (damaged['n'] == n)).any()}
            m = inside & (damaged['n'] >= 6) & (damaged['n'] <= 12)
            entry[condition]['6-12'] = rates(damaged['work'][m], outcome[m])
        result['damage'][rule] = entry
    # Quotes whose passage is gone. Random ones and the extra ones drawn from deleted passages.
    gone = test.pick(np.isin(test['policy'], ['random', 'absent']) & (test['condition'] == 'clean') & (test['share'] < 0.5) & (test['kept'] >= 0.9))
    result['absent'] = {'share_of_random_quotes_percent': {}, 'rules': {}}
    for pair in PAIRS:
        m = (clean['pair'] == pair) & (clean['n'] >= 6) & (clean['n'] <= 12) & (clean['kept'] >= 0.9)
        if m.any():
            result['absent']['share_of_random_quotes_percent'][pair] = proportion(clean['work'][m], clean['share'][m] < 0.5)
    for rule, place in all_rules.items():
        outcome = place(gone)
        entry = {str(n): rates(gone['work'][m], outcome[m]) for n in LENGTHS if (m := gone['n'] == n).any()}
        m = (gone['n'] >= 6) & (gone['n'] <= 12)
        entry['6-12'] = rates(gone['work'][m], outcome[m])
        for pair in PAIRS:
            k = m & (gone['pair'] == pair)
            if k.any():
                entry[f'6-12 {pair}'] = rates(gone['work'][k], outcome[k])
        # The same quotes, when they were unique in the text they came from.
        for label, k in {'6-12 once in source': m & (gone['source_hits'] == 1), '6-12 repeated in source': m & (gone['source_hits'] > 1),
                         '6-12 source runner-up 3+ words off': m & (gone['source_second'] >= 3)}.items():
            entry[label] = rates(gone['work'][k], outcome[k])
        result['absent']['rules'][rule] = entry
    pool = test.pick(np.isin(test['policy'], ['random', 'absent']) & (test['condition'] == 'clean') & (test['n'] >= 6) & (test['n'] <= 12) & (test['kept'] >= 0.9))
    result['why_wrong_6-12'] = {rule: wrong_kinds(pool, all_rules[rule](pool)) for rule in ('app', 'app_repeats_stay_ambiguous', 'near', 'near_with_before', 'layered', 'layered_strict')}
    once = {}
    for rule in ('app', 'exact_words', 'near', 'near_with_before', 'layered', 'layered_strict', 'context_checks', 'careful'):
        outcome = all_rules[rule](clean)
        m = (clean['n'] >= 6) & (clean['n'] <= 12) & (clean['kept'] >= 0.9)
        once[rule] = {'once in source': rates(clean['work'][k], outcome[k]) if (k := m & (clean['source_hits'] == 1)).any() else {},
                      'repeated in source': rates(clean['work'][k], outcome[k]) if (k := m & (clean['source_hits'] > 1)).any() else {},
                      'source runner-up 2+ words off': rates(clean['work'][k], outcome[k]) if (k := m & (clean['source_second'] >= 2)).any() else {},
                      'source runner-up 3+ words off': rates(clean['work'][k], outcome[k]) if (k := m & (clean['source_second'] >= 3)).any() else {}}
    result['unique_in_source'] = once
    # Quotes chosen on purpose.
    result['chosen_quotes'] = {}
    for policy in POLICIES:
        mine = test.pick((test['policy'] == policy) & (test['kept'] >= 0.9))
        first = mine.pick(mine['condition'] == 'clean')
        lengths = first['n'][first['n'] > 0]
        entry = {'words': {'median': float(np.median(lengths)), 'p95': float(np.percentile(lengths, 95)), 'p99': float(np.percentile(lengths, 99)), 'max': int(lengths.max())},
                 'never_within_56_words_percent': round(100 * float(np.mean(first['n'] == 0)), 3)}
        for condition in ('clean', 'swap', 'ocr'):
            some = mine.pick((mine['condition'] == condition) & (mine['n'] > 0))
            entry[condition] = {rule: rates(some['work'], all_rules[rule](some)) for rule in all_rules}
            gone_too = some.pick(some['share'] < 0.5)
            if condition == 'clean' and gone_too.size:
                entry['clean_absent'] = {rule: rates(gone_too['work'], all_rules[rule](gone_too)) for rule in all_rules}
        entry['needs_over_12_words_percent'] = {k: proportion(first['work'][m], (first['n'][m] > 12) | (first['n'][m] == 0))
                                                for k in PAIRS if (m := first['pair'] == k).any()}
        entry['clean_by_pair'] = {k: {rule: rates(first['work'][m], all_rules[rule](first)[m]) for rule in ('app', 'app_repeats_stay_ambiguous', 'near_with_before', 'layered', 'layered_strict')}
                                  for k in PAIRS if (m := (first['pair'] == k) & (first['n'] > 0)).any()}
        result['chosen_quotes'][policy] = entry
    path = HERE / 'results.json'
    text = json.dumps(result, indent=1)
    while (flat := re.sub(r'([\[{])\s*\n\s*([^\[\]{}]{0,400}?)\s*\n\s*([\]}])', lambda m: m[1] + re.sub(r'\s*\n\s*', ' ', m[2]) + m[3], text)) != text:
        text = flat
    path.write_text(re.sub(r'\n +', lambda m: '\n' + ' ' * (len(m[0]) - 1), text) + '\n')
    print('wrote', path, 'rows', table.size, json.dumps(chosen, indent=None))


def show(args):
    """Print wrong placements side by side, to check the truth map by eye. Goes to the terminal only."""
    table, _ = load(args.work)
    place = FIXED[args.rule] if args.rule in FIXED else rules(tune(table))[args.rule]
    m = (place(table) == (UNCERTAIN if args.uncertain else WRONG)) & np.isin(table['policy'], ['random', 'absent']) & (table['condition'] == 'clean') & (table['n'] >= 6) & (table['n'] <= 12) & (table['kept'] >= .9) & (table['split'] == 'test')
    at = np.flatnonzero(m)
    at = np.random.default_rng(3).permutation(at)[:args.count]
    manifest = json.loads((HERE / 'manifest.json').read_text())
    loaded = (None,)
    for k in sorted(at.tolist(), key=lambda k: (table['name'][k], table['pair'][k])):
        name, pair, i, n = table['name'][k], table['pair'][k], int(table['i'][k]), int(table['n'][k])
        source, target = PAIRS[pair][:2]
        if loaded[0] != (name, pair):
            a, b = (Copy.load(args.work / 'corpus' / manifest[name]['copies'][c]['file']) for c in (source, target))
            loaded = (name, pair), a, b, Truth(a, b)
        _, a, b, truth = loaded
        quote = a.quote(i, n)
        span = core.app_place(b, quote, gate=False)
        if not isinstance(span, tuple):
            q = a.ids[i:i + n]; _, s, e, _ = core.best_two(q, b.ids, core.distances(q, b.ids), 0, b.n); span = (int(s), int(e))
        if 'near_with_before' in args.rule:
            q = a.ids[max(0, i - run.BEFORE):i + n]; _, s, e, _ = core.best_two(q, b.ids, core.distances(q, b.ids), 0, b.n); span = (max(s, e - n), e)
        own = truth.sure[i:i + n]
        print(f'--- {name} {pair} n={n} {table["policy"][k]} {table["split"][k]} share={table["share"][k]:.2f} source_hits={int(table["source_hits"][k])} kind={KINDS[int(table["kind"][k])]} place {i / a.n:.2f} -> {span[0] / b.n:.2f} true {own.tolist()[:4]}')
        print('  from:', ' '.join(a.words[max(0, i - 15):i]), '[[', quote, ']]', ' '.join(a.words[i + n:i + n + 15]))
        print('  put :', ' '.join(b.words[max(0, span[0] - 15):span[0]]), '[[', ' '.join(b.words[span[0]:span[1]]), ']]', ' '.join(b.words[span[1]:span[1] + 15]))
