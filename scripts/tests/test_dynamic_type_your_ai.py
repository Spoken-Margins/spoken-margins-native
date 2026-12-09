"""Your AI's row labels wrap at the largest text sizes instead of ending in "…" (#5646).

At AX5 the Test Desk saw "Paste your AI's r…" in Settings > Your AI while the refusal message under it wrapped in full:
the message carried `.fixedSize(horizontal: false, vertical: true)` and the button's label did not. This scan fails
when any label on the screen (Paste your AI's reply, Choose a file, Quick Folder, the privacy line; #5604 cut Share with
Your AI and Copy Prompt) loses that
allowance, so a label added later is checked too.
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


class YourAIDynamicTypeTests(unittest.TestCase):
    def test_every_button_label_wraps(self):
        labels = _button_labels(_text())
        names = " ".join(line for line, _ in labels)
        for word in ("YourAIWords.pasteReply", "YourAIWords.chooseFile", "YourAIWords.quickFolder", "YourAIWords.privacyFootnote"):
            self.assertIn(word, names)
        for line, following in labels:
            self.assertEqual(following, WRAPS, f"{line} must wrap at large text sizes (#5646)")

    def test_the_paste_row_keeps_its_full_width_tap_area(self):
        text = _text()
        row = text[text.index("private var pasteRow"):text.index("private func pasteFromClipboard")]
        self.assertIn(".frame(maxWidth: .infinity, alignment: .leading)", row)
        self.assertIn(".contentShape(Rectangle())", row)
        self.assertIn('systemImage: "doc.on.clipboard"', row)


if __name__ == "__main__":
    unittest.main()
