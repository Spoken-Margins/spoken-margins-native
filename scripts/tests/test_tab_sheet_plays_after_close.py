"""A sheet presented from inside the tabs never starts playback itself (#6361).

Starting an item moves the root from the tabs to the player (`Gate1RootView.showsTabs` goes false), which takes the
tabs, and every sheet a tab screen presented, out of the view tree. On 2026-12-17 the Test Desk tapped Play All on Your
AI's Crash course "In your Library" page: the sheet called `model.playCollection` and then `dismiss()` in the same tap,
and a blank, fresh Crash course sheet sat over Now Playing for about 40 seconds with no accessibility tree; the first
Cancel did nothing. Save from Safari's sheet already did it the safe way: it hands the item back, and its presenter
starts it in the sheet's `onDismiss`.

This scan reads the sheets below, presented from screens inside the tabs, and fails if one calls a model method that
starts playback. A new sheet like them hands its play to its presenter's `onDismiss` and joins the list.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"

# Sheet content views presented from a screen inside the tabs, and the file each lives in.
TAB_SHEETS = {
    "AIBriefFlow": "AIBriefFlow.swift",  # Settings > Your AI, a job tile (#5604)
    # Settings > More Places for Margins; it also pushes Your AI, whose Play All it hands on as an action (#6361).
    "MarginDestinationSheet": "MarginDestinationSheet.swift",
}

# Model calls that start (or offer to start) an item, and so move the root to the player.
STARTS_PLAYBACK = re.compile(
    r"\bmodel\.(playCollection|startItem|continueListening|startNewSession|startItemFromBeginning|"
    r"continueWithoutNewMargins|reviewNewMargins|playWelcomeFromStart|startFromRow)\(")


def struct_body(text, name):
    """The source of `struct <name>` up to its matching closing brace."""
    match = re.search(r"\bstruct " + re.escape(name) + r"\b[^{]*\{", text)
    if not match:
        return None
    depth = 0
    for index in range(match.end() - 1, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[match.start():index + 1]
    return None


class TabSheetPlaysAfterCloseTests(unittest.TestCase):
    def test_tab_sheets_hand_playback_to_their_presenter(self):
        found = []
        for name, file in TAB_SHEETS.items():
            body = struct_body((SOURCES / file).read_text(encoding="utf-8"), name)
            self.assertIsNotNone(body, f"struct {name} not found in {file}; update TAB_SHEETS")
            for number, line in enumerate(body.splitlines(), 1):
                if STARTS_PLAYBACK.search(line.split("//")[0]):
                    found.append(f"{file} ({name}, line {number} of the struct): {line.strip()}")
        self.assertEqual(found, [], "A sheet inside the tabs starts playback itself; hand the play to the presenter's "
                         "onDismiss instead (#6361):\n" + "\n".join(found))

    def test_scan_catches_a_direct_play(self):
        sample = ("struct AIBriefFlow: View {\n  var body: some View {\n"
                  "    Button(\"Play All\") { model.playCollection(plan, name: n) { _ in } }\n  }\n}\n")
        body = struct_body(sample, "AIBriefFlow")
        self.assertTrue(any(STARTS_PLAYBACK.search(line) for line in body.splitlines()))


if __name__ == "__main__":
    unittest.main()
