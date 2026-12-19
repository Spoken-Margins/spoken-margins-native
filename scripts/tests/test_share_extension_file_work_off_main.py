"""The share card writes its hand-off off the main thread (#6534).

A 2026-12-18 audit found the share extension JSON-encoding and writing a whole page's text on the main thread
(`handle()` → `saveBrowserText`), and copying a Google Doc's Word export of up to 10 MB there too
(`finishGoogleDoc`), so the card could hitch on a long page. The file work now runs on one serial queue
(`handoffQueue`, which keeps the writes in order), and the card changes on main only after the write came back.

What this guard checks (a scan of source text, no compiler):
1. The finished walk hands its result to `handoffQueue`, which writes the hand-off and then shows it on main.
2. The functions that write, copy or delete files are `nonisolated static`, so they can't touch the card.
3. No main-actor function of the controller writes, copies or deletes a file, except inside a block it sends to
   `handoffQueue` or `offMain`.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTROLLER = ROOT / "App" / "SpokenMarginsShareExtension" / "Sources" / "SourceLinkShareViewController.swift"

# Calls that touch the file system: hand-off saves, payload writes, copies, deletes and folder creation.
FILE_WORK = re.compile(
    r"\.save\(|\.write\(to:|deletePayload\(|removeItem\(|createDirectory\(|copyItem\(|moveItem\(|saveBrowserText\("
    r"|keepGoogleDocExport\(|writeHandoff\("
)
OFF_MAIN_BLOCK = re.compile(r"Self\.handoffQueue\.async \{|Self\.offMain \{")
FUNC = re.compile(r"^    ((?:[a-z@]+ )*)func (\w+)", re.M)


def _code() -> str:
    return re.sub(r"//[^\n]*", "", CONTROLLER.read_text())


def _block_end(text: str, open_brace: int) -> int:
    depth = 0
    for index in range(open_brace, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    raise AssertionError("unbalanced braces")


def _functions(text: str):
    """Each member function of the controller (four-space indent): its modifiers, name and body."""
    for match in FUNC.finditer(text):
        body_start = text.index("{", match.end())
        yield match.group(1), match.group(2), text[body_start:_block_end(text, body_start) + 1]


def _without_off_main_blocks(body: str) -> str:
    while (match := OFF_MAIN_BLOCK.search(body)) is not None:
        brace = body.index("{", match.start())
        body = body[:match.start()] + body[_block_end(body, brace) + 1:]
    return body


class ShareExtensionFileWorkOffMainTests(unittest.TestCase):
    def test_the_walk_result_is_written_on_the_handoff_queue_then_shown_on_main(self):
        appear = dict((name, body) for _, name, body in _functions(_code()))["viewDidAppear"]
        self.assertRegex(
            appear,
            r"Self\.handoffQueue\.async \{\s*let outcome = Self\.writeHandoff\(result\)\s*DispatchQueue\.main\.async \{",
        )
        self.assertNotIn("handle(", appear)

    def test_the_file_writers_are_nonisolated_statics(self):
        modifiers = {name: mods for mods, name, _ in _functions(_code())}
        for name in ("writeHandoff", "saveBrowserText", "keepGoogleDocExport"):
            self.assertIn(name, modifiers, f"{name} not found: the guard needs updating with the rename")
            self.assertIn("nonisolated", modifiers[name], name)
            self.assertIn("static", modifiers[name], name)

    def test_no_main_actor_function_touches_files_outside_an_off_main_block(self):
        offenders = []
        for mods, name, body in _functions(_code()):
            if "nonisolated" in mods:
                continue
            for call in FILE_WORK.findall(_without_off_main_blocks(body)):
                offenders.append(f"{name}: {call}")
        self.assertEqual(offenders, [], "file work on the main thread; send it to Self.handoffQueue or Self.offMain")


if __name__ == "__main__":
    unittest.main()
