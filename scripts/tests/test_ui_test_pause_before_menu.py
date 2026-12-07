"""A UI test that starts the seeded article pauses it before opening a menu (#5884).

The seeded article is short. Left playing, it ran out while the Margins Export menu was open at d7c160a: the mini
player went, and the tap on "One file per session" opened nothing, in both of xcodebuild's tries. The app is never
idle while it plays, so each step's idle wait runs about 9 s, which is how the article reached its end mid-menu.

Swift can't run here, so this reads the sources: in each test function, a tap on a `…Menu.button` that comes after
a seeded start (a Library row's Start button, or the helper that taps one) must have a pause helper call between
the two.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
UI_TESTS = ROOT / "App" / "SpokenMarginsAppUITests"
# A Library row's Start button, or the helper that taps one.
START = re.compile(r'"queue\.start\.[\w-]+"|\bstartSeededLibraryItem\(\)')
MENU = re.compile(r'"[\w.]*Menu\.button"')
PAUSE = re.compile(r"\bpausePlayback\w*\(\)")
TEST_FUNC = re.compile(r"^\s*func (test\w+)\(")


def menus_opened_while_playing(text: str) -> list[str]:
    """Names of test functions that tap a menu after the seeded start with no pause in between."""
    bad = []
    name, playing = None, False
    for raw in text.splitlines():
        line = raw.split("//", 1)[0]
        match = TEST_FUNC.match(line)
        if match:
            name, playing = match.group(1), False
            continue
        if name is None:
            continue
        if START.search(line):
            playing = True
        elif PAUSE.search(line):
            playing = False
        elif playing and MENU.search(line):
            bad.append(name)
            playing = False
    return bad


class PauseBeforeMenuTests(unittest.TestCase):
    def test_scan_flags_a_menu_opened_while_the_article_plays(self):
        unpaused = (
            "func testA() throws {\n"
            '    app.buttons["queue.start.item-pill"].tap()\n'
            '    app.buttons["playback.home.button"].tap()\n'
            '    let exportMenu = app.buttons["margins.exportMenu.button"]\n'
            "}\n"
        )
        self.assertEqual(menus_opened_while_playing(unpaused), ["testA"])
        paused = unpaused.replace("    app.buttons[\"playback.home", "    pausePlaybackIfNeeded()\n    app.buttons[\"playback.home")
        self.assertEqual(menus_opened_while_playing(paused), [])
        # A pause named only in a comment doesn't count.
        commented = unpaused.replace("    app.buttons[\"playback.home", "    // pausePlaybackIfNeeded()\n    app.buttons[\"playback.home")
        self.assertEqual(menus_opened_while_playing(commented), ["testA"])
        # Another row's Start button, or the helper that taps one, starts it too.
        other_row = unpaused.replace("item-pill", "item-ui-text-regression")
        self.assertEqual(menus_opened_while_playing(other_row), ["testA"])
        helper = unpaused.replace('app.buttons["queue.start.item-pill"].tap()', "startSeededLibraryItem()")
        self.assertEqual(menus_opened_while_playing(helper), ["testA"])
        # A menu in a test that never starts the article, or a start in another test, is fine.
        no_start = 'func testB() throws {\n    scrollToElement("margins.exportMenu.button").tap()\n}\n'
        self.assertEqual(menus_opened_while_playing(unpaused.split("let exportMenu")[0] + "}\n" + no_start), [])

    def test_ui_tests_pause_the_seeded_article_before_a_menu(self):
        bad = []
        for path in sorted(UI_TESTS.rglob("*.swift")):
            for name in menus_opened_while_playing(path.read_text(encoding="utf-8")):
                bad.append(f"{path.relative_to(ROOT)}: {name}")
        self.assertEqual(bad, [], "opens a menu while the seeded article plays; call pausePlaybackIfNeeded() first")


if __name__ == "__main__":
    unittest.main()
