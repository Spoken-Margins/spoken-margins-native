"""The Siri phrases for Add Margin stay registrable and match what Help teaches (#4814).

An `AppShortcut` keeps its phrases opaque at run time, so an app test can only count shortcuts. This scan reads the
source instead and guards the things that make Siri answer "there's not an app for that" or send the phrase elsewhere:

- exactly one `AppShortcutsProvider` in the app (iOS registers one per app; a second one drops the registration);
- two shortcuts in it: Add Margin (hands-free, dictated text) and Record a Margin (opens the app and records, #4923),
  whose phrases never overlap, so "Add a Margin" stays the text route (owner's calls of 2026-11-09 and 2026-11-22);
- the provider is compiled into every build (nothing defines `SPOKEN_MARGINS_LEGACY`, which compiles it out);
- every phrase holds the application-name token once, so Siri can route it to this app;
- the "Add a Margin to/with <app>" forms are registered, because listeners say them (#4814), but Help never teaches
  them: Siri gave "to" to Reminders on 2026-11-09 even while it was registered (#3893), and "with" is untried;
- no other "<verb> a Margin to/with/for/on <app>" shape is registered (those have not been tried either);
- no phrase is listed twice;
- the phrases Help teaches are registered, and the name Siri hears is the app's display name.

It cannot say whether Siri has indexed the app on a phone. That part is checked on the phone (#4814).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
PROVIDER = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "SpokenMarginsAppShortcuts.swift"
# Help's Siri lines moved to the "Without the screen" page, reached from Help › Margins (#5877).
HELP = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp" / "MarginsAwayHelp.swift"
TOKEN = r"\(.applicationName)"
# The "<verb> a Margin to/with/for/on <app>" shape is the one Siri gave to Reminders (#3893). The "Add a Margin to/with
# <app>" forms are registered anyway (#4814); every other verb, and "for"/"on", stay out until a phone check clears them.
HANDED_ELSEWHERE = re.compile(r"\b(?:a )?margin (to|with|for|on)\b", re.I)
REGISTERED_DESPITE_CLASH_RISK = {"add a margin to {app}", "add a margin with {app}"}
UNPROVEN_ON_PHONE = re.compile(r"\bmargin (to|with)\b", re.I)


def _shortcuts() -> dict[str, list[str]]:
    """The phrases of each AppShortcut, by the name of its intent type."""
    text = re.sub(r"//[^\n]*", "", PROVIDER.read_text())
    found: dict[str, list[str]] = {}
    for match in re.finditer(r"AppShortcut\(\s*intent:\s*(\w+)\(\)\s*,\s*phrases:\s*\[(.*?)\]\s*,\s*shortTitle", text, re.S):
        phrases = re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(2))
        assert phrases, f"the phrases list of {match.group(1)} has no string literals"
        found[match.group(1)] = phrases
    assert text.count("AppShortcut(") == len(found), "an AppShortcut the scan cannot read: its phrases need checking too"
    assert found, "no phrases: [...] list in SpokenMarginsAppShortcuts.swift"
    return found


def _phrases() -> list[str]:
    return [phrase for phrases in _shortcuts().values() for phrase in phrases]


def _fold(phrase: str) -> str:
    return " ".join(phrase.replace(TOKEN, "{app}").lower().split())


ADD = "AddMarginToSpokenMarginsIntent"
RECORD = "RecordMarginShortcutIntent"
INTENTS = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"


def _swift_sources():
    return [p for p in APP.rglob("*.swift") if not any(part.endswith("Tests") for part in p.parts)]


class SiriPhraseTests(unittest.TestCase):
    def test_there_is_exactly_one_app_shortcuts_provider(self):
        providers = [p for p in _swift_sources()
                     if re.search(r"^\s*(?:public\s+)?struct\s+\w+\s*:\s*AppShortcutsProvider\b", p.read_text(), re.M)]
        self.assertEqual(providers, [PROVIDER], "iOS registers one AppShortcutsProvider per app")

    def test_no_build_compiles_the_provider_out(self):
        defined = []
        for path in [ROOT / "project.yml", *(ROOT / "Config").glob("*.xcconfig")]:
            code = re.sub(r"(?m)(//|#).*$", "", path.read_text())
            if "SPOKEN_MARGINS_LEGACY" in code:
                defined.append(path.name)
        self.assertEqual(defined, [], "a build that defines SPOKEN_MARGINS_LEGACY drops the Siri phrases")

    def test_every_phrase_names_the_app_exactly_once(self):
        for phrase in _phrases():
            self.assertEqual(phrase.count(TOKEN), 1, f"{phrase!r} must hold the application-name token once")

    def test_only_the_add_to_and_with_forms_have_the_shape_siri_gave_to_reminders(self):
        for phrase in _phrases():
            folded = " ".join(phrase.replace(TOKEN, "{app}").lower().split())
            if HANDED_ELSEWHERE.search(folded):
                self.assertIn(folded, REGISTERED_DESPITE_CLASH_RISK, phrase)

    def test_the_to_and_with_forms_are_registered(self):
        """Cole says "add a margin to spoken margins" (#4814); build 37 did not register it."""
        folded = {_fold(p) for p in _shortcuts()[ADD]}
        self.assertTrue(REGISTERED_DESPITE_CLASH_RISK <= folded, REGISTERED_DESPITE_CLASH_RISK - folded)

    def test_the_phrases_that_worked_on_the_phone_stay_registered(self):
        """"in" worked on the owner's phone (#3880); a change must not drop it or the name-first fallback."""
        folded = {_fold(p) for p in _shortcuts()[ADD]}
        self.assertIn("add a margin in {app}", folded)
        self.assertIn("{app} add a margin", folded)

    def test_the_phrases_the_owner_says_are_registered(self):
        """2026-12-22: "add a spoken margins" and "add spoken margins"."""
        folded = {_fold(p) for p in _shortcuts()[ADD]}
        self.assertTrue({"add a {app}", "add {app}"} <= folded)

    def test_every_shortcut_with_a_phrase_is_a_tool_in_the_siri_test(self):
        """iOS drops every App Shortcut phrase from Siri once the app has one tool, so a shortcut left out of the test
        would lose its voice route (#4814)."""
        tools = set(re.findall(r"extension (\w+): ToolIntent", (INTENTS / "SiriToolTest.swift").read_text()))
        self.assertEqual(tools, set(_shortcuts()))

    def test_no_phrase_is_listed_twice(self):
        folded = [" ".join(p.lower().split()) for p in _phrases()]
        self.assertEqual(len(folded), len(set(folded)))

    def test_record_a_margin_is_a_second_shortcut_whose_phrases_never_fit_add_a_margin(self):
        """"Add a Margin" by voice stays the dictated-text route for driving; "Record a Margin" opens the app (#4923).
        A phrase in both, or a Record phrase that says "add", would let Siri pick the wrong one."""
        shortcuts = _shortcuts()
        self.assertEqual(set(shortcuts), {ADD, RECORD})
        add = {_fold(p) for p in shortcuts[ADD]}
        record = [_fold(p) for p in shortcuts[RECORD]]
        self.assertEqual(add & set(record), set())
        for phrase in record:
            self.assertNotRegex(phrase, r"\b(add|write|make)\b", phrase)
            self.assertIn("record", phrase)

    def test_record_a_margin_opens_the_app_asks_nothing_and_is_listed_in_shortcuts(self):
        code = re.sub(r"//[^\n]*", "", (INTENTS / "RecordMarginShortcutIntent.swift").read_text())
        intent = code[code.index("struct RecordMarginShortcutIntent"):]
        self.assertIn("static let openAppWhenRun = true", intent)
        self.assertNotIn("@Parameter", intent, "a parameter would make Siri or Shortcuts ask before the app opens")
        self.assertNotIn("isDiscoverable", intent, "hidden from Shortcuts is what the Live Activity's intent does")
        self.assertNotIn("requestValue", code)

    def test_add_margin_still_asks_for_the_text_only(self):
        """Voice and pictures come as separate or optional parameters (#4924, #4925); text stays the one required one."""
        code = re.sub(r"//[^\n]*", "", (INTENTS / "AddMarginShortcutIntent.swift").read_text())
        intent = code[code.index("struct AddMarginToSpokenMarginsIntent"):]
        params = re.findall(r"@Parameter\((?:[^()]|\([^()]*\))*\)\s*var\s+(\w+)\s*:\s*([\w<>?]+)", intent)
        required = [name for name, kind in params if not kind.endswith("?")]
        self.assertEqual(required, ["text"])

    def test_the_phrases_help_teaches_are_registered(self):
        line = next((l for l in HELP.read_text().splitlines() if "static let siriPhrases" in l), None)
        self.assertIsNotNone(line, "The Without the screen page must keep the siriPhrases it teaches")
        taught = re.findall(r'"(.*?)"', line.split("=", 1)[1])
        self.assertGreaterEqual(len(taught), 2, "Help lists more than one phrase that works")
        registered = {p.replace(TOKEN, "Spoken Margins").lower() for p in _phrases()}
        for phrase in taught:
            self.assertIn(phrase.lower(), registered, f"Help teaches {phrase!r}, which no AppShortcut phrase says")
            self.assertIsNone(UNPROVEN_ON_PHONE.search(phrase),
                              f"Help teaches {phrase!r}, a to/with form no phone check has cleared (#3893, #4814)")

    def test_help_drops_the_phrases_where_the_build_carries_siri_tools(self):
        # #6858: with a Siri tool in the app, iOS 27.3 takes none of the phrases, so that page must not teach them.
        text = HELP.read_text()
        gate = text[text.index("static var siriTakesPhrases"):]
        gate = gate[:gate.index("\n    }")]
        self.assertRegex(gate, r"#if SM_SIRI_TOOLS\s+if #available\(iOS 27\.3, \*\) \{ return false \}\s+#endif")
        self.assertIn("($0 != .siri || siriTakesPhrases)", text)

    def test_help_says_siri_stays_open_after_the_margin_is_added(self):
        """The owner's phone showed Siri stays open after "Margin added" and nothing playing comes back by itself
        (#3894). Help must say so, and must not promise that Siri leaves or that listening comes back on its own: nobody
        has measured what happens after Siri closes."""
        line = next((l for l in HELP.read_text().splitlines() if "After Siri says the Margin was added" in l), None)
        self.assertIsNotNone(line, "Help must say what to expect after Siri adds a Margin (#3894)")
        self.assertIn("until you dismiss it", line)
        self.assertNotRegex(line, r"(?i)closes (on its own|by itself)|leaves (on its own|by itself)|wait a moment|comes? back|resumes?")

    def test_the_intent_asks_siri_nothing_after_the_text(self):
        """Siri asks only for a missing parameter or a confirmation; a second question would keep it listening (#3894)."""
        code = re.sub(r"//[^\n]*", "", (APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
                                       / "AddMarginShortcutIntent.swift").read_text())
        self.assertNotIn("requestConfirmation", code)
        self.assertNotIn("requestDisambiguation", code)
        self.assertEqual(code.count("requestValueDialog"), 1, "only the text is asked for")

    def test_the_name_siri_hears_is_the_display_name_help_uses(self):
        text = (ROOT / "project.yml").read_text()
        self.assertIn("INFOPLIST_KEY_CFBundleDisplayName: Spoken Margins\n", text)
        plist = (APP / "SpokenMarginsApp" / "Info.plist").read_text()
        self.assertRegex(plist, r"<key>CFBundleDisplayName</key>\s*<string>Spoken Margins</string>")


if __name__ == "__main__":
    unittest.main()
