"""The built-app Siri phrase check (#4814) passes a good bundle and names each way a bundle can lose the phrases."""
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import app_shortcuts_bundle as asb  # noqa: E402

EXPECTED = asb.source_shortcuts(asb.PROVIDER.read_text())


def make_app(root, *, display="Spoken Margins", shortcuts=None, nlu=True, metadata=True, discoverable=True, tools=()):
    """A bundle shaped like the d4f4b35 phone build's (read 2026-12-15): Info.plist plus Metadata.appintents."""
    app = Path(root) / "SpokenMarginsApp.app"
    app.mkdir()
    with (app / "Info.plist").open("wb") as out:
        plistlib.dump({"CFBundleDisplayName": display, "CFBundleName": "SpokenMarginsApp"}, out)
    if not metadata:
        return app
    meta = app / "Metadata.appintents"
    (meta / "nlu").mkdir(parents=True)
    if nlu:
        (meta / "nlu" / "nlu.lzfse").write_bytes(b"x")
    shortcuts = EXPECTED if shortcuts is None else shortcuts
    data = {
        "autoShortcuts": [
            {"actionIdentifier": intent, "phraseTemplates": [{"alternatives": [], "key": p} for p in phrases]}
            for intent, phrases in shortcuts.items()
        ],
        "actions": {
            intent: {"isDiscoverable": discoverable, "visibilityMetadata": {"assistantOnly": False,
                                                                           "isDiscoverable": discoverable},
                     "systemProtocols": [asb.TOOL_PROTOCOL] if intent in tools else []}
            for intent in shortcuts
        },
    }
    (meta / "extract.actionsdata").write_text(json.dumps(data))
    return app


class SourceTests(unittest.TestCase):
    def test_reads_both_shortcuts_with_the_bundle_token(self):
        self.assertIn("Add a Margin in ${applicationName}", EXPECTED["AddMarginToSpokenMarginsIntent"])
        self.assertIn("Record a Margin in ${applicationName}", EXPECTED["RecordMarginShortcutIntent"])
        for phrases in EXPECTED.values():
            for phrase in phrases:
                self.assertNotIn(asb.SOURCE_TOKEN, phrase)
                self.assertEqual(phrase.count(asb.BUNDLE_TOKEN), 1, phrase)

    def test_an_unreadable_shortcut_is_an_error_not_a_pass(self):
        with self.assertRaises(ValueError):
            asb.source_shortcuts('AppShortcut(intent: X(), phrases: ["a"], shortTitle: "t")\nAppShortcut(intent: Y())')


class ToolTests(unittest.TestCase):
    """#6858: the owner's builds carry both Margin actions as Siri tools."""

    def check(self, **kwargs):
        with tempfile.TemporaryDirectory() as root:
            return asb.tool_problems(make_app(root, **kwargs))

    def test_both_actions_marked_passes(self):
        self.assertEqual(self.check(tools=asb.TOOL_INTENTS), [])

    def test_a_build_without_the_setting_fails_for_each_action(self):
        lines = self.check()
        self.assertEqual(len(lines), 2)
        for intent, line in zip(asb.TOOL_INTENTS, lines):
            self.assertIn(intent, line)

    def test_either_action_alone_unmarked_fails(self):
        for marked, missing in (asb.TOOL_INTENTS, asb.TOOL_INTENTS[::-1]):
            lines = self.check(tools=(marked,))
            self.assertEqual(len(lines), 1)
            self.assertIn(missing, lines[0])

    def test_no_metadata_fails(self):
        self.assertTrue(self.check(metadata=False))

    def test_the_switch_covers_every_checked_action(self):
        source = (ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp/SiriToolTest.swift").read_text()
        for intent in asb.TOOL_INTENTS:
            self.assertIn(f"extension {intent}: ToolIntent", source)


class BundleTests(unittest.TestCase):
    def check(self, **kwargs):
        with tempfile.TemporaryDirectory() as root:
            return asb.problems(make_app(root, **kwargs), EXPECTED)

    def test_a_bundle_with_every_phrase_passes(self):
        self.assertEqual(self.check(), [])

    def test_a_missing_phrase_fails(self):
        add = "AddMarginToSpokenMarginsIntent"
        shortcuts = {**EXPECTED, add: [p for p in EXPECTED[add] if p != "Add a Margin in ${applicationName}"]}
        lines = self.check(shortcuts=shortcuts)
        self.assertEqual(len(lines), 1)
        self.assertIn("Add a Margin in ${applicationName}", lines[0])

    def test_a_missing_shortcut_fails(self):
        lines = self.check(shortcuts={"RecordMarginShortcutIntent": EXPECTED["RecordMarginShortcutIntent"]})
        self.assertEqual(lines, ["AddMarginToSpokenMarginsIntent is not an App Shortcut in the built app"])

    def test_no_metadata_fails(self):
        self.assertIn("extract.actionsdata", self.check(metadata=False)[0])

    def test_no_siri_training_fails(self):
        self.assertIn("nlu", self.check(nlu=False)[0])

    def test_another_display_name_fails(self):
        self.assertIn("CFBundleDisplayName", self.check(display="SpokenMarginsApp")[0])

    def test_an_undiscoverable_intent_fails(self):
        self.assertTrue(any("not discoverable" in line for line in self.check(discoverable=False)))

    def test_intent_text_saying_siri_fails(self):
        # Build 39.1 was refused for this description (ITMS-90626, #6701); the path mirrors the 3f77a30c phone build's.
        with tempfile.TemporaryDirectory() as root:
            app = make_app(root)
            path = app / "Metadata.appintents" / "extract.actionsdata"
            data = json.loads(path.read_text())
            data["actions"]["IsSpokenMarginsPlayingIntent"] = {"descriptionMetadata": {"descriptionText": {
                "key": "Run by voice, Siri may pause playback first."}}}
            path.write_text(json.dumps(data))
            lines = asb.problems(app, EXPECTED)
        self.assertEqual(len(lines), 1)
        self.assertIn("IsSpokenMarginsPlayingIntent/descriptionMetadata/descriptionText/key", lines[0])
        self.assertIn("ITMS-90626", lines[0])

    def test_an_extension_saying_siri_fails_and_keys_are_not_text(self):
        with tempfile.TemporaryDirectory() as root:
            app = make_app(root)
            meta = app / "PlugIns" / "Widget.appex" / "Metadata.appintents"
            meta.mkdir(parents=True)
            (meta / "extract.actionsdata").write_text(json.dumps({"SiriKey": [{"title": "Ask SIRI"}]}))
            lines = asb.problems(app, EXPECTED)
        self.assertEqual(len(lines), 1)
        self.assertIn("PlugIns/Widget.appex", lines[0])
        self.assertIn("/SiriKey/0/title", lines[0])

    def test_the_cli_exits_nonzero_on_a_bad_bundle(self):
        with tempfile.TemporaryDirectory() as root:
            app = make_app(root, nlu=False)
            self.assertEqual(asb.main([str(app)]), 1)
        with tempfile.TemporaryDirectory() as root:
            self.assertEqual(asb.main([str(make_app(root))]), 0)


if __name__ == "__main__":
    unittest.main()
