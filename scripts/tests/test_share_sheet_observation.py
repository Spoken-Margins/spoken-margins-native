"""The Share Margins sheet watches only its coordinator, and lays its Margin list out eagerly (#5600).

On Build 39 the owner tapped Share on the playback screen and the sheet "flickers up and down", drew its content in the
lower half under a blank band, and on another item lost its heading above a list that would not scroll back up, where a
pull down closed the sheet instead. Two things in the sheet moved its layout while nobody touched it:

1. `Build23SenderSharingExperience` and `Build23SenderSharingHost` took the whole `Gate1AppModel` as an
   `@EnvironmentObject`. The coordinator already coalesces the model's publishes and redraws the sheet only for a
   sharing input or for this item starting or stopping (#3839), but the environment object undid that: every publish
   while audio played ran the sheet's body again (the class #5610 hit in Settings, 239 rebuilds while playing).
2. The Margin cards sat in a `LazyVStack` inside the sheet's `ScrollView`. A lazy stack guesses the height of cards it
   has not drawn; the cards change height as cleanup removes words, and each corrected guess moved the list.

The scan fails when a view type declared in the sheet's files watches `Gate1AppModel`, or when the sheet's scrolling
screen builds a lazy stack. The reply sheet's Choose step keeps its `LazyVGrid` (its columns adapt to the width, which
an eager stack can't do): its selection rows hold a Margin's words as they are, with no cleanup to change their height.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
# Every file that declares a view drawn inside the Share Margins sheet.
SHEET_FILES = (
    "Build23SenderSharingExperience.swift",
    "Build23SenderSharingComponents.swift",
    "Build23MarginListCard.swift",
    "Build23MarginPieces.swift",
)
HOST_FILE = "Gate1RootView.swift"
HOST = "Build23SenderSharingHost"
# The file whose ScrollView holds the list.
SCREEN_FILE = "Build23SenderSharingExperience.swift"

WATCHES_MODEL = re.compile(r"@(?:EnvironmentObject|ObservedObject|StateObject)\b[^\n]*:\s*Gate1AppModel\b")
LAZY = re.compile(r"\bLazy(?:VStack|HStack)\s*\(")
STRUCT = re.compile(r"^(?:@MainActor\s+)?(?:private |fileprivate |internal )?struct\s+([A-Z]\w*)\b", re.M)


def _code(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?<!:)//[^\n]*", "", text)


def _structs(text: str) -> list:
    """(name, declaration text up to the next struct) for each struct in already comment-stripped code."""
    starts = [(m.start(), m.group(1)) for m in STRUCT.finditer(text)]
    return [(name, text[start: starts[i + 1][0] if i + 1 < len(starts) else len(text)])
            for i, (start, name) in enumerate(starts)]


def model_watchers(files: dict, host_text: str) -> list:
    """Views in the sheet that watch the whole model. `files` maps a file name to its source."""
    found = []
    for file_name, text in files.items():
        for name, body in _structs(_code(text)):
            if WATCHES_MODEL.search(body):
                found.append(f"{name} ({file_name})")
    for name, body in _structs(_code(host_text)):
        if name == HOST and WATCHES_MODEL.search(body):
            found.append(f"{name} ({HOST_FILE})")
    return found


def lazy_stacks(screen_text: str) -> list:
    code = _code(screen_text)
    return [code[:m.start()].count("\n") + 1 for m in LAZY.finditer(code)]


def _read(name: str) -> str:
    return (SOURCES / name).read_text(encoding="utf-8")


class ShareSheetObservationTests(unittest.TestCase):
    def test_no_view_in_the_share_sheet_watches_the_whole_model(self):
        found = model_watchers({name: _read(name) for name in SHEET_FILES}, _read(HOST_FILE))
        self.assertEqual(found, [], "These Share Margins views watch Gate1AppModel and redraw on every playback publish; "
                         "read the model through Build23SharingCoordinator instead: " + ", ".join(found))

    def test_the_share_sheet_lays_its_list_out_eagerly(self):
        lines = lazy_stacks(_read(SCREEN_FILE))
        self.assertEqual(lines, [], f"{SCREEN_FILE} builds a lazy stack at line(s) {lines}: its guessed card heights "
                         "move the list as cleanup changes them (#5600). Use VStack.")

    def test_the_scan_catches_the_shape_build_39_had(self):
        sheet = ("@MainActor\nstruct Build23SenderSharingExperience: View {\n"
                 "    @ObservedObject var coordinator: Build23SharingCoordinator\n"
                 "    @EnvironmentObject private var model: Gate1AppModel\n"
                 "    var body: some View { ScrollView { LazyVStack(alignment: .leading, spacing: 12) { } } }\n}\n")
        host = ("@MainActor\nstruct Build23SenderSharingHost: View {\n"
                "    @EnvironmentObject private var model: Gate1AppModel\n}\n"
                "struct Gate1RootView: View {\n    @EnvironmentObject private var model: Gate1AppModel\n}\n")
        self.assertEqual(model_watchers({SCREEN_FILE: sheet}, host),
                         [f"Build23SenderSharingExperience ({SCREEN_FILE})", f"{HOST} ({HOST_FILE})"])
        self.assertEqual(lazy_stacks(sheet), [5])

    def test_a_comment_naming_a_lazy_stack_or_the_model_passes(self):
        sheet = ("struct Build23SenderSharingExperience: View {\n"
                 "    // was @EnvironmentObject private var model: Gate1AppModel\n"
                 "    /// Not a LazyVStack( any more.\n"
                 "    let coordinator: Build23SharingCoordinator\n}\n")
        self.assertEqual(model_watchers({SCREEN_FILE: sheet}, ""), [])
        self.assertEqual(lazy_stacks(sheet), [])


if __name__ == "__main__":
    unittest.main()
