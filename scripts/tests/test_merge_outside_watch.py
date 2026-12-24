"""scripts/merge_outside_watch.py (#6509): the hourly dispatch notices a stopped merge sweep, starts it, and tells the
owner once per stall."""
import datetime as dt
import io
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import merge_outside_watch as watch  # noqa: E402

NOW = dt.datetime(2026, 12, 19, 6, 20, tzinfo=dt.timezone.utc)
BRIDGE, STALL = watch.BRIDGE, 'merge-stall.yml'


def run(minutes_ago, event='workflow_dispatch', status='completed', conclusion='success'):
    at = NOW - dt.timedelta(minutes=minutes_ago)
    return {'created_at': at.strftime('%Y-%m-%dT%H:%M:%SZ'), 'event': event, 'status': status,
            'conclusion': conclusion if status == 'completed' else None}


def healthy_runs():
    """The backstop working: a bridge sweep every 15 minutes, and merge-stall started by PRs' checks."""
    return {BRIDGE: [run(3), run(18), run(33), run(48)], STALL: [run(5, 'workflow_run')]}


def stopped_runs():
    """The backstop down: the bridge's last counted run was this watch's own, an hour ago; PR events keep making
    `pull_request_target` runs, which don't count."""
    return {BRIDGE: [run(1, 'pull_request_target', conclusion='skipped'), run(2, 'pull_request_target'), run(60)],
            STALL: [run(61)]}


class Decide(unittest.TestCase):
    def test_on_time_does_nothing(self):
        plan = watch.decide(NOW, healthy_runs(), armed=5, alarm_open=False)
        self.assertEqual((plan.fire, plan.open_alarm, plan.close_alarm), ([], False, False))

    def test_stopped_sweep_is_started_and_told_once(self):
        plan = watch.decide(NOW, stopped_runs(), armed=3, alarm_open=False)
        self.assertEqual(plan.fire, [BRIDGE, STALL])
        self.assertTrue(plan.open_alarm)
        self.assertEqual(plan.gaps[BRIDGE], 60)
        again = watch.decide(NOW, stopped_runs(), armed=3, alarm_open=True)
        self.assertEqual(again.fire, [BRIDGE, STALL])   # still starts it every hour
        self.assertFalse(again.open_alarm)              # but says nothing new
        self.assertFalse(again.close_alarm)             # its own hourly run is not the backstop coming back

    def test_no_armed_pr_starts_it_but_tells_nobody(self):
        plan = watch.decide(NOW, stopped_runs(), armed=0, alarm_open=False)
        self.assertEqual(plan.fire, [BRIDGE, STALL])
        self.assertFalse(plan.open_alarm)

    def test_pull_request_target_runs_do_not_count(self):
        runs = {BRIDGE: [run(m, 'pull_request_target') for m in range(0, 90, 5)], STALL: [run(2, 'workflow_run')]}
        plan = watch.decide(NOW, runs, armed=1, alarm_open=False)
        self.assertEqual(plan.fire, [BRIDGE])
        self.assertIsNone(plan.gaps[BRIDGE])
        self.assertTrue(plan.open_alarm)

    def test_gap_boundary(self):
        just_under = {BRIDGE: [run(29)], STALL: [run(1, 'workflow_run')]}
        self.assertEqual(watch.decide(NOW, just_under, 1, False).fire, [])
        at_gap = {BRIDGE: [run(30)], STALL: [run(1, 'workflow_run')]}
        self.assertEqual(watch.decide(NOW, at_gap, 1, False).fire, [BRIDGE])

    def test_running_sweep_is_not_dispatched_over(self):
        runs = {BRIDGE: [run(40, status='in_progress')], STALL: [run(1, 'workflow_run')]}
        plan = watch.decide(NOW, runs, armed=2, alarm_open=False)
        self.assertEqual(plan.fire, [])
        self.assertFalse(plan.open_alarm)

    def test_sweep_stuck_running_for_hours_alarms_without_firing(self):
        runs = {BRIDGE: [run(150, status='queued')], STALL: [run(1, 'workflow_run')]}
        plan = watch.decide(NOW, runs, armed=2, alarm_open=False)
        self.assertEqual(plan.fire, [])
        self.assertTrue(plan.open_alarm)

    def test_closes_only_when_the_backstop_is_back(self):
        self.assertTrue(watch.decide(NOW, healthy_runs(), armed=2, alarm_open=True).close_alarm)
        one_recent = {BRIDGE: [run(10), run(70)], STALL: [run(1, 'workflow_run')]}
        self.assertFalse(watch.decide(NOW, one_recent, armed=2, alarm_open=True).close_alarm)
        own_and_by_hand = {BRIDGE: [run(5), run(50), run(65)], STALL: [run(1, 'workflow_run')]}
        self.assertFalse(watch.decide(NOW, own_and_by_hand, armed=2, alarm_open=True).close_alarm)


class FakeGitHub:
    def __init__(self, runs, pulls, issues=()):
        self.runs, self.pulls, self.issues, self.writes = runs, pulls, list(issues), []

    def get(self, path):
        if path == '/user':
            return {'login': 'someone'}
        workflow = path.split('/workflows/')[1].split('/')[0]
        runs = self.runs.get(workflow, [])
        if 'event=' in path:
            event = path.split('event=')[1].split('&')[0]
            runs = [r for r in runs if r['event'] == event]
        return {'workflow_runs': runs}

    def pages(self, path, limit=30, partial=False):
        return self.pulls if path.startswith('pulls') else self.issues

    def post(self, path, body):
        self.writes.append(('POST', path, body))
        return {'html_url': 'https://github.com/x/y/issues/9', 'number': 9}

    def patch(self, path, body):
        self.writes.append(('PATCH', path, body))
        return {}


ARMED = [{'number': 1, 'draft': False, 'labels': [{'name': 'automerge'}]},
         {'number': 2, 'draft': True, 'labels': [{'name': 'automerge'}]},
         {'number': 3, 'draft': False, 'labels': []}]
ALARM = {'number': 9, 'title': watch.TITLE, 'body': f'old\n{watch.MARKER}'}


def main(api, *args):
    out = io.StringIO()
    with mock.patch.dict('os.environ', {'SM_TRUNK': 'main'}):
        code = watch.main(list(args), api=api, now=NOW, out=out)
    return code, out.getvalue()


class Main(unittest.TestCase):
    def test_dry_run_writes_nothing(self):
        api = FakeGitHub(stopped_runs(), ARMED)
        code, text = main(api)
        self.assertEqual(code, 0)
        self.assertEqual(api.writes, [])
        self.assertIn(f'would dispatch {BRIDGE}', text)
        self.assertIn(watch.TELL_PREFIX, text)
        self.assertIn('with 1 PR armed', text)   # the draft and the unarmed PR don't count

    def test_apply_dispatches_and_opens_one_issue(self):
        api = FakeGitHub(stopped_runs(), ARMED)
        _, text = main(api, '--apply')
        self.assertEqual([w[1] for w in api.writes],
                         [f'actions/workflows/{BRIDGE}/dispatches', f'actions/workflows/{STALL}/dispatches', 'issues'])
        self.assertEqual(api.writes[0][2], {'ref': 'main'})
        self.assertIn(watch.MARKER, api.writes[2][2]['body'])
        self.assertEqual(text.count(watch.TELL_PREFIX), 1)

    def test_open_issue_means_no_new_tell(self):
        api = FakeGitHub(stopped_runs(), ARMED, [ALARM])
        _, text = main(api, '--apply')
        self.assertNotIn(watch.TELL_PREFIX, text)
        self.assertNotIn('issues', [w[1] for w in api.writes])
        self.assertIn('#9 already says so', text)

    def test_issue_from_elsewhere_is_not_the_alarm(self):
        lookalike = {'number': 4, 'title': watch.TITLE, 'body': f'quoted {watch.MARKER}', 'pull_request': {}}
        quoted = {'number': 5, 'title': 'Something else', 'body': f'quoted {watch.MARKER}'}
        api = FakeGitHub(stopped_runs(), ARMED, [lookalike, quoted])
        _, text = main(api)
        self.assertIn(watch.TELL_PREFIX, text)

    def test_apply_closes_when_the_backstop_is_back(self):
        api = FakeGitHub(healthy_runs(), ARMED, [ALARM])
        _, text = main(api, '--apply')
        self.assertEqual([w[:2] for w in api.writes], [('POST', 'issues/9/comments'), ('PATCH', 'issues/9')])
        self.assertEqual(api.writes[1][2], {'state': 'closed'})
        self.assertNotIn(watch.TELL_PREFIX, text)

    def test_refused_dispatch_still_opens_the_alarm(self):
        import sm_status
        api = FakeGitHub(stopped_runs(), ARMED)
        real_post = api.post

        def post(path, body):
            if path.endswith('/dispatches'):
                raise sm_status.GitHubError('POST dispatches: HTTP 403')
            return real_post(path, body)
        api.post = post
        code, text = main(api, '--apply')
        self.assertEqual(code, 1)
        self.assertIn('could not dispatch', text)
        self.assertEqual([w[1] for w in api.writes], ['issues'])
        self.assertIn(watch.TELL_PREFIX, text)

    def test_on_time_says_so(self):
        _, text = main(FakeGitHub(healthy_runs(), ARMED))
        self.assertIn('merge sweep on time (1 armed)', text)


if __name__ == '__main__':
    unittest.main()
