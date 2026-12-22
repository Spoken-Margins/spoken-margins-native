"""scripts/owner_build_watch.py (#6703): the hourly dispatch tells the owner when no owner build reached his TestFlight
for a day, with the reason, at most once a day, and once when it clears."""
import datetime as dt
import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import owner_build_watch as watch  # noqa: E402
import sm_status  # noqa: E402

REPO = 'Spoken-Margins/spoken-margins-native'
NOW = dt.datetime(2026, 12, 21, 10, 20, tzinfo=dt.timezone.utc)
TIP, TAGGED = 'a' * 40, 'b' * 40


def stamp(hours_ago):
    return (NOW - dt.timedelta(hours=hours_ago)).strftime('%Y-%m-%dT%H:%M:%SZ')


class FakeGitHub:
    """The REST reads owner_build_watch makes, from a small world: one owner tag, main's tip, its statuses, the last
    testflight-owner run and its jobs, open issues and their comments."""

    def __init__(self, tag_hours=72.0, files=('App/SpokenMarginsApp/Sources/SpokenMarginsApp/X.swift',),
                 statuses=(('main-t3', 'failure'),), conclusion='success', jobs=None, issues=(), comments=(),
                 broken=False, no_tag=False, runs=None, tag_date=None):
        self.runs, self.tag_date = runs, tag_date
        self.repo, self.broken = REPO, broken
        self.tag_hours, self.files, self.no_tag = tag_hours, list(files), no_tag
        self.statuses = [{'context': c, 'state': s, 'created_at': stamp(1)} for c, s in statuses]
        self.conclusion = conclusion
        self.jobs = jobs if jobs is not None else [{'name': 'plan', 'conclusion': 'success', 'steps': []},
                                                   {'name': 'Archive, sign and upload', 'conclusion': 'skipped'}]
        self.issues, self.comments = list(issues), list(comments)
        self.posts, self.patches = [], []

    def get(self, path):
        if self.broken:
            raise sm_status.GitHubError(f'GET {path}: HTTP 502')
        if '/git/matching-refs/tags/owner-testflight' in path:
            return [] if self.no_tag else [
                {'ref': 'refs/tags/owner-testflight/0.1-build-38.9', 'object': {'type': 'tag', 'sha': 'old'}},
                {'ref': 'refs/tags/owner-testflight/0.1-build-38.11', 'object': {'type': 'tag', 'sha': 'new'}}]
        if path.endswith('/git/tags/new'):
            return {'tagger': {'date': self.tag_date or stamp(self.tag_hours)}, 'object': {'sha': TAGGED}}
        if path.endswith('/git/tags/old'):
            return {'tagger': {'date': stamp(self.tag_hours + 12)}, 'object': {'sha': 'c' * 40}}
        if path.endswith('/commits/main'):
            return {'sha': TIP}
        if path.endswith(f'/commits/{TIP}/statuses?per_page=100'):
            return self.statuses
        if f'/compare/{TAGGED}...{TIP}' in path:
            return {'files': [{'filename': f} for f in self.files]}
        if '/actions/workflows/testflight-owner.yml/runs' in path:
            return {'workflow_runs': self.runs or [{'id': 7, 'created_at': stamp(0.2), 'conclusion': self.conclusion,
                                                    'html_url': 'https://example.invalid/run/7'}]}
        if path.endswith('/actions/runs/7/jobs?per_page=50'):
            return {'jobs': self.jobs}
        raise AssertionError(f'unexpected GET {path}')

    def pages(self, path, limit=30, partial=False):
        if self.broken:
            raise sm_status.GitHubError(f'GET {path}: HTTP 502')
        if path.startswith('issues?'):
            return self.issues
        if path.endswith('/comments'):
            return self.comments
        raise AssertionError(f'unexpected pages {path}')

    def post(self, path, body):
        self.posts.append((path, body))
        return {'html_url': 'https://example.invalid/issues/99'}

    def patch(self, path, body):
        self.patches.append((path, body))
        return {}


def alarm_issue(hours_ago=30):
    return {'number': 99, 'title': watch.TITLE, 'body': f'x\n{watch.MARKER}', 'created_at': stamp(hours_ago),
            'html_url': 'https://example.invalid/issues/99'}


def run(api, apply=True):
    out = io.StringIO()
    code = watch.main(['--apply'] if apply else [], api=api, now=NOW, out=out, trunk='main')
    return code, out.getvalue()


def told(text):
    return [line for line in text.splitlines() if line.startswith(watch.TELL_PREFIX)]


class Watch(unittest.TestCase):
    def test_stale_tag_tells_the_owner_why_and_opens_one_issue(self):
        api = FakeGitHub(tag_hours=72, issues=[{'number': 5, 'title': 'Main T3 failed on 1234567',
                                                'html_url': 'https://example.invalid/issues/5'}])
        code, text = run(api)
        self.assertEqual(code, 0)
        line, = told(text)
        self.assertIn('38.11, landed 3 days ago', line)           # highest build, not the last ref by name
        self.assertIn('failing on the newest code (main-t3 on aaaaaaa)', line)
        self.assertIn('Main T3 failed on 1234567', line)
        self.assertIn('uploaded nothing', line)
        self.assertEqual([p for p, _ in api.posts], ['issues'])
        self.assertEqual(api.posts[0][1]['title'], watch.TITLE)

    def test_fresh_tag_stays_silent(self):
        api = FakeGitHub(tag_hours=5)
        code, text = run(api)
        self.assertEqual((code, told(text), api.posts), (0, [], []))
        self.assertIn('on time', text)

    def test_unreadable_github_says_unknown_and_tells_nobody(self):
        api = FakeGitHub(broken=True)
        code, text = run(api)
        self.assertEqual(code, 1)
        self.assertIn('unknown', text)
        self.assertEqual((told(text), api.posts, api.patches), ([], [], []))

    def test_failed_run_after_a_fresh_tag_tells(self):
        """12-21: Build 39.1 was tagged, then the run's wait job failed (Apple refused it, #6701)."""
        jobs = [{'name': 'tag', 'conclusion': 'success', 'steps': []},
                {'name': 'wait', 'conclusion': 'failure',
                 'steps': [{'name': 'Set up', 'conclusion': 'success'},
                           {'name': 'Processed, and in the group of one only', 'conclusion': 'failure'}]}]
        api = FakeGitHub(tag_hours=0.1, conclusion='failure', jobs=jobs)
        _, text = run(api)
        line, = told(text)
        self.assertIn('newest build run failed', line)
        self.assertIn('"wait: Processed, and in the group of one only"', line)

    def test_no_app_change_since_the_tag_means_no_build_is_due(self):
        api = FakeGitHub(tag_hours=72, files=['scripts/x.py', 'App/SpokenMarginsAppTests/T.swift'])
        _, text = run(api)
        self.assertEqual((told(text), api.posts), ([], []))

    def test_tells_at_most_once_a_day_while_it_lasts(self):
        recent = FakeGitHub(tag_hours=72, issues=[alarm_issue(30)],
                            comments=[{'body': f'b\n{watch.TOLD}', 'created_at': stamp(3)}])
        _, text = run(recent)
        self.assertEqual((told(text), recent.posts), ([], []))
        self.assertIn('still stale', text)
        day_later = FakeGitHub(tag_hours=72, issues=[alarm_issue(30)],
                               comments=[{'body': f'b\n{watch.TOLD}', 'created_at': stamp(25)},
                                         {'body': 'someone else', 'created_at': stamp(1)}])
        _, text = run(day_later)
        self.assertEqual(len(told(text)), 1)
        self.assertEqual([p for p, _ in day_later.posts], ['issues/99/comments'])
        self.assertIn(watch.TOLD, day_later.posts[0][1]['body'])

    def test_clears_once_and_says_so(self):
        api = FakeGitHub(tag_hours=2, statuses=[('main-t3', 'success'), ('release-launch', 'success')],
                         issues=[alarm_issue(40)])
        _, text = run(api)
        line, = told(text)
        self.assertIn('reaching your TestFlight again', line)
        self.assertEqual(api.patches, [('issues/99', {'state': 'closed'})])

    def test_dry_run_changes_nothing(self):
        api = FakeGitHub(tag_hours=72)
        _, text = run(api, apply=False)
        self.assertEqual(len(told(text)), 1)
        self.assertEqual((api.posts, api.patches), ([], []))

    def test_no_owner_tag_at_all_is_stale(self):
        _, text = run(FakeGitHub(no_tag=True))
        self.assertIn('No owner build has reached your TestFlight yet', told(text)[0])


    def test_tag_date_with_an_offset_is_read(self):
        """GitHub's git data API gives tag dates with an offset, not only `Z`."""
        when = (NOW - dt.timedelta(hours=72)).astimezone(dt.timezone(dt.timedelta(hours=-7)))
        _, text = run(FakeGitHub(tag_date=when.isoformat()))
        self.assertIn('landed 3 days ago', told(text)[0])

    def test_unparseable_time_is_unknown_not_a_crash(self):
        code, text = run(FakeGitHub(tag_date='yesterday'))
        self.assertEqual((code, told(text)), (1, []))
        self.assertIn('unknown', text)

    def test_a_cancelled_run_does_not_hide_the_failure_before_it(self):
        runs = [{'id': 8, 'created_at': stamp(0.1), 'conclusion': 'cancelled', 'html_url': 'u8'},
                {'id': 7, 'created_at': stamp(0.2), 'conclusion': 'failure', 'html_url': 'u7'}]
        api = FakeGitHub(tag_hours=1, runs=runs, issues=[alarm_issue(40)])
        _, text = run(api)
        self.assertEqual(api.patches, [])                     # not closed as "builds flow again"
        self.assertIn('newest build run failed', told(text)[0])
        self.assertIn('less than an hour ago, failed', told(text)[0])

    def test_the_issue_carries_a_queue_state(self):
        api = FakeGitHub()
        run(api)
        self.assertIn('tracker', api.posts[0][1]['labels'])


if __name__ == '__main__':
    unittest.main()
