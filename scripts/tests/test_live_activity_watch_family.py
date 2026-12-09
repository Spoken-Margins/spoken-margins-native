"""Every Live Activity offers the Watch's small size, and a tap on any of them opens the Watch app (#6063).

The live session's card had no `.supplementalActivityFamilies([.small])`, while the playback card had it since
#3249. On the owner's Watch (2026-12-09) a tap on the live session's card said to open the iPhone instead of opening
the Watch app on its Record button. This scan fails when a widget declares an `ActivityConfiguration` without the
small family, or when the Watch app's launch key stops covering an activity type.
"""
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WIDGET_SOURCES = ROOT / "App" / "SpokenMarginsGate2Widget" / "Sources"
WATCH_PLIST = ROOT / "App" / "SpokenMarginsWatchApp" / "Info.plist"
CONFIGURATION = re.compile(r"ActivityConfiguration\(for:\s*(\w+)\.self\)")
SMALL_FAMILY = re.compile(r"\.supplementalActivityFamilies\(\[[^\]]*\.small[^\]]*\]\)")


def configurations_without_small(text: str) -> list[str]:
    """The attribute types whose `ActivityConfiguration` has no small family before the next one or the file's end."""
    code = re.sub(r"//[^\n]*", "", text)
    matches = list(CONFIGURATION.finditer(code))
    missing = []
    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(code)
        if not SMALL_FAMILY.search(code, match.end(), end):
            missing.append(match.group(1))
    return missing


class LiveActivityWatchFamilyTests(unittest.TestCase):
    def test_scan_flags_a_configuration_without_the_small_family(self):
        bad = """
        ActivityConfiguration(for: PlaybackAttributes.self) { _ in Card() } dynamicIsland: { _ in Island() }
        .supplementalActivityFamilies([.small])
        ActivityConfiguration(for: SessionAttributes.self) { _ in Card() } dynamicIsland: { _ in Island() }
        // .supplementalActivityFamilies([.small])
        """
        self.assertEqual(configurations_without_small(bad), ["SessionAttributes"])
        good = bad.replace("// .supplementalActivityFamilies", ".supplementalActivityFamilies")
        self.assertEqual(configurations_without_small(good), [])

    def test_every_live_activity_offers_the_watch_size(self):
        found = {}
        for path in sorted(WIDGET_SOURCES.glob("*.swift")):
            text = path.read_text(encoding="utf-8")
            for name in CONFIGURATION.findall(text):
                found[name] = path.name
            for name in configurations_without_small(text):
                self.fail(f"{path.name}: {name}'s ActivityConfiguration has no .supplementalActivityFamilies([.small])")
        self.assertIn("LiveSessionActivityAttributes", found, "the scan is reading the wrong folder")
        self.assertIn("Gate2LiveActivityAttributes", found, "the scan is reading the wrong folder")

    def test_the_watch_app_launches_for_every_live_activity(self):
        types = plistlib.loads(WATCH_PLIST.read_bytes()).get("WKSupportsLiveActivityLaunchAttributeTypes")
        self.assertIsInstance(types, list, "the Watch app's Info.plist lost WKSupportsLiveActivityLaunchAttributeTypes")
        if types:  # an empty array covers every type; a list must name each one
            names = {name for path in WIDGET_SOURCES.glob("*.swift")
                     for name in CONFIGURATION.findall(path.read_text(encoding="utf-8"))}
            self.assertEqual(names - set(types), set(), "a Live Activity the Watch app doesn't launch for")


if __name__ == "__main__":
    unittest.main()
