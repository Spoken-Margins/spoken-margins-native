"""No SQLite read in the shipped Swift takes a step error for the end of its rows (#6386).

`while sqlite3_step(statement) == SQLITE_ROW` stops on BUSY, IOERR, CORRUPT or an interrupt exactly as it stops on the
last row, so a read that failed part way came back short with no error. The Listen Back purge then read "no Margins" on a
failed read and deleted an item with its Margins. Reads go through `forEachSQLiteRow` and `stepToFirstSQLiteRow`
(Packages/SessionKit/Sources/SessionKitPersistence/SQLiteRowSteps.swift), which throw on anything but a row or the end.

The first class is a table of neighbouring shapes, each saying whether it is flagged; the last runs the scan over the
app's and the packages' sources, which is the guard itself.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE_ROOTS = ('App', 'Packages')

# A step compared with SQLITE_ROW as the whole answer: a loop condition, or a bool kept or returned.
ROW_COMPARE = re.compile(r'sqlite3_step\([^()]*\)\s*==\s*SQLITE_ROW')
# `guard sqlite3_step(s) == SQLITE_ROW else { throw ... }` fails closed: a missing row and an error both throw.
GUARD_THROWS = re.compile(r'guard\s+sqlite3_step\([^()]*\)\s*==\s*SQLITE_ROW\s+else\s*\{\s*throw\b')

# Reviewed lines that may keep the shape, with why. Path relative to the repository, and the line's own text.
ALLOWED = {
    ('Packages/SessionKit/Sources/SessionKitPersistence/SQLiteSessionStore.swift',
     'guard sqlite3_step(statement) == SQLITE_ROW,'):
        '`schemaVersion(atPath:)` is a read-only probe of another file that answers nil for every failure (open, '
        'prepare and step alike); nothing deletes or migrates on its answer.',
}


def flagged_lines(source):
    """1-based line numbers of step results read as "row or end" with the error case folded into the end."""
    lines = source.split('\n')
    found = []
    for number, line in enumerate(lines, start=1):
        if not ROW_COMPARE.search(line) or line.lstrip().startswith('//'):
            continue
        joined = line + ' ' + (lines[number] if number < len(lines) else '')
        if GUARD_THROWS.search(joined):
            continue
        found.append(number)
    return found


def is_source(path):
    parts = path.relative_to(ROOT).parts
    return not any(part.endswith('Tests') or part in ('.build', 'Tests', 'build') for part in parts)


class WhichShapesAreFlagged(unittest.TestCase):
    def test_neighbouring_shapes(self):
        cases = {
            'the loop named in the audit': ('while sqlite3_step(statement) == SQLITE_ROW {', True),
            'another statement name': ('while sqlite3_step(itemStatement) == SQLITE_ROW {', True),
            'extra spaces': ('while sqlite3_step( statement )  ==  SQLITE_ROW {', True),
            'an existence check kept': ('found = sqlite3_step(statement) == SQLITE_ROW', True),
            'an existence check returned': ('return sqlite3_step(statement) == SQLITE_ROW', True),
            'a single-row guard that returns nil': ('guard sqlite3_step(statement) == SQLITE_ROW, let raw = x else { return nil }', True),
            'a guard that throws': ('guard sqlite3_step(statement) == SQLITE_ROW else { throw E.failed }', False),
            'a guard whose throw is on the next line': ('guard sqlite3_step(statement) == SQLITE_ROW else {\n    throw E.failed', False),
            'a doc comment naming the shape': ('/// A bare `while sqlite3_step(...) == SQLITE_ROW` loop took', False),
            'the helper': ('try forEachSQLiteRow(statement, name: "query") {', False),
            'a step kept and checked for DONE': ('let step = sqlite3_step(statement)\nif step == SQLITE_DONE { return }', False),
            'a write checked for DONE': ('guard sqlite3_step(statement) == SQLITE_DONE else {', False),
        }
        for name, (source, expected) in cases.items():
            with self.subTest(name):
                self.assertEqual(bool(flagged_lines(source)), expected, source)


class TheShippedSourcesHaveNone(unittest.TestCase):
    def test_no_source_reads_a_step_error_as_the_end(self):
        offenders = []
        seen_allowed = set()
        for root in SOURCE_ROOTS:
            for path in sorted((ROOT / root).rglob('*.swift')):
                if not is_source(path):
                    continue
                relative = str(path.relative_to(ROOT))
                text = path.read_text(encoding='utf-8', errors='replace')
                lines = text.split('\n')
                for number in flagged_lines(text):
                    key = (relative, lines[number - 1].strip())
                    if key in ALLOWED:
                        seen_allowed.add(key)
                        continue
                    offenders.append(f'{relative}:{number}: {lines[number - 1].strip()}')
        self.assertEqual(offenders, [], 'read rows with forEachSQLiteRow / stepToFirstSQLiteRow (SQLiteRowSteps.swift), '
                                        'which throw on a step error instead of ending the read')
        self.assertEqual(seen_allowed, set(ALLOWED), 'an ALLOWED line no longer exists: remove it from the list')


if __name__ == '__main__':
    unittest.main()
