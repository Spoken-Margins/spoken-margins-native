"""Your AI's row labels wrap at the largest text sizes instead of ending in "…" (#5646).

At AX5 the Test Desk saw "Paste your AI's r…" in Settings > Your AI while the refusal message under it wrapped in full:
the message carried `.fixedSize(horizontal: false, vertical: true)` and the button's label did not. This scan fails
when any label on the screen (Paste your AI's reply, Choose a file, Quick Folder, the privacy line; #5604 cut Share with
Your AI and Copy Prompt) loses that
allowance, so a label added later is checked too.

That allowance alone did not hold (#6367): on 2026-12-17, with it on the Paste label, AX5 still showed "Paste your AI's
r…" and "Cho / ose a fi…". A system `Label` in these Form rows keeps the title narrow beside its icon. The rows now use
`YourAIRowLabel`, a plain `Text` with no line limit that goes under its icon at accessibility sizes; this scan fails if
a row goes back to a system `Label` or the row label loses either part.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCREEN = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "YourAISettingsScreen.swift"
WRAPS = ".fixedSize(horizontal: false, vertical: true)"


def _text() -> str:
    return re.sub(r"//[^\n]*", "", SCREEN.read_text())


def _button_labels(text):
    """Each `Label(…YourAIWords.…)` line on the screen, with the line after it."""
    lines = text.splitlines()
    found = []
    for index, line in enumerate(lines):
        if re.search(r"\bLabel\(.*YourAIWords\.", line):
            found.append((line.strip(), lines[index + 1].strip() if index + 1 < len(lines) else ""))
    return found


ROW_WORDS = ("YourAIWords.pasteReply", "YourAIWords.chooseFile", "YourAIWords.quickFolder")


def _row_label_struct(text):
    start = text.index("struct YourAIRowLabel")
    return text[start:]


class YourAIDynamicTypeTests(unittest.TestCase):
    def test_every_button_label_wraps(self):
        labels = _button_labels(_text())
        names = " ".join(line for line, _ in labels)
        self.assertIn("YourAIWords.privacyFootnote", names)
        for line, following in labels:
            self.assertEqual(following, WRAPS, f"{line} must wrap at large text sizes (#5646)")

    def test_rows_use_the_row_label_not_a_system_label(self):
        text = _text()
        for line in text.splitlines():
            if re.search(r"\bLabel\(", line) and "YourAIRowLabel" not in line:
                for word in ROW_WORDS:
                    self.assertNotIn(word, line, f"{word} is a system Label again; use YourAIRowLabel (#6367)")
        for word in ROW_WORDS:
            self.assertRegex(text, r"YourAIRowLabel\(title:[^\n]*" + re.escape(word), f"{word} must use YourAIRowLabel (#6367)")

    def test_row_label_wraps_in_full_and_stacks_at_accessibility_sizes(self):
        body = _row_label_struct(_text())
        self.assertIn(".lineLimit(nil)", body)
        self.assertIn(WRAPS, body)
        self.assertIn("VStackLayout", body)
        self.assertRegex(_text(), r"stacked: dynamicTypeSize\.isAccessibilitySize")

    def test_the_paste_row_keeps_its_full_width_tap_area(self):
        text = _text()
        row = text[text.index("private var pasteRow"):text.index("private func pasteFromClipboard")]
        self.assertIn(".frame(maxWidth: .infinity, alignment: .leading)", row)
        self.assertIn(".contentShape(Rectangle())", row)
        self.assertIn('systemImage: "doc.on.clipboard"', row)


if __name__ == "__main__":
    unittest.main()
