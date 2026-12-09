"""Tests for scripts/flow_review.py (#5935): the flow review's rotation, pacing, waste signal and ranked queue tail."""
from __future__ import annotations

import datetime as dt
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import flow_review as fr  # noqa: E402

NOW = dt.datetime(2026, 12, 10, 12, 0, tzinfo=dt.timezone.utc)
OWNER = {'author_association': 'MEMBER', 'user': {'login': 'uncomposed'}}
STRANGER = {'author_association': 'NONE', 'user': {'login': 'mallory'}}
DOC = {'use_cases': {'all': {'name': 'Every listener'}, 'podcasts': {'name': 'Podcasts'},
                     'articles': {'name': 'Articles'}}}


def record(uc, at, status='done', ranked=(), changed='yes', merges=1, design='no', who=OWNER):
    lines = [f'<!-- flow-review: {uc} -->', f'**Flow review: {uc}** (Status: {status})', '', '**Ranked**']
    lines += [f'{i}. #{n} reason {i}' for i, n in enumerate(ranked, 1)]
    lines += ['', f'Changed order: {changed}', f'Merges: {merges}', f'Flow Design: {design}']
    return dict(who, body='\n'.join(lines), created_at=at, html_url=f'https://x/{uc}/{at}')


def ready(n, labels=(), created='2026-11-01T00:00:00Z', milestone=None, title='t', blocked=0):
    return {'number': n, 'title': title, 'labels': [{'name': x} for x in ('ready', *labels)], 'created_at': created,
            'milestone': {'title': milestone} if milestone else None,
            'issue_dependencies_summary': {'blocked_by': blocked}}


class RecordTests(unittest.TestCase):
    def test_parse_reads_the_ranking_and_fields(self):
        r = fr.parse(record('podcasts', '2026-12-08T10:00:00Z', ranked=(5449, 5880), merges=2, design='yes'))
        self.assertEqual(r['use_case'], 'podcasts')
        self.assertEqual(r['status'], 'done')
        self.assertEqual(r['ranked'], [5449, 5880])
        self.assertEqual((r['changed'], r['merges'], r['design']), ('yes', 2, 'yes'))

    def test_the_list_ends_at_the_first_other_line(self):
        c = record('podcasts', '2026-12-08T10:00:00Z', ranked=(1, 2))
        c['body'] = c['body'].replace('Changed order', 'See also #999.\n3. #998 after the list\nChanged order')
        self.assertEqual(fr.parse(c)['ranked'], [1, 2])

    def test_a_comment_without_the_marker_is_no_record(self):
        self.assertIsNone(fr.parse(dict(OWNER, body='**Ranked**\n1. #5', created_at='2026-12-08T10:00:00Z')))

    def test_a_strangers_record_is_ignored(self):
        recs = fr.records([record('podcasts', '2026-12-08T10:00:00Z', who=STRANGER),
                           record('articles', '2026-12-07T10:00:00Z')])
        self.assertEqual([r['use_case'] for r in recs], ['articles'])


class PlanTests(unittest.TestCase):
    def plan(self, comments):
        return fr.plan(DOC, fr.records(comments), NOW)

    def test_first_run_takes_the_first_flow_in_map_order(self):
        p = self.plan([])
        self.assertTrue(p['due'])
        self.assertEqual(p['next'], 'all')

    def test_never_reviewed_flows_come_before_reviewed_ones(self):
        p = self.plan([record('all', '2026-12-01T10:00:00Z')])
        self.assertEqual(p['next'], 'podcasts')

    def test_then_the_oldest_finished_review(self):
        p = self.plan([record('all', '2026-11-20T10:00:00Z'), record('podcasts', '2026-11-24T10:00:00Z'),
                       record('articles', '2026-11-28T10:00:00Z')])
        self.assertEqual(p['next'], 'all')

    def test_not_due_within_84_hours_of_any_run_started_or_done(self):
        p = self.plan([record('all', '2026-12-08T10:00:00Z', status='started')])
        self.assertFalse(p['due'])
        self.assertIn('next in', p['why'])
        p = self.plan([record('all', '2026-12-06T23:00:00Z')])   # 85 h before NOW
        self.assertTrue(p['due'])

    def test_an_unfinished_run_does_not_count_as_reviewed(self):
        p = self.plan([record('all', '2026-12-01T10:00:00Z', status='started'),
                       record('podcasts', '2026-12-02T10:00:00Z'), record('articles', '2026-12-03T10:00:00Z')])
        self.assertEqual(p['next'], 'all')

    def test_two_unfinished_runs_in_a_week_pass_a_flow_over(self):
        p = self.plan([record('all', '2026-12-04T10:00:00Z', status='started'),
                       record('all', '2026-12-06T10:00:00Z', status='started')])
        self.assertTrue(p['flows']['all']['stuck'])
        self.assertEqual(p['next'], 'podcasts')


class WasteTests(unittest.TestCase):
    def test_three_idle_reviews_in_a_row_are_waste(self):
        idle = dict(changed='no', merges=0, design='no')
        recs = fr.records([record('all', f'2026-12-0{d}T10:00:00Z', **idle) for d in (1, 4, 7)])
        self.assertTrue(fr.waste(recs)['waste'])

    def test_one_useful_review_clears_it(self):
        idle = dict(changed='no', merges=0, design='no')
        recs = fr.records([record('all', '2026-12-01T10:00:00Z', **idle), record('podcasts', '2026-12-04T10:00:00Z'),
                           record('articles', '2026-12-07T10:00:00Z', **idle)])
        self.assertFalse(fr.waste(recs)['waste'])

    def test_fewer_than_three_runs_are_no_signal(self):
        self.assertFalse(fr.waste(fr.records([record('all', '2026-12-01T10:00:00Z', changed='no', merges=0)]))['waste'])


class QueueTests(unittest.TestCase):
    def numbers(self, issues, comments=()):
        return [i['number'] for i, _, _ in fr.queue(issues, fr.records(list(comments)))]

    def test_the_head_keeps_its_order_whatever_the_ranking(self):
        issues = [ready(1), ready(2, ['found-on-phone']), ready(3, ['agent-verify']), ready(4, ['owner-asked']),
                  ready(5, ['regression']), ready(6, ['priority']), ready(7, milestone='0.2'),
                  ready(8, title='Revert "x"')]
        ranked = [record('all', '2026-12-08T10:00:00Z', ranked=(1, 7, 2, 3))]
        self.assertEqual(self.numbers(issues, ranked), [6, 5, 8, 4, 3, 2, 7, 1])

    def test_inside_the_milestone_tier_the_ranking_applies_too(self):
        issues = [ready(1, milestone='0.2', created='2026-10-01T00:00:00Z'),
                  ready(2, milestone='0.2', created='2026-10-02T00:00:00Z'), ready(3, created='2026-09-01T00:00:00Z')]
        ranked = [record('all', '2026-12-08T10:00:00Z', ranked=(3, 2))]
        self.assertEqual(self.numbers(issues, ranked), [2, 1, 3])

    def test_the_lowest_open_milestone_counts_even_with_no_ready_issue_in_it(self):
        issues = [ready(1, milestone='0.3'), ready(2, created='2026-01-01T00:00:00Z')]
        rows = fr.queue(issues, [], ['0.2', '0.3', 'Later'])
        self.assertEqual([t for _, t, _ in rows], ['tail', 'tail'])
        self.assertEqual([i['number'] for i, _, _ in rows], [2, 1])

    def test_the_tail_is_ranked_then_oldest(self):
        issues = [ready(10, created='2026-10-01T00:00:00Z'), ready(11, created='2026-10-02T00:00:00Z'),
                  ready(12, created='2026-10-03T00:00:00Z'), ready(13, created='2026-10-04T00:00:00Z')]
        self.assertEqual(self.numbers(issues), [10, 11, 12, 13])
        ranked = [record('podcasts', '2026-12-08T10:00:00Z', ranked=(13, 11)),
                  record('articles', '2026-12-09T10:00:00Z', ranked=(12,))]
        self.assertEqual(self.numbers(issues, ranked), [12, 13, 11, 10])

    def test_only_each_flows_newest_finished_review_counts(self):
        issues = [ready(10, created='2026-10-01T00:00:00Z'), ready(11, created='2026-10-02T00:00:00Z')]
        recs = [record('podcasts', '2026-12-01T10:00:00Z', ranked=(11,)),
                record('podcasts', '2026-12-08T10:00:00Z', ranked=(10,)),
                record('podcasts', '2026-12-09T10:00:00Z', status='started', ranked=(11,))]
        self.assertEqual(self.numbers(issues, recs), [10, 11])

    def test_held_and_blocked_issues_are_skipped(self):
        issues = [ready(1, ['in-progress']), ready(2, ['needs-design']), ready(3, ['deferred']), ready(4, blocked=1),
                  ready(5, ['needs-owner']), ready(6, ['blocked']), ready(7)]
        self.assertEqual(self.numbers(issues), [7])

    def test_only_the_lowest_release_milestone_is_a_head_tier(self):
        issues = [ready(1, milestone='0.3'), ready(2, milestone='0.2.1'), ready(3, milestone='Later'), ready(4)]
        rows = fr.queue(issues, [])
        self.assertEqual([(i['number'], t) for i, t, _ in rows][0], (2, 'milestone 0.2.1'))
        self.assertEqual({i['number'] for i, t, _ in rows if t == 'tail'}, {1, 4})   # Later is not ready work


if __name__ == '__main__':
    unittest.main()
