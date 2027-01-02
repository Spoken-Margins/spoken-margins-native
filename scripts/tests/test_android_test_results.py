"""#7259: Gradle is green when a Kotlin test skips or never runs, so the Android check reads the results itself."""
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from android_test_results import allowed, declared, modules, problems  # noqa: E402

SOURCE = '''class ATest {
    // @Test fun inAComment() {}
    /* @Test fun inABlock() {} */
    @Test fun one() {}
    @org.junit.Test fun two() {}
}
'''


class Results(unittest.TestCase):
    def tree(self, cases=('one', 'two'), inside='', allow=''):
        """An Android folder with one module of two tests, and a result file holding <cases>."""
        root = Path(tempfile.mkdtemp())
        self.addCleanup(__import__('shutil').rmtree, root)
        files = {'core/a/build.gradle.kts': '', 'core/a/src/test/kotlin/ATest.kt': SOURCE,
                 'core/untested/build.gradle.kts': '', 'scripts/allowed-skips.txt': f'# why\n{allow}\n'}
        if cases is not None:
            body = ''.join(f'<testcase classname="p.ATest" name="{c}">{inside if c == "two" else ""}</testcase>'
                           for c in cases)
            files['core/a/build/test-results/testDebugUnitTest/TEST-p.ATest.xml'] = f'<testsuite>{body}</testsuite>'
        for name, text in files.items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(text)
        return root

    def test_all_ran(self):
        self.assertEqual(problems(self.tree()), ([], 2, 0))

    def test_a_failure_or_error_fails(self):
        for inside in ('<failure/>', '<error/>'):
            self.assertEqual(problems(self.tree(inside=inside))[0], ['failed: p.ATest#two'])

    def test_a_skip_fails_unless_it_is_listed(self):
        self.assertEqual(problems(self.tree(inside='<skipped/>'))[0],
                         ['skipped, and not in allowed-skips.txt: p.ATest#two'])
        self.assertEqual(problems(self.tree(inside='<skipped/>', allow='p.ATest#two')), ([], 1, 1))

    def test_tests_that_never_ran_fail(self):
        for cases in (None, (), ('one',)):
            with self.subTest(cases=cases):
                self.assertTrue(problems(self.tree(cases=cases))[0])

    def test_no_module_found_fails(self):
        root = self.tree()
        (root / 'core/a/src/test/kotlin/ATest.kt').unlink()
        self.assertTrue(problems(root)[0])


class TheRealTree(unittest.TestCase):
    def test_every_listed_skip_is_a_test_that_exists(self):
        android = ROOT / 'Android'
        for entry in allowed(android):
            classname, test = entry.split('#')
            sources = list(android.rglob(classname.rsplit('.', 1)[1] + '.kt'))
            with self.subTest(entry=entry):
                self.assertEqual(len(sources), 1)
                self.assertIn(f'fun {test}(', sources[0].read_text())

    def test_the_modules_are_found(self):
        self.assertGreaterEqual(len(modules(ROOT / 'Android')), 18)
        self.assertGreater(sum(map(declared, modules(ROOT / 'Android'))), 600)


if __name__ == '__main__':
    unittest.main()
