"""scripts/phone-auto-install: the twice-daily build-and-install job (owner's ask, 2026-12-01).

Runs the real script in a scratch git repository with stand-ins for gh (main-t3's answer), phone-build (writes a
build folder) and xcrun (devicectl's device list and install), and checks what it built, installed and recorded.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'phone-auto-install'

FAKE_GH = '''#!/usr/bin/env python3
import json, os
green = os.environ.get('FAKE_GREEN', '')
nodes = [{'oid': green, 'status': {'t3': {'state': 'SUCCESS'}, 'launch': {'state': 'SUCCESS'}}}] if green else []
print(json.dumps({'data': {'repository': {'object': {'history': {'nodes': nodes}}}}}))
'''

FAKE_BUILD = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
phone = Path(os.environ['SM_PHONE_DIR'])
sha = sys.argv[sys.argv.index('--commit') + 1]
assert '--no-tests' in sys.argv
with open(phone / 'builds.log', 'a') as log:
    log.write(sha + '\\n')
if os.environ.get('FAKE_BUILD_RC'):
    raise SystemExit(int(os.environ['FAKE_BUILD_RC']))
folder = phone / ('build-' + sha[:7])
(folder / 'SpokenMarginsApp.app').mkdir(parents=True)
(folder / 'build.json').write_text(json.dumps({'sha': sha}))
latest = phone / 'latest'
if latest.is_symlink():
    latest.unlink()
latest.symlink_to(folder.name)
'''

FAKE_XCRUN = '''#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
phone = Path(os.environ['SM_PHONE_DIR'])
if args[:3] == ['devicectl', 'list', 'devices']:
    Path(args[args.index('--json-output') + 1]).write_text(os.environ['FAKE_DEVICES'])
elif args[:4] == ['devicectl', 'device', 'install', 'app']:
    with open(phone / 'installs.log', 'a') as log:
        log.write(args[args.index('--device') + 1] + ' ' + args[-1] + '\\n')
    raise SystemExit(int(os.environ.get('FAKE_INSTALL_RC', '0')))
'''


def device(identifier, name='Test iPhone', transport='localNetwork', paired='paired', platform='iOS',
           kind='iPhone', reality='physical'):
    return {'identifier': identifier, 'deviceProperties': {'name': name},
            'hardwareProperties': {'platform': platform, 'deviceType': kind, 'reality': reality},
            'connectionProperties': {'pairingState': paired, 'transportType': transport}}


class PhoneAutoInstallTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.repo, self.phone, self.bin = self.tmp / 'repo', self.tmp / 'phone', self.tmp / 'bin'
        for folder in (self.repo, self.phone, self.bin):
            folder.mkdir()
        for name, text in (('gh', FAKE_GH), ('phone-build', FAKE_BUILD), ('xcrun', FAKE_XCRUN)):
            path = self.bin / name
            path.write_text(text)
            path.chmod(0o755)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'test@example.com')
        self.git('config', 'user.name', 'Test')
        self.devices = [device('PHONE-1')]
        self.count = 0

    def tearDown(self):
        subprocess.run(['rm', '-rf', str(self.tmp)])

    def git(self, *args):
        return subprocess.run(['git', *args], cwd=self.repo, check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, path, text='x'):
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        self.count += 1
        target.write_text(f'{text} {self.count}')
        self.git('add', '-A')
        self.git('commit', '-q', '-m', f'change {path}')
        sha = self.git('rev-parse', 'HEAD')
        self.git('update-ref', 'refs/remotes/origin/main', sha)
        return sha

    def built(self, sha):
        """Puts a build of `sha` in the phone folder as latest, as an earlier run would have."""
        folder = self.phone / f'old-{sha[:7]}'
        (folder / 'SpokenMarginsApp.app').mkdir(parents=True)
        (folder / 'build.json').write_text(json.dumps({'sha': sha}))
        latest = self.phone / 'latest'
        if latest.is_symlink():
            latest.unlink()
        latest.symlink_to(folder.name)

    def run_job(self, green, **env):
        environment = {
            **os.environ, 'SM_PHONE_DIR': str(self.phone), 'SM_PHONE_REPO': str(self.repo),
            'SM_PHONE_GH': str(self.bin / 'gh'), 'SM_PHONE_XCRUN': str(self.bin / 'xcrun'),
            'SM_PHONE_BUILD': str(self.bin / 'phone-build'), 'SM_PHONE_NOTIFY': 'off', 'SM_PHONE_NO_FETCH': '1',
            'SM_TRUNK': 'main', 'FAKE_GREEN': green, 'FAKE_DEVICES': json.dumps({'result': {'devices': self.devices}}),
            **env}
        environment.pop('SM_PIN_CHECKOUT', None)
        done = subprocess.run([sys.executable, str(SCRIPT)], env=environment, capture_output=True, text=True,
                              timeout=120)
        return done.returncode, done.stdout + done.stderr

    def lines(self, name):
        path = self.phone / name
        return path.read_text().split('\n')[:-1] if path.exists() else []

    def installed(self):
        path = self.phone / 'installed.txt'
        return path.read_text().split()[0] if path.exists() else ''

    def test_first_run_builds_the_green_commit_and_installs_it_over_wifi(self):
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [green])
        self.assertEqual(len(self.lines('installs.log')), 1)
        self.assertTrue(self.lines('installs.log')[0].startswith('PHONE-1 '), out)
        self.assertEqual(self.installed(), green)
        self.assertIn('over Wi-Fi', out)

    def test_builds_the_newest_green_commit_not_the_tip(self):
        green = self.commit('App/Sources/A.swift')
        self.commit('App/Sources/B.swift')  # the tip, which main-t3 has not passed
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [green])
        self.assertEqual(self.installed(), green)

    def test_no_app_change_since_the_installed_build_does_nothing(self):
        old = self.commit('App/Sources/A.swift')
        self.built(old)
        (self.phone / 'installed.txt').write_text(f'{old} 2026-12-01T06:00:00 Test iPhone\n')
        green = self.commit('docs/notes.md')
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [])
        self.assertEqual(self.lines('installs.log'), [])
        self.assertIn('changes no app code', out)

    def test_each_app_path_counts_as_an_app_change(self):
        for path in ('App/X.swift', 'Packages/SessionKit/Y.swift', 'Contracts/fixtures/items/z.json',
                     'Config/PhoneBuild.xcconfig', 'Site/onboarding/catalog/v1/catalog.json', 'project.yml',
                     'SpokenMarginsNative.xcodeproj/project.pbxproj'):
            with self.subTest(path=path):
                old = self.commit('README.md', path)
                self.built(old)
                (self.phone / 'installed.txt').write_text(f'{old} 2026-12-01T06:00:00 Test iPhone\n')
                (self.phone / 'builds.log').unlink(missing_ok=True)
                green = self.commit(path)
                code, out = self.run_job(green)
                self.assertEqual(code, 0, out)
                self.assertEqual(self.lines('builds.log'), [green], out)
                self.assertEqual(self.installed(), green)

    def test_a_build_that_never_reached_the_phone_is_installed_without_a_new_build(self):
        old = self.commit('App/Sources/A.swift')
        self.built(old)
        (self.phone / 'installed.txt').write_text('0' * 40 + ' 2026-11-01T06:00:00 Test iPhone\n')
        green = self.commit('docs/notes.md')
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [])
        self.assertEqual(len(self.lines('installs.log')), 1)
        self.assertEqual(self.installed(), old)

    def test_an_older_green_commit_never_replaces_a_newer_build(self):
        green = self.commit('App/Sources/A.swift')
        newer = self.commit('App/Sources/B.swift')
        self.built(newer)
        (self.phone / 'installed.txt').write_text(f'{newer} 2026-12-01T06:00:00 Test iPhone\n')
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [])
        self.assertEqual(self.lines('installs.log'), [])
        self.assertIn('older than the last build', out)

    def test_no_green_commit_builds_nothing(self):
        self.commit('App/Sources/A.swift')
        code, out = self.run_job('')
        self.assertEqual(code, 0, out)
        self.assertEqual(self.lines('builds.log'), [])

    def test_a_failed_build_installs_nothing(self):
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green, FAKE_BUILD_RC='1')
        self.assertEqual(code, 1, out)
        self.assertEqual(self.lines('installs.log'), [])
        self.assertEqual(self.installed(), '')

    def test_a_skipped_build_says_try_later(self):
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green, FAKE_BUILD_RC='75')
        self.assertEqual(code, 75, out)
        self.assertEqual(self.lines('installs.log'), [])

    def test_a_failed_install_leaves_installed_txt_alone(self):
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green, FAKE_INSTALL_RC='1')
        self.assertEqual(code, 1, out)
        self.assertEqual(self.installed(), '')

    def test_two_iphones_installs_on_neither(self):
        self.devices = [device('PHONE-1'), device('PHONE-2', name='Other iPhone')]
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green)
        self.assertEqual(code, 1, out)
        self.assertEqual(self.lines('installs.log'), [])

    def test_simulators_watches_ipads_and_unpaired_phones_are_ignored(self):
        self.devices = [device('SIM', reality='simulated'), device('WATCH', platform='watchOS', kind='appleWatch'),
                        device('IPAD', kind='iPad'), device('NEW', paired='unpaired'), device('PHONE-1')]
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green)
        self.assertEqual(code, 0, out)
        self.assertTrue(self.lines('installs.log')[0].startswith('PHONE-1 '), out)

    def test_no_paired_iphone_fails_loudly(self):
        self.devices = []
        green = self.commit('App/Sources/A.swift')
        code, out = self.run_job(green)
        self.assertEqual(code, 1, out)
        self.assertIn('no paired iPhone', out)


if __name__ == '__main__':
    unittest.main()
