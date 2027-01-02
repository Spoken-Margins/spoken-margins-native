"""Following's groupings are called collections, the Library's word, on every screen (#4343).

Cole chose one noun on 2026-11-29 ("Yes to both"): Following's lists (#4046) are collections, and Share list became
Share collection. This scan reads the Swift files that draw or word those groupings and fails on a listener-facing
string literal that still says "list" or "lists", so a half-renamed screen can't come back. "reading list" (a followed
paper source, #4341) is a kind of source, not a grouping, and stays; so do identifier-shaped tokens (record kinds,
accessibility identifiers, URL paths) and the file names the Design keeps.

Cost and catch: a few hundred milliseconds inside the existing Swift scans, on every PR. It catches a string that
says "list" on a collection screen. The waste signal: it never fails in 90 days.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
KIT = ROOT / "Packages" / "SessionKit" / "Sources"
FILES = [
    KIT / "SessionKit" / "FollowLists.swift",
    KIT / "SessionKit" / "FollowListEditing.swift",
    KIT / "SessionKit" / "FollowListScreens.swift",
    KIT / "SessionKit" / "FollowingByList.swift",
    KIT / "SessionKit" / "ListLinkScreens.swift",
    KIT / "SessionKit" / "ListeningRuleScreens.swift",
    KIT / "SessionKit" / "CollectionNames.swift",
    KIT / "SessionKitFeeds" / "OPMLListSharing.swift",
    KIT / "SessionKitFeeds" / "OPMLListImport.swift",
    KIT / "SessionKitFeeds" / "ShareCollectionContents.swift",
    APP / "FollowListPickerSheet.swift",
    APP / "FollowListScreen.swift",
    APP / "FollowListsScreen.swift",
    APP / "FollowingListCards.swift",
    APP / "ExperienceSourcesScreen.swift",
    APP / "ExperienceShowScreen.swift",
    APP / "ListLinkPreviewScreen.swift",
    # OPMLImportScreen.swift is left out: its own literals mean a file's or a Shortcut's list of shows, not a grouping, and
    # its grouping words come from OPMLListSharing.swift above.
    APP / "RulesScreen.swift",
    APP / "Gate1AppModel+FollowLists.swift",
    APP / "Gate1AppModel+ListLinks.swift",
    APP / "CollectionLinkRow.swift",
]
WORD = re.compile(r"\blists?\b", re.I)
KEPT = re.compile(r"\breading lists?\b", re.I)
# Record kinds, identifiers, paths and keys: no space, and a separator or a camel hump a sentence never has.
IDENTIFIER = re.compile(r"^(?=[^ ]*(?:[._:/\-]|[a-z][A-Z]))[^ ]+$")
# Not a grouping: a file name the Design keeps (`<name>.opml` falls back to "List.opml"), the temporary folder a shared
# file is written in, and a followed paper source's own list of papers (#4341).
ALLOWED = {
    ("OPMLListImport.swift", "List"),
    ("Gate1AppModel+ListLinks.swift", "Shared lists"),
    ("ExperienceSourcesScreen.swift", "Opens the list\'s papers."),
}


def literals(source: str):
    """Yields (line number, text) for each string literal, with interpolations blanked and comments skipped."""
    i, line, n = 0, 1, len(source)
    while i < n:
        c = source[i]
        if c == "\n":
            line += 1
            i += 1
        elif source.startswith("//", i):
            while i < n and source[i] != "\n":
                i += 1
        elif source.startswith("/*", i):
            end = source.find("*/", i + 2)
            end = n if end < 0 else end + 2
            line += source.count("\n", i, end)
            i = end
        elif c == '"':
            triple = source.startswith('"""', i)
            i += 3 if triple else 1
            start_line, text, nested = line, [], []
            while i < n:
                if source.startswith("\\(", i):
                    depth, i, inner = 1, i + 2, i + 2
                    while i < n and depth:
                        depth += {"(": 1, ")": -1}.get(source[i], 0)
                        i += 1
                    # A literal inside the interpolation, such as `\(name ?? "a deleted list")`, is read too.
                    nested.extend((start_line, found) for _, found in literals(source[inner:i - 1]))
                    text.append("…")
                elif source[i] == "\\":
                    text.append(source[i:i + 2])
                    i += 2
                elif triple and source.startswith('"""', i):
                    i += 3
                    break
                elif not triple and source[i] == '"':
                    i += 1
                    break
                else:
                    if source[i] == "\n":
                        line += 1
                    text.append(source[i])
                    i += 1
            yield start_line, "".join(text)
            yield from nested
        else:
            i += 1


def offenders(path: Path):
    found = []
    for number, text in literals(path.read_text()):
        if not WORD.search(KEPT.sub("", text)):
            continue
        if IDENTIFIER.match(text) or (path.name, text) in ALLOWED:
            continue
        found.append(f"{path.name}:{number}: {text!r}")
    return found


class CollectionWordGuard(unittest.TestCase):
    def test_collection_screens_never_say_list(self):
        found = [hit for path in FILES if path.exists() for hit in offenders(path)]
        self.assertEqual(found, [], "say collection, not list (#4343):\n" + "\n".join(found))

    def test_the_scanned_files_exist(self):
        missing = [str(path.relative_to(ROOT)) for path in FILES if not path.exists()]
        self.assertEqual(missing, [])

    def test_the_scan_sees_a_list_word_and_keeps_the_exceptions(self):
        sample = 'let a = "Share list"\nlet b = "reading list"\nlet c = "list:\\(id)" // a list\nlet d = "Lists"\n'
        sample += 'let e = "in \\(name ?? "a deleted list")"\n'
        hits = [text for _, text in literals(sample) if WORD.search(KEPT.sub("", text)) and not IDENTIFIER.match(text)]
        self.assertEqual(hits, ["Share list", "Lists", "a deleted list"])


if __name__ == "__main__":
    unittest.main()
