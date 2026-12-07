"""The seeded-flow script's chapter fold labels match the app's (#5850).

`Gate1FlowUITests.openFoldedChapters` finds a folded Timeline chapter by its fold control's VoiceOver label. Since
#4778 the control says "Expand" and "Collapse" (`TimelineRowLines.foldLabel`), but the script looked for "Expand
chapter" and "Collapse chapter", so it never opened a chapter. It passed only at cuts where the seeded turn's chapter
happened to load unfolded, and failed at b38bc5e and 1377fe8 when it loaded folded.

UI tests can't import SessionKit, so this reads both sources: the script's two label constants must equal the strings
`foldLabel` returns, and the fold predicates must use those constants rather than a literal.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ROW_LINES = ROOT / "Packages" / "SessionKit" / "Sources" / "SessionKit" / "TimelineRowLines.swift"
GATE1_FLOW = ROOT / "App" / "SpokenMarginsAppUITests" / "Gate1FlowUITests.swift"

FOLD_LABEL = re.compile(r'func foldLabel\(isFolded: Bool\) -> String \{\s*isFolded \? "([^"]*)" : "([^"]*)"')
CONSTANT = re.compile(r'static let (chapterFold(?:Expand|Collapse)Label) = "([^"]*)"')
FOLD_ID = '"timeline.chapter.fold."'


def app_fold_labels(text: str) -> tuple[str, str] | None:
    match = FOLD_LABEL.search(text)
    return (match.group(1), match.group(2)) if match else None


def script_fold_labels(text: str) -> dict[str, str]:
    return dict(CONSTANT.findall(text))


def literal_fold_predicates(text: str) -> list[int]:
    """Lines that match a fold control by identifier and then compare its label to a string literal."""
    return [number for number, line in enumerate(text.splitlines(), 1)
            if FOLD_ID in line and re.search(r'label (?:==|BEGINSWITH|CONTAINS)[^,]*%@", "[^"]*", "', line)]


class FoldLabelTests(unittest.TestCase):
    def test_scan_reads_both_sides(self):
        app = 'public static func foldLabel(isFolded: Bool) -> String {\n        isFolded ? "Open" : "Shut"\n    }'
        self.assertEqual(app_fold_labels(app), ("Open", "Shut"))
        script = ('private static let chapterFoldExpandLabel = "Open"\n'
                  'private static let chapterFoldCollapseLabel = "Shut"\n')
        self.assertEqual(script_fold_labels(script),
                         {"chapterFoldExpandLabel": "Open", "chapterFoldCollapseLabel": "Shut"})
        stale = 'format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "timeline.chapter.fold.", "Expand chapter"))'
        self.assertEqual(literal_fold_predicates(stale), [1])
        fixed = 'format: "identifier BEGINSWITH %@ AND label == %@", "timeline.chapter.fold.", Self.chapterFoldExpandLabel))'
        self.assertEqual(literal_fold_predicates(fixed), [])

    def test_script_labels_match_the_app(self):
        app = app_fold_labels(ROW_LINES.read_text())
        self.assertIsNotNone(app, f"foldLabel's ternary not found in {ROW_LINES.name}; update this scan")
        script = GATE1_FLOW.read_text()
        self.assertEqual(script_fold_labels(script),
                         {"chapterFoldExpandLabel": app[0], "chapterFoldCollapseLabel": app[1]},
                         "Gate1FlowUITests' fold labels differ from TimelineRowLines.foldLabel")
        self.assertEqual(literal_fold_predicates(script), [],
                         "match the fold control with chapterFoldExpandLabel/chapterFoldCollapseLabel, not a literal")
        self.assertIn("Self.chapterFoldExpandLabel", script)
        self.assertIn("Self.chapterFoldCollapseLabel", script)


if __name__ == "__main__":
    unittest.main()
