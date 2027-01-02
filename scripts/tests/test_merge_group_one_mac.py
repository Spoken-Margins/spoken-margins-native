"""A merge group uses one hosted Mac, not two (#6486).

Before: each merge group ran `hosted app: build (no tests)` and `hosted fast: Mac rest` as two jobs on `xcode-27`.
Three groups at once asked for six Macs where the plan gives five, and 44 `Mac rest` jobs in 23.5 days were cancelled
because no Mac came (a cancelled required check fails the group; 7 groups were otherwise green). Now the `mac-group`
job does the app build and then `--plan mac-build` on one Mac, and the two required check names stay jobs of their
own: in a merge group each is a Linux job that needs `mac-group` and reports its own part (scripts/merge_group_mac.py).
On a PR push and a dispatch nothing changes.

These tests evaluate the real hosted-portable.yml with ci_model's expression evaluator, so they read the file GitHub
reads, not a copy of it.
"""
import io
import itertools
import os
import re
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(ROOT / 'scripts' / 'tests'))

import ci_model as M  # noqa: E402
import merge_group_mac as MG  # noqa: E402
import merge_queue_dequeued as mq  # noqa: E402

WORKFLOW = yaml.safe_load((ROOT / '.github/workflows/hosted-portable.yml').read_text())
JOBS = WORKFLOW['jobs']
APP_CHECK = 'hosted app: build (no tests)'
MAC_REST_CHECK = 'hosted fast: Mac rest'
MAC_JOB = 'mac-group'
AGAIN_JOB = 'mac-group-again'
READ_STEP = 'Read the merge-group Mac job'


def job_named(check):
    found = [job_id for job_id, job in JOBS.items() if job.get('name') == check]
    if len(found) != 1:
        raise AssertionError(f'{check!r} is the name of {len(found)} jobs: {found}')
    return found[0]


def needs(job_id):
    value = JOBS[job_id].get('needs') or []
    return [value] if isinstance(value, str) else list(value)


class _Cancelled(M.Expr):
    """GitHub's expressions in a run that was cancelled: cancelled() is true and success() false."""

    def call(self, name, args):
        if name.lower() == 'cancelled':
            return True
        if name.lower() == 'success':
            return False
        return super().call(name, args)


def condition(text, ctx, needs_results, cancelled=False):
    if not cancelled:
        return M.condition(text, ctx, needs_results)
    status = {'success': False, 'failure': any(r == 'failure' for r in needs_results)}
    if text is None or not re.search(r'\b(always|success|failure|cancelled)\(', text):
        return False   # an implicit success(): never in a cancelled run
    return M.truthy(_Cancelled(text, ctx, status).evaluate())


def runner(job_id, ctx):
    return M.render(str(JOBS[job_id].get('runs-on', '')), ctx).strip()


def is_mac(label):
    return not label.startswith('ubuntu')


def graph(event, scope='success', mac='true', app='true', guards='success', cancelled=False, first=None,
          again='success', dropped=True):
    """{job id: (ran or skipped, runner label)} for one run of hosted-portable.yml, every job that runs passing
    unless the arguments say otherwise. `scope` and `guards` are those jobs' results when they run. `cancelled`: the run
    is cancelled after `scope`, `guards` and `portable` ended (stop-macs-on-red, or a person), before the Mac job starts.
    `first`: the first Mac job's result when it did not pass; `dropped`: whether no_runner.py says GitHub gave it no Mac;
    `again`: the second ask's result (#7074)."""
    payload = {}
    if event == 'pull_request':
        payload = {'pull_request': {'head': {'repo': {'full_name': M.REPO}, 'sha': 'h'}, 'base': {'sha': 'b'},
                                    'number': 1}}
    if event == 'merge_group':
        payload = {'merge_group': {'head_sha': 'h', 'base_ref': 'refs/heads/main'}}
    results = {}
    pending = list(JOBS)
    while pending:
        for job_id in list(pending):
            if any(n not in results for n in needs(job_id)):
                continue
            pending.remove(job_id)
            ctx = {'github': {'event_name': event, 'event': payload, 'repository': M.REPO, 'ref': 'refs/heads/x'},
                   'vars': M.SNAPSHOT['variables'], 'inputs': {'base': ''},
                   'needs': {n: {'result': results[n][0], 'outputs': results[n][2]} for n in needs(job_id)}}
            late = cancelled and job_id not in ('scope', 'guards', 'portable')   # cancelled after these ran
            go = condition(JOBS[job_id].get('if'), ctx, [results[n][0] for n in needs(job_id)], late)
            outputs = {}
            result = 'skipped'
            if go:
                result = 'success'
                if job_id == 'scope':
                    result = scope
                    outputs = {'mac': mac, 'app': app, 'docs_only': 'false'} if scope == 'success' else {}
                elif job_id == 'guards':
                    result = guards
                elif job_id == MAC_JOB and first:
                    result = first
                elif job_id == 'mac-unplaced':
                    outputs = {'again': 'true' if dropped else 'false'}
                elif job_id == AGAIN_JOB:
                    result = again
            results[job_id] = (result, runner(job_id, ctx) if go else '', outputs)
    return {job_id: (result, label) for job_id, (result, label, _) in results.items()}


def ran(result):
    return result not in ('skipped',)


class OneMacPerMergeGroupTests(unittest.TestCase):
    def test_a_merge_group_starts_at_most_one_mac_job(self):
        # Done-when 1: whatever scope says, and whatever `guards` ends with.
        for scope, mac, app, guards in itertools.product(('success', 'failure'), ('true', 'false', ''),
                                                         ('true', 'false', ''), ('success', 'failure', 'skipped')):
            with self.subTest(scope=scope, mac=mac, app=app, guards=guards):
                macs = [job for job, (result, label) in graph('merge_group', scope, mac, app, guards).items()
                        if ran(result) and is_mac(label)]
                self.assertLessEqual(len(macs), 1, macs)

    def test_both_required_names_are_jobs_that_run_in_a_merge_group(self):
        for check in (APP_CHECK, MAC_REST_CHECK):
            with self.subTest(check=check):
                result, _ = graph('merge_group')[job_named(check)]
                self.assertTrue(ran(result))

    def test_each_name_is_skipped_exactly_when_it_was_before(self):
        # Done-when 2: a skipped required check passes, so each name must be skipped by scope in the same cases as
        # before #6486. The app build: only when scope ran and said app=false, or scope did not pass. Mac rest: only
        # when scope said mac=false (a failed scope job runs it, as before).
        for scope, mac, app in itertools.product(('success', 'failure'), ('true', 'false', ''), ('true', 'false', '')):
            with self.subTest(scope=scope, mac=mac, app=app):
                jobs = graph('merge_group', scope, mac, app)
                app_runs = scope == 'success' and app != 'false'
                mac_runs = not (scope == 'success' and mac == 'false')
                self.assertEqual(ran(jobs[job_named(APP_CHECK)][0]), app_runs)
                self.assertEqual(ran(jobs[job_named(MAC_REST_CHECK)][0]), mac_runs)
                self.assertEqual(ran(jobs[MAC_JOB][0]), app_runs or mac_runs, 'the Mac job runs when a part is in scope')

    def test_in_a_merge_group_the_two_names_run_on_linux_and_need_the_mac_job(self):
        jobs = graph('merge_group')
        self.assertTrue(is_mac(jobs[MAC_JOB][1]), jobs[MAC_JOB])
        for check in (APP_CHECK, MAC_REST_CHECK):
            job_id = job_named(check)
            with self.subTest(check=check):
                self.assertIn(MAC_JOB, needs(job_id))
                self.assertEqual(jobs[job_id][1], 'ubuntu-latest')

    def test_a_cancelled_run_cannot_leave_a_name_skipped(self):
        # A skipped required check passes: a run cancelled after `portable` passed must not let the group merge with
        # neither Mac part run. So in a merge group the two names run whenever their part is in scope (`always()`),
        # and read the Mac job, which then did not finish, as red. hosted-web's gate does the same (#6080).
        jobs = graph('merge_group', cancelled=True)
        self.assertFalse(ran(jobs[MAC_JOB][0]), 'the Mac job itself stops with the run')
        for check in (APP_CHECK, MAC_REST_CHECK):
            with self.subTest(check=check):
                self.assertTrue(ran(jobs[job_named(check)][0]))

    def test_each_name_reads_its_own_part_from_the_mac_job(self):
        outputs = {key: str(value) for key, value in JOBS[MAC_JOB]['outputs'].items()}
        steps = {step.get('id'): step for step in JOBS[MAC_JOB]['steps'] if step.get('id')}
        app_step = steps[re.fullmatch(r"\$\{\{ steps\.([\w-]+)\.outcome \}\}", outputs['app']).group(1)]
        guards_step = steps[re.fullmatch(r"\$\{\{ steps\.([\w-]+)\.outcome \}\}", outputs['guards']).group(1)]
        self.assertIn('build-for-testing', app_step['run'])
        self.assertIn('--plan mac-build', guards_step['run'])
        for check, part in ((APP_CHECK, 'app'), (MAC_REST_CHECK, 'guards')):
            job = JOBS[job_named(check)]
            with self.subTest(check=check):
                read = [step for step in job['steps'] if step.get('name') == READ_STEP]
                self.assertEqual(len(read), 1)
                step = read[0]
                self.assertEqual(' '.join(str(step['if']).split()), "github.event_name == 'merge_group'")
                env = {key: str(value) for key, value in step['env'].items()}
                self.assertEqual(env['PART'], part)
                self.assertEqual(env['MAC_JOB'], "${{ needs.mac-group-again.result != 'skipped' && needs.mac-group-again.result "
                                                 '|| needs.mac-group.result }}')
                self.assertEqual(env['OUTCOME'], '${{ needs.mac-group-again.outputs.%s || needs.mac-group.outputs.%s }}'
                                 % (part, part))
                self.assertIn('scripts/merge_group_mac.py', step['run'])
                # Its only other merge-group step checks the reader out (unnamed: a checkout failure is the runner's).
                # Every other step is the PR or dispatch job's and does not run in a merge group, whatever came before.
                ctx = {'github': {'event_name': 'merge_group'}, 'inputs': {'base': ''}}
                merge_group_steps = []
                for other in job['steps']:
                    text = str(other.get('if', 'success()'))
                    runs = any(M.truthy(M.Expr(text, ctx, {'success': s, 'failure': not s}).evaluate())
                               for s in (True, False))
                    if runs:
                        merge_group_steps.append(other.get('name') or other.get('uses'))
                self.assertEqual(len(merge_group_steps), 2, merge_group_steps)
                self.assertTrue(merge_group_steps[0].startswith('actions/checkout@'), merge_group_steps)
                self.assertEqual(merge_group_steps[1], READ_STEP)


class SecondAskTests(unittest.TestCase):
    """#7074: GitHub drops a hosted Mac job it can't place. The group asks once more before it fails."""

    def test_the_second_ask_runs_only_after_a_drop(self):
        # `abandoned` is what `needs` said of the dropped job in runs 52640834221 and 52643899202 (12-30).
        for first, dropped, asked in (('abandoned', True, True), ('abandoned', False, False), ('cancelled', True, True), ('cancelled', False, False),
                                      ('failure', True, False), (None, True, False)):
            with self.subTest(first=first, dropped=dropped):
                jobs = graph('merge_group', first=first, dropped=dropped)
                self.assertEqual(ran(jobs[AGAIN_JOB][0]), asked)
                self.assertTrue(all(ran(jobs[job_named(check)][0]) for check in (APP_CHECK, MAC_REST_CHECK)))
        self.assertFalse(ran(graph('merge_group', first='abandoned', cancelled=True)[AGAIN_JOB][0]),
                         'a cancelled run asks for nothing')
        self.assertFalse(ran(graph('workflow_dispatch')[AGAIN_JOB][0]))

    def test_it_is_the_same_job_and_the_question_names_the_first(self):
        for key in ('runs-on', 'timeout-minutes', 'env', 'outputs', 'steps'):
            self.assertEqual(JOBS[AGAIN_JOB][key], JOBS[MAC_JOB][key], key)
        ask = JOBS['mac-unplaced']['steps'][-1]
        self.assertEqual(ask['env']['JOB'], MG.MAC_JOB_NAME)
        self.assertEqual(JOBS[MAC_JOB]['name'], MG.MAC_JOB_NAME)

    def test_each_check_passes_only_on_a_part_that_really_passed(self):
        # The checks' own expressions and merge_group_mac.py, over every way the two asks can end.
        parts = {'passed': ('success', {'app': 'success', 'guards': 'success'}),
                 'app failed': ('failure', {'app': 'failure', 'guards': 'success'}),
                 'guards failed': ('failure', {'app': 'success', 'guards': 'failure'}),
                 'dropped': ('abandoned', {}), 'not asked': ('skipped', {})}
        for first, again in [(one, 'not asked') for one in parts if one != 'not asked'] + [('dropped', two) for two in parts]:
            ctx = {'github': {'event_name': 'merge_group'},
                   'needs': {MAC_JOB: dict(zip(('result', 'outputs'), parts[first])),
                             AGAIN_JOB: dict(zip(('result', 'outputs'), parts[again]))}}
            last = first if again == 'not asked' else again
            for check, part in ((APP_CHECK, 'app'), (MAC_REST_CHECK, 'guards')):
                step = next(s for s in JOBS[job_named(check)]['steps'] if s.get('name') == READ_STEP)
                env = {key: M.render(str(value), ctx) for key, value in step['env'].items()}
                with self.subTest(first=first, again=again, part=part):
                    code = MG.main(env, out=io.StringIO())
                    self.assertEqual(code == 0, parts[last][1].get(part) == 'success')


class PullRequestsAndDispatchesTests(unittest.TestCase):
    """Nothing changes for a PR push or a dispatch: the same jobs run on the same runners (read on main at 7aef792)."""

    PULL_REQUEST = {'portable': 'ubuntu-latest', 'scope': 'ubuntu-latest', 'owner-tap-alert': 'ubuntu-latest'}
    DISPATCH = {'portable': 'ubuntu-latest', 'scope': 'ubuntu-latest', 'app-compile': 'xcode-27',
                'mac-rest': 'xcode-27'}

    def ran_on(self, event):
        return {job: label for job, (result, label) in graph(event).items() if ran(result)}

    def test_a_pull_request_runs_the_same_jobs(self):
        self.assertEqual(self.ran_on('pull_request'), self.PULL_REQUEST)

    def test_a_dispatch_runs_the_same_jobs_on_the_same_macs(self):
        self.assertEqual(self.ran_on('workflow_dispatch'), self.DISPATCH)

    def test_the_mac_job_runs_only_in_a_merge_group(self):
        for event in ('pull_request', 'workflow_dispatch', 'push', 'schedule'):
            with self.subTest(event=event):
                self.assertFalse(ran(graph(event)[MAC_JOB][0]))


class MacJobStepsTests(unittest.TestCase):
    """The one Mac job: the app build, then the guard steps, each only when in scope; a failed app build does not hide
    the guards' result (done-when 3)."""

    steps = JOBS.get(MAC_JOB, {}).get('steps', [])

    def by_id(self, step_id):
        return next(step for step in self.steps if step.get('id') == step_id)

    def evaluate(self, step, failed, outcomes, app_part='true', mac_part='true'):
        ctx = {'env': {'APP_PART': app_part, 'MAC_PART': mac_part},
               'steps': {k: {'outcome': v} for k, v in outcomes.items()}, 'github': {'event_name': 'merge_group'}}
        text = step.get('if')
        status = {'success': not failed, 'failure': failed}
        if text is None:
            return status['success']
        if not re.search(r'\b(always|success|failure|cancelled)\(', str(text)):
            return status['success'] and M.truthy(M.Expr(str(text), ctx, status).evaluate())
        return M.truthy(M.Expr(str(text), ctx, status).evaluate())

    def guard_steps(self):
        build = next(i for i, step in enumerate(self.steps) if step.get('id') == 'app-build')
        return [step for step in self.steps[build + 1:] if 'MAC_PART' in str(step.get('if', ''))
                and 'failure()' not in str(step.get('if')) and 'always()' not in str(step.get('if'))]

    def test_the_app_build_comes_first_then_the_guard_steps(self):
        names = [str(step.get('id') or step.get('name') or step.get('uses')) for step in self.steps]
        self.assertLess(names.index('app-build'), names.index('mac-build'))
        self.assertTrue(self.guard_steps())

    def test_the_guard_steps_run_after_a_failed_app_build(self):
        for step in self.guard_steps():
            with self.subTest(step=step.get('name') or step.get('uses')):
                self.assertTrue(self.evaluate(step, failed=True, outcomes={'app-build': 'failure', 'lfs': 'success'}))
                self.assertFalse(self.evaluate(step, failed=True, outcomes={'app-build': 'failure', 'lfs': 'success'},
                                               mac_part='false'))

    def test_a_failed_guard_step_stops_the_guard_steps_after_it(self):
        guards = self.guard_steps()
        first = guards[0]
        for step in guards[1:]:
            with self.subTest(step=step.get('name') or step.get('uses')):
                outcomes = {'app-build': 'success', 'lfs': 'success', first['id']: 'failure'}
                self.assertFalse(self.evaluate(step, failed=True, outcomes=outcomes))

    def test_no_guard_step_runs_when_the_shared_setup_failed(self):
        for step in self.guard_steps():
            with self.subTest(step=step.get('name') or step.get('uses')):
                self.assertFalse(self.evaluate(step, failed=True, outcomes={'lfs': 'failure'}))

    def test_the_app_steps_run_only_with_the_app_part_in_scope(self):
        build = self.by_id('app-build')
        self.assertTrue(self.evaluate(build, failed=False, outcomes={}))
        self.assertFalse(self.evaluate(build, failed=False, outcomes={}, app_part='false'))
        self.assertFalse(self.evaluate(build, failed=True, outcomes={}), 'a failed shared setup stops the build')

    def test_the_scope_parts_are_the_named_jobs_own_conditions(self):
        env = {key: ' '.join(str(value).split()) for key, value in JOBS[MAC_JOB]['env'].items()}
        self.assertEqual(env['APP_PART'],
                         "${{ needs.scope.result == 'success' && needs.scope.outputs.app != 'false' }}")
        self.assertEqual(env['MAC_PART'],
                         "${{ needs.scope.result != 'skipped' && needs.scope.outputs.mac != 'false' }}")
        for check, part in ((APP_CHECK, env['APP_PART']), (MAC_REST_CHECK, env['MAC_PART'])):
            with self.subTest(check=check):
                self.assertIn(part[4:-3].strip(), ' '.join(str(JOBS[job_named(check)]['if']).split()))

    def test_the_parts_build_in_their_own_folders(self):
        env = {key: str(value) for key, value in JOBS[MAC_JOB]['env'].items()}
        for key in ('DERIVED', 'CAS', 'CAS_PACK', 'SPM'):
            with self.subTest(key=key):
                self.assertTrue(env[key].startswith('${{ github.workspace }}/.build/'), env[key])
                self.assertNotIn('Packages/', env[key])
        self.assertIn('-derivedDataPath "$DERIVED"', self.by_id('app-build')['run'])
        self.assertNotIn('DERIVED', self.by_id('mac-build')['run'])
        self.assertEqual(env['DERIVED'], str(JOBS['app-compile']['env']['DERIVED']))

    def test_only_the_job_limit_ends_a_hang(self):
        # A step that hits its own `timeout-minutes` ends `failure`, which the dequeue notifier reads as the PR's
        # (needs-fix); a job that hits its limit ends `cancelled`, which gets the cancel retry, as the two old jobs did
        # at 45 and 75 minutes (review of #6487). So no step has a limit, and the job's is the old Mac rest's 75,
        # which leaves the Mac wait and the Linux readers room under the queue's 120-minute check timeout.
        for step in self.steps:
            with self.subTest(step=step.get('name') or step.get('uses')):
                self.assertNotIn('timeout-minutes', step)
        self.assertEqual(JOBS[MAC_JOB]['timeout-minutes'], JOBS['mac-rest']['timeout-minutes'])
        self.assertLessEqual(JOBS[MAC_JOB]['timeout-minutes'],
                             M.SNAPSHOT['ruleset']['merge_queue']['check_response_timeout_minutes'] - 40)

    def test_each_part_keeps_its_cache_keys(self):
        def keys(job_id):
            return {str((step.get('with') or {}).get('path')): str((step.get('with') or {}).get('key'))
                    for step in JOBS[job_id]['steps'] if str(step.get('uses', '')).startswith('actions/cache')}
        mine = keys(MAC_JOB)
        for job_id in ('app-compile', 'mac-rest'):
            for path, key in keys(job_id).items():
                with self.subTest(job=job_id, path=path):
                    self.assertEqual(mine.get(path), key)

    def test_the_mac_job_saves_no_cache(self):
        # A merge group's ref is new each time and its caches are read by nothing (the queue restores main's), so
        # the job only restores, and the group's code cannot write a cache entry.
        for step in self.steps:
            uses = str(step.get('uses', ''))
            if uses.startswith('actions/cache'):
                with self.subTest(path=(step.get('with') or {}).get('path')):
                    self.assertTrue(uses.startswith('actions/cache/restore@'), uses)

    def test_the_mac_job_has_the_read_only_token_and_no_secrets(self):
        self.assertNotIn('permissions', JOBS[MAC_JOB])
        self.assertNotIn('secrets.', yaml.safe_dump(JOBS[MAC_JOB]))
        for check in (APP_CHECK, MAC_REST_CHECK):
            self.assertNotIn('permissions', JOBS[job_named(check)])

    def test_the_stop_jobs_still_cancel_the_whole_run(self):
        for job_id in ('stop-macs-on-red', 'stop-on-guard-red'):
            with self.subTest(job=job_id):
                self.assertIn('gh run cancel "$RUN"', JOBS[job_id]['steps'][0]['run'])


class VerdictTests(unittest.TestCase):
    def test_a_part_passes_only_when_its_step_passed(self):
        self.assertEqual(MG.verdict('app', 'success', 'success')[0], True)
        self.assertEqual(MG.verdict('guards', 'failure', 'success', 'failure')[0], True)   # the app build failed
        for mac_job, outcome in itertools.product(('success', 'failure', 'cancelled', 'abandoned', 'skipped', ''),
                                                  ('failure', 'cancelled', 'skipped', '')):
            for part in ('app', 'guards'):
                with self.subTest(part=part, mac_job=mac_job, outcome=outcome):
                    self.assertFalse(MG.verdict(part, mac_job, outcome)[0])

    def test_each_red_says_why(self):
        self.assertIn('failed', MG.verdict('guards', 'failure', 'failure')[1])
        self.assertIn('cancelled', MG.verdict('app', 'cancelled', '')[1])
        self.assertIn('no Mac came', MG.verdict('app', 'abandoned', '')[1])
        self.assertIn('never started', MG.verdict('app', 'skipped', '')[1])
        self.assertIn('because the app build failed', MG.verdict('guards', 'failure', 'skipped', 'failure')[1])
        self.assertIn('earlier step', MG.verdict('app', 'failure', 'skipped')[1])
        self.assertIn('disagree', MG.verdict('guards', 'success', 'skipped')[1])
        self.assertFalse(MG.verdict('tests', 'success', 'success')[0])

    def test_main_exits_red_with_an_error_line(self):
        with tempfile.TemporaryDirectory() as folder:
            summary = os.path.join(folder, 'summary.md')
            out = io.StringIO()
            code = MG.main({'PART': 'guards', 'MAC_JOB': 'failure', 'OUTCOME': 'failure', 'APP_OUTCOME': 'success',
                            'GITHUB_STEP_SUMMARY': summary}, out)
            self.assertEqual(code, 1)
            self.assertTrue(out.getvalue().startswith('::error::'))
            self.assertIn('guard steps', Path(summary).read_text())
        out = io.StringIO()
        self.assertEqual(MG.main({'PART': 'app', 'MAC_JOB': 'success', 'OUTCOME': 'success'}, out), 0)
        self.assertNotIn('::error::', out.getvalue())

    def test_the_reader_is_held_for_the_owners_tap(self):
        # It decides two required checks and is read from the group's own commit, so a PR that makes it always pass
        # must need the owner's tap, like the workflow that runs it (review of #6487).
        import owner_tap_paths as tap
        self.assertIn('scripts/merge_group_mac.py', tap.OWNER_TAP_FILES)
        self.assertNotIn('scripts/merge_group_mac.py', tap.NOT_HELD)
        self.assertTrue(tap.is_owner_tap('scripts/merge_group_mac.py'))

    def test_the_mac_job_name_is_the_workflows(self):
        self.assertEqual(JOBS[MAC_JOB]['name'], MG.MAC_JOB_NAME)


class FakeGitHub:
    def __init__(self, gets):
        self.gets, self.posts, self.deletes, self.requeued = gets, [], [], 0
        self.logs = {}

    def get(self, path):
        if path in self.gets:
            return self.gets[path]
        for prefix, value in self.gets.items():
            if path.startswith(prefix) and not prefix.startswith('actions/jobs/'):
                return value
        return {}

    def queue_heads(self):
        return set()

    def post(self, path, body):
        self.posts.append((path, body))

    def delete(self, path):
        self.deletes.append(path)

    def requeue(self, number):
        self.requeued += 1
        return True

    def now(self):
        return mq.datetime.datetime(2026, 12, 18, 5, 0, 0, tzinfo=mq.datetime.timezone.utc)

    def log_tail(self, job_id):
        return self.logs.get(job_id, '')


HEAD = 'a' * 40


def step_list(steps):
    return [{'number': n, 'name': step, 'conclusion': conclusion} for n, (step, conclusion) in enumerate(steps, start=1)]


def notifier_world(mac_steps, mac_conclusion='failure', log='', red=(APP_CHECK, MAC_REST_CHECK)):
    """A merge group whose named checks `red` are red at their read step (the others passed), over a Mac job with
    `mac_steps`. The run's job listing carries each job's id and steps, as the real API's does."""
    reader = [('Set up job', 'success'), ('Run actions/checkout', 'success'), (READ_STEP, 'failure')]
    passed = [('Set up job', 'success'), ('Run actions/checkout', 'success'), (READ_STEP, 'success')]
    jobs = {APP_CHECK: (101, 'failure' if APP_CHECK in red else 'success', reader if APP_CHECK in red else passed),
            MAC_REST_CHECK: (102, 'failure' if MAC_REST_CHECK in red else 'success',
                             reader if MAC_REST_CHECK in red else passed),
            MG.MAC_JOB_NAME: (103, mac_conclusion, mac_steps), 'hosted fast: portable': (104, 'success', [])}
    gets = {'actions/runs?event=merge_group': {'workflow_runs': [
        {'id': 9, 'head_sha': HEAD, 'head_branch': f'{mq.QUEUE_PREFIX}pr-7-x', 'created_at': '2026-12-18T04:00:00Z'}]},
        f'commits/{HEAD}/check-runs': {'check_runs': [
            {'id': job_id, 'name': name, 'conclusion': conclusion, 'completed_at': f'2026-12-18T04:{job_id - 50}:00Z',
             'html_url': f'https://github.com/o/r/actions/runs/9/job/{job_id}',
             'details_url': f'https://github.com/o/r/actions/runs/9/job/{job_id}'}
            for name, (job_id, conclusion, _) in jobs.items()]},
        'actions/runs/9/jobs': {'jobs': [{'id': job_id, 'name': name, 'conclusion': conclusion, 'steps': step_list(steps)}
                                         for name, (job_id, conclusion, steps) in jobs.items()]},
        'issues/7/comments': []}
    for name, (job_id, _, steps) in jobs.items():
        gets[f'actions/jobs/{job_id}'] = {'steps': step_list(steps)}
    github = FakeGitHub(gets)
    github.logs[103] = log
    return github


def event():
    return {'reason': 'CI_FAILURE', 'pull_request': {'number': 7, 'merged': False, 'head': {'sha': 'c' * 40},
                                                     'labels': [{'name': 'automerge'}]}}


class NotifierReadsTheNewShapeTests(unittest.TestCase):
    """merge_queue_dequeued.py: the two named checks are gates over the one Mac job (done-when 4)."""

    APP_BUILD = 'Build the app for the simulator (build-for-testing, no tests)'

    def test_the_read_step_is_a_gate(self):
        self.assertEqual(mq.step_kind(READ_STEP), 'gate')

    def test_a_mac_job_that_never_got_a_mac_is_a_cancel(self):
        # The 44 not-acquired cancels of #6486: before, `Mac rest` ended cancelled and the PR got the cancel retry.
        # Now both names are red over a cancelled Mac job, and each must not count the other as a failure behind it.
        github = notifier_world([], mac_conclusion='cancelled')
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: retry')
        self.assertNotIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)

    def test_two_drops_never_hold_the_pr(self):
        # #7067 at 2026-12-28 01:23Z: both checks red over a Mac job GitHub dropped, with the cancel retry spent.
        github = notifier_world([], mac_conclusion='cancelled')
        for check in github.gets[f'commits/{HEAD}/check-runs']['check_runs']:
            check['status'] = 'completed'
        lost = [{'annotation_level': 'failure',
                 'message': 'The job was not acquired by Runner of type hosted even after multiple attempts'}]
        github.gets['check-runs/103/annotations'] = lost
        github.gets['issues/7/comments'] = [{'body': mq.RETRY_MARKER, 'user': {'login': mq.BOT}}]
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: retry')
        self.assertNotIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)

    def test_a_drop_the_second_ask_made_good_is_not_why_the_group_failed(self):
        # The dropped first ask stays `cancelled` on the commit. Whether the second passed (both checks green) or still
        # runs (neither has reported), a group that then times out on a hung job gets the one cancel retry, not six.
        lost = [{'annotation_level': 'failure',
                 'message': 'The job was not acquired by Runner of type hosted even after multiple attempts'}]
        for second in ('passed', 'running'):
            for reason in ('CI_TIMEOUT', 'BRANCH_PROTECTIONS'):
                with self.subTest(second=second, reason=reason):
                    github = notifier_world([], mac_conclusion='cancelled', red=())
                    checks = github.gets[f'commits/{HEAD}/check-runs']['check_runs']
                    if second == 'running':
                        checks[:] = [check for check in checks if check['name'] not in (APP_CHECK, MAC_REST_CHECK)]
                    for check in checks:
                        check['status'] = 'completed'
                    checks[-1].update(status='in_progress', conclusion=None)   # portable hangs
                    github.gets['check-runs/103/annotations'] = lost
                    github.gets['issues/7/comments'] = [{'body': mq.RETRY_MARKER, 'user': {'login': mq.BOT}}]
                    self.assertEqual(mq.notify(github, {**event(), 'reason': reason}, out=io.StringIO()), 'told')
                    self.assertIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)

    def test_an_app_build_that_failed_a_compile_is_the_prs(self):
        github = notifier_world([('Set up job', 'success'), (self.APP_BUILD, 'failure')],
                                log="error: cannot find 'Foo' in scope\nProcess exit 1; Failed: build")
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told')
        self.assertIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)

    def test_an_app_build_that_failed_on_an_outside_download_is_a_setup_retry(self):
        github = notifier_world([('Set up job', 'success'), (self.APP_BUILD, 'failure')],
                                log="fatal: unable to access 'https://download.onnxruntime.ai/pod.zip': SSL certificate "
                                    'problem: certificate has expired')
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: setup retry')

    def test_a_mac_job_cancelled_at_its_time_limit_is_a_cancel_retry_not_needs_fix(self):
        # A hang: the job reaches `timeout-minutes` and Actions ends it `cancelled`; the step running then is
        # `cancelled` too, not `failure`, and both checks read red over it.
        github = notifier_world([('Set up job', 'success'), (self.APP_BUILD, 'success'),
                                 ('Mac build (merge queue, no tests)', 'cancelled')], mac_conclusion='cancelled')
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: retry')
        self.assertNotIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)
        self.assertFalse(any('own-failure' in body.get('body', '') for _, body in github.posts))

    def test_a_mac_job_that_failed_in_setup_is_a_setup_retry(self):
        github = notifier_world([('Set up job', 'success'), ('Run actions/checkout', 'failure')])
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: setup retry')


# Each part of the Mac job ends one of these ways (audit of 83ca3bd: one part's setup or network failure hid the
# other part's real failure, and the PR got a setup retry instead of `needs-fix`).
#   success: its step passed. pr: its step failed on the PR's code (a compile error, a guard test).
#   setup: a setup step before it failed (the part's step then skipped). network: its own step failed on an outside
#   download (#4795). skipped: scope left it out. cancelled: the job was cancelled (no Mac, its time limit) while it ran.
PART_ENDS = ('success', 'pr', 'setup', 'network', 'skipped', 'cancelled')
APP_BUILD = 'Build the app for the simulator (build-for-testing, no tests)'
GUARD_BUILD = 'Mac build (merge queue, no tests)'
ONNX = "fatal: unable to access 'https://download.onnxruntime.ai/pod.zip': SSL certificate problem: certificate has expired"
LOGS = {('app', 'pr'): "error: cannot find 'Foo' in scope\n** TEST BUILD FAILED **",
        ('app', 'setup'): 'scripts/ci-cas-cache.sh: tar: unexpected end of archive',
        ('guards', 'pr'): 'Process exit 1; Failed: test_round_trip at /w/ShippedReaderRoundTripTests.swift:40',
        ('guards', 'setup'): 'Failed to restore: Cache service responded with 503'}


def part_steps(part, end):
    """The Mac job's steps for one part ending `end` (an empty list when the job never reached it)."""
    step = APP_BUILD if part == 'app' else GUARD_BUILD
    setup = 'Unpack the compilation cache' if part == 'app' else 'Run actions/cache/restore'
    return {'success': [(step, 'success')], 'pr': [(step, 'failure')], 'network': [(step, 'failure')],
            'setup': [(setup, 'failure'), (step, 'skipped')], 'skipped': [(step, 'skipped')],
            'cancelled': [(step, 'cancelled')]}[end]


def step_outcome(end):
    """`steps.<id>.outcome` of the part's own step, as the Mac job hands it to the reader."""
    return {'success': 'success', 'pr': 'failure', 'network': 'failure', 'setup': 'skipped', 'skipped': 'skipped',
            'cancelled': 'cancelled'}[end]


def combinations():
    """Every pair of part ends the Mac job can produce: nothing runs after a cancel, and a job with both parts left
    out by scope never starts."""
    for app, guards in itertools.product(PART_ENDS, PART_ENDS):
        if app == 'cancelled' and guards != 'cancelled':
            continue
        if app == guards == 'skipped':
            continue
        yield app, guards


def expected_checks(app, guards):
    """What each required check reports: green only when its own part's step passed; not run when scope left it out
    (a skipped required check reads as before); red otherwise. Neither reads the other's part."""
    return {part: ('not run' if end == 'skipped' else 'green' if end == 'success' else 'red')
            for part, end in (('app', app), ('guards', guards))}


def expected_notice(app, guards):
    """What the dequeue notifier concludes about the group.
    1. A PR failure in either part is the PR's (`needs-fix`), whatever the other part did, cancels included.
    2. The job's log is read only up to its first error, so a plan step that failed after an earlier failed step
       can't be read: it is the PR's (default-deny), even when it too was a network error.
    3. Otherwise a cancel (no Mac, its time limit) is the cancel retry, and a setup or network failure the setup retry.
    4. Nothing failed and nothing was cancelled: the group passes and nothing is said."""
    if 'pr' in (app, guards):
        return 'needs-fix'
    if app in ('setup', 'network') and guards == 'network':
        return 'needs-fix'
    if 'cancelled' in (app, guards):
        return 'cancel retry'
    if {'setup', 'network'} & {app, guards}:
        return 'setup retry'
    return 'pass'


def the_job(app, guards):
    steps = [('Set up job', 'success'), ('Fetch LFS files', 'success')] + part_steps('app', app)
    if app != 'cancelled':
        steps += part_steps('guards', guards)
    failed = 'failure' in (conclusion for _, conclusion in steps)
    if failed:
        steps += [('Keep the step logs', 'success')]
    if 'cancelled' in (app, guards):
        conclusion = 'cancelled'
    else:
        steps += [('Report time', 'success')]
        conclusion = 'failure' if failed else 'success'
    first = next((part for part, end in (('app', app), ('guards', guards)) if end in ('pr', 'setup', 'network')), None)
    end = {'app': app, 'guards': guards}.get(first)
    log = ONNX if end == 'network' else LOGS.get((first, end), '')
    return steps, conclusion, log


class EveryOutcomePairTests(unittest.TestCase):
    """The two parts' every pair of ends: each check reports its own part, and a PR failure in either part is never
    hidden by a setup, network or cancel in the other (audit of 83ca3bd). Default-deny: only an explicit pass passes."""

    def test_each_check_reports_only_its_own_part(self):
        for app, guards in combinations():
            steps, conclusion, _ = the_job(app, guards)
            want = expected_checks(app, guards)
            for part, end in (('app', app), ('guards', guards)):
                if end == 'skipped':
                    continue   # its job's `if:` leaves it out, as before (OneMacPerMergeGroupTests)
                outcome = '' if part == 'guards' and app == 'cancelled' else step_outcome(end)
                with self.subTest(app=app, guards=guards, part=part):
                    passed, line = MG.verdict(part, conclusion, outcome, step_outcome(app))
                    self.assertEqual('green' if passed else 'red', want[part], line)

    def test_the_notifier_never_lets_one_part_hide_the_others_failure(self):
        for app, guards in combinations():
            steps, conclusion, log = the_job(app, guards)
            want = expected_notice(app, guards)
            red = [name for name, end in ((APP_CHECK, app), (MAC_REST_CHECK, guards)) if end not in ('success', 'skipped')]
            with self.subTest(app=app, guards=guards, want=want):
                if want == 'pass':
                    self.assertEqual((red, conclusion), ([], 'success'))
                    continue
                github = notifier_world(steps, mac_conclusion=conclusion, log=log, red=red)
                told = mq.notify(github, event(), out=io.StringIO())
                labelled = ('issues/7/labels', {'labels': ['needs-fix']}) in github.posts
                got = ('needs-fix' if told == 'told' and labelled else 'setup retry' if told == 'told: setup retry'
                       else 'cancel retry' if told == 'told: retry' else told)
                self.assertEqual(got, want)

    def test_the_audits_two_cases(self):
        # The app build fails in setup, or on download.onnxruntime.ai, and the PR breaks a guard: `needs-fix`.
        for app in ('setup', 'network'):
            with self.subTest(app=app):
                steps, conclusion, log = the_job(app, 'pr')
                github = notifier_world(steps, mac_conclusion=conclusion, log=log)
                self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told')
                self.assertIn(('issues/7/labels', {'labels': ['needs-fix']}), github.posts)

    def test_a_record_step_that_fails_after_a_setup_failure_stays_a_setup_retry(self):
        steps = [('Set up job', 'success'), ('Unpack the compilation cache', 'failure'), (APP_BUILD, 'skipped'),
                 ('Keep the step logs', 'failure'), ('Report time', 'success')]
        github = notifier_world(steps, red=[APP_CHECK])
        self.assertEqual(mq.notify(github, event(), out=io.StringIO()), 'told: setup retry')

    def test_a_cancelled_job_whose_steps_cannot_be_read_is_the_prs(self):
        github = notifier_world([], mac_conclusion='cancelled')
        listing = github.gets['actions/runs/9/jobs']['jobs']
        for job in listing:
            if job['name'] == MG.MAC_JOB_NAME:
                job.pop('steps'), job.pop('id')
        self.assertFalse(mq.only_cancelled_gates(github, mq.failed_checks(github, HEAD)))
        self.assertEqual(mq.failed_outside_pr(github, mq.failed_checks(github, HEAD))[0], False)

    def test_every_step_that_runs_after_a_failure_is_a_record_or_setup_step_or_a_guard_step(self):
        # A later failed step is read only when it is a record or setup step; a new step that runs after a failure must
        # be decided here, so no part can again run behind another's failure unread.
        after = set()
        for path in sorted((ROOT / '.github/workflows').glob('*.yml')):
            workflow = yaml.safe_load(path.read_text())
            if 'merge_group' not in (workflow.get(True) or workflow.get('on') or {}):
                continue
            for job_id, job in workflow['jobs'].items():
                for step in job.get('steps') or []:
                    if re.search(r'always\(\)|!cancelled\(\)|failure\(\)', str(step.get('if', ''))):
                        name = str(step.get('name') or 'Run ' + step['uses'].split('@')[0]).strip()
                        if name not in mq.RECORD_STEPS and mq.step_kind(name + '@0') != 'setup':
                            after.add((path.name, job_id, name))
        self.assertEqual(sorted(after), sorted(('hosted-portable.yml', job, name) for job in (MAC_JOB, AGAIN_JOB) for name in (
            'Run actions/setup-python', 'Python tools', 'Changed files', GUARD_BUILD)))
        for _, _, name in after:
            with self.subTest(name=name):
                self.assertFalse(mq.job_failed_outside_pr(FakeGitHub({}), 103, ['Unpack the compilation cache', name]))


if __name__ == '__main__':
    unittest.main()
