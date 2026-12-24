"""The stop quote checker an AI can run before sending stops (Contracts/tools/quote_check.py, #6472).

`Contracts/fixtures/quote-check/cases.json` is the table both matchers are tested on: this file checks the Python port,
`QuoteCheckCasesTests` (SessionKitCoreTests) checks the app's `StopLayerPlan` placement, so the two can't drift apart.
"""
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHECKER_PATH = ROOT / 'Contracts' / 'tools' / 'quote_check.py'
CASES_PATH = ROOT / 'Contracts' / 'fixtures' / 'quote-check' / 'cases.json'

spec = importlib.util.spec_from_file_location('quote_check', CHECKER_PATH)
quote_check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(quote_check)


class SharedCasesTest(unittest.TestCase):
    def test_every_case_in_the_shared_table(self):
        cases = json.loads(CASES_PATH.read_text(encoding='utf-8'))['cases']
        self.assertGreaterEqual(len(cases), 15)
        self.assertEqual({case['expect'] for case in cases}, {'found', 'not found', 'ambiguous', 'too short'})
        for case in cases:
            with self.subTest(case['name']):
                self.assertEqual(quote_check.check(case['text'], case['quote']), case['expect'])

    def test_case_names_are_unique(self):
        names = [case['name'] for case in json.loads(CASES_PATH.read_text(encoding='utf-8'))['cases']]
        self.assertEqual(len(names), len(set(names)))


class CommandLineTest(unittest.TestCase):
    def run_main(self, argv, stdin=None):
        out, err = io.StringIO(), io.StringIO()
        old_stdin = sys.stdin
        if stdin is not None:
            sys.stdin = io.StringIO(stdin)
        try:
            with redirect_stdout(out), redirect_stderr(err):
                try:
                    code = quote_check.main(argv)
                except SystemExit as exit_:
                    code = exit_.code
        finally:
            sys.stdin = old_stdin
        return code, out.getvalue(), err.getvalue()

    def test_one_line_per_quote_and_exit_one_when_any_is_missing(self):
        with tempfile.TemporaryDirectory() as folder:
            text = Path(folder) / 'article.txt'
            text.write_text('Soil is alive and it breathes. Soil is alive and it breathes, slowly.\n'
                            'Roots trade sugar for minerals with fungi.', encoding='utf-8')
            code, out, _ = self.run_main([str(text), 'roots trade sugar for minerals', 'soil is alive and it breathes',
                                          'roots sell sugar to the fungi', 'roots trade sugar'])
        self.assertEqual(code, 1)
        self.assertEqual(out.splitlines(), [
            'found\troots trade sugar for minerals',
            'ambiguous\tsoil is alive and it breathes',
            'not found\troots sell sugar to the fungi',
            'too short\troots trade sugar',
        ])

    def test_exit_zero_when_every_quote_is_found_from_a_quotes_file_and_stdin(self):
        with tempfile.TemporaryDirectory() as folder:
            quotes = Path(folder) / 'quotes.txt'
            quotes.write_text('Roots trade sugar for minerals\n\n  minerals with the fungi around them  \n', encoding='utf-8')
            code, out, _ = self.run_main(['-', '--quotes', str(quotes)],
                                         stdin='Roots trade sugar for minerals with the fungi around them.')
        self.assertEqual(code, 0)
        self.assertEqual(out.splitlines(), ['found\tRoots trade sugar for minerals', 'found\tminerals with the fungi around them'])

    def test_no_quotes_or_a_missing_file_is_a_usage_error(self):
        self.assertEqual(self.run_main(['-'], stdin='text')[0], 2)
        self.assertEqual(self.run_main(['/nonexistent/article.txt', 'a quote'])[0], 2)

    def test_runs_as_a_standalone_script_with_no_imports_beyond_the_standard_library(self):
        with tempfile.TemporaryDirectory() as folder:
            text = Path(folder) / 'article.txt'
            text.write_text('The drug worked better than anyone expected.', encoding='utf-8')
            result = subprocess.run([sys.executable, '-I', str(CHECKER_PATH), str(text), 'the drug worked better than anyone'],
                                    capture_output=True, text=True, cwd=folder)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, 'found\tthe drug worked better than anyone\n')


if __name__ == '__main__':
    unittest.main()
