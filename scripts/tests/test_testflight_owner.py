"""The owner's builds through TestFlight to a group of one (#6036): the commit, the skip rule, the build number, the
group checks, the archive and export checks, and the workflow's trust rules.

App Store Connect is replaced at `get` and `send`; GitHub's statuses at the release gate's `gh`; git at `run`.
"""
import contextlib
import io
import os
import plistlib
import re
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path
from types import SimpleNamespace

SCRIPTS = Path(__file__).resolve().parents[1]
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import testflight_owner as to  # noqa: E402
from test_workflow_files import parse  # noqa: E402

TIP = 'a' * 40
GREEN = 'b' * 40
LAST = 'c' * 40
HOLDER = 'owner@example.com'


class FakeGate:
    """main_t3_gate with the pair check (#6034): GREEN is the newest commit both checks passed."""
    LAUNCH_CONTEXT = 'release-launch'
    DEFAULT_REPO = 'o/r'

    @staticmethod
    def default_gh(*args):
        raise AssertionError('the fake gate never calls GitHub')

    def __init__(self, green=GREEN, read=True, check=0):
        self.green, self.read, self.check = green, read, check

    def green_in_history(self, gh, repo, sha):
        return self.green, self.read

    def main(self, argv, gh=None):
        return self.check


class OldGate:
    """main_t3_gate before #6034: main-t3 alone, no LAUNCH_CONTEXT."""

    def green_in_history(self, gh, repo, sha):
        return GREEN, True

    def main(self, argv, gh=None):
        return 0


def group(gid, name, internal=True, auto=False, public=False):
    return {'id': gid, 'attributes': {'name': name, 'isInternalGroup': internal, 'hasAccessToAllBuilds': auto,
                                      'publicLinkEnabled': public}}


class FakeAsc:
    def __init__(self, groups, testers=None, versions=('38', '39'), holders=1, in_group=None, holder_sticks=True,
                 build_404s=0, holder_409=False, auto_after=None):
        self.groups = list(groups)
        self.build_404s = build_404s  # how many adds of a build Apple answers 404 before it knows the build (#6164)
        self.holder_409 = holder_409  # the holder add answers 409, yet the holder reads back (run 48829305386)
        self.auto_after = auto_after  # automatic distribution puts the build in group O after this many 404s
        self.holder_sticks = holder_sticks
        self.testers = testers or {}
        self.versions = list(versions)
        self.holders = holders
        self.in_group = in_group if in_group is not None else {}
        self.sent = []

    def get(self, path):
        if path.startswith('/v1/apps?'):
            return {'data': [{'id': 'APP', 'attributes': {'bundleId': to.sm_live.BUNDLE_ID}}]}
        if path.startswith('/v1/users?'):
            return {'data': [{'attributes': {'username': HOLDER, 'firstName': 'A', 'lastName': 'B'}}] * self.holders}
        if path.startswith('/v1/betaGroups?'):
            return {'data': self.groups}
        match = re.match(r'/v1/betaGroups/(\w+)/betaTesters', path)
        if match:
            return {'data': [{'attributes': {'email': e}} for e in self.testers.get(match.group(1), [])]}
        if path.startswith('/v1/betaTesters?'):
            return {'data': [{'id': 'T1', 'attributes': {'email': HOLDER}}]}
        if path.startswith('/v1/builds?'):
            query = dict(p.split('=', 1) for p in path.split('?', 1)[1].split('&'))
            wanted = query.get('filter%5Bversion%5D')
            group_filter = query.get('filter%5BbetaGroups%5D')
            if group_filter:
                return {'data': [{'attributes': {'version': v}} for v in self.in_group.get(group_filter, [])
                                 if v == wanted]}
            rows = [{'id': f'B{v}', 'attributes': {'version': v, 'processingState': 'VALID'}} for v in self.versions]
            if wanted:
                rows = [r for r in rows if r['attributes']['version'] == wanted]
            return {'data': rows}
        raise AssertionError(path)

    def send(self, method, path, payload):
        self.sent.append((method, path, payload))
        if path == '/v1/betaGroups':
            self.groups.append(group('NEW', payload['data']['attributes']['name'], auto=True))
            return {'data': {'id': 'NEW'}}
        match = re.match(r'/v1/betaGroups/(\w+)/relationships/betaTesters', path)
        if match and self.holder_sticks:
            self.testers[match.group(1)] = [HOLDER]
        if match and self.holder_409:
            raise to.testers.Failure(f'App Store Connect answered 409 to POST {path}: Tester(s) cannot be assigned',
                                     status=409)
        match = re.match(r'/v1/betaGroups/(\w+)/relationships/builds', path)
        if match and self.build_404s:
            self.build_404s -= 1
            if self.auto_after is not None:
                self.auto_after -= 1
                if self.auto_after == 0:
                    self.in_group.setdefault('O', []).append(payload['data'][0]['id'][1:])
            raise to.testers.Failure(f'App Store Connect answered 404 to POST {path}: There is no resource of type '
                                     "'builds'", status=404)
        if match:
            self.in_group.setdefault(match.group(1), []).append(payload['data'][0]['id'][1:])
        return None


FRIENDS = group('F', 'Friends', internal=False, public=True)
INTERNAL = group('I', 'Internal')
OURS = group('O', to.GROUP_NAME, auto=True)


def fake_git(owner_tags=(), upload_tags=('testflight/0.1-build-38', 'testflight/0.1-build-39'), diff='App/x.swift'):
    def run(*args):
        if args[:3] == ('tag', '--list', 'owner-testflight/*'):
            return '\n'.join(owner_tags)
        if args[:3] == ('tag', '--list', 'testflight/*'):
            return '\n'.join(upload_tags)
        if args[0] == 'rev-list':
            return LAST + '\n'
        if args[0] == 'diff':
            return diff
        if args[0] == 'show':
            return '    MARKETING_VERSION: "0.1"\n'
        raise AssertionError(args)
    return run


def quiet(fn, *args, **kwargs):
    # On a GitHub runner GITHUB_OUTPUT and GITHUB_STEP_SUMMARY are set, and write_outputs goes to that file instead of
    # stdout; the PR checks failed on exactly that (#6108). Clear both so every test reads the outputs from stdout.
    out = io.StringIO()
    environ = {k: v for k, v in os.environ.items() if k not in ('GITHUB_OUTPUT', 'GITHUB_STEP_SUMMARY')}
    with contextlib.redirect_stdout(out), unittest.mock.patch.dict(os.environ, environ, clear=True):
        result = fn(*args, **kwargs)
    return result, out.getvalue()


class GateTests(unittest.TestCase):
    def test_refuses_while_the_gate_checks_main_t3_alone(self):
        with self.assertRaisesRegex(to.GateNotReady, 'release-launch'):
            to.gated_commit(TIP, gh=None, gate=OldGate())

    def test_takes_the_newest_commit_both_checks_passed(self):
        self.assertEqual(to.gated_commit(TIP, gh=None, gate=FakeGate()), GREEN)

    def test_no_green_commit_or_a_refused_check_uploads_nothing(self):
        self.assertIsNone(to.gated_commit(TIP, gh=None, gate=FakeGate(green=None)))
        self.assertIsNone(to.gated_commit(TIP, gh=None, gate=FakeGate(check=1)))

    def test_an_unread_gate_fails_rather_than_guessing(self):
        with self.assertRaises(to.Failure):
            to.gated_commit(TIP, gh=None, gate=FakeGate(read=False))


class SkipTests(unittest.TestCase):
    def test_app_paths(self):
        self.assertTrue(to.touches_app(['App/SpokenMarginsApp/Sources/X.swift']))
        self.assertTrue(to.touches_app(['Packages/SessionKit/Sources/SessionKit/A.swift']))
        self.assertTrue(to.touches_app(['project.yml']))
        self.assertFalse(to.touches_app(['App/SpokenMarginsAppTests/T.swift', 'docs/x.md', 'scripts/a.py']))
        self.assertFalse(to.touches_app(['Packages/SessionKit/Tests/X.swift']))
        self.assertTrue(to.touches_app(['Config/PhoneBuild.xcconfig']))
        self.assertTrue(to.touches_app(['Contracts/docs/recovery-mvp.md']))
        self.assertTrue(to.touches_app(['Packages/SessionKit/Package.swift']))
        self.assertTrue(to.touches_app(['Packages/SessionKit/Package.resolved']))
        self.assertFalse(to.touches_app([]))

    def test_matches_phone_builds_listener_paths(self):
        text = (SCRIPTS / 'phone-build').read_text()
        listener = eval(re.search(r'^LISTENER_PATHS = (\(.*\))$', text, re.M).group(1))
        not_listener = eval(re.search(r'^NOT_LISTENER_PATHS = (\(.*\))$', text, re.M).group(1))
        self.assertTrue(set(listener) <= set(to.APP_PATHS))
        self.assertEqual(set(not_listener), set(to.NOT_APP_PATHS))

    def test_skip_rules(self):
        never = lambda a, b: False  # noqa: E731
        self.assertEqual(to.skip_reason(GREEN, None, run=fake_git(), ancestor=never), '')
        self.assertIn('already', to.skip_reason(LAST, LAST, run=fake_git(), ancestor=never))
        self.assertIn('older', to.skip_reason(GREEN, LAST, run=fake_git(), ancestor=lambda a, b: True))
        self.assertIn('no app code', to.skip_reason(GREEN, LAST, run=fake_git(diff='docs/a.md'), ancestor=never))
        self.assertEqual(to.skip_reason(GREEN, LAST, run=fake_git(), ancestor=never), '')

    def test_last_owner_upload_is_the_highest_build(self):
        tags = ['owner-testflight/0.1-build-39.9', 'owner-testflight/0.1-build-39.10', 'testflight/0.1-build-40']
        name, commit, build = to.last_owner_upload(fake_git(owner_tags=tags))
        self.assertEqual((name, build), ('owner-testflight/0.1-build-39.10', '39.10'))
        self.assertEqual(to.last_owner_upload(fake_git()), (None, None, None))


class BuildNumberTests(unittest.TestCase):
    def test_follows_the_highest_upload(self):
        self.assertEqual(to.next_build(['38', '39'], []), '39.1')
        self.assertEqual(to.next_build(['39', '39.1', '39.9', '39.10'], []), '39.11')
        self.assertEqual(to.next_build(['39.4'], ['testflight/0.1-build-40']), '40.1')
        self.assertEqual(to.next_build(['40', '39.7'], []), '40.1')

    def test_each_is_above_every_earlier_upload_and_below_the_next_numbered_one(self):
        number = to.next_build(['37', '38', '39', '39.1'], ['testflight/0.1-build-39'])
        self.assertGreater(to.build_key(number), to.build_key('39.1'))
        self.assertLess(to.build_key(number), to.build_key('40'))

    def test_a_number_apple_rejected_is_not_used_again(self):
        """2026-12-21: Apple rejected 39.1 after its upload and stopped listing it; the next plan chose 39.1 again."""
        tags = ['owner-testflight/0.1-build-38.11', 'owner-testflight/0.1-build-39.1']
        self.assertEqual(to.next_build(['38', '39'], [], tags), '39.2')
        self.assertEqual(to.next_build(['39', '40'], [], tags), '40.1')

    def test_ignores_what_is_not_a_build_number_and_needs_one(self):
        self.assertEqual(to.next_build(['39', 'junk', '1.2.3'], []), '39.1')
        with self.assertRaises(to.Failure):
            to.next_build([], [])


class GroupTests(unittest.TestCase):
    def test_an_ordinary_setup_has_no_problems(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': [HOLDER]})
        found, problems = to.survey_groups(asc.get, 'APP', HOLDER)
        self.assertEqual((found['id'], problems), ('O', []))

    def test_another_group_with_automatic_distribution_is_refused(self):
        asc = FakeAsc([FRIENDS, group('I', 'Internal', auto=True), OURS], testers={'O': [HOLDER]})
        _, problems = to.survey_groups(asc.get, 'APP', HOLDER)
        self.assertTrue(any('automatic' in p for p in problems))

    def test_anyone_else_in_the_group_of_one_is_refused(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': [HOLDER, 'friend@example.com']})
        _, problems = to.survey_groups(asc.get, 'APP', HOLDER)
        self.assertTrue(any('besides' in p for p in problems))

    def test_an_external_group_of_that_name_is_refused(self):
        asc = FakeAsc([FRIENDS, group('O', to.GROUP_NAME, internal=False)], testers={'O': [HOLDER]})
        _, problems = to.survey_groups(asc.get, 'APP', HOLDER)
        self.assertTrue(any('not an internal group' in p for p in problems))

    def test_group_creates_it_once_with_only_the_account_holder(self):
        asc = FakeAsc([FRIENDS, INTERNAL])
        result, _ = quiet(to.group, SimpleNamespace(), asc=asc)
        self.assertEqual(result, 0)
        created = [s for s in asc.sent if s[1] == '/v1/betaGroups']
        self.assertEqual(len(created), 1)
        attributes = created[0][2]['data']['attributes']
        self.assertEqual((attributes['isInternalGroup'], attributes['hasAccessToAllBuilds']), (True, True))
        quiet(to.group, SimpleNamespace(), asc=asc)
        self.assertEqual(len([s for s in asc.sent if s[1] == '/v1/betaGroups']), 1)

    def test_group_changes_nothing_when_another_group_would_get_owner_builds(self):
        asc = FakeAsc([FRIENDS, group('I', 'Internal', auto=True)])
        with self.assertRaises(to.Failure):
            to.group(SimpleNamespace(), asc=asc)
        self.assertEqual(asc.sent, [])

    def test_a_group_without_the_account_holder_is_a_problem(self):
        # The #6112 audit: an empty "Owner builds" (adding the holder failed after the group was made, or the owner
        # left it) passed every check, so builds landed in a group nobody is in and every run read green.
        for in_group in ([], ['friend@example.com']):
            asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': in_group})
            _, problems = to.survey_groups(asc.get, 'APP', HOLDER)
            self.assertIn(to.NO_HOLDER, problems)

    def test_group_puts_the_account_holder_back_in_an_existing_group(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []})
        result, out = quiet(to.group, SimpleNamespace(), asc=asc)
        self.assertEqual(result, 0)
        self.assertEqual([s[1] for s in asc.sent], ['/v1/betaGroups/O/relationships/betaTesters'])
        self.assertEqual(asc.testers['O'], [HOLDER])
        self.assertIn('group=O', out)

    def test_group_fails_when_the_account_holder_does_not_read_back(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []}, holder_sticks=False)
        with self.assertRaisesRegex(to.Failure, 'account holder'):
            quiet(to.group, SimpleNamespace(), asc=asc, sleep=lambda s: None)

    def test_a_409_adding_the_holder_passes_when_the_holder_reads_back(self):
        # Run 48829305386 (#6164): 409 "Tester(s) cannot be assigned", and the next run read the holder in the group.
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []}, holder_409=True)
        result, out = quiet(to.group, SimpleNamespace(), asc=asc, sleep=lambda s: None)
        self.assertEqual(result, 0)
        self.assertIn('group=O', out)

    def test_a_409_adding_the_holder_fails_when_the_holder_never_reads_back(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []}, holder_sticks=False, holder_409=True)
        slept = []
        with self.assertRaisesRegex(to.Failure, 'account holder'):
            quiet(to.group, SimpleNamespace(), asc=asc, sleep=slept.append)
        self.assertEqual(len(slept), to.READ_BACK_TRIES - 1)

    def test_a_new_group_apple_lists_late_is_read_again_not_failed(self):
        asc = FakeAsc([FRIENDS, INTERNAL])
        real_get, hidden = asc.get, {'n': 2}

        def lagging(path):
            reply = real_get(path)
            if path.startswith('/v1/betaGroups?') and hidden['n'] and any(g['id'] == 'NEW' for g in asc.groups):
                hidden['n'] -= 1
                return {'data': [g for g in reply['data'] if g['id'] != 'NEW']}
            return reply
        asc.get = lagging
        slept = []
        result, out = quiet(to.group, SimpleNamespace(), asc=asc, sleep=slept.append)
        self.assertEqual(result, 0)
        self.assertIn('group=NEW', out)
        self.assertTrue(slept)

    def test_a_409_adding_the_holder_to_a_new_group_passes_when_the_holder_reads_back(self):
        asc = FakeAsc([FRIENDS, INTERNAL], holder_409=True)
        result, out = quiet(to.group, SimpleNamespace(), asc=asc, sleep=lambda s: None)
        self.assertEqual(result, 0)
        self.assertIn('group=NEW', out)

    def test_a_409_that_never_reads_back_fails_with_apples_reason(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []}, holder_sticks=False, holder_409=True)
        with self.assertRaisesRegex(to.Failure, 'Tester\\(s\\) cannot be assigned'):
            quiet(to.group, SimpleNamespace(), asc=asc, sleep=lambda s: None)

    def test_group_adds_no_one_to_a_group_that_holds_someone_else(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': ['friend@example.com']})
        with self.assertRaises(to.Failure):
            to.group(SimpleNamespace(), asc=asc)
        self.assertEqual(asc.sent, [])

    def test_more_than_one_account_holder_is_refused(self):
        with self.assertRaises(to.Failure):
            to.account_holder(FakeAsc([], holders=2).get)


class PlanTests(unittest.TestCase):
    def args(self, force=False):
        return SimpleNamespace(tip=TIP, force=force)

    def run_plan(self, asc, run=None, gate=None, force=False):
        original = to.main_t3_gate
        to.main_t3_gate = gate or FakeGate()
        try:
            return quiet(to.plan, self.args(force), asc=asc, run=run or fake_git(), gate_gh=None,
                         ancestor=lambda a, b: False)
        finally:
            to.main_t3_gate = original

    def test_plans_the_next_build_for_the_gated_commit(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': [HOLDER]})
        result, out = self.run_plan(asc)
        self.assertEqual(result, 0)
        self.assertIn('needed=true', out)
        self.assertIn(f'sha={GREEN}', out)
        self.assertIn('build=39.1', out)
        self.assertEqual(asc.sent, [])

    def test_a_refusal_plans_nothing_and_changes_nothing(self):
        asc = FakeAsc([FRIENDS, group('I', 'Internal', auto=True)])
        with self.assertRaises(to.Failure):
            self.run_plan(asc)
        self.assertEqual(asc.sent, [])

    def test_a_group_missing_the_account_holder_still_plans_for_the_group_job_to_repair(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': []})
        result, out = self.run_plan(asc)
        self.assertEqual(result, 0)
        self.assertIn('needed=true', out)
        self.assertEqual(asc.sent, [])

    def test_an_old_gate_skips_without_failing_or_reading_app_store_connect(self):
        result, out = self.run_plan(asc=None, gate=OldGate())
        self.assertEqual(result, 0)
        self.assertIn('needed=false', out)

    def test_no_app_change_skips_unless_forced(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], testers={'O': [HOLDER]})
        run = fake_git(owner_tags=['owner-testflight/0.1-build-39.1'], diff='docs/a.md')
        _, out = self.run_plan(asc, run=run)
        self.assertIn('needed=false', out)
        _, out = self.run_plan(asc, run=run, force=True)
        self.assertIn('needed=true', out)


class WaitTests(unittest.TestCase):
    def test_adds_the_build_when_automatic_distribution_did_not(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'])
        result, _ = quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=5), asc=asc, sleep=lambda s: None)
        self.assertEqual(result, 0)
        self.assertIn(('POST', '/v1/betaGroups/O/relationships/builds',
                       {'data': [{'type': 'builds', 'id': 'B39.1'}]}), asc.sent)

    def test_a_404_on_a_just_processed_build_is_tried_again_until_it_lands(self):
        # Run 48830068216 (#6164): App Store Connect listed Build 38.1 VALID, then answered 404 to adding it.
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'], build_404s=3)
        slept = []
        result, out = quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc,
                            sleep=slept.append, clock=lambda: 0)
        self.assertEqual(result, 0)
        adds = [s for s in asc.sent if s[1] == '/v1/betaGroups/O/relationships/builds']
        self.assertEqual(len(adds), 4)
        self.assertEqual(asc.in_group['O'], ['39.1'])
        self.assertEqual(slept.count(to.testers.ADD_BUILD_PAUSE), 3)
        self.assertIn('Added Build 39.1', out)

    def test_a_build_automatic_distribution_adds_meanwhile_is_not_added_again(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'], build_404s=5, auto_after=2)
        result, _ = quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc,
                          sleep=lambda s: None, clock=lambda: 0)
        self.assertEqual(result, 0)
        self.assertEqual(len([s for s in asc.sent if s[1].endswith('/relationships/builds')]), 2)
        self.assertEqual(asc.in_group['O'], ['39.1'])

    def test_a_422_cannot_add_internal_group_is_read_again_and_passes_once_the_build_shows_in_the_group(self):
        # Run 49771386380 (Build 38.9): 422 "Cannot add internal group to a build" failed wait and skipped What to Test.
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'])
        real_send = asc.send
        calls = []

        def send(method, path, payload):
            calls.append(path)
            if len(calls) < 3:
                if len(calls) == 2:
                    asc.in_group.setdefault('O', []).append('39.1')
                raise to.testers.Failure('App Store Connect answered 422 to POST x: Cannot add internal group to a '
                                         'build.', status=422)
            return real_send(method, path, payload)
        asc.send = send
        result, _ = quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc,
                          sleep=lambda s: None, clock=lambda: 0)
        self.assertEqual(result, 0)
        self.assertEqual(len(calls), 2)

    def test_a_422_that_never_clears_still_fails(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'])

        def refuse(method, path, payload):
            raise to.testers.Failure('App Store Connect answered 422 to POST x: Cannot add internal group to a build.',
                                     status=422)
        asc.send = refuse
        with self.assertRaisesRegex(to.testers.Failure, '422'):
            quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc, sleep=lambda s: None,
                  clock=lambda: 0)

    def test_a_404_past_the_ceiling_fails_and_names_the_build(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'], build_404s=1000)
        moments = iter(range(0, 100000, 30))
        with self.assertRaisesRegex(to.Failure, 'still did not know Build 39.1'):
            quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=600), asc=asc, sleep=lambda s: None,
                  clock=lambda: next(moments))

    def test_any_other_refusal_of_the_add_fails_at_once(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'])

        def refuse(method, path, payload):
            raise to.testers.Failure('App Store Connect answered 403 to POST x: forbidden', status=403)
        asc.send = refuse
        with self.assertRaisesRegex(to.testers.Failure, '403'):
            quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc, sleep=lambda s: None,
                  clock=lambda: 0)

    def test_slow_processing_still_leaves_the_add_its_own_window(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'], build_404s=3)
        moments = iter([0, 2100] + list(range(2100, 100000, 30)))  # processed 2100 s in, near the 2700 s ceiling
        result, _ = quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=2700), asc=asc,
                          sleep=lambda s: None, clock=lambda: next(moments))
        self.assertEqual(result, 0)
        self.assertEqual(asc.in_group['O'], ['39.1'])

    def test_fails_when_the_build_is_in_another_group(self):
        asc = FakeAsc([FRIENDS, INTERNAL, OURS], versions=['39', '39.1'], in_group={'O': ['39.1'], 'I': ['39.1']})
        with self.assertRaisesRegex(to.Failure, 'also in'):
            quiet(to.wait, SimpleNamespace(build='39.1', group='O', timeout=5), asc=asc, sleep=lambda s: None)


class ArchiveAndExportTests(unittest.TestCase):
    PHONE = {'CFBundleVersion': '39.1', 'SMBuildCommit': GREEN, 'SMPhoneBuild': 'YES', 'SMShareLinkCreation': 'YES'}

    def test_the_phone_builds_settings_pass(self):
        self.assertEqual(to.archive_problems(self.PHONE, '39.1', GREEN), [])

    def test_the_archive_check_needs_both_margin_actions_marked_as_siri_tools(self):
        # #6858: an archive built without SM_SIRI_TOOLS=YES passes every other check, so it must fail this one.
        import app_shortcuts_bundle as asb
        from test_app_shortcuts_bundle import make_app
        for tools, code in ((asb.TOOL_INTENTS, 0), ((), 1), (asb.TOOL_INTENTS[:1], 1)):
            with tempfile.TemporaryDirectory() as root:
                archive = Path(root) / 'SpokenMargins.xcarchive'
                apps = archive / 'Products/Applications'
                apps.mkdir(parents=True)
                app = make_app(apps, tools=tools)
                info = plistlib.loads((app / 'Info.plist').read_bytes())
                (app / 'Info.plist').write_bytes(plistlib.dumps({**info, **self.PHONE}))
                got = quiet(to.archive, SimpleNamespace(archive=str(archive), build='39.1', sha=GREEN))
                self.assertEqual(got[0], code, tools)

    def test_a_plain_release_or_wrong_number_or_commit_fails(self):
        for change in ({'SMPhoneBuild': 'NO'}, {'SMShareLinkCreation': 'NO'}, {'CFBundleVersion': '39'},
                       {'SMBuildCommit': LAST}):
            self.assertTrue(to.archive_problems({**self.PHONE, **change}, '39.1', GREEN), change)

    def test_the_committed_export_options_are_the_uploads_and_not_internal_only(self):
        owner = plistlib.loads((SCRIPTS / 'TestFlightOwnerUploadOptions.plist').read_bytes())
        upload = plistlib.loads((SCRIPTS / 'TestFlightUploadOptions.plist').read_bytes())
        self.assertEqual(to.export_options_problems(owner, upload), [])
        self.assertTrue(to.export_options_problems({**owner, 'testFlightInternalTestingOnly': True}, upload))
        self.assertTrue(to.export_options_problems({**owner, 'method': 'release-testing'}, upload))



class FakeGitHub:
    """GitHub's REST answers for What to Test: owner tags, one compare, PRs with files, issues."""

    def __init__(self, tags, commits, prs, issues):
        self.tags, self.commits, self.prs, self.issues = tags, commits, prs, issues
        self.paths = []

    def __call__(self, path):
        self.paths.append(path)
        if '/git/matching-refs/tags/owner-testflight' in path:
            page = int(re.search(r'[?&]page=(\d+)', path).group(1))
            rows = [{'ref': f'refs/tags/owner-testflight/0.1-build-38.{n}', 'object': {'type': 'commit', 'sha': 'OLD'}}
                    for n in range(1, 101)]  # a full first page of older builds, as after 50 days
            if page == 2:
                return [{'ref': f'refs/tags/owner-testflight/0.1-build-{b}', 'object': {'type': 'tag', 'sha': f'T{b}'}}
                    for b in self.tags]
            return rows if page == 1 else []
        match = re.search(r'/git/tags/T(.+)$', path)
        if match:
            return {'object': {'type': 'commit', 'sha': self.tags[match.group(1)]}}
        if '/compare/' in path:
            page = int(re.search(r'[?&]page=(\d+)', path).group(1))
            return {'commits': [{'commit': {'message': m}} for m in self.commits] if page == 1 else []}
        match = re.search(r'/pulls/(\d+)/files', path)
        if match:
            page = int(re.search(r'[?&]page=(\d+)', path).group(1))
            return [{'filename': f} for f in self.prs[int(match.group(1))][2]] if page == 1 else []
        match = re.search(r'/pulls/(\d+)$', path)
        if match:
            title, body, _ = self.prs[int(match.group(1))]
            return {'title': title, 'body': body}
        match = re.search(r'/issues/(\d+)$', path)
        if match and int(match.group(1)) == 410:  # GitHub's answer for a deleted issue in a readable repo
            raise to.Failure(f'gh api {path} failed: gh: This issue was deleted (HTTP 410)')
        if match and int(match.group(1)) not in self.issues:
            raise to.Failure(f'gh api {path} failed: gh: Not Found (HTTP 404)')
        if match:
            title, labels = self.issues[int(match.group(1))]
            return {'title': title, 'labels': [{'name': n} for n in labels]}
        raise AssertionError(path)


def notes_github():
    return FakeGitHub(
        tags={'39.1': LAST, '39.2': GREEN},
        commits=['Merge pull request #11 from o/a\n\nx', 'Fix the card (#5707)', 'Merge pull request #12 from o/b',
                 'Merge pull request #13 from o/c'],
        prs={11: ('Never cut the card buttons (#5707)', 'Closes #5707', ['App/SpokenMarginsApp/Sources/A.swift']),
             12: ('Lane: faster sweep', 'Part of #900', ['scripts/sm_sweep.py']),
             13: ("Write out a friend's voice Margin", 'Part of #6155\nCloses #3216',
                  ['Packages/SessionKit/Sources/SessionKit/B.swift', 'App/SpokenMarginsAppTests/BTests.swift'])},
        issues={5707: ('Arrival buttons are cut', {'bug'}), 900: ('Lane', set()),
                6155: ("A friend's voice Margin has no words", {'needs-owner'}), 3216: ('Sharing loop', {'tracker'})})


class NotesAsc(FakeAsc):
    """FakeAsc with the build's beta localization: TEXT is its whatsNew, LOC its id (None: no localization yet)."""

    def __init__(self, text='', loc='L1', sticks=True):
        super().__init__([OURS], versions=['39', '39.1', '39.2'])
        self.text, self.loc, self.sticks = text, loc, sticks

    def get(self, path):
        if path.endswith('/betaBuildLocalizations?limit=50'):
            if self.loc is None:
                return {'data': []}
            return {'data': [{'id': self.loc, 'attributes': {'locale': 'en-US', 'whatsNew': self.text}}]}
        return super().get(path)

    def send(self, method, path, payload):
        self.sent.append((method, path, payload))
        if self.sticks:
            self.text = payload['data']['attributes']['whatsNew']
            self.loc = self.loc or 'L2'


class WhatToTestTests(unittest.TestCase):
    """#6250, owner 2026-12-14: "All I see is the app description. Nothing specific to test." """

    def text(self):
        text, sha = to.build_notes('39.2', None, notes_github(), 'o/r')
        self.assertEqual(sha, GREEN)
        return text

    def test_app_changes_come_first_by_their_pr_title_then_phone_checks_then_a_count(self):
        text = self.text()
        self.assertTrue(text.startswith(f'Build 39.2, from main at {GREEN[:7]}.'))
        self.assertIn('Since your last build, 39.1, 3 changes were merged.', text)
        app = text.index('What changed in the app:')
        self.assertLess(app, text.index('- Never cut the card buttons (#5707)'))
        self.assertIn("- Write out a friend's voice Margin (#6155)", text)  # the tracker is left out
        phone = text.index('Please check these on your phone:')
        self.assertLess(text.index("- Write out a friend's voice Margin (#6155)"), phone)
        self.assertIn("- A friend's voice Margin has no words (#6155)", text[phone:])
        self.assertNotIn('Arrival buttons are cut', text[phone:])  # no phone-check label
        self.assertIn('1 other change was behind the scenes', text)
        self.assertNotIn('Lane: faster sweep', text)

    def test_reads_only_the_two_tags_it_uses(self):
        github = notes_github()
        to.build_notes('39.2', None, github, 'o/r')
        self.assertEqual(len([p for p in github.paths if '/git/tags/' in p]), 2)

    def test_linked_issues_table(self):
        rows = {'Closes #5': [5], 'closes: #5': [5], 'Fixes #5, #6 and #7': [5, 6, 7], 'Part of #5\nCloses #6': [5, 6],
                '> Closes #9\nPart of #5': [5], 'Mentions #5': [], 'Closes #12': [], '': []}
        for body, expected in rows.items():
            github = notes_github()
            github.prs[12] = ('T', body, [])
            self.assertEqual(to.pr_change(github, 'o/r', 12)['issues'], expected, body)

    def test_one_change_reads_in_the_singular_and_a_deleted_issue_is_left_out(self):
        github = notes_github()
        github.commits = ['Merge pull request #11 from o/a']
        github.prs[11] = ('Never cut the card buttons', 'Closes #5707\nPart of #404\nPart of #410', ['App/A.swift'])
        text, _ = to.build_notes('39.2', None, github, 'o/r')
        self.assertIn('1 change was merged.', text)
        self.assertIn('- Never cut the card buttons (#5707)', text)

    def test_a_branch_commit_naming_an_issue_is_not_a_pr(self):
        github = notes_github()
        self.assertEqual(to.merged_prs(github, 'o/r', LAST, GREEN), [11, 12, 13])

    def test_nothing_noticeable_and_the_first_build_say_so(self):
        github = notes_github()
        github.prs = {k: v for k, v in github.prs.items() if k == 12}
        github.commits = ['Merge pull request #12 from o/b']
        text, _ = to.build_notes('39.2', None, github, 'o/r')
        self.assertIn('Nothing in the app changed that you should notice.', text)
        first, _ = to.build_notes('38.1', None, github, 'o/r')
        self.assertIn('first owner build', first)

    def test_an_untagged_build_needs_its_commit(self):
        with self.assertRaisesRegex(to.Failure, 'pass --sha'):
            to.build_notes('39.3', None, notes_github(), 'o/r')
        text, sha = to.build_notes('39.3', TIP, notes_github(), 'o/r')
        self.assertEqual(sha, TIP)
        self.assertIn('Since your last build, 39.2,', text)

    def test_a_long_list_is_cut_to_apples_limit_and_says_how_many_were_left_out(self):
        parts = ['Build 39.2, from main at abc.', 'What changed in the app:'] + [f'- change {i} ' + 'x' * 80
                                                                              for i in range(80)]
        text = to.fit(parts)
        self.assertLessEqual(len(text), to.NOTES_LIMIT)
        self.assertRegex(text, r'And \d+ more, left out to fit\.$')
        self.assertIn('- change 0 ', text)

    def test_phone_checks_outlast_app_changes_when_cut_and_an_overlong_head_is_cut_outright(self):
        parts = (['Build 39.2, from main at abc.', 'What changed in the app:'] +
                 [f'- change {i} ' + 'x' * 80 for i in range(60)] + [to.PHONE_HEADING, '- check the club'])
        text = to.fit(parts)
        self.assertLessEqual(len(text), to.NOTES_LIMIT)
        self.assertIn('- check the club', text)
        self.assertLessEqual(len(to.fit(['y' * 5000])), to.NOTES_LIMIT)

    def test_replaces_notes_this_job_wrote_for_another_build(self):
        asc = NotesAsc(text='Build 39.1, from main at ccccccc.\nOld notes.')
        quiet(to.notes, SimpleNamespace(build='39.2', sha=None), asc=asc, gh=notes_github(), sleep=lambda s: None)
        self.assertTrue(asc.text.startswith('Build 39.2,'))

    def test_sets_and_reads_back_the_text(self):
        asc = NotesAsc()
        result, out = quiet(to.notes, SimpleNamespace(build='39.2', sha=None), asc=asc, gh=notes_github(),
                            sleep=lambda s: None)
        self.assertEqual(result, 0)
        self.assertEqual(asc.sent[0][:2], ('PATCH', '/v1/betaBuildLocalizations/L1'))
        self.assertTrue(asc.text.startswith('Build 39.2,'))
        self.assertIn('read back', out)

    def test_posts_a_localization_when_the_build_has_none(self):
        asc = NotesAsc(loc=None)
        quiet(to.notes, SimpleNamespace(build='39.2', sha=None), asc=asc, gh=notes_github(), sleep=lambda s: None)
        method, path, payload = asc.sent[0]
        self.assertEqual((method, path), ('POST', '/v1/betaBuildLocalizations'))
        self.assertEqual(payload['data']['relationships']['build']['data']['id'], 'B39.2')

    def test_fails_when_app_store_connect_does_not_read_it_back(self):
        with self.assertRaisesRegex(to.Failure, 'does not read back'):
            quiet(to.notes, SimpleNamespace(build='39.2', sha=None), asc=NotesAsc(sticks=False), gh=notes_github(),
                  sleep=lambda s: None)

    def test_leaves_text_someone_else_wrote(self):
        asc = NotesAsc(text='Try the new club screen.')
        quiet(to.notes, SimpleNamespace(build='39.2', sha=None), asc=asc, gh=notes_github(), sleep=lambda s: None)
        self.assertEqual(asc.sent, [])
        self.assertEqual(asc.text, 'Try the new club screen.')


class WorkflowTests(unittest.TestCase):
    PATH = ROOT / '.github/workflows/testflight-owner.yml'

    def setUp(self):
        self.flow = parse(self.PATH)
        self.text = self.PATH.read_text()

    def test_the_only_trigger_is_a_dispatch(self):
        triggers = self.flow.get('on') or self.flow.get(True)
        self.assertEqual(set(triggers), {'workflow_dispatch'})

    def test_every_job_refuses_any_ref_but_main(self):
        for name, job in self.flow['jobs'].items():
            self.assertIn("github.ref == 'refs/heads/main'", job['if'], name)
            self.assertIn('main only', job['steps'][0]['run'], name)

    def test_no_job_waits_for_an_approval_and_the_key_stays_in_phone_build(self):
        environments = {name: job.get('environment') for name, job in self.flow['jobs'].items()}
        self.assertEqual(set(environments.values()), {'phone-build', 'agent-identity'})
        self.assertNotIn('environment: testflight-upload', self.text)

    def test_it_archives_the_planned_commit_with_the_phone_build_settings_and_exports_for_upload(self):
        self.assertIn('ref: ${{ needs.plan.outputs.sha }}', self.text)
        self.assertIn('-xcconfig Config/PhoneBuild.xcconfig', self.text)
        self.assertIn('"CURRENT_PROJECT_VERSION=$BUILD"', self.text)
        self.assertIn('-exportOptionsPlist scripts/TestFlightOwnerUploadOptions.plist', self.text)
        self.assertNotIn('scripts/TestFlightUploadOptions.plist', self.text)

    def test_every_upload_sets_what_to_test_and_a_hand_start_can_set_it_alone(self):
        wait = [step.get('run', '') for step in self.flow['jobs']['wait']['steps']]
        self.assertIn('testflight_owner.py notes --build "$BUILD" --sha "$SHA"', wait[-1])
        self.assertIn('wait --build', wait[-2])  # the build is his before any GitHub read
        self.assertIn("inputs.notes_for == ''", self.flow['jobs']['plan']['if'])
        self.assertIn("inputs.notes_for != ''", self.flow['jobs']['notes']['if'])
        self.assertIn('BUILD: ${{ inputs.notes_for }}', self.text)  # never pasted into the script itself
        self.assertNotIn('--build ${{', self.text)

    def test_the_tag_prefix_is_not_one_testflight_testers_request_reads(self):
        request = (ROOT / '.github/workflows/testflight-testers-request.yml').read_text()
        self.assertIn('tags/testflight/', request)
        self.assertFalse(to.TAG_PREFIX.startswith('testflight/'))


if __name__ == '__main__':
    unittest.main()
