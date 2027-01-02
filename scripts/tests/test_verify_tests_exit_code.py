"""The exit code of verify-tests.py is what every CI step and the lane read.

A plan whose step raised must make main() return 1 and leave a manifest that says
'failed_or_incomplete'. Before this file no test called main() with a failing step, so
"return 0" in the failure branch passed every suite.
"""
import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_verification as base  # noqa: E402  (it loads the script; loading it here by name would make this file
#                                   look like a scan of the Swift tree to scripts/swift_scan_tests.py)

verification = base.verification


class AFailedPlanExitsNonZeroTests(unittest.TestCase):
    def run_main(self, plan, step, error):
        with tempfile.TemporaryDirectory() as temporary, \
                patch.object(verification, 'ROOT', Path(temporary)), \
                patch.object(verification, 'validate', return_value=[]), \
                patch.object(verification, 'input_identity', return_value='inputs'), \
                patch.object(verification.sm_build_cache, 'ensure_links'), \
                patch.object(verification, 'Run') as factory, \
                patch.object(sys, 'argv', ['verify-tests', '--plan', plan]), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            run = factory.return_value
            run.manifest = {'input_sha256': 'inputs'}
            run.output = Path(temporary) / 'out'
            if error is not None:
                getattr(run, step).side_effect = error
            code = verification.main()
            return code, run

    def test_a_fast_plan_whose_step_failed_exits_1(self):
        code, run = self.run_main('fast-portable', 'fast', RuntimeError('runner-tests failed'))
        self.assertEqual(code, 1)
        self.assertEqual(run.manifest['status'], 'failed_or_incomplete')
        self.assertEqual(run.manifest['error'], 'runner-tests failed')
        run.save.assert_called()

    def test_an_app_plan_whose_xcode_step_failed_exits_1(self):
        code, run = self.run_main('app', 'xcode', RuntimeError('xcodebuild failed'))
        self.assertEqual(code, 1)
        self.assertEqual(run.manifest['status'], 'failed_or_incomplete')

    def test_a_child_process_error_exits_1(self):
        code, run = self.run_main('fast-portable', 'fast', subprocess.CalledProcessError(2, ['swift', 'test']))
        self.assertEqual(code, 1)
        self.assertEqual(run.manifest['status'], 'failed_or_incomplete')

    def test_inputs_that_changed_during_the_run_exit_1(self):
        with tempfile.TemporaryDirectory() as temporary, \
                patch.object(verification, 'ROOT', Path(temporary)), \
                patch.object(verification, 'validate', return_value=[]), \
                patch.object(verification, 'input_identity', return_value='inputs after an edit'), \
                patch.object(verification.sm_build_cache, 'ensure_links'), \
                patch.object(verification, 'Run') as factory, \
                patch.object(sys, 'argv', ['verify-tests', '--plan', 'fast-portable']), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            run = factory.return_value
            run.manifest = {'input_sha256': 'inputs'}
            run.output = Path(temporary) / 'out'
            self.assertEqual(verification.main(), 1)
            self.assertEqual(run.manifest['status'], 'failed_or_incomplete')

    def test_a_plan_that_passed_exits_0(self):
        code, run = self.run_main('fast-portable', 'fast', None)
        self.assertEqual(code, 0)
        self.assertNotEqual(run.manifest['status'], 'failed_or_incomplete')


if __name__ == '__main__':
    unittest.main()
