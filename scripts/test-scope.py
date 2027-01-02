#!/usr/bin/env python3
"""Map a diff to its minimum test tier (docs/workstreams/test-lane.md) and suggest what to run.

  scripts/test-scope.py                 changes since the merge base with origin/<trunk> (next), uncommitted included
  scripts/test-scope.py --base main     compare against another ref
  scripts/test-scope.py --files A B     classify these paths (no public-API check)
  scripts/test-scope.py --json          machine-readable output

The tier table is the policy; this script only applies it. If its answer and your judgment
disagree, take the higher tier and say why in the lane request.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]

APP_SOURCES = 'App/SpokenMarginsApp/Sources/SpokenMarginsApp/'
APP_TESTS = 'App/SpokenMarginsAppTests/'
UI_TESTS = 'App/SpokenMarginsAppUITests/'
SESSIONKIT = 'Packages/SessionKit/'
SESSIONKIT_TESTS = SESSIONKIT + 'Tests/'
# The developer tools built on SessionKit, in their own package (#1873). The app never links them.
SESSIONKIT_TOOLS = 'Packages/SessionKitTools/'

T0_PREFIXES = ('docs/', 'research/', 'Design/', 'references/', 'tmp/', 'Site/', '.claude/', '.github/',
               'Contracts/docs/')
T0_FILES = {'.gitignore', '.gitattributes', 'LICENSE', '.worktreeinclude'}
VALIDATED_PREFIXES = ('Contracts/', 'validation/', 'schemas/', 'traces/', 'fixtures/', 'TestPlans/')
# The research code that scripts/research_tests.py tests (and the share-link page test), so a diff there is
# T1, not docs (#1033). research_tests.py keeps its own copy; test_research_tests.py fails if they differ.
RESEARCH_TESTED_PREFIXES = ('research/B4/', 'research/B2/', 'research/D3/', 'research/C1/tools/')
BROWSER_PREFIXES = ('Tools/BrowserExtraction/',)
BROWSER_FILES = {'package.json', 'package-lock.json'}
# The web app's logic modules, tested with `node --test` on Node 24's type stripping (no installed packages).
WEB_PREFIXES = ('Web/',)
BUILD_FILES = ('project.yml', 'SpokenMarginsNative.xcodeproj/', 'Config/')

# The lane's own machinery (owner rule 2026-10-01). A PR touching any of these merges only after a clean
# Codex or Claude audit of its head, like an audio, persistence or packet change (lane_merge_rules.py, merge_blockers).
# scripts/lane_merge_rules.py and .github/ go further: only the owner merges those (lane_merge_rules.py, owner_tap_paths).
# The list: every workflow; the runner and its helpers (lane_t3.py, lane_merge_rules.py, lane_sim.py, lane_slots.py,
# lane_guard.py, lane-sim-boot, xcodebuild-lane, host-test-lane, install-lane-guard.py); the policies the
# runner loads from next (this file, hot_file_ratchet.py, merge_audit.py); verify-tests.py, which runs the
# lane's host tests and T3 plans; and the two test plans a T3 runs. Tests of the lane (scripts/tests/)
# can't break it and stay off the list, as does scripted-journeys.json (the Test Desk's list).
# The Mac's Codex audit script keeps a copy of this list (its RISKY_PATTERNS "lane").
LANE_PREFIXES = ('.github/workflows/', 'scripts/lane')
LANE_FILES = {'scripts/xcodebuild-lane', 'scripts/host-test-lane', 'scripts/install-lane-guard.py',
              'scripts/test-scope.py', 'scripts/hot_file_ratchet.py', 'scripts/merge_audit.py',
              'scripts/merge_policy.py', 'scripts/signoff_check.py',  # the merge queue's rules (#4693)
              'scripts/required_checks.py', 'scripts/dispatch_required_check.py',  # merge_policy.py loads the first (#4867)
              'scripts/owner_review_tap.py', 'scripts/real_use_proof.py',  # merge_policy.py's tap and proof rules (#5441)
              'scripts/design_queue.py',  # merge_policy.py's designed-screen rule (#5676)
              'scripts/parallel_unittest.py', 'scripts/runner_test_seconds.json',  # runner-tests' driver (#4769)
              'scripts/verify-tests.py', 'scripts/ci_step_budgets.json', 'scripts/trunk.py', 'TestPlans/AppBehavior.xctestplan', 'TestPlans/AudioAdapters.xctestplan'}
LANE_NOTE = ('Lane change: the runner merges it only after a Codex or Claude audit of the head that says "No blocking '
             'findings". The audit runs by itself once the automerge run passes. A change to scripts/lane_merge_rules.py or '
             '.github/ also needs the owner\'s merge tap: the runner never merges it.')

SESSIONKIT_RISK = {'SessionKitAudio': 'audio', 'SessionKitPersistence': 'persistence', 'SessionKitSharing': 'packet'}
SESSIONKIT_PACKET_FILES = {'SharingModels.swift', 'ShareableLinkPolicy.swift'}
# The on-device voice's player and its assembler moved from the app (#4691), where APP_AUDIO rated them audio by name;
# only these (and PreparedChunkPlan, split from PreparedAudioCoordinator.swift) keep that rating, not the rest of SessionKitSupertonic.
SESSIONKIT_AUDIO_FILES = {'SupertonicSpeechPlaybackClient.swift', 'SupertonicPreparedAudioAssembler.swift', 'PreparedChunkPlan.swift'}
PACKET_SCHEMAS = {'spoken-margins-package.schema.json', 'shared-commentary-layer.schema.json',
                  'interjection-share-revision.schema.json', 'portable-listening-map-proposal.schema.json'}
PACKET_FIXTURES = ('Contracts/fixtures/interjection-packages/', 'Contracts/fixtures/sharing/')
PERSISTENCE_FIXTURES = ('Contracts/fixtures/persistence/',)

APP_AUDIO = re.compile(r'Audio|Playback|Speech|Supertonic|RemoteControl|Media')
APP_PACKET = re.compile(r'Shar|ImportedMargin|PackageHandoff|Packet')
APP_PERSISTENCE = re.compile(r'Store\.swift$|Ledger')
APP_ORCHESTRATION = re.compile(r'Gate1AppModel\.swift$|Coordinator|Controller|Conductor|Router|Model\.swift$')
PUBLIC_API = re.compile(r'^[+-](?![+-]{2})\s*(?!//)(?:@\w+(?:\([^)]*\))?\s+)*(?:\w+\s+)*?(?:public|open)(?:\(set\))?\s+'
                        r'(?:\w+\s+)*?(?:func|var|let|class|struct|enum|protocol|init|typealias|actor|subscript|'
                        r'extension|case|associatedtype)\b')
TEST_CLASS = re.compile(r'^\s*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase', re.M)

SWIFT_TEST_LIMIT = 8

REASONS = {
    'docs': 'docs, research or tooling notes',
    'research': 'research code with its own tests (Go server, Python, Caddy script)',
    'scripts': 'repo scripts (runner tests)',
    'guard': 'lane guard hook',
    'build-script': 'script run by the Xcode build',
    'validated': 'contracts, fixtures or test plans (validators)',
    'browser': 'browser extraction JavaScript',
    'web': 'web app TypeScript',
    'sessionkit': 'SessionKit logic',
    'sessionkit-tests': 'SessionKit tests',
    'sessionkit-tools': 'SessionKit developer tools (coop-packet, phone-plan)',
    'public-api': 'SessionKit public API',
    'package-manifest': 'SessionKit package manifest',
    'audio': 'audio session, players or playback state (escalated one tier)',
    'persistence': 'persistence or migrations (escalated one tier)',
    'packet': 'packet import/export (escalated one tier)',
    'build': 'Xcode project or build settings',
    'app-ui': 'app UI',
    'app-orchestration': 'app orchestration',
    'app-tests': 'app-hosted tests',
    'ui-tests': 'UI test scripts (compile only)',
    'app-other': 'app target files',
    'ops': 'VPS and Mac ops tools, with their own Python tests',
    'android': 'Android app (its Kotlin tests, against the Swift core built for this computer)',
    'android-core': "Android's Swift core (its tests, and the Kotlin tests that call it)",
    'unknown': 'unclassified path, defaulting to a compile',
}

NOTES = {
    'packet': 'Packets (I10): a packet from this build must import into Build 29, whose reader rejects '
              'unknown keys. Keep a test that feeds the new packet to the last shipped reader; a manifest '
              'change needs the owner\'s OK.',
    'persistence': 'Persistence: the previous build must still open the database (PriorBuildPersistenceTests); '
                   'prefer new record kinds over new fields.',
    'audio': 'Audio: host and app tests fake the audio session. Audible behavior is the owner\'s T6 check. '
             'A state-machine change needs one test across a chunk boundary with lifecycle on '
             '(SupertonicClientHarness, #353).',
    'app-ui': 'If a listener would notice this change, the milestone needs a T4 journey.',
    'guard': 'After changing the guard, run scripts/install-lane-guard.py so new sessions use it.',
    'ui-tests': 'Scripted journeys run when a phone build is cut and before an upload, never per PR or on a tip. Name the '
                'journey the script covers in the PR, and add a new script to TestPlans/scripted-journeys.json '
                'under probation (docs/journeys.md, Scripted journeys).',
}

# The per-PR check runs both (Android/scripts/compile-check.sh, #7259). The core first: without it 111 Kotlin tests skip.
ANDROID_TESTS = ['bash Android/scripts/build-core.sh host', 'cd Android && ./gradlew testDebugUnitTest']
ANDROID_CORE_TESTS = ['swift test --package-path Android/bridge']

T2_COMMANDS = [
    "scripts/xcodebuild-lane -project SpokenMarginsNative.xcodeproj -scheme SpokenMarginsApp "
    "-destination 'generic/platform=iOS Simulator' build-for-testing",
    "scripts/xcodebuild-lane -project SpokenMarginsNative.xcodeproj -scheme SpokenMarginsApp "
    "-destination 'generic/platform=iOS' build",
]


class Finding:
    def __init__(self, path, tier, category, swift_filters=(), app_tests=(), commands=()):
        self.path, self.tier, self.category = path, tier, category
        self.swift_filters, self.app_tests, self.commands = list(swift_filters), list(app_tests), list(commands)

    def as_dict(self):
        return {'path': self.path, 'tier': f'T{self.tier}', 'category': self.category,
                'reason': REASONS[self.category]}


def test_classes(files):
    names = []
    for path in files:
        try:
            names.extend(TEST_CLASS.findall(path.read_text(errors='replace')))
        except OSError:
            continue
    return sorted(set(names))


def sessionkit_filters(root, path):
    """Test classes for a SessionKit source file: FooTests for Foo.swift, else tests importing its target."""
    tests = sorted((root / SESSIONKIT_TESTS).glob('*/*.swift'))
    stem = Path(path).stem
    named = [t for t in tests if t.stem.startswith(stem) and t.stem.endswith('Tests')]
    if named:
        return test_classes(named)
    parts = Path(path).parts
    target = parts[parts.index('Sources') + 1] if 'Sources' in parts else None
    if not target:
        return []
    importing = re.compile(rf'^\s*(?:@testable\s+)?import\s+{re.escape(target)}\s*$', re.M)
    return test_classes([t for t in tests if importing.search(t.read_text(errors='replace'))])


def app_test_classes(root, path):
    stem = Path(path).stem
    return test_classes(t for t in sorted((root / APP_TESTS).glob('*.swift'))
                        if t.stem.startswith(stem) and t.stem.endswith('Tests'))


# #3448: the app test classes that reach a changed app source file, found by following names. The name match above
# (FooTests for Foo.swift) misses a file whose behavior a test reaches through a caller: #3412 changed which Margins
# count as Skim stops in Gate1AppModel+SkimStops.swift, no test is named for it, and three LocalAudioListeningPackageTests
# failed on main afterwards. A hop is one step along the call sites: take the names a file declares, find the source
# files that mention them, take the members that hold those mentions, and so on. A test class that mentions any name on
# the way is suggested. It is a net, not a proof: it reads names, not types, and misses a call through a string or a key
# path. A name mentioned in more than REACH_FANOUT files (a shared type, a common word) is too common to follow.
REACH_HOPS = 3
REACH_FANOUT = 9
# The extra tests a diff may add (about 5 minutes with the boot; a class runs whole). The nearest hops go first; a class
# that does not fit is named in the note with its test count, so the lead can add it by hand when the diff warrants it.
REACH_MAX_TESTS = 100
REACH_LISTED = 5  # how many left-out classes the note names
# #3480: AudioLoopback classes record what the Mac plays and need BlackHole, which the hosted Mac lacks, so a run that
# includes one without it comes back INCONCLUSIVE ("unexpected skip"). Following names reaches them through a shared
# helper in diffs that touch no audio file (#3468: hidden-sender loaders and Settings), so they are only reached when a
# changed file is an audio file. A test class named for the changed file, or named in a `tests:` line, is unaffected.
REACH_AUDIO_DEVICE_CLASS = re.compile(r'^AudioLoopback')
TEST_METHOD = re.compile(r'^\s*(?:@\w+\s+)*func test\w*\(')
WORD = re.compile(r'[A-Za-z_]\w*')
MEMBER_DECL = re.compile(
    r'^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*((?:(?:private|fileprivate|internal|public|open|package|static|final|override|mutating|'
    r'nonisolated|nonmutating|consuming|borrowing|distributed|isolated|lazy|weak|unowned|indirect|convenience|required|'
    r'dynamic|class)(?:\(\w+\))?\s+)*)(func|var|let|struct|enum|'
    r'class|protocol|actor|typealias|case|extension)\s+`?(\w+)((?:\s*,\s*`?\w+)*)')
# An init or subscript has no name to follow, but its body belongs to it, not to the member declared above it.
NAMELESS_DECL = re.compile(r'^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|internal|public|open|convenience|'
                           r'required|override|nonisolated|isolated|static|class|final|package)(?:\(\w+\))?\s+)*(?:init[?!]?\s*[(<]|'
                           r'subscript\s*[(<]|'
                           r'deinit\b)')
TYPE_KINDS = {'struct', 'enum', 'class', 'protocol', 'actor', 'extension'}


def string_end(text, i):
    """The index after the Swift string literal that starts at <i> (#, ", or a raw or multi-line opener), or None when
    <i> starts no string. A string is kept whole, interpolations and the strings inside them included."""
    size, hashes = len(text), 0
    while text.startswith('#', i + hashes):
        hashes += 1
    if not text.startswith('"', i + hashes):
        return None
    multiline = text.startswith('"""', i + hashes)
    quote = '"""' if multiline else '"'
    end, escape = quote + '#' * hashes, '\\' + '#' * hashes
    j = i + hashes + len(quote)
    while j < size:
        if text.startswith(end, j):
            return j + len(end)
        if not multiline and text[j] == '\n':
            return j
        if text.startswith(escape + '(', j):
            j = interpolation_end(text, j + len(escape) + 1)
        elif text.startswith(escape, j):
            j += len(escape) + 1
        else:
            j += 1
    return size


def interpolation_end(text, i):
    """The index after the ) that closes a \\( interpolation whose code starts at <i>: parentheses nest, and a string
    inside it is skipped whole, so a // or /* in that string does not start a comment."""
    depth, size = 1, len(text)
    while i < size and depth:
        end = string_end(text, i) if text[i] in '#"' else None
        if end is not None:
            i = end
            continue
        depth += {'(': 1, ')': -1}.get(text[i], 0)
        i += 1
    return i


def strip_comments(text):
    """The lines of Swift <text> with // and /* */ comments (which nest) blanked, one output line per input line so that
    an index means the same line to git. A // inside a string literal is not a comment: file:///tmp, "https://x", a raw
    string #"//"# and a multi-line string are kept whole."""
    out, i, size, depth = [], 0, len(text), 0
    while i < size:
        char = text[i]
        if depth:
            if text.startswith('/*', i):
                depth += 1
                out.append('  ')
                i += 2
            elif text.startswith('*/', i):
                depth -= 1
                out.append('  ')
                i += 2
            else:
                out.append(char if char == '\n' else ' ')
                i += 1
        elif text.startswith('//', i):
            while i < size and text[i] != '\n':
                i += 1
        elif text.startswith('/*', i):
            depth = 1
            out.append('  ')
            i += 2
        elif text.startswith('#/', i) and text.find('/#', i + 2) >= 0:  # an extended regex literal #/ ... /#
            end = text.find('/#', i + 2) + 2
            out.append(text[i:end])
            i = end
        elif char in '#"' and string_end(text, i) is not None:
            end = string_end(text, i)
            out.append(text[i:end])
            i = end
        else:
            out.append(char)
            i += 1
    return [line.rstrip('\r') for line in ''.join(out).split('\n')]


# {absolute path: (text, lines without comments)}. strip_comments is the slow part of a scope (about 15 s for the app's
# sources and tests), and sm_status classifies every open PR in one process, so each file's text is stripped once and
# again only when the text changed (#6444). Reading a file is cheap; comparing its text, not its modification time, keeps
# a rewrite inside one clock tick from being missed. Callers must not change the lists they get back.
_STRIPPED = {}


def stripped_lines(path):
    """strip_comments of the file at <path>, worked out again only when its text changed."""
    text = path.read_text(errors='replace')
    cached = _STRIPPED.get(str(path))
    if cached and cached[0] == text:
        return cached[1]
    lines = strip_comments(text)
    _STRIPPED[str(path)] = (text, lines)
    return lines


# Values worked out from the cached lists above, keyed by those lists' identities: a file's words and declarations, and
# the test counts of a set of files, are worked out again only when one of the lists is new (#6444).
_DERIVED = {}


def derived(kind, inputs, compute):
    """compute(), or its value from an earlier call with the same <kind> and the very same <inputs> objects."""
    inputs = tuple(inputs)
    key = (kind,) + tuple(map(id, inputs))
    hit = _DERIVED.get(key)
    if hit is not None and all(a is b for a, b in zip(hit[0], inputs)):
        return hit[1]
    value = compute()
    _DERIVED[key] = (inputs, value)
    return value


def file_words(lines):
    """The set of identifiers in a file's <lines>. Shared: callers must not change it."""
    return derived('words', [lines], lambda: frozenset(WORD.findall('\n'.join(lines))))


def swift_sources(root, prefix):
    """{path: lines without comments} for every Swift file under <prefix>."""
    found = {}
    for path in sorted((root / prefix).glob('**/*.swift')):
        try:
            found[str(path.relative_to(root))] = stripped_lines(path)
        except OSError:
            continue
    return found


def member_declarations(lines, extensions=None):
    """(line index, indent, name) of each declaration that is a member of a type or a top-level one. A local let or
    func inside a function body is not one: no other file can name it. An init or subscript has no name to follow, but
    its body belongs to it, not to the member declared above it: it is listed with the name None. When <extensions> is a
    list, each extension is appended to it as (line index, indent, the extended type's name, the last part of a dotted
    one): not a member, but the type a nameless member inside it stands for."""
    stack, found = [], []  # stack: (indent, kind) of the open declarations
    for index, line in enumerate(lines):
        nameless = NAMELESS_DECL.match(line)
        if nameless:
            indent = len(nameless.group(1))
            while stack and stack[-1][0] >= indent:
                stack.pop()
            if not stack or stack[-1][1] in TYPE_KINDS:
                found.append((index, indent, None))
            stack.append((indent, 'init'))
            continue
        match = MEMBER_DECL.match(line)
        if not match or match.group(4) in ('let', 'var'):  # `case let x` in a switch is a pattern, not a declaration
            continue
        indent, kind, name = len(match.group(1)), match.group(3), match.group(4)
        more = WORD.findall(match.group(5)) if kind == 'case' else []  # `case one, two` declares both
        while stack and stack[-1][0] >= indent:
            stack.pop()
        if not stack or stack[-1][1] in TYPE_KINDS:
            # An extension names the type it extends: that type is not a thing the change declares.
            if kind != 'extension':
                found.extend((index, indent, each) for each in [name] + more)
            elif extensions is not None:
                extensions.append((index, indent, re.search(r'extension\s+([\w.]+)', line).group(1).split('.')[-1]))
        stack.append((indent, kind))
    return found


def declarations_and_extensions(lines):
    """(member_declarations(lines), the extensions it lists) for one file."""
    extensions = []
    return member_declarations(lines, extensions), extensions


def holder_at(holders, index, indent):
    """The (index, indent, name) of the member that holds the line at <index>, indented by <indent>: the nearest
    declaration at or above it with a smaller indent. None when there is none."""
    held = None
    for holder in holders:
        if holder[0] == index or (holder[0] < index and holder[1] < indent):
            held = holder
    return held


def holder_at_before(holders, holder):
    """The member that holds <holder>'s own declaration line (its parent), or None."""
    around = [other for other in holders if other[0] < holder[0] and other[1] < holder[1]]
    return around[-1] if around else None


def type_around(holders, extensions, holder):
    """The name of the type around a nameless <holder> (an init): the nearest named member or extension that holds it."""
    around = holder_at_before(holders, holder)
    outer = [other for other in extensions if other[0] < holder[0] and other[1] < holder[1]]
    if outer and (around is None or around[0] < outer[-1][0]):
        return outer[-1][2]
    return around[2] if around else None


def test_counts(tests):
    """{class name: number of test methods} for the XCTestCase classes in <tests> ({path: lines})."""
    return dict(derived('test_counts', tests.values(), lambda: count_tests(tests)))


def count_tests(tests):
    counts, current = {}, None
    for lines in tests.values():
        for line in lines:
            declared = TEST_CLASS.match(line)
            if declared:
                current = declared.group(1)
                counts[current] = 0
            elif current and TEST_METHOD.match(line):
                counts[current] += 1
    return counts


def reaching_classes(root, changed, skip=()):
    """App test classes that reach the changed app source files, nearest first, within REACH_MAX_TESTS.

    <skip> are the classes already running by file name: they neither spend the budget nor count as left out.

    Returns ([class names to run], [(class name, test count) that did not fit]). Empty when the test or source folder
    is missing (a synthetic tree)."""
    sources, tests = swift_sources(root, APP_SOURCES), swift_sources(root, APP_TESTS)
    changed = [path for path in changed if path in sources]
    if not changed or not tests:
        return [], []
    audio_diff = any(APP_AUDIO.search(Path(path).name) for path in changed)
    words = {path: file_words(lines) for path, lines in {**sources, **tests}.items()}
    extended = {path: [] for path in sources}
    members = {}
    for path, lines in sources.items():
        found, extensions = derived('members', [lines], lambda: declarations_and_extensions(lines))
        members[path] = found
        extended[path].extend(extensions)

    def fanout(name):
        return sum(name in w for w in words.values())

    def common(name):
        return fanout(name) > REACH_FANOUT

    frontier = {name for path in changed for _, _, name in members[path] if name}
    seen, classes = set(frontier), []
    for _ in range(REACH_HOPS):
        frontier = {name for name in frontier if not common(name)}
        if not frontier:
            break
        for path in sorted(tests):
            if words[path] & frontier:
                for name in TEST_CLASS.findall('\n'.join(tests[path])):
                    if name not in classes and (audio_diff or not REACH_AUDIO_DEVICE_CLASS.match(name)):
                        classes.append(name)
        reached = set()
        for path, lines in sources.items():
            if not words[path] & frontier:
                continue
            holders = members[path]
            for index, line in enumerate(lines):
                if not frontier & set(WORD.findall(line)):
                    continue
                # The member that holds this line. An init body belongs to the init, which has no name to follow: the
                # type around it stands for it (not the member declared above it).
                held = holder_at(holders, index, len(line) - len(line.lstrip()))
                name = held[2] if held else None
                if held and name is None:
                    name = type_around(holders, extended[path], held)
                if name:
                    reached.add(name)
        frontier = reached - seen
        seen |= reached
    counts, picked, left_out, total = test_counts(tests), [], [], 0
    for name in (name for name in classes if name not in skip):
        if total + counts.get(name, 0) <= REACH_MAX_TESTS:
            picked.append(name)
            total += counts.get(name, 0)
        else:
            left_out.append((name, counts.get(name, 0)))
    return picked, left_out


def build_scripts(root):
    try:
        text = (root / 'project.yml').read_text()
    except OSError:
        return set()
    return set(re.findall(r'scripts/[\w.-]+', text))


def is_lane_path(path):
    """Whether a changed path is part of the lane itself (LANE_PREFIXES, LANE_FILES)."""
    return path.startswith(LANE_PREFIXES) or path in LANE_FILES


def classify_path(root, path, diff_text='', build_script_paths=frozenset()):
    name = Path(path).name
    if path.startswith(RESEARCH_TESTED_PREFIXES) and not path.endswith('.md'):
        return Finding(path, 1, 'research', commands=['.venv/bin/python scripts/research_tests.py'])
    if path.endswith('.md') or path in T0_FILES or path.startswith(T0_PREFIXES):
        return Finding(path, 0, 'docs')
    if path.startswith('scripts/'):
        if path in build_script_paths:
            return Finding(path, 2, 'build-script', commands=T2_COMMANDS)
        runner = ['.venv/bin/python -m unittest discover -s scripts/tests']
        return Finding(path, 1, 'guard' if name == 'lane_guard.py' else 'scripts', commands=runner)
    if path.startswith('Android/'):
        if path.startswith('Android/bridge/Tests/'):
            return Finding(path, 1, 'android-core', commands=ANDROID_CORE_TESTS)
        if path.startswith('Android/bridge/'):
            return Finding(path, 1, 'android-core', commands=ANDROID_CORE_TESTS + ANDROID_TESTS)
        return Finding(path, 1, 'android', commands=ANDROID_TESTS)
    if path.startswith('ops/'):
        # VPS and Mac ops tools (the Dial gate, the Codex audit): nothing reaches the app, and --plan fast
        # runs each ops folder's own tests (verify-tests.py, ops_steps).
        folder = '/'.join(Path(path).parts[:2]) if len(Path(path).parts) > 2 else 'ops'
        return Finding(path, 1, 'ops', commands=[f'.venv/bin/python -m unittest discover -s {folder}'])
    if path.startswith(BROWSER_PREFIXES) or path in BROWSER_FILES:
        return Finding(path, 1, 'browser', commands=['npm run test:browser-extraction'])
    if path.startswith(WEB_PREFIXES):
        return Finding(path, 1, 'web', commands=['npm run test:web'])
    if path.startswith(PERSISTENCE_FIXTURES):
        return Finding(path, 2, 'persistence', swift_filters=['PriorBuildPersistenceTests', 'Build29UpgradeProgressTests'],
                       commands=['.venv/bin/python scripts/validate-contracts.py'] + T2_COMMANDS)
    if path.startswith(PACKET_FIXTURES) or (path.startswith('Contracts/schemas/') and name in PACKET_SCHEMAS):
        return Finding(path, 2, 'packet', swift_filters=['SharingTests'],
                       commands=['.venv/bin/python scripts/validate-contracts.py'] + T2_COMMANDS)
    if path.startswith(VALIDATED_PREFIXES):
        return Finding(path, 1, 'validated', commands=[
            '.venv/bin/python scripts/validate-contracts.py',
            '.venv/bin/python scripts/validate-surface-contracts.py',
            '.venv/bin/python scripts/test_inventory.py'])
    if path.startswith(SESSIONKIT_TOOLS):
        return Finding(path, 1, 'sessionkit-tools', commands=['bash scripts/run-sessionkit-tests.sh --tools'])
    if path.startswith(SESSIONKIT):
        if path.startswith(SESSIONKIT_TESTS):
            return Finding(path, 1, 'sessionkit-tests', swift_filters=test_classes([root / path]))
        if name in ('Package.swift', 'Package.resolved'):
            return Finding(path, 2, 'package-manifest', commands=T2_COMMANDS)
        parts = Path(path).parts
        target = parts[parts.index('Sources') + 1] if 'Sources' in parts else ''
        filters = sessionkit_filters(root, path)
        risk = (SESSIONKIT_RISK.get(target) or ('packet' if name in SESSIONKIT_PACKET_FILES else None)
                or ('audio' if name in SESSIONKIT_AUDIO_FILES else None))
        if risk:
            return Finding(path, 2, risk, swift_filters=filters, commands=T2_COMMANDS)
        if any(PUBLIC_API.match(line) for line in diff_text.splitlines()):
            return Finding(path, 2, 'public-api', swift_filters=filters, commands=T2_COMMANDS)
        return Finding(path, 1, 'sessionkit', swift_filters=filters)
    if path.startswith(BUILD_FILES):
        return Finding(path, 2, 'build', commands=T2_COMMANDS)
    if path.startswith(UI_TESTS):
        # Scripted journeys compile in the PR's build and run only in the integration run (#445), so a UI test
        # file never escalates to T3, whatever its name, and adds no classes to a T3 request.
        return Finding(path, 2, 'ui-tests', commands=T2_COMMANDS)
    if path.startswith(APP_TESTS):
        return Finding(path, 3, 'app-tests', app_tests=test_classes([root / path]), commands=T2_COMMANDS)
    if path.startswith('App/'):
        if path.startswith('App/SpokenMarginsShareExtension/') or (
                path.endswith('.swift') and APP_PACKET.search(name)):
            category = 'packet'
        elif not path.endswith('.swift'):
            category = 'app-other'
        elif APP_AUDIO.search(name):
            category = 'audio'
        elif APP_PERSISTENCE.search(name):
            category = 'persistence'
        elif APP_ORCHESTRATION.search(name):
            category = 'app-orchestration'
        else:
            category = 'app-ui'
        commands = list(T2_COMMANDS)
        if path.endswith(('.js', '.mjs')):
            commands.insert(0, 'npm run test:browser-extraction')
        tier = 2 if category in ('app-ui', 'app-other') else 3
        tests = app_test_classes(root, path) if path.endswith('.swift') else []
        return Finding(path, tier, category, app_tests=tests, commands=commands)
    return Finding(path, 2, 'unknown', commands=T2_COMMANDS)


# #6314: the app test classes that use a type a changed SessionKit source declares. reaching_classes follows app
# sources only, so #6305 changed InterruptionBackgroundHold's behaviour, the scope named only SessionKit suites, and
# MediaPlaybackInterruptionTests (which builds the hold with its own timings) first failed on main-t3. A class that
# names a declared type directly is suggested; it is one hop, by name, and shares REACH_MAX_TESTS with reaching_classes.
SESSIONKIT_SOURCES = SESSIONKIT + 'Sources/'


def sessionkit_reaching_classes(root, changed, skip=(), budget=REACH_MAX_TESTS):
    """([app test classes that name a type a changed SessionKit source declares], [(class, test count) over budget])."""
    changed = [path for path in changed if path.startswith(SESSIONKIT_SOURCES) and path.endswith('.swift')]
    if not changed:
        return [], []
    tests = swift_sources(root, APP_TESTS)
    if not tests:
        return [], []
    names = set()
    for path in changed:
        try:
            lines = stripped_lines(root / path)
        except OSError:
            continue
        # Top-level types only: a nested `Outcome` or `Record` is too common a word to follow, and a test that uses one
        # names the type around it.
        for index, indent, name in member_declarations(lines):
            if name and indent == 0 and re.match(r'\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:\w+\s+)*(?:struct|enum|class|protocol|actor)\s', lines[index]):
                names.add(name)
    words = {path: file_words(lines) for path, lines in tests.items()}
    names = {name for name in names if sum(name in w for w in words.values()) <= REACH_FANOUT}
    audio_diff = any(Path(path).name in SESSIONKIT_AUDIO_FILES or '/SessionKitAudio/' in path for path in changed)
    classes = []
    for path in sorted(tests):
        if words[path] & names:
            for name in TEST_CLASS.findall('\n'.join(tests[path])):
                if name not in classes and name not in skip and (audio_diff or not REACH_AUDIO_DEVICE_CLASS.match(name)):
                    classes.append(name)
    counts, picked, left_out, total = test_counts(tests), [], [], 0
    for name in classes:
        if total + counts.get(name, 0) <= budget:
            picked.append(name)
            total += counts.get(name, 0)
        else:
            left_out.append((name, counts.get(name, 0)))
    return picked, left_out


def classify(paths, diffs=None, root=ROOT):
    diffs = diffs or {}
    scripts = build_scripts(root)
    findings = [classify_path(root, p, diffs.get(p, ''), scripts) for p in sorted(set(paths))]
    tier = max((f.tier for f in findings), default=0)
    commands, filters, app_tests, notes = [], [], [], []
    for finding in findings:
        for command in finding.commands:
            if command not in commands:
                commands.append(command)
        filters.extend(f for f in finding.swift_filters if f not in filters)
        app_tests.extend(t for t in finding.app_tests if t not in app_tests)
        note = NOTES.get(finding.category)
        if note and note not in notes:
            notes.append(note)
    reach, left_out = reaching_classes(root, [f.path for f in findings if f.path.endswith('.swift')], skip=app_tests)
    # One count for the whole sum: a generator that called swift_sources per class rescanned the tests each time (#6444).
    counts = test_counts(swift_sources(root, APP_TESTS)) if reach else {}
    spent = sum(counts.get(name, 0) for name in reach)
    kit_reach, kit_left_out = sessionkit_reaching_classes(root, [f.path for f in findings], skip=app_tests + reach,
                                                          budget=REACH_MAX_TESTS - spent)
    if kit_reach:
        app_tests.extend(name for name in kit_reach if name not in app_tests)
        notes.append('Used by app tests (#6314): ' + ', '.join(kit_reach) + ' name a type this SessionKit change '
                     'declares. Optional, never holds the merge (#4572); to run them: gh workflow run branch-t3.yml '
                     f"--ref main -f branch=<branch> -f tests='{' '.join(kit_reach)}' -f pr=<n>.")
    left_out = left_out + [entry for entry in kit_left_out if entry not in left_out]
    extra = [name for name in reach if name not in app_tests]
    if extra:
        app_tests.extend(extra)
        notes.append('Reached by name (#3448): ' + ', '.join(extra)
                     + ' use something this diff changes or something that calls it. A T3 request runs them too.')
    if left_out:
        notes.append('Reached by name but over the ' + str(REACH_MAX_TESTS) + '-test budget (#3448), so not added: '
                     + ', '.join(f'{name} ({count} tests)' for name, count in left_out[:REACH_LISTED])
                     + (f' and {len(left_out) - REACH_LISTED} more' if len(left_out) > REACH_LISTED else '')
                     + '. Name one in the T3 `tests:` line when the diff touches what it checks.')
    if filters:
        swift = ('bash scripts/run-sessionkit-tests.sh' if len(filters) > SWIFT_TEST_LIMIT else
                 f"swift test --package-path Packages/SessionKit --filter '{'|'.join(filters)}'")
        commands.insert(0, swift)
    lane = None
    if tier >= 3:
        tests = ', '.join(f'SpokenMarginsAppTests/{t}' for t in app_tests) or '<the app test classes that cover it>'
        lane = f'/lane T3\ntests: {tests}'
    lane_paths = [f.path for f in findings if is_lane_path(f.path)]
    if lane_paths:
        notes.append(LANE_NOTE)
    top = [f for f in findings if f.tier == tier]
    # app_tests: the classes the lane runner adds to every T3 request for this diff (#351).
    # lane_paths: the changed paths that are part of the lane; the runner merges those only after an audit.
    return {'tier': f'T{tier}', 'why': sorted({REASONS[f.category] for f in top}),
            'files': [f.as_dict() for f in findings], 'run': commands, 'lane_request': lane, 'notes': notes,
            'app_tests': app_tests, 'lane_paths': lane_paths}


# #2596: the hosted Mac checks (hosted-portable.yml: SessionKit core and Mac rest) prove nothing for a diff that
# reaches no Swift input, yet 22 of 62 PRs in a day were such diffs and spent 23% of the Mac minutes. A diff needs the
# Mac checks unless EVERY changed path is on the not-needed list below; a path nobody listed is needed (fail safe).
# The workflow's `scope` job and lane-runner.py both ask mac_checks_required, so the checks that run and the checks
# the runner waits for cannot disagree about a diff (the runner reads this file from the base branch).
# What the SessionKit tests read by path outside App/ (scripts/sessionkit_pass.py READS holds these and the App/ reads;
# test_mac_checks_scope.py checks that every READS entry needs the Mac, App/ ones only when MAC_APP_READS names them).
MAC_READS = ('Packages/SessionKit/', 'Contracts/', 'research/C2/frontend/', 'research/B2/', 'research/B4/',
             'research/C2/pocket/', 'research/C2/passages.json', 'research/C2/results/darwin/',
             'Site/onboarding/catalog/', 'Site/onboarding/v1/', 'Site/friends/index.html', 'README.md', 'traces/',
             'fixtures/')
# The App/ paths that tests only a Mac runs still read (#3538). test_mac_checks_scope.py fails on any other, so a text-only
# read goes to SessionKitCoreTests, which also runs on Linux, instead of keeping App/ diffs on the Mac. Every other App/
# path needs no Mac check (#3540): the Linux portable job runs the core tests that read it. No per-PR app build either
# since 2026-11-18 (#3539 retired): main-t3.yml compiles main on a schedule (#4616) and bisect cuts a break (#4574).
MAC_APP_READS = (
    # SharingLoopTourFixtureTests: reads its packets with SessionKitSharing, which imports ShazamKit and AudioToolbox.
    'App/TestFixtures/',
    # KittenRendererTests: the real voice, through AVFoundation and the ONNX runtime.
    'App/SpokenMarginsApp/Resources/Kitten/',
    # SupertonicDownloadedModelTests: its hashes against the real model, in SessionKitSupertonic.
    'App/SpokenMarginsApp/Resources/Supertonic/',
    # The same, and VoiceCatalogCoordinatorTests, which is compiled out on Linux (canImport(CryptoKit)).
    'App/SpokenMarginsApp/Resources/VoiceCatalog/',
    # WelcomePieceBundleTests: the welcome audio's chapters and duration through AVFoundation, and its packet through
    # SessionKitSharing (#4712).
    'App/SpokenMarginsApp/Resources/Welcome/',
)
# Swift inputs and the machinery of the Mac jobs.
MAC_PREFIXES = MAC_READS + ('Packages/', 'Config/', 'TestPlans/', 'SpokenMarginsNative.xcodeproj/',
                            '.github/actions/', 'ops/disk/', 'ops/power/')
# The workflows that define a job on a Mac: a change to one is a change to a Mac job, so the Mac checks prove it.
# A workflow whose jobs all run on ubuntu-latest (merge-policy.yml, merge-queue-label-bridge.yml, ...) needs no Mac: its
# tests run in the portable Linux job. Until 2026-11-19 every workflow counted, and a Linux-only workflow PR held a
# hosted Mac for about 30 minutes (#4724). test_mac_checks_scope.py fails when a workflow with any other runner is
# missing here, so a new Mac workflow can't slip out of the rule.
MAC_WORKFLOWS = frozenset('.github/workflows/' + name for name in (
    'hosted-app-macos.yml', 'hosted-integration.yml', 'hosted-journeys.yml', 'hosted-portable.yml', 'hosted-web.yml',
    'branch-t3.yml', 'main-t3.yml', 'main-slow.yml', 'phone-build.yml', 'shipped-build-compat.yml', 'testflight-owner.yml',
    'testflight-upload.yml'))
MAC_FILES = {'project.yml', 'Package.swift', 'Package.resolved', 'requirements-dev.txt', '.nvmrc'} | MAC_WORKFLOWS
# scripts/ files that drive the Mac jobs, or that the Apple-tool runner tests (verify-tests.py
# PORTABLE_RUNNER_TESTS_LEFT_OUT) exercise: matched on the file name, in scripts/ and scripts/tests/.
MAC_SCRIPT_NAME = re.compile(r'lane|verif|test-scope|test_scope|phone|sim[_-]|sessionkit|xcode|host|audio|freeze|'
                             r'build29|shipped|bootstrap|slots|ledger|package|fast|trunk', re.I)
# Helpers the name match misses that the Mac-only code imports or runs (phone-build, ops/disk,
# verify-tests.py). test_mac_checks_scope.py walks that code's imports and fails when one is missing here.
MAC_SCRIPT_FILES = {'sm_paths.py', 'sm_build_cache.py', 'comment_trust.py', 'setup-worktree.sh', 'merge_audit.py',
                    'simctl_preflight.py', 'test_inventory.py', 'third_party_notices.py', 'node_modules_drift.py',
                    'check_posterboard_repair.py', 'ops_checkout.py', 'workflow_yaml.py', 'test_workflow_files.py',
                    'parallel_unittest.py', 'runner_test_seconds.json',
                    'slow_tier.py', 'main_slow.py',  # verify-tests.py --leave-out-slow and --plan slow, main-slow.yml (#5145)
                    'swift_scan_tests.py',  # verify-tests.py's readers scope (#5220)
                    'main_t3_gate.py',  # phone-build's release gate on main-t3 (#4575)
                    'simulator_arch.py',  # verify-tests.py's and release_launch.py's simulator slice (#6176)
                    'ci_step_budgets.json'}  # verify-tests.py's step ceilings, which bound Mac-only steps too
# Web/ (#3535): no Mac check reads it. Its tests run in --plan fast-portable and in hosted web's Playwright job.
# A Swift file under Web/ still needs the Mac, by the suffix test below.
MAC_NOT_NEEDED_PREFIXES = ('docs/', 'Design/', 'references/', 'tmp/', '.claude/', 'research/', 'Site/', 'ops/',
                           '.github/', 'Tools/BrowserExtraction/', 'Contracts/docs/') + WEB_PREFIXES
MAC_NOT_NEEDED_FILES = T0_FILES | BROWSER_FILES | {'AGENTS.md', 'CLAUDE.md'}


def mac_check_reason(path):
    """Why <path> needs the hosted Mac checks, or None when it does not."""
    if path.startswith('App/'):  # #3540: only the paths a Mac-only test still reads
        return f'{path} is read by a test only a Mac runs' if path.startswith(MAC_APP_READS) else None
    if path.startswith(MAC_PREFIXES) or path in MAC_FILES or path.endswith(('.swift', '.xcodeproj')):
        return f'{path} is a Swift input or part of the Mac jobs'
    if path.startswith('scripts/'):
        if MAC_SCRIPT_NAME.search(Path(path).name) or Path(path).name in MAC_SCRIPT_FILES:
            return f'{path} drives or is tested by the Mac jobs'
        return None
    if path.startswith(MAC_NOT_NEEDED_PREFIXES) or path in MAC_NOT_NEEDED_FILES or path.endswith('.md'):
        return None
    return f'{path} is not on the list of paths the Mac checks can ignore'


# The merge queue's app compile (hosted-portable.yml `app-compile`, 2026-11-20). No required check compiled the app,
# so a Swift error in App/ passed every gate and broke main (#4602's FollowListsScreen.swift, about 2.5 hours, #4750).
# The job builds the app for the simulator in each merge group whose diff reaches an app build input, and only there:
# once per group, never per push (the per-PR builds of 2026-11-18 queued for 1 to 2.5 hours). An app build input is
# what project.yml compiles or bundles, the package it links, and the job's own machinery. test_test_scope.py checks
# that every `path:` and SRCROOT script in project.yml is one, so a new target can't slip out of the rule.
APP_COMPILE_PREFIXES = ('App/', 'Packages/', 'Config/', 'SpokenMarginsNative.xcodeproj/', 'Contracts/fixtures/',
                        'Contracts/traces/', 'Contracts/voice-models/', 'Site/onboarding/catalog/', 'TestPlans/')
# Not linked into the app or its test bundle. Packages/SessionKit/Tests/ShippedReader/ is: it is the library product
# ShippedPacketReader (Package.swift), which SpokenMarginsAppTests links (project.yml) and imports.
APP_COMPILE_NOT_PREFIXES = ('Packages/SessionKit/Tests/', 'Packages/SessionKitTools/')
APP_COMPILE_LINKED_TESTS = ('Packages/SessionKit/Tests/ShippedReader/',)
APP_COMPILE_FILES = {'project.yml', '.github/workflows/hosted-portable.yml', 'scripts/ci-cas-cache.sh',
                     'scripts/normalize-embedded-framework-minimum-os.sh'}


def app_compile_reason(path):
    """Why <path> needs the merge queue's app compile, or None when it does not."""
    if path.startswith(APP_COMPILE_NOT_PREFIXES) and not path.startswith(APP_COMPILE_LINKED_TESTS):
        return None
    if path.startswith(APP_COMPILE_PREFIXES) or path in APP_COMPILE_FILES or path.endswith(('.swift', '.xcconfig')):
        return f'{path} is an app build input'
    return None


def app_compile_required(paths):
    """(required, reason) for the merge queue's app compile. An empty list is required: nothing is known."""
    paths = list(paths)
    if not paths:
        return True, 'no changed paths were given'
    for path in sorted(paths):
        why = app_compile_reason(path)
        if why:
            return True, why
    return False, 'app compile not required: no app build inputs'


def mac_checks_required(paths):
    """(required, reason) for the hosted Mac checks. An empty list is required: nothing is known about the diff."""
    paths = list(paths)
    if not paths:
        return True, 'no changed paths were given'
    for path in sorted(paths):
        why = mac_check_reason(path)
        if why:
            return True, why
    return False, 'Mac checks not required: no Swift inputs'


# Ops folders whose tests skip themselves on Linux (ops/power's amph is AppleScript): a pass there proves nothing.
MAC_ONLY_OPS = ('ops/power/',)


def git(*args):
    return subprocess.check_output(['git', '-C', str(ROOT), *args], text=True)


def changed_paths(base):
    merge_base = git('merge-base', 'HEAD', base).strip()
    paths = set(git('diff', '--name-only', merge_base).split())
    paths |= set(git('ls-files', '--others', '--exclude-standard').split())
    diffs = {}
    current = None
    for line in git('diff', '-U0', merge_base, '--', SESSIONKIT + 'Sources').splitlines():
        if line.startswith('diff --git '):
            current = line.split(' b/', 1)[1]
            diffs[current] = ''
        elif current:
            diffs[current] += line + '\n'
    for path in paths - set(diffs):
        if path.startswith(SESSIONKIT + 'Sources') and (ROOT / path).is_file():
            diffs[path] = ''.join('+' + line + '\n' for line in (ROOT / path).read_text(errors='replace').splitlines())
    return sorted(paths), diffs


def render(result):
    lines = [f"Minimum tier: {result['tier']} ({'; '.join(result['why']) or 'no changes'})", '']
    for f in result['files']:
        lines.append(f"  {f['tier']}  {f['path']}  ({f['reason']})")
    if result['run']:
        lines += ['', 'Run yourself:'] + [f'  {c}' for c in result['run']]
    if result['lane_request']:
        lines += ['', 'Optional: ask the lane for a T3 (it never holds the merge, #4572; main gets a scheduled T3, #4573):'] \
            + [f'  {c}' for c in result['lane_request'].splitlines()]
    if result['notes']:
        lines += ['', 'Notes:'] + [f'  - {n}' for n in result['notes']]
    return '\n'.join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--base', help='the base ref (default: origin/<trunk>)')
    parser.add_argument('--files', nargs='+')
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--mac-required', metavar='FILE',
                        help='read changed paths (one per line) and print mac=true|false and reason= lines for '
                             '$GITHUB_OUTPUT; any trouble reading says true')
    parser.add_argument('--app-compile-required', metavar='FILE',
                        help='read changed paths (one per line) and print app=true|false and app_reason= lines for '
                             '$GITHUB_OUTPUT; any trouble reading says true')
    args = parser.parse_args(argv)
    if args.mac_required:
        try:
            required, why = mac_checks_required(Path(args.mac_required).read_text().splitlines())
        except (OSError, ValueError) as error:
            required, why = True, f'the changed paths could not be read ({error!r})'
        print(f'mac={"true" if required else "false"}\nreason={why}')
        return 0
    if args.app_compile_required:
        try:
            required, why = app_compile_required(Path(args.app_compile_required).read_text().splitlines())
        except (OSError, ValueError) as error:
            required, why = True, f'the changed paths could not be read ({error!r})'
        print(f'app={"true" if required else "false"}\napp_reason={why}')
        return 0
    if not args.files and args.base is None:  # #1492: the trunk (scripts/trunk.py)
        from trunk import trunk_ref
        args.base = trunk_ref()
    paths, diffs = (args.files, {}) if args.files else changed_paths(args.base)
    result = classify(paths, diffs)
    print(json.dumps(result, indent=2) if args.json else render(result))
    return 0


if __name__ == '__main__':
    sys.exit(main())
