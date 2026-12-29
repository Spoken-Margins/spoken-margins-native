"""The sweep marks PRs GitHub took out of the merge queue before it queues anything (#6453).

GitHub blocks `pull_request_target` in public repositories since 2026-12-02, so the `dequeued` event never reached
merge_queue_dequeued.py again and the label bridge's sweep queued failed PRs straight back: on 2026-12-18 #6375 was
taken out three times and #6371 nineteen times, each time for failed checks, and one PR merged in about ten hours. Now
one workflow run marks first (merge_queue_dequeued.py --sweep, from each PR's `removed_from_merge_queue` timeline
events) and queues second (merge_queue_label_bridge.py --sweep), and the bridge itself refuses a PR whose latest
removal is not marked yet.

These tests run both scripts against one shared fake repository, in the order the workflow runs them.
"""
import io
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))

import merge_queue_dequeued as mq  # noqa: E402
import merge_queue_label_bridge as bridge  # noqa: E402

BOT = 'github-actions[bot]'
HEAD, BASE, GROUP, GROUP2 = 'a' * 40, 'b' * 40, 'c' * 40, 'd' * 40
ARMED_AT = '2026-12-18T09:00:00Z'
REMOVED_AT = '2026-12-18T09:54:36Z'


OLD_HEAD = 'e' * 40


def removal(event_id='RFMQE_1', at=REMOVED_AT, reason='failed_checks', group=GROUP, actor='github-merge-queue',
            kind='Bot', head=HEAD):
    commit = {'oid': group, 'parents': {'nodes': [{'oid': BASE}, {'oid': head}]}} if group else None
    return {'__typename': 'RemovedFromMergeQueueEvent', 'id': event_id, 'createdAt': at, 'reason': reason,
            'actor': {'__typename': kind, 'login': actor}, 'beforeCommit': commit}


def labeled(name, at, kind='LabeledEvent'):
    return {'__typename': kind, 'createdAt': at, 'label': {'name': name}}


class World:
    """One repository both scripts read and write: PR labels, timeline, comments, the queue and the merge-group runs."""

    def __init__(self, labels=('automerge',), timeline=(), comments=(), step='Portable fast plan', log='error: x'):
        self.labels = list(labels)
        self.timeline = list(timeline)
        self.comments = [dict(c) for c in comments]
        self.auto = None
        self.queued = False
        self.merged = []
        self.step = step
        self.log = log

    def pr(self):
        return {'id': 'PR_7', 'number': 7, 'isDraft': False, 'title': 'Fix a thing', 'state': 'OPEN',
                'headRefOid': HEAD, 'baseRefName': 'main',
                'labels': {'nodes': [{'name': name} for name in self.labels]},
                'autoMergeRequest': {'enabledAt': ARMED_AT} if self.auto else None,
                'mergeQueueEntry': {'id': 'MQE_7', 'enqueuedAt': ARMED_AT} if self.queued else None,
                'files': {'nodes': []}, 'reviews': {'nodes': []},
                'timelineItems': {'nodes': list(self.timeline)}}

    def bodies(self, trusted=False):
        return '\n'.join(c['body'] for c in self.comments if not trusted or c['user']['login'] == BOT)


class DequeuedSide:
    """merge_queue_dequeued.GitHub's calls against the World."""

    def __init__(self, world):
        self.w = world

    def open_pulls(self):
        return [self.w.pr()]

    def timeline_page(self, number, before=None):
        if getattr(self.w, 'during_step', None):
            self.w.during_step()
        return {'nodes': list(self.w.timeline), 'pageInfo': {'hasPreviousPage': False}}

    def get(self, path):
        if path.startswith('issues/7/comments'):
            return [{'body': c['body'], 'user': dict(c['user'])} for c in self.w.comments]
        for sha in (GROUP, GROUP2):
            if path.startswith(f'commits/{sha}/check-runs'):
                return {'check_runs': [{'name': 'hosted fast: portable', 'conclusion': 'failure', 'id': 99,
                                        'completed_at': '2026-12-18T09:50:00Z',
                                        'details_url': 'https://github.com/o/r/actions/runs/5/job/99',
                                        'html_url': 'https://example.test/run/5'}]}
        if path.startswith('actions/jobs/99'):
            return {'steps': [{'number': 4, 'name': self.w.step, 'conclusion': 'failure'}]}
        if path.startswith('compare/'):
            return {'status': 'diverged'}
        if path.startswith('actions/runs?event=merge_group'):
            return {'workflow_runs': []}
        if path.startswith('actions/runs?status='):
            return {'workflow_runs': []}
        return {}

    def log_tail(self, job_id):
        return self.w.log

    def queue_heads(self):
        return set()

    def now(self):
        return mq.datetime.datetime(2026, 12, 18, 10, 0, 0, tzinfo=mq.datetime.timezone.utc)

    def post(self, path, body):
        if path == 'issues/7/comments':
            self.w.comments.append({'body': body['body'], 'user': {'login': BOT}})
        elif path == 'issues/7/labels':
            self.w.labels += [name for name in body['labels'] if name not in self.w.labels]

    def delete(self, path):
        name = path.rsplit('/', 1)[-1]
        if name in self.w.labels:
            self.w.labels.remove(name)

    def requeue(self, number):
        self.w.auto = True
        return True

    def stop_merging(self, number, node_id, in_queue):
        self.w.auto, self.w.queued = None, False
        return True


class BridgeSide:
    """merge_queue_label_bridge.GitHub's calls against the World."""

    def __init__(self, world):
        self.w = world

    def pull(self, number):
        return self.w.pr()

    def open_pulls(self):
        return [self.w.pr()]

    def now(self):
        return bridge.datetime.datetime(2026, 12, 18, 10, 0, 0, tzinfo=bridge.datetime.timezone.utc)

    def comments(self, number):
        return self.w.bodies()

    def trusted_comments(self, number):
        return self.w.bodies(trusted=True)

    def audit_comments(self, number):
        return [dict(c, author_association='NONE') for c in self.w.comments]

    def comment(self, number, body):
        self.w.comments.append({'body': body, 'user': {'login': 'spoken-margins-agent[bot]'}})

    def remove_label(self, number, name):
        if name in self.w.labels:
            self.w.labels.remove(name)

    def merge(self, number):
        self.w.merged.append(number)
        self.w.auto = True
        return 0, ''

    def disable_auto(self, number):
        self.w.auto = None
        return 0, ''

    def dequeue(self, node_id):
        self.w.queued = False


def one_sweep(world):
    """The workflow's sweep: mark (merge_queue_dequeued.py --sweep), then queue (merge_queue_label_bridge.py --sweep)."""
    marked_out, queued_out = io.StringIO(), io.StringIO()
    marked = mq.sweep(DequeuedSide(world), out=marked_out)
    queued = bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=queued_out)
    return marked, queued, marked_out.getvalue() + queued_out.getvalue()


class MarkThenQueueTests(unittest.TestCase):
    def test_a_failed_group_gets_needs_fix_loses_automerge_and_is_not_queued_in_the_same_sweep(self):
        # (a) #6371 on 2026-12-18: removed for failed checks at 05:36Z and queued again by the next sweep, 18 times.
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()])
        marked, queued, text = one_sweep(world)
        self.assertEqual((marked, queued), (0, 0), text)
        self.assertIn('needs-fix', world.labels)
        self.assertNotIn('automerge', world.labels)
        self.assertEqual(world.merged, [])
        body = world.bodies(trusted=True)
        self.assertIn(mq.EVENT_MARKER.format(id='RFMQE_1'), body)
        self.assertIn(mq.MARKER.format(head=GROUP), body)   # the group head comes from the event's beforeCommit
        self.assertIn('failed_checks', body)

    def test_the_same_removal_is_handled_once(self):
        # (b) the next sweep finds the bot's marker for that event and posts nothing.
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()])
        one_sweep(world)
        count = len(world.comments)
        labels = list(world.labels)
        marked, queued, _ = one_sweep(world)
        self.assertEqual((marked, queued, len(world.comments), world.labels, world.merged), (0, 0, count, labels, []))

    def test_a_failure_outside_the_prs_code_gets_the_setup_retry(self):
        # (c) every failed job failed in a setup step: keep automerge, no needs-fix, and the sweep waits for the time.
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()], step='Set up job')
        one_sweep(world)
        self.assertEqual(world.labels, ['automerge'])
        body = world.bodies(trusted=True)
        self.assertIn('setup-retry not-before=2026-12-18T10:30:00Z', body)
        self.assertIn(mq.EVENT_MARKER.format(id='RFMQE_1'), body)
        self.assertEqual(world.merged, [])   # held by the not-before time, which the bridge reads

    def test_a_pr_a_person_took_out_is_left_out(self):
        # (d) a manual removal means stop: no needs-fix, automerge comes off, nothing queues it again.
        world = World(timeline=[labeled('automerge', ARMED_AT),
                                removal(reason='manual', actor='uncomposed', kind='User', group=None)])
        one_sweep(world)
        self.assertNotIn('needs-fix', world.labels)
        self.assertNotIn('automerge', world.labels)
        self.assertEqual(world.merged, [])
        # And a PR whose label a person took off is not queued, and gets no needs-fix.
        world = World(labels=(), timeline=[labeled('automerge', ARMED_AT),
                                           labeled('automerge', '2026-12-18T09:30:00Z', 'UnlabeledEvent')])
        one_sweep(world)
        self.assertEqual((world.labels, world.merged), ([], []))

    def test_an_armed_pr_never_removed_is_queued_as_before(self):
        # (f)
        world = World(timeline=[labeled('automerge', ARMED_AT)])
        marked, queued, _ = one_sweep(world)
        self.assertEqual((marked, queued, world.merged, world.comments), (0, 0, [7], []))

    def test_a_removal_before_the_last_arming_is_not_held_against_the_pr(self):
        # Adding `automerge` again after a removal is "fixed, go", as with a re-arm today.
        world = World(labels=('automerge', 'needs-fix'),
                      timeline=[removal(at='2026-12-18T08:00:00Z'), labeled('needs-fix', '2026-12-18T08:01:00Z'),
                                labeled('automerge', '2026-12-18T08:01:00Z', 'UnlabeledEvent'),
                                labeled('automerge', '2026-12-18T09:40:00Z')])
        one_sweep(world)
        self.assertEqual(world.comments, [])
        self.assertNotIn('needs-fix', world.labels)
        self.assertEqual(world.merged, [7])


class StrangerMarkerTests(unittest.TestCase):
    """(e) Anyone can comment on a public PR. A marker written by anyone but the workflow's bot holds or releases
    nothing."""

    def test_a_pasted_event_marker_does_not_stop_the_mark_or_release_the_pr(self):
        pasted = {'body': mq.EVENT_MARKER.format(id='RFMQE_1') + '\n' + mq.MARKER.format(head=GROUP),
                  'user': {'login': 'stranger'}}
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()], comments=[pasted])
        one_sweep(world)
        self.assertIn('needs-fix', world.labels)
        self.assertNotIn('automerge', world.labels)
        self.assertEqual(world.merged, [])

    def test_the_bridge_alone_never_queues_a_pr_whose_removal_only_a_stranger_marked(self):
        # The mark step failed (or has not run): the bridge's own check holds the PR.
        pasted = {'body': mq.EVENT_MARKER.format(id='RFMQE_1'), 'user': {'login': 'stranger'}}
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()], comments=[pasted])
        out = io.StringIO()
        code = bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=out)
        self.assertEqual((code, world.merged), (0, []))
        self.assertIn('not marked yet', out.getvalue())

    def test_a_pasted_retry_marker_does_not_spend_the_prs_one_retry(self):
        # A cancelled group is retried once; a stranger's RETRY_MARKER must not turn the first into a held failure.
        pasted = {'body': mq.RETRY_MARKER, 'user': {'login': 'stranger'}}
        world = World(timeline=[labeled('automerge', ARMED_AT), removal(reason='timed_out', group=None)],
                      comments=[pasted])
        mq.sweep(DequeuedSide(world), out=io.StringIO())
        self.assertNotIn('needs-fix', world.labels)
        self.assertIn('automerge', world.labels)


class SweepReadTests(unittest.TestCase):
    def test_removals_the_old_notifier_handled_are_not_told_again(self):
        # The `dequeued` workflow last ran at 2026-12-02T22:42:58Z; removals before that were told then.
        world = World(timeline=[labeled('automerge', '2026-11-30T09:00:00Z'), removal(at='2026-12-01T10:00:00Z')])
        mq.sweep(DequeuedSide(world), out=io.StringIO())
        self.assertEqual(world.comments, [])

    def test_only_the_latest_removal_of_a_pr_is_handled(self):
        world = World(timeline=[labeled('automerge', ARMED_AT), removal('RFMQE_1', '2026-12-18T09:10:00Z', group=GROUP2),
                                removal('RFMQE_2')])
        mq.sweep(DequeuedSide(world), out=io.StringIO())
        self.assertEqual(len(world.comments), 1)
        self.assertIn(mq.EVENT_MARKER.format(id='RFMQE_2'), world.bodies())

    def test_an_unreadable_pr_list_is_red_and_marks_nothing(self):
        class Broken(DequeuedSide):
            def open_pulls(self):
                raise mq.ReadFailed('graphql 502')
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()])
        out = io.StringIO()
        self.assertEqual(mq.sweep(Broken(world), out=out), 1)
        self.assertIn('::warning::', out.getvalue())

    def test_a_failed_post_turns_the_mark_step_red_and_the_bridge_still_holds_the_pr(self):
        class NoPost(DequeuedSide):
            def post(self, path, body):
                raise mq.subprocess.CalledProcessError(1, 'gh')
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()])
        self.assertEqual(mq.sweep(NoPost(world), out=io.StringIO()), 1)
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertEqual(world.merged, [])

    def test_the_query_reads_what_the_event_payload_used_to_carry(self):
        # reason, the group's head commit (beforeCommit) and its parents: the base the group was built on and the PR
        # head that failed, checked against #6375's and #6371's removals on 2026-12-18.
        for field in ('REMOVED_FROM_MERGE_QUEUE_EVENT', 'reason', 'beforeCommit', 'parents', 'LABELED_EVENT',
                      'UNLABELED_EVENT'):
            self.assertIn(field, mq.TIMELINE_FIELDS)
        self.assertIn(mq.TIMELINE_FIELDS, bridge.PR_FIELDS)


class LabelRemovedTests(unittest.TestCase):
    """With no `unlabeled` event any more, the sweep takes a PR out when its arming label came off after it was set to
    merge (#6371 lost `automerge` at 14:00Z on 2026-12-18 and still failed a group at 15:07Z)."""

    def test_a_queued_pr_whose_label_came_off_after_it_was_set_to_merge_is_taken_out(self):
        world = World(labels=(), timeline=[labeled('automerge', ARMED_AT),
                                           labeled('automerge', '2026-12-18T09:30:00Z', 'UnlabeledEvent')])
        world.auto, world.queued = True, True
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertEqual((world.auto, world.queued), (None, False))

    def test_a_merge_set_after_the_label_came_off_is_the_owners_and_stays(self):
        world = World(labels=(), timeline=[labeled('automerge', '2026-12-18T08:00:00Z'),
                                           labeled('automerge', '2026-12-18T08:30:00Z', 'UnlabeledEvent')])
        world.auto, world.queued = True, True   # enabledAt 09:00Z, after the label came off: his Merge tap
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertEqual((world.auto, world.queued), (True, True))

    @staticmethod
    def queued_as_github_shows_it(world, enqueued_at):
        """As GitHub answers once a PR is in the queue: `autoMergeRequest` null (all 17 queued PRs on 2026-12-19),
        `enqueuedAt` when the queue took it, which can be after checks finished."""
        world.auto, world.queued = None, True
        plain = world.pr
        world.pr = lambda: {**plain(), 'mergeQueueEntry': {'id': 'MQE_7', 'enqueuedAt': enqueued_at}}

    def test_a_label_taken_off_before_github_queued_the_pr_still_takes_it_out(self):
        # Audit of #6485, finding 3: set to merge at 09:00, label off at 09:05, queued when checks passed at 09:10.
        world = World(labels=(), timeline=[labeled('automerge', '2026-12-18T08:59:00Z'),
                                           {'__typename': 'AutoMergeEnabledEvent', 'createdAt': ARMED_AT},
                                           labeled('automerge', '2026-12-18T09:05:00Z', 'UnlabeledEvent')])
        self.queued_as_github_shows_it(world, '2026-12-18T09:10:00Z')
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertFalse(world.queued)

    def test_a_merge_tap_after_the_label_came_off_stays_queued_once_github_queued_it(self):
        world = World(labels=(), timeline=[labeled('automerge', '2026-12-18T08:00:00Z'),
                                           labeled('automerge', '2026-12-18T08:30:00Z', 'UnlabeledEvent'),
                                           {'__typename': 'AutoMergeEnabledEvent', 'createdAt': ARMED_AT}])
        self.queued_as_github_shows_it(world, '2026-12-18T09:10:00Z')
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertTrue(world.queued)

    def test_a_merge_tap_queued_straight_away_after_an_earlier_take_out_stays(self):
        # Audit of #6485 at 0185689: set to merge 09:00, label off 09:20, taken out 09:30, then a Merge tap at 10:00
        # queued it straight away (no AutoMergeEnabledEvent). The 09:00 event belongs to the old arming.
        world = World(labels=(), timeline=[labeled('automerge', '2026-12-18T08:59:00Z'),
                                           {'__typename': 'AutoMergeEnabledEvent', 'createdAt': ARMED_AT},
                                           labeled('automerge', '2026-12-18T09:20:00Z', 'UnlabeledEvent'),
                                           {'__typename': 'AutoMergeDisabledEvent', 'createdAt': '2026-12-18T09:30:00Z'},
                                           removal('RFMQE_9', '2026-12-18T09:30:01Z', 'manual', None,
                                                   'spoken-margins-agent')])
        self.queued_as_github_shows_it(world, '2026-12-18T10:00:00Z')
        for _ in range(2):
            one_sweep(world)
            self.assertTrue(world.queued)
        self.assertEqual(world.comments, [])

    def test_a_take_out_for_a_label_taken_off_is_said_once(self):
        world = World(labels=(), timeline=[labeled('automerge', ARMED_AT),
                                           labeled('automerge', '2026-12-18T09:30:00Z', 'UnlabeledEvent')])
        world.auto, world.queued = True, True
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        world.auto, world.queued = True, True   # set again, still before the label came off: undone again, said once
        bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertFalse(world.queued)
        said = [c for c in world.comments if 'Taken out of the merge queue' in c['body']]
        self.assertEqual(len(said), 1)
        self.assertIn('2026-12-18T09:30:00Z', said[0]['body'])


class HandOffTests(unittest.TestCase):
    """The sibling of the audit's case: a hand-off label undoes only a merge set before it, and says so once."""

    def run_once(self, handed_at):
        world = World(labels=('needs-mac',), timeline=[labeled('needs-mac', handed_at)])
        world.auto = True       # set to merge at ARMED_AT, 09:00
        bridge.main(['--repo', 'o/r', '--pr', '7'], github=BridgeSide(world), out=io.StringIO())
        return world

    def test_a_merge_set_before_the_hand_off_is_taken_out_and_said(self):
        world = self.run_once('2026-12-18T09:10:00Z')
        self.assertIsNone(world.auto)
        self.assertEqual(len([c for c in world.comments if 'handed off (`needs-mac`)' in c['body']]), 1)

    def test_a_merge_tap_after_the_hand_off_stays(self):
        world = self.run_once('2026-12-18T08:50:00Z')
        self.assertTrue(world.auto)
        self.assertEqual(world.comments, [])



class MembershipTests(unittest.TestCase):
    """`membership`: one rule for whether an unarmed PR set to merge stays in the queue (audits of #6485 at 0185689
    and 3ea0bec). A person's newest act wins both ways; a tie is a stop; an unknown hand-off time is a stop."""

    TIMES = ('', '2026-12-18T09:00:00Z', '2026-12-18T10:00:00Z', '2026-12-18T11:00:00Z')

    def test_every_combination_follows_the_precedence(self):
        import itertools
        rows = 0
        for armed, set_at, unarmed_at, handed, handed_at in itertools.product(
                (True, False), self.TIMES, self.TIMES, ('', 'needs-mac', 'conflict-resolver'), self.TIMES):
            if not handed and handed_at:
                continue
            facts = {'armed': armed, 'set_at': set_at, 'unarmed_at': unarmed_at, 'handed': handed,
                     'handed_at': handed_at}
            verdict, why, at = bridge.membership(facts)
            rows += 1
            with self.subTest(**facts):
                if armed:
                    self.assertEqual(verdict, 'arm')                       # 1. the labels now say go
                elif not set_at:
                    self.assertEqual(verdict, 'none')                      # 2. nothing to take out
                else:
                    stop_newer = (unarmed_at and unarmed_at >= set_at) or (handed and (not handed_at or handed_at >= set_at))
                    self.assertEqual(verdict, 'take-out' if stop_newer else 'keep')   # 3. the newest act wins
                    if verdict == 'take-out':
                        self.assertTrue(why and at)
                        newest = max(t for t in (unarmed_at, handed_at if handed else '') if t) if (unarmed_at or handed_at) else ''
                        if handed and not handed_at:
                            self.assertIn('handed off', why)
                        elif newest:
                            self.assertEqual(at, newest)
        self.assertEqual(rows, 2 * 4 * 4 * (1 + 2 * 4))

    def test_the_audit_scenario_armed_handed_off_pr_unarmed_is_taken_out(self):
        # Audit of #6485 at 3ea0bec: `conflict-resolver` at 09:00, re-armed and set to merge by the bridge at 10:05,
        # `automerge` off at 10:20. 3ea0bec left it queued ("left alone"); it must come out, and say so once.
        world = World(labels=('conflict-resolver',), timeline=[
            labeled('conflict-resolver', '2026-12-18T09:00:00Z'), labeled('automerge', '2026-12-18T10:00:00Z'),
            {'__typename': 'AutoMergeEnabledEvent', 'createdAt': '2026-12-18T10:05:00Z'},
            labeled('automerge', '2026-12-18T10:20:00Z', 'UnlabeledEvent')])
        LabelRemovedTests.queued_as_github_shows_it(world, '2026-12-18T10:30:00Z')
        for _ in range(2):
            bridge.main(['--repo', 'o/r', '--sweep'], github=BridgeSide(world), out=io.StringIO())
        self.assertFalse(world.queued)
        self.assertEqual(len([c for c in world.comments if 'Taken out of the merge queue' in c['body']]), 1)


class OlderMembershipEventTests(unittest.TestCase):
    """#7031: an unarmed PR set to merge is judged on events the latest 50 may no longer hold."""

    NOISE = [labeled('docs', f'2026-12-18T11:{i:02d}:00Z') for i in range(50)]
    ENABLED = {'__typename': 'AutoMergeEnabledEvent', 'createdAt': ARMED_AT}

    def sweep(self, older, labels=(), enqueued_at=None, newest=None):
        """One sweep of a queued PR whose PR query holds `newest` (NOISE) and whose older page holds `older`.
        Returns (whether it is still queued, the pages asked for)."""
        world = World(labels=labels, timeline=self.NOISE if newest is None else newest)
        world.auto, world.queued = True, True
        if enqueued_at:
            LabelRemovedTests.queued_as_github_shows_it(world, enqueued_at)
        pages = []

        class Paging(BridgeSide):
            def pull(self, number):
                pr = self.w.pr()
                pr['timelineItems']['pageInfo'] = {'hasPreviousPage': True, 'startCursor': 'c1'}
                return pr

            def timeline_page(self, number, before=None):
                pages.append(before)
                return {'nodes': list(older), 'pageInfo': {'hasPreviousPage': False}}
        bridge.main(['--repo', 'o/r', '--sweep'], github=Paging(world), out=io.StringIO())
        return world.queued, pages

    def test_a_merge_tap_after_an_old_hand_off_stays(self):
        for label in bridge.HANDOFF_LABELS:
            with self.subTest(label=label):
                older = [labeled(label, '2026-12-18T08:00:00Z')]
                self.assertEqual(self.sweep(older, labels=(label,)), (True, ['c1']))

    def test_an_old_hand_off_after_the_merge_was_set_still_takes_it_out(self):
        older = [labeled('needs-mac', '2026-12-18T09:30:00Z')]
        self.assertEqual(self.sweep(older, labels=('needs-mac',)), (False, ['c1']))

    def test_a_hand_off_on_no_page_is_still_a_stop(self):
        self.assertEqual(self.sweep([], labels=('needs-mac',)), (False, ['c1']))

    def test_an_old_label_removal_after_the_merge_was_set_takes_it_out(self):
        older = [labeled('automerge', '2026-12-18T09:30:00Z', 'UnlabeledEvent')]
        self.assertEqual(self.sweep(older), (False, ['c1']))

    def test_an_old_merge_set_is_read_before_comparing_a_queued_pr(self):
        # Queued at 12:00, but set to merge at 09:00: the label came off in between, all before the latest events.
        older = [self.ENABLED, labeled('automerge', '2026-12-18T09:30:00Z', 'UnlabeledEvent')]
        self.assertEqual(self.sweep(older, enqueued_at='2026-12-18T12:00:00Z'), (False, ['c1']))

    def test_the_newer_of_two_hand_offs_counts(self):
        # One before the merge was set, one after: whichever label it is, the later one stops it.
        for first, second in (bridge.HANDOFF_LABELS, bridge.HANDOFF_LABELS[::-1]):
            with self.subTest(second=second):
                older = [labeled(first, '2026-12-18T08:00:00Z'), labeled(second, '2026-12-18T09:30:00Z')]
                self.assertEqual(self.sweep(older, labels=bridge.HANDOFF_LABELS), (False, ['c1']))

    def test_no_older_page_is_read_when_the_latest_events_already_answer(self):
        newest = [labeled('docs', '2026-12-18T08:00:00Z'), labeled('needs-mac', '2026-12-18T08:30:00Z')]
        self.assertEqual(self.sweep([], labels=('needs-mac',), newest=newest), (True, []))
        self.assertEqual(self.sweep([], labels=('automerge',)), (True, []))


class ReviewTests(unittest.TestCase):
    """The review of #6485."""

    def test_a_re_arm_while_the_step_runs_is_not_swallowed(self):
        # 1. The PR list was read before the re-arm; the fresh read before acting sees it, and nothing is changed.
        world = World(timeline=[labeled('automerge', ARMED_AT), removal()])
        world.during_step = lambda: world.timeline.append(labeled('automerge', '2026-12-18T09:58:00Z'))
        marked, queued, text = one_sweep(world)
        self.assertEqual((marked, queued), (0, 0), text)
        self.assertEqual((world.labels, world.comments), (['automerge'], []))
        self.assertEqual(world.merged, [7])

    def test_a_merge_removal_is_never_told_or_unlabelled(self):
        # 2.
        for reason in ('merged', 'MERGED', 'already_merged', 'merge'):
            with self.subTest(reason=reason):
                world = World(timeline=[labeled('automerge', ARMED_AT), removal(reason=reason)])
                one_sweep(world)
                self.assertEqual((world.labels, world.comments), (['automerge'], []))
                self.assertEqual(world.merged, [7])   # and the bridge does not wait for a mark that never comes

    def test_a_failed_group_before_a_manual_removal_by_a_bot_is_told(self):
        # 3 and 4. #6375 on 2026-12-18: three failed groups, then taken out by the App when its label came off.
        world = World(labels=(), timeline=[labeled('automerge', ARMED_AT), removal('RFMQE_1'),
                                           removal('RFMQE_2', '2026-12-18T13:21:23Z', 'manual', None,
                                                   'spoken-margins-agent')])
        mq.sweep(DequeuedSide(world), out=io.StringIO())
        self.assertEqual(len(world.comments), 1)
        self.assertIn(mq.EVENT_MARKER.format(id='RFMQE_1'), world.bodies())
        self.assertNotIn('taken out by hand', world.bodies())
        self.assertIn('needs-fix', world.labels)

    def test_the_pipelines_own_take_out_says_nothing(self):
        # 4. The pipeline's own hand-offs (#6421, #6466 on 2026-12-18) took `automerge` off, then the App dequeued.
        world = World(labels=('conflict-resolver',), timeline=[
            labeled('automerge', ARMED_AT), labeled('automerge', '2026-12-18T09:54:00Z', 'UnlabeledEvent'),
            removal(reason='manual', actor='spoken-margins-agent', group=None)])
        marked, queued, _ = one_sweep(world)
        self.assertEqual((marked, queued, world.comments, world.merged), (0, 0, [], []))

    def test_a_hand_removal_of_an_armed_pr_is_respected_whoever_did_it(self):
        # Audit of #6485, finding 2: a session acting as the App takes an armed PR out and leaves `automerge` on. The
        # next sweep must not queue it again, for a person, the App, the Actions bot or dependabot alike.
        for actor, kind in (('uncomposed', 'User'), ('spoken-margins-agent', 'Bot'), ('github-actions', 'Bot'),
                            ('dependabot', 'Bot')):
            with self.subTest(actor):
                world = World(timeline=[labeled('automerge', ARMED_AT),
                                        removal(reason='manual', actor=actor, kind=kind, group=None)])
                marked, queued, text = one_sweep(world)
                self.assertEqual(world.merged, [], text)
                self.assertNotIn('automerge', world.labels)
                self.assertIn('taken out by hand', world.bodies(trusted=True))
                self.assertIn(mq.EVENT_MARKER.format(id='RFMQE_1'), world.bodies(trusted=True))
                world.labels.append('automerge')                        # re-armed: queued again
                world.timeline.append(labeled('automerge', '2026-12-18T09:58:00Z'))
                one_sweep(world)
                self.assertEqual(world.merged, [7])

    def test_a_failed_group_of_a_commit_pushed_over_is_left_alone(self):
        # 3. The head changed since: the failure is the old commit's.
        world = World(labels=(), timeline=[labeled('automerge', ARMED_AT), removal('RFMQE_1', head=OLD_HEAD),
                                           removal('RFMQE_2', '2026-12-18T13:21:23Z', 'manual', None, 'uncomposed',
                                                   'User')])
        mq.sweep(DequeuedSide(world), out=io.StringIO())
        self.assertNotIn(mq.EVENT_MARKER.format(id='RFMQE_1'), world.bodies())
        self.assertNotIn('needs-fix', world.labels)

    def test_an_armed_queued_pr_with_a_stale_removal_of_an_old_commit_is_left_queued(self):
        # 7. Removed for a failure, never marked (the notifier did not run), pushed since and queued again.
        world = World(timeline=[labeled('automerge', ARMED_AT), removal(head=OLD_HEAD)])
        world.auto, world.queued = True, True
        marked, queued, _ = one_sweep(world)
        self.assertEqual((marked, queued, world.comments, world.labels), (0, 0, [], ['automerge']))
        self.assertEqual((world.auto, world.queued, world.merged), (True, True, []))


class LongTimelineTests(unittest.TestCase):
    """5. A PR with more than 50 events since `needs-fix` is still seen as re-armed: older pages are read."""

    def test_the_bridge_pages_back_to_the_needs_fix_event(self):
        noise = [labeled('docs', f'2026-12-18T1{i // 60}:{i % 60:02d}:00Z') for i in range(49)]
        world = World(labels=('automerge', 'needs-fix'), timeline=noise + [labeled('automerge', '2026-12-18T19:00:00Z')])
        pages = []

        class Paging(BridgeSide):
            def pull(self, number):
                pr = self.w.pr()
                pr['timelineItems']['pageInfo'] = {'hasPreviousPage': True, 'startCursor': 'c1'}
                return pr

            def timeline_page(self, number, before=None):
                pages.append(before)
                return {'nodes': [labeled('needs-fix', '2026-12-18T09:00:00Z')],
                        'pageInfo': {'hasPreviousPage': True, 'startCursor': 'c0'}}
        bridge.main(['--repo', 'o/r', '--sweep'], github=Paging(world), out=io.StringIO())
        self.assertEqual(pages, ['c1'])
        self.assertNotIn('needs-fix', world.labels)
        self.assertEqual(world.merged, [7])

    def test_paging_stops_after_the_limit(self):
        world = World(labels=('automerge', 'needs-fix'), timeline=[labeled('automerge', '2026-12-18T19:00:00Z')])
        pages = []

        class Endless(BridgeSide):
            def pull(self, number):
                pr = self.w.pr()
                pr['timelineItems']['pageInfo'] = {'hasPreviousPage': True, 'startCursor': 'c'}
                return pr

            def timeline_page(self, number, before=None):
                pages.append(before)
                return {'nodes': [labeled('docs', '2026-12-18T08:00:00Z')],
                        'pageInfo': {'hasPreviousPage': True, 'startCursor': 'c'}}
        bridge.main(['--repo', 'o/r', '--sweep'], github=Endless(world), out=io.StringIO())
        self.assertEqual(len(pages), mq.TIMELINE_PAGES)
        self.assertEqual(world.merged, [])   # never found: not re-armed, the safe side

    def test_the_timeline_query_asks_for_page_info_and_the_actor(self):
        for field in ('hasPreviousPage', 'startCursor', 'actor { __typename login }'):
            self.assertIn(field, mq.TIMELINE_FIELDS)
        self.assertIn('before: $before', mq.PR_TIMELINE_QUERY)


if __name__ == '__main__':
    unittest.main()
