#!/usr/bin/env python3
"""Sizes the "goes together" grouping of #6353 on a real Library, by counts alone.

Run on the owner's Mac against a copy of the app's database (or a JSON list), never in the cloud:

    python3 scripts/week_grouping_trial.py --store path/to/SpokenMargins.sqlite
    python3 scripts/week_grouping_trial.py --json margins.json   # [{"item": "...", "words": "...", "createdAt": "..."}]

It prints counts only: how many weeks, Margins, Margins with words, groups and Margins in groups, and group sizes.
It never prints a Margin's words, a title or an id, so its output can be pasted on the issue.

The rule is `SimilarMargins` in SessionKit, ported line for line. Both read
`Packages/SessionKit/Tests/SessionKitCoreTests/Fixtures/similar-margins-table.json` in their tests, so the two can't drift
apart unnoticed. Stdlib only.
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
import unicodedata
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path

MINIMUM_SHARED = 2
MINIMUM_OVERLAP = 0.3
MAXIMUM_SIZE = 4

STOP_WORDS = {
    "about", "above", "actually", "after", "again", "against", "also", "always", "another", "anything", "around",
    "because", "been", "cant", "didnt", "doesnt", "dont", "isnt", "wasnt", "wont", "thats", "before", "being", "below",
    "between", "both", "cause", "could", "didn", "does", "doesn",
    "doing", "done", "down", "during", "each", "even", "ever", "every", "from", "going", "gonna", "good", "great",
    "have", "having", "here", "into", "just", "know", "like", "little", "look", "lots", "make", "maybe", "margin",
    "mean", "more", "most", "much", "must", "need", "never", "nothing", "only", "other", "over", "part", "point",
    "pretty", "probably", "quite", "really", "right", "said", "same", "says", "should", "since", "some", "something",
    "still", "stuff", "such", "sure", "take", "than", "that", "their", "them", "then", "there", "these", "they",
    "thing", "things", "think", "this", "those", "though", "thought", "through", "time", "today", "very", "want",
    "wasn", "well", "were", "what", "when", "where", "which", "while", "will", "with", "without", "would", "yeah",
    "your", "yours",
}

WEEK_DAYS = 7


def fold(text: str) -> str:
    decomposed = unicodedata.normalize("NFKD", text.casefold())
    return "".join(ch for ch in decomposed if not unicodedata.combining(ch))


def stem(word: str) -> str:
    for suffix in ("ies", "ing", "ed", "es", "s"):
        if word.endswith(suffix) and len(word) - len(suffix) >= 3:
            word = word[: -len(suffix)]
            if suffix == "ies":
                word += "y"
            break
    if word.endswith("e") and len(word) > 3:
        word = word[:-1]
    return word


def content_words(text: str) -> set[str]:
    words: set[str] = set()
    current: list[str] = []

    def end_word() -> None:
        word = "".join(current)
        current.clear()
        if len(word) < 4 or word in STOP_WORDS:
            return
        stemmed = stem(word)
        if len(stemmed) >= 3 and stemmed not in STOP_WORDS:
            words.add(stemmed)

    for ch in fold(text):
        if ch.isalnum():
            current.append(ch)
        elif ch not in ("'", "\u2019"):
            end_word()
    end_word()
    return words


def go_together(a: set[str], b: set[str]) -> bool:
    shared = len(a & b)
    shorter = min(len(a), len(b))
    return shared >= MINIMUM_SHARED and shorter > 0 and shared / shorter >= MINIMUM_OVERLAP


def groups(entries: list[tuple[str, str]]) -> list[list[int]]:
    """entries: (item, words). Returns groups of indexes, as SimilarMargins.groups does."""
    words = [content_words(w) for _, w in entries]
    found: list[list[int]] = []
    placed: set[int] = set()
    for index, (item, _) in enumerate(entries):
        if index in placed:
            continue
        group = [index]
        for other in range(index + 1, len(entries)):
            if other in placed or len(group) >= MAXIMUM_SIZE:
                continue
            if entries[other][0] == item or any(entries[g][0] == entries[other][0] for g in group):
                continue
            if go_together(words[index], words[other]):
                group.append(other)
        if len(group) > 1:
            found.append(group)
            placed.update(group)
    return found


def parse_date(value) -> datetime | None:
    if isinstance(value, (int, float)):  # Foundation's default: seconds since 2001-01-01
        return datetime(2001, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=value)
    if isinstance(value, str):
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return None
    return None


def margin_words(record: dict) -> str:
    for key in ("displayText", "cleanedTranscript", "transcript", "words"):
        value = record.get(key)
        if isinstance(value, str) and value.strip():
            return value
    return ""


def load_store(path: Path) -> list[dict]:
    connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        rows = connection.execute("SELECT item_id, payload FROM records WHERE kind = 'interjection'").fetchall()
    finally:
        connection.close()
    margins = []
    for item_id, payload in rows:
        try:
            record = json.loads(payload)
        except (TypeError, ValueError):
            continue
        if record.get("status", "active") != "active" or str(item_id or "").startswith("listen-back"):
            continue
        margins.append({"item": item_id or record.get("itemId", ""), "words": margin_words(record),
                        "createdAt": parse_date(record.get("createdAt"))})
    return margins


def load_json(path: Path) -> list[dict]:
    return [{"item": m.get("item", ""), "words": margin_words(m), "createdAt": parse_date(m.get("createdAt"))}
            for m in json.loads(path.read_text())]


def report(margins: list[dict]) -> dict:
    """Counts per rolling week (7 days ending on each day that has a Margin), summed over weeks of 3+ Margins."""
    dated = sorted((m for m in margins if m["createdAt"]), key=lambda m: m["createdAt"])
    by_week: dict[str, list[dict]] = defaultdict(list)
    for margin in dated:  # calendar weeks (Monday start) keep the weeks apart, so no Margin counts twice
        start = (margin["createdAt"] - timedelta(days=margin["createdAt"].weekday())).date().isoformat()
        by_week[start].append(margin)
    sizes: Counter = Counter()
    weeks = weeks_with_group = in_groups = with_words = total = cross_item_pairs = 0
    for week in by_week.values():
        if len(week) < 3:
            continue
        weeks += 1
        total += len(week)
        entries = [(m["item"], m["words"]) for m in week if m["words"].strip()]
        with_words += len(entries)
        found = groups(entries)
        if found:
            weeks_with_group += 1
        for group in found:
            sizes[len(group)] += 1
            in_groups += len(group)
        cross_item_pairs += sum(1 for i, a in enumerate(entries) for b in entries[i + 1:] if a[0] != b[0])
    return {
        "weeks_with_3_or_more_margins": weeks,
        "margins_in_those_weeks": total,
        "margins_with_words": with_words,
        "weeks_with_a_group": weeks_with_group,
        "groups": sum(sizes.values()),
        "margins_in_groups": in_groups,
        "group_sizes": {str(k): v for k, v in sorted(sizes.items())},
        "cross_item_pairs_considered": cross_item_pairs,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--store", type=Path, help="a copy of the app's SQLite database (read only)")
    source.add_argument("--json", type=Path, help='a JSON list of {"item", "words", "createdAt"}')
    args = parser.parse_args(argv)
    margins = load_store(args.store) if args.store else load_json(args.json)
    print(json.dumps(report(margins), indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
