"""A notes folder on Notes & Files is one VoiceOver element whose words come from SessionKit (#5553).

The row used to read "Inbox · All Margins · Delivering" and was a combined element, so the way to the Obsidian
switches sounded like a status line. Now `MarginOutputDestinationRow` takes its label, value and hint only from
`MarginOutputDestinationRowWords` (host-tested word for word in `MarginOutputDestinationStateTests`), ignores its
children, carries `settings.marginOutput.destination`, and leaves the button trait to its NavigationLink: an
`.isButton` on the inner label made VoiceOver say "button" twice. Hosted accessibility lookups can't see SwiftUI ids,
so the runtime check of the traits is the Test Desk's VoiceOver step. Folders set up through "Grow your notes" draw
the same row (#6356).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VIEWS = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "PKMSettingsViews.swift"


def row_source(text: str) -> str:
    """The body of `struct MarginOutputDestinationRow`, comments removed."""
    start = text.index("struct MarginOutputDestinationRow")
    end = text.index("\nstruct ", start + 1)
    return re.sub(r"(?<!:)//[^\n]*", "", text[start:end])


def problems(source: str) -> list[str]:
    found = []
    if ".accessibilityElement(children: .ignore)" not in source:
        found.append("the row is not one element that ignores its children")
    for modifier, words in (
        ("accessibilityLabel", "words.label"),
        ("accessibilityValue", "words.value"),
        ("accessibilityHint", "MarginOutputDestinationRowWords.hint"),
    ):
        calls = re.findall(rf"\.{modifier}\(([^)]*)\)", source)
        if calls != [words]:
            found.append(f".{modifier} must be exactly ({words}), found {calls}")
    if "MarginOutputDestinationRowWords(" not in source:
        found.append("the row's words are not built by MarginOutputDestinationRowWords")
    if '.accessibilityIdentifier("settings.marginOutput.destination")' not in source:
        found.append("the row lost its identifier settings.marginOutput.destination")
    if ".isButton" in source:
        found.append("the row adds .isButton; the NavigationLink already gives the trait")
    return found


class NotesFolderRowTests(unittest.TestCase):
    def test_the_row_reads_its_words_from_sessionkit(self):
        self.assertEqual(problems(row_source(VIEWS.read_text())), [])

    def test_a_grown_folder_draws_the_same_row(self):
        """#6356: a folder from "Grow your notes" said "Delivering" and never mentioned Obsidian on a row of its own."""
        text = VIEWS.read_text()
        self.assertIn("MarginOutputDestinationRow(grown: row)", text)
        self.assertIn("init(grown row: MarginOutputCoordinator.GrownRow)", row_source(text))
        steps = (VIEWS.parent / "GrowNotesSteps.swift").read_text()
        self.assertNotIn("struct GrownNotesDestinationRow", steps, "a second grown row would drift from these words")

    def test_the_scan_catches_a_row_that_goes_back(self):
        good = row_source(VIEWS.read_text())
        self.assertTrue(problems(good.replace(".accessibilityElement(children: .ignore)", ".accessibilityElement(children: .combine)")))
        self.assertTrue(problems(good.replace(".accessibilityValue(words.value)", '.accessibilityValue("Delivering")')))
        self.assertTrue(problems(good + "\n.accessibilityAddTraits(.isButton)\n"))
        self.assertTrue(problems(good.replace('"settings.marginOutput.destination"', '"x"')))


if __name__ == "__main__":
    unittest.main()
