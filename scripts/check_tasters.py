#!/usr/bin/env python3
"""Check each pack taster's quote is still on its page (#6005), and each episode taster's episode (#6491).

A taster opens its article at the passage `quote`. If the publisher edits the page, the app can no longer place the
stop and the article plays from the top. Run this by hand when the taster list changes (research/B1/packs.json); it
runs on no schedule.

For each taster: fetch `url`, drop scripts, styles and tags, decode entities, collapse whitespace, and look for the
quote (curly and straight quotes and dashes count as the same). Exits 1 and lists every taster whose quote is
missing or whose page could not be fetched.

For each episode taster (`podcastTaster`, #6491): read the show's feed and find the item by GUID among the first 200
(the app reads no more); read its timed transcript (VTT, SRT or JSON, from `podcast:transcript`) and look for the
quote the way the app does (`PodcastTasterPlacement`: the first 12 words, folded, one word may differ, one place
only); and ask the host twice for the episode's audio: a different length each time means it inserts ads per
listener, and `adsShiftTimes` must say so.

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


# Episode tasters (#6491)

FEED_ITEM_LIMIT = 200  # FeedParserLimits.maximumEntries: the app never sees an item past this
SEARCH_TOKENS = 12
MIN_TOKENS = 6
SAME_PLACE_MS = 10_000
TIMED_TYPES = ("vtt", "srt", "subrip", "json")
PODCAST_NS = "https://podcastindex.org/namespace/1.0"


def tokens(text: str) -> list[str]:
    """PodcastTasterPlacement.tokens: letters and digits, case and accents folded; an apostrophe joins a word."""
    text = unicodedata.normalize("NFKD", unicodedata.normalize("NFC", text).casefold())
    text = "".join(ch for ch in text if not unicodedata.combining(ch)).replace("'", "").replace("\u2019", "").replace("\u2018", "").replace("\u02bc", "")
    return re.findall(r"[^\W_]+", text)


def cue_seconds(stamp: str) -> float:
    parts = stamp.replace(",", ".").split(":")
    return sum(float(part) * 60 ** index for index, part in enumerate(reversed(parts)))


def transcript_segments(text: str, kind: str) -> list[tuple[int, int, str]]:
    """(start ms, end ms, words) per cue of a VTT, SRT or JSON transcript."""
    if "json" in kind:
        data = json.loads(text)
        rows = data.get("segments", data) if isinstance(data, dict) else data
        return [(int(float(row["startTime"]) * 1000), int(float(row.get("endTime", row["startTime"])) * 1000), str(row.get("body", "")))
                for row in rows if isinstance(row, dict) and "startTime" in row]
    segments = []
    for block in re.split(r"\n\s*\n", text.replace("\r\n", "\n")):
        match = re.search(r"((?:\d+:)?\d+:\d+[.,]\d+)\s*-->\s*((?:\d+:)?\d+:\d+[.,]\d+)", block)
        if not match:
            continue
        words = block[match.end():].split("\n", 1)[1] if "\n" in block[match.end():] else ""
        words = re.sub(r"<[^>]+>", " ", words)
        segments.append((int(cue_seconds(match.group(1)) * 1000), int(cue_seconds(match.group(2)) * 1000), words))
    return segments


def quote_start_ms(quote: str, segments: list[tuple[int, int, str]]) -> int | None:
    """Where the quote starts, as PodcastTasterPlacement.startMs finds it, or None."""
    needle = tokens(quote)[:SEARCH_TOKENS]
    if len(needle) < MIN_TOKENS:
        return None
    words = []
    for start, end, text in sorted(segments):
        found = tokens(text)
        span = max(0, end - start)
        words += [(word, start + span * index // len(found)) for index, word in enumerate(found)]
    starts = []
    for first in range(len(words) - len(needle) + 1):
        misses = sum(1 for offset, word in enumerate(needle) if words[first + offset][0] != word)
        if misses <= 1:
            starts.append(words[first][1])
    if not starts or starts[-1] - starts[0] > SAME_PLACE_MS:
        return None
    return starts[0]


def fetch_bytes(url: str, headers: dict | None = None) -> tuple[bytes, dict]:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, **(headers or {})})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read(32 * 1024 * 1024), dict(response.headers)


def audio_length(url: str, getter=fetch_bytes) -> int | None:
    """The episode file's total length as the host serves it once (a two-byte ranged read)."""
    _, headers = getter(url, {"Range": "bytes=0-1"})
    total = (headers.get("Content-Range") or headers.get("content-range") or "").rpartition("/")[2]
    return int(total) if total.isdigit() else None


def check_episode(pack_id: str, taster: dict, getter=fetch_bytes) -> list[str]:
    """One line per problem with one episode taster."""
    import xml.etree.ElementTree as ElementTree
    episode = taster["episode"]
    try:
        feed, _ = getter(episode["feedURL"])
        items = ElementTree.fromstring(feed).find("channel").findall("item")
    except Exception as error:  # noqa: BLE001 - reported, not raised
        return [f"{pack_id}: could not read the feed {episode['feedURL']}: {error}"]
    index = next((i for i, item in enumerate(items) if (item.findtext("guid") or "").strip() == episode["guid"]), None)
    if index is None:
        return [f"{pack_id}: episode {episode['guid']!r} is no longer in its feed"]
    if index >= FEED_ITEM_LIMIT:
        return [f"{pack_id}: episode {episode['guid']!r} is item {index + 1}, past the {FEED_ITEM_LIMIT} the app reads"]
    item = items[index]
    problems = []
    links = [(link.get("type") or "", link.get("url") or "") for link in item.findall(f"{{{PODCAST_NS}}}transcript")]
    timed = [link for link in links if any(kind in f"{link[0]} {link[1]}".lower() for kind in TIMED_TYPES)]
    found = None
    for kind, url in timed[:2]:
        try:
            body, _ = getter(url)
            found = quote_start_ms(taster["quote"], transcript_segments(body.decode("utf-8", "replace"), f"{kind} {url}".lower()))
        except Exception:  # noqa: BLE001 - the next file may do
            continue
        if found is not None:
            break
    if found is None:
        problems.append(f"{pack_id}: quote not placed in the episode's transcript: {taster['quote'][:60]!r}")
    enclosure = item.find("enclosure")
    if enclosure is not None and enclosure.get("url"):
        try:
            lengths = {audio_length(enclosure.get("url"), getter) for _ in range(2)}
        except Exception as error:  # noqa: BLE001 - reported, not raised
            problems.append(f"{pack_id}: could not read the episode's audio: {error}")
        else:
            varies = len(lengths) > 1
            if varies and not episode.get("adsShiftTimes"):
                problems.append(f"{pack_id}: the host serves a different file each time (ads), but adsShiftTimes is false")
            if not varies and episode.get("adsShiftTimes"):
                print(f"{pack_id}: note: the host served the same file twice; adsShiftTimes may be stale")
    return problems


def episode_tasters(catalog: dict) -> list[tuple[str, dict]]:
    return [(pack["id"], pack["podcastTaster"]) for pack in catalog.get("packs", []) if pack.get("podcastTaster")]


def main(argv: list[str] | None = None, fetcher=fetch, getter=fetch_bytes) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--catalog", type=Path, default=CATALOG)
    args = parser.parse_args(argv)
    catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
    found = tasters(catalog)
    problems = check(catalog, fetcher)
    for line in problems:
        print(line)
    print(f"{len(found) - len(problems)} of {len(found)} tasters found on their pages.")
    episodes = episode_tasters(catalog)
    failing = 0
    for pack_id, taster in episodes:
        lines = check_episode(pack_id, taster, getter)
        failing += bool(lines)
        for line in lines:
            print(line)
    print(f"{len(episodes) - failing} of {len(episodes)} episode tasters placed in their transcripts.")
    return 1 if problems or failing else 0


if __name__ == "__main__":
    sys.exit(main())
