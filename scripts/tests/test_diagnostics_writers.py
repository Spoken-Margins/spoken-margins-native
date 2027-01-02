"""No Diagnostics value goes in unread (#7212).

The export's scrubber removes what has a shape (addresses, paths, quoted file names, item ids). A title or a
Margin's words have none, so each value a writer puts in is either safe by its form, passed through a redactor,
or listed with its reason in scripts/diagnostics_writers_reviewed.tsv.
"""
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import diagnostics_writers as writers  # noqa: E402

REVIEWED = writers.ROOT / 'scripts' / 'diagnostics_writers_reviewed.tsv'


def reviewed():
    rows = {}
    for line in REVIEWED.read_text().splitlines():
        if line and not line.startswith('#'):
            path, where, value, times, reason = line.split('\t')
            rows[(path, where, value)] = (int(times), reason)
    return rows


class DiagnosticsWritersTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.found = writers.unreviewed_candidates()
        cls.rows = reviewed()

    def test_every_value_written_to_diagnostics_has_been_looked_at(self):
        new = [f'{path}:{lines[-1]}  {where}  {value}  (written {len(lines)}x)'
               for (path, where, value), lines in sorted(self.found.items())
               if len(lines) > self.rows.get((path, where, value), (0, ''))[0]]
        self.assertFalse(new, 'A Diagnostics value nobody has looked at. If it can hold an address, a title, a file '
                         'name or Margin text, redact it; otherwise add its row, or raise its count, in '
                         'scripts/diagnostics_writers_reviewed.tsv:\n' + '\n'.join(new))

    def test_no_row_outlives_the_value_it_was_written_for(self):
        stale = ['  '.join(key) for key, (times, _) in sorted(self.rows.items()) if len(self.found.get(key, [])) < times]
        self.assertFalse(stale, 'Delete these rows, or lower their counts:\n' + '\n'.join(stale))

    def test_every_row_gives_a_reason(self):
        self.assertEqual([key for key, (_, reason) in self.rows.items() if len(reason) < 3], [])

    def test_a_row_that_relies_on_a_dropped_key_is_written_under_one(self):
        export = (writers.ROOT / 'Packages/SessionKit/Sources/SessionKit/DiagnosticsExport.swift').read_text()
        body = export.split('func keyMayContainUserContent', 1)[1].split('].contains', 1)[0]
        dropped = set(re.findall(r'"(\w+)"', body))
        self.assertIn('recentFailure', dropped)
        wrong = ['  '.join(key) for key, (_, reason) in self.rows.items()
                 if 'dropped' in reason and not any(f'"{name}"' in key[1] for name in dropped)]
        self.assertEqual(wrong, [], 'These are not written under a key the export drops.')

    def test_the_same_words_under_another_key_are_a_new_value(self):
        before = writers.writes('diagnostics["recentFailure"] = message')
        after = writers.writes('diagnostics["lastFeedbackText"] = message')
        self.assertNotEqual(before[0][1:], after[0][1:])

    def test_the_scan_still_sees_the_writers(self):
        files = {path for path, _, _ in self.found}
        self.assertGreater(len(self.found), 300)
        for expected in ('Gate1AppModel.swift', 'SessionEngine.swift', 'VoiceModelInstaller.swift',
                         'DeveloperDiagnosticRecording.swift', 'Gate1AppModel+SourceWindowContext.swift'):
            self.assertTrue(any(path.endswith('/' + expected) for path in files), expected)

    def values_in(self, swift):
        return [value for _, _, value in writers.writes(swift) if not writers.safe_by_form(value)]

    def test_each_way_of_writing_is_seen(self):
        table = [
            ('diagnostics["a"] = item.title', ['item.title']),
            ('diagnostics["a"] += item.title', ['item.title']),
            ('diagnostics = ["a": item.title]', ['item.title']),
            ('diagnostics.merge(["a": item.title]) { $1 }', ['item.title']),
            ('var fields: [String: String] {\n    ["a": page.title]\n}', ['page.title']),
            ('func fields(for x: X) -> [String: String] {\n    return ["a": x.title]\n}', ['x.title']),
            ('self?.diagnostics[key] = "saved \\(item.title) (\\(rows.count))"', ['item.title']),
            ('diagnostics["a"] = ok\n    ? item.title\n    : "none"', ['ok ? item.title : "none"']),
            ('diagnostics["a"] = "\\(flag ? url.absoluteString : "none")"', ['flag ? url.absoluteString : "none"']),
            ('diagnostics["a"] = "x" + margin.text', ['"x" + margin.text']),
            ('recordDeveloperDiagnostic("k", ["a": file.lastPathComponent, "b": "\\(n.count)"])', ['file.lastPathComponent']),
            ('deps.recordDiagnostic("k", show.name)', ['show.name']),
            ('runtimeDiagnostics.keep(key, page.title)', ['key', 'page.title']),
            ('pinnedDiagnostics.set("k", page.title)', ['page.title']),
            ('configuration.log?.record("k", ["a": page.title])', ['page.title']),
            ('func narrationDiagnostics() -> [String: String] {\n    ["a": page.title]\n}', ['page.title']),
        ]
        for swift, expected in table:
            self.assertEqual(self.values_in(swift), expected, swift)

    def test_a_forwarding_closure_is_seen_in_its_file(self):
        found = [value for _, _, value in writers.writes('note("failed:\\(page.title)")', 'SharedLinkVoiceover.swift')]
        self.assertEqual(found, ['page.title'])

    def test_plain_text_counts_redactors_and_comments_are_not_values(self):
        for swift in [
            'diagnostics["a"] = "done" // item.title',
            'diagnostics["a"] = "failed:\\(SafeErrorText.describe(error))"',
            'diagnostics["a"] = DiagnosticsExport.token(item.id)',
            'diagnostics["a"] = "\\(rows.count) of \\(total.rawValue)"',
            '/* diagnostics["a"] = item.title */',
            'if diagnostics["a"] == item.title {}',
            'let s = "diagnostics[key] = item.title"',
        ]:
            self.assertEqual(self.values_in(swift), [], swift)


if __name__ == '__main__':
    unittest.main()
