"""No app screen uses SwiftUI's PhaseAnimator; a picture that steps on its own uses LoopingPhases (#5991).

PhaseAnimator changes its phase inside an animated transaction, so a layout change that lands in the same update is
animated too, the view's own position included. On "Before you listen" the sheet's first layout settled as the
picture's first step began: the paragraph moved straight to its place and the picture slid after it 0.75 s late,
drawn over the paragraph's first line for about a second (#5991, the #5547 desk run). The Zotero flow picture had
the same build. Neither layout can be read on the host, so this scan guards the source: no `PhaseAnimator` or
`.phaseAnimator(` under App/, and the two pictures step through `LoopingPhases` with `phaseStep`, a scoped `.animation(_:body:)`, and draw the
still picture under Reduce Motion.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
SOURCES = APP / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
PHASE_ANIMATOR = re.compile(r"\bPhaseAnimator\s*\(|\.phaseAnimator\s*\(")


def code(text: str) -> str:
    """The source without line comments, so a comment that names PhaseAnimator is not a use."""
    return re.sub(r"//[^\n]*", "", text)


def uses(text: str) -> list[int]:
    """1-based line numbers of PhaseAnimator uses in Swift text."""
    return [n for n, line in enumerate(code(text).splitlines(), 1) if PHASE_ANIMATOR.search(line)]


class NoPhaseAnimatorTests(unittest.TestCase):
    def test_the_scan_finds_both_spellings_and_skips_comments(self):
        self.assertEqual(uses("PhaseAnimator(Step.allCases) { s in s }"), [1])
        self.assertEqual(uses("x\n  .phaseAnimator([1, 2]) { v, p in v }"), [2])
        self.assertEqual(uses("// Not PhaseAnimator(...): it animated layout"), [])
        self.assertEqual(uses("LoopingPhases(Step.allCases, duration: { _ in d }) { s in s }"), [])

    def test_no_app_source_uses_phase_animator(self):
        found = [
            f"{path.relative_to(ROOT)}:{line}"
            for path in sorted(APP.rglob("*.swift"))
            for line in uses(path.read_text(encoding="utf-8"))
        ]
        self.assertEqual(found, [], "use LoopingPhases with a scoped .animation(_:body:) instead (#5991)")

    def test_the_stepping_pictures_use_looping_phases_with_scoped_animation(self):
        for name in ("OnDeviceVoicePicture.swift", "ZoteroSettingsScreen.swift"):
            text = code((SOURCES / name).read_text(encoding="utf-8"))
            self.assertIn("LoopingPhases(", text, name)
            self.assertIn(".phaseStep(", text, f"{name}: animate only what a step changes")
            self.assertRegex(text, r"if reduceMotion \{", f"{name}: draw the still picture under Reduce Motion")

    def test_every_phase_step_caller_draws_a_still_picture_under_reduce_motion(self):
        """test_reduce_motion skips LoopingPhases.swift, so a `.phaseStep(` elsewhere must branch on the setting."""
        callers = [path for path in sorted(APP.rglob("*.swift"))
                   if path.name != "LoopingPhases.swift" and ".phaseStep(" in code(path.read_text(encoding="utf-8"))]
        self.assertTrue(callers)
        for path in callers:
            text = code(path.read_text(encoding="utf-8"))
            self.assertIn("accessibilityReduceMotion", text, path.name)
            self.assertRegex(text, r"if reduceMotion \{", f"{path.name}: draw the still picture under Reduce Motion")

    def test_looping_phases_changes_phase_without_an_animated_transaction(self):
        text = code((SOURCES / "LoopingPhases.swift").read_text(encoding="utf-8"))
        self.assertNotIn("withAnimation", text)
        self.assertNotIn("PhaseAnimator", text)
        self.assertIn("Task.sleep(for: duration(", text)
        self.assertIn("self.animation(animation, body: body)", text)


if __name__ == "__main__":
    unittest.main()
