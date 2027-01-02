"""The per-PR Android compile check: PR 7001 added a SessionKit enum case the Android core did not handle, main stopped
compiling for Android, and nothing on the pull request built it."""
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from android_compile_scope import scope  # noqa: E402

CHECK = (ROOT / 'Android/scripts/compile-check.sh').read_text()
WORKFLOW = (ROOT / '.github/workflows/hosted-portable.yml').read_text()


class ScopeTests(unittest.TestCase):
    def test_table(self):
        for path, expected in [
            ('Packages/SessionKit/Sources/SessionKit/PasteIntake.swift', (True, False)),
            ('Packages/SessionKit/Package.swift', (True, False)),
            ('Packages/SessionKit/Linux/SQLite3/shim.h', (True, False)),
            ('Packages/SessionKit/Tests/SessionKitCoreTests/PasteIntakeTests.swift', (False, False)),
            ('Android/bridge/Sources/AndroidCore/Handlers/ImportHandlers.swift', (True, True)),
            ('Android/bridge/Package.swift', (True, True)),
            ('Android/bridge/Tests/AndroidCoreTests/SharingTests.swift', (True, False)),
            ('Contracts/fixtures/web-packets/web-voice.spokenmargins', (True, True)),
            ('Site/onboarding/catalog/v1/catalog.json', (True, True)),
            ('App/SharedResources/browserTextCapture.js', (False, True)),
            ('App/SpokenMarginsApp/Resources/Legal/Terms.txt', (False, True)),
            ('Contracts/docs/recovery-mvp.md', (False, False)),
            ('Android/core/data/src/test/kotlin/X.kt', (False, True)),
            ('Android/feature/margins/build.gradle.kts', (False, True)),
            ('Android/gradle/libs.versions.toml', (False, True)),
            ('Android/README.md', (False, False)),
            ('Android/scripts/compile-check.sh', (True, True)),
            ('Android/scripts/allowed-skips.txt', (True, True)),
            ('scripts/android_test_results.py', (True, True)),
            ('.github/workflows/hosted-portable.yml', (True, True)),
            ('App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate1AppModel.swift', (False, False)),
            ('docs/Android/notes.swift', (False, False)),
        ]:
            with self.subTest(path=path):
                self.assertEqual(scope([path]), expected)

    def test_no_list_runs_both(self):
        self.assertEqual(scope([]), (True, True))
        self.assertEqual(scope(['', ' ']), (True, True))

    def test_the_swift_is_the_one_the_app_is_built_with(self):
        version = (ROOT / 'Android/scripts/env.sh').read_text().split('SM_SWIFT_VERSION=')[1].split()[0]
        self.assertIn(f'swift:{version}-noble', WORKFLOW)

    def test_the_tools_are_the_ones_setup_installs(self):
        setup = (ROOT / 'Android/scripts/setup.sh').read_text()
        for wanted in (CHECK.split('TOOLS_ZIP=')[1].split()[0], 'platforms;android-37.2', 'build-tools;36.0.0'):
            self.assertIn(wanted, setup)

    def test_the_swift_half_runs_the_bridge_tests(self):
        swift = CHECK.split('  swift)')[1].split(';;')[0]
        self.assertIn('swift test --package-path "$ROOT/Android/bridge"', swift)

    def test_every_file_the_bridge_tests_read_runs_them(self):
        read = [name for source in (ROOT / 'Android/bridge/Tests').rglob('*.swift')
                for name in re.findall(r'appendingPathComponent\("((?:Contracts|Site|Packages)/[^"]+)"\)', source.read_text())]
        self.assertTrue(read)
        for name in read:
            path = ROOT / name
            with self.subTest(path=name):
                self.assertTrue(path.exists())
                self.assertTrue(scope([name + '/x' if path.is_dir() else name])[0])

    def test_every_iphone_file_a_module_packs_runs_the_kotlin_tests(self):
        packed = []
        for build in (ROOT / 'Android').glob('*/*/build.gradle.kts'):
            text = build.read_text()
            base = 'App/SpokenMarginsApp/Resources/'
            packed += [base + name for name in re.findall(r'(?:iPhone|appResources)\.resolve\("([^"]+)"\)', text)]
            packed += re.findall(r'repository\.resolve\("(App/[^"]+)"\)', text)
        self.assertGreaterEqual(len(packed), 8)
        for name in packed:
            path = ROOT / name
            with self.subTest(path=name):
                self.assertTrue(path.exists())
                self.assertTrue(scope([name + '/x' if path.is_dir() else name])[1])

    def test_the_required_job_runs_both_and_an_unknown_scope_runs_them(self):
        portable = WORKFLOW[WORKFLOW.index("name: 'hosted fast: portable'"):WORKFLOW.index("name: 'hosted fast: scope'")]
        for half, output in (('swift', 'android_core'), ('kotlin', 'android_app')):
            self.assertIn(f'compile-check.sh {half}', portable)
            self.assertIn(f"needs.scope.outputs.{output} != 'false'", portable)

    def test_the_kotlin_half_runs_every_test_against_a_core_it_built(self):
        kotlin = CHECK.split('  kotlin)')[1].split(';;')[0]
        order = ['swift build --package-path "$ROOT/Android/bridge" --product smcore', 'libsmcore.so"',
                 "-path '*/build/test-results' -prune -exec rm -rf", '--continue testDebugUnitTest || status=$?',
                 'android_test_results.py" "$ROOT/Android"', 'exit "$status"']
        self.assertEqual(order, sorted(order, key=kotlin.index))
        self.assertNotIn('checkKittenModel', kotlin)  # a Git LFS pointer must fail, not be stepped around

    def test_the_kotlin_step_has_the_voice_and_cannot_be_waved_through(self):
        portable = WORKFLOW[WORKFLOW.index("name: 'hosted fast: portable'"):WORKFLOW.index("name: 'hosted fast: scope'")]
        self.assertIn("git lfs pull --include='App/SpokenMarginsApp/Resources/Kitten/*'", portable)
        step = portable[portable.index('- name: The Android app compiles and its Kotlin tests pass'):]
        self.assertNotIn('continue-on-error', step[:step.index('- name: Record what was tested')])


if __name__ == '__main__':
    unittest.main()
