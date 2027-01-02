"""Copies of a text, the truth map between two copies, and the placement primitives the rules are built from."""
import bisect, json, re, sys, unicodedata
from functools import lru_cache
from pathlib import Path
import numpy as np
from numba import njit

TOOLS = Path(__file__).resolve().parents[3] / 'Contracts' / 'tools'
sys.path.insert(0, str(TOOLS))
import quote_check  # noqa: E402  the app's rule; `app_place` is a fast form of it that also says where

WORD = re.compile(r'[^\W_]+')
NOT_FOUND, AMBIGUOUS, TOO_SHORT = -1, -2, -3


@lru_cache(maxsize=None)
def fold(token):
    return quote_check._fold(token)


class Vocabulary(dict):
    def __missing__(self, key):
        self[key] = len(self)
        return self[key]


VOCAB = Vocabulary()


class Copy:
    """One copy: its raw text, its folded words and, for each word, the kind of block it came from."""

    def __init__(self, blocks):
        parts, self.kinds, kinds, cursor = [], [], [], 0
        for kind, text in blocks:
            text = unicodedata.normalize('NFC', text)
            if kind != 'pdf':
                text = re.sub(r'\s+', ' ', text).strip()
            parts.append(text)
            kinds.append((cursor, kind))
            cursor += len(text) + 2
        self.text = '\n\n'.join(parts)
        spans = [m.span() for m in WORD.finditer(self.text)]
        self.start = np.array([s for s, _ in spans], dtype=np.int64)
        self.end = np.array([e for _, e in spans], dtype=np.int64)
        self.words = [fold(self.text[s:e]) for s, e in spans]
        self.ids = np.array([VOCAB[w] for w in self.words], dtype=np.int64)
        firsts = [c for c, _ in kinds]
        self.kinds = [kinds[bisect.bisect_right(firsts, int(s)) - 1][1] for s in self.start]
        self.n = len(self.words)
        self.joined = ' ' + ' '.join(self.words) + ' '
        lengths = np.array([len(w) for w in self.words], dtype=np.int64)
        self.joined_at = np.concatenate([[0], np.cumsum(lengths + 1)])    # offset of the space before word k
        self.letters = ''.join(self.words)
        self.letters_at = np.concatenate([[0], np.cumsum(lengths)])
        ids, counts = np.unique(self.ids, return_counts=True)
        self.count = dict(zip(ids.tolist(), counts.tolist()))

    @classmethod
    def load(cls, path):
        return cls(json.loads(Path(path).read_text()))

    def quote(self, i, n):
        """The passage as an AI would copy it: on one line, from the first word to the last."""
        return re.sub(r'\s+', ' ', self.text[self.start[i]:self.end[i + n - 1]])

    def word_hits(self, words):
        """Starts of every place the folded words occur in order."""
        needle = ' ' + ' '.join(words) + ' '
        hits, cursor = [], self.joined.find(needle)
        while cursor >= 0:
            hits.append(int(np.searchsorted(self.joined_at, cursor)))
            cursor = self.joined.find(needle, cursor + 1)
        return hits

    def exact_hits(self, quote):
        hits, cursor = [], self.text.find(quote)
        while cursor >= 0:
            first = int(np.searchsorted(self.end, cursor, side='right'))
            last = int(np.searchsorted(self.start, cursor + len(quote), side='left'))
            hits.append((first, last))
            cursor = self.text.find(quote, cursor + len(quote))
        return hits

    def compact_hits(self, words):
        needle = ''.join(words)
        if len(needle) < quote_check.COMPACT_MINIMUM_LETTERS:
            return []
        hits, cursor = [], self.letters.find(needle)
        while cursor >= 0 and len(hits) < 2:
            stop = cursor + len(needle)
            first = int(np.searchsorted(self.letters_at, cursor, side='right')) - 1
            last = int(np.searchsorted(self.letters_at, stop, side='left'))
            inside = self.letters_at[first] != cursor or self.letters_at[last] != stop
            if not inside or last - first != len(words):
                hits.append((first, last))
            cursor = self.letters.find(needle, cursor + 1)
        return hits


def quote_words(quote):
    return [fold(m.group()) for m in WORD.finditer(quote)]


def app_place(copy, quote, gate=True):
    """`quote_check.check`, returning the placed word span or a negative code."""
    if gate and len(quote_check._clusters(quote)) < quote_check.MIN_QUOTE_CHARACTERS:
        return TOO_SHORT
    exact = copy.exact_hits(quote)
    if len(exact) == 1:
        return exact[0]
    words = quote_words(quote)
    hits = copy.word_hits(words)
    if len(hits) == 1:
        return hits[0], hits[0] + len(words)
    if hits:
        return AMBIGUOUS
    compact = copy.compact_hits(words)
    return compact[0] if len(compact) == 1 else NOT_FOUND


# --- truth map ------------------------------------------------------------------------------------------------

def _grams(ids, lo, hi, k):
    """{k-gram: start, or -1 when repeated} for ids[lo:hi]."""
    seen, values = {}, ids[lo:hi].tolist()
    for p in range(len(values) - k + 1):
        key = tuple(values[p:p + k])
        seen[key] = -1 if key in seen else lo + p
    return seen


def _increasing(pairs):
    """Longest chain of (a, b), sorted by a, that also increases in b."""
    tails, tail_index, back = [], [], [0] * len(pairs)
    for index, (_, b) in enumerate(pairs):
        at = bisect.bisect_left(tails, b)
        back[index] = tail_index[at - 1] if at else -1
        if at == len(tails):
            tails.append(b); tail_index.append(index)
        else:
            tails[at] = b; tail_index[at] = index
    chain, index = [], tail_index[-1] if tail_index else -1
    while index >= 0:
        chain.append(pairs[index]); index = back[index]
    return chain[::-1]


STRONG_RUN, BRIDGE, MOVE_RUN, HINT_RUN = 8, 8, 8, 5


def align(a, b):
    """Word-level truth map from copy ids `a` to `b`.

    Returns (sure, weak): for each word of a, its word in b or -1. `sure` holds long runs, short runs next to them, and
    passages that moved whole (8 words or more that occur once in each copy and that nothing else accounts for). `weak`
    holds short matches with nothing around them to confirm them: a placement that lands on one is neither right nor
    wrong, so it is left out and counted.
    """
    found = np.full(len(a), -1, dtype=np.int64)
    gaps = [(0, len(a), 0, len(b))]
    for k in (12, 6, 3):
        following = []
        for a0, a1, b0, b1 in gaps:
            if a1 - a0 < k or b1 - b0 < k:
                following.append((a0, a1, b0, b1)); continue
            left, right = _grams(a, a0, a1, k), _grams(b, b0, b1, k)
            pairs = sorted((p, right[g]) for g, p in left.items() if p >= 0 and right.get(g, -1) >= 0)
            la, lb = a0, b0
            for pa, pb in _increasing(pairs):
                if pa < la or pb < lb:
                    continue
                x, y = pa, pb
                while x > la and y > lb and a[x - 1] == b[y - 1]:
                    x -= 1; y -= 1
                following.append((la, x, lb, y))
                while x < a1 and y < b1 and a[x] == b[y]:
                    found[x] = y; x += 1; y += 1
                la, lb = x, y
            following.append((la, a1, lb, b1))
        gaps = [g for g in following if g[0] < g[1] and g[2] < g[3]]
    for a0, a1, b0, b1 in gaps:      # a few changed words: equal ends were taken already, so line up what is left
        if a1 - a0 <= 12 and b1 - b0 <= 12:
            table = np.zeros((a1 - a0 + 1, b1 - b0 + 1), dtype=int)
            for x in range(a1 - a0 - 1, -1, -1):
                for y in range(b1 - b0 - 1, -1, -1):
                    table[x, y] = table[x + 1, y + 1] + 1 if a[a0 + x] == b[b0 + y] else max(table[x + 1, y], table[x, y + 1])
            x = y = 0
            while x < a1 - a0 and y < b1 - b0:
                if a[a0 + x] == b[b0 + y]:
                    found[a0 + x] = b0 + y; x += 1; y += 1
                elif table[x + 1, y] >= table[x, y + 1]:
                    x += 1
                else:
                    y += 1
    runs, x = [], 0
    while x < len(a):
        if found[x] < 0:
            x += 1; continue
        y = x
        while y + 1 < len(a) and found[y + 1] == found[y] + 1:
            y += 1
        runs.append((x, y + 1)); x = y + 1
    kept = [y - x >= STRONG_RUN for x, y in runs]
    close = [runs[r + 1][0] - runs[r][1] <= BRIDGE and found[runs[r + 1][0]] - found[runs[r][1] - 1] - 1 <= BRIDGE
             for r in range(len(runs) - 1)]
    for order in (range(1, len(runs)), range(len(runs) - 2, -1, -1)):
        for r in order:
            near = r - 1 if order.step > 0 else r + 1
            if kept[near] and close[min(near, r)]:
                kept[r] = True
    sure, weak = np.full(len(a), -1, dtype=np.int64), np.full(len(a), -1, dtype=np.int64)
    for (x, y), keep in zip(runs, kept):
        (sure if keep else weak)[x:y] = found[x:y]
    taken = np.zeros(len(b) + 1, dtype=bool)
    taken[sure[sure >= 0]] = True
    for run, certain in ((MOVE_RUN, True), (HINT_RUN, False)):
        left, right = _grams(a, 0, len(a), run), _grams(b, 0, len(b), run)
        for gram, x in sorted(left.items(), key=lambda item: item[1]):
            y = right.get(gram, -1)
            if x < 0 or y < 0 or sure[x] >= 0 or weak[x] == y:
                continue
            while x > 0 and y > 0 and a[x - 1] == b[y - 1] and sure[x - 1] < 0:
                x -= 1; y -= 1
            while x < len(a) and y < len(b) and a[x] == b[y] and sure[x] < 0:
                if certain and not taken[y]:
                    sure[x] = y; taken[y] = True
                else:
                    weak[x] = y
                x += 1; y += 1
    return sure, weak


RIGHT, NEAR, WRONG, UNCERTAIN = 1, 2, 3, 4
NEAR_WORDS, NEIGHBOUR = 30, 60


class Truth:
    def __init__(self, a, b, maps=None):
        self.a, self.b = a, b
        self.sure, self.weak = maps if maps else align(a.ids, b.ids)
        self.aligned = np.flatnonzero(self.sure >= 0)

    def share(self, i, n):
        """How much of the quote is still in the other copy. Under half: the passage is absent."""
        return float(np.mean(self.sure[i:i + n] >= 0))

    def judge(self, i, n, span):
        """RIGHT: overlaps the quote's own words. NEAR: within 30 words of them, or inside the rewritten passage."""
        if not isinstance(span, tuple):
            return span
        s, e = span
        own = self.sure[i:i + n]
        own = own[own >= 0]
        if np.any((own >= s) & (own < e)):
            return RIGHT
        weak = self.weak[i:i + n]
        if np.any((weak >= s) & (weak < e)):
            return UNCERTAIN
        places = [(own.min(), own.max())] if len(own) else []
        if not places:
            at = int(np.searchsorted(self.aligned, i))
            before = self.aligned[at - 1] if at and i - self.aligned[at - 1] <= NEIGHBOUR else None
            after = self.aligned[at] if at < len(self.aligned) and self.aligned[at] - i - n <= NEIGHBOUR else None
            lo = self.sure[before] if before is not None else None
            hi = self.sure[after] if after is not None else None
            if lo is not None and hi is not None and 0 < hi - lo <= 2 * NEIGHBOUR:
                places = [(lo, hi)]
            else:
                places = [(x, x) for x in (lo, hi) if x is not None]
        if any(s <= hi + NEAR_WORDS and e >= lo - NEAR_WORDS for lo, hi in places):
            return NEAR
        return UNCERTAIN if not len(own) and self.same_passage(i, n, s) else WRONG

    def same_passage(self, i, n, s):
        """Words the map lost may still be this passage: 8 or more in a row that occur once in the source text.

        It happens where the listener's copy prints the passage twice (a title, again in the citation). When the source
        text itself has the run twice, the other one explains the hit, and the placement is wrong.
        """
        a, b = self.a.ids, self.b.ids
        for shift in range(s - i - 3, s - i + 4):
            x = i
            while x < i + n:
                if not (0 <= x + shift < len(b) and a[x] == b[x + shift]):
                    x += 1; continue
                lo = hi = x
                while lo > 0 and lo + shift > 0 and a[lo - 1] == b[lo + shift - 1]:
                    lo -= 1
                while hi < len(a) and hi + shift < len(b) and a[hi] == b[hi + shift]:
                    hi += 1
                if hi - lo >= MOVE_RUN and len(self.a.word_hits(self.a.words[lo:hi])) == 1:
                    return True
                x = hi + 1
        return False


# --- near matches -----------------------------------------------------------------------------------------------

@njit(cache=True)
def sellers(q, t):
    """Word edit distance of q to the best stretch of t ending at each word, and where that stretch starts."""
    m, n = len(q), len(t)
    dist, start = np.empty(n, np.int32), np.empty(n, np.int32)
    d, s = np.empty(m + 1, np.int32), np.empty(m + 1, np.int32)
    for i in range(m + 1):
        d[i] = i; s[i] = 0
    for j in range(n):
        diagonal, diagonal_start = d[0], s[0]
        d[0] = 0; s[0] = j + 1
        diagonal_start = j
        for i in range(1, m + 1):
            best, origin = diagonal + (q[i - 1] != t[j]), diagonal_start
            if d[i] + 1 < best:
                best, origin = d[i] + 1, s[i]
            if d[i - 1] + 1 < best:
                best, origin = d[i - 1] + 1, s[i - 1]
            diagonal, diagonal_start = d[i], s[i]
            d[i] = best; s[i] = origin
        dist[j] = d[m]; start[j] = s[m]
    return dist, start


@njit(cache=True)
def _distances(q, t, masks):
    """Myers' bit-parallel form of `sellers`, distances only, for quotes of up to 64 words."""
    one, zero = np.uint64(1), np.uint64(0)
    for i in range(len(q)):
        masks[q[i]] |= one << np.uint64(i)
    last = one << np.uint64(len(q) - 1)
    up, down, score = ~zero, zero, len(q)
    out = np.empty(len(t), np.int16)
    for j in range(len(t)):
        same = masks[t[j]]
        x = same | down
        h = (((same & up) + up) ^ up) | same
        grow = down | ~(h | up)
        shrink = up & h
        if grow & last:
            score += 1
        elif shrink & last:
            score -= 1
        grow <<= one
        shrink <<= one
        up = shrink | ~(x | grow)
        down = grow & x
        out[j] = score
    for i in range(len(q)):
        masks[q[i]] = zero
    return out


_masks = np.zeros(1, np.uint64)


def distances(q, t):
    """Word edit distance of q to the best stretch of t ending at each word."""
    global _masks
    if len(_masks) < len(VOCAB):
        _masks = np.zeros(2 * len(VOCAB) + 1000, np.uint64)
    return _distances(q, t, _masks)


@njit(cache=True)
def _best_end(dist, lo, hi, m):
    at = -1
    for j in range(lo, hi):
        if at < 0 or dist[j] < dist[at]:
            at = j
    second = m
    for j in range(lo, hi):
        if dist[j] < second and abs(j - at) >= m:
            second = dist[j]
    return at, second


def best_two(q, t, dist, lo, hi):
    """(distance, start, end, runner-up) for the best stretch ending in [lo, hi). The runner-up ends a quote's length away or more."""
    if hi <= lo:
        return -1, 0, 0, 0
    at, second = _best_end(dist, lo, hi, len(q))
    first = max(0, at + 1 - 2 * len(q) - 2)
    near, start = sellers(q, t[first:at + 1])
    assert near[-1] == dist[at]
    return int(dist[at]), first + int(start[-1]), at + 1, int(second)


@njit(cache=True)
def common_order(a, b):
    """Length of the longest common subsequence."""
    row = np.zeros(len(b) + 1, np.int32)
    for x in a:
        previous = 0
        for j in range(len(b)):
            keep = row[j + 1]
            row[j + 1] = previous + 1 if x == b[j] else max(row[j + 1], row[j])
            previous = keep
    return row[-1]


def context_score(a, i, b, s, width=8):
    """Share of the `width` words before the quote that also come, in order, just before the placement. 1 at the start."""
    before = a.ids[max(0, i - width):i]
    if not len(before):
        return 1.0
    return common_order(before, b.ids[max(0, s - width - 4):s]) / len(before)


def bits(b, quote_ids, s, e):
    """How surprising the matched words are in this copy: the sum of -log2(frequency), less log2(length of the copy)."""
    there = {}
    for x in b.ids[s:e].tolist():
        there[x] = there.get(x, 0) + 1
    total = 0.0
    for x in quote_ids:
        if there.get(x, 0) > 0:
            there[x] -= 1
            total -= np.log2(b.count[x] / b.n)
    return total - np.log2(b.n)


# --- damage -----------------------------------------------------------------------------------------------------

LOOKALIKE = {'l': '1', 'i': 'l', 'e': 'c', 'o': '0', 'n': 'u', 'h': 'b', 's': '5', 'c': 'e', 'a': 'u', 't': 'f', 'm': 'rn', 'u': 'n', 'r': 'n'}


def damaged_copy(copy, how, rng):
    """(new copy, array: word k of the old copy -> its word in the new one). Simulated, on the listener's side."""
    out, at, cursor, place = [], 0, 0, np.zeros(copy.n, dtype=np.int64)
    length = 0
    for k in range(copy.n):
        gap = copy.text[cursor:copy.start[k]]
        word = copy.text[copy.start[k]:copy.end[k]]
        cursor = copy.end[k]
        if how == 'ocr':
            if gap == ' ' and rng.random() < 0.002:
                gap = ''
            if rng.random() < 1 - 0.99 ** len(word):       # 1% of characters misread
                x = int(rng.integers(len(word)))
                word = word[:x] + LOOKALIKE.get(word[x].lower(), 'x') + word[x + 1:]
        elif how == 'hyphen' and len(word) >= 6 and word.isalpha() and rng.random() < 0.08:
            x = int(rng.integers(2, len(word) - 2))         # a long word broken at a line's end and never rejoined
            word = word[:x] + '-\n' + word[x:]
        out += [gap, word]
        length += len(gap)
        place[k] = length
        length += len(word)
    new = Copy([['pdf', ''.join(out)]])
    return new, np.maximum(np.searchsorted(new.start, place, side='right') - 1, 0)


def damaged_quote(quote, how, rng, copy):
    """The quote as an AI might misreport it: one word swapped, dropped or added, or typographic marks changed."""
    if how == 'smart':
        quote = re.sub(r'(^|[\s(])"', '\\1\u201c', quote).replace('"', '\u201d').replace("'", '\u2019')
        return quote.replace('\u2013', '-').replace('\u2014', ' - ')
    spans = [m.span() for m in WORD.finditer(quote)]
    s, e = spans[int(rng.integers(len(spans)))]
    k = int(rng.integers(copy.n))
    other = copy.text[copy.start[k]:copy.end[k]]           # drawn by frequency from the same text
    if how == 'swap':
        return quote[:s] + other + quote[e:]
    if how == 'drop':
        return (quote[:s] + quote[e:].lstrip()).strip()
    if how == 'add':
        return quote[:s] + other + ' ' + quote[s:]
    return quote
