#!/usr/bin/env python3
"""Check each pack taster's quote is still on its page (#6005).

A taster opens its article at the passage `quote`. If the publisher edits the page, the app can no longer place the
stop and the article plays from the top. Run this by hand when the taster list changes (research/B1/packs.json); it
runs on no schedule.

For each taster: fetch `url`, drop scripts, styles and tags, decode entities, collapse whitespace, and look for the
quote (curly and straight quotes and dashes count as the same). Exits 1 and lists every taster whose quote is
missing or whose page could not be fetched.

Usage:
  python3 scripts/check_tasters.py                      # the published catalog
  python3 scripts/check_tasters.py --catalog path.json
"""
from __future__ import annotations

import argparse
import html
import json
import re
import sys
import unicodedata
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "Site/onboarding/catalog/v1/catalog.json"
MAX_BYTES = 8 * 1024 * 1024
USER_AGENT = "Mozilla/5.0 (compatible; SpokenMarginsTasterCheck/1.0)"

_FOLD = str.maketrans({
    "\u2018": "'", "\u2019": "'", "\u201a": "'", "\u2032": "'",
    "\u201c": '"', "\u201d": '"', "\u201e": '"', "\u2033": '"',
    "\u2013": "-", "\u2014": "-", "\u2212": "-",
    "\u00a0": " ", "\u202f": " ", "\u2009": " ",
    "\u00ad": None, "\u200b": None,
})


def page_text(markup: str) -> str:
    """The page's words: no scripts, styles or tags, entities decoded, whitespace collapsed, quotes folded."""
    markup = re.sub(r"(?is)<(script|style|noscript|template)\b.*?</\1\s*>", " ", markup)
    markup = re.sub(r"(?s)<!--.*?-->", " ", markup)
    text = re.sub(r"(?s)<[^>]+>", " ", markup)
    return normalize(html.unescape(text))


def normalize(text: str) -> str:
    text = unicodedata.normalize("NFKC", text).translate(_FOLD)
    return re.sub(r"\s+", " ", text).strip()


def quote_found(quote: str, markup: str) -> bool:
    """True when the quote appears in the page's words. A tag inside the quote (an <em>, a link) leaves a space where
    it was, so spaces before punctuation are dropped on both sides first."""
    def tight(text: str) -> str:
        return re.sub(r" (?=[,.;:!?'\")\]])|(?<=[(\['\"]) ", "", text)
    return tight(normalize(quote)) in tight(page_text(markup))


def fetch(url: str) -> str:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "text/html"})
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read(MAX_BYTES)
        charset = response.headers.get_content_charset() or "utf-8"
    return data.decode(charset, errors="replace")


def tasters(catalog: dict) -> list[tuple[str, dict]]:
    return [(pack["id"], pack["taster"]) for pack in catalog.get("packs", []) if pack.get("taster")]


def check(catalog: dict, fetcher=fetch) -> list[str]:
    """One line per taster that fails, empty when every quote is on its page."""
    problems = []
    for pack_id, taster in tasters(catalog):
        try:
            markup = fetcher(taster["url"])
        except Exception as error:  # noqa: BLE001 - any fetch failure is reported, not raised
            problems.append(f"{pack_id}: could not fetch {taster['url']}: {error}")
            continue
        if not quote_found(taster["quote"], markup):
            problems.append(f"{pack_id}: quote not found on {taster['url']}: {taster['quote'][:60]!r}")
    return problems


def main(argv: list[str] | None = None, fetcher=fetch) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--catalog", type=Path, default=CATALOG)
    args = parser.parse_args(argv)
    catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
    found = tasters(catalog)
    problems = check(catalog, fetcher)
    for line in problems:
        print(line)
    print(f"{len(found) - len(problems)} of {len(found)} tasters found on their pages.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
