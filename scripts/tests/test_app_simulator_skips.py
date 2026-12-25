"""An app test that skips unless it runs on one phone's simulator must also run on main-t3's phone (#7016).

On 2026-12-25 `main-t3` ended `error` on every commit after #6730 merged:
`Unexpected skip: SpokenMarginsAppTests/PlaybackPaneSwitchReachTests/testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage`.
The test was drawn only in the iPhone SE's landscape window and skipped on any other simulator, because a landscape
window drawn on another phone's simulator reports VoiceOver frames off from what it draws. `main-t3` tests on an
iPhone 17 (`lane_sim.DEVICE_TYPE`) and allows no skip in the app plan (`verify-tests.py` reconcile), so it could never
pass, and owner builds waited behind it.

A test like that picks its window with `windowStandingForThisSimulator(<list>)`, or loops over a list and passes over
the windows `standsForThisSimulator` says no to. This scan checks that each such list holds a window main-t3's phone
runs: the iPhone 17's landscape window, or a portrait or iPad window (`standsForThisSimulator` lets those run
anywhere). It also checks that nothing else throws a skip that names the simulator's screen.
"""
import importlib.util
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / 'scripts'
APP_TESTS = ROOT / 'App' / 'SpokenMarginsAppTests'
sys.path.insert(0, str(SCRIPTS))

spec = importlib.util.spec_from_file_location('lane_sim_for_app_simulator_skips', SCRIPTS / 'lane_sim.py')
lane_sim = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lane_sim)

# The landscape window (width, height in points) of each phone main-t3 may test on. A new DEVICE_TYPE needs its row.
LANDSCAPE_WINDOW = {'com.apple.CoreSimulator.SimDeviceType.iPhone-17': (874, 402)}

PICK = re.compile(r'windowStandingForThisSimulator\(\s*(?:Self\.)?(\w+)\s*\)')
LOOP = re.compile(r'\bfor\b[^\n{]*\bin\s+Self\.(\w+)\s*\{')
SIZE = re.compile(r'CGSize\(\s*width:\s*(\d+(?:\.\d+)?)\s*,\s*height:\s*(\d+(?:\.\d+)?)\s*\)')
FUNC = re.compile(r'^\s*(?:@\w+\s+)*(?:(?:private|fileprivate|internal|public|static|class|final|override|nonisolated)'
                  r'\s+)*func\s+(\w+)\s*\(', re.M)
# A skip whose condition or message reads the simulator's screen, the message on the same line or the next few.
SCREEN_SKIP = re.compile(r'XCTSkip(?:If|Unless)?\s*\([^;{}]{0,300}?'
                         r'(?:simulatorScreen|standsForThisSimulator|screen\.bounds|UIScreen)')
CALL = re.compile(r'windowStandingForThisSimulator\(')
HELPER = 'windowStandingForThisSimulator'


def definition(text, name):
    """The text of `static let <name> ... = [ ... ]`, to its closing bracket, or None."""
    match = re.search(rf'static\s+let\s+{name}\b[^=]*=\s*\[', text)
    if not match:
        return None
    depth, index = 1, match.end()
    while index < len(text) and depth:
        depth += {'[': 1, ']': -1}.get(text[index], 0)
        index += 1
    return text[match.start():index]


def runs_on(list_text, text, window, seen=()):
    """Whether a window list holds one that main-t3's phone draws: its landscape window, or any portrait one. A
    `windows[i]` entry is looked up in the file's `windows` list."""
    sizes = [(float(w), float(h)) for w, h in SIZE.findall(list_text)]
    for index in re.findall(r'\bwindows\[(\d+)\]', list_text):
        base = definition(text, 'windows')
        if base and 'windows' not in seen:
            entries = SIZE.findall(base)
            if int(index) < len(entries):
                sizes.append(tuple(float(v) for v in entries[int(index)]))
    # `standsForThisSimulator` lets a portrait or iPad-sized window (500 pt tall or more) run on any simulator.
    return any((w, h) == window or w < h or h >= 500 for w, h in sizes)


def functions(text):
    marks = [(m.start(), m.group(1)) for m in FUNC.finditer(text)]
    for index, (start, name) in enumerate(marks):
        end = marks[index + 1][0] if index + 1 < len(marks) else len(text)
        yield name, text[start:end]


def screen_skippers(texts):
    """Functions, in any of `texts`, that throw a skip on the simulator's screen with no window list to check. Each of
    their callers can only skip where its window isn't drawn, so it is flagged too."""
    return {name for text in texts for name, body in functions(text)
            if name != HELPER and SCREEN_SKIP.search(body) and not PICK.search(body)}


def problems(text, where, window, skippers=None):
    found = []
    skippers = screen_skippers([text]) if skippers is None else skippers
    for name, body in functions(text):
        if name in (HELPER, 'standsForThisSimulator'):
            continue
        for skipper in sorted(skippers - {name}):
            if re.search(rf'\b{skipper}\(', body):
                found.append(f'{where} {name}: calls `{skipper}`, which skips on the simulator\'s screen with no window '
                             f'list this scan can check')
        if len(CALL.findall(body)) > len(PICK.findall(body)):
            found.append(f'{where} {name}: `{HELPER}` is given something other than a named window list')
        lists = set(PICK.findall(body))
        if 'standsForThisSimulator(' in body:
            loops = set(LOOP.findall(body))
            if not loops and not lists:
                found.append(f'{where} {name}: reads `standsForThisSimulator` outside a loop over a named window list')
            lists |= loops
        for list_name in sorted(lists):
            list_text = definition(text, list_name)
            if list_text is None:
                found.append(f'{where} {name}: no `static let {list_name}` list in this file to check')
            elif not runs_on(list_text, text, window):
                found.append(f'{where} {name}: `{list_name}` has no window main-t3\'s phone draws '
                             f'({window[0]:g} by {window[1]:g}, or a portrait or iPad one), so the test can only skip there')
        if SCREEN_SKIP.search(body) and not lists:
            found.append(f'{where} {name}: skips on the simulator\'s screen without a window list this scan can check')
    return found


def all_problems(root=APP_TESTS):
    window = LANDSCAPE_WINDOW[lane_sim.DEVICE_TYPE]
    texts = {path.name: path.read_text(errors='replace') for path in sorted(root.rglob('*.swift'))}
    skippers = screen_skippers(texts.values())
    found = []
    for where, text in texts.items():
        found += problems(text, where, window, skippers)
    return found


class AppSimulatorSkipsTests(unittest.TestCase):
    def test_main_t3s_phone_has_a_known_landscape_window(self):
        self.assertIn(lane_sim.DEVICE_TYPE, LANDSCAPE_WINDOW,
                      'main-t3 tests on a new phone: add its landscape window here and to the app tests\' window lists')

    def test_every_simulator_specific_app_test_also_runs_on_main_t3s_phone(self):
        self.assertEqual(all_problems(), [])

    def test_the_scan_sees_the_tests_it_guards(self):
        text = (APP_TESTS / 'PlaybackPaneSwitchReachTests.swift').read_text()
        self.assertIn('windowStandingForThisSimulator(Self.restingWindows)', text)
        self.assertNotIn('skipUnlessThisSimulator', text)

    def test_a_test_given_only_the_ses_window_fails_the_scan(self):
        swift = '''
    private static let windows: [(name: String, size: CGSize)] = [
        ("iPhone SE portrait", CGSize(width: 375, height: 667)),
        ("iPhone SE landscape", CGSize(width: 667, height: 375)),
    ]
    private static let seOnly: [(name: String, size: CGSize)] = [windows[1]]
    private static let both: [(name: String, size: CGSize)] = [windows[1], ("iPhone 17", CGSize(width: 874, height: 402))]
    func testSEOnly() async throws {
        let window = try Self.windowStandingForThisSimulator(Self.seOnly).size
    }
    func testBoth() async throws {
        let window = try Self.windowStandingForThisSimulator(Self.both).size
    }
    func testLoopSEOnly() async throws {
        for window in Self.seOnly {
            guard Self.standsForThisSimulator(window.size) else { continue }
        }
    }
    func testLoopWithPortrait() async throws {
        for window in Self.windows {
            guard Self.standsForThisSimulator(window.size) else { continue }
        }
    }
    func testBareSkip() throws {
        throw XCTSkip("not on this \\(Self.simulatorScreen) screen")
    }
    static func skipUnlessHere(_ size: CGSize) throws {
        guard standsForThisSimulator(size) else { throw XCTSkip("not this \\(simulatorScreen)") }
    }
    func testCallsAOneWindowSkip() throws {
        try Self.skipUnlessHere(CGSize(width: 667, height: 375))
    }
    func testLiteralList() async throws {
        let window = try Self.windowStandingForThisSimulator([Self.windows[1]]).size
    }
    func testSkipUnlessOnTheScreen() throws {
        try XCTSkipUnless(
            Self.standsForThisSimulator(CGSize(width: 667, height: 375)),
            "the SE only")
    }
    func testInlineLoop() async throws {
        for size in [CGSize(width: 667, height: 375)] {
            guard Self.standsForThisSimulator(size) else { continue }
        }
    }
    private static let iPadSide: [(name: String, size: CGSize)] = [("iPad landscape", CGSize(width: 1180, height: 820))]
    func testIPadLandscape() async throws {
        let window = try Self.windowStandingForThisSimulator(Self.iPadSide).size
    }
'''
        found = problems(swift, 'X.swift', (874, 402))
        flagged = {line.split(':')[0].split()[1] for line in found}
        self.assertEqual(flagged, {'testSEOnly', 'testLoopSEOnly', 'testBareSkip', 'skipUnlessHere',
                                   'testCallsAOneWindowSkip', 'testLiteralList', 'testSkipUnlessOnTheScreen',
                                   'testInlineLoop'})


if __name__ == '__main__':
    unittest.main()
