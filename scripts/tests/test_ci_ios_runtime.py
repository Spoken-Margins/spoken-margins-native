"""main-t3 and branch-t3 test on iOS 26, the iOS the app targets, and never fall back to iOS 27 silently (#5221).

The hosted image ships iOS 27 only. scripts/ci-ios-runtime.sh downloads iOS 26.5 when no iOS 26 runtime is there,
tries 3 times, and fails the step if it still has none. Xcode installs it as a MobileAsset cryptex image, which the
12-16 hosted image's simdiskimaged keeps remounting under booted simulators (#6366), so the script then copies the
runtime bundle to a plain "Legacy Download" location, deletes the cryptex copies and restarts the simulator service. These tests run the real script against stand-in `xcrun`,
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
IOS26 = {'isAvailable': True, 'platform': 'iOS', 'version': '26.5', 'buildversion': '23F77'}


class InstallScriptTests(unittest.TestCase):
    CRYPTEX = """== Disk Images ==
-- iOS --
iOS 27.2 (24B8117) - FB175DD3-0A36-4CE1-BBB7-C48DE8B8D002
    State: Ready
    Image Kind: Patchable Cryptex Disk Image
    Bundle Path: /x/iOS 27.2.simruntime
iOS 26.5 (23F77) - 1B532B7F-19EC-43AA-BEE5-695F098CFB05
    State: Unusable - Cryptex Mount Preferred: Cryptex Mount Preferred
    Image Kind: Patchable Cryptex Disk Image
    Mount Path: {mount}
    Image Path: {image}
    Bundle Path: {bundle}
iOS 26.5 (23F77) - 1D2564FF-6C17-403C-8763-CDF1370865CD
    State: Ready
    Image Kind: Patchable Cryptex Disk Image
    Mount Path: {mount}
    Image Path: {image}
    Bundle Path: {bundle}
-- tvOS --
"""
    LEGACY = """== Disk Images ==
-- iOS --
iOS 26.5 (23F77) - 1214292F-3EC0-46FE-90C3-5DE7D38E4BB6
    State: Ready
    Image Kind: Legacy Download
    Bundle Path: {dest}
"""

    def run_script(self, runtimes, download_works=True, installs=True, fail_first=0, xcrun_works=True,
                   moves=True, listing=None):
        tmp = Path(tempfile.mkdtemp())
        state = tmp / 'runtimes.json'
        state.write_text(json.dumps({'runtimes': runtimes}))
        after = json.dumps({'runtimes': runtimes + ([IOS26] if installs else [])})
        (tmp / 'after.json').write_text(after)
        (tmp / 'calls').write_text('')
        mount = tmp / 'Volumes/iOS_23F77'
        rel = 'Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 26.5.simruntime'
        bundle = mount / rel
        image = tmp / 'asset/AssetData'
        image.parent.mkdir(parents=True)
        image.write_text('image')
        dest = tmp / 'Runtimes/iOS 26.5.simruntime'
        cryptex = self.CRYPTEX.format(bundle=bundle, mount=mount, image=image)
        (tmp / 'cryptex.txt').write_text(listing if listing is not None else cryptex)
        (tmp / 'legacy.txt').write_text(self.LEGACY.format(dest=dest) if moves else cryptex)
        xcrun = (f'#!/bin/bash\ncase "$1 $2 $3" in\n'
                 f'  "simctl runtime list") [ -f "{tmp}/deleted" ] && cat "{tmp}/legacy.txt" || cat "{tmp}/cryptex.txt" ;;\n'
                 f'  "simctl runtime delete") echo "xcrun simctl runtime delete $4" >> "{tmp}/calls"; touch "{tmp}/deleted" ;;\n'
                 f'  *) cat "{state}" ;;\nesac\n')
        stubs = {
            'xcrun': xcrun if xcrun_works else '#!/bin/bash\necho broken >&2\nexit 72\n',
            'xcodebuild': (f'#!/bin/bash\necho "xcodebuild $*" >> "{tmp}/calls"\n'
                           f'[ $(grep -c xcodebuild "{tmp}/calls") -le {fail_first} ] && exit 1\n'
                           + (f'cp "{tmp}/after.json" "{state}"\nexit 0\n' if download_works else 'exit 1\n')),
            'sleep': f'#!/bin/bash\necho "sleep $*" >> "{tmp}/calls"\n',
            'df': '#!/bin/bash\necho "/dev/disk 100G 50G 50G 50% /"\n',
            'sudo': (f'#!/bin/bash\ncase "$1" in ditto|killall|hdiutil) echo "sudo $1 $2" >> "{tmp}/calls" ;; esac\n'
                     '"$@"\n'),
            # The private attach: the bundle appears under -mountpoint only when the image copy is attached.
            'hdiutil': ('#!/bin/bash\n[ "$1" = attach ] || exit 0\nprev=""; for a in "$@"; do '
                        '[ "$prev" = -mountpoint ] && m=$a; prev=$a; done\n'
                        '[ -f "${@: -1}" ] || exit 1\n'
                        f'mkdir -p "$m/{rel}/Contents" && echo plist > "$m/{rel}/Contents/Info.plist"\n'),
            'ditto': '#!/bin/bash\ncp -R "$1" "$2"\n',
            'killall': '#!/bin/bash\nexit 0\n',
        }
        for name, body in stubs.items():
            (tmp / name).write_text(body)
            (tmp / name).chmod(0o755)
        self.tmp = tmp
        env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}', SM_SIM_RUNTIMES_DIR=str(tmp / 'Runtimes'),
                   RUNNER_TEMP=str(tmp))
        done = subprocess.run(['bash', str(SCRIPT), 'main-t3'], env=env, capture_output=True, text=True, timeout=60)
        self.copied = (dest / 'Contents/Info.plist').exists()
        return done, (tmp / 'calls').read_text().splitlines()

    def test_an_image_with_ios_26_downloads_nothing(self):
        done, calls = self.run_script([IOS27, IOS26])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls, [])
        self.assertIn('iOS 26.5 (23F77) is already on this image', done.stdout)

    def test_an_ios_27_image_downloads_ios_26_5(self):
        done, calls = self.run_script([IOS27])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(calls[0], 'xcodebuild -downloadPlatform iOS -buildVersion 26.5 -architectureVariant arm64')
        self.assertIn('Installed iOS 26.5 (23F77).', done.stdout)

    def test_a_downloaded_cryptex_runtime_is_moved_to_a_plain_bundle(self):
        # #6366: both cryptex registrations go, the bundle is copied first, and the simulator service restarts.
        done, calls = self.run_script([IOS27])
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertTrue(self.copied)
        # The registrations go and the service stops before the private attach, so nothing remounts the source.
        self.assertEqual(calls[1:], ['xcrun simctl runtime delete 1B532B7F-19EC-43AA-BEE5-695F098CFB05',
                                     'xcrun simctl runtime delete 1D2564FF-6C17-403C-8763-CDF1370865CD',
                                     'sudo killall -9',
                                     'sudo hdiutil attach',
                                     'sudo ditto ' + str(self.tmp) + '/ios-26-runtime/mnt/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 26.5.simruntime',
                                     'sudo hdiutil detach',
                                     'sudo killall -9', 'sleep 10'])
        self.assertIn('is held as a plain bundle', done.stdout)

    def test_an_unreadable_image_listing_after_the_download_fails_the_step(self):
        # A listing the parser can't read must not pass as "not a cryptex, nothing to move".
        done, calls = self.run_script([IOS27], listing='== Disk Images ==\n-- iOS --\n')
        self.assertEqual(done.returncode, 1)
        self.assertIn('shows no iOS 26 image', done.stdout)
        self.assertNotIn('sudo ditto', calls)

    def test_a_runtime_still_held_as_a_cryptex_after_the_move_fails_the_step(self):
        done, calls = self.run_script([IOS27], moves=False)
        self.assertEqual(done.returncode, 1)
        self.assertIn('is not one ready plain bundle', done.stdout)

    def test_a_failing_download_is_tried_three_times_then_fails_the_step(self):
        done, calls = self.run_script([IOS27], download_works=False)
        self.assertEqual(done.returncode, 1)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 3)
        self.assertEqual([c for c in calls if c.startswith('sleep')], ['sleep 30', 'sleep 60'])
        self.assertIn('::error title=main-t3 iOS::Could not install the iOS 26.5 simulator runtime after 3 tries',
                      done.stdout)

    def test_a_download_that_fails_once_then_works_passes(self):
        done, calls = self.run_script([IOS27], fail_first=1)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(sum(c.startswith('xcodebuild') for c in calls), 2)
        self.assertEqual([c for c in calls if c.startswith('sleep')], ['sleep 30', 'sleep 10'])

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
