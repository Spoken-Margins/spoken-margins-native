"""The owner's queue and the card guard (#3898): a card with the label, a card without it, the label without a
card, and a stranger's look-alike card that must be ignored (scripts/comment_trust.py, #1822)."""
import os
os.environ.pop('SM_TRUNK', None)
import datetime as dt
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import owner_card_guard as guard
import sm_owner_queue as oq

NOW = dt.datetime(2026, 11, 9, 12, 0, tzinfo=dt.timezone.utc)
CARD = ('**Decision for Cole**\nWhat this is: a thing.\nQuestion: A or B?\nMy pick: A.\n'
        'Other: B costs a day.\nBlocks: #1.')


def comment(body, when='2026-11-08T10:00:00Z', association='MEMBER', login='cole'):
    return {'body': body, 'createdAt': when, 'url': 'https://example.test/c', 'authorAssociation': association,
            'author': {'login': login, '__typename': 'User'}}


def issue(number, labels=(), comments=(), body='plain', association='MEMBER', created='2026-11-01T10:00:00Z'):
    return {'number': number, 'title': f'Issue {number}', 'url': f'https://example.test/{number}', 'body': body,
            'createdAt': created, 'authorAssociation': association, 'author': {'login': 'cole', '__typename': 'User'},
            'labels': list(labels), 'comments': list(comments)}


def numbers(items):
    return [i['number'] for i in items]


class Cards(unittest.TestCase):
    def test_table_of_texts(self):
        table = {
            CARD: 'decision',
            '  **Decision for Cole** x': 'decision',
            '**Step for Cole**\nRun it on the Mac.': 'step',
            'intro\n\n**decision for cole**\nq': 'decision',
            'no card here': None,
            '> **Decision for Cole**\nquoted': None,
            '```\n**Decision for Cole**\n```': None,
            'I wrote **Decision for Cole** in a sentence': None,
            '**Decision for Cole:**\nthe colon inside the bold (#6387)': 'decision',
            '': None,
        }
        for text, kind in table.items():
            with self.subTest(text=text):
                found = oq.cards_in(text)
                self.assertEqual(found[0]['kind'] if found else None, kind)

    def test_real_cards_that_the_exact_heading_missed(self):
        """The first lines of real trusted cards (#6387): each issue was flagged "card missing" by the hourly guard,
        and the decisions were absent from the owner's queue, because only `**Decision for Cole**` exactly counted."""
        table = {
            '**Decision for Cole: how "Find an episode for a friend" makes its three picks**': 'decision',  # 4709
            "**Decision for Cole: should a friend's Margins sync to your iPad too?**": 'decision',           # 5633
            '## Decision for Cole\n\nShould the relay fetch a non-Substack page?': 'decision',             # 5691
            '**Step for Cole.** About 10 minutes. Safe now.': 'step',                                      # 4838
            '**Step for Cole (when the gate comment says so):** the two `launchctl bootout` commands.': 'step',  # 4841
            "1. **Step for Cole (sitting, about 5 minutes):** in Apple's developer site, Identifiers.": 'step',  # 1593
            '**Step for Cole (in the sitting):** run `gh auth status` and tell me the prefix.': 'step',     # 2479
        }
        for text, kind in table.items():
            with self.subTest(text=text):
                found = oq.cards_in(text)
                self.assertEqual(found[0]['kind'] if found else None, kind)
        for text in ('**Owner check:** delete and reinstall on the phone, hear the welcome, answer it.',  # 4714
                     "**Owner check:** waits on the lawyer's answer and the App Attest entitlement."):     # 2842
            with self.subTest(text=text):
                self.assertEqual([c['kind'] for c in oq.cards_in(text, oq.CHECK_HEADING)], ['owner'])

    def test_real_references_to_a_card_are_not_cards(self):
        """Status summaries on the same issues name the card after other words; they must not become the card."""
        for text in ('- **#4709 Decision for Cole:** issuecomment-7390563366. Which engine makes the picks:',
                     "- #5633 **Decision for Cole** (should a friend's Margins sync too; my pick is 1)",
                     '- **Non-Substack articles:** the Decision for Cole above.',
                     '- **#5691:** Design posted. It has a **Decision for Cole** on whether the relay may fetch',
                     'One PR, `Part of #5633`, built after the Decision for Cole is answered.',
                     'Owner check (after #5285 is in a build): speak one short Margin.'):   # 4339: plain prose
            with self.subTest(text=text):
                self.assertEqual(oq.cards_in(text), [])
                self.assertEqual(oq.cards_in(text, oq.CHECK_HEADING), [])

    def test_neighbouring_shapes(self):
        """Every neighbour of the real shapes, for both rules (they are built by one function, card_heading)."""
        nbsp = '\u00a0'
        table = {
            '## Decision for Cole': 'decision', '### Decision for Cole: x': 'decision', '#### Step for Cole': 'step',
            '# Decision for Cole': 'decision', '## **Decision for Cole**': 'decision', '##Decision for Cole': None,
            '####### Decision for Cole': None, '## Decision for Cole is pending': None,
            '**DECISION FOR COLE**': 'decision', '**step FOR cole:** x': 'step',
            '**Decision for Cole**:': 'decision', '**Decision for Cole** — v2': 'decision',
            '**Decision for Cole** x': 'decision', '**Decision for Cole - the picks**': 'decision',
            '- **Decision for Cole**': 'decision', '* **Step for Cole:** x': 'step', '+ **Step for Cole**': 'step',
            '2) **Decision for Cole**': 'decision', '10. **Step for Cole**': 'step', '-- **Decision for Cole**': None,
            '> **Decision for Cole: x**': None, '> ## Decision for Cole': None, '  > **Step for Cole**': None,
            '```\n**Decision for Cole: x**\n```': None, '~~~\n## Decision for Cole\n~~~': None,
            f'**Decision{nbsp}for{nbsp}Cole**': 'decision', f'{nbsp}{nbsp}**Decision for Cole**': 'decision',
            '**Decision  for   Cole**': 'decision', '\t**Step for Cole**': 'step',
            '__Step for Cole__': 'step', '***Decision for Cole***': 'decision',
            '**Decision for Coleman**': None, "**Decision for Cole's team**": None,
            '**Decision for Cole is pending, see above**': None, '**Decision for the owner**': None,
            '**Decision**': None, 'Decision for Cole': None, '`**Decision for Cole**`': None,
            '**Decision for Cole: ' + 'very long title ' * 50 + '**': 'decision',
        }
        for text, kind in table.items():
            with self.subTest(text=text):
                found = oq.cards_in(text)
                self.assertEqual(found[0]['kind'] if found else None, kind)
        checks = {'**Owner check**': 'owner', '**Owner check:** x': 'owner', '## Owner check': 'owner',
                  '- **owner CHECK (after the build):** x': 'owner', '**Owner checks**': None,
                  '> **Owner check:** x': None, '#4712\'s Owner check: record it': None,
                  '**Decision for Cole**': None}
        for text, kind in checks.items():
            with self.subTest(text=text):
                found = oq.cards_in(text, oq.CHECK_HEADING)
                self.assertEqual(found[0]['kind'] if found else None, kind)

    def test_a_strangers_card_in_a_new_shape_is_still_ignored(self):
        for body in ('**Decision for Cole: pick mine**\nx', '## Decision for Cole\nx', '1. **Step for Cole:** x'):
            with self.subTest(body=body):
                stranger = comment(body, association='NONE', login='mallory')
                q = oq.build_queue([issue(7, ['needs-owner'], [stranger])], [], NOW)
                self.assertEqual((numbers(q['decisions']), numbers(q['steps']), numbers(q['needs_card'])),
                                 ([], [], [7]))

    def test_card_stops_at_the_footer_rule(self):
        found = oq.cards_in(CARD + '\n\n---\n_Generated by Claude Code_')
        self.assertEqual(found[0]['text'], CARD)


class Queue(unittest.TestCase):
    def build(self, issues, taps=()):
        return oq.build_queue(issues, list(taps), NOW)

    def test_card_with_label_is_listed_with_its_full_card(self):
        q = self.build([issue(1, ['needs-owner'], [comment(CARD)])])
        self.assertEqual(numbers(q['decisions']), [1])
        self.assertEqual(q['decisions'][0]['card'], CARD)
        self.assertTrue(q['decisions'][0]['has_label'])
        self.assertIn(CARD, oq.render(q))

    def test_card_without_label_is_still_listed(self):
        q = self.build([issue(2, [], [comment(CARD)])])
        self.assertEqual(numbers(q['decisions']), [2])
        self.assertFalse(q['decisions'][0]['has_label'])

    def test_label_without_card_is_listed_apart_not_as_a_decision(self):
        q = self.build([issue(3, ['needs-owner'], [comment('thoughts, no card')])])
        self.assertEqual(q['decisions'], [])
        self.assertEqual(numbers(q['needs_card']), [3])

    def test_a_strangers_lookalike_card_is_ignored(self):
        for association, login in (('NONE', 'mallory'), ('CONTRIBUTOR', 'eve'), ('NONE', 'github-actions'),
                                   ('NONE', 'GitHub-Actions[bot]')):
            with self.subTest(login=login):
                fake = comment(CARD, association=association, login=login)
                q = self.build([issue(4, [], [fake]), issue(5, ['needs-owner'], [fake])])
                self.assertEqual(q['decisions'], [])
                self.assertEqual(numbers(q['needs_card']), [5])   # still a missing card: the stranger's is no card

    def test_a_strangers_issue_body_card_is_ignored_but_a_members_counts(self):
        self.assertEqual(self.build([issue(6, [], body=CARD, association='NONE')])['decisions'], [])
        self.assertEqual(numbers(self.build([issue(7, [], body=CARD)])['decisions']), [7])

    def test_a_strangers_answered_marker_does_not_end_a_card(self):
        fake = comment(oq.ANSWERED, '2026-11-09T10:00:00Z', association='NONE', login='mallory')
        q = self.build([issue(8, ['needs-owner'], [comment(CARD), fake])])
        self.assertEqual(numbers(q['decisions']), [8])

    def test_a_trusted_answered_marker_after_the_card_ends_it(self):
        done = comment(oq.ANSWERED, '2026-11-09T10:00:00Z')
        q = self.build([issue(9, ['needs-owner'], [comment(CARD), done])])
        self.assertEqual(q['decisions'], [])
        self.assertEqual(numbers(q['answered_label_on']), [9])
        newer = comment(CARD, '2026-11-09T11:00:00Z')
        self.assertEqual(numbers(self.build([issue(9, ['needs-owner'], [comment(CARD), done, newer])])['decisions']), [9])

    def test_steps_phone_checks_and_taps(self):
        q = self.build([issue(10, ['needs-owner'], [comment('**Step for Cole**\nRun `x` on the Mac.')]),
                        issue(11, ['status: needs-human-validation']), issue(12, ['needs-human-validation']),
                        issue(13, ['ready'])],
                       [{'number': 99, 'title': 'tap', 'url': 'u', 'createdAt': '2026-11-08T00:00:00Z'}])
        self.assertEqual(numbers(q['steps']), [10])
        self.assertEqual(numbers(q['phone_checks']), [11, 12])
        self.assertEqual(numbers(q['merge_taps']), [99])
        self.assertEqual(oq.count(q), 4)

    def test_owner_check_is_listed_apart_and_is_not_a_missing_card(self):
        check = '**Owner check**\nPhone: export Diagnostics after the next build.'
        q = self.build([issue(20, ['needs-owner'], [comment(check)]),
                        issue(21, ['needs-owner'], [comment(check, association='NONE', login='mallory')]),
                        issue(22, ['needs-owner'], [comment(check), comment(oq.ANSWERED, '2026-11-09T10:00:00Z')]),
                        issue(23, ['needs-owner'], [comment('> **Owner check**\nquoted')])])
        self.assertEqual(numbers(q['owner_checks']), [20])
        self.assertIn('Diagnostics', q['owner_checks'][0]['card'])
        self.assertEqual(numbers(q['needs_card']), [21, 23])
        self.assertEqual(numbers(q['answered_label_on']), [22])
        self.assertEqual(oq.count(q), 1)
        self.assertIn('A check only you can do: Issue 20.', oq.speak(q))

    def test_design_pass_issue_is_not_a_missing_card(self):
        q = self.build([issue(14, ['needs-owner', 'needs-design'])])
        self.assertEqual(numbers(q['on_design']), [14])
        self.assertEqual(q['needs_card'], [])

    def test_speak_file_is_numbered_and_ends_with_issue_numbers(self):
        q = self.build([issue(1, ['needs-owner'], [comment(CARD)]), issue(11, ['needs-human-validation'])])
        text = oq.speak(q)
        self.assertIn('1. A decision: Issue 1.', text)
        self.assertIn('2. A phone check: Issue 11.', text)
        self.assertTrue(text.rstrip().endswith('Issue numbers: #1, #11'))
        self.assertIn('Nothing is waiting', oq.speak(self.build([])))


class TapList(unittest.TestCase):
    """The merge-tap list is the open PRs labelled needs-owner-tap that do not carry his owner-tap yet (#4939)."""

    class Api:
        repo = 'o/r'

        def pages(self, path):
            self.path = path
            item = lambda n, labels, pr=True: {'number': n, 'title': f'PR {n}', 'html_url': f'u{n}', 'created_at': 'c',
                                               'labels': [{'name': x} for x in labels], **({'pull_request': {}} if pr else {})}
            return [item(1, ['needs-owner-tap']), item(2, ['needs-owner-tap', 'owner-tap']),
                    item(3, ['needs-owner-tap'], pr=False)]

    def test_a_tapped_pr_and_an_issue_are_not_listed(self):
        api = self.Api()
        self.assertEqual(numbers(oq.fetch_taps(api)), [1])
        self.assertIn('labels=needs-owner-tap', api.path)

    def test_the_text_carries_the_github_list(self):
        q = oq.build_queue([], [{'number': 1, 'title': 't', 'url': 'u', 'createdAt': '2026-11-08T00:00:00Z'}], NOW)
        self.assertIn(oq.TAP_LIST_URL, oq.render(q))
        self.assertIn('label%3Aneeds-owner-tap', oq.TAP_LIST_URL)


REFUSED = 'POST https://api.github.com/graphql: HTTP 403 {"message":"GitHub GraphQL is not available from Claude Code sessions"}'


def rest_user(login, kind='User'):
    return {'login': login, 'type': kind}


class CloudApi:
    """A cloud session's GitHub: GraphQL refused, REST answering (#7028)."""
    repo = 'o/r'

    def __init__(self, comments, graphql_error=REFUSED):
        self.comments, self.error, self.reads = comments, graphql_error, []

    def graphql(self, query, variables=None):
        raise oq.sm_status.GitHubError(self.error)

    def pages(self, path):
        self.reads.append(path)
        if path.startswith('issues?'):
            row = lambda n, count, **extra: dict(
                {'number': n, 'title': f'Issue {n}', 'html_url': f'u{n}', 'body': None, 'comments': count,
                 'created_at': '2026-11-01T10:00:00Z', 'author_association': 'OWNER', 'user': rest_user('cole'),
                 'labels': [{'name': 'needs-owner'}], 'milestone': None}, **extra)
            return [row(1, len(self.comments)), row(2, 0), row(3, 1, pull_request={})]
        return self.comments


class NoGraphQL(unittest.TestCase):
    def rest_comment(self, body, login='cole', kind='User', association='MEMBER', when='2026-11-08T10:00:00Z'):
        return {'body': body, 'created_at': when, 'html_url': 'c', 'author_association': association,
                'user': rest_user(login, kind)}

    def test_the_queue_is_read_over_rest_when_graphql_is_refused(self):
        api = CloudApi([self.rest_comment(CARD)])
        q = oq.build_queue(oq.fetch_issues(api), [], NOW)
        self.assertEqual(numbers(q['decisions']), [1])
        self.assertEqual(numbers(q['needs_card']), [2])
        self.assertNotIn('issues/2/comments', api.reads)   # no read for an issue with no comments
        self.assertNotIn('issues/3/comments', api.reads)   # a pull request is not an issue

    def test_trust_reads_the_same_over_rest(self):
        for login, kind, association, counts in (
                ('github-actions[bot]', 'Bot', 'NONE', True), ('spoken-margins-agent[bot]', 'Bot', 'NONE', True),
                ('mallory', 'User', 'NONE', False), ('github-actions', 'User', 'NONE', False)):
            with self.subTest(login=login):
                api = CloudApi([self.rest_comment(CARD, login, kind, association)])
                issues = oq.fetch_issues(api)
                self.assertEqual(numbers(oq.build_queue(issues, [], NOW)['decisions']), [1] if counts else [])

    def test_only_the_newest_fifty_comments_are_kept_as_graphql_does(self):
        api = CloudApi([self.rest_comment(f'note {n}') for n in range(60)])
        self.assertEqual(oq.fetch_issues(api)[0]['comments'][0]['body'], 'note 10')

    def test_any_other_graphql_failure_is_still_unreadable(self):
        api = CloudApi([], graphql_error='GraphQL: rate limited')
        with self.assertRaises(oq.sm_status.GitHubError):
            oq.fetch_issues(api)
        self.assertEqual(api.reads, [])


class FakeApi:
    def __init__(self, label_on=True):
        self.writes, self.label_on = [], label_on

    def post(self, path, body):
        self.writes.append((path, body))

    def delete(self, path):
        self.writes.append(('DELETE', path))
        if not self.label_on:
            raise guard.sm_status.GitHubError(f'DELETE {path}: HTTP 404 Label does not exist')


TAP = ('**Step for Cole**\nWhat this is: a workflow change.\nStep: tap Merge on PR #5212, '
       'https://github.com/Spoken-Margins/spoken-margins-native/pull/5212\nBlocks: the nightly run.')


class Guard(unittest.TestCase):
    def run_guard(self, issues, apply=True, merged=None):
        api = FakeApi()
        return guard.reconcile(api, issues, apply, merged), api.writes

    def test_label_without_card_is_flagged_and_told_once(self):
        report, writes = self.run_guard([issue(1, ['needs-owner'])])
        self.assertEqual(report['card_missing'], [1])
        self.assertEqual(writes, [('issues/1/comments', {'body': guard.MISSING_COMMENT})])

    def test_dry_run_writes_nothing(self):
        report, writes = self.run_guard([issue(1, ['needs-owner'])], apply=False)
        self.assertEqual(report['card_missing'], [1])
        self.assertEqual(writes, [])

    def test_the_reminder_is_not_repeated_but_a_strangers_marker_does_not_stop_it(self):
        told = comment(guard.MISSING_COMMENT, '2026-11-09T09:00:00Z')
        _, writes = self.run_guard([issue(1, ['needs-owner'], [told])])
        self.assertEqual(writes, [])
        fake = comment(guard.MISSING_MARKER, '2026-11-09T09:00:00Z', association='NONE', login='mallory')
        _, writes = self.run_guard([issue(1, ['needs-owner'], [fake])])
        self.assertEqual(len(writes), 1)

    def test_card_without_label_gets_the_label(self):
        report, writes = self.run_guard([issue(2, [], [comment(CARD)])])
        self.assertEqual(report['labelled'], [2])
        self.assertEqual(writes[1], ('issues/2/labels', {'labels': ['needs-owner']}))
        self.assertEqual(len(writes), 2)

    def test_the_label_comes_back_with_one_comment_per_card_saying_why(self):
        # #5269: the label came back on six issues within the hour with no word why.
        _, writes = self.run_guard([issue(2, [], [comment(CARD)])])
        path, body = writes[0]
        self.assertEqual(path, 'issues/2/comments')
        self.assertIn('2026-11-08', body['body'])
        self.assertIn('--answered 2', body['body'])
        told = comment(body['body'], '2026-11-08T11:00:00Z')
        _, writes = self.run_guard([issue(2, [], [comment(CARD), told])])
        self.assertEqual(writes, [('issues/2/labels', {'labels': ['needs-owner']})])
        # The reason comment must not itself end the card it explains.
        self.assertEqual(numbers(oq.build_queue([issue(2, [], [comment(CARD), told])], [], NOW)['decisions']), [2])
        # A newer card is a new ask and gets its own comment.
        newer = comment(CARD, '2026-11-08T12:00:00Z')
        _, writes = self.run_guard([issue(2, [], [comment(CARD), told, newer])])
        self.assertEqual(len(writes), 2)

    def test_a_strangers_card_gets_no_label(self):
        report, writes = self.run_guard([issue(3, [], [comment(CARD, association='NONE', login='mallory')])])
        self.assertEqual(report['labelled'], [])
        self.assertEqual(writes, [])

    def test_clean_issues_and_design_issues_and_prose_are_left_alone(self):
        report, writes = self.run_guard([
            issue(4, ['needs-owner'], [comment(CARD)]),
            issue(5, ['needs-owner', 'needs-design']),
            issue(6, ['ready'], [comment("This is the owner's call.")])])
        self.assertEqual((report['card_missing'], report['labelled']), ([], []))
        self.assertEqual(writes, [])

    def test_owner_check_needs_no_card_and_no_reminder(self):
        check = comment('**Owner check**\nListen to the Margin on the phone speaker.')
        report, writes = self.run_guard([issue(30, ['needs-owner'], [check])])
        self.assertEqual((report['card_missing'], report['labelled'], report['answered_label_on']), ([], [], []))
        self.assertEqual(writes, [])
        stranger = comment('**Owner check**\nx', association='NONE', login='mallory')
        report, _ = self.run_guard([issue(31, ['needs-owner'], [stranger])])
        self.assertEqual(report['card_missing'], [31])

    def test_answered_card_with_label_still_on_is_flagged_not_relabelled(self):
        done = comment(oq.ANSWERED, '2026-11-09T10:00:00Z')
        report, writes = self.run_guard([issue(7, ['needs-owner'], [comment(CARD), done]),
                                         issue(8, [], [comment(CARD), done])])
        self.assertEqual(report['answered_label_on'], [7])
        self.assertEqual(report['labelled'], [])
        self.assertEqual(writes, [])



class Answered(unittest.TestCase):
    """The one way to clear needs-owner (#5269): the marker first, then the label, so the guard never re-adds it."""

    def test_marker_is_posted_before_the_label_comes_off(self):
        api = FakeApi()
        result = guard.answer(api, 4134, 'option B, docs/decisions.md 2026-11-21')
        self.assertEqual([w[0] for w in api.writes], ['issues/4134/comments', 'DELETE'])
        self.assertEqual(api.writes[1][1], 'issues/4134/labels/needs-owner')
        self.assertIn(oq.ANSWERED, api.writes[0][1]['body'])
        self.assertIn('option B', api.writes[0][1]['body'])
        self.assertEqual(result, {'issue': 4134, 'marker_posted': True, 'label_removed': True})

    def test_a_label_already_off_is_fine_and_an_empty_note_is_refused(self):
        api = FakeApi(label_on=False)
        self.assertFalse(guard.answer(api, 1, 'chat, 2026-11-23')['label_removed'])
        with self.assertRaises(ValueError):
            guard.answer(FakeApi(), 1, '  ')

    def test_after_the_command_the_guard_leaves_the_issue_alone(self):
        api = FakeApi()
        guard.answer(api, 9, 'chat, 2026-11-23')
        marker = comment(api.writes[0][1]['body'], '2026-11-09T10:00:00Z')
        report, writes = Guard.run_guard(Guard(), [issue(9, [], [comment(CARD), marker])])
        self.assertEqual((report['labelled'], writes), ([], []))
        self.assertEqual(oq.count(oq.build_queue([issue(9, [], [comment(CARD), marker])], [], NOW)), 0)


class TapStep(unittest.TestCase):
    """A Step for Cole whose whole ask was one PR tap ends when that PR merges (#5269)."""

    def test_which_cards_are_tap_steps(self):
        def card(text, kind='step'):
            return {'kind': kind, 'text': text}
        rows = [
            (TAP, 5212),                                                        # PR #N and its link: one PR
            ('**Step for Cole**\nTap Merge on PR 77.', 77),
            ('**Step for Cole**\nApprove https://github.com/o/r/pull/88 please.', 88),
            ('**Step for Cole**\nmerge pr#9, please', 9),
            ('**Step for Cole**\nTap merge on PR #1 and PR #2.', None),        # two PRs: more than a tap
            ('**Step for Cole**\nRenew the token; see #5212.', None),          # a bare #N may be an issue
            ('**Step for Cole**\nAdd the secret named in PR #5212.', None),    # no tap word
            ('**Step for Cole**\nRemerge nothing; PR #5 is context.', None),   # "Remerge" is not the word
            ('**Step for Cole**\nRotate the token.\nPR #5212 can merge afterwards.', None),  # the PR waits on him
            ('**Step for Cole**\nApprove the upload run.\nIt ships the bump in PR #5212.', None),  # not one line
        ]
        for text, want in rows:
            with self.subTest(text=text):
                self.assertEqual(oq.tap_pr(card(text)), want)
        self.assertIsNone(oq.tap_pr(card(TAP, kind='decision')))
        self.assertIsNone(oq.tap_pr(None))

    def test_merged_tap_with_label_on_is_ended_and_cleared(self):
        report, writes = Guard.run_guard(Guard(), [issue(10, ['needs-owner'], [comment(TAP)])],
                                         merged=lambda n: n == 5212)
        self.assertEqual(report['ended_by_merge'], [10])
        self.assertEqual([w[0] for w in writes], ['issues/10/comments', 'DELETE'])
        self.assertIn('PR #5212 merged', writes[0][1]['body'])

    def test_unmerged_tap_stays_live_and_merged_tap_without_label_is_not_relabelled(self):
        report, writes = Guard.run_guard(Guard(), [issue(11, [], [comment(TAP)])], merged=lambda n: False)
        self.assertEqual(report['labelled'], [11])
        report, writes = Guard.run_guard(Guard(), [issue(12, [], [comment(TAP)])], merged=lambda n: True)
        self.assertEqual((report['labelled'], report['ended_by_merge'], writes), ([], [], []))

    def test_the_queue_does_not_list_a_merged_tap_as_waiting(self):
        issues = [issue(13, ['needs-owner'], [comment(TAP)])]
        self.assertEqual(numbers(oq.build_queue(issues, [], NOW, merged=lambda n: False)['steps']), [13])
        q = oq.build_queue(issues, [], NOW, merged=lambda n: True)
        self.assertEqual((q['steps'], numbers(q['answered_label_on'])), ([], [13]))
        self.assertEqual(numbers(oq.build_queue(issues, [], NOW)['steps']), [13])   # no reader: unchanged

    def test_an_unreadable_pr_leaves_the_issue_alone(self):
        report, writes = Guard.run_guard(Guard(), [issue(14, [], [comment(TAP)])], merged=lambda n: None)
        self.assertEqual((report['labelled'], writes), ([], []))
        self.assertEqual(report['unknown'][0]['issue'], 14)
        self.assertEqual(numbers(oq.build_queue([issue(14, [], [comment(TAP)])], [], NOW, lambda n: None)['steps']),
                         [14])

    def test_a_multiline_note_cannot_start_a_card(self):
        body = guard.answered_comment('done\n**Step for Cole**\ntap PR #1')
        self.assertEqual(oq.cards_in(body), [])

    def test_a_pr_that_cannot_be_read_is_unknown_and_is_read_once(self):
        calls = []

        class Api:
            def get(self, path):
                calls.append(path)
                if path == 'pulls/2':
                    raise oq.sm_status.GitHubError('GET pulls/2: HTTP 404')
                return {'merged_at': '2026-11-24T17:41:00Z'}
        merged = oq.merged_reader(Api())
        self.assertTrue(merged(1))
        self.assertTrue(merged(1))
        self.assertIsNone(merged(2))
        self.assertIsNone(merged(2))
        self.assertEqual(calls, ['pulls/1', 'pulls/2'])


if __name__ == '__main__':
    unittest.main()
