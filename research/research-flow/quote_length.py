#!/usr/bin/env python3
"""How many opening words make a quote point to one place? For every sentence of every source, are its first N words said once in
that source? The app takes a quote only when they are.

    python3 quote_length.py <work dir> [...]
"""
import re, sys
from collections import Counter
from pathlib import Path
texts = {}
for folder in sys.argv[1:]:
    for f in Path(folder).glob('*.app.txt'): texts.setdefault(hash(f.read_text()), f.read_text())
texts = [t for t in texts.values() if len(t) > 15_000]
print(len(texts), 'sources')
for n in (4, 6, 8, 10, 12, 16, 24):
    once = total = 0
    for t in texts:
        words = re.findall(r'[^\W_]+', t.lower())
        grams = Counter(tuple(words[i:i + n]) for i in range(len(words) - n + 1))
        for s in re.split(r'(?<=[.!?])\s+|\n+', t):
            w = re.findall(r'[^\W_]+', s.lower())
            if len(w) >= max(n, 12): total += 1; once += grams[tuple(w[:n])] == 1
    print(f'{n:2} words: {once / total:.1%} of {total} sentences are said once')
