"""SessionKitCoreTests that skip unless an environment variable asks for them must be allowed skips (#6087).

On 2026-12-10 main-slow failed on 89fbbd2 with no failing test: its serial core run reported
`Unexpected skip: SessionKitCoreTests/TranscriptHandoffDrainTests/testARealGoogleDocsExportIsAddedAsADocument`. That test
(#2998) runs only with GOOGLE_DOC_EXPORT set, so it skips everywhere the suite runs, and verify-tests.py's reconcile
fails a skip that is not in CORE_ALLOWED_SKIPS. The parallel run's result file doesn't mark skips, so only the serial
fallback saw it. This scan finds every core test that skips on an environment variable and checks it is allowed, and
that every allowed name still names a test.
"""
import importlib.util
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / 'scripts'
CORE = ROOT / 'Packages' / 'SessionKit' / 'Tests' / 'SessionKitCoreTests'
sys.path.insert(0, str(SCRIPTS))

spec = importlib.util.spec_from_file_location('verification_for_core_env_skips', SCRIPTS / 'verify-tests.py')
verification = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verification)

CLASS = re.compile(r'^\s*(?:final\s+)?class\s+(\w+)\s*:\s*[^{]*\bXCTestCase\b', re.M)
FUNC = re.compile(r'^\s*(?:@\w+\s+)*(?:override\s+)?func\s+(\w+)\s*\(', re.M)
SKIP = re.compile(r'\bXCTSkip(?:If|Unless)?\s*\(')
# A skip's message that names an environment variable to set, as `NAME=` or "set NAME".
ENV_NAME = re.compile(r'XCTSkip(?:If|Unless)?\s*\([^\n]*(?:\b[A-Z][A-Z0-9_]{3,}=|\b[Ss]et\s+[A-Z][A-Z0-9_]{3,}\b)')


def functions(text):
    """(class name, function name, body) for each func, the body running to the next func or class."""
    marks = sorted([(m.start(), 'class', m.group(1)) for m in CLASS.finditer(text)]
                   + [(m.start(), 'func', m.group(1)) for m in FUNC.finditer(text)])
    current = None
    for index, (start, kind, name) in enumerate(marks):
        if kind == 'class':
            current = name
            continue
        end = marks[index + 1][0] if index + 1 < len(marks) else len(text)
        yield current, name, text[start:end]


def env_gated_tests(root=CORE):
    """Test identifiers whose own body skips on an environment variable."""
    found = set()
    for path in sorted(root.rglob('*.swift')):
        for cls, name, body in functions(path.read_text(errors='replace')):
            if not cls or not name.startswith('test') or not SKIP.search(body):
                continue
            if 'environment[' in body or ENV_NAME.search(body):
                found.add(f'SessionKitCoreTests/{cls}/{name}')
    return found


def core_test_names(root=CORE):
    names = set()
    for path in sorted(root.rglob('*.swift')):
        for cls, name, _ in functions(path.read_text(errors='replace')):
            if cls and name.startswith('test'):
                names.add(f'SessionKitCoreTests/{cls}/{name}')
    return names


class CoreEnvSkipsTests(unittest.TestCase):
    def test_every_env_gated_core_test_is_an_allowed_skip(self):
        gated = env_gated_tests()
        # The scan must keep finding the ones known on 2026-12-10, or it has stopped matching anything.
        self.assertTrue({
            'SessionKitCoreTests/TranscriptHandoffDrainTests/testARealGoogleDocsExportIsAddedAsADocument',
            'SessionKitCoreTests/TranscriptFixtureFilesTests/testWriteTheFixtureFilesForTheJourney',
            'SessionKitCoreTests/StoreReadMeterTests/testReadCostTableAtEveryScale',
        } <= gated, sorted(gated))
        missing = sorted(gated - set(verification.CORE_ALLOWED_SKIPS))
        self.assertEqual(missing, [], 'these core tests skip unless an environment variable is set, so they skip in '
                         'every CI run and fail it as "Unexpected skip": add them to MEASURE_ON_REQUEST_SKIPS in '
                         'scripts/verify-tests.py')

    def test_every_allowed_core_skip_still_names_a_test(self):
        stale = sorted(set(verification.CORE_ALLOWED_SKIPS) - core_test_names())
        self.assertEqual(stale, [], 'renamed or deleted: update CORE_ALLOWED_SKIPS in scripts/verify-tests.py')

    def test_the_scan_reads_a_skip_on_an_environment_variable(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, 'A.swift').write_text(
                'final class ATests: XCTestCase {\n'
                '    func testAsked() throws {\n'
                '        guard let p = ProcessInfo.processInfo.environment["X_PATH"] else { throw XCTSkip("no") }\n'
                '    }\n'
                '    func testNamed() throws {\n'
                '        guard big else { throw XCTSkip("Set BIG_TABLE=<file> to build it") }\n'
                '    }\n'
                '    func testBusyHost() throws {\n'
                '        try XCTSkipIf(late > 30, "the host ran late")\n'
                '    }\n'
                '    func testReadsEnvWithoutSkipping() {\n'
                '        _ = ProcessInfo.processInfo.environment["HOME"]\n'
                '    }\n'
                '}\n')
            self.assertEqual(env_gated_tests(Path(folder)),
                             {'SessionKitCoreTests/ATests/testAsked', 'SessionKitCoreTests/ATests/testNamed'})


if __name__ == '__main__':
    unittest.main()
