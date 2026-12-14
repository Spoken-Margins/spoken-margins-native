"""No `.onAppear`, `.task`, `.onChange` or `.onReceive` on a `Group` that may have no child (#5630).

The Margins tab's "Your week" card hung its only `refresh` calls on a `Group` whose one child was
`if week.card != .hidden { ... }`. A `Group`'s modifiers go to its children, and a hidden card is no child, so nothing
ran, the card stayed hidden, and it never came for a listener with real Margins (Test Desk real-use proof on aba10ad,
issue comment 7688732419). The Listening options "Reading voice" row (#4640) had the same shape: its `.task` loaded the
row that it was hung on.

This scan finds every `Group { ... }` in the app whose top-level content is only `if` statements with no final `else`,
and fails when such a group carries a watcher modifier in its chain. Put the watcher on a view that is always there
instead: the parent (`ListeningOptionsVoiceRow`) or the screen's scroll view (`ListenBackWeekRefresh`). Not an empty 0 pt
row: in a `LazyVStack` a 0 pt row never appeared, so the week card's first fix (#6256) failed on main-t3 too (#6258).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
WATCHERS = re.compile(r"^\.(onAppear|onDisappear|task|onChange|onReceive)\b")
GROUP = re.compile(r"\bGroup\s*\{")

# Found with this scan and not yet changed, each with its issue. Remove a line when its screen is fixed.
NOT_YET = {
    "ArrivalFollowCard.swift": "#6255",
    "OlderNotesViews.swift": "#6255",
    "PinnedMarginCardView.swift": "#6255",
    "TimelineClipPicture.swift": "#6255",
}


def _strip(source: str) -> str:
    """The source with comments and string literals blanked (same length), so braces in them don't count."""
    blank = lambda match: re.sub(r"[^\n]", " ", match.group(0))
    pattern = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')
    return pattern.sub(blank, source)


def _close(code: str, open_index: int) -> int:
    """Index of the bracket that closes the one at `open_index`."""
    pairs = {"{": "}", "(": ")", "[": "]"}
    stack = []
    for index in range(open_index, len(code)):
        char = code[index]
        if char in pairs:
            stack.append(pairs[char])
        elif stack and char == stack[-1]:
            stack.pop()
            if not stack:
                return index
    return len(code) - 1


def _top_level(code: str) -> str:
    """`code` with every bracketed part emptied, so only its top-level words are left."""
    out = []
    index = 0
    while index < len(code):
        char = code[index]
        if char in "{([":
            end = _close(code, index)
            out.append(char + {"{": "}", "(": ")", "[": "]"}[char])
            index = end + 1
        else:
            out.append(char)
            index += 1
    return "".join(out)


IF_CHAIN = re.compile(r"if\b[^{}]*\{\}(?:\s*else\s+if\b[^{}]*\{\})*(\s*else\s*\{\})?")


def may_be_empty(body: str) -> bool:
    """True when every top-level statement of a view builder body is an `if` without a final `else`."""
    top = _top_level(body).strip()
    if not top:
        return False  # an empty Group is written on purpose, not by accident
    index = 0
    while index < len(top):
        match = IF_CHAIN.match(top, index)
        if not match or match.group(1):
            return False  # something that is always there, or an `if` that always draws a branch
        index = match.end()
        while index < len(top) and top[index].isspace():
            index += 1
    return True


def _modifier_chain(code: str, start: int) -> list[str]:
    """Names of the modifiers chained after `start` (the index after a closing brace)."""
    names = []
    index = start
    while True:
        match = re.compile(r"\s*\.([A-Za-z_]\w*)").match(code, index)
        if not match:
            return names
        names.append(match.group(1))
        index = match.end()
        # The modifier's arguments and trailing closures.
        while True:
            more = re.compile(r"\s*([({])").match(code, index)
            if not more:
                break
            # A `{` on a new line after `)` belongs to the modifier only when no newline-led `.` came first.
            index = _close(code, more.start(1)) + 1


def offenders(source: str) -> list[tuple[int, str]]:
    """(1-based line, modifier) for each watcher on a Group that may have no child."""
    code = _strip(source)
    found = []
    for match in GROUP.finditer(code):
        brace = match.end() - 1
        end = _close(code, brace)
        if not may_be_empty(code[brace + 1:end]):
            continue
        for name in _modifier_chain(code, end + 1):
            if WATCHERS.match("." + name):
                found.append((code.count("\n", 0, match.start()) + 1, name))
    return found


class MayBeEmptyTableTests(unittest.TestCase):
    """The shapes the scan must tell apart."""

    def test_table(self):
        rows = [
            ("if week.card != .hidden { card }", True),
            ("if let row { Text(row) }", True),
            ("if a { A() } else if b { B() }", True),
            ("if a { A() } else { B() }", False),
            ("if a { A() } else if b { B() } else { C() }", False),
            ("if a { A() }\n if b { B() }", True),
            ("Color.clear\n if a { A() }", False),
            ("Text(\"x\")", False),
            ("", False),
            ("switch state { case .a: A() }", False),
            ("if a { Text(\"}\") }", True),
        ]
        for body, expected in rows:
            with self.subTest(body=body):
                self.assertEqual(may_be_empty(_strip(body)), expected)

    def test_finds_the_week_card_shape(self):
        bad = (
            "var body: some View {\n"
            "    Group {\n"
            "        if week.card != .hidden {\n"
            "            card.padding(.bottom, 12).onAppear { risen = true }\n"
            "        }\n"
            "    }\n"
            "    .onAppear { week.refresh(model: model) }\n"
            "    .task { await load() }\n"
            "    .onChange(of: count) { _, _ in week.refresh(model: model) }\n"
            "}\n"
        )
        self.assertEqual(offenders(bad), [(2, "onAppear"), (2, "task"), (2, "onChange")])

    def test_passes_a_watcher_on_an_always_present_view(self):
        good = (
            "VStack(spacing: 0) {\n"
            "    Color.clear.frame(height: 0)\n"
            "    if shown { card }\n"
            "}\n"
            ".onAppear { refresh() }\n"
            "Group { if a { A() } else { B() } }.task { await load() }\n"
            "Group { if a { A() } }.padding()\n"
        )
        self.assertEqual(offenders(good), [])

    def test_sees_a_watcher_after_other_modifiers(self):
        self.assertEqual(offenders("Group { if a { A() } }\n.padding(4)\n.frame { x }\n.task(id: k) { await go() }\n"),
                         [(1, "task")])


class AppScanTests(unittest.TestCase):
    def test_no_watcher_hangs_on_a_group_that_may_be_empty(self):
        found = []
        for path in sorted(APP.rglob("*.swift")):
            if path.name in NOT_YET or "Tests" in path.parts[len(APP.parts)]:
                continue  # app tests may build the shape on purpose, to show it
            for line, name in offenders(path.read_text(encoding="utf-8", errors="ignore")):
                found.append(f"{path.relative_to(ROOT)}:{line} .{name}")
        self.assertEqual(found, [], "a watcher on a Group whose children are all `if`s never runs while they are all "
                                    "false; hang it on a view that is always there (see this file's docstring)")

    def test_every_not_yet_file_still_has_the_shape(self):
        """A file fixed under its issue leaves `NOT_YET`, so the list can't hide a new one."""
        for name, issue in NOT_YET.items():
            paths = list(APP.rglob(name))
            with self.subTest(name=name, issue=issue):
                self.assertEqual(len(paths), 1)
                self.assertTrue(offenders(paths[0].read_text(encoding="utf-8")), f"{name} is fixed: remove it from NOT_YET")


if __name__ == "__main__":
    unittest.main()
