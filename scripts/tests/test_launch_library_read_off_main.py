"""A cold launch reads the Library off the main thread (#3752).

Build 39 was killed by iOS's launch watchdog (0x8BADF00D, 2026-12-07) while the root view's `onAppear` ran
`bootstrapLibraryIfNeeded()`, which read the Library and the restored podcast's offline ledger on the main thread.
The launch now calls `bootstrapLibraryAtLaunch`, which makes both reads on a background thread.

What this guard checks (a scan of source text, no compiler):
1. The root view starts the launch with `bootstrapLibraryAtLaunch`, never the main-thread `bootstrapLibraryIfNeeded()`.
2. `bootstrapLibraryAtLaunch` reads the Library and the ledger in detached tasks, not on the main actor.
3. The main-thread start of the bootstrap makes no full Library read (`loadLibraryRows` / `LibraryReadSnapshot.read`).
4. The first-run opening waits for the launch's read before it settles.
6. Every Shortcut and App Intent reaches the model through `ListeningEditionShortcutBridge.settledModel()`, which waits
   for the launch's read: Record a Margin chose a quick session over the restored item when it ran during the read.
7. The engine, which turns on the Lock Screen and Live Activity command queue, is installed only after the read, in
   `finishLibraryBootstrap`, so a command queued by a card tap that launched the app finds the restored session.
5. The answers and book-club checks, which start as the app turns active, wait for the launch's read instead of taking
   it over (taking it over would make the read on the main thread after all).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"


def _code(path: Path) -> str:
    return re.sub(r"//[^\n]*", "", path.read_text())


def _body(text: str, start_pattern: str) -> str:
    match = re.search(start_pattern, text)
    assert match, f"{start_pattern} not found: the guard needs updating with the rename"
    line_start = text.rfind("\n", 0, match.start()) + 1
    indent = re.match(r"[ ]*", text[line_start:]).group(0)
    end = text.index("\n" + indent + "}", match.start())
    return text[match.start():end]


class LaunchLibraryReadOffMainTests(unittest.TestCase):
    def test_the_root_view_starts_the_launch_off_the_main_thread(self):
        appear = _body(_code(APP / "Gate1RootView.swift"), r"\.onAppear \{\n\s*LaunchRecorder\.shared\?\.markRootAppeared")
        self.assertIn("bootstrapLibraryAtLaunch", appear)
        self.assertNotIn("bootstrapLibraryIfNeeded()", appear)

    def test_the_launch_reads_the_library_and_the_ledger_in_detached_tasks(self):
        launch = _body(_code(APP / "Gate1AppModel+LaunchLibraryRead.swift"), r"func bootstrapLibraryAtLaunch\(")
        self.assertRegex(launch, r"Task\.detached\(priority: \.userInitiated\) \{\s*Swift\.Result \{ try LibraryReadSnapshot\.read\(")
        self.assertRegex(launch, r"Task\.detached\(priority: \.userInitiated\) \{ prefetch\.read\(\) \}")

    def test_the_main_thread_start_makes_no_full_library_read(self):
        start = _body(_code(APP / "Gate1AppModel+LibrarySeeding.swift"), r"func startLibraryBootstrap\(\)")
        self.assertNotIn("loadLibraryRows", start)
        self.assertNotIn("LibraryReadSnapshot.read", start)

    def test_the_first_run_opening_waits_for_the_launch_read(self):
        text = _code(APP / "CatalogDrawer.swift")
        modifier = _body(text, r"private struct FirstLaunchWelcomeOrderModifier")
        self.assertRegex(modifier, r"await model\.launchLibraryRead\.settled\(\)\s*drawer\.settleFirstRun")

    def test_the_answers_and_club_checks_wait_for_the_launch_read(self):
        for name in ("ReplyBoxCoordinator.swift", "ClubCoordinator.swift"):
            text = _code(APP / name)
            open_store = _body(text, r"private func openStore\(\) async throws")
            self.assertIn("await model?.launchLibraryRead.settled()", open_store, name)
            self.assertNotRegex(text, r"try\?? openStore\(\)", f"{name}: every openStore() call awaits it")

    def test_intents_reach_the_model_only_once_the_launch_read_is_in(self):
        direct = []
        for path in sorted(APP.glob("*.swift")):
            for number, line in enumerate(_code(path).splitlines(), 1):
                if "ListeningEditionShortcutBridge.model" in line and "ListeningEditionShortcutBridge.model = model" not in line:
                    direct.append(f"{path.name}:{number}")
        self.assertEqual(direct, [], "use `await ListeningEditionShortcutBridge.settledModel()`")
        bridge = _body(_code(APP / "AddArticleShortcutIntent.swift"), r"static func settledModel\(\)")
        self.assertIn("await model?.launchLibraryRead.settled()", bridge)

    def test_the_engine_is_installed_after_the_launch_read(self):
        text = _code(APP / "Gate1AppModel+LibrarySeeding.swift")
        self.assertNotIn("installEngine", _body(text, r"func startLibraryBootstrap\(\)"))
        finish = _body(text, r"func finishLibraryBootstrap\(")
        self.assertLess(finish.index("installEngine"), finish.index("LibraryRowBuilder.rows"))

    def test_compact_commands_wait_for_the_launch_read(self):
        text = _code(APP / "Gate1AppModel+EngineInstall.swift")
        configure = _body(text, r"private func configureGate2CompactControls\(")
        self.assertRegex(configure, r"afterLaunchLibraryRead \{ model in\s*model\.dispatchGate2CompactCommand\(")
        self.assertRegex(configure, r"afterLaunchLibraryRead \{ _ = \$0\.handleGate2CompactApplicationCommand\(")

    def test_the_early_pill_reads_off_the_main_thread_and_acts_only_once_the_read_is_in(self):
        """#6181: the pill shows before the Library from a small read, which must not move back to the main thread,
        and a tap on it must wait for the Library rather than act on an empty model (the #3752 trap)."""
        text = _code(APP / "Gate1AppModel+LaunchLibraryRead.swift")
        launch = _body(text, r"func bootstrapLibraryAtLaunch\(")
        self.assertRegex(launch, r"Task\.detached\(priority: \.userInitiated\) \{ try\? LaunchResumePreview\.read\(store: store\) \}")
        self.assertLess(launch.index("LaunchResumePreview.read"), launch.index("LibraryReadSnapshot.read"))
        settle = _body(text, r"private func actOnLaunchResumeTapWhenSettled\(\)")
        self.assertRegex(settle, r"await self\?\.launchLibraryRead\.settled\(\)[\s\S]*?actOnLaunchResumeTap\(\)")
        act = _body(text, r"private func actOnLaunchResumeTap\(\)")
        self.assertIn("tapStillApplies(", act)
        # A restored unfinished written Margin (or a recording) sits over the tabs with screen still .home: the tap
        # must be dropped before it can play or open Now Playing underneath it.
        self.assertRegex(act, r"guard !recordingNavigationIsLocked else \{[^}]*return\s*\}")
        self.assertLess(act.index("recordingNavigationIsLocked"), act.index("playPauseTapped()"))
        self.assertLess(act.index("recordingNavigationIsLocked"), act.index("openPlayback()"))


if __name__ == "__main__":
    unittest.main()
