"""A screen guarded against redraws holds its dismiss; it never reads `@Environment(\\.dismiss)` (#5918).

SwiftUI hands a presented screen a new `DismissAction` when the view presenting it redraws, on some runs and not on
others. The live session screen read it from the environment, so on `main-t3` (2026-12-07, 7ff1731) it ran its whole
body once for each of 20 model publishes, with SwiftUI's reason `@self, _dismiss changed` and nothing else, in three
attempts out of four. `LiveSessionRedrawTests` caught it only when the run went that way, and #4379 counted it as a
flake for three weeks. Such a screen now keeps a `PresentationDismiss` in `@State` and calls `.keepsDismiss(...)`
(TrackedPresentation.swift), so only a small reader view runs again.

The scan reads every View struct in the app's sources whose own text records its body runs with
`ScreenRedrawProbe.record("...")` (the screens a redraw test guards) and fails when it declares
`@Environment(\\.dismiss)`. A screen that holds a `PresentationDismiss` must also call `keepsDismiss`, or its dismiss is
never set and its Close buttons do nothing.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
STRUCT = re.compile(r"^(?:private |fileprivate |internal )?struct\s+([A-Z]\w*)\b[^{\n]*:\s*[^{\n]*\bView\b", re.M)
GUARDED = re.compile(r'ScreenRedrawProbe\.record\("')
READS_DISMISS = re.compile(r"@Environment\(\s*\\\.dismiss\s*\)")
HOLDS_DISMISS = re.compile(r"\bPresentationDismiss\(\)")
KEEPS_DISMISS = re.compile(r"\.keepsDismiss\(")


def _code(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?<!:)//[^\n]*", "", text)


def view_structs(text: str) -> list:
    """(name, text) for each View struct, from its line to the next View struct."""
    code = _code(text)
    starts = [(m.start(), m.group(1)) for m in STRUCT.finditer(code)]
    return [(name, code[start:(starts[i + 1][0] if i + 1 < len(starts) else len(code))])
            for i, (start, name) in enumerate(starts)]


def findings(text: str, file_name: str) -> list:
    found = []
    for name, body in view_structs(text):
        if not GUARDED.search(body):
            continue
        if READS_DISMISS.search(body):
            found.append(f"{name} ({file_name}) reads @Environment(\\.dismiss)")
        if HOLDS_DISMISS.search(body) and not KEEPS_DISMISS.search(body):
            found.append(f"{name} ({file_name}) holds a PresentationDismiss but never calls .keepsDismiss")
    return found


class RedrawGuardedScreenDismissTests(unittest.TestCase):
    def test_no_guarded_screen_reads_the_environment_dismiss(self):
        found = []
        for path in sorted(SOURCES.rglob("*.swift")):
            found += findings(path.read_text(encoding="utf-8"), path.name)
        self.assertEqual(found, [], "A screen a redraw test guards runs its whole body each time SwiftUI hands it a new "
                         "dismiss; hold a PresentationDismiss in @State and call .keepsDismiss(...) instead: "
                         + "; ".join(found))

    def test_the_live_session_screen_is_scanned(self):
        text = (SOURCES / "LiveSessionView.swift").read_text(encoding="utf-8")
        self.assertIn("LiveSessionView", [name for name, body in view_structs(text) if GUARDED.search(body)])

    def test_the_scan_catches_the_shape_main_had(self):
        before = '''
struct LiveSessionView: View, Equatable {
    @Environment(\\.dismiss) private var dismiss
    var body: some View {
        let _ = ScreenRedrawProbe.record("liveSession")
        Text("x")
    }
}
'''
        self.assertEqual(len(findings(before, "x.swift")), 1)
        forgot = before.replace("@Environment(\\.dismiss) private var dismiss",
                                "@State private var dismiss = PresentationDismiss()")
        self.assertEqual(len(findings(forgot, "x.swift")), 1)
        fixed = forgot.replace('Text("x")', 'Text("x").keepsDismiss(dismiss)')
        self.assertEqual(findings(fixed, "x.swift"), [])

    def test_a_view_no_redraw_test_guards_may_read_it(self):
        text = '''
struct SharedMarginDetailView: View {
    @Environment(\\.dismiss) private var dismiss
    var body: some View { Button("Done") { dismiss() } }
}
'''
        self.assertEqual(findings(text, "x.swift"), [])


if __name__ == "__main__":
    unittest.main()
