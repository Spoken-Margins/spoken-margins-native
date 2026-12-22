"""The Watch app writes its ledger before it removes a recording (#6521).

`WatchLinkFiles` runs file jobs in order on one serial queue. When a recording is removed before the ledger that
lets go of it is saved, an app ended between the two jobs leaves a saved ledger holding a Margin with no recording:
`sendDue` skips it, hello can't clear it, and the row says "Waiting for iPhone" for ever. So in every function of the
Watch app's sources, a `removeRecording(` call must come after a `saveState()` call in the same function.

The pre-fix shape of `apply(_ answer:)` is a case here, so the check fails if it comes back.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WATCH_SOURCES = ROOT / 'App' / 'SpokenMarginsWatchApp' / 'Sources'
FUNC = re.compile(r'^\s*(?:(?:private|fileprivate|public|internal|nonisolated|static|@\w+)\s+)*func\s+(\w+)', re.M)


def rows(source, path='WatchLink.swift'):
    """(path, line, function) for each removeRecording call with no saveState() before it in its function."""
    found = []
    starts = [(m.start(), m.group(1)) for m in FUNC.finditer(source)]
    for call in re.finditer(r'\bremoveRecording\(', source):
        line_start = source.rfind('\n', 0, call.start()) + 1
        if re.match(r'\s*(?:\w+\s+)*func\s+removeRecording', source[line_start:call.end()]):
            continue  # the definition itself
        before = [(start, name) for start, name in starts if start < call.start()]
        if not before:
            continue
        start, name = before[-1]
        body = source[start:call.start()]
        code = '\n'.join(line.split('//', 1)[0] for line in body.splitlines())
        if 'saveState()' not in code:
            found.append((path, source.count('\n', 0, call.start()) + 1, name))
    return found


class WatchSavesBeforeRemovingTests(unittest.TestCase):
    def test_the_watch_app_saves_before_every_removal(self):
        bad = []
        for path in sorted(WATCH_SOURCES.glob('*.swift')):
            bad += rows(path.read_text(encoding='utf-8'), str(path.relative_to(ROOT)))
        self.assertEqual(bad, [], '\n'.join(f'{p}:{n}: {f} removes a recording before saving the ledger' for p, n, f in bad))

    def test_the_answer_handler_before_its_fix_is_a_row(self):
        before = '''
    fileprivate func apply(_ answer: WatchMarginAnswer) {
        switch ledger.apply(answer, now: Date()) {
        case .filed(let fileName):
            files.removeRecording(named: fileName)
        case .willResend, .rejected, .ignored:
            break
        }
        saveState()
    }
'''
        self.assertEqual([name for _, _, name in rows(before)], ['apply'])

    def test_save_first_is_not_a_row(self):
        after = '''
    func delete(_ id: String) {
        guard let fileName = ledger.delete(id) else { return }
        saveState()
        files.removeRecording(named: fileName)
    }
'''
        self.assertEqual(rows(after), [])

    def test_a_save_in_a_comment_or_an_earlier_function_does_not_count(self):
        source = '''
    func one() {
        saveState()
    }

    func two(_ name: String) {
        // saveState() happens later
        files.removeRecording(named: name)
    }
'''
        self.assertEqual([name for _, _, name in rows(source)], ['two'])

    def test_the_definition_is_not_a_row(self):
        self.assertEqual(rows('    func removeRecording(named name: String) {\n        queue.async {}\n    }\n'), [])


if __name__ == '__main__':
    unittest.main()
