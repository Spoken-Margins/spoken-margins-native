"""Nothing drawn in Settings' Form watches the whole app model (#5610).

Settings reads the model through a `ScreenInputsFeed`, so a publish that leaves its rows alone does not redraw the
form (#4028). One section, `MarginOutputSettingsSection`, still took the model as an `@EnvironmentObject`, so it was
drawn again on every playback tick. Each pass changed Settings' Form under the "Where your Margins go" row, and the
sheet that row opened closed and came back as a new screen: 30 rebuilds on the owner's phone (Build 39), 239 on the
Test Desk while playing and none while idle. The sheet is now presented from outside the Form; this keeps the Form
itself quiet while something plays.

The scan reads every row-shaped view type that `SettingsScreen.swift` builds by name (a name ending in Section, Row,
Rows, Button, Picker, Toggle, Label, Card or Explained) and fails when one of them declares an `@EnvironmentObject`,
`@ObservedObject` or `@StateObject` of type `Gate1AppModel`. Screens pushed from a row (`...Screen`, the Terms view)
are drawn only once opened and are left out. A row that needs one object of
the model's (the Notes Folder coordinator, the Quick Folder state) watches that object instead.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
SETTINGS = SOURCES / "SettingsScreen.swift"
WATCHES_MODEL = re.compile(r"@(?:EnvironmentObject|ObservedObject|StateObject)\b[^\n]*:\s*Gate1AppModel\b")
BUILT = re.compile(r"(?<![\w.])([A-Z][A-Za-z0-9]*(?:Section|Row|Rows|Button|Picker|Toggle|Label|Card|Explained))\s*\(")
STRUCT = re.compile(r"^(?:private |fileprivate |internal )?struct\s+([A-Z]\w*)\b[^{\n]*:\s*[^{\n]*\bView\b", re.M)


def _code(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?<!:)//[^\n]*", "", text)


def _view_bodies() -> dict:
    """Each View struct's declaration text, from its line to the next struct, by name."""
    bodies = {}
    for path in SOURCES.rglob("*.swift"):
        text = _code(path.read_text(encoding="utf-8"))
        starts = [(m.start(), m.group(1)) for m in STRUCT.finditer(text)]
        for index, (start, name) in enumerate(starts):
            end = starts[index + 1][0] if index + 1 < len(starts) else len(text)
            bodies.setdefault(name, []).append((path.name, text[start:end]))
    return bodies


def _settings_form_text() -> str:
    """SettingsScreen's own struct, from its declaration to the next top-level struct."""
    text = _code(SETTINGS.read_text(encoding="utf-8"))
    start = text.index("struct SettingsScreen")
    nxt = STRUCT.search(text, start + 1)
    return text[start: nxt.start() if nxt else len(text)]


def watching_views(form_text: str, bodies: dict) -> list:
    found = []
    for name in sorted(set(BUILT.findall(form_text))):
        for file_name, body in bodies.get(name, []):
            # Only the type's stored properties matter: stop at its body.
            head = body.split("var body", 1)[0]
            if WATCHES_MODEL.search(head):
                found.append(f"{name} ({file_name})")
    return found


class SettingsFormObservationTests(unittest.TestCase):
    def test_no_view_in_settings_watches_the_whole_model(self):
        found = watching_views(_settings_form_text(), _view_bodies())
        self.assertEqual(found, [], "These views in Settings' Form watch Gate1AppModel and redraw on every playback "
                         "tick; pass the model as a plain `let` and watch only the object they show: " + ", ".join(found))

    def test_the_scan_catches_the_shape_build_39_had(self):
        form = "Form { MarginOutputSettingsSection(info: $info) }"
        bodies = {"MarginOutputSettingsSection": [("PKMSettingsViews.swift", (
            "struct MarginOutputSettingsSection: View {\n"
            "    @EnvironmentObject private var model: Gate1AppModel\n"
            "    var body: some View { Text(\"\") }\n}\n"))]}
        self.assertEqual(watching_views(form, bodies), ["MarginOutputSettingsSection (PKMSettingsViews.swift)"])

    def test_a_view_that_watches_one_object_of_the_model_passes(self):
        form = "Form { QuickFolderSettingsRows(model: model) }"
        bodies = {"QuickFolderSettingsRows": [("QuickFolderSettingsScreen.swift", (
            "struct QuickFolderSettingsRows: View {\n    let model: Gate1AppModel\n"
            "    @ObservedObject private var quickAccess: QuickAccessFolderState\n"
            "    var body: some View { Text(\"\") }\n}\n"))]}
        self.assertEqual(watching_views(form, bodies), [])


if __name__ == "__main__":
    unittest.main()
