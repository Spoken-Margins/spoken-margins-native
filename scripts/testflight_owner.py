#!/usr/bin/env python3
"""The owner's own builds through TestFlight, to an internal group of one, with no tap (#6036). Stdlib, 3.9+.

Owner's call, 2026-12-08: "I create a new group on App Store Connect that has just me in it, and the new builds are
signed and sent to only that internal group that just is me, so I get my new updates from that", and on the Approve
tap: "what I really want is that it doesn't push anything to external testers without an approve." So the uploads
.github/workflows/testflight-owner.yml makes need no tap, and reach only the group of one. Giving a build to the other
internal testers or to the friends beta stays behind his Approve (testflight-upload.yml, testflight-testers.yml).

Commands (the workflow runs them in this order):
  plan   GET only. The newest main commit the release gate passed (scripts/main_t3_gate.py: main-t3 and
         release-launch), skipped when no app code changed since the last owner upload; the next build number; the
         state of the group of one. Refuses, and so uploads nothing, when another group would get the build too.
  group  Creates the group of one when it is missing: internal, automatic distribution, holding only the account
         holder. Puts the account holder back in a group that lacks them, and fails unless that reads back. Never
         removes anyone from a group that exists.
  archive  Checks the archive: this commit, this build number, the phone build's settings.
  export-check  The export options are the upload's, marked internal-only (Apple then refuses external testing).
  wait   After the upload: waits until App Store Connect has processed the build, adds it to the group of one if
         automatic distribution did not, and checks it is in no other group.
  tag    As the App: the annotated tag owner-testflight/<version>-build-<build>. The prefix keeps these uploads out of
         testflight-testers-request (which reads testflight/ tags only), so the owner is never asked to give one to
         other testers.

Build numbers: <highest upload>.<n>, e.g. 39.1, 39.2 after upload 39. CFBundleVersion takes up to three dotted
integers, so each sorts above every earlier upload and below the next numbered upload (40), which project.yml already
reads. The numbers the other testers see never jump, and project.yml is never changed.

Logs are public: the group's name is a constant here, and no tester's name or email is printed (masked in Actions).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import deploy_check  # noqa: E402
import main_t3_gate  # noqa: E402
import sm_live  # noqa: E402
import testflight_testers as testers  # noqa: E402
import testflight_upload as upload  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
GROUP_NAME = 'Owner builds'
TAG_PREFIX = 'owner-testflight/'
TAG_RE = re.compile(r'^owner-testflight/(\d+(?:\.\d+)*)-build-(\d+(?:\.\d+)?)$')
BUILD_RE = re.compile(r'^(\d+)(?:\.(\d+))?$')
# What counts as app code: scripts/phone-build's LISTENER_PATHS (a test keeps them alike), plus what the archive also
# reads (the bundled Contracts/, the build settings in Config/, the project, SessionKit's dependencies).
APP_PATHS = ('App/', 'Packages/SessionKit/Sources/', 'Contracts/', 'Config/', 'project.yml', 'SpokenMarginsNative.xcodeproj/',
             'Packages/SessionKit/Package.swift', 'Packages/SessionKit/Package.resolved')
NOT_APP_PATHS = ('App/SpokenMarginsAppTests/', 'App/SpokenMarginsAppUITests/', 'App/TestFixtures/')


class Failure(Exception):
    """A reason to upload nothing; printed as an error and the step fails."""


class GateNotReady(Exception):
    """The release gate does not check release-launch yet (#6034): skip quietly rather than fail twice a day."""


def git(*args):
    return subprocess.run(['git', *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def write_outputs(**values):
    path = os.environ.get('GITHUB_OUTPUT')
    lines = ''.join(f'{k}={v}\n' for k, v in values.items())
    if path:
        with open(path, 'a') as handle:
            handle.write(lines)
    else:
        print(lines, end='')


def summary(line):
    print(line)
    path = os.environ.get('GITHUB_STEP_SUMMARY')
    if path:
        with open(path, 'a') as handle:
            handle.write(line + '\n')


def mask(value):
    """Keeps a tester's email out of the public log even if a later line quotes it."""
    if value and os.environ.get('GITHUB_ACTIONS'):
        print(f'::add-mask::{value}')


# ---- Which commit -----------------------------------------------------------------------------------------------

def gated_commit(tip, gh=None, repo=None, gate=None):
    """The newest commit in TIP's history that the release gate passed, or None. The gate must be the pair
    (main-t3 and release-launch, #6034): an upload with no tap must not rest on main-t3 alone."""
    gate = gate or main_t3_gate
    if not hasattr(gate, 'LAUNCH_CONTEXT'):
        raise GateNotReady('scripts/main_t3_gate.py does not check release-launch yet (#6028, PR #6034); '
                           'no owner upload until it does')
    gh = gh or gate.default_gh
    repo = repo or os.environ.get('GH_REPO') or gate.DEFAULT_REPO
    sha, read = gate.green_in_history(gh, repo, tip)
    if not read:
        raise Failure('GitHub could not be read, so which commit the release gate passed is unknown')
    if sha is None:
        return None
    if gate.main(['check', '--sha', sha], gh=gh) != 0:
        return None
    return sha


def touches_app(paths):
    return any(p.startswith(APP_PATHS) and not p.startswith(NOT_APP_PATHS) for p in paths)


def last_owner_upload(run=git):
    """(tag, its commit, its build) of the highest owner upload tag, or (None, None, None)."""
    best = None
    for name in run('tag', '--list', f'{TAG_PREFIX}*').split():
        match = TAG_RE.match(name.strip())
        if match and (best is None or build_key(match.group(2)) > build_key(best[1])):
            best = (name.strip(), match.group(2))
    if best is None:
        return None, None, None
    return best[0], run('rev-list', '-n', '1', best[0]).strip(), best[1]


def is_ancestor(older, newer):
    return subprocess.run(['git', 'merge-base', '--is-ancestor', older, newer], cwd=ROOT,
                          capture_output=True).returncode == 0


def skip_reason(sha, last_commit, run=git, ancestor=is_ancestor):
    """Why SHA needs no upload, or '' when it does."""
    if last_commit is None:
        return ''
    if sha == last_commit:
        return f'{sha[:9]} is already the last owner upload'
    if ancestor(sha, last_commit):
        return f'{sha[:9]} is older than the last owner upload ({last_commit[:9]})'
    if not touches_app(run('diff', '--name-only', last_commit, sha).split()):
        return f'no app code changed between {last_commit[:9]} and {sha[:9]}'
    return ''


def marketing_version(sha, run=git):
    text = run('show', f'{sha}:project.yml')
    found = sorted(set(re.findall(r'^\s+MARKETING_VERSION:\s*"?([^"\s]+)"?\s*$', text, re.M)))
    if len(found) != 1 or not re.fullmatch(r'\d+(\.\d+)*', found[0]):
        raise Failure(f'project.yml at {sha[:9]} has no single dotted MARKETING_VERSION: {found}')
    return found[0]


# ---- Build number -----------------------------------------------------------------------------------------------

def build_key(text):
    match = BUILD_RE.match(str(text))
    if not match:
        return None
    return int(match.group(1)), int(match.group(2) or 0)


def next_build(versions, upload_tags):
    """The next owner build number after every build App Store Connect has (VERSIONS) and every upload tag."""
    keys = [k for k in (build_key(v) for v in versions) if k is not None]
    keys += [(n, 0) for n in upload.tag_numbers(upload_tags)]
    if not keys:
        raise Failure('no earlier upload found, so there is no build number to follow')
    whole = max(k[0] for k in keys)
    minor = max((k[1] for k in keys if k[0] == whole), default=0)
    return f'{whole}.{minor + 1}'


def asc_versions(get, app):
    query = urllib.parse.urlencode({'filter[app]': app, 'sort': '-uploadedDate', 'limit': 200,
                                    'fields[builds]': 'version'})
    return [str(r.get('attributes', {}).get('version')) for r in get(f'/v1/builds?{query}').get('data', [])]


# ---- The group of one -------------------------------------------------------------------------------------------

def account_holder(get):
    users = get('/v1/users?filter%5Broles%5D=ACCOUNT_HOLDER&limit=10').get('data', [])
    if len(users) != 1:
        raise Failure(f'expected one App Store Connect account holder, found {len(users)}')
    attributes = users[0].get('attributes', {})
    email = (attributes.get('username') or '').strip().lower()
    if not email:
        raise Failure('the account holder has no email in App Store Connect')
    mask(email)
    return email, attributes.get('firstName') or '', attributes.get('lastName') or ''


def group_testers(get, group_id):
    rows = get(f'/v1/betaGroups/{group_id}/betaTesters?limit=200&fields%5BbetaTesters%5D=email').get('data', [])
    emails = [(r.get('attributes', {}).get('email') or '').strip().lower() for r in rows]
    for email in emails:
        mask(email)
    return emails


# The one problem `group` repairs rather than refuses: a group of one with nobody in it gets builds no one receives,
# and every run would read green (#6112 audit). `plan` lets it through because `group` runs before the upload.
NO_HOLDER = f'"{GROUP_NAME}" does not hold the account holder'


def survey_groups(get, app, holder):
    """(the group of one or None, problems). A problem means another group would get an owner build, the group of
    one holds someone else, or it lacks the account holder (NO_HOLDER); nothing is uploaded until all are gone."""
    groups = testers.all_groups(get, app)
    ours = [g for g in groups if g.get('attributes', {}).get('name') == GROUP_NAME]
    problems = []
    if len(ours) > 1:
        problems.append(f'App Store Connect has {len(ours)} groups named "{GROUP_NAME}"; expected one')
    for group in groups:
        attributes = group.get('attributes', {})
        if group in ours:
            continue
        if attributes.get('hasAccessToAllBuilds'):
            problems.append(f'{testers.role(group)} gets every build automatically (automatic distribution), so an '
                            'owner build would reach it with no Approve; turn that off in App Store Connect first')
    group = ours[0] if len(ours) == 1 else None
    if group is not None:
        if not group.get('attributes', {}).get('isInternalGroup'):
            problems.append(f'"{GROUP_NAME}" is not an internal group')
        emails = group_testers(get, group['id'])
        others = [e for e in emails if e != holder]
        if others:
            problems.append(f'"{GROUP_NAME}" holds {len(others)} tester(s) besides the account holder')
        if holder not in emails:
            problems.append(NO_HOLDER)
    return group, problems


def create_group(asc, app):
    """The group of one: internal, automatic distribution, feedback on. `group` then adds the account holder."""
    made = asc.send('POST', '/v1/betaGroups', {'data': {
        'type': 'betaGroups',
        'attributes': {'name': GROUP_NAME, 'isInternalGroup': True, 'hasAccessToAllBuilds': True,
                       'feedbackEnabled': True},
        'relationships': {'app': {'data': {'type': 'apps', 'id': app}}}}})
    return made['data']['id']


def add_holder(asc, group_id, holder, first, last):
    """The account holder into the group: their beta-tester record when they have one, otherwise a new one."""
    query = urllib.parse.urlencode({'filter[email]': holder, 'limit': 5})
    found = [t for t in asc.get(f'/v1/betaTesters?{query}').get('data', [])
             if (t.get('attributes', {}).get('email') or '').strip().lower() == holder]
    if found:
        asc.send('POST', f'/v1/betaGroups/{group_id}/relationships/betaTesters',
                 {'data': [{'type': 'betaTesters', 'id': found[0]['id']}]})
    else:
        asc.send('POST', '/v1/betaTesters', {'data': {
            'type': 'betaTesters',
            'attributes': {'email': holder, 'firstName': first, 'lastName': last},
            'relationships': {'betaGroups': {'data': [{'type': 'betaGroups', 'id': group_id}]}}}})


READ_BACK_TRIES = 6
ADD_WINDOW = 600  # of wait's --timeout, the part kept for adding the build to the group after it is processed
READ_BACK_PAUSE = 20


def holder_add(add):
    """Runs ADD (putting the account holder in the group). Run 48829305386 (#6164) got 409 "Tester(s) cannot be
    assigned", and the next run four minutes later read the holder in the group: Apple's tester list lags its writes,
    so a 409 is judged by what reads back afterwards. Returns Apple's refusal, for the failure if nothing reads back."""
    try:
        add()
    except testers.Failure as error:
        if error.status != 409:
            raise
        print(f'::warning::{error}; reading the group again')
        return [f'App Store Connect said: {error}']
    return []


def read_back(check, sleep=time.sleep):
    """True once CHECK holds, read up to READ_BACK_TRIES times READ_BACK_PAUSE seconds apart (two minutes): App Store
    Connect can take a moment to show its own writes."""
    for attempt in range(READ_BACK_TRIES):
        if check():
            return True
        if attempt < READ_BACK_TRIES - 1:
            sleep(READ_BACK_PAUSE)
    return False


# ---- Commands ---------------------------------------------------------------------------------------------------

def plan(args, asc=None, run=git, gate_gh=None, ancestor=is_ancestor):
    try:
        sha = gated_commit(args.tip, gh=gate_gh)
    except GateNotReady as reason:
        print(f'::warning::{reason}')
        summary(f'Nothing to upload: {reason}.')
        write_outputs(needed='false')
        return 0
    if sha is None:
        summary(f'No commit in reach of {args.tip[:9]} has main-t3 and release-launch green; nothing to upload.')
        write_outputs(needed='false')
        return 0
    last_tag, last_commit, _ = last_owner_upload(run)
    reason = '' if args.force else skip_reason(sha, last_commit, run=run, ancestor=ancestor)
    if reason:
        summary(f'Nothing to upload: {reason}.')
        write_outputs(needed='false')
        return 0
    asc = asc or testers.Asc()
    app = upload.app_id(asc.get)
    build = next_build(asc_versions(asc.get, app), run('tag', '--list', 'testflight/*').split())
    if upload.asc_builds(asc.get, app, build):
        raise Failure(f'App Store Connect already has Build {build}')
    holder, _, _ = account_holder(asc.get)
    group, problems = survey_groups(asc.get, app, holder)
    problems = [p for p in problems if p != NO_HOLDER]
    if problems:
        raise Failure('; '.join(problems))
    version = marketing_version(sha, run)
    since = f' (last owner upload {last_tag})' if last_tag else ''
    summary(f'Upload Build {build} ({version}) from {sha[:9]} to "{GROUP_NAME}"{since}; '
            f'the group {"exists" if group else "is created first"}.')
    write_outputs(needed='true', sha=sha, build=build, version=version, group=group['id'] if group else '')
    return 0


def group(args, asc=None, sleep=time.sleep):
    asc = asc or testers.Asc()
    app = upload.app_id(asc.get)
    holder, first, last = account_holder(asc.get)
    found, problems = survey_groups(asc.get, app, holder)
    if found is not None and problems == [NO_HOLDER]:
        refused = holder_add(lambda: add_holder(asc, found['id'], holder, first, last))
        settled = read_back(lambda: survey_groups(asc.get, app, holder)[1] == [], sleep)
        found, problems = survey_groups(asc.get, app, holder)
        if not settled or problems:
            raise Failure('the account holder did not read back in the group: ' + '; '.join(problems + refused))
        summary(f'Put the account holder back in "{GROUP_NAME}"; it holds only them now.')
        write_outputs(group=found['id'])
        return 0
    if problems:
        raise Failure('; '.join(problems))
    if found is None:
        group_id = create_group(asc, app)
        refused = holder_add(lambda: add_holder(asc, group_id, holder, first, last))

        def is_ours():
            got, issues = survey_groups(asc.get, app, holder)
            return got is not None and got['id'] == group_id and not issues
        read_back(is_ours, sleep)
        found, problems = survey_groups(asc.get, app, holder)
        if problems or found is None or found['id'] != group_id:
            raise Failure('the new group did not read back as a group of one: ' + '; '.join(problems + refused))
        summary(f'Created "{GROUP_NAME}": internal, automatic distribution, the account holder only.')
    else:
        summary(f'"{GROUP_NAME}" exists and holds only the account holder.')
    write_outputs(group=found['id'])
    return 0


def wait(args, asc=None, sleep=time.sleep, clock=time.monotonic):
    """One ceiling, --timeout, covers processing and the add: App Store Connect can list a build VALID and still answer
    404 to adding it to a group for a few minutes (run 48830068216, #6164), so the add is tried again until then."""
    asc = asc or testers.Asc()
    app = upload.app_id(asc.get)
    deadline = clock() + args.timeout
    # Keep part of the ceiling for the add, so a slow processing never leaves it a single try (#6164 review).
    processing = args.timeout - min(ADD_WINDOW, args.timeout // 3)
    build = testers.wait_until_processed(asc.get, app, args.build, processing, sleep=sleep, clock=clock)
    in_group = lambda: testers.group_has_build(asc.get, app, args.group, args.build)  # noqa: E731
    try:
        added = testers.add_build_to_group(asc, args.group, build['id'], deadline, already=in_group, sleep=sleep,
                                           clock=clock)
    except testers.Failure as error:
        if error.status == 404:
            raise Failure(f'App Store Connect still did not know Build {args.build} to add it to "{GROUP_NAME}" '
                          f'{args.timeout} s after the upload: {error}') from error
        raise
    if added:
        if not read_back(in_group, sleep):
            raise Failure(f'Build {args.build} is still not in "{GROUP_NAME}" after adding it')
        summary(f'Added Build {args.build} to "{GROUP_NAME}" (automatic distribution had not).')
    others = [g for g in testers.all_groups(asc.get, app)
              if g['id'] != args.group and testers.group_has_build(asc.get, app, g['id'], args.build)]
    if others:
        raise Failure(f'Build {args.build} is also in {", ".join(testers.role(g) for g in others)}; '
                      'that needs the owner\'s Approve, so say so in the project chat')
    summary(f'Build {args.build} is processed and in "{GROUP_NAME}" only. TestFlight offers it to the owner now.')
    return 0


def archive_problems(plist, build, sha):
    """An owner build is the phone build (the phone build file in Config/: SMPhoneBuild, share links and clubs on), so the
    owner's phone loses nothing it had from the Desktop install. Only the internal-only export, which Apple refuses to
    send to external testers or review, lets these flags reach App Store Connect."""
    import release_gate
    problems = []
    if str(plist.get('CFBundleVersion')) != str(build):
        problems.append(f'CFBundleVersion is {plist.get("CFBundleVersion")!r}, not {build}')
    if plist.get('SMBuildCommit') != sha:
        problems.append(f'SMBuildCommit is {plist.get("SMBuildCommit")!r}, not {sha}')
    if plist.get('SMPhoneBuild') != 'YES':
        problems.append(f'SMPhoneBuild is {plist.get("SMPhoneBuild")!r}; an owner build is the phone build (YES)')
    on, problem = release_gate.share_links_on(plist)
    if problem or not on:
        problems.append(problem or 'share-link creation is off; the phone build has it on')
    return problems


def archive(args):
    import release_gate
    try:
        plist = release_gate.read_plist(Path(args.archive))
    except release_gate.InputError as error:
        raise Failure(f'could not read the archive: {error}') from error
    problems = archive_problems(plist, args.build, args.sha)
    for line in problems:
        print(f'::error::{line}')
    if problems:
        return 1
    summary(f'The archive is Build {args.build} from {args.sha[:9]}: Release with the phone build\'s settings.')
    return 0


def export_options_problems(owner_plist, upload_plist):
    """The owner export is the upload export with testFlightInternalTestingOnly true, and nothing else changed."""
    problems = []
    if owner_plist.get('testFlightInternalTestingOnly') is not True:
        problems.append('the owner export options must set testFlightInternalTestingOnly to true')
    others = {k for k in set(owner_plist) | set(upload_plist) if k != 'testFlightInternalTestingOnly'
              and owner_plist.get(k) != upload_plist.get(k)}
    if others:
        problems.append('the owner export options differ from the upload\'s in ' + ', '.join(sorted(others)))
    return problems


def export_check(args):
    import plistlib
    with open(ROOT / 'scripts/TestFlightOwnerUploadOptions.plist', 'rb') as a, \
            open(ROOT / 'scripts/TestFlightUploadOptions.plist', 'rb') as b:
        problems = export_options_problems(plistlib.load(a), plistlib.load(b))
    for line in problems:
        print(f'::error::{line}')
    return 1 if problems else 0


def tag(args, api=deploy_check.gh):
    message = Path(args.message_file).read_text()
    if not re.search(rf'^Build {re.escape(args.build)} \(', message, re.M) or not re.search(r'^flags:', message, re.M):
        raise Failure(f'the tag message does not describe Build {args.build}: {message[:120]!r}')
    repo = os.environ.get('GITHUB_REPOSITORY') or sm_live.REPO
    name = upload.create_tag(repo, f'{TAG_PREFIX}{args.version}-build-{args.build}', args.sha, message, api=api)
    summary(f'Tagged {args.sha[:9]} as {name}.')
    return 0


def full_sha(value):
    if not re.fullmatch(r'[0-9a-f]{40}', value):
        raise argparse.ArgumentTypeError('must be a full commit hash')
    return value


def owner_build(value):
    if not re.fullmatch(r'\d+\.\d+', value):
        raise argparse.ArgumentTypeError('an owner build number is <upload>.<n>, such as 39.2')
    return value


def main(argv=None):
    parser = argparse.ArgumentParser(description="The owner's builds through TestFlight, to a group of one.")
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('plan')
    p.add_argument('--tip', type=full_sha, required=True, help="main's tip")
    p.add_argument('--force', action='store_true', help='upload even if no app code changed')
    sub.add_parser('group')
    w = sub.add_parser('wait')
    w.add_argument('--build', type=owner_build, required=True)
    w.add_argument('--group', required=True)
    w.add_argument('--timeout', type=int, default=2700)
    sub.add_parser('export-check')
    a = sub.add_parser('archive')
    a.add_argument('--archive', required=True)
    a.add_argument('--sha', type=full_sha, required=True)
    a.add_argument('--build', type=owner_build, required=True)
    t = sub.add_parser('tag')
    t.add_argument('--sha', type=full_sha, required=True)
    t.add_argument('--build', type=owner_build, required=True)
    t.add_argument('--version', required=True)
    t.add_argument('--message-file', required=True)
    args = parser.parse_args(argv)
    commands = {'plan': plan, 'group': group, 'wait': wait, 'archive': archive, 'export-check': export_check, 'tag': tag}
    try:
        return commands[args.command](args)
    except (Failure, testers.Failure, upload.Failure, deploy_check.Failure, sm_live.ReadError) as error:
        print(f'::error::{error}')
        return 1


if __name__ == '__main__':
    sys.exit(main())
