#!/usr/bin/env python3
"""sm-deploy: install one of our named server targets from a commit that is on main (#4866, #5403).

Installed once, by hand, as /usr/local/sbin/sm-deploy (root-owned). The deploy workflows reach it over a
forced-command SSH key for the `smci` user, and sudo lets `smci` run only this file. Each key's authorized_keys
line forces `sm-deploy-ssh <class>`, which puts `--key <class>` first, so the caller's words always come after it.
It accepts exactly one of two argument shapes:

    sm-deploy --key <class> <target> <sha>
    sm-deploy --key <class> <target> <sha> --dry-run

`<class>` is `tools` (the tools key, no approval: the four VPS tools, and `smserver` and `caddy` only with
--dry-run) or `server` (the server key, released by the `smserver-deploy` environment only after the owner's
Approve: `smserver`, `caddy` and the switches in SWITCHES). `<sha>` is 40 hex. Anything else is refused: no other flag, no second --key, no
other order.

It refuses any sha that is not already an ancestor of main (or main itself). For a tool it fetches only the files
listed in TARGETS from that commit, writes them to their fixed destinations, and reloads systemd; it never enables a
timer that is off. For `smserver` it fetches the server source and two unit files from that commit, builds the
binary on this box as the no-login `smbuild` user with no network, keeps the running binary, unit and journald conf
as `.previous`, installs, restarts and health-checks on loopback, and puts the previous files back on failure. A
switch target runs exactly `smserver switch -public <root> <name> on|off` as `smserver`. It never touches a secret
under /etc/sm-* or /etc/smserver.

For `caddy` (#7025) it takes only the caddy-*.caddy blocks from that commit, as data: the script that splices them
into the live Caddyfile, edit-caddyfile.sh, is the copy installed beside this tool, so no merged code runs here. It
validates the result as the `caddy` user, backs the Caddyfile up, installs it, reloads (never restarts) Caddy, and
puts the old one back if a site answers differently. So a stolen key can only re-install code that already merged into main,
onto the fixed targets its class allows, or flip a listed switch.

--dry-run fetches (and for smserver, builds in a temporary folder; for caddy, writes and validates a candidate
there), prints what would change, and changes nothing.

    sm_deploy.py --targets-for   reads changed file paths on stdin and prints the targets they affect
"""
import difflib
import fcntl
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import datetime, timezone

REPO = 'Spoken-Margins/spoken-margins-native'
BRANCH = 'main'
LOCK = '/run/sm-deploy.lock'
LOG = '/var/log/sm-deploy.log'
MAX_FILE = 5 * 1024 * 1024
MAX_TREE_FILES = 500
SHA = re.compile(r'[0-9a-f]{40}')
SYSTEMD = '/etc/systemd/system'

# (source path in the repo, destination on the host, mode). `trees` are whole folders replaced as a unit.
# `timers` are only restarted when their unit changed and they are already enabled.
TARGETS = {
    'backstop': {
        'files': [
            ('ops/dispatch-backstop/sm_dispatch_backstop.py', '/opt/sm-dispatch/sm_dispatch_backstop.py', 0o755),
            ('ops/dispatch-backstop/sm-dispatch-backstop.service', f'{SYSTEMD}/sm-dispatch-backstop.service', 0o644),
            ('ops/dispatch-backstop/sm-dispatch-backstop.timer', f'{SYSTEMD}/sm-dispatch-backstop.timer', 0o644),
        ],
        'trees': [],
        'timers': ['sm-dispatch-backstop.timer'],
    },
    'dial': {
        'files': [
            ('ops/dial/dial_gate.py', '/opt/sm-dial/dial_gate.py', 0o755),
            ('ops/dial/sm-dial-gate.service', f'{SYSTEMD}/sm-dial-gate.service', 0o644),
            ('ops/dial/sm-dial-gate.timer', f'{SYSTEMD}/sm-dial-gate.timer', 0o644),
        ],
        'trees': [],
        'timers': ['sm-dial-gate.timer'],
    },
    'bandwidth': {
        'files': [
            ('ops/bandwidth/bandwidth_check.py', '/opt/sm-bandwidth/bandwidth_check.py', 0o755),
            ('ops/bandwidth/sm-bandwidth.service', f'{SYSTEMD}/sm-bandwidth.service', 0o644),
            ('ops/bandwidth/sm-bandwidth.timer', f'{SYSTEMD}/sm-bandwidth.timer', 0o644),
        ],
        'trees': [],
        'timers': ['sm-bandwidth.timer'],
    },
    'voice-catalog': {
        'files': [
            ('scripts/voice_catalog.py', '/opt/sm-voice-catalog/scripts/voice_catalog.py', 0o755),
            ('scripts/voice_catalog_tools.py', '/opt/sm-voice-catalog/scripts/voice_catalog_tools.py', 0o644),
            ('ops/voice-catalog/sm-voice-catalog.service', f'{SYSTEMD}/sm-voice-catalog.service', 0o644),
            ('ops/voice-catalog/sm-voice-catalog.timer', f'{SYSTEMD}/sm-voice-catalog.timer', 0o644),
        ],
        'trees': [('Contracts/voice-models', '/opt/sm-voice-catalog/Contracts/voice-models')],
        'timers': ['sm-voice-catalog.timer'],
    },
    # The product server (#5403). Built on this box from the `build` tree; `render` fills the unit's placeholders.
    # First installs, Caddy, the smserver user and its folders stay with research/B4/deploy/deploy.sh.
    'smserver': {
        'files': [
            ('research/B4/deploy/smserver.service', f'{SYSTEMD}/smserver.service', 0o644),
            ('research/B4/deploy/journald@smserver.conf', '/etc/systemd/journald@smserver.conf', 0o644),
        ],
        'trees': [],
        'timers': [],
        'build': {'tree': 'research/B4/server', 'package': './cmd/smserver', 'dest': '/usr/local/bin/smserver'},
        'render': {'@PORT@': '8795', '@SERVER_ROOT@': '/srv/www/spokenmargins-server'},
        'service': 'smserver',
    },
    # The web server's site blocks (#7025). edit-caddyfile.sh rewrites only ours in the live Caddyfile.
    'caddy': {
        'files': [],
        'trees': [],
        'timers': [],
        'caddy': {
            'folder': 'research/B4/deploy',
            # Each file and the one block it may hold.
            'names': {'caddy-global.caddy': '{', 'caddy-site.caddy': 'spokenmargins.com {',
                      'caddy-legacy-site.caddy': 'spokenmargins.proximitytoprogress.com {',
                      'caddy-www.caddy': 'www.spokenmargins.com {',
                      'caddy-legacy-web.caddy': 'app.spokenmargins.proximitytoprogress.com {',
                      'caddy-web.caddy': 'app.spokenmargins.com {'},
            'dest': '/etc/caddy/Caddyfile',
        },
    },
}
TOOLS = [name for name, spec in TARGETS.items() if 'build' not in spec and 'caddy' not in spec]

# Switches a key may flip (#5403). Each new name needs the owner's yes and a sudo install of this file;
# `links` waits for the lawyer. A test keeps the smserver-deploy workflow's choices equal to this list.
SWITCHES = ['replies']
SWITCH_TARGETS = [f'switch:{name}:{state}' for name in SWITCHES for state in ('on', 'off')]

# Which targets each key class may ask for; `dry_only` ones only with --dry-run.
CLASSES = {
    'tools': {'targets': TOOLS, 'dry_only': ['smserver', 'caddy']},
    'server': {'targets': ['smserver', 'caddy', *SWITCH_TARGETS], 'dry_only': []},
}

SERVER_PORT = TARGETS['smserver']['render']['@PORT@']
SERVER_ROOT = TARGETS['smserver']['render']['@SERVER_ROOT@']
HEALTH = f'http://127.0.0.1:{SERVER_PORT}/api/v1/health'
HEALTH_SECONDS = 10
GO = '/usr/local/go/bin/go'
BUILD_USER = 'smbuild'
BUILD_HOME = '/var/lib/smbuild'
BUILD_TIMEOUT = 300
RUNUSER = '/usr/sbin/runuser'
CADDY = '/usr/bin/caddy'
CADDY_USER = 'caddy'
# Installed with this tool by bootstrap-root.sh. It comes from the repository but never from a deploy.
EDIT_CADDYFILE = '/usr/local/lib/sm-deploy/edit-caddyfile.sh'
# The blocks edit-caddyfile.sh writes; '{' is the global options block. Only their lines are ever printed.
CADDY_BLOCKS = ['{', 'spokenmargins.proximitytoprogress.com {', 'spokenmargins.com {', 'www.spokenmargins.com {',
                'app.spokenmargins.com {', 'app.spokenmargins.proximitytoprogress.com {']
# What must answer the same after a Caddy reload as before it, asked on this box. The last two are the old host's API,
# which shipped builds call.
CADDY_CHECKS = [
    'https://proximitytoprogress.com/',
    'https://spokenmargins.com/',
    'https://spokenmargins.com/api/v1/health',
    'https://app.spokenmargins.com/',
    'https://spokenmargins.proximitytoprogress.com/api/v1/health',
    'https://spokenmargins.proximitytoprogress.com/api/v1/config.json',
]
# Nothing that could be a credential leaves the box: the dry run's output lands in a public run log. The same three
# patterns as research/B4/deploy/remote-install.sh.
REDACT = [
    (re.compile(r'\$2[aby]?\$[0-9]{2}\$[./A-Za-z0-9]{53,}'), '[redacted hash]'),
    (re.compile(r'\$argon2[a-z]*\$\S+'), '[redacted hash]'),
    (re.compile(r'[A-Za-z0-9+=_-]{40,}'), '[redacted]'),
]
PLACEHOLDER = re.compile(r'@[A-Z_]+@')
# ExecStart flags whose change the preview names in words, before any diff (#5403).
FLAG_WORDS = [
    ('-maps-cap-usd', 'This changes the Maps spending cap'),
    ('-maps-', 'This changes the Maps model or prices'),
    ('-link-', 'This changes which web addresses may use links'),
    ('-relay-', 'This changes which web addresses may use the relay'),
]


class Refused(Exception):
    """A request the tool will not act on. The message is shown to the caller."""


def parse_args(argv):
    """Returns (class, target, sha, dry_run) for exactly `--key <class> <target> <sha> [--dry-run]`."""
    usage = 'usage: sm-deploy --key <%s> <target> <40-hex commit sha> [--dry-run]' % '|'.join(CLASSES)
    if len(argv) not in (4, 5) or argv[0] != '--key' or argv[1] not in CLASSES:
        raise Refused(usage)
    key, target, sha = argv[1], argv[2], argv[3]
    allowed = CLASSES[key]
    if target not in allowed['targets'] and target not in allowed['dry_only']:
        raise Refused(f'the {key} key may not deploy {target!r}; it may: {", ".join(allowed["targets"])}'
                      + (f', and {", ".join(allowed["dry_only"])} with --dry-run' if allowed['dry_only'] else ''))
    if not SHA.fullmatch(sha):
        raise Refused(usage)
    dry_run = len(argv) == 5
    if dry_run and argv[4] != '--dry-run':
        raise Refused(usage)
    if target in allowed['dry_only'] and not dry_run:
        raise Refused(f'the {key} key may only dry-run {target}')
    return key, target, sha, dry_run


def flag_changes(old_unit, new_unit):
    """Plain-words lines for each FLAG_WORDS group whose ExecStart flags differ between two unit texts."""
    def flags(text):
        line = next((l for l in (text or '').splitlines() if l.startswith('ExecStart=')), '')
        words, out = shlex.split(line[len('ExecStart='):]) if line else [], {}
        for i, word in enumerate(words):
            if word.startswith('-'):
                value = words[i + 1] if i + 1 < len(words) and not words[i + 1].startswith('-') else ''
                out[word] = value
        return out
    old, new = flags(old_unit), flags(new_unit)
    changed = {f for f in set(old) | set(new) if old.get(f) != new.get(f)}
    lines = []
    for flag in sorted(changed):
        words = next((w for prefix, w in FLAG_WORDS if flag.startswith(prefix)), f'This changes the smserver flag {flag}')
        if words not in lines:
            lines.append(words)
    return lines


def redact(text):
    for pattern, word in REDACT:
        text = pattern.sub(word, text)
    return text


def caddy_blocks(text):
    """{opening line: the block's lines} for CADDY_BLOCKS, each closed by '}' at column 0."""
    out, current = {}, None
    for line in text.splitlines():
        if current is None and line in CADDY_BLOCKS and line not in out:
            current = line
            out[current] = []
        if current is not None:
            out[current].append(line)
            if line == '}':
                current = None
    return out


def require_one_block(name, text, opening):
    """Refuses a block file that holds anything but its own block: the script copies each file whole, and only the
    block's lines are previewed."""
    lines = [l for l in text.splitlines() if l.strip() and not l.strip().startswith('#')]
    if not lines or lines[0] != opening or '}' not in lines or lines.index('}') != len(lines) - 1:
        raise Refused(f'{name} must hold its one block, from {opening!r} to a closing brace at column 0, and nothing else')


def render(text, values):
    for name, value in values.items():
        text = text.replace(name, value)
    left = PLACEHOLDER.findall(text)
    if left:
        raise Refused(f'the unit still has placeholders after rendering: {", ".join(sorted(set(left)))}')
    return text


def targets_for(paths):
    """The targets whose source files or folders contain any of `paths`, in table order."""
    paths = list(paths)
    found = []
    for name, spec in TARGETS.items():
        sources = [src for src, _dest, _mode in spec['files']]
        trees = [src for src, _dest in spec['trees']]
        if 'build' in spec:
            trees.append(spec['build']['tree'])
        if 'caddy' in spec:
            sources += [f'{spec["caddy"]["folder"]}/{n}' for n in spec['caddy']['names']]
        if any(p in sources or any(p.startswith(t + '/') for t in trees) for p in paths):
            found.append(name)
    return found


def http_get(url, limit=MAX_FILE):
    request = urllib.request.Request(url, headers={'User-Agent': 'sm-deploy', 'Accept': 'application/vnd.github+json'})
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise Refused(f'{url} is larger than {limit} bytes')
    return data


def log(message):
    print(message, flush=True)
    log_on_box(message)


def log_on_box(message):
    """To the log file on this box only: never to the caller, whose output is a public run log."""
    try:
        with open(LOG, 'a') as handle:
            handle.write(message + '\n')
    except OSError:
        pass


class Deployer:
    def __init__(self, get=http_get, run=subprocess.run, root='/', sleep=time.sleep, now=None):
        self.get, self.run, self.root, self.sleep = get, run, root, sleep
        self.now = now or (lambda: datetime.now(timezone.utc))

    def dest(self, path):
        return os.path.join(self.root, path.lstrip('/'))

    def api(self, path):
        return json.loads(self.get(f'https://api.github.com/repos/{REPO}/{path}'))

    def raw(self, sha, path):
        return self.get(f'https://raw.githubusercontent.com/{REPO}/{sha}/{urllib.parse.quote(path)}')

    def require_on_main(self, sha):
        compare = self.api(f'compare/{sha}...{BRANCH}')
        if compare.get('status') not in ('ahead', 'identical') or compare.get('behind_by') != 0:
            raise Refused(f'{sha} is not on {BRANCH}')

    def tree_files(self, sha, folder):
        tree = self.api(f'git/trees/{sha}?recursive=1')
        if tree.get('truncated'):
            raise Refused('the commit tree was too large to list')
        paths = [e['path'] for e in tree['tree'] if e['type'] == 'blob' and e['path'].startswith(folder + '/')]
        if not paths or len(paths) > MAX_TREE_FILES:
            raise Refused(f'{folder}: {len(paths)} files, expected 1 to {MAX_TREE_FILES}')
        for p in paths:
            parts = p.split('/')
            if '..' in parts or '' in parts:
                raise Refused(f'unsafe path in the tree: {p}')
        return paths

    def differs(self, dest, data, mode):
        dest = self.dest(dest)
        try:
            with open(dest, 'rb') as handle:
                return not (handle.read() == data and (os.stat(dest).st_mode & 0o777) == mode)
        except OSError:
            return True

    def read(self, dest):
        try:
            with open(self.dest(dest), 'rb') as handle:
                return handle.read()
        except OSError:
            return None

    def write(self, dest, data, mode):
        """Atomic replace. Returns True when the content or mode changed."""
        if not self.differs(dest, data, mode):
            return False
        dest = self.dest(dest)
        os.makedirs(os.path.dirname(dest), mode=0o755, exist_ok=True)
        temp = dest + '.sm-deploy-new'
        with open(temp, 'wb') as handle:
            handle.write(data)
        # A replaced file keeps its owner: the Caddyfile may be readable only through its group.
        if os.path.exists(dest):
            self.keep_owner(dest, temp)
        os.chmod(temp, mode)
        os.replace(temp, dest)
        return True

    @staticmethod
    def keep_owner(source, target):
        stat = os.stat(source)
        os.chown(target, stat.st_uid, stat.st_gid)

    def tree_differs(self, files, dest):
        dest = self.dest(dest)
        current = {}
        if os.path.isdir(dest):
            for base, _dirs, names in os.walk(dest):
                for name in names:
                    full = os.path.join(base, name)
                    with open(full, 'rb') as handle:
                        current[os.path.relpath(full, dest)] = handle.read()
        return current != files

    def replace_tree(self, files, dest):
        """files: {relative path: bytes}. Swaps the whole folder; returns True when anything differs."""
        if not self.tree_differs(files, dest):
            return False
        dest = self.dest(dest)
        new, old = dest + '.sm-deploy-new', dest + '.sm-deploy-old'
        for leftover in (new, old):
            if os.path.islink(leftover):
                os.unlink(leftover)
            else:
                shutil.rmtree(leftover, ignore_errors=True)
        for rel, data in files.items():
            target = os.path.join(new, rel)
            os.makedirs(os.path.dirname(target), mode=0o755, exist_ok=True)
            with open(target, 'wb') as handle:
                handle.write(data)
            os.chmod(target, 0o644)
        if os.path.isdir(dest):
            os.rename(dest, old)
        try:
            os.rename(new, dest)
        except OSError:
            if os.path.isdir(old):
                os.rename(old, dest)
            raise
        shutil.rmtree(old, ignore_errors=True)
        return True

    def systemctl(self, *args, check=False):
        result = self.run(['/usr/bin/systemctl', *args], capture_output=True, text=True)
        if check and result.returncode != 0:
            raise RuntimeError(f'systemctl {" ".join(args)} failed: {(result.stderr or result.stdout).strip()}')
        return result

    def deploy(self, target, sha, dry_run=False):
        if target.startswith('switch:'):
            return self.switch(target, sha, dry_run)
        if 'build' in TARGETS[target]:
            return self.deploy_smserver(target, sha, dry_run)
        if 'caddy' in TARGETS[target]:
            return self.deploy_caddy(target, sha, dry_run)
        spec = TARGETS[target]
        self.require_on_main(sha)
        fetched = [(dest, self.raw(sha, src), mode) for src, dest, mode in spec['files']]
        trees = []
        for src, dest in spec['trees']:
            trees.append((dest, {p[len(src) + 1:]: self.raw(sha, p) for p in self.tree_files(sha, src)}))
        if dry_run:
            for dest, data, mode in fetched:
                log(f'{"would change" if self.differs(dest, data, mode) else "unchanged   "} {dest}')
            for dest, files in trees:
                log(f'{"would change" if self.tree_differs(files, dest) else "unchanged   "} {dest} ({len(files)} files)')
            log(f'dry run of {target} at {sha[:7]}: nothing was changed')
            return
        changed_units = set()
        for dest, data, mode in fetched:
            did = self.write(dest, data, mode)
            log(f'{"changed  " if did else "unchanged"} {dest}')
            if did and dest.startswith(SYSTEMD + '/'):
                changed_units.add(os.path.basename(dest))
        for dest, files in trees:
            did = self.replace_tree(files, dest)
            log(f'{"changed  " if did else "unchanged"} {dest} ({len(files)} files)')
        if changed_units:
            self.systemctl('daemon-reload', check=True)
        for timer in spec['timers']:
            state = self.systemctl('is-enabled', timer).stdout.strip()
            if state == 'enabled' and timer in changed_units:
                self.systemctl('restart', timer, check=True)
                log(f'restarted {timer}')
            else:
                log(f'{timer}: {state or "not installed"}, left as it was')
        log(f'deployed {target} at {sha[:7]}')

    # --- smserver (#5403) ---

    def health(self):
        """The loopback health document, or None when smserver doesn't answer."""
        try:
            doc = json.loads(self.get(HEALTH, limit=64 * 1024))
        except Exception:  # not running, not JSON, refused: all mean "not healthy"
            return None
        return doc if isinstance(doc, dict) else None

    @staticmethod
    def runs(doc, sha):
        """True when a health document reports commit `sha` (deploy.sh stamps 7 to 9 characters)."""
        commit = str((doc or {}).get('commit') or '')
        return (doc or {}).get('status') == 'ok' and len(commit) >= 7 and sha.startswith(commit)

    def wait_healthy(self, sha=None):
        for attempt in range(HEALTH_SECONDS + 1):
            if attempt:
                self.sleep(1)
            if self.systemctl('is-active', 'smserver').stdout.strip() != 'active':
                continue
            doc = self.health()
            if doc and doc.get('status') == 'ok' and (sha is None or self.runs(doc, sha)):
                return True
        return False

    def build(self, sha, work):
        """Builds the server from `work`/src as BUILD_USER with no network. Returns the binary's bytes."""
        spec = TARGETS['smserver']['build']
        built = self.now().strftime('%Y-%m-%dT%H:%M:%SZ')
        ldflags = (f'-X spokenmargins.dev/bridge/internal/api.Commit={sha[:7]} '
                   f'-X spokenmargins.dev/bridge/internal/api.Built={built}')
        out = os.path.join(work, 'smserver')
        argv = [RUNUSER, '-u', BUILD_USER, '--', '/usr/bin/env', '-i', f'HOME={BUILD_HOME}',
                f'GOCACHE={BUILD_HOME}/cache', 'GOTOOLCHAIN=local', 'GOPROXY=off', 'GOFLAGS=-mod=readonly',
                'CGO_ENABLED=0', 'GOOS=linux', 'GOARCH=amd64', GO, 'build', '-trimpath', '-ldflags', ldflags,
                '-o', out, spec['package']]
        try:
            result = self.run(argv, cwd=os.path.join(work, 'src'), capture_output=True, text=True,
                              timeout=BUILD_TIMEOUT, start_new_session=True)
        except subprocess.TimeoutExpired:
            # The timeout kills only runuser; the build user runs nothing else, so end all of its processes.
            self.run(['/usr/bin/pkill', '-KILL', '-u', BUILD_USER])
            raise RuntimeError(f'the build took over {BUILD_TIMEOUT} seconds; nothing was changed')
        if result.returncode != 0:
            raise RuntimeError(f'the build failed; nothing was changed: {(result.stderr or result.stdout).strip()[-2000:]}')
        with open(out, 'rb') as handle:
            return handle.read()

    def fetch_source(self, sha, work):
        tree = TARGETS['smserver']['build']['tree']
        for path in self.tree_files(sha, tree):
            target = os.path.join(work, 'src', path[len(tree) + 1:])
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, 'wb') as handle:
                handle.write(self.raw(sha, path))
        # The build user owns its work folder (and its parent, in case this run made it) and nothing else here.
        owner = f'{BUILD_USER}:{BUILD_USER}'
        self.run(['/usr/bin/chown', owner, os.path.dirname(work)], check=True)
        self.run(['/usr/bin/chown', '-R', owner, work], check=True)

    def deploy_smserver(self, target, sha, dry_run):
        spec = TARGETS[target]
        binary_dest = spec['build']['dest']
        self.require_on_main(sha)
        if self.systemctl('is-enabled', f'{spec["service"]}.service').stdout.strip() != 'enabled':
            raise Refused('smserver is not installed and enabled here; install it once with research/B4/deploy/deploy.sh')
        (unit_src, unit_dest, unit_mode), (conf_src, conf_dest, conf_mode) = spec['files']
        unit = render(self.raw(sha, unit_src).decode(), spec['render']).encode()
        conf = self.raw(sha, conf_src)
        now = self.health()
        same_units = not self.differs(unit_dest, unit, unit_mode) and not self.differs(conf_dest, conf, conf_mode)
        if self.runs(now, sha) and same_units:
            log(f'already running {sha[:7]}, nothing to do')
            return
        log(f'running: {(now or {}).get("commit") or "unknown (no health answer)"}; target: {sha[:7]}')
        os.makedirs(self.dest(f'{BUILD_HOME}/work'), mode=0o700, exist_ok=True)
        work = tempfile.mkdtemp(prefix=f'{sha[:7]}.', dir=self.dest(f'{BUILD_HOME}/work'))
        try:
            self.fetch_source(sha, work)
            binary = self.build(sha, work)
            self.report(binary, binary_dest, [(unit_dest, unit), (conf_dest, conf)])
            if dry_run:
                log(f'dry run of smserver at {sha[:7]}: built and checked; nothing was changed')
                return
            self.install_smserver(sha, binary, binary_dest, [(unit_dest, unit, unit_mode), (conf_dest, conf, conf_mode)])
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def report(self, binary, binary_dest, texts):
        current = self.read(binary_dest)
        log(f'binary sha256 now:   {hashlib.sha256(current).hexdigest() if current is not None else "none"}')
        log(f'binary sha256 after: {hashlib.sha256(binary).hexdigest()}')
        for dest, data in texts:
            old = (self.read(dest) or b'').decode(errors='replace')
            new = data.decode(errors='replace')
            if dest.endswith('.service'):
                for line in flag_changes(old, new):
                    log(f'NOTE: {line}')
            if old == new:
                log(f'unchanged    {dest}')
                continue
            log(f'would change {dest}:')
            for line in difflib.unified_diff(old.splitlines(), new.splitlines(), f'{dest} (now)', f'{dest} (after)', lineterm=''):
                log(line)

    def install_smserver(self, sha, binary, binary_dest, texts):
        files = [(binary_dest, binary, 0o755), *texts]
        previous = [(dest, dest + '.previous', mode) for dest, _data, mode in files]
        # Keep the running files first, every deploy. A failed copy stops here with nothing replaced.
        for dest, keep, _mode in previous:
            shutil.copy2(self.dest(dest), self.dest(keep))
        log('kept the running binary, unit and journald conf as .previous')
        unit_dest, conf_dest = texts[0][0], texts[1][0]
        changed = set()
        try:
            for dest, data, mode in files:
                if self.write(dest, data, mode):
                    changed.add(dest)
            if unit_dest in changed:
                self.systemctl('daemon-reload', check=True)
            if conf_dest in changed:
                self.systemctl('try-restart', 'systemd-journald@smserver.service')
            self.systemctl('restart', 'smserver')
            if self.wait_healthy(sha):
                log(f'deployed smserver at {sha[:7]}; healthy on 127.0.0.1:{SERVER_PORT}')
                return
            reason = 'the new smserver failed its health check'
        except Exception as error:  # a write or reload that fails part way: put everything back all the same
            reason = f'the deploy failed part way ({error!r})'
        tail = self.run(['/usr/bin/journalctl', '-u', 'smserver', '-n', '20', '--no-pager'], capture_output=True, text=True)
        healthy = self.put_back(previous)
        log((getattr(tail, 'stdout', '') or '').rstrip())
        raise RuntimeError(f'{reason}; the previous one is back '
                           + ('and healthy' if healthy else 'but not healthy; check it now'))

    def put_back(self, previous):
        """Restores every .previous file atomically (a running binary can't be opened for writing), then reloads and
        restarts. One failed file never skips the others or the restart. Returns whether the old one is healthy."""
        for dest, keep, mode in previous:
            try:
                with open(self.dest(keep), 'rb') as handle:
                    self.write(dest, handle.read(), mode)
            except OSError as error:
                log(f'could not put back {dest}: {error!r}')
        self.systemctl('daemon-reload')
        self.systemctl('try-restart', 'systemd-journald@smserver.service')
        self.systemctl('restart', 'smserver')
        return self.wait_healthy()

    # --- caddy (#7025) ---

    def statuses(self):
        """The HTTP status of each of CADDY_CHECKS, asked of this box's Caddy."""
        out = {}
        for url in CADDY_CHECKS:
            host = urllib.parse.urlsplit(url).hostname
            done = self.run(['/usr/bin/curl', '-s', '--noproxy', '*', '-o', '/dev/null', '-w', '%{http_code}',
                             '--max-time', '15', '--resolve', f'{host}:443:127.0.0.1', url],
                            capture_output=True, text=True)
            out[url] = (done.stdout or '').strip() or '000'
        return out

    def work_folder(self, parent, user, mode):
        os.makedirs(self.dest(parent), mode=mode, exist_ok=True)
        return tempfile.mkdtemp(prefix='caddy.', dir=self.dest(parent))

    def candidate_caddyfile(self, sha, live):
        """The live Caddyfile with our blocks as the commit writes them, spliced by the installed script."""
        spec = TARGETS['caddy']['caddy']
        script = self.read(EDIT_CADDYFILE)
        if script is None:
            raise Refused(f'{EDIT_CADDYFILE} is not installed; run ops/server-deploy/install-on-server.sh once')
        files = {name: self.raw(sha, f'{spec["folder"]}/{name}') for name in spec['names']}
        for name, opening in spec['names'].items():
            require_one_block(name, files[name].decode(errors='replace'), opening)
        files.update({'live': live, 'edit-caddyfile.sh': script})
        work = self.work_folder(f'{BUILD_HOME}/work', BUILD_USER, 0o700)
        try:
            for name, data in files.items():
                with open(os.path.join(work, name), 'wb') as handle:
                    handle.write(data)
            owner = f'{BUILD_USER}:{BUILD_USER}'
            self.run(['/usr/bin/chown', owner, os.path.dirname(work)], check=True)
            self.run(['/usr/bin/chown', '-R', owner, work], check=True)
            out = os.path.join(work, 'candidate')
            result = self.run([RUNUSER, '-u', BUILD_USER, '--', '/usr/bin/env', '-i', 'PATH=/usr/bin:/bin',
                               '/bin/bash', os.path.join(work, 'edit-caddyfile.sh'), os.path.join(work, 'live'), out,
                               SERVER_PORT, SERVER_ROOT], cwd=work, capture_output=True, text=True, timeout=60)
            if result.returncode != 0:
                # Its refusals name a block, never a line of the file.
                raise Refused('edit-caddyfile.sh would not edit the live Caddyfile: '
                              + redact((result.stderr or result.stdout).strip()[-500:]))
            with open(out, 'rb') as handle:
                return handle.read()
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def validate_caddyfile(self, data):
        """`caddy validate` as the caddy user, so nothing it reads or loads is read as root."""
        work = self.work_folder('/tmp', CADDY_USER, 0o1777)
        try:
            path = os.path.join(work, 'Caddyfile')
            with open(path, 'wb') as handle:
                handle.write(data)
            self.run(['/usr/bin/chown', '-R', f'{CADDY_USER}:{CADDY_USER}', work], check=True)
            result = self.run([RUNUSER, '-u', CADDY_USER, '--', '/usr/bin/env', '-i', 'HOME=/var/lib/caddy',
                               CADDY, 'validate', '--adapter', 'caddyfile', '--config', path],
                              capture_output=True, text=True, timeout=60)
            if result.returncode != 0:
                # caddy quotes the file it rejects, neighbours' lines included, so its words stay on the box.
                log_on_box(redact((result.stderr or result.stdout).strip()[-4000:]))
                raise Refused(f'caddy validate rejected the new Caddyfile; nothing changed. Its reason is in {LOG}')
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def reload_caddy(self):
        return (self.systemctl('reload', 'caddy').returncode == 0
                and self.systemctl('is-active', 'caddy').stdout.strip() == 'active')

    def changed_answers(self, before):
        """The checks that answer differently than before the reload, tried for HEALTH_SECONDS."""
        for attempt in range(HEALTH_SECONDS + 1):
            if attempt:
                self.sleep(1)
            now = self.statuses()
            # One that didn't answer before (a host this deploy adds) may answer anything below 500.
            changed = [f'{url} answered {now[url]}, was {before[url]}' for url in CADDY_CHECKS
                       if now[url] != before[url] and not (before[url] == '000' and now[url] < '500')]
            if not changed:
                return []
        return changed

    def deploy_caddy(self, target, sha, dry_run):
        dest = TARGETS[target]['caddy']['dest']
        self.require_on_main(sha)
        live = self.read(dest)
        if live is None:
            raise Refused(f'there is no {dest} here; set the web server up once with research/B4/deploy/deploy.sh')
        candidate = self.candidate_caddyfile(sha, live)
        if candidate == live:
            log(f'{dest} already matches {sha[:7]}, nothing to do')
            return
        self.validate_caddyfile(candidate)
        log(f'would change {dest}:')
        # Block by block, so no neighbouring site's line can reach the output.
        old, new = caddy_blocks(live.decode(errors='replace')), caddy_blocks(candidate.decode(errors='replace'))
        for opening in CADDY_BLOCKS:
            name = 'global options' if opening == '{' else opening[:-2]
            for line in difflib.unified_diff(old.get(opening, []), new.get(opening, []), f'{name} (now)',
                                             f'{name} (after)', n=0, lineterm=''):
                log(redact(line))
        if dry_run:
            log(f'dry run of caddy at {sha[:7]}: validated; nothing was changed')
            return
        before = self.statuses()
        mode = os.stat(self.dest(dest)).st_mode & 0o777
        backup = f'{dest}.before-sm-deploy.{self.now().strftime("%Y%m%dT%H%M%SZ")}'
        shutil.copy2(self.dest(dest), self.dest(backup))
        self.keep_owner(self.dest(dest), self.dest(backup))
        log(f'kept the old Caddyfile as {backup}')
        try:
            self.write(dest, candidate, mode)
            if not self.reload_caddy():
                reason = 'caddy would not reload'
            else:
                changed = self.changed_answers(before)
                if not changed:
                    log(f'deployed caddy at {sha[:7]}; reloaded, and every checked address answers as before')
                    return
                reason = '; '.join(changed)
        except Exception as error:
            reason = f'the deploy failed part way ({error!r})'
        self.write(dest, live, mode)
        back = self.reload_caddy()
        raise RuntimeError(f'{reason}; the old Caddyfile is back'
                           + ('' if back else ', but Caddy would not reload it; check it now'))

    def switch(self, target, sha, dry_run):
        _, name, state = target.split(':')
        if target not in SWITCH_TARGETS:
            raise Refused(f'{target} is not an allowed switch')
        self.require_on_main(sha)
        argv = [RUNUSER, '-u', 'smserver', '--', TARGETS['smserver']['build']['dest'], 'switch',
                '-public', SERVER_ROOT, name, state]
        try:
            doc = json.loads(self.read(f'{SERVER_ROOT}/api/v1/config.json') or b'{}')
            current = 'on' if doc.get('services', {}).get(name, {}).get('enabled') else 'off'
        except (ValueError, AttributeError):
            current = 'unknown'
        log(f'{name} is {current} now; requested {state} (main at {sha[:7]})')
        log('command: ' + ' '.join(argv))
        if dry_run:
            log('dry run: nothing was changed')
            return
        result = self.run(argv, capture_output=True, text=True)
        if result.returncode != 0:
            raise RuntimeError(f'smserver switch failed: {(result.stderr or result.stdout).strip()}')
        log((result.stdout or '').strip())
        log(f'switched {name} {state}')


def main(argv):
    if argv == ['--targets-for']:
        print('\n'.join(targets_for(line.strip() for line in sys.stdin if line.strip())))
        return 0
    try:
        key, target, sha, dry_run = parse_args(argv)
        log(f'request: key {key}, {target} at {sha}{" (dry run)" if dry_run else ""}')
        lock = os.open(LOCK, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            Deployer().deploy(target, sha, dry_run)
        finally:
            os.close(lock)
    except Refused as error:
        print(f'sm-deploy: {error}', file=sys.stderr)
        return 2
    except Exception as error:  # a network or filesystem failure is a failed deploy, shown to the workflow
        print(f'sm-deploy: failed: {error!r}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
