"""Hosted Macs get XcodeGen from its pinned release zip, not Homebrew (#5671).

`brew install xcodegen` stopped main-t3 on cec735d before any test (run 46850538209): "Homebrew's files could not be
checked inside the macOS sandbox". scripts/ci-xcodegen.sh downloads XcodeGen's release zip, checks its SHA-256, and
falls back to Homebrew (one retry) only when that fails. These tests run the real script against stand-in `curl`,
`brew` and `sleep` commands and a real zip, and read the workflows to check none still installs it with Homebrew.
"""
import hashlib
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/ci-xcodegen.sh'
WORKFLOWS = ('main-t3.yml', 'branch-t3.yml', 'hosted-integration.yml')


class XcodeGenScriptTests(unittest.TestCase):
    def run_script(self, curl_works=True, good_digest=True, brew_fails=0, already=False):
        tmp = Path(tempfile.mkdtemp())
        stubs = tmp / 'stubs'
        stubs.mkdir()
        zip_path = tmp / 'release.zip'
        with zipfile.ZipFile(zip_path, 'w') as z:
            info = zipfile.ZipInfo('xcodegen/bin/xcodegen')
            info.external_attr = 0o755 << 16
            z.writestr(info, '#!/bin/bash\necho "Version: 2.48.0"\n')
            z.writestr('xcodegen/share/xcodegen/SettingPresets/base.yml', '')
        digest = hashlib.sha256(zip_path.read_bytes()).hexdigest() if good_digest else '0' * 64
        calls = tmp / 'calls'
        calls.write_text('')
        out_arg = 'while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done'
        bodies = {
            'curl': (f'#!/bin/bash\necho "curl $*" >> "{calls}"\n{out_arg}\n'
                     + (f'cp "{zip_path}" "$out"\n' if curl_works else 'exit 22\n')),
            'brew': (f'#!/bin/bash\necho "brew $*" >> "{calls}"\n'
                     f'[ $(grep -c "^brew" "{calls}") -le {brew_fails} ] && exit 1\n'
                     f'printf \'#!/bin/bash\\necho "Version: brew"\\n\' > "{stubs}/xcodegen"; chmod +x "{stubs}/xcodegen"\n'),
            'sleep': f'#!/bin/bash\necho "sleep $*" >> "{calls}"\n',
        }
        if already:
            bodies['xcodegen'] = '#!/bin/bash\necho "Version: image"\n'
        for name, body in bodies.items():
            (stubs / name).write_text(body)
            (stubs / name).chmod(0o755)
        github_path = tmp / 'github_path'
        env = {'PATH': f'{stubs}:/usr/bin:/bin', 'RUNNER_TEMP': str(tmp), 'GITHUB_PATH': str(github_path),
               'SM_XCODEGEN_SHA256': hashlib.sha256(zip_path.read_bytes()).hexdigest() if good_digest else digest,
               'HOME': str(tmp)}
        if not good_digest:
            env['SM_XCODEGEN_SHA256'] = 'f' * 64
        done = subprocess.run(['bash', str(SCRIPT), 'main-t3'], env=env, capture_output=True, text=True, timeout=60)
        return done, calls.read_text().splitlines(), github_path.read_text() if github_path.exists() else ''

    def test_an_image_with_xcodegen_downloads_nothing(self):
        done, calls, path = self.run_script(already=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls, [])
        self.assertIn('Version: image', done.stdout)

    def test_the_pinned_release_zip_is_used_and_homebrew_is_never_touched(self):
        done, calls, path = self.run_script()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(len(calls), 1)
        self.assertIn('https://github.com/yonaskolb/XcodeGen/releases/download/2.48.0/xcodegen.zip', calls[0])
        self.assertFalse(any(c.startswith('brew') for c in calls))
        self.assertTrue(path.strip().endswith('/xcodegen/bin'), path)
        self.assertIn('Version: 2.48.0', done.stdout)
        self.assertIn('SHA-256 checked', done.stdout)

    def test_a_zip_with_the_wrong_digest_is_not_used(self):
        done, calls, path = self.run_script(good_digest=False)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertIn('not the pinned', done.stdout)
        self.assertEqual(path, '')  # never on the PATH
        self.assertEqual([c for c in calls if c.startswith('brew')], ['brew install xcodegen'])
        self.assertIn('Version: brew', done.stdout)

    def test_a_failed_download_falls_back_to_homebrew_with_one_retry(self):
        done, calls, _ = self.run_script(curl_works=False, brew_fails=1)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(sum(c.startswith('brew') for c in calls), 2)
        self.assertIn('brew install xcodegen failed (try 1 of 2)', done.stdout)

    def test_when_both_fail_the_step_fails_and_names_the_runner(self):
        done, calls, _ = self.run_script(curl_works=False, brew_fails=2)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(sum(c.startswith('brew') for c in calls), 2)
        self.assertIn('::error title=main-t3 XcodeGen::No XcodeGen', done.stdout)


class WorkflowTests(unittest.TestCase):
    def test_no_hosted_workflow_installs_xcodegen_with_homebrew(self):
        for name in WORKFLOWS:
            text = (ROOT / '.github/workflows' / name).read_text()
            self.assertNotIn('brew install xcodegen', text, name)
            self.assertIn('git show "$GITHUB_SHA:scripts/ci-xcodegen.sh"', text, name)

    def test_main_t3_installs_it_in_both_mac_jobs(self):
        text = (ROOT / '.github/workflows/main-t3.yml').read_text()
        self.assertEqual(text.count('bash "$RUNNER_TEMP/ci-xcodegen.sh" main-t3'), 2)


if __name__ == '__main__':
    unittest.main()
