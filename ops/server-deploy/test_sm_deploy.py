"""Host tests for the server deploy tool (#4866, #5403). Run: python3 -m unittest ops/server-deploy/test_sm_deploy.py"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.parse
from pathlib import Path

HERE = Path(__file__).parent
REPO = HERE.parent.parent
sys.path.insert(0, str(HERE))
import sm_deploy as d  # noqa: E402

SHA = 'a' * 40


class FakeGitHub:
    """Serves the compare, tree and raw URLs from tables. `files` is {repo path: bytes}."""

    def __init__(self, files, compare=None, truncated=False, extra_tree=()):
        self.files = files
        self.compare = compare or {'status': 'ahead', 'behind_by': 0}
        self.truncated = truncated
        self.extra_tree = list(extra_tree)
        self.urls = []

    def __call__(self, url, limit=d.MAX_FILE):
        self.urls.append(url)
        if '/compare/' in url:
            return json.dumps(self.compare).encode()
        if '/git/trees/' in url:
            tree = [{'path': p, 'type': 'blob'} for p in [*self.files, *self.extra_tree]]
            return json.dumps({'truncated': self.truncated, 'tree': tree}).encode()
        path = url.split(f'/{SHA}/', 1)[1]
        return self.files[urllib.parse.unquote(path)]


class Systemctl:
    def __init__(self, enabled=()):
        self.enabled, self.calls = set(enabled), []

    def __call__(self, cmd, **_):
        self.calls.append(cmd[1:])
        out = ''
        if cmd[1] == 'is-enabled':
            out = 'enabled\n' if cmd[2] in self.enabled else 'disabled\n'
        return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr='')


def table_files(target):
    spec = d.TARGETS[target]
    files = {src: f'content of {src}'.encode() for src, _dest, _mode in spec['files']}
    for src, _dest in spec['trees']:
        files[f'{src}/licenses/a.txt'] = b'licence'
        files[f'{src}/sources.json'] = b'{}'
    return files


class Base(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.logs = []
        self._log = d.log
        d.log = self.logs.append
        self.addCleanup(setattr, d, 'log', self._log)

    def deployer(self, files, systemctl=None, **kw):
        self.gh = FakeGitHub(files, **kw)
        self.sc = systemctl or Systemctl()
        return d.Deployer(get=self.gh, run=self.sc, root=self.root)


class ArgumentTests(unittest.TestCase):
    def test_accepts_class_target_and_sha(self):
        self.assertEqual(d.parse_args(['--key', 'tools', 'dial', SHA]), ('tools', 'dial', SHA, False))
        self.assertEqual(d.parse_args(['--key', 'tools', 'dial', SHA, '--dry-run']), ('tools', 'dial', SHA, True))

    def test_each_class_allows_only_its_targets(self):
        for target in d.TOOLS:
            d.parse_args(['--key', 'tools', target, SHA])
            with self.assertRaises(d.Refused, msg=target):
                d.parse_args(['--key', 'server', target, SHA])
        for target in ('smserver', 'switch:replies:on', 'switch:replies:off'):
            self.assertEqual(d.parse_args(['--key', 'server', target, SHA]), ('server', target, SHA, False))
            self.assertEqual(d.parse_args(['--key', 'server', target, SHA, '--dry-run'])[3], True)
        for target in ('switch:replies:on', 'switch:replies:off'):
            with self.assertRaises(d.Refused, msg=target):
                d.parse_args(['--key', 'tools', target, SHA, '--dry-run'])

    def test_the_tools_key_may_only_dry_run_smserver(self):
        with self.assertRaises(d.Refused):
            d.parse_args(['--key', 'tools', 'smserver', SHA])
        self.assertEqual(d.parse_args(['--key', 'tools', 'smserver', SHA, '--dry-run']), ('tools', 'smserver', SHA, True))

    def test_a_caller_cannot_pick_its_own_class(self):
        # sm-deploy-ssh puts the key's class first, so these are what a tools-key caller's words turn into.
        for argv in (['--key', 'tools', '--key', 'server', 'smserver', SHA],
                     ['--key', 'tools', 'smserver', SHA, '--key', 'server'],
                     ['--key', 'tools', '--key', 'server', 'smserver'],
                     ['--dry-run', '--key', 'server', 'smserver', SHA],
                     ['--key', 'tools', 'smserver', '--dry-run', SHA]):
            with self.assertRaises(d.Refused, msg=argv):
                d.parse_args(argv)

    def test_refuses_everything_else(self):
        for argv in ([], ['dial'], ['dial', SHA], ['dial', SHA, 'x'], ['--key', 'tools', 'dial'],
                     ['--key', 'tools', 'nope', SHA], ['--key', 'tools', 'dial', 'A' * 40],
                     ['--key', 'tools', 'dial', 'a' * 39], ['--key', 'tools', 'dial', 'a' * 41],
                     ['--key', 'tools', 'dial', SHA[:-1] + ';'], ['--key', 'tools', 'dial', '../../etc/passwd'],
                     ['--key', 'tools', 'dial', SHA + '\n'], ['--key', 'tools', 'backstop', 'main'], ['-h'],
                     ['--key', 'root', 'dial', SHA], ['--key', '', 'dial', SHA], ['--key', 'tools', 'dial', SHA, '-n'],
                     ['--key', 'tools', 'dial', SHA, '--dry-run', '--dry-run'],
                     ['--key', 'server', 'switch:links:on', SHA], ['--key', 'server', 'switch:replies:maybe', SHA],
                     ['--key', 'server', 'switch:replies', SHA], ['--key', 'server', 'smserver', SHA[:7]],
                     ['--key', 'server', 'rollback', SHA]):
            with self.assertRaises(d.Refused, msg=argv):
                d.parse_args(argv)

    def test_main_returns_2_for_refused(self):
        self.assertEqual(d.main(['rm', '-rf']), 2)
        self.assertEqual(d.main(['backstop', SHA]), 2, 'an old wrapper with no --key is refused')


class DeployTests(Base):
    def test_backstop_installs_files_and_modes(self):
        files = table_files('backstop')
        self.deployer(files).deploy('backstop', SHA)
        script = Path(self.root, 'opt/sm-dispatch/sm_dispatch_backstop.py')
        self.assertEqual(script.read_bytes(), files['ops/dispatch-backstop/sm_dispatch_backstop.py'])
        self.assertEqual(script.stat().st_mode & 0o777, 0o755)
        unit = Path(self.root, 'etc/systemd/system/sm-dispatch-backstop.timer')
        self.assertEqual(unit.stat().st_mode & 0o777, 0o644)

    def test_refuses_a_sha_that_is_not_on_main(self):
        for compare in ({'status': 'diverged', 'behind_by': 3}, {'status': 'behind', 'behind_by': 2},
                        {'status': 'ahead', 'behind_by': 1}, {'message': 'Not Found'}):
            dep = self.deployer(table_files('dial'), compare=compare)
            with self.assertRaises(d.Refused):
                dep.deploy('dial', SHA)
            self.assertFalse(Path(self.root, 'opt').exists())
            self.assertFalse([u for u in self.gh.urls if 'raw.githubusercontent' in u], 'fetched files before the main check')

    def test_identical_to_main_is_allowed(self):
        self.deployer(table_files('dial'), compare={'status': 'identical', 'behind_by': 0}).deploy('dial', SHA)

    def test_second_run_reports_unchanged_and_does_not_reload(self):
        files = table_files('bandwidth')
        self.deployer(files).deploy('bandwidth', SHA)
        sc = Systemctl(enabled=['sm-bandwidth.timer'])
        self.logs.clear()
        self.deployer(files, systemctl=sc).deploy('bandwidth', SHA)
        self.assertTrue(all(line.startswith('unchanged') or 'left as it was' in line or line.startswith('deployed')
                            for line in self.logs), self.logs)
        self.assertNotIn(['daemon-reload'], sc.calls)

    def test_changed_unit_reloads_and_restarts_only_an_enabled_timer(self):
        files = table_files('dial')
        sc = Systemctl(enabled=['sm-dial-gate.timer'])
        self.deployer(files, systemctl=sc).deploy('dial', SHA)
        self.assertIn(['daemon-reload'], sc.calls)
        self.assertIn(['restart', 'sm-dial-gate.timer'], sc.calls)

    def test_never_enables_or_starts_a_disabled_timer(self):
        sc = Systemctl()
        self.deployer(table_files('voice-catalog'), systemctl=sc).deploy('voice-catalog', SHA)
        verbs = {call[0] for call in sc.calls}
        self.assertEqual(verbs, {'daemon-reload', 'is-enabled'})

    def test_script_only_change_does_not_reload(self):
        files = table_files('dial')
        self.deployer(files).deploy('dial', SHA)
        files['ops/dial/dial_gate.py'] = b'new'
        sc = Systemctl(enabled=['sm-dial-gate.timer'])
        self.deployer(files, systemctl=sc).deploy('dial', SHA)
        self.assertNotIn(['daemon-reload'], sc.calls)
        self.assertEqual(Path(self.root, 'opt/sm-dial/dial_gate.py').read_bytes(), b'new')

    def test_a_failed_systemctl_fails_the_deploy(self):
        def failing(cmd, **_):
            return subprocess.CompletedProcess(cmd, 1 if cmd[1] == 'daemon-reload' else 0, stdout='', stderr='boom')
        with self.assertRaises(RuntimeError):
            self.deployer(table_files('dial'), systemctl=failing).deploy('dial', SHA)

    def test_a_failed_tree_swap_puts_the_old_tree_back(self):
        tree = Path(self.root, 'opt/sm-voice-catalog/Contracts/voice-models')
        tree.mkdir(parents=True)
        (tree / 'keep.txt').write_text('old')
        real = os.rename
        def flaky(src, dst):
            if str(src).endswith('.sm-deploy-new'):
                raise OSError('boom')
            return real(src, dst)
        os.rename = flaky
        self.addCleanup(setattr, os, 'rename', real)
        with self.assertRaises(OSError):
            self.deployer(table_files('voice-catalog')).deploy('voice-catalog', SHA)
        self.assertEqual((tree / 'keep.txt').read_text(), 'old')

    def test_a_failed_fetch_leaves_the_old_file(self):
        files = table_files('dial')
        self.deployer(files).deploy('dial', SHA)
        before = Path(self.root, 'opt/sm-dial/dial_gate.py').read_bytes()
        files2 = dict(files)
        files2['ops/dial/dial_gate.py'] = b'new'
        del files2['ops/dial/sm-dial-gate.timer']
        with self.assertRaises(KeyError):
            self.deployer(files2).deploy('dial', SHA)
        self.assertEqual(Path(self.root, 'opt/sm-dial/dial_gate.py').read_bytes(), before)

    def test_voice_catalog_tree_is_replaced_whole(self):
        files = table_files('voice-catalog')
        tree = Path(self.root, 'opt/sm-voice-catalog/Contracts/voice-models')
        tree.mkdir(parents=True)
        (tree / 'stale.txt').write_text('old')
        self.deployer(files).deploy('voice-catalog', SHA)
        self.assertFalse((tree / 'stale.txt').exists())
        self.assertEqual((tree / 'licenses/a.txt').read_bytes(), b'licence')
        self.assertEqual(sorted(p.name for p in tree.parent.iterdir()), ['voice-models'])

    def test_tree_with_dotdot_or_truncated_is_refused(self):
        files = table_files('voice-catalog')
        with self.assertRaises(d.Refused):
            self.deployer(files, extra_tree=['Contracts/voice-models/../../etc/x']).deploy('voice-catalog', SHA)
        with self.assertRaises(d.Refused):
            self.deployer(files, truncated=True).deploy('voice-catalog', SHA)
        self.assertFalse(Path(self.root, 'opt').exists())

    def test_other_folders_in_the_tree_are_ignored(self):
        files = table_files('voice-catalog')
        dep = self.deployer(files, extra_tree=['Contracts/voice-models-other/x', 'scripts/other.py'])
        paths = dep.tree_files(SHA, 'Contracts/voice-models')
        self.assertTrue(all(p.startswith('Contracts/voice-models/') for p in paths))


class ChangedTargetsTests(unittest.TestCase):
    def test_maps_files_to_targets(self):
        self.assertEqual(d.targets_for(['ops/dial/dial_gate.py']), ['dial'])
        self.assertEqual(d.targets_for(['Contracts/voice-models/licenses/x.txt', 'ops/bandwidth/sm-bandwidth.timer']),
                         ['bandwidth', 'voice-catalog'])
        self.assertEqual(d.targets_for(['README.md', 'ops/dial/README.md', 'ops/dial/deploy.sh']), [])
        self.assertEqual(d.targets_for(['research/B4/server/internal/api/api.go']), ['smserver'])
        self.assertEqual(d.targets_for(['research/B4/deploy/smserver.service']), ['smserver'])
        self.assertEqual(d.targets_for(['research/B4/deploy/journald@smserver.conf']), ['smserver'])
        self.assertEqual(d.targets_for(['research/B4/deploy/deploy.sh', 'research/B4/server-notes.md']), [])


class RepoDriftTests(unittest.TestCase):
    """The table, the workflow's triggers and the older deploy.sh scripts must describe the same files."""

    def test_every_source_exists_and_matches_its_deploy_script(self):
        script_of = {'backstop': 'ops/dispatch-backstop/deploy.sh', 'dial': 'ops/dial/deploy.sh',
                     'bandwidth': 'ops/bandwidth/deploy.sh', 'voice-catalog': 'ops/voice-catalog/deploy.sh'}
        self.assertEqual(sorted(script_of), sorted(d.TOOLS))
        for name in d.TOOLS:
            spec = d.TARGETS[name]
            text = (REPO / script_of[name]).read_text()
            for src, dest, _mode in spec['files']:
                self.assertTrue((REPO / src).is_file(), src)
                folder = dest.rsplit('/', 1)[0]
                self.assertTrue(folder.startswith('/opt/') or folder == d.SYSTEMD, dest)
                self.assertIn(os.path.basename(dest), text, f'{dest} not in {script_of[name]}')
            for src, dest in spec['trees']:
                self.assertTrue((REPO / src).is_dir(), src)
                self.assertIn(dest.replace('/opt/sm-voice-catalog/', ''), text)

    def test_workflow_triggers_cover_every_source(self):
        workflow = (REPO / '.github/workflows/server-deploy.yml').read_text()
        paths = re.findall(r"^      - '([^']+)'$", workflow.split('workflow_dispatch:')[0], re.M)
        covered = set()
        for name in d.TOOLS:
            spec = d.TARGETS[name]
            for src, _dest, _mode in spec['files']:
                self.assertIn(src, paths, f'{src} would not trigger a deploy')
                covered.add(src)
            for src, _dest in spec['trees']:
                self.assertIn(src + '/**', paths)
                covered.add(src + '/**')
        self.assertEqual(sorted(paths), sorted(covered), 'a trigger path names no deploy source')
        options = re.search(r'options: \[all, ([^\]]+)\]', workflow).group(1).split(', ')
        self.assertEqual(options, d.TOOLS)
        self.assertIn('all="backstop dial bandwidth voice-catalog"', workflow)
        self.assertNotIn('compare/', workflow)

    def test_workflow_never_prints_the_key_and_uses_the_environment(self):
        workflow = (REPO / '.github/workflows/server-deploy.yml').read_text()
        self.assertIn('environment: server-deploy', workflow)
        self.assertNotIn('set -x', workflow)
        self.assertIn('StrictHostKeyChecking=yes', workflow)
        self.assertIn("github.ref == 'refs/heads/main'", workflow)
        self.assertNotIn('pull_request', workflow.split('permissions:')[0].split('on:')[1])

    def test_shell_files_parse_and_the_sudoers_line_is_exact(self):
        for name in ('sm-deploy-ssh', 'bootstrap-root.sh', 'install-on-server.sh'):
            subprocess.run(['sh', '-n', str(HERE / name)], check=True)
        self.assertEqual((HERE / 'sm-deploy.sudoers').read_text(), 'smci ALL=(root) NOPASSWD: /usr/local/sbin/sm-deploy\n')
        visudo = shutil.which('visudo')
        if visudo:
            result = subprocess.run([visudo, '-cf', str(HERE / 'sm-deploy.sudoers')], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def one_key_snippet(self):
        lines = (HERE / 'bootstrap-root.sh').read_text().splitlines()
        first = next(i for i, l in enumerate(lines) if l.startswith('key_line='))
        last = next(i for i, l in enumerate(lines) if i > first and l == '}')
        return '\n'.join(lines[first:last + 1])

    def test_bootstrap_accepts_one_commented_key_line_and_refuses_more(self):
        snippet = self.one_key_snippet()
        self.assertIn('exactly one public key line', snippet)
        for text, ok in (('ssh-ed25519 AAAAC3Nza sm-deploy github-actions\n', True), ('ssh-ed25519 AAAAC3Nza\n', True),
                         ('ssh-ed25519 AAAA x\nssh-ed25519 BBBB y\n', False), ('command="x" ssh-ed25519 AAAA x\n', False),
                         ('', False)):
            with tempfile.TemporaryDirectory() as folder:
                Path(folder, 'server_key.pub').write_text(text)
                result = subprocess.run(['sh', '-c', snippet + '\none_key "$1/server_key.pub"', 'sh', folder],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode == 0, ok, text)

    def test_bootstrap_reuses_the_tools_key_from_either_line_format(self):
        line = next(l for l in (HERE / 'bootstrap-root.sh').read_text().splitlines() if "sed -n -E 's/^command=" in l)
        expr = re.search(r"sed -n -E '([^']+)'", line).group(1)
        lines = ('command="/usr/local/sbin/sm-deploy-ssh",restrict ssh-ed25519 OLD old\n'
                 'command="/usr/local/sbin/sm-deploy-ssh tools",restrict ssh-ed25519 TOOLS t\n'
                 'command="/usr/local/sbin/sm-deploy-ssh server",restrict ssh-ed25519 SERVER s\n')
        out = subprocess.run(['sed', '-n', '-E', expr], input=lines, capture_output=True, text=True, check=True).stdout
        self.assertEqual(out.splitlines(), ['ssh-ed25519 OLD old', 'ssh-ed25519 TOOLS t'])
        server = next(l for l in (HERE / 'bootstrap-root.sh').read_text().splitlines()
                      if "sed -n -E 's/^command=" in l and 'ssh server' in l)
        expr = re.search(r"sed -n -E '([^']+)'", server).group(1)
        out = subprocess.run(['sed', '-n', '-E', expr], input=lines, capture_output=True, text=True, check=True).stdout
        self.assertEqual(out.splitlines(), ['ssh-ed25519 SERVER s'])

    def test_bootstrap_installs_both_key_lines_and_ends_with_the_dry_run(self):
        text = (HERE / 'bootstrap-root.sh').read_text()
        self.assertIn('command="/usr/local/sbin/sm-deploy-ssh tools",restrict', text)
        self.assertIn('command="/usr/local/sbin/sm-deploy-ssh server",restrict', text)
        self.assertIn('/usr/local/sbin/sm-deploy --key tools backstop "$sha"', text)
        self.assertIn('/usr/local/sbin/sm-deploy --key server smserver "$sha" --dry-run\n', text)
        # The web server rules are applied only by a hand install that keeps the server key (#7025).
        self.assertIn('if [ "$keep_server" = 1 ]; then', text)
        self.assertLess(text.index('if [ "$keep_server" = 1 ]'), text.index('sm-deploy --key server caddy "$sha"'))
        self.assertIn('the tools and server keys must differ', text)
        lines = text.splitlines()
        tool = next(i for i, l in enumerate(lines) if '/usr/local/sbin/sm-deploy-ssh' in l and l.startswith('install '))
        self.assertTrue(lines[tool + 1].startswith('install ') and lines[tool + 1].endswith('/home/smci/.ssh/authorized_keys'),
                        'the wrapper and the key lines are replaced back to back')
        self.assertLess(text.index('useradd --system --home-dir /var/lib/smbuild'), text.index('sm-deploy.sudoers" /etc/sudoers.d'))

    def test_go_pin_matches_go_mod_and_is_a_real_hash(self):
        text = (HERE / 'bootstrap-root.sh').read_text()
        pinned = re.search(r'^go_version=(\S+)$', text, re.M).group(1)
        toolchain = re.search(r'^toolchain go(\S+)$', (REPO / 'research/B4/server/go.mod').read_text(), re.M).group(1)
        self.assertEqual(pinned, toolchain, 'bump the Go pin (and its sha256) in bootstrap-root.sh with go.mod')
        self.assertRegex(re.search(r'^go_sha256=(\S+)$', text, re.M).group(1), r'^[0-9a-f]{64}$')

    def run_ssh_wrapper(self, args, original):
        text = (HERE / 'sm-deploy-ssh').read_text().replace('/usr/bin/sudo -n /usr/local/sbin/sm-deploy', "printf '[%s]\\n'")
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, 'x').write_text('')  # a glob that would match if not disabled
            script = Path(folder, 'wrapper')
            script.write_text(text)
            env = {'PATH': os.environ['PATH'], 'SSH_ORIGINAL_COMMAND': original}
            return subprocess.run(['sh', str(script), *args], cwd=folder, env=env, capture_output=True, text=True)

    def test_forced_command_script_puts_the_class_first_and_passes_args_unglobbed(self):
        text = (HERE / 'sm-deploy-ssh').read_text()
        self.assertIn('set -f', text)
        self.assertIn('/usr/bin/sudo -n /usr/local/sbin/sm-deploy --key "$1" ${SSH_ORIGINAL_COMMAND:-}', text)
        result = self.run_ssh_wrapper(['tools'], f'smserver * --dry-run --key server')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split(), ['[--key]', '[tools]', '[smserver]', '[*]', '[--dry-run]', '[--key]', '[server]'])

    def test_forced_command_script_refuses_a_missing_or_unknown_class(self):
        for args in ([], ['root'], ['tools server'], ['tools', 'server'], ['']):
            result = self.run_ssh_wrapper(args, f'dial {SHA}')
            self.assertEqual(result.returncode, 2, args)
            self.assertEqual(result.stdout, '', args)


class FlagChangeTests(unittest.TestCase):
    UNIT = ('ExecStart=/usr/local/bin/smserver serve -listen 127.0.0.1:8795 -maps-cap-usd 10 -maps-model m '
            '-relay-origins https://a -link-origins https://a -links-web-url https://w\n')

    def test_names_each_changed_group_in_words(self):
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT), [])
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT.replace('-maps-cap-usd 10', '-maps-cap-usd 50')),
                         ['This changes the Maps spending cap'])
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT.replace('-maps-model m', '-maps-model n')),
                         ['This changes the Maps model or prices'])
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT.replace('-link-origins https://a', '-link-origins https://b')),
                         ['This changes which web addresses may use links'])
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT.replace('-relay-origins https://a ', '')),
                         ['This changes which web addresses may use the relay'])
        self.assertEqual(d.flag_changes(self.UNIT, self.UNIT.replace('https://w', 'https://x')),
                         ['This changes the smserver flag -links-web-url'])

    def test_a_first_install_names_every_flag(self):
        self.assertIn('This changes the Maps spending cap', d.flag_changes('', self.UNIT))


class SmserverTests(Base):
    """The smserver target (#5403): build on the box, keep .previous, install, health-check, put back on failure."""

    UNIT = 'ExecStart=/usr/local/bin/smserver serve -listen 127.0.0.1:@PORT@ -public @SERVER_ROOT@ -maps-cap-usd 10\n'
    CONF = '[Journal]\nMaxFileSec=1day\n'

    def setUp(self):
        super().setUp()
        self.files = {'research/B4/deploy/smserver.service': self.UNIT.encode(),
                      'research/B4/deploy/journald@smserver.conf': self.CONF.encode(),
                      'research/B4/server/go.mod': b'module x\n',
                      'research/B4/server/cmd/smserver/main.go': b'package main\n'}
        self.health = [{'status': 'ok', 'commit': 'b' * 9}]  # served in order; the last one repeats
        self.build_ok = True
        self.active = True
        self.calls = []
        self.install_running(b'old binary', d.render(self.UNIT, d.TARGETS['smserver']['render']).replace('10', '5'),
                             self.CONF)

    def install_running(self, binary, unit, conf):
        for dest, data, mode in (('/usr/local/bin/smserver', binary, 0o755),
                                 ('/etc/systemd/system/smserver.service', unit, 0o644),
                                 ('/etc/systemd/journald@smserver.conf', conf, 0o644)):
            path = Path(self.root, dest.lstrip('/'))
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data if isinstance(data, bytes) else data.encode())
            path.chmod(mode)

    def path(self, dest):
        return Path(self.root, dest.lstrip('/'))

    def get(self, url, limit=d.MAX_FILE):
        if url == d.HEALTH:
            doc = self.health.pop(0) if len(self.health) > 1 else self.health[0]
            if doc is None:
                raise OSError('connection refused')
            return json.dumps(doc).encode()
        return self.gh(url, limit)

    def fake_run(self, cmd, **kw):
        self.calls.append(cmd)
        if cmd[0] == d.RUNUSER and d.GO in cmd:
            if not self.build_ok:
                return subprocess.CompletedProcess(cmd, 1, stdout='', stderr='compile error')
            out = cmd[cmd.index('-o') + 1]
            Path(out).write_bytes(b'new binary')
            # The source was fetched into the work folder the build runs in.
            self.assertTrue(Path(kw['cwd'], 'cmd/smserver/main.go').is_file())
            return subprocess.CompletedProcess(cmd, 0, stdout='', stderr='')
        if cmd[0] == '/usr/bin/systemctl':
            out = ''
            if cmd[1] == 'is-enabled':
                out = 'enabled\n' if self.enabled else 'disabled\n'
            if cmd[1] == 'is-active':
                out = 'active\n' if self.active else 'failed\n'
            if cmd[1] == 'restart' and self.after_restart:
                self.health[:] = [self.after_restart.pop(0)]
            return subprocess.CompletedProcess(cmd, 0, stdout=out, stderr='')
        if cmd[0] == d.RUNUSER and 'switch' in cmd:
            return subprocess.CompletedProcess(cmd, 0, stdout='replies on (serial 7)\n', stderr='')
        return subprocess.CompletedProcess(cmd, 0, stdout='journal tail\n', stderr='')

    enabled = True
    after_restart = None

    def deployer(self, files=None, **kw):
        self.gh = FakeGitHub(self.files if files is None else files, **kw)
        stamp = __import__('datetime').datetime(2026, 12, 1, 14, 0, 0, tzinfo=__import__('datetime').timezone.utc)
        return d.Deployer(get=self.get, run=self.fake_run, root=self.root, sleep=lambda _s: None, now=lambda: stamp)

    def systemctl_calls(self):
        return [c[1:] for c in self.calls if c[0] == '/usr/bin/systemctl']

    def snapshot(self):
        return {p: p.read_bytes() for p in Path(self.root).rglob('*') if p.is_file()}

    def test_build_runs_as_smbuild_with_no_network_and_the_exact_argv(self):
        self.after_restart = [{'status': 'ok', 'commit': SHA[:7]}]
        self.deployer().deploy('smserver', SHA)
        build = next(c for c in self.calls if d.GO in c)
        self.assertEqual(build[:build.index('-o') + 1], [
            '/usr/sbin/runuser', '-u', 'smbuild', '--', '/usr/bin/env', '-i', 'HOME=/var/lib/smbuild',
            'GOCACHE=/var/lib/smbuild/cache', 'GOTOOLCHAIN=local', 'GOPROXY=off', 'GOFLAGS=-mod=readonly',
            'CGO_ENABLED=0', 'GOOS=linux', 'GOARCH=amd64', '/usr/local/go/bin/go', 'build', '-trimpath', '-ldflags',
            f'-X spokenmargins.dev/bridge/internal/api.Commit={SHA[:7]} '
            '-X spokenmargins.dev/bridge/internal/api.Built=2026-12-01T14:00:00Z', '-o'])
        self.assertEqual(build[-1], './cmd/smserver')
        chowns = [c for c in self.calls if c[0] == '/usr/bin/chown']
        self.assertTrue(chowns and all(c[-2] in ('smbuild:smbuild', '-R') or c[1] == 'smbuild:smbuild' for c in chowns))

    def test_a_good_deploy_keeps_previous_installs_and_restarts(self):
        old_unit = self.path('/etc/systemd/system/smserver.service').read_bytes()
        self.after_restart = [{'status': 'ok', 'commit': SHA[:7]}]
        self.deployer().deploy('smserver', SHA)
        self.assertEqual(self.path('/usr/local/bin/smserver').read_bytes(), b'new binary')
        self.assertEqual(self.path('/usr/local/bin/smserver.previous').read_bytes(), b'old binary')
        self.assertEqual(self.path('/etc/systemd/system/smserver.service.previous').read_bytes(), old_unit)
        self.assertTrue(self.path('/etc/systemd/journald@smserver.conf.previous').is_file())
        unit = self.path('/etc/systemd/system/smserver.service').read_text()
        self.assertIn('127.0.0.1:8795 -public /srv/www/spokenmargins-server -maps-cap-usd 10', unit)
        calls = self.systemctl_calls()
        self.assertIn(['daemon-reload'], calls)
        self.assertNotIn(['try-restart', 'systemd-journald@smserver.service'], calls, 'the conf did not change')
        self.assertLess(calls.index(['daemon-reload']), calls.index(['restart', 'smserver']))
        self.assertIn('NOTE: This changes the Maps spending cap', self.logs)
        self.assertFalse(list(self.path(d.BUILD_HOME + '/work').iterdir()), 'the work folder is removed')

    def test_a_first_workflow_deploy_keeps_previous_too(self):
        self.assertFalse(self.path('/usr/local/bin/smserver.previous').exists())
        self.after_restart = [{'status': 'ok', 'commit': SHA[:7]}]
        self.deployer().deploy('smserver', SHA)
        self.assertTrue(self.path('/usr/local/bin/smserver.previous').exists())

    def test_a_conf_change_try_restarts_journald(self):
        self.files['research/B4/deploy/journald@smserver.conf'] = b'[Journal]\nMaxFileSec=2day\n'
        self.after_restart = [{'status': 'ok', 'commit': SHA[:7]}]
        self.deployer().deploy('smserver', SHA)
        self.assertIn(['try-restart', 'systemd-journald@smserver.service'], self.systemctl_calls())

    def test_a_failed_previous_copy_changes_nothing(self):
        self.path('/etc/systemd/journald@smserver.conf').unlink()
        before = self.snapshot()
        with self.assertRaises(OSError):
            self.deployer().deploy('smserver', SHA)
        self.assertEqual(self.path('/usr/local/bin/smserver').read_bytes(), b'old binary')
        self.assertNotIn(['restart', 'smserver'], self.systemctl_calls())
        changed = {p for p, b in self.snapshot().items() if before.get(p) != b and not p.name.endswith('.previous')}
        self.assertEqual(changed, set())

    def test_a_failed_build_changes_nothing(self):
        self.build_ok = False
        before = self.snapshot()
        with self.assertRaisesRegex(RuntimeError, 'the build failed; nothing was changed'):
            self.deployer().deploy('smserver', SHA)
        self.assertEqual(self.snapshot(), before)
        self.assertNotIn(['restart', 'smserver'], self.systemctl_calls())

    def test_a_failed_health_check_puts_all_three_files_back(self):
        old = {dest: self.path(dest).read_bytes() for dest in
               ('/usr/local/bin/smserver', '/etc/systemd/system/smserver.service', '/etc/systemd/journald@smserver.conf')}
        self.files['research/B4/deploy/journald@smserver.conf'] = b'[Journal]\nMaxFileSec=2day\n'
        self.after_restart = [None, {'status': 'ok', 'commit': 'b' * 9}]  # new one never answers; old one does
        with self.assertRaisesRegex(RuntimeError, 'the previous one is back and healthy'):
            self.deployer().deploy('smserver', SHA)
        for dest, data in old.items():
            self.assertEqual(self.path(dest).read_bytes(), data, dest)
        calls = self.systemctl_calls()
        self.assertEqual(calls.count(['restart', 'smserver']), 2)
        self.assertEqual(calls.count(['daemon-reload']), 2)
        self.assertEqual(calls.count(['try-restart', 'systemd-journald@smserver.service']), 2)
        self.assertIn(['/usr/bin/journalctl', '-u', 'smserver', '-n', '20', '--no-pager'], self.calls)

    def test_a_failure_part_way_through_the_install_puts_everything_back(self):
        old = {dest: self.path(dest).read_bytes() for dest in
               ('/usr/local/bin/smserver', '/etc/systemd/system/smserver.service', '/etc/systemd/journald@smserver.conf')}
        real = d.Deployer.write
        def flaky(dep, dest, data, mode):
            if dest.endswith('smserver.service') and data != old[dest]:
                raise OSError(28, 'No space left on device')
            return real(dep, dest, data, mode)
        d.Deployer.write = flaky
        self.addCleanup(setattr, d.Deployer, 'write', real)
        with self.assertRaisesRegex(RuntimeError, 'failed part way.*the previous one is back and healthy'):
            self.deployer().deploy('smserver', SHA)
        for dest, data in old.items():
            self.assertEqual(self.path(dest).read_bytes(), data, dest)
        self.assertIn(['restart', 'smserver'], self.systemctl_calls())

    def test_put_back_replaces_files_atomically(self):
        # A running binary can't be opened for writing (ETXTBSY), so the put-back must rename, not copy over it.
        self.after_restart = [None, {'status': 'ok', 'commit': 'b' * 9}]
        real_copy = shutil.copy2
        def copy(src, dst, *a, **k):
            if str(src).endswith('.previous'):
                raise OSError(26, 'Text file busy')
            return real_copy(src, dst, *a, **k)
        shutil.copy2 = copy
        self.addCleanup(setattr, shutil, 'copy2', real_copy)
        with self.assertRaisesRegex(RuntimeError, 'back and healthy'):
            self.deployer().deploy('smserver', SHA)
        self.assertEqual(self.path('/usr/local/bin/smserver').read_bytes(), b'old binary')

    def test_a_build_over_the_time_limit_kills_the_build_user_and_changes_nothing(self):
        before = self.snapshot()
        real = self.fake_run
        def slow(cmd, **kw):
            if d.GO in cmd:
                self.calls.append(cmd)
                self.assertTrue(kw.get('start_new_session'))
                raise subprocess.TimeoutExpired(cmd, kw['timeout'])
            return real(cmd, **kw)
        self.fake_run = slow
        with self.assertRaisesRegex(RuntimeError, 'over 300 seconds; nothing was changed'):
            self.deployer().deploy('smserver', SHA)
        self.assertIn(['/usr/bin/pkill', '-KILL', '-u', 'smbuild'], self.calls)
        self.assertEqual(self.snapshot(), before)

    def test_health_must_report_the_new_commit(self):
        self.after_restart = [{'status': 'ok', 'commit': 'c' * 7}, {'status': 'ok', 'commit': 'b' * 9}]
        with self.assertRaises(RuntimeError):
            self.deployer().deploy('smserver', SHA)
        self.assertEqual(self.path('/usr/local/bin/smserver').read_bytes(), b'old binary')

    def test_put_back_but_unhealthy_says_so(self):
        self.after_restart = [None, None]
        with self.assertRaisesRegex(RuntimeError, 'back but not healthy; check it now|back and not healthy; check it now'):
            self.deployer().deploy('smserver', SHA)

    def test_not_installed_or_not_enabled_is_refused(self):
        self.enabled = False
        with self.assertRaisesRegex(d.Refused, 'not installed and enabled'):
            self.deployer().deploy('smserver', SHA)
        self.assertFalse([c for c in self.calls if d.GO in c])

    def test_already_running_the_target_with_the_same_units_does_nothing(self):
        self.install_running(b'running', d.render(self.UNIT, d.TARGETS['smserver']['render']), self.CONF)
        self.health = [{'status': 'ok', 'commit': SHA[:9]}]
        before = self.snapshot()
        self.deployer().deploy('smserver', SHA)
        self.assertIn(f'already running {SHA[:7]}, nothing to do', self.logs)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse([c for c in self.calls if d.GO in c])

    def test_a_sha_not_on_main_is_refused_before_anything(self):
        with self.assertRaises(d.Refused):
            self.deployer(compare={'status': 'diverged', 'behind_by': 1}).deploy('smserver', SHA)
        self.assertEqual(self.calls, [])

    def test_a_leftover_placeholder_is_refused(self):
        self.files['research/B4/deploy/smserver.service'] = (self.UNIT + 'Environment=X=@NEW_THING@\n').encode()
        with self.assertRaisesRegex(d.Refused, '@NEW_THING@'):
            self.deployer().deploy('smserver', SHA)

    def test_dry_run_writes_nothing_and_prints_hashes_and_diffs(self):
        before = self.snapshot()
        self.deployer().deploy('smserver', SHA, dry_run=True)
        self.assertEqual(self.snapshot(), before)
        self.assertNotIn(['restart', 'smserver'], self.systemctl_calls())
        self.assertIn(f'binary sha256 now:   {hashlib.sha256(b"old binary").hexdigest()}', self.logs)
        self.assertIn(f'binary sha256 after: {hashlib.sha256(b"new binary").hexdigest()}', self.logs)
        self.assertIn('would change /etc/systemd/system/smserver.service:', self.logs)
        self.assertTrue(any(l.startswith('+ExecStart=') for l in self.logs))
        self.assertIn('unchanged    /etc/systemd/journald@smserver.conf', self.logs)
        self.assertIn('NOTE: This changes the Maps spending cap', self.logs)


class CaddyTests(Base):
    """The `caddy` target (#7025): the installed real edit-caddyfile.sh runs on a real Caddyfile; the rest is faked."""

    LIVE = ('proximitytoprogress.com {\n\trespond "home"\n}\n\n'
            'other.example.com {\n\tbasic_auth {\n\t\tme $2a$14$' + 'x' * 53 + '\n\t}\n}\n\n'
            'spokenmargins.proximitytoprogress.com {\n\troot * /srv/www/spokenmargins\n\tencode gzip\n\tfile_server\n}\n')

    def setUp(self):
        super().setUp()
        self.live = Path(self.root, 'etc/caddy/Caddyfile')
        self.live.parent.mkdir(parents=True)
        self.live.write_text(self.LIVE)
        self.live.chmod(0o644)
        script = Path(self.root, d.EDIT_CADDYFILE.lstrip('/'))
        script.parent.mkdir(parents=True)
        shutil.copy(REPO / 'research/B4/deploy/edit-caddyfile.sh', script)
        self.on_box = []
        self._log_on_box, d.log_on_box = d.log_on_box, self.on_box.append
        self.addCleanup(setattr, d, 'log_on_box', self._log_on_box)
        self.users, self.reloads, self.valid, self.reload_ok = [], 0, True, True
        self.answers = lambda url, text: '200'

    def run_box(self, cmd, **kw):
        done = lambda rc=0, out='', err='': subprocess.CompletedProcess(cmd, rc, stdout=out, stderr=err)
        if cmd[0] == d.RUNUSER:
            user, rest = cmd[2], cmd[4:]
            self.users.append(user)
            if '/bin/bash' in rest:
                return subprocess.run(rest[rest.index('/bin/bash'):], **kw)
            return done(0 if self.valid else 1, err='' if self.valid else 'bad directive near secret-neighbour')
        if cmd[0] == '/usr/bin/curl':
            return done(out=self.answers(cmd[-1], self.live.read_text()))
        if cmd[0] == '/usr/bin/systemctl':
            if cmd[1] == 'reload':
                self.reloads += 1
                return done(0 if self.reload_ok or self.reloads > 1 else 1)
            return done(out='active\n')
        return done()

    def caddy(self, dry_run=False, extra=(), **kw):
        names = d.TARGETS['caddy']['caddy']['names']
        files = {f'research/B4/deploy/{n}': (REPO / 'research/B4/deploy' / n).read_bytes() for n in names}
        for name, text in extra:
            files[f'research/B4/deploy/{name}'] += text
        d.Deployer(get=FakeGitHub(files, **kw), run=self.run_box, root=self.root, sleep=lambda _: None).deploy(
            'caddy', SHA, dry_run)

    def backups(self):
        return sorted(self.live.parent.glob('Caddyfile.before-sm-deploy.*'))

    def test_applies_our_blocks_keeps_the_rest_and_backs_up(self):
        self.caddy()
        text = self.live.read_text()
        self.assertIn('app.spokenmargins.com {', text)
        self.assertIn('Content-Security-Policy', text)
        self.assertIn('other.example.com {', text)
        self.assertEqual([b.read_text() for b in self.backups()], [self.LIVE])
        self.assertEqual(self.live.stat().st_mode & 0o777, 0o644)
        self.assertEqual(self.reloads, 1)
        # The merged script runs as the no-login build user and validate as caddy: neither as root.
        self.assertEqual(self.users, [d.BUILD_USER, d.CADDY_USER])
        self.caddy()
        self.assertEqual(self.reloads, 1, 'a second run has nothing to do')

    def test_dry_run_changes_nothing_and_prints_no_neighbour_or_secret(self):
        self.caddy(dry_run=True)
        self.assertEqual(self.live.read_text(), self.LIVE)
        self.assertEqual((self.backups(), self.reloads), ([], 0))
        out = '\n'.join(self.logs)
        self.assertIn('+app.spokenmargins.com {', out)
        for private in ('other.example.com', 'basic_auth', '$2a$'):
            self.assertNotIn(private, out)

    def test_an_invalid_candidate_changes_nothing(self):
        self.valid = False
        with self.assertRaises(d.Refused) as refused:
            self.caddy()
        self.assertEqual((self.live.read_text(), self.reloads), (self.LIVE, 0))
        # caddy's words can quote a neighbour: they stay on the box.
        self.assertNotIn('secret-neighbour', str(refused.exception) + '\n'.join(self.logs))
        self.assertIn('secret-neighbour', '\n'.join(self.on_box))

    def test_a_block_file_cannot_bring_a_second_block(self):
        for name in d.TARGETS['caddy']['caddy']['names']:
            for text in (b'\nhttp://extra.example {\n\tfile_server\n}\n', b'import /etc/other\n'):
                with self.assertRaisesRegex(d.Refused, 'must hold its one block', msg=name):
                    self.caddy(extra=[(name, text)])
        self.assertEqual((self.live.read_text(), self.reloads), (self.LIVE, 0))

    def test_no_merged_code_is_fetched(self):
        self.assertEqual([n for n in d.TARGETS['caddy']['caddy']['names'] if not n.endswith('.caddy')], [])
        for name in ('bootstrap-root.sh', 'install-on-server.sh'):
            self.assertIn('edit-caddyfile.sh', (HERE / name).read_text())

    def test_the_file_keeps_its_owner_and_mode(self):
        self.live.chmod(0o640)
        kept = []
        real, os.chown = os.chown, lambda path, uid, gid: kept.append((str(path).rsplit('/', 1)[1], uid, gid))
        self.addCleanup(setattr, os, 'chown', real)
        self.caddy()
        owner = (os.getuid(), os.getgid())
        self.assertEqual([k for k in kept if k[0] == 'Caddyfile.sm-deploy-new'], [('Caddyfile.sm-deploy-new', *owner)])
        self.assertEqual(self.live.stat().st_mode & 0o777, 0o640)

    def test_a_host_that_did_not_answer_before_may_start_answering(self):
        self.answers = lambda url, text: '200' if 'app.spokenmargins.com {' in text or 'app.' not in url else '000'
        self.caddy()
        self.assertEqual(self.reloads, 1)

    def test_a_block_someone_else_wrote_is_refused(self):
        self.live.write_text(self.LIVE + '\napp.spokenmargins.com {\n\trespond "someone else"\n}\n')
        with self.assertRaisesRegex(d.Refused, 'would not edit'):
            self.caddy()
        self.assertEqual(self.reloads, 0)

    def test_a_site_that_answers_differently_puts_the_old_file_back(self):
        self.answers = lambda url, text: '502' if 'Strict-Transport' in text and 'app.' in url else '200'
        with self.assertRaisesRegex(RuntimeError, 'the old Caddyfile is back'):
            self.caddy()
        self.assertEqual((self.live.read_text(), self.reloads), (self.LIVE, 2))

    def test_a_failed_reload_puts_the_old_file_back(self):
        self.reload_ok = False
        with self.assertRaisesRegex(RuntimeError, 'would not reload; the old Caddyfile is back'):
            self.caddy()
        self.assertEqual(self.live.read_text(), self.LIVE)

    def test_classes_and_refusals(self):
        self.assertEqual(d.parse_args(['--key', 'server', 'caddy', SHA]), ('server', 'caddy', SHA, False))
        d.parse_args(['--key', 'tools', 'caddy', SHA, '--dry-run'])
        with self.assertRaises(d.Refused):
            d.parse_args(['--key', 'tools', 'caddy', SHA])
        with self.assertRaises(d.Refused):
            self.caddy(compare={'status': 'diverged', 'behind_by': 1})
        self.assertNotIn('caddy', d.TOOLS)

    def test_workflow_triggers_on_every_fetched_file(self):
        text = (REPO / '.github/workflows/caddy-deploy.yml').read_text()
        for name in d.TARGETS['caddy']['caddy']['names']:
            self.assertIn(f"- 'research/B4/deploy/{name}'", text)
            self.assertEqual(d.targets_for([f'research/B4/deploy/{name}']), ['caddy'])
        self.assertEqual(re.findall(r'^    environment: (\S+)$', text, re.M), ['server-deploy', 'smserver-deploy'])
        self.assertIn('smserver_gate.py --run-id', text)
        for banned in ('pull_request', 'issue_comment', 'workflow_run'):
            self.assertNotIn(f'  {banned}:', text)


class SwitchTests(Base):
    def run_switch(self, target, dry_run=False, config=None):
        calls = []
        if config is not None:
            path = Path(self.root, d.SERVER_ROOT.lstrip('/'), 'api/v1/config.json')
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps(config))

        def run(cmd, **_):
            calls.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, stdout='replies on\n', stderr='')
        dep = d.Deployer(get=FakeGitHub({}), run=run, root=self.root)
        dep.deploy(target, SHA, dry_run)
        return calls

    def test_runs_exactly_the_switch_command_as_smserver(self):
        self.assertEqual(self.run_switch('switch:replies:on'), [[
            '/usr/sbin/runuser', '-u', 'smserver', '--', '/usr/local/bin/smserver', 'switch', '-public',
            '/srv/www/spokenmargins-server', 'replies', 'on']])
        self.assertEqual(self.run_switch('switch:replies:off')[0][-2:], ['replies', 'off'])

    def test_dry_run_prints_the_setting_and_runs_nothing(self):
        self.assertEqual(self.run_switch('switch:replies:off', dry_run=True,
                                         config={'services': {'replies': {'enabled': True}}}), [])
        self.assertIn('replies is on now; requested off (main at aaaaaaa)', self.logs)

    def test_a_switch_not_on_the_list_is_refused_even_past_parsing(self):
        with self.assertRaises(d.Refused):
            self.run_switch('switch:links:on')

    def test_the_switch_needs_a_sha_on_main(self):
        dep = d.Deployer(get=FakeGitHub({}, compare={'status': 'diverged', 'behind_by': 2}), run=None, root=self.root)
        with self.assertRaises(d.Refused):
            dep.deploy('switch:replies:on', SHA)


class ToolDryRunTests(Base):
    def test_dry_run_of_a_tool_writes_nothing(self):
        sc = Systemctl(enabled=['sm-dial-gate.timer'])
        self.deployer(table_files('dial'), systemctl=sc).deploy('dial', SHA, dry_run=True)
        self.assertFalse(Path(self.root, 'opt').exists())
        self.assertEqual(sc.calls, [])
        self.assertTrue(any(l.startswith('would change /opt/sm-dial/dial_gate.py') for l in self.logs), self.logs)


class SmserverWorkflowDriftTests(unittest.TestCase):
    """smserver-deploy.yml, the tool's lists and the two environments must agree (#5403)."""

    def setUp(self):
        self.text = (REPO / '.github/workflows/smserver-deploy.yml').read_text()

    def test_switch_choices_equal_the_allow_list(self):
        options = re.search(r'options: \[none, ([^\]]+)\]', self.text).group(1).split(', ')
        self.assertEqual([o.strip("'") for o in options], [t.split(':', 1)[1] for t in d.SWITCH_TARGETS])
        case = re.search(r'case "\$INPUT_SWITCH" in ([^)]+)\)', self.text).group(1).split('|')
        self.assertEqual(case, ['none', *[t.split(':', 1)[1] for t in d.SWITCH_TARGETS]])

    def test_trigger_paths_cover_the_smserver_sources(self):
        paths = re.findall(r"^      - '([^']+)'$", self.text.split('workflow_dispatch:')[0], re.M)
        spec = d.TARGETS['smserver']
        self.assertEqual(sorted(paths), sorted([spec['build']['tree'] + '/**', *[src for src, _d, _m in spec['files']]]))
        for src, _d, _m in spec['files']:
            self.assertTrue((REPO / src).is_file(), src)
        self.assertTrue((REPO / spec['build']['tree'] / 'cmd/smserver').is_dir())

    def test_each_job_uses_its_own_environment_and_no_key_is_printed(self):
        jobs = re.split(r'^  (\w+):$', self.text.split('\njobs:\n', 1)[1], flags=re.M)
        env = {jobs[i]: re.findall(r'^    environment: (\S+)$', jobs[i + 1], re.M) for i in range(1, len(jobs), 2)}
        self.assertEqual(env, {'test': [], 'preview': ['server-deploy'], 'deploy': ['smserver-deploy']})
        preview, deploy = jobs[jobs.index('preview') + 1], jobs[jobs.index('deploy') + 1]
        self.assertIn('"smserver $SHA --dry-run"', preview)
        self.assertNotIn('"smserver $SHA"', preview)
        self.assertNotIn('switch:', preview.split('ssh -i')[1].split('\n')[1] if 'ssh -i' in preview else '')
        self.assertIn('smserver_gate.py --run-id', deploy)
        self.assertLess(deploy.index('smserver_gate.py'), deploy.index('DEPLOY_SSH_KEY'))
        self.assertNotIn('set -x', self.text)
        self.assertIn('StrictHostKeyChecking=yes', self.text)
        self.assertNotRegex(self.text, r'echo "?\$DEPLOY_SSH_KEY')
        for name in ('test', 'preview', 'deploy'):
            self.assertIn("github.ref == 'refs/heads/main'", jobs[jobs.index(name) + 1].split('steps:')[0], name)

    def test_the_test_job_checks_out_the_whole_tree(self):
        # go test reads fixtures outside research/B4/server (links_test.go reads ../../../contracts, ../../../../../Site);
        # a sparse checkout made every run red before the preview (audit on 9bff987).
        test_job = self.text.split('\n  test:\n', 1)[1].split('\n  preview:\n', 1)[0]
        self.assertNotIn('sparse-checkout', test_job)

    def test_only_push_to_main_and_dispatch_trigger_it(self):
        triggers = self.text.split('\non:\n', 1)[1].split('\npermissions:', 1)[0]
        self.assertEqual(re.findall(r'^  (\w+):', triggers, re.M), ['push', 'workflow_dispatch'])
        self.assertIn('cancel-in-progress: false', self.text)
        self.assertIn('group: smserver-deploy', self.text)

    def test_the_tools_workflow_does_not_deploy_smserver(self):
        tools = (REPO / '.github/workflows/server-deploy.yml').read_text()
        self.assertNotIn('smserver', tools)
        self.assertNotIn('research/B4/server', tools)


class GateTests(unittest.TestCase):
    sys.path.insert(0, str(HERE))
    import smserver_gate as gate  # noqa: E402

    ENV = {'protection_rules': [{'type': 'required_reviewers', 'prevent_self_review': False,
                                 'reviewers': [{'type': 'User', 'reviewer': {'login': 'uncomposed'}}]}],
           'deployment_branch_policy': {'protected_branches': False, 'custom_branch_policies': True}}
    POLICIES = [{'name': 'main', 'type': 'branch'}]
    APPROVED = [{'state': 'approved', 'user': {'login': 'uncomposed'}, 'environments': [{'name': 'smserver-deploy'}]}]

    def test_passes_with_the_owner_as_reviewer_main_only_and_his_approval(self):
        self.assertEqual(self.gate.problems(self.ENV, self.POLICIES, self.APPROVED), [])

    def test_refuses_an_environment_github_made_with_no_rules(self):
        self.assertEqual(len(self.gate.problems({}, [], self.APPROVED)), 2)

    def test_refuses_other_branches_and_missing_or_wrong_approvals(self):
        self.assertTrue(self.gate.problems(self.ENV, [*self.POLICIES, {'name': 'dev', 'type': 'branch'}], self.APPROVED))
        self.assertTrue(self.gate.problems(self.ENV, self.POLICIES, []))
        other = [{**self.APPROVED[0], 'user': {'login': 'someone'}}]
        self.assertTrue(self.gate.problems(self.ENV, self.POLICIES, other))
        rejected = [{**self.APPROVED[0], 'state': 'rejected'}]
        self.assertTrue(self.gate.problems(self.ENV, self.POLICIES, rejected))
        elsewhere = [{**self.APPROVED[0], 'environments': [{'name': 'server-deploy'}]}]
        self.assertTrue(self.gate.problems(self.ENV, self.POLICIES, elsewhere))

    def test_main_reads_the_three_endpoints_and_exits_1_on_a_problem(self):
        seen = []
        def api(path):
            seen.append(path)
            return {'environments/smserver-deploy': self.ENV}.get(path.split('/', 3)[3], {} if 'policies' in path else [])
        self.assertEqual(self.gate.main(['--run-id', '7'], api=api), 1)
        self.assertTrue(any(p.endswith('/actions/runs/7/approvals') for p in seen))



class ApprovalHookTests(unittest.TestCase):
    """No agent approves a gated deploy: the repo's PreToolUse hook refuses the call (#5403)."""

    def run_hook(self, command):
        event = json.dumps({'tool_name': 'Bash', 'tool_input': {'command': command}})
        return subprocess.run([sys.executable, str(REPO / '.claude/hooks/refuse_deploy_approval.py')], input=event,
                              capture_output=True, text=True).returncode

    def test_refuses_the_approve_call_and_allows_the_rest(self):
        self.assertEqual(self.run_hook('gh api -X POST repos/o/r/actions/runs/9/pending_deployments -F environment_ids[]=1 '
                                       '-f state=approved -f comment=ok'), 2)
        self.assertEqual(self.run_hook('gh pr review 5 --approve'), 2)
        self.assertEqual(self.run_hook('python3 scripts/deploy_wait_alert.py --dry-run'), 0)
        self.assertEqual(self.run_hook('gh workflow run smserver-deploy.yml -f dry_run=true'), 0)

    def test_settings_wire_the_hook_to_bash(self):
        settings = json.loads((REPO / '.claude/settings.json').read_text())
        hooks = settings['hooks']['PreToolUse']
        self.assertTrue(any(h['matcher'] == 'Bash' and any('refuse_deploy_approval.py' in c['command'] for c in h['hooks'])
                            for h in hooks))


if __name__ == '__main__':
    unittest.main()
