"""main-t3 and branch-t3 test on iOS 26, the iOS the app targets, and never fall back to iOS 27 silently (#5221).

The hosted image ships iOS 27 only. scripts/ci-ios-runtime.sh downloads iOS 26.5 when no iOS 26 runtime is there,
tries 3 times, and fails the step if it still has none. These tests run the real script against stand-in `xcrun`,
`xcodebuild` and `sleep` commands, and read both workflows to check the install comes before the runtime choice.
"""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/ci-ios-runtime.sh'
IOS27 = {'isAvailable': True, 'platform': 'iOS', 'version': '27.2', 'buildversion': '25C5'}
IOS26 = {'isAvailable': True, 'platform': 'iOS', 'version': '26.5', 'buildversion': '23F77',
         'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-26-5',
         'supportedDeviceTypes': [{'identifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17',
                                   'productFamily': 'iPhone'}]}


# A stand-in `xcrun simctl`: lists the runtimes from a state file, records every create, delete and runtime delete,
# and refuses the first {refusals} creates the way the hosted Mac did ("Invalid runtime", exit 145).
XCRUN = '''#!/bin/bash
calls="{calls}"
case "$2 $3" in
  "list runtimes") [ "$4" = --json ] && cat "{state}"; exit 0 ;;
  "runtime list") [ "$4" = -j ] && echo '{{"1D15-RUNTIME": {{"runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-5"}}}}'; exit 0 ;;
  "runtime delete") echo "runtime delete $4" >> "$calls"; exit 0 ;;
esac
case "$2" in
  create) echo "create $3 $4 $5" >> "$calls"
          if [ $(grep -c '^create' "$calls") -le {refusals} ]; then echo "{message}" >&2; exit 145; fi
          echo PROBE-UDID ;;
  delete) echo "delete $3" >> "$calls" ;;
esac
'''


def probes(calls):
    return [c for c in calls if c.startswith(('create', 'delete', 'killall', 'runtime delete'))]


PROBE = ['create SM runtime probe com.apple.CoreSimulator.SimDeviceType.iPhone-17 '
         'com.apple.CoreSimulator.SimRuntime.iOS-26-5', 'delete PROBE-UDID']


class InstallScriptTests(unittest.TestCase):
    def run_script(self, runtimes, download_works=True, installs=True, fail_first=0, xcrun_works=True, refusals=0, other_failure=False):
        """`refusals`: how many `simctl create` probes refuse the runtime before one works (#5570)."""
        tmp = Path(tempfile.mkdtemp())
        state = tmp / 'runtimes.json'
        state.write_text(json.dumps({'runtimes': runtimes}))
        after = json.dumps({'runtimes': runtimes + ([IOS26] if installs else [])})
        (tmp / 'after.json').write_text(after)
        (tmp / 'calls').write_text('')
        stubs = {
            'xcrun': (XCRUN.format(state=state, calls=tmp / 'calls', refusals=refusals, message='No space left' if other_failure else 'Invalid runtime: $5') if xcrun_works
                      else '#!/bin/bash\necho broken >&2\nexit 72\n'),
            'killall': f'#!/bin/bash\necho "killall $*" >> "{tmp}/calls"\n',
            'xcodebuild': (f'#!/bin/bash\necho "xcodebuild $*" >> "{tmp}/calls"\n'
                           f'[ $(grep -c xcodebuild "{tmp}/calls") -le {fail_first} ] && exit 1\n'
                           + (f'cp "{tmp}/after.json" "{state}"\nexit 0\n' if download_works else 'exit 1\n')),
            'sleep': f'#!/bin/bash\necho "sleep $*" >> "{tmp}/calls"\n',
            'df': '#!/bin/bash\necho "/dev/disk 100G 50G 50G 50% /"\n',
        }
        for name, body in stubs.items():
            (tmp / name).write_text(body)
            (tmp / name).chmod(0o755)
        env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}')
        done = subprocess.run(['bash', str(SCRIPT), 'main-t3'], env=env, capture_output=True, text=True, timeout=60)
        return done, (tmp / 'calls').read_text().splitlines()

    def test_an_image_with_ios_26_downloads_nothing(self):
        done, calls = self.run_script([IOS27, IOS26])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls, PROBE)
        self.assertIn('iOS 26.5 (23F77) is already on this image', done.stdout)

    def test_an_ios_27_image_downloads_ios_26_5(self):
        done, calls = self.run_script([IOS27])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls, ['xcodebuild -downloadPlatform iOS -buildVersion 26.5 -architectureVariant arm64'] + PROBE)
        self.assertIn('Installed iOS 26.5 (23F77).', done.stdout)

    def test_a_failing_download_is_tried_three_times_then_fails_the_step(self):
        done, calls = self.run_script([IOS27], download_works=False)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 3)
        self.assertEqual([c for c in calls if c.startswith('sleep')], ['sleep 30', 'sleep 60'])
        self.assertIn('::error title=main-t3 iOS::Could not install a working iOS 26.5 simulator runtime after 3 tries',
                      done.stdout)

    def test_a_download_that_fails_once_then_works_passes(self):
        done, calls = self.run_script([IOS27], fail_first=1)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 2)
        self.assertEqual([c for c in calls if c.startswith('sleep')], ['sleep 30'])

    def test_a_broken_runtime_listing_fails_without_downloading(self):
        done, calls = self.run_script([IOS27, IOS26], xcrun_works=False)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(calls, [])
        self.assertIn('could not list the simulator runtimes', done.stdout)

    def test_a_download_that_leaves_no_ios_26_runtime_fails_the_step(self):
        done, calls = self.run_script([IOS27], installs=False)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 3)

    def test_an_unavailable_ios_26_runtime_does_not_count(self):
        done, calls = self.run_script([IOS27, dict(IOS26, isAvailable=False)], download_works=False)
        self.assertEqual(done.returncode, 1)

    def test_a_refused_runtime_gets_a_fresh_coresimulator_and_passes_on_the_second_probe(self):
        done, calls = self.run_script([IOS27], refusals=1)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(probes(calls), [PROBE[0], 'killall -9 com.apple.CoreSimulator.CoreSimulatorService'] + PROBE)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 1)
        self.assertIn('calls it invalid; restarting CoreSimulatorService', done.stdout)

    def test_a_runtime_refused_after_the_restart_is_deleted_and_downloaded_again(self):
        done, calls = self.run_script([IOS27], refusals=2)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 2)
        self.assertIn('runtime delete 1D15-RUNTIME', calls)
        self.assertEqual(probes(calls)[-2:], PROBE)

    def test_a_preinstalled_runtime_that_is_refused_is_replaced_by_a_download(self):
        done, calls = self.run_script([IOS27, IOS26], refusals=2)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertIn('runtime delete 1D15-RUNTIME', calls)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 1)
        self.assertNotIn('already on this image', done.stdout)

    def test_a_runtime_that_is_always_refused_fails_the_step_after_three_tries(self):
        done, calls = self.run_script([IOS27], refusals=99)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 3)
        self.assertIn('Could not install a working iOS 26.5 simulator runtime after 3 tries', done.stdout)

    def test_a_probe_that_fails_for_another_reason_restarts_and_deletes_nothing(self):
        done, calls = self.run_script([IOS27, IOS26], refusals=99, other_failure=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(probes(calls), [PROBE[0]])
        self.assertIn('failed for a reason other than an invalid runtime', done.stdout)

    def test_a_runtime_with_no_identifier_is_not_probed_and_not_deleted(self):
        bare = {k: v for k, v in IOS26.items() if k != 'identifier'}
        done, calls = self.run_script([IOS27, bare])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls, [])
        self.assertIn('so the runtime was not probed', done.stdout)


class WorkflowTests(unittest.TestCase):
    def test_both_t3_workflows_install_ios_26_before_choosing_the_runtime(self):
        for name in ('main-t3', 'branch-t3'):
            with self.subTest(name):
                text = (ROOT / f'.github/workflows/{name}.yml').read_text()
                install = text.index('- name: Install the iOS 26 simulator runtime')
                choose = text.index('- name: Lane folders, Xcode and the iOS runtime')
                self.assertLess(install, choose)
                # From the workflow's own commit, so an older commit under test still gets it.
                self.assertIn('git show "$GITHUB_SHA:scripts/ci-ios-runtime.sh"', text[install:choose])
                self.assertIn(f'ci-ios-runtime.sh" {name}', text[install:choose])
                runtime_step = text[choose:text.index('- name:', choose + 10)]
                self.assertNotIn('::warning', runtime_step)
                self.assertRegex(runtime_step, r'if \[ "\$major" != 26 \]; then\n *echo "::error[^\n]*\n *exit 1\n *fi')


if __name__ == '__main__':
    unittest.main()
