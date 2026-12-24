"""Every top-bar item on an always-dark plate draws with no Liquid Glass behind it (#6022).

On the player the glass behind Back, Share and the ⋯ menu sometimes turned pale while the screen stayed dark green, mostly
at accessibility5, and the lime icons fell to 1.26 to 3.17 to 1 against it (Test Desk on PR #6015). The pale state could not
be produced on demand, so no simulator test can read it; the fix takes the glass away (`onDarkPlate()`, which hides the
item's shared background), and this scan keeps every such item that way on the host.

A screen forces a dark bar with `.toolbarColorScheme(.dark ...)` (or a conditional one). The first `.toolbar {` block
within a few lines after it is that bar's content. Each `ToolbarItem(` or `ToolbarItemGroup(` placed `.topBarLeading`,
`.topBarTrailing` or `.navigation` in that block, and every one in a `ToolbarContent` type the block uses (listed in
`CONTENT_TYPES`), must be followed by `.onDarkPlate(` or `.sharedBackgroundVisibility(` once its closure closes.

Screens left out on purpose are in `NOT_YET`, each with its follow-up issue.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
WINDOW = 12
TOP_BAR = re.compile(r"\bToolbarItem(?:Group)?\(\s*placement:\s*\.(topBarLeading|topBarTrailing|navigation)\b")
HIDES_GLASS = (".onDarkPlate(", ".sharedBackgroundVisibility(")

# ToolbarContent types drawn inside a dark bar, whose items are checked in full.
CONTENT_TYPES = {"PlaybackLeadingToolbar.swift"}

# Dark bars not yet changed, with why. Remove a line when its screen is fixed.
NOT_YET: dict[str, str] = {}


def _code(line: str) -> str:
    return line.split("//", 1)[0]


def _block_end(lines: list[str], start: int) -> int:
    """Index of the line where the brace opened on or after `start` closes."""
    depth = 0
    opened = False
    for index in range(start, len(lines)):
        for char in _code(lines[index]):
            if char == "{":
                depth += 1
                opened = True
            elif char == "}":
                depth -= 1
                if opened and depth == 0:
                    return index
    return len(lines) - 1


def _items_without_modifier(lines: list[str], first: int, last: int) -> list[int]:
    """1-based lines of top-bar items in lines[first..last] whose closure isn't followed by a glass-hiding modifier."""
    found = []
    index = first
    while index <= last:
        if TOP_BAR.search(_code(lines[index])):
            end = _block_end(lines, index)
            after = _code(lines[end]).split("}")[-1] + "".join(_code(l) for l in lines[end + 1:end + 3])
            following = after.strip()
            if not any(following.startswith(mark) for mark in HIDES_GLASS):
                found.append(index + 1)
            index = end + 1
            continue
        index += 1
    return found


def unguarded(path: Path) -> list[int]:
    lines = path.read_text().splitlines()
    if path.name in CONTENT_TYPES:
        return _items_without_modifier(lines, 0, len(lines) - 1)
    found = []
    for index, line in enumerate(lines):
        code = _code(line)
        if ".toolbarColorScheme(" not in code or ".dark" not in code:
            continue
        for start in range(index + 1, min(len(lines), index + WINDOW)):
            if re.search(r"\.toolbar\s*\{", _code(lines[start])):
                found += _items_without_modifier(lines, start, _block_end(lines, start))
                break
    return found


class DarkPlateToolbarGlassTests(unittest.TestCase):
    def test_every_top_bar_item_on_a_dark_plate_hides_its_glass(self):
        offenders = {
            path.name: lines
            for path in sorted(SOURCES.rglob("*.swift"))
            if path.name not in NOT_YET and (lines := unguarded(path))
        }
        self.assertEqual(offenders, {}, "add .onDarkPlate() after each top-bar item of a forced-dark bar (#6022)")

    def test_the_scan_sees_the_items_it_guards(self):
        # The player's Back (in its content type), its Find and its Share/⋯ group, the live session's Back, the arrival
        # preview's Back and the picture viewer's Done.
        counts = {}
        names = ("PlaybackLeadingToolbar.swift", "PlaybackScreen.swift", "LiveSessionView.swift",
                 "MarginsArrivalPreviewView.swift", "TimelineClipPicture.swift")
        for name in names:
            text = (SOURCES / name).read_text()
            counts[name] = text.count(".onDarkPlate(")
        self.assertEqual(counts, {
            "PlaybackLeadingToolbar.swift": 2, "PlaybackScreen.swift": 2, "LiveSessionView.swift": 1,
            # A friend's arrival preview and the Timeline picture viewer (#6241).
            "MarginsArrivalPreviewView.swift": 1, "TimelineClipPicture.swift": 1,
        })

    def test_not_yet_screens_still_have_a_dark_bar(self):
        for name in NOT_YET:
            self.assertTrue(unguarded(SOURCES / name), f"{name} is fixed or gone: take it off NOT_YET")

    def test_the_scan_flags_an_item_with_glass(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            bad = Path(folder) / "Bad.swift"
            bad.write_text(
                ".toolbarBackground(.visible, for: .navigationBar)\n"
                ".toolbarColorScheme(.dark, for: .navigationBar)\n"
                ".toolbar {\n"
                "    ToolbarItem(placement: .topBarLeading) {\n"
                "        Button {} label: { Image(systemName: \"chevron.left\") }\n"
                "    }\n"
                "    ToolbarItem(placement: .principal) { Text(\"x\") }\n"
                "    ToolbarItemGroup(placement: .topBarTrailing) { share }\n"
                "        .onDarkPlate()\n"
                "}\n"
            )
            self.assertEqual(unguarded(bad), [4])
            good = Path(folder) / "Good.swift"
            good.write_text(
                ".toolbarColorScheme(on ? .dark : nil, for: .navigationBar)\n"
                ".toolbar {\n"
                "    ToolbarItem(placement: .topBarLeading) {\n"
                "        Button {} label: { Image(systemName: \"chevron.left\") }\n"
                "    }\n"
                "    .onDarkPlate(on)\n"
                "    ToolbarItemGroup(placement: .keyboard) { Button(\"Done\") {} }\n"
                "}\n"
            )
            self.assertEqual(unguarded(good), [])
            light = Path(folder) / "Light.swift"
            light.write_text(".toolbar {\n    ToolbarItem(placement: .topBarLeading) { back }\n}\n")
            self.assertEqual(unguarded(light), [])


if __name__ == "__main__":
    unittest.main()
