"""scripts/owner_tap_alert.py: when a PR into next waits only for the owner's merge tap (#2047)."""
import contextlib
import importlib.util
import io
import re
import subprocess
import tempfile
import sys
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import owner_tap_alert as alert  # noqa: E402
import owner_review_tap  # noqa: E402

spec = importlib.util.spec_from_file_location('lane_merge_rules_for_tap_alert', SCRIPTS / 'lane_merge_rules.py')
lane = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lane)

REPO = 'owner/app'
HEAD = 'a' * 40
OLD = 'b' * 40
BOT = {'login': 'github-actions[bot]'}
WORKFLOW = [{'filename': '.github/workflows/lane.yml'}]
TEMPLATE_ONLY = [{'filename': '.github/ISSUE_TEMPLATE/bug.yml'}]


def pr(**over):
    base = {'number': 7, 'draft': False, 'mergeable': True, 'mergeable_state': 'clean',
            'head': {'sha': HEAD, 'repo': {'full_name': REPO}}, 'base': {'ref': 'main'}}
    base.update(over)
    return base


def audit(sha, verdict, at='2026-10-18T10:00:00Z', association='OWNER', login='uncomposed'):
    return {'user': {'login': login}, 'author_association': association, 'created_at': at,
            'body': f'**Claude audit on `{sha[:7]}`**\n\n{verdict}\n\nmore text'}


TESTED_BASE = 'd' * 40  # the base commit the guard check's pull_request run merged with


def run(name, status='completed', conclusion='success', run_id=900):
    return {'name': name, 'status': status, 'conclusion': conclusion,
            'details_url': f'https://github.com/{REPO}/actions/runs/{run_id}/job/5'}


GUARD = run(alert.GUARD_CHECK)
GREEN = [run('lane'), run('check', conclusion='skipped'), GUARD]
CLEAN = [audit(HEAD, 'No blocking findings.')]


def ready(p=None, files=WORKFLOW, runs=GREEN, statuses=(), comments=CLEAN, stale='', reviews=()):
    return alert.readiness(p or pr(), files, list(runs), list(statuses), list(comments), REPO, stale, list(reviews))


def review(state, commit=HEAD, at='2026-11-24T06:12:29Z', login='uncomposed'):
    return {'user': {'login': login}, 'state': state, 'commit_id': commit, 'submitted_at': at}


class ReadinessTable(unittest.TestCase):
    """The rows the brief names, plus the neighbours that would make an alert lie or go missing."""

    def test_rows(self):
        previous = {'user': BOT, 'author_association': 'NONE', 'body': 'x\n' + alert.MARKER.format(sha=HEAD)}
        old_alert = {'user': BOT, 'author_association': 'NONE', 'body': alert.MARKER.format(sha=OLD)}
        rows = [
            ('clean audit on the head', {}, True, 'ready: .github/workflows/lane.yml'),
            ('no owner-tap paths', {'files': [{'filename': 'App/x.swift'}]}, False, 'no owner-tap paths'),
            ('a rename out of .github counts', {'files': [{'filename': 'docs/x.yml',
                                                         'previous_filename': '.github/x.yml'}],
                                                'comments': []}, True, 'ready'),
            ('the merge rules themselves', {'files': [{'filename': 'scripts/lane_merge_rules.py'}]}, True, 'ready'),
            ('draft', {'p': pr(draft=True)}, False, 'draft'),
            ('fork head', {'p': pr(head={'sha': HEAD, 'repo': {'full_name': 'eve/app'}})}, False, 'not in this'),
            ('fork deleted', {'p': pr(head={'sha': HEAD, 'repo': None})}, False, 'not in this'),
            ('mergeability unknown', {'p': pr(mergeable=None)}, False, 'not worked out'),
            ('owner already tapped', {'p': pr(labels=[{'name': 'owner-tap'}])}, False, 'already tapped'),
            # 2026-11-24: his approving review of the head is the same tap (owner_review_tap.py).
            ('owner approved the head', {'reviews': [review('APPROVED')]}, False, 'already tapped (his approval'),
            ('owner approved an older head', {'reviews': [review('APPROVED', OLD)]}, True, 'ready'),
            ('owner approved, then asked for changes', {'reviews': [review('APPROVED'),
                                                                   review('CHANGES_REQUESTED', at='2026-11-24T07:00:00Z')]},
             True, 'ready'),
            ('owner approval dismissed', {'reviews': [review('DISMISSED')]}, True, 'ready'),
            ('owner approved, then commented', {'reviews': [review('APPROVED'),
                                                           review('COMMENTED', at='2026-11-24T07:00:00Z')]},
             False, 'already tapped'),
            ('someone else approved', {'reviews': [review('APPROVED', login='pat')]}, True, 'ready'),
            ('a bot approved', {'reviews': [review('APPROVED', login='github-actions[bot]')]}, True, 'ready'),
            ('another label', {'p': pr(labels=[{'name': 'needs-mac'}])}, True, 'ready'),
            ('conflict', {'p': pr(mergeable=False, mergeable_state='dirty')}, False, 'conflicts'),
            ('failing check', {'runs': GREEN + [run('host', conclusion='failure')]}, False, 'checks failed: host'),
            ('cancelled required check', {'runs': [run('hosted fast: portable', conclusion='cancelled')]},
             False, 'checks failed: hosted fast: portable'),
            ('cancelled lane-conflicts check (#5249)',
             {'runs': GREEN + [run('check', conclusion='cancelled')]}, True, 'ready'),
            ('pending check', {'runs': GREEN + [run('lane-conflicts', status='queued', conclusion=None)]},
             False, 'checks pending'),
            ('in-progress check', {'runs': [run('lane', status='in_progress', conclusion=None)]}, False, 'pending'),
            ('our own running job is ignored', {'runs': GREEN + [run('owner-tap-alert', 'in_progress', None)]},
             True, 'ready'),
            ('the other workflow\'s alert job is ignored too', {'runs': GREEN + [run('owner-tap-alert', 'queued', None)]},
             True, 'ready'),
            ('failed commit status', {'statuses': [{'context': 'ci', 'state': 'failure'}]}, False, 'failed: ci'),
            ('pending commit status', {'statuses': [{'context': 'ci', 'state': 'pending'}]}, False, 'pending'),
            ('status fixed later (newest first)', {'statuses': [{'context': 'ci', 'state': 'success'},
                                                                {'context': 'ci', 'state': 'failure'}]},
             True, 'ready'),
            ('guard check never ran on the head', {'runs': [run('lane')]}, False, 'has not run on this head'),
            ('guard check red', {'runs': [run('lane'), run(alert.GUARD_CHECK, conclusion='failure')]},
             False, 'checks failed: workflow files parse'),
            ('guard check skipped', {'runs': [run('lane'), run(alert.GUARD_CHECK, conclusion='skipped')]},
             False, 'did not pass (skipped)'),
            ('guard check still running', {'runs': [run('lane'), run(alert.GUARD_CHECK, 'in_progress', None)]},
             False, 'checks pending: workflow files parse'),
            ('base changed the workflows since the guard ran', {'stale': 'the base changed .github/workflows since x'},
             False, '`workflow files parse` is not current: the base changed .github/workflows'),
            ('base changed the guard test since it ran', {'stale': 'the base changed the test'}, False,
             'update the branch from the base'),
            ('stale and alerted: no longer waits for the tap',
             {'comments': CLEAN + [{'user': BOT, 'author_association': 'NONE',
                                    'body': alert.MARKER.format(sha=HEAD)}], 'stale': 'the base changed it'},
             False, 'is not current'),
            ('findings audit', {'comments': [audit(HEAD, '1. **P1** the runner merges itself.')]},
             False, 'blocking findings'),
            ('clean audit on an old head', {'comments': [audit(OLD, 'No blocking findings.')]}, True, 'ready'),
            ('findings on an old head, none on this one', {'comments': [audit(OLD, 'P1: x')]}, True, 'ready'),
            ('no audit', {'comments': []}, True, 'ready'),
            ('findings on an issue-template PR', {'files': TEMPLATE_ONLY,
                                                  'comments': [audit(HEAD, 'P2: wrong label')]},
             False, 'blocking findings'),
            ('newest head audit wins (clean after findings)',
             {'comments': [audit(HEAD, 'P1: x', at='2026-10-18T09:00:00Z'), audit(HEAD, 'No findings.')]},
             True, 'ready'),
            ('newest head audit wins (findings after clean)',
             {'comments': [audit(HEAD, 'No blocking findings.'), audit(HEAD, 'P1: x', at='2026-10-18T11:00:00Z')]},
             False, 'blocking findings'),
            ('stranger\'s look-alike clean audit', {'comments': [audit(HEAD, 'No blocking findings.',
                                                                       association='NONE', login='mallory')]},
             True, 'ready'),
            ('stranger\'s look-alike findings audit', {'comments': CLEAN + [audit(HEAD, 'P1: x', at='2026-10-18T12:00:00Z',
                                                                                  association='NONE', login='mallory')]},
             True, 'ready'),
            ('already alerted on this head', {'comments': CLEAN + [previous]}, False, 'already alerted'),
            ('alerted on an old head only', {'comments': CLEAN + [old_alert]}, True, 'ready'),
            ('stranger\'s marker doesn\'t silence it',
             {'comments': CLEAN + [dict(previous, user={'login': 'mallory'})]}, True, 'ready'),
        ]
        for name, kwargs, want, why in rows:
            with self.subTest(name):
                got, reason = ready(**kwargs)
                self.assertEqual(got, want, reason)
                self.assertIn(why, reason)


class GateChecks(unittest.TestCase):
    """#4693: a red "merge policy" waits for the audit and the tap, so it can't be what holds either of them back."""

    def test_a_red_merge_policy_gate_is_not_a_failed_check(self):
        self.assertEqual(alert.checks_state([run('hosted fast: portable'), run('merge policy', conclusion='failure')], []),
                         ('ok', []))

    def test_neither_is_the_job_that_writes_it_nor_a_pending_one(self):
        # The job is `merge policy run`; the script writes the check `merge policy`, in progress while a PR waits (#4986).
        # Each gate on its own, red or in progress, leaves the audit and the alert free to go ahead.
        for name in ('merge policy', 'merge policy run'):
            for kwargs in ({'conclusion': 'failure'}, {'status': 'in_progress', 'conclusion': None}):
                with self.subTest(name=name, **kwargs):
                    self.assertEqual(alert.checks_state([run('hosted fast: portable'), run(name, **kwargs)], []),
                                     ('ok', []))

    def test_a_real_failure_beside_it_still_fails(self):
        state, names = alert.checks_state([run('hosted fast: portable', conclusion='failure'),
                                           run('merge policy', conclusion='failure')], [])
        self.assertEqual((state, names), ('failed', ['hosted fast: portable']))

    def test_the_gate_as_a_commit_status_is_skipped_too(self):
        # #5162: `merge policy` is a commit status now. A pending or failed one must not hold back the audit or the
        # alert it waits for, or each waits on the other forever.
        for state in ('pending', 'failure', 'error'):
            with self.subTest(state=state):
                self.assertEqual(alert.checks_state([run('hosted fast: portable')],
                                                    [{'context': 'merge policy', 'state': state}]), ('ok', []))
        self.assertEqual(alert.checks_state([run('hosted fast: portable')],
                                            [{'context': 'merge policy', 'state': 'pending'},
                                             {'context': 'main-t3', 'state': 'failure'}]), ('failed', ['main-t3']))


class AlertBody(unittest.TestCase):
    def test_asks_for_the_label_or_an_approval_never_the_merge_button(self):
        body = alert.alert_body(pr(user={'login': 'spoken-margins-agent[bot]'}), ['.github/x.yml'], 'uncomposed',
                                audited=True)
        self.assertNotIn('Merge pull request', body)
        self.assertIn('add the `owner-tap` label (it also covers later pushes', body)
        self.assertIn(f'Or approve head `{HEAD[:7]}`', body)
        own = alert.alert_body(pr(user={'login': 'uncomposed'}), ['.github/x.yml'], 'uncomposed', audited=True)
        self.assertIn('add the `owner-tap` label', own)
        self.assertNotIn('approve', own)  # GitHub refuses an approval of one's own PR
        self.assertIn('no merge button', body)
        stuck = alert.alert_body(pr(labels=[{'name': 'needs-fix'}]), ['.github/x.yml'], 'uncomposed', audited=True)
        self.assertIn('will not queue', stuck)
        self.assertNotIn('by itself', stuck)

    def test_mentions_owner_and_carries_marker_for_the_full_head(self):
        body = alert.alert_body(pr(), ['.github/workflows/lane.yml'], 'uncomposed', audited=True)
        self.assertTrue(body.startswith('@uncomposed '))
        self.assertIn('no blocking findings', body)
        self.assertIn('no Claude audit covers this head',
                      alert.alert_body(pr(), ['.github/x.yml'], 'uncomposed', audited=False))
        self.assertEqual(alert.MARKER_RE.findall(body), [HEAD])
        # The alert it posts silences the next run on the same head.
        comment = {'user': BOT, 'author_association': 'NONE', 'body': body}
        self.assertEqual(ready(comments=CLEAN + [comment]), (False, f'already alerted on {HEAD[:7]}'))


class SameRulesAsTheMergeRules(unittest.TestCase):
    def test_constants_match_the_merge_rules(self):
        self.assertEqual(alert.OWNER_TAP_FILES, lane.OWNER_TAP_FILES)  # both scripts/owner_tap_paths.py (#6113)
        self.assertEqual(alert.OWNER_TAP_PREFIXES, lane.OWNER_TAP_PREFIXES)
        self.assertEqual(alert.AUDITS, lane.AUDITS)
        self.assertEqual(alert.AUDIT_SHA.pattern, lane.AUDIT_SHA.pattern)
        self.assertEqual(alert.CLEAN_AUDIT.pattern, lane.CLEAN_AUDIT.pattern)
        self.assertEqual(alert.OWNER_LOGIN, owner_review_tap.OWNER_LOGIN)
        self.assertIs(alert.owner_review_tap, owner_review_tap)  # the approval rule is the shared one, not a copy

    def test_cancel_superseded_checks_are_lane_conflicts_jobs_and_not_required(self):
        import required_checks
        import yaml
        jobs = yaml.safe_load((SCRIPTS.parent / '.github/workflows/lane-conflicts.yml').read_text())['jobs']
        names = {job.get('name', job_id) for job_id, job in jobs.items()}
        self.assertLessEqual(alert.CANCEL_SUPERSEDED_CHECKS, names)
        self.assertFalse(alert.CANCEL_SUPERSEDED_CHECKS & set(required_checks.REQUIRED_CHECKS))


class CancelledRuns(unittest.TestCase):
    """#5249: lane-conflicts' one concurrency group cancels older runs by design; that grey `check` held #5161,
    #5177, #5185 and #5186 out of the audit for 3 to 4 hours as "checks failed"."""

    def test_a_cancelled_lane_conflicts_check_is_not_a_failure(self):
        self.assertEqual(alert.checks_state([run('hosted fast: portable'), run('check', conclusion='cancelled')], []),
                         ('ok', []))

    def test_any_other_cancelled_check_still_fails(self):
        # Required checks, and checks such as `compat` (packet and database compatibility) and `signoff` whose cancelled
        # run checked nothing.
        for name in ('hosted fast: portable', 'hosted fast: scope', 'hosted web: build and Playwright', 'compat',
                     'signoff', 'workflow files parse'):
            with self.subTest(name=name):
                self.assertEqual(alert.checks_state([run(name, conclusion='cancelled')], []), ('failed', [name]))

    def test_other_endings_of_a_check_that_is_not_required_still_fail(self):
        for conclusion in sorted(alert.FAILED - {'cancelled'}):
            with self.subTest(conclusion=conclusion):
                self.assertEqual(alert.checks_state([run('check', conclusion=conclusion)], []), ('failed', ['check']))


class FakeApi:
    def __init__(self, heads=(HEAD, HEAD), comments=CLEAN, labels=(), files=None, runs=None, closed=(),
                 base_changes=(), workflow_run=None, reviews=()):
        self.reviews, self.review_reads = list(reviews), 0
        self.repo, self.heads, self.comments, self.posted, self.labels = REPO, list(heads), list(comments), [], []
        self.tap_ops, self.pr_labels, self.files, self.runs, self.closed = [], list(labels), files, runs, list(closed)
        self.base_changes, self.api_calls = list(base_changes), []  # paths the base changed since TESTED_BASE
        self.workflow_run = workflow_run if workflow_run is not None else {
            'event': 'pull_request', 'head_sha': HEAD, 'pull_requests': [{'number': 7, 'base': {'sha': TESTED_BASE}}]}

    def get(self, path):
        if path.startswith('actions/runs/'):  # the guard run's recorded base
            self.api_calls.append(path)
            return self.workflow_run
        return pr(head={'sha': self.heads.pop(0), 'repo': {'full_name': REPO}},
                  labels=[{'name': n} for n in self.pr_labels])

    def contents(self, path, ref):
        """A file's object or a directory's entries; they differ between TESTED_BASE and main for a changed path."""
        self.api_calls.append(f'contents/{path}@{ref}')
        changed = ref == 'main' and any(c == path or c.startswith(path + '/') for c in self.base_changes)
        sha = 'new' if changed else 'old'
        return [{'name': 'lane.yml', 'sha': sha}] if path.endswith('workflows') else {'sha': sha}

    def get_all(self, path):
        if path.startswith('pulls/7/files'):
            return WORKFLOW if self.files is None else self.files
        if '/check-runs' in path:
            return GREEN if self.runs is None else self.runs
        if '/statuses' in path:
            return []
        if path.startswith('pulls/7/reviews'):
            self.review_reads += 1
            return self.reviews
        return self.comments

    def comment(self, number, body):
        self.posted.append((number, body))

    def add_tap_label(self, number):
        self.tap_ops.append(('add', number))

    def closed_with_tap_label(self):
        return self.closed

    def readd_label(self, number, label):
        self.labels.append(('readd', number, label))

    def remove_label(self, number, label):
        self.labels.append(('remove', number, label))


class CheckPr(unittest.TestCase):
    def test_posts_once_when_ready(self):
        api = FakeApi()
        self.assertIn('alert posted', alert.check_pr(api, 7, 'uncomposed', dry_run=False))
        self.assertEqual(len(api.posted), 1)

    def test_head_moved_during_the_check_posts_nothing(self):
        api = FakeApi(heads=(HEAD, OLD))
        self.assertEqual(alert.check_pr(api, 7, 'uncomposed', dry_run=False), 'head moved during the check')
        self.assertEqual(api.posted, [])

    def test_dry_run_posts_nothing(self):
        api = FakeApi()
        self.assertIn('dry run', alert.check_pr(api, 7, 'uncomposed', dry_run=True))
        self.assertEqual(api.posted, [])

    def test_via_label_re_adds_the_label_and_posts_nothing(self):
        # On the Mac `gh` is the owner, whose comment would notify nobody: ask the labeled Actions run instead.
        api = FakeApi()
        self.assertIn('re-added', alert.check_pr(api, 7, 'uncomposed', dry_run=False, via_label=alert.LABEL))
        self.assertEqual((api.posted, api.labels), ([], [('readd', 7, 'owner-tap-check')]))

    def test_via_label_leaves_a_pr_that_is_not_ready_alone(self):
        api = FakeApi(comments=[])
        api.get_all = lambda path, base=api.get_all: ([run('lane', 'queued', None)] if '/check-runs' in path
                                                       else base(path))
        self.assertIn('checks pending', alert.check_pr(api, 7, 'uncomposed', dry_run=False, via_label=alert.LABEL))
        self.assertEqual(api.labels, [])

    def test_clear_label_removes_it_after_the_check(self):
        api = FakeApi()
        with mock.patch.object(alert, 'GitHubApi', return_value=api), contextlib.redirect_stdout(io.StringIO()):
            alert.main(['--repo', REPO, '--pr', '7', '--clear-label', alert.LABEL])
        self.assertEqual(len(api.posted), 1)
        self.assertEqual(api.labels, [('remove', 7, 'owner-tap-check')])

    def test_mention_defaults_to_the_owner_login_not_the_org(self):
        api = FakeApi()  # the repo's owner is the Spoken-Margins org after #2169; the owner is a person
        with mock.patch.object(alert, 'GitHubApi', return_value=api), contextlib.redirect_stdout(io.StringIO()):
            alert.main(['--repo', 'Spoken-Margins/spoken-margins-native', '--pr', '7'])
        self.assertTrue(api.posted[0][1].startswith('@uncomposed '))

    def test_one_pr_is_checked_without_scripts_trunk(self):
        # #2270: the check failed with "No module named 'trunk'" before it looked at the PR, though a single PR
        # needs no trunk. Run the script from a folder that holds only it and its comment_trust and owner-tap list
        # imports (owner_tap_paths.py, #6113: the workflows check it out with this file).
        with tempfile.TemporaryDirectory() as folder:
            for name in ('owner_tap_alert.py', 'comment_trust.py', 'owner_tap_paths.py'):
                (Path(folder) / name).write_text((SCRIPTS / name).read_text())
            loader = (f"import sys; sys.path.insert(0, {folder!r}); import owner_tap_alert as a; "
                      "a.GitHubApi = lambda repo: (_ for _ in ()).throw(RuntimeError('reached the API'))\n"
                      "sys.exit(a.main(sys.argv[1:]))")
            single = subprocess.run([sys.executable, '-c', loader, '--repo', REPO, '--pr', '7'],
                                    capture_output=True, text=True)
            sweep = subprocess.run([sys.executable, '-c', loader, '--repo', REPO], capture_output=True, text=True)
        self.assertIn('reached the API', single.stderr)  # past the point where the import used to fail
        self.assertNotIn('trunk', single.stderr)
        self.assertIn("No module named 'trunk'", sweep.stderr)  # a sweep needs the trunk and says so

    def test_mention_must_be_a_plain_login(self):
        with mock.patch.dict('os.environ', {'GH_REPO': REPO}), self.assertRaises(SystemExit), \
                contextlib.redirect_stderr(io.StringIO()):
            alert.main(['--mention', 'uncomposed team'])


class PersistentLabel(unittest.TestCase):
    """`needs-owner-tap` stays on a PR exactly while it waits for the owner's tap (owner, 2026-10-22)."""
    TAP = alert.TAP_LABEL
    ALERTED = [{'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T09:00:00Z',
                'body': alert.alert_body(pr(), ['.github/workflows/lane.yml'], 'uncomposed', audited=True)}] + CLEAN

    def check(self, **kw):
        api = FakeApi(**kw)
        alert.check_pr(api, 7, 'uncomposed', dry_run=False)
        return api

    def test_a_ready_pr_gets_the_label_and_the_alert(self):
        api = self.check()
        self.assertEqual((api.tap_ops, len(api.posted)), ([('add', 7)], 1))

    def test_an_alerted_pr_keeps_the_label_and_gets_no_second_comment_or_churn(self):
        api = self.check(comments=self.ALERTED)
        self.assertEqual((api.tap_ops, api.posted), ([('add', 7)], []))
        api = self.check(comments=self.ALERTED, labels=[self.TAP])
        self.assertEqual((api.tap_ops, api.labels, api.posted), ([], [], []))

    def test_a_pr_that_stops_qualifying_loses_the_label(self):
        for name, over in [('failing check', dict(runs=[run('lane', conclusion='failure')])),
                           ('pending check', dict(runs=[run('lane', 'in_progress', None)])),
                           ('blocking audit', dict(comments=[audit(HEAD, '1. High: it loses data')]))]:
            with self.subTest(name):
                api = self.check(labels=[self.TAP], **over)
                self.assertEqual((api.labels, api.tap_ops), ([('remove', 7, self.TAP)], []))

    def test_a_pr_no_longer_touching_the_paths_loses_the_label(self):
        api = self.check(labels=[self.TAP], files=[{'filename': 'README.md'}])
        self.assertEqual(api.labels, [('remove', 7, self.TAP)])
        api = self.check(files=[{'filename': 'README.md'}])
        self.assertEqual((api.labels, api.tap_ops), ([], []))

    def test_dry_run_and_unknown_mergeability_leave_the_label_alone(self):
        api = FakeApi(labels=[self.TAP], runs=[run('lane', conclusion='failure')])
        alert.check_pr(api, 7, 'uncomposed', dry_run=True)
        self.assertEqual(api.labels, [])
        api = FakeApi(labels=[self.TAP])
        api.get = lambda path: pr(mergeable=None, labels=[{'name': self.TAP}])
        with mock.patch.object(alert, 'MERGEABLE_WAIT', 0):
            alert.check_pr(api, 7, 'uncomposed', dry_run=False)
        self.assertEqual(api.labels, [])

    def test_a_pr_the_owner_has_tapped_loses_the_label_and_gets_no_alert(self):
        api = self.check(labels=[self.TAP, 'owner-tap'])
        self.assertEqual((api.labels, api.tap_ops, api.posted), ([('remove', 7, self.TAP)], [], []))
        api = self.check(labels=['owner-tap'])
        self.assertEqual((api.labels, api.tap_ops, api.posted), ([], [], []))

    def test_a_pr_the_owner_approved_loses_the_label_and_gets_no_alert(self):
        # 2026-11-24: #5212, #5252 and #5256 were approved by him and still listed as waiting for his tap.
        api = self.check(labels=[self.TAP], reviews=[review('APPROVED')])
        self.assertEqual((api.labels, api.tap_ops, api.posted, api.review_reads), ([('remove', 7, self.TAP)], [], [], 1))
        api = self.check(reviews=[review('APPROVED', OLD)])  # an approval of an older head is no tap
        self.assertEqual((api.tap_ops, len(api.posted)), ([('add', 7)], 1))

    def test_the_reviews_are_read_only_when_the_label_does_not_already_say_tapped(self):
        self.assertEqual(self.check(labels=['owner-tap']).review_reads, 0)
        self.assertEqual(self.check(files=[{'filename': 'README.md'}]).review_reads, 0)
        self.assertEqual(self.check().review_reads, 1)

    def test_unknown_mergeability_is_asked_again_before_giving_up(self):
        answers = [pr(mergeable=None), pr(mergeable=None), pr()]
        api = FakeApi()
        api.get = lambda path: answers.pop(0)
        with mock.patch.object(alert, 'MERGEABLE_WAIT', 0):
            self.assertTrue(alert.get_pr(api, 7)['mergeable'])
        self.assertEqual(answers, [])
        answers[:] = [pr(mergeable=None)] * 9
        with mock.patch.object(alert, 'MERGEABLE_WAIT', 0):
            self.assertIsNone(alert.get_pr(api, 7)['mergeable'])
        self.assertEqual(len(answers), 9 - alert.MERGEABLE_TRIES)

    def test_a_failing_label_write_does_not_stop_the_alert(self):
        api = FakeApi()
        def boom(number):
            raise subprocess.CalledProcessError(1, 'gh', stderr='HTTP 403')
        api.add_tap_label = boom
        with contextlib.redirect_stdout(io.StringIO()):
            alert.check_pr(api, 7, 'uncomposed', dry_run=False)
        self.assertEqual(len(api.posted), 1)

    def test_a_full_sweep_clears_closed_prs_but_a_single_pr_run_does_not(self):
        api = FakeApi(closed=[41, 42])
        api.get_all = lambda path, base=api.get_all: [{'number': 7}] if path.startswith('pulls?state=open') else base(path)
        with mock.patch.object(alert, 'GitHubApi', return_value=api), contextlib.redirect_stdout(io.StringIO()):
            alert.main(['--repo', REPO, '--base', 'main'])
        self.assertEqual([op for op in api.labels if op[0] == 'remove'], [('remove', 41, self.TAP), ('remove', 42, self.TAP)])
        api = FakeApi(closed=[41])
        with mock.patch.object(alert, 'GitHubApi', return_value=api), contextlib.redirect_stdout(io.StringIO()):
            alert.main(['--repo', REPO, '--pr', '7'])
        self.assertEqual(api.labels, [])

    def test_label_is_blue_and_described(self):
        self.assertNotIn(alert.TAP_LABEL_COLOR, {'d73a4a', 'ff0000', '0e8a16', '00ff00'})
        self.assertIn('merge tap', alert.TAP_LABEL_DESCRIPTION)


class GuardFreshness(unittest.TestCase):
    """The workflow-files check must have tested the merge the owner will tap (#2714)."""
    ALERTED = [{'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T09:00:00Z',
                'body': alert.alert_body(pr(), ['.github/workflows/lane.yml'], 'uncomposed', audited=True)}] + CLEAN
    WORKFLOW_CHANGED = ['App/x.swift', '.github/workflows/lane.yml']
    TEST_CHANGED = ['scripts/tests/test_workflow_files.py']

    def check(self, comments=CLEAN, **kw):
        api = FakeApi(comments=comments, heads=(HEAD,) * 4, **kw)
        return api, alert.check_pr(api, 7, 'uncomposed', dry_run=False)

    def test_compares_the_base_now_with_the_commit_the_guard_run_merged_with(self):
        api, result = self.check()
        self.assertIn('alert posted', result)
        self.assertEqual(api.api_calls, [
            'actions/runs/900', f'contents/.github/workflows@{TESTED_BASE}', 'contents/.github/workflows@main',
            f'contents/scripts/tests/test_workflow_files.py@{TESTED_BASE}',
            'contents/scripts/tests/test_workflow_files.py@main'])

    def test_the_2641_sequence_is_not_ready_and_posts_nothing(self):
        # Green check, clean audit, then the base gained the honesty guard (#2603, #2596) before the owner's tap.
        for name, changed in (('workflows', self.WORKFLOW_CHANGED), ('guard test', self.TEST_CHANGED)):
            with self.subTest(name):
                api, result = self.check(base_changes=changed)
                self.assertIn('is not current: the base changed', result)
                self.assertEqual((api.posted, api.tap_ops), ([], []))

    def test_other_base_changes_leave_it_ready(self):
        # `.github/workflows-x` and `.github/ISSUE_TEMPLATE` are not under `.github/workflows/`.
        api, result = self.check(base_changes=['App/x.swift', '.github/ISSUE_TEMPLATE/bug.yml', '.github/workflows-x/a'])
        self.assertIn('alert posted', result)

    def test_a_late_rerun_of_the_job_is_judged_by_the_base_it_merged_with_not_by_when_it_started(self):
        # The re-run starts after the base changed, but its run still records the old base commit.
        api, result = self.check(base_changes=self.TEST_CHANGED)
        self.assertIn('is not current', result)

    def test_how_much_else_the_base_changed_does_not_matter(self):
        # A compare listing is capped at 300 files and the guard test sorts late in it; the contents read has no cap.
        api, result = self.check(base_changes=['f%d' % i for i in range(1000)] + self.TEST_CHANGED)
        self.assertIn('is not current: the base changed scripts/tests/test_workflow_files.py', result)
        api, result = self.check(base_changes=['f%d' % i for i in range(1000)])
        self.assertIn('alert posted', result)

    def test_a_guard_path_missing_on_one_side_counts_as_changed(self):
        api = FakeApi(heads=(HEAD,) * 4)
        api.contents = lambda path, ref: None if ref == 'main' else {'sha': 'old'}
        self.assertIn('is not current', alert.check_pr(api, 7, 'uncomposed', dry_run=False))
        api.contents = lambda path, ref: None
        self.assertIn('alert posted', alert.check_pr(api, 7, 'uncomposed', dry_run=False))

    def test_the_contents_read_treats_a_404_as_absent_and_raises_anything_else(self):
        api = alert.GitHubApi(REPO)
        err = lambda text: subprocess.CalledProcessError(1, 'gh', stderr=text)
        with mock.patch.object(alert.GitHubApi, 'get', side_effect=err('gh: Not Found (HTTP 404)')):
            self.assertIsNone(api.contents('x', 'main'))
        with mock.patch.object(alert.GitHubApi, 'get', side_effect=err('gh: Bad gateway (HTTP 502)')):
            with self.assertRaises(subprocess.CalledProcessError):
                api.contents('x', 'main')
        self.assertEqual(alert.guard_content(mock.Mock(contents=lambda p, r: [{'name': 'b', 'sha': '2'},
                                                                         {'name': 'a', 'sha': '1'}]), 'd', 'r'),
                         [('a', '1'), ('b', '2')])

    def test_a_run_that_did_not_test_this_heads_merge_is_not_trusted(self):
        for name, run_ in [
                ('a workflow_dispatch run tests the head alone', {'event': 'workflow_dispatch', 'head_sha': HEAD,
                                                                  'pull_requests': []}),
                ('another head', {'event': 'pull_request', 'head_sha': OLD,
                                  'pull_requests': [{'number': 7, 'base': {'sha': TESTED_BASE}}]}),
                ('another PR', {'event': 'pull_request', 'head_sha': HEAD,
                                'pull_requests': [{'number': 8, 'base': {'sha': TESTED_BASE}}]}),
                ('no PR recorded', {'event': 'pull_request', 'head_sha': HEAD, 'pull_requests': []})]:
            with self.subTest(name):
                api, result = self.check(workflow_run=run_)
                self.assertIn('did not test the merge', result)
                self.assertEqual(api.posted, [])
                self.assertEqual([c for c in api.api_calls if c.startswith('contents/')], [])

    def test_a_red_or_missing_guard_asks_nothing(self):
        for runs in ([run('lane')], [run('lane'), run(alert.GUARD_CHECK, conclusion='failure')]):
            api, result = self.check(runs=runs, base_changes=self.WORKFLOW_CHANGED)
            self.assertEqual(api.api_calls, [])
            self.assertEqual(api.posted, [])

    def test_an_alerted_head_that_goes_stale_is_warned_once_and_loses_the_label(self):
        api, result = self.check(comments=self.ALERTED, labels=[alert.TAP_LABEL], base_changes=self.WORKFLOW_CHANGED)
        self.assertEqual(result, 'stale warning posted')
        self.assertEqual(api.labels, [('remove', 7, alert.TAP_LABEL)])
        self.assertEqual(len(api.posted), 1)
        body = api.posted[0][1]
        self.assertTrue(body.startswith('@uncomposed hold your tap'))
        self.assertIn('the base changed .github/workflows', body)
        self.assertEqual(alert.STALE_RE.findall(body), [HEAD])
        # The warning silences the next run on the same head.
        warned = {'user': BOT, 'author_association': 'NONE', 'body': body}
        api, result = self.check(comments=self.ALERTED + [warned], base_changes=self.WORKFLOW_CHANGED)
        self.assertEqual((api.posted, 'is not current' in result), ([], True))

    def test_a_clean_audit_follow_up_is_not_posted_under_a_stale_warning(self):
        # Alerted before its audit, the base moved (hold warning posted), then the audit lands clean.
        unaudited = [{'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T09:00:00Z',
                      'body': alert.alert_body(pr(), ['.github/workflows/lane.yml'], 'uncomposed', audited=False)}]
        warned = {'user': BOT, 'author_association': 'NONE', 'body': alert.stale_body(HEAD, 'uncomposed', 'x')}
        comments = unaudited + [warned] + CLEAN
        api, result = self.check(comments=comments, base_changes=self.WORKFLOW_CHANGED)
        self.assertEqual(api.posted, [])
        # Without the base change the same comments do get the follow-up.
        api, result = self.check(comments=comments)
        self.assertEqual(result, 'audit follow-up posted')

    def test_stale_warning_via_label_and_dry_run_post_nothing(self):
        api = FakeApi(comments=self.ALERTED, heads=(HEAD,) * 4, base_changes=self.WORKFLOW_CHANGED)
        self.assertIn('re-added', alert.check_pr(api, 7, 'uncomposed', dry_run=False, via_label='owner-tap-check'))
        self.assertEqual((api.posted, api.labels), ([], [('readd', 7, 'owner-tap-check')]))
        api = FakeApi(comments=self.ALERTED, heads=(HEAD,) * 4, base_changes=self.WORKFLOW_CHANGED)
        self.assertIn('dry run', alert.check_pr(api, 7, 'uncomposed', dry_run=True))
        self.assertEqual(api.posted, [])

    def test_an_unalerted_stale_head_gets_no_warning(self):
        api, result = self.check(base_changes=self.WORKFLOW_CHANGED)
        self.assertEqual(api.posted, [])

    def test_a_stranger_cannot_silence_the_warning(self):
        fake = {'user': {'login': 'mallory'}, 'author_association': 'NONE', 'body': alert.STALE_MARKER.format(sha=HEAD)}
        api, result = self.check(comments=self.ALERTED + [fake], base_changes=self.WORKFLOW_CHANGED)
        self.assertEqual(result, 'stale warning posted')


class AuditFollowUp(unittest.TestCase):
    """An alert posted before the audit says so; the audit that lands later gets one follow-up (#2052)."""
    FIRST = {'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T09:00:00Z',
             'body': alert.alert_body(pr(), ['.github/workflows/lane.yml'], 'uncomposed', audited=False)}

    def check(self, comments, **kw):
        api = FakeApi(comments=comments)
        result = alert.check_pr(api, 7, 'uncomposed', dry_run=False, **kw)
        return api, result

    def test_a_clean_audit_after_the_alert_is_followed_up_once(self):
        api, result = self.check([self.FIRST] + CLEAN)
        self.assertEqual(result, 'audit follow-up posted')
        body = api.posted[0][1]
        self.assertIn('no blocking findings', body)
        self.assertEqual(alert.FOLLOWUP_RE.findall(body), [HEAD])
        again = {'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T11:00:00Z', 'body': body}
        api, result = self.check([self.FIRST, again] + CLEAN)
        self.assertEqual((api.posted, result), ([], f'already alerted on {HEAD[:7]}'))

    def test_a_blocking_audit_after_the_alert_says_to_hold_the_tap(self):
        api, _ = self.check([self.FIRST, audit(HEAD, '1. High: it loses data')])
        self.assertIn('hold your tap', api.posted[0][1])
        self.assertIn('it loses data', api.posted[0][1])

    def test_no_follow_up_without_an_audit_of_this_head_or_after_an_audited_alert(self):
        api, result = self.check([self.FIRST, audit(OLD, 'No blocking findings.')])
        self.assertEqual((api.posted, result), ([], f'already alerted on {HEAD[:7]}'))
        audited = {'user': BOT, 'author_association': 'NONE', 'created_at': '2026-10-18T09:00:00Z',
                   'body': alert.alert_body(pr(), ['.github/x.yml'], 'uncomposed', audited=True)}
        api, result = self.check([audited] + CLEAN)
        self.assertEqual((api.posted, result), ([], f'already alerted on {HEAD[:7]}'))

    def test_via_label_and_dry_run_post_nothing(self):
        api, result = self.check([self.FIRST] + CLEAN, via_label=alert.LABEL)
        self.assertEqual((api.posted, api.labels), ([], [('readd', 7, 'owner-tap-check')]))
        api = FakeApi(comments=[self.FIRST] + CLEAN)
        self.assertIn('dry run', alert.check_pr(api, 7, 'uncomposed', dry_run=True))
        self.assertEqual(api.posted, [])

    def test_a_head_that_moved_posts_nothing(self):
        api = FakeApi(heads=(HEAD, OLD), comments=[self.FIRST] + CLEAN)
        self.assertEqual(alert.check_pr(api, 7, 'uncomposed', dry_run=False), 'head moved during the check')
        self.assertEqual(api.posted, [])


class Workflow(unittest.TestCase):
    def setUp(self):
        self.text = (SCRIPTS.parent / '.github' / 'workflows' / 'owner-tap-alert.yml').read_text()

    def test_runs_hosted_from_the_base_with_no_kept_credentials(self):
        self.assertIn('runs-on: ubuntu-latest', self.text)  # off the owner's VPS since #2442
        self.assertIn('ref: ${{ github.event.pull_request.base.sha || github.sha }}', self.text)
        self.assertIn('persist-credentials: false', self.text)
        self.assertIn('github.event.pull_request.head.repo.full_name == github.repository', self.text)

    def test_the_token_may_read_workflow_runs_for_the_guard_check(self):
        self.assertIn('\n  actions: read\n', self.text)
        self.assertNotIn('actions: write', self.text)

    def test_job_names_are_the_ones_the_script_ignores(self):
        self.assertRegex(self.text, r'(?m)^\s+name: owner-tap-alert$')
        self.assertEqual(alert.OWN_CHECKS, {'owner-tap-alert'})

    def test_labeled_runs_only_for_the_check_label_and_clear_it(self):
        self.assertIn(f"github.event.label.name == '{alert.LABEL}'", self.text)
        self.assertIn('--clear-label "$CLEAR"', self.text)

    def test_the_token_may_write_labels_and_comments_on_a_pr(self):
        # With `pull-requests: read` every label and comment write on a PR answered 403 (#4939).
        self.assertIn('\n  pull-requests: write\n', self.text)
        self.assertNotIn('pull-requests: read', self.text)

    def test_the_owner_tap_label_and_a_schedule_start_a_check(self):
        self.assertIn('types: [reopened, ready_for_review, labeled, unlabeled]', self.text)
        self.assertIn('"owner-tap-check","owner-tap"', self.text)
        self.assertRegex(self.text, r"(?m)^  schedule:\n    - cron: '\d+(,\d+)* \* \* \* \*'$")

    def test_the_owners_review_starts_a_check(self):
        # His approval is his tap (2026-11-24), so his review event re-decides the `needs-owner-tap` label.
        self.assertIn('  pull_request_review:\n    types: [submitted, dismissed]\n', self.text)
        self.assertIn(f"github.event.review.user.login == '{owner_review_tap.OWNER_LOGIN}'", self.text)

    def test_every_alert_job_checks_out_the_shared_approval_rule(self):
        for name in ('owner-tap-alert.yml', 'hosted-portable.yml', 'shipped-build-compat.yml'):
            with self.subTest(name):
                text = (SCRIPTS.parent / '.github' / 'workflows' / name).read_text()
                self.assertIn('            scripts/owner_tap_alert.py\n            scripts/owner_review_tap.py\n', text)

    def test_concurrency_is_per_pr(self):
        self.assertIn("group: owner-tap-alert-${{ inputs.pr || github.event.pull_request.number || 'sweep' }}",
                      self.text)

    def test_check_workflows_end_with_an_alert_job_from_the_base(self):
        # hosted-portable.yml took over from linux-t1.yml, whose VPS queue held the alert for an hour or more (#2442).
        for name, needs in (('hosted-portable.yml', '[portable, scope, sessionkit, mac-rest, linux-retry-tally]'),
                            ('shipped-build-compat.yml', 'compat')):
            with self.subTest(name):
                text = (SCRIPTS.parent / '.github' / 'workflows' / name).read_text()
                head, _, job = text.partition('\n  owner-tap-alert:\n')
                self.assertTrue(job, 'no owner-tap-alert job')
                # Read this job only. A job after it (the rearm job, which needs `actions: write`) is not the alert's.
                job = re.split(r'\n  [A-Za-z0-9_-]+:\n', job, maxsplit=1)[0] + '\n'
                self.assertIn('    name: owner-tap-alert\n', job)
                self.assertIn(f'    needs: {needs}\n', job)
                self.assertIn('    if: always() && github.event.pull_request.head.repo.full_name == github.repository\n',
                              job)
                self.assertIn('    runs-on: ubuntu-latest\n', job)
                self.assertIn('      issues: write\n', job)
                self.assertIn('      pull-requests: write\n', job)  # a PR's label and comment need it (#4939)
                self.assertNotIn('pull-requests: read', job)
                self.assertNotIn('actions: write', job)
                self.assertIn('      actions: read\n', job)  # the guard run's recorded base (#2714)
                self.assertIn('ref: ${{ github.event.pull_request.base.sha }}', job)
                self.assertIn('persist-credentials: false', job)
                self.assertIn('python3 scripts/owner_tap_alert.py --pr "$PR"', job)
                # The job that runs PR code keeps the read-only workflow token.
                self.assertIn('\npermissions:\n  contents: read\n\n', head)
                # Above it, only #3529's linux-retry-tally may write issues, and it too runs the base's script.
                blocks = re.split(r'\n  ([\w-]+):\n', head)
                for job_name, block in zip(blocks[1::2], blocks[2::2]):
                    if 'issues: write' in block:
                        self.assertEqual(job_name, 'linux-retry-tally')
                        self.assertIn('ref: ${{ github.event.pull_request.base.sha', block)
                        self.assertIn('persist-credentials: false', block)

    def test_a_base_without_the_script_skips_quietly(self):
        # Before this merges, the base has no script: the job must pass with a note, not fail (PR #2054's first run).
        for name in ('owner-tap-alert.yml', 'hosted-portable.yml', 'shipped-build-compat.yml'):
            with self.subTest(name):
                text = (SCRIPTS.parent / '.github' / 'workflows' / name).read_text()
                step = text[text.index('          if [ ! -f scripts/owner_tap_alert.py ]; then'):]
                script = '\n'.join(line[10:] for line in step.splitlines())
                with tempfile.TemporaryDirectory() as empty:
                    done = subprocess.run(['bash', '-e', '-c', script], cwd=empty, text=True, capture_output=True,
                                          env={'PATH': '/usr/bin:/bin', 'PR': '7'})
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertIn('nothing to check', done.stdout)

if __name__ == '__main__':
    unittest.main()
