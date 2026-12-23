"""A system `Label` given `.fixedSize(horizontal: false, vertical: true)` to wrap still ended in "…" (#6404).

At AX5 the Test Desk saw "Paste your AI's r…" on Your AI (#6367) and "Add to Que…" on the collection screen (#6404),
both system `Label`s carrying that vertical `fixedSize`. The allowance does not make a system `Label`'s title wrap in
every container, so it is not a fix. A label that must show its whole title uses `WholeTitleLabel` (AdaptiveLayout.swift)
or a plain `Text` with no line limit. This scan fails when a system `Label(...)` outside `WholeTitleLabel` is given
that `fixedSize` as its next modifier, and checks that the collection screen's two header buttons use `WholeTitleLabel`.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
SOURCES = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
WRAPS = r"\.fixedSize\(horizontal: false, vertical: true\)"
# `Label(` with balanced parentheses one level deep inside, then the wrap allowance as its next modifier.
SYSTEM_LABEL_WRAPPED = re.compile(r"(?<![\w.])Label\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\s*" + WRAPS)

# Each entry: (file name, words in the label) and why it may stay.
ALLOWED = {
    ("YourAISettingsScreen.swift", "YourAIWords.privacyFootnote"):
        "a Form footer line, not a button; not seen cut, and test_dynamic_type_your_ai.py pins it (#5646)",
}


def _code(path: Path) -> str:
    return re.sub(r"//[^\n]*", "", path.read_text())


def _without_whole_title_label(text: str) -> str:
    start = text.find("struct WholeTitleLabel")
    if start < 0:
        return text
    end = text.find("\n}\n", start)
    return text[:start] + text[end:]


class WholeTitleLabelTests(unittest.TestCase):
    def test_no_system_label_relies_on_fixed_size_to_wrap(self):
        found = []
        for path in sorted(APP.rglob("*.swift")):
            if path.relative_to(APP).parts[0].endswith("Tests"):
                continue
            text = _without_whole_title_label(_code(path))
            for match in SYSTEM_LABEL_WRAPPED.finditer(text):
                label = match.group(0)
                if any(path.name == name and words in label for name, words in ALLOWED):
                    continue
                line = text[: match.start()].count("\n") + 1
                found.append(f"{path.relative_to(ROOT)}:{line}: {' '.join(label.split())[:100]}")
        self.assertEqual(found, [], "use WholeTitleLabel, a system Label still ends in '…' at AX5 (#6404):\n" + "\n".join(found))

    def test_the_scan_catches_the_old_collection_header_label(self):
        old = '''Label(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol)
                .fixedSize(horizontal: false, vertical: true)'''
        two_lines = '''Label(row.playPlan?.label.rawValue ?? LibraryCollectionPlayPlan.Label.start.rawValue,
                  systemImage: row.playPlan?.label == .playAgain ? "arrow.counterclockwise" : "play.fill")
                .fixedSize(horizontal: false, vertical: true)'''
        self.assertRegex(old, SYSTEM_LABEL_WRAPPED)
        self.assertRegex(two_lines, SYSTEM_LABEL_WRAPPED)
        self.assertNotRegex('WholeTitleLabel("Add", systemImage: "plus")\n    .fixedSize(horizontal: false, vertical: true)',
                            SYSTEM_LABEL_WRAPPED)

    def test_collection_header_buttons_use_whole_title_label(self):
        text = _code(SOURCES / "LibraryCollectionScreen.swift")
        start = text.index("func headerButtons")
        body = text[start: text.index("func entryRow", start)]
        # Play All and Add to Queue, plus Play the Stops and its Play All on a collection with stops (#5872).
        self.assertEqual(len(re.findall(r"WholeTitleLabel\(", body)), 4, "every header button uses WholeTitleLabel (#6404)")
        self.assertIsNone(re.search(r"(?<![\w.])Label\(", body), "a system Label is back in the collection header (#6404)")

    def test_whole_title_label_wraps_at_accessibility_sizes(self):
        text = _code(SOURCES / "AdaptiveLayout.swift")
        struct = text[text.index("struct WholeTitleLabel"):]
        accessible = struct[struct.index("isAccessibilitySize"): struct.index("} else {")]
        self.assertIn("Text(title)", accessible)
        self.assertIn(".lineLimit(nil)", accessible)
        self.assertRegex(accessible, WRAPS)
        self.assertNotRegex(accessible, r"(?<![\w.])Label\(")


if __name__ == "__main__":
    unittest.main()
