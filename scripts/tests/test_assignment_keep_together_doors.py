"""Every door that imports several documents at once offers "Keep these together?" (#6007).

Two or more documents picked or shared together may be an assignment and its readings. #6433 offers to keep them
together from the Library's Files pick and first run's "Your file". Files shared together from another app (#6406,
`Gate1AppModel+SharedFileBatches.swift`) use the same import but are left out by the Design until #6406 decides. So every app call of `importFilesWithTranscriptRule(urls:` whose list is not one literal file must sit in a file that
calls `AssignmentKeepTogetherState.shared.offer(`, or be listed below with why it may not.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
CALL = re.compile(r"\bimportFilesWithTranscriptRule\(\s*urls:\s*(\[[^\]\n]*\]|[\w.]+)")
OFFER = "AssignmentKeepTogetherState.shared.offer("
LINE_COMMENT = re.compile(r"//[^\n]*")
ONE_FILE = re.compile(r"^\[[^,\]]+\]$")

# Files whose several-file import may skip the offer, with why.
NO_OFFER = {
    # A share drains at launch or foreground, not at a moment the listener chose, so the sheet would rise unasked.
    # #6007's Design leaves this door for later; #6406 decides whether and how it offers.
    "Gate1AppModel+SharedFileBatches.swift": "#6406: shared files drain unasked; the Design leaves this door for later",
}


def several_file_doors(sources: Path = SOURCES):
    """(file name, urls argument, whether the file offers) for each call whose list may hold several files."""
    doors = []
    for path in sorted(sources.rglob("*.swift")):
        text = LINE_COMMENT.sub("", path.read_text(encoding="utf-8"))
        for match in CALL.finditer(text):
            argument = match.group(1).strip()
            if ONE_FILE.match(argument):
                continue
            doors.append((path.name, argument, OFFER in text))
    return doors


class AssignmentKeepTogetherDoorsTests(unittest.TestCase):
    def test_every_several_file_import_offers_keep_together(self):
        doors = several_file_doors()
        names = {name for name, _, _ in doors}
        for expected in ("ExperienceAddSourceFlow.swift", "FirstRunPickScreen.swift",
                         "Gate1AppModel+SharedFileBatches.swift"):
            self.assertIn(expected, names, "the scan should find the Library pick, first run and shared files")
        missing = [f"{name}: importFilesWithTranscriptRule(urls: {argument}" for name, argument, offers in doors
                   if not offers and name not in NO_OFFER]
        self.assertEqual(missing, [], "a several-file import that doesn't offer \"Keep these together?\" (#6007)")

    def test_a_door_without_the_offer_is_caught(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, "Door.swift").write_text(
                "func f() { model.importFilesWithTranscriptRule(urls: batch.fileURLs, route: route) }\n"
                "func g() { model.importFilesWithTranscriptRule(urls: [url], route: route) }\n", encoding="utf-8")
            self.assertEqual(several_file_doors(Path(folder)), [("Door.swift", "batch.fileURLs", False)])


if __name__ == "__main__":
    unittest.main()
