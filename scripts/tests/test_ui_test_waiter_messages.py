"""A UI test that asserts on an `XCTWaiter` result must say what it waited for (#5848).

`testPlaybackScrubberAcceptsPhysicalDrag` asserted `XCTAssertEqual(XCTWaiter().wait(for: [playing], timeout: 60),
.completed)` with no message. When playback never started on the Mac's simulator (2026-12-05), the cut logged
only `("XCTWaiterResult(rawValue: 2)") is not equal to ("XCTWaiterResult(rawValue: 1)")`, the regression issue's
diagnosis came back empty, and a cloud session could not tell a stuck start from one the engine gave up on. The start
waits in the scripts that failed that night now go through `waitForPlaybackStart` (PlaybackStartWait.swift), which
reports what the player showed; any other waiter assertion needs at least a message.

This reads each `XCTAssertEqual(XCTWaiter...wait(...), ...)` call in the UI tests, splits its top-level arguments,
and fails when there is no third (message) argument.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
UI_TESTS = ROOT / "App" / "SpokenMarginsAppUITests"

CALL = re.compile(r'XCTAssertEqual\(\s*XCTWaiter(?:\(\))?\.wait\(')


def top_level_arguments(text: str, open_paren: int) -> list[str] | None:
    """The comma-separated top-level arguments of the call whose `(` is at `open_paren`, or None if unclosed."""
    depth, start, arguments, quoted = 0, open_paren + 1, [], False
    index = open_paren
    while index < len(text):
        char = text[index]
        if quoted:
            if char == "\\":
                index += 1
            elif char == '"':
                quoted = False
        elif char == '"':
            quoted = True
        elif char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
            if depth == 0:
                arguments.append(text[start:index].strip())
                return arguments
        elif char == "," and depth == 1:
            arguments.append(text[start:index].strip())
            start = index + 1
        index += 1
    return None


def bare_waiter_assertions(text: str) -> list[int]:
    """Line numbers of `XCTAssertEqual(XCTWaiter...wait(...), result)` calls that carry no message."""
    found = []
    for match in CALL.finditer(text):
        line_start = text.rfind("\n", 0, match.start()) + 1
        if text[line_start:match.start()].strip().startswith("//"):
            continue
        arguments = top_level_arguments(text, match.start() + len("XCTAssertEqual"))
        if arguments is not None and len(arguments) < 3:
            found.append(text.count("\n", 0, match.start()) + 1)
    return found


class BareWaiterAssertionTests(unittest.TestCase):
    def test_the_reader_tells_a_bare_assertion_from_one_with_a_message(self):
        sample = "\n".join([
            'XCTAssertEqual(XCTWaiter().wait(for: [playing], timeout: 60), .completed)',
            'XCTAssertEqual(XCTWaiter().wait(for: [a, b], timeout: 5), .completed, "Article never played")',
            'XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 5),',
            '               .completed)',
            'XCTAssertEqual(XCTWaiter.wait(for: [x], timeout: 5), .completed, "Moved, \\"quoted\\", (paren)")',
            '// XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 5), .completed)',
        ])
        self.assertEqual(bare_waiter_assertions(sample), [1, 3])

    def test_ui_test_waiter_assertions_carry_a_message(self):
        problems = []
        for path in sorted(UI_TESTS.glob("*.swift")):
            for line in bare_waiter_assertions(path.read_text(encoding="utf-8")):
                problems.append(f"{path.relative_to(ROOT)}:{line}")
        self.assertTrue(UI_TESTS.is_dir(), f"{UI_TESTS} is missing")
        self.assertEqual(problems, [], "Give each XCTWaiter assertion a message that says what it waited for "
                         "(a playback start: app.waitForPlaybackStart, PlaybackStartWait.swift; #5848)")


if __name__ == "__main__":
    unittest.main()
