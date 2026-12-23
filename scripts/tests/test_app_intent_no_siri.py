"""No App Intent text says "Siri" (#6701).

App Store Connect refuses an upload whose App Intents metadata contains the word "siri" in any case (ITMS-90626,
"Invalid Siri Support"). Build 39.1 was refused on 2026-12-21 for the "Is Spoken Margins Playing?" description,
which said "Run by voice, Siri may pause playback first". The metadata holds an intent's title, description,
parameter titles and descriptions, dialogs and App Shortcut titles, all written as string literals in Swift files
that import AppIntents. So this scan fails any string literal containing "siri" in such a file, in the app and in
every extension. Comments and identifiers (`SiriMarginRoute`) never reach the metadata and are not read; text an
interpolation inserts is left out, since only the literal's own words are written into the metadata.

The built bundle is checked too, by `scripts/app_shortcuts_bundle.py` (verify-bundle.py, testflight_owner.py archive).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
FORBIDDEN = re.compile(r"siri", re.I)
IMPORTS_APP_INTENTS = re.compile(r"^\s*(?:@\w+\s+)*import\s+AppIntents\b", re.M)


def string_literals(source):
    """[(line, text)] of every string literal's own words in Swift source, skipping comments and interpolations."""
    found = []
    i, n, line = 0, len(source), 1
    while i < n:
        c = source[i]
        if c == "\n":
            line += 1
            i += 1
        elif source.startswith("//", i):
            end = source.find("\n", i)
            i = n if end < 0 else end
        elif source.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if source.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif source.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    line += source[i] == "\n"
                    i += 1
        elif c == '"' or (c == "#" and re.match(r'#+"', source[i:])):
            hashes = len(re.match(r"#*", source[i:]).group(0))
            i += hashes
            quote = '"""' if source.startswith('"""', i) else '"'
            start_line = line
            i += len(quote)
            close = quote + "#" * hashes
            escape = "\\" + "#" * hashes
            words = []
            while i < n and not source.startswith(close, i):
                if source.startswith(escape + "(", i):
                    i += len(escape) + 1
                    i, line = _skip_interpolation(source, i, line)
                    words.append(" ")
                elif source.startswith(escape, i):
                    words.append(source[i:i + len(escape) + 1])
                    i += len(escape) + 1
                else:
                    line += source[i] == "\n"
                    words.append(source[i])
                    i += 1
            i += len(close)
            found.append((start_line, "".join(words)))
        else:
            i += 1
    return found


def _skip_interpolation(source, i, line):
    """Index just past the `)` closing an interpolation that starts at i, with nested parentheses and strings."""
    depth, n = 1, len(source)
    while i < n and depth:
        c = source[i]
        if c == '"':
            i += 1
            while i < n and source[i] != '"':
                i += 2 if source[i] == "\\" else 1
            i += 1
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        line += c == "\n"
        i += 1
    return i, line


def intent_files():
    return sorted(
        path for path in APP.rglob("*.swift")
        if "Tests" not in path.parts[len(APP.parts)] and IMPORTS_APP_INTENTS.search(path.read_text())
    )


def offenders(paths):
    lines = []
    for path in paths:
        for line, text in string_literals(path.read_text()):
            if FORBIDDEN.search(text):
                lines.append(f"{path.relative_to(ROOT)}:{line}: {text[:120]!r}")
    return lines


class StringLiteralTests(unittest.TestCase):
    def test_reads_literals_not_comments_or_identifiers(self):
        source = (
            '// Siri reads this comment\n'
            '/* Siri /* nested */ too */\n'
            'let route = SiriMarginRoute.decide(x)\n'
            'let a = "plain words"\n'
            'let b = "said by Siri"\n'
        )
        texts = [text for _, text in string_literals(source)]
        self.assertEqual(texts, ["plain words", "said by Siri"])

    def test_multiline_raw_and_escaped_literals(self):
        source = 'let a = """\nfirst\nSIRI line\n"""\nlet b = #"raw "siri" text"#\nlet c = "a \\"quoted\\" siri"\n'
        found = string_literals(source)
        self.assertEqual([line for line, _ in found], [1, 5, 6])
        self.assertTrue(all(FORBIDDEN.search(text) for _, text in found))

    def test_interpolated_identifiers_are_not_words(self):
        source = 'let a = "Saved to \\(SiriMarginRoute.filedName(s, "x"))."\nlet b = "after"\n'
        found = string_literals(source)
        self.assertEqual(len(found), 2)
        self.assertFalse(FORBIDDEN.search(found[0][1]))
        self.assertEqual(found[1], (2, "after"))

    def test_escaped_quote_inside_an_interpolated_string(self):
        found = string_literals('let a = "\\(f("a\\"b")) siri"\n')
        self.assertEqual(len(found), 1)
        self.assertTrue(FORBIDDEN.search(found[0][1]))

    def test_the_rejected_description_is_caught(self):
        source = ('static let description = IntentDescription(\n'
                  '    "Run by voice, Siri may pause playback first, so it works best from an automation."\n)\n')
        self.assertEqual(len([t for _, t in string_literals(source) if FORBIDDEN.search(t)]), 1)


class TreeTests(unittest.TestCase):
    def test_the_scan_reads_the_app_and_its_extensions(self):
        names = {path.name for path in intent_files()}
        self.assertIn("SpokenMarginsStatusShortcutIntents.swift", names)
        self.assertIn("SpokenMarginsAppShortcuts.swift", names)
        self.assertIn("Gate2RecordMarginIntent.swift", names)

    def test_no_app_intent_text_says_siri(self):
        found = offenders(intent_files())
        self.assertEqual(found, [], "App Store Connect refuses App Intent text containing \"siri\" (ITMS-90626). "
                                    "Reword it, for example \"by voice\":\n" + "\n".join(found))


if __name__ == "__main__":
    unittest.main()
