"""#7120: only C pauses a thread to read its stack.

The hang probe paused the main thread and then ran Swift code until it resumed it. In a Debug build that code asked the
Swift runtime for type metadata, which allocates; the paused main thread held malloc's lock, and the app froze for good.
The paused part is now `sm_sample_thread_stack` in Packages/SessionKit/Sources/CThreadStackSampler, where nothing between
`thread_suspend` and `thread_resume` can allocate, lock or call the runtime. The freeze needed the metadata cache to want
new memory at the moment of the pause, which no test can arrange, so this source check is what fails for the old code.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SAMPLER_C = ROOT / "Packages/SessionKit/Sources/CThreadStackSampler/CThreadStackSampler.c"


class ThreadPauseInCTests(unittest.TestCase):
    def test_no_swift_file_suspends_a_thread(self):
        offenders = []
        for root in ("App", "Packages"):
            for path in sorted((ROOT / root).rglob("*.swift")):
                if ".build" in path.parts:
                    continue
                if "thread_suspend(" in path.read_text(errors="replace"):
                    offenders.append(str(path.relative_to(ROOT)))
        self.assertEqual(offenders, [], "pause threads only in CThreadStackSampler.c (#7120)")

    def test_the_paused_window_calls_only_thread_get_state(self):
        text = SAMPLER_C.read_text()
        body = text.split("thread_suspend(mach_thread)", 1)[1].split("thread_resume(mach_thread)", 1)[0]
        body = re.sub(r"//[^\n]*", "", body)
        calls = set(re.findall(r"\b([A-Za-z_]\w*)\s*\(", body)) - {"if", "while", "for", "return", "sizeof"}
        # The register accessors are SDK macros: plain field reads on arm64.
        calls -= {"arm_thread_state64_get_pc", "arm_thread_state64_get_lr", "arm_thread_state64_get_fp"}
        # The failure branch unlocks and returns before anything is paused.
        calls -= {"os_unfair_lock_unlock"}
        self.assertEqual(calls, {"thread_get_state"}, "nothing but thread_get_state runs while the thread is paused")


if __name__ == "__main__":
    unittest.main()
