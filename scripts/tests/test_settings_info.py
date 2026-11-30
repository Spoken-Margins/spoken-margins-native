"""Settings explanations sit behind an ⓘ, and the words stay the same (#5339).

Each of the ten explained rows wraps its control in `SettingsExplained(topic: .<id>, …)` once, and its paragraph is
passed as that row's `explanation:`, never left as a loose caption under the control. The opened-receipts paragraph
stays in view: flipping that switch changes what the server records at once. The explanation and the short privacy
lines are drawn at `.footnote` (#3337 pinned the Share Diagnostics and Listening Signals sentences there before they
moved into `SettingsInfo.swift`).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
FILES = ("SettingsScreen.swift", "PKMSettingsViews.swift")
TOPIC_ENUM = ROOT / "Packages" / "SessionKit" / "Sources" / "SessionKit" / "SettingsInfoTopic.swift"

TOPICS = (
    "shareDiagnostics", "shareBeta", "appVoice", "mixWithOtherAudio", "footnotes", "headphoneDoublePress",
    "marginEndPhrase", "episodeMapPreparation", "notesFolder", "listeningSignals",
)
# Fragments with no escapes or interpolation, one from each moved paragraph (case-insensitive).
EXPLAINED = (
    "It stays on this device unless you share it",
    "A short message with the link spokenmargins.com/join",
    "Adds a per-session option to the listening screen",
    "Voice synthesized on-device",
    "Add a Margin starts one",
    "heard on this iPhone only. Silence never ends",
    "Chapters and scenes for podcasts are prepared",
    "While Charging uses durable jobs",
    "Add more than one to send different Margins",
    "A private log of listening time",
)
STAYS_IN_VIEW = "When a friend opens Margins you sent by link"


def _source() -> str:
    return "\n".join(re.sub(r"(?<!:)//[^\n]*", "", (APP / name).read_text()) for name in FILES)


def _explained_args(source: str) -> list:
    """The text of each `explanation:` argument, from the label to the end of its line."""
    return [m.group(1) for m in re.finditer(r"\bexplanation:\s*([^\n]*)", source)]


def explanation_problems(source: str) -> list:
    problems = []
    for topic in TOPICS:
        count = len(re.findall(rf"\btopic:\s*\.{topic}\b", source))
        if count != 1:
            problems.append(f"topic .{topic} wrapped {count} times, expected once")
    args = [a.lower() for a in _explained_args(source)]
    lowered = source.lower()
    for fragment in EXPLAINED:
        f = fragment.lower()
        total = lowered.count(f)
        inside = sum(a.count(f) for a in args)
        if total == 0:
            problems.append(f'"{fragment}" is gone: the words move behind ⓘ unchanged')
        elif total != inside:
            problems.append(f'"{fragment}" is still shown outside an explanation:')
    if STAYS_IN_VIEW not in source:
        problems.append("the opened-receipts paragraph is gone")
    elif any(STAYS_IN_VIEW in a for a in _explained_args(source)):
        problems.append("the opened-receipts paragraph moved behind ⓘ; it stays in view")
    return problems


class SettingsInfoTests(unittest.TestCase):
    def test_each_explained_row_hides_its_paragraph_behind_info(self):
        self.assertEqual(explanation_problems(_source()), [])

    def test_the_topic_list_matches_the_enum(self):
        enum = TOPIC_ENUM.read_text()
        cases = re.findall(r"^\s*case (\w+)$", enum, re.M)
        self.assertEqual(sorted(cases), sorted(TOPICS))

    def test_explanation_and_privacy_lines_are_footnote(self):
        view = (APP / "SettingsInfo.swift").read_text()
        for name in ("Text(explanation)", "Text(privacyLine)"):
            chain = view[view.index(name):].split("\n", 4)[1]
            self.assertIn(".font(.footnote)", chain, f"{name} must stay .footnote or larger (#3337)")

    def test_the_info_button_is_its_own_target(self):
        view = (APP / "SettingsInfo.swift").read_text()
        button = view[view.index("struct SettingsInfoButton"):view.index("struct SettingsExplained")]
        self.assertIn(".buttonStyle(.borderless)", button)
        self.assertIn("info.circle.fill", button)  # shape, not colour, says shown (red-green colourblind listener)

    def test_the_scan_sees_a_caption_left_outside(self):
        source = _source()
        loose = source + '\nText("Voice synthesized on-device. Again.")\n'
        self.assertTrue(any("Voice synthesized" in p for p in explanation_problems(loose)))
        doubled = source + "\nSettingsExplained(topic: .footnotes, info: $info, explanation: x) {}\n"
        self.assertTrue(any(".footnotes" in p for p in explanation_problems(doubled)))


if __name__ == "__main__":
    unittest.main()
