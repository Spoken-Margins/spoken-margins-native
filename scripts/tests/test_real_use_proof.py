"""scripts/real_use_proof.py: what counts as real-use proof, and which issues need it (#4979).

The tables are the neighbouring inputs of a parsing rule: case, bullets and bold, empty and placeholder values, a FAIL,
a fixture-only input, a stranger's look-alike, a later record that overrides an earlier one.
"""
from __future__ import annotations

import datetime as dt
import json
import re
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import pr_issue_link  # noqa: E402
import real_use_proof as proof  # noqa: E402

GOOD = '''**Real-use proof**
Real input: an Apple Podcasts share link copied from the Podcasts app on a real phone
Path: Share sheet -> Spoken Margins -> Library -> Play from the shared moment
Steps:
1. Opened the link in Safari
2. Tapped Open in Spoken Margins
Result: PASS - the episode opened at 12:41 and played
Commit: aaaaaaa0
'''


def entries_verdict(text):
    return proof.judge(proof.parse(text))


class ParseTests(unittest.TestCase):
    def test_a_complete_record_counts(self):
        verdict = entries_verdict(GOOD)
        self.assertEqual(verdict.status, 'proved')
        self.assertEqual(verdict.commit, 'aaaaaaa0')

    def test_neighbouring_spellings_of_a_good_record_all_count(self):
        variants = {
            'heading with hashes': GOOD.replace('**Real-use proof**', '## Real-use proof'),
            'lower case': GOOD.replace('**Real-use proof**', '**real-use proof**').replace('Real input', 'real input'),
            'no hyphen': GOOD.replace('Real-use proof', 'Real use proof'),
            'bulleted fields': re.sub(r'^(Real input|Path|Result|Commit)', r'- **\1**', GOOD, flags=re.M).replace('**:', ':'),
            'trailing colon on the heading': GOOD.replace('**Real-use proof**', '**Real-use proof:**'),
            'preceded by other text': 'Some intro.\n\n' + GOOD,
            'indented': GOOD.replace('\nReal input', '\n  Real input'),
            'CRLF': GOOD.replace('\n', '\r\n'),
        }
        for name, text in variants.items():
            with self.subTest(name):
                self.assertEqual(entries_verdict(text).status, 'proved', name)

    def test_a_record_that_fails_its_own_rules_does_not_count(self):
        cases = {
            'no record': ('Looks good to me', 'none', ''),
            'missing steps': (GOOD.replace('Steps:\n1. Opened the link in Safari\n2. Tapped Open in Spoken Margins\n', ''), 'invalid', 'Steps'),
            'missing commit': (GOOD.replace('Commit: aaaaaaa0\n', ''), 'invalid', 'Commit'),
            'empty real input': (GOOD.replace('Real input: an Apple Podcasts share link copied from the Podcasts app on a real phone', 'Real input:'), 'invalid', 'Real input'),
            'placeholder path': (re.sub(r'Path: .*', 'Path: TBD', GOOD), 'invalid', 'Path'),
            'angle placeholder': (re.sub(r'Path: .*', 'Path: <fill in>', GOOD), 'invalid', 'Path'),
            'fixture input': (re.sub(r'Real input: .*', 'Real input: a fixture copy of the page', GOOD), 'invalid', 'fixture'),
            'mock input': (re.sub(r'Real input: .*', 'Real input: Mock episode', GOOD), 'invalid', 'fixture'),
            'FAIL result': (re.sub(r'Result: .*', 'Result: FAIL - it opened the wrong episode', GOOD), 'invalid', 'FAIL'),
            'vague result': (re.sub(r'Result: .*', 'Result: looks fine', GOOD), 'invalid', 'PASS or FAIL'),
            'commit without a hash': (re.sub(r'Commit: .*', 'Commit: latest', GOOD), 'invalid', 'hash'),
            'short hash': (re.sub(r'Commit: .*', 'Commit: abc12', GOOD), 'invalid', 'hash'),
            'heading only': ('**Real-use proof**\n', 'invalid', 'no `'),
        }
        for name, (text, status, mention) in cases.items():
            with self.subTest(name):
                verdict = entries_verdict(text)
                self.assertEqual(verdict.status, status, (name, verdict.problems))
                if mention:
                    self.assertTrue(any(mention in p for p in verdict.problems), (name, verdict.problems))

    def test_fixture_as_part_of_a_real_description_is_not_a_fixture_input(self):
        text = re.sub(r'Real input: .*', 'Real input: my own link, not a fixture, from the Podcasts app', GOOD)
        self.assertEqual(entries_verdict(text).status, 'proved')

    def test_the_test_desk_proof_on_5684_counts(self):
        """The Test Desk's PASS on #5684 read invalid twice: the app text it quoted, "Sent <name> to Spoken Margins.", was
        taken for an unfilled slot, and "Neither is a repo fixture" for a fixture input."""
        text = GOOD
        text = re.sub(r'Real input: .*', 'Real input: two real Hacker Public Radio podcast MP3s (CC BY-SA). Neither is a repo '
                      'fixture. This ran on the Test Desk on a test simulator with a fresh install, not on a real Library.', text)
        text = re.sub(r'Result: .*', 'Result: PASS. Both MP3s arrived as Library items. The share sheet confirms with '
                      '"Sent <name> to Spoken Margins." and the app announces the addition.', text)
        self.assertEqual(entries_verdict(text).status, 'proved', entries_verdict(text).problems)

    def test_negation_and_quotes_have_neighbours_that_still_fail(self):
        good = {
            'neither': 'Real input: neither file is a fixture',
            'nor': 'Real input: my own MP3, nor is it a sample',
            'none of': 'Real input: none of these are fixtures; real downloads',
            "aren't": "Real input: real episodes, they aren't fixtures",
            'curly quotes': 'Result: PASS - the sheet read \u201cSent <name> to Spoken Margins.\u201d',
            'backticks': 'Result: PASS - the banner read `Added <title>`',
        }
        bad = {
            'bare fixture': 'Real input: a fixture MP3',
            'negation too far back': 'Real input: neither of the two real phones I own was used; a fixture MP3 instead',
            'slot outside quotes': 'Result: PASS - "Sent it" then <what you observed>',
            'unclosed quote': 'Result: PASS - "<what you observed>',
            'slot in path': 'Path: <every hop>',
        }
        for name, line in good.items():
            field = line.split(':', 1)[0]
            with self.subTest(name):
                text = re.sub(rf'^{field}:.*$', line, GOOD, flags=re.M)
                self.assertEqual(entries_verdict(text).status, 'proved', (name, entries_verdict(text).problems))
        for name, line in bad.items():
            field = line.split(':', 1)[0]
            with self.subTest(name):
                text = re.sub(rf'^{field}:.*$', line, GOOD, flags=re.M)
                self.assertEqual(entries_verdict(text).status, 'invalid', name)

    def test_the_newest_record_decides(self):
        fail = GOOD.replace('PASS - the episode opened at 12:41 and played', 'FAIL - opened nothing')
        waiver = 'Real-use proof waived: internal tooling with no listener surface'
        self.assertEqual(entries_verdict(GOOD + '\n' + fail).status, 'invalid')
        self.assertEqual(entries_verdict(fail + '\n' + GOOD).status, 'proved')
        self.assertEqual(entries_verdict(fail + '\n' + waiver).status, 'waived')
        self.assertEqual(entries_verdict(waiver + '\n' + fail).status, 'invalid')

    def test_waivers_need_a_reason(self):
        good = ('Real-use proof waived: docs only change, nothing a listener sees',
                '**Real-use proof waived**: a docs-only change, no listener sees it',
                'real-use proof not needed - build script, no listener surface',
                'real use proof waived - test harness only change')
        for text in good:
            with self.subTest(text):
                self.assertEqual(entries_verdict(text).status, 'waived', text)
        for text in ('Real-use proof waived', 'Real-use proof waived:', 'Real-use proof waived: n/a', 'Real-use proof waived: skip it',
                     'I have not Real-use proof waived: because', 'Real-use proof waived: n/a n/a n/a',
                     '> Real-use proof waived: test harness only change', 'Real-use proof waived: ok ok ok ok ok'):
            with self.subTest(text):
                self.assertFalse(entries_verdict(text).ok, text)

    def test_the_unchanged_template_and_cheap_wording_do_not_count(self):
        template = GOOD
        for field, value in (('Real input', '<the real link, file or screen>'), ('Path', '<every hop>'),
                             ('Steps', '<what you did>'), ('Result', 'PASS - <what you observed>')):
            template = re.sub(rf'^{field}:.*$', f'{field}: {value}', template, flags=re.M)
        self.assertEqual(entries_verdict(template).status, 'invalid')
        cases = {
            'fixtures path': re.sub(r'Real input: .*', 'Real input: tests/fixtures/x.html', GOOD),
            'hand-written': re.sub(r'Real input: .*', 'Real input: hand-written HTML of the page', GOOD),
            'a recorded fixture': re.sub(r'Real input: .*', 'Real input: a recorded fixture', GOOD),
            'sample link': re.sub(r'Real input: .*', 'Real input: sample link', GOOD),
            'bullet fixture': re.sub(r'Real input: .*', 'Real input: - fixture', GOOD),
            'pass but': re.sub(r'Result: .*', 'Result: PASS but the link still fails', GOOD),
            'pass-through': re.sub(r'Result: .*', 'Result: pass-through failed', GOOD),
            'hash second': re.sub(r'Commit: .*', 'Commit: ran on aaaaaaa0', GOOD),
        }
        for name, text in cases.items():
            with self.subTest(name):
                self.assertFalse(entries_verdict(text).ok, name)
        negated = re.sub(r'Real input: .*', 'Real input: my own link, not a sample or a fixture, from the Podcasts app', GOOD)
        self.assertEqual(entries_verdict(negated).status, 'proved')
        self.assertEqual(entries_verdict(re.sub(r'Commit: .*', 'Commit: main aaaaaaa0', GOOD)).status, 'proved')

    def test_records_in_code_fences_quotes_and_html_comments_are_not_claims(self):
        for name, text in (('fence', '```\n' + GOOD + '```\n'), ('tilde fence', '~~~\n' + GOOD + '~~~\n'),
                           ('quote', ''.join('> ' + line + '\n' for line in GOOD.splitlines())),
                           ('comment', '<!--\n' + GOOD + '-->\n')):
            with self.subTest(name):
                self.assertEqual(entries_verdict(text).status, 'none', name)
        quoted_pass_after_fail = re.sub(r'PASS - .*', 'FAIL - broke', GOOD) + '\n' + ''.join('> ' + l + '\n' for l in GOOD.splitlines())
        self.assertEqual(entries_verdict(quoted_pass_after_fail).status, 'invalid')

    def test_prose_after_a_record_does_not_leak_into_it(self):
        cases = {
            'bold pseudo-heading': GOOD + '\n**How you checked it**\nResult: FAIL in the old build\nCommit: nothing\n',
            'paragraph after a blank line': GOOD + '\nThe run was fine, but the old build fails.\nIssue: 99 times\n',
        }
        for name, text in cases.items():
            with self.subTest(name):
                verdict = entries_verdict(text)
                self.assertEqual(verdict.status, 'proved', (name, verdict.problems))
        self.assertNotIn('but the old build', proof.parse(cases['paragraph after a blank line'])[0].fields['result'])
        listed = GOOD.replace('2. Tapped Open in Spoken Margins\n', '\n2. Tapped Open in Spoken Margins\n')
        self.assertIn('Tapped Open', proof.parse(listed)[0].fields['steps'])   # a numbered list may have blank lines

    def test_a_repeated_field_in_one_record_is_held(self):
        # A PASS then a later FAIL line under one header: which one counts is unclear, so it does not pass.
        for text in (GOOD + 'Result: FAIL - regressed on aaaaaaa0\n', GOOD + 'Commit: bbbbbbb0\n'):
            verdict = entries_verdict(text)
            self.assertEqual(verdict.status, 'invalid')
            self.assertTrue(any('appears twice' in p for p in verdict.problems), verdict.problems)
        # A new header starts a new record: the later record decides.
        self.assertEqual(entries_verdict(GOOD + '\n**Real-use proof**\n' + GOOD.split('\n', 1)[1]).status, 'proved')

    def test_the_owner_pass_comment_from_the_phone_plan_is_a_proof(self):
        pass_comment = 'Owner PASS on phone pass 2026-11-23, build abc1234.\nThe link opened at the right moment.'
        self.assertEqual(entries_verdict(pass_comment).status, 'proved')
        fail = GOOD.replace('PASS - the episode opened at 12:41 and played', 'FAIL - broke again')
        self.assertEqual(entries_verdict(pass_comment + '\n' + fail).status, 'invalid')
        self.assertEqual(entries_verdict(fail + '\n' + pass_comment).status, 'proved')
        self.assertEqual(entries_verdict('Owner PASS on a pass of mine').status, 'none')

    def test_a_record_ends_at_the_next_heading(self):
        text = GOOD + '\n## Notes\nPath: somewhere else\nResult: FAIL\n'
        self.assertEqual(entries_verdict(text).status, 'proved')


class IssueRuleTests(unittest.TestCase):
    def test_which_issues_are_listener_facing(self):
        table = [
            (['area: pass it on'], True), (['area: get it in', 'bug'], True), (['area: hear it well'], True),
            (['area: answer it'], True), (['area: housekeeping'], True), (['bug'], True),
            # No area label: a person's report is a listener's, a script's pipeline alarm is not.
            ([], False), (['regression'], False), (['bug', 'regression'], True), (['found-on-phone'], True),
            (['owner-asked'], True), (['priority'], True), (['ready'], False),
            (['area: groundwork'], False), (['Area: Groundwork', 'bug'], False),
            (['area: groundwork', 'area: pass it on'], True),
        ]
        for labels, expected in table:
            with self.subTest(labels=labels):
                self.assertIs(proof.listener_facing([{'name': n} for n in labels]), expected)
                self.assertIs(proof.listener_facing(labels), expected)

    def test_closing_keywords_match_pr_issue_link_and_other_repositories_do_not_count(self):
        # The same keyword list as pr_issue_link.CLOSING, so the two readings of a PR body cannot drift.
        keywords = re.match(r'\\b\(\?:(.*?)\)\[ \\t\]', pr_issue_link.CLOSING.pattern).group(1)
        self.assertEqual(keywords, 'close[sd]?|fix(?:e[sd])?|resolve[sd]?')
        repo = 'Spoken-Margins/spoken-margins-native'
        table = [
            ('Closes #12', [12]), ('closes #12', [12]), ('Fixes: #12', [12]), ('resolved #12', [12]), ('Closes  #12', [12]),
            ('Part of #12', []), ('Closes nothing', []), ('closest #12', []), ('Closes #9', []),
            ('Closes https://github.com/Spoken-Margins/spoken-margins-native/issues/14', [14]),
            ('Closes https://github.com/other/repo/issues/14', []),
            ('Closes Spoken-Margins/spoken-margins-native#15', [15]), ('Closes other/repo#15', []),
            ('Closes #12\nFixes #13\nCloses #12', [12, 13]), ('', []), (None, []),
            ('`Closes #12`', []), ('```\nCloses #12\n```', []), ('> Closes #12', []), ('<!-- Closes #12 -->', []),
            ('Closes #12 and `Closes #13`', [12]), ('Closes #12\r\nCloses #13', [12, 13]),
        ]
        for body, expected in table:
            with self.subTest(body=body):
                self.assertEqual(proof.closing_issues(body, 9, repo), expected)

    def test_exempt_paths_are_notes_and_tests_only(self):
        for path in ('README.md', 'docs/x.png', 'ops/notes.md', 'App/SpokenMarginsAppTests/N.md', 'Packages/SessionKit/Tests/SessionKitTests/A.swift', 'scripts/tests/t.py',
                     'App/SpokenMarginsAppUITests/J.swift'):
            self.assertTrue(proof.exempt_path(path), path)
        for path in ('App/SpokenMarginsApp/Resources/ValidationChecklist.md', 'Contracts/docs/recovery-mvp.md', 'latests/x.py',
                     'App/SpokenMarginsApp/Sources/A.swift', 'web/share.js', 'scripts/tool.py', 'testsupport.swift',
                     'Packages/SessionKit/Sources/SessionKitSharing/A.swift'):
            self.assertFalse(proof.exempt_path(path), path)

    def test_staleness(self):
        own = ['a' * 40, 'b' * 40]
        after = lambda commit: ['docs/x.md', 'scripts/tests/t.py']   # noqa: E731
        self.assertIsNone(proof.stale_after('aaaaaaa', own, after))
        self.assertIn('not one of this PR', proof.stale_after('ccccccc', own, after))
        code = lambda commit: ['web/share.js', 'docs/x.md']          # noqa: E731
        self.assertIn('`web/share.js`', proof.stale_after('AAAAAAA', own, code))


class FakeApi:
    repo = 'o/r'

    def __init__(self, issues, comments=None, timelines=None):
        self._issues, self._comments, self._timelines = issues, comments or {}, timelines or {}

    def issue_timeline(self, number):
        return self._timelines.get(number, [])

    def issue(self, number):
        return self._issues[number]

    def issue_comments(self, number):
        return self._comments.get(number, [])


def comment(body, when='2026-11-22T10:00:00Z', association='OWNER'):
    return {'body': body, 'created_at': when, 'author_association': association, 'user': {'login': 'x'}}


def pull(body, association='OWNER'):
    return {'body': body, 'created_at': '2026-11-22T09:00:00Z', 'author_association': association, 'user': {'login': 'x'}}


class PrBlockerTests(unittest.TestCase):
    def blockers(self, body, issues, comments=(), issue_comments=None, association='OWNER', own=('aaaaaaa0' + 'b' * 32,), after=()):
        api = FakeApi(issues, issue_comments)
        return proof.pr_blockers(api, 9, pull(body, association), list(comments), lambda: list(own), lambda c: list(after))

    LISTENER = {4783: {'labels': [{'name': 'area: pass it on'}]}}

    def test_closing_a_listener_issue_without_proof_is_held_with_the_way_out(self):
        reasons = self.blockers('Closes #4783', self.LISTENER)
        self.assertEqual(len(reasons), 1)
        for text in ('`Closes #4783`', 'area: pass it on', 'none is recorded', '`Part of #4783`', 'Real-use proof waived'):
            self.assertIn(text, reasons[0])

    def test_proof_in_the_pr_body_a_pr_comment_or_the_issue_each_lifts_the_hold(self):
        self.assertEqual(self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER), [])
        self.assertEqual(self.blockers('Closes #4783', self.LISTENER, comments=[comment(GOOD)]), [])
        self.assertEqual(self.blockers('Closes #4783', self.LISTENER, issue_comments={4783: [comment(GOOD)]}), [])

    def test_a_waiver_lifts_it_and_a_later_fail_on_the_issue_puts_it_back(self):
        waiver = 'Real-use proof waived: build tooling with no listener surface'
        self.assertEqual(self.blockers('Closes #4783\n\n' + waiver, self.LISTENER), [])
        fail = comment(GOOD.replace('PASS - the episode opened at 12:41 and played', 'FAIL - nothing played'), '2026-11-22T12:00:00Z')
        reasons = self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER, issue_comments={4783: [fail]})
        self.assertEqual(len(reasons), 1)
        self.assertIn('Result is FAIL', reasons[0])

    def test_part_of_groundwork_and_a_strangers_text_are_handled(self):
        self.assertEqual(self.blockers('Part of #4783', self.LISTENER), [])
        groundwork = {4979: {'labels': [{'name': 'area: groundwork'}, {'name': 'bug'}]}}
        self.assertEqual(self.blockers('Closes #4979', groundwork), [])
        # The "Main T3 failed" alarm (label `regression`, no area) and "Merging has stalled" (no labels): a test-fix PR may close them.
        alarms = {7: {'labels': [{'name': 'regression'}]}, 8: {'labels': []}}
        self.assertEqual(self.blockers('Closes #7\nCloses #8', alarms), [])
        # A stranger's PR body and the comments the lane does not trust (filtered before they get here) carry no weight.
        self.assertEqual(len(self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER, association='CONTRIBUTOR')), 1)
        self.assertEqual(self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER, association='COLLABORATOR'), [])

    def test_a_pr_named_as_the_target_is_skipped_and_two_issues_are_judged_separately(self):
        issues = {**self.LISTENER, 4784: {'labels': [{'name': 'area: get it in'}]}, 5: {'labels': [], 'pull_request': {}}}
        both = GOOD + 'Issue: #4783 #4784\n'
        self.assertEqual(self.blockers('Closes #4783\nCloses #4784\nCloses #5\n\n' + both, issues), [])
        # One run on the PR can't stand in for two issues unless it says it covers both; an Issue line names which.
        self.assertEqual(len(self.blockers('Closes #4783\nCloses #4784\n\n' + GOOD, issues)), 2)
        one = self.blockers('Closes #4783\nCloses #4784\n\n' + GOOD + 'Issue: #4783\n', issues)
        self.assertEqual(len(one), 1)
        self.assertIn('#4784', one[0])
        self.assertEqual(len(self.blockers('Closes #4783\n\n' + GOOD + 'Issue: #4999\n', issues)), 1)
        reasons = self.blockers('Closes #4783\nCloses #4784', issues, issue_comments={4783: [comment(GOOD)]})
        self.assertEqual(len(reasons), 1)
        self.assertIn('#4784', reasons[0])

    def test_proof_goes_stale_when_the_pr_changes_listener_code_after_it(self):
        reasons = self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER,
                                after=['App/SpokenMarginsApp/Sources/A.swift'])
        self.assertEqual(len(reasons), 1)
        self.assertIn('run it again on the head', reasons[0])
        self.assertEqual(self.blockers('Closes #4783\n\n' + GOOD, self.LISTENER,
                                       after=['docs/a.md']), [])


class ParkedTests(unittest.TestCase):
    def test_a_repro_attempt_or_an_owner_check_counts_and_other_comments_do_not(self):
        good = '**Repro attempt**\nTried: opened a real share link in Chrome and the simulator\nResult: not reproduced; the link needs his phone\n'
        table = [
            ([], False), ([comment('needs his phone')], False), ([comment(good)], True),
            ([comment(good, association='NONE')], False),
            ([comment('**Owner check**\nOpen the build and tap Play')], True),
            ([comment('Owner check: none. Leave this off the owner\'s plans.')], False),
            ([comment('Owner check not needed')], False),
            ([comment('**Repro attempt**\nTried:\nResult: n/a')], False),
            ([comment('**Repro attempt**\nTried: opened it\n')], False),
        ]
        for comments, expected in table:
            with self.subTest(comments=comments):
                self.assertIs(proof.repro_attempted(comments), expected)


class SweepTests(unittest.TestCase):
    class Gh:
        repo = 'o/r'

        def __init__(self, issues, comments, timeline=None, pulls=None):
            self.issues, self.comments, self.timeline, self.pulls, self.writes = issues, comments, timeline or {}, pulls or {}, []

        def api(self, path, paginate=False, method='GET', fields=None):
            if method != 'GET':
                self.writes.append((method, path, fields))
                return {}
            if path.startswith('issues?state=closed'):
                return self.issues
            m = re.match(r'issues/(\d+)/timeline', path)
            if m:
                return self.timeline.get(int(m.group(1)), [])
            m = re.match(r'commits/(\w+)$', path)
            if m:
                return getattr(self, 'commits', {}).get(m.group(1), {})
            m = re.match(r'pulls/(\d+)$', path)
            if m:
                return getattr(self, 'pull_by_number', {}).get(int(m.group(1)), {})
            m = re.match(r'commits/(\w+)/pulls', path)
            if m:
                return self.pulls.get(m.group(1), [])
            m = re.match(r'issues/(\d+)/comments', path)
            return self.comments.get(int(m.group(1)), [])

        def issue_comments(self, number):
            return [c for c in self.comments.get(number, []) if c['author_association'] == 'OWNER']

    def closed(self, number, labels=('area: pass it on',), reason='completed', when='2026-11-23T12:00:00Z', **extra):
        return {'number': number, 'title': f'issue {number}', 'state_reason': reason, 'closed_at': when,
                'labels': [{'name': n} for n in labels], **extra}

    def run_sweep(self, gh, apply=False):
        now = dt.datetime(2026, 12, 1, tzinfo=dt.timezone.utc)
        return proof.sweep(gh, dt.datetime(2026, 11, 1, tzinfo=dt.timezone.utc), apply, now=now)

    def test_a_listener_issue_closed_without_proof_is_reopened_once_with_a_comment(self):
        gh = self.Gh([self.closed(1)], {})
        report = self.run_sweep(gh, apply=True)
        self.assertEqual(report['reopened'], [1])
        methods = [(m, p) for m, p, _ in gh.writes]
        self.assertEqual(methods, [('PATCH', 'issues/1'), ('POST', 'issues/1/comments')])
        self.assertIn(proof.MARKER, gh.writes[1][2]['body'])
        self.assertEqual(self.run_sweep(self.Gh([self.closed(1)], {}))['flagged'][0]['issue'], 1)   # dry run writes nothing

    def test_what_the_sweep_leaves_alone(self):
        issues = [
            self.closed(2, labels=('area: groundwork',)),
            self.closed(3, reason='not_planned'), self.closed(4, reason='duplicate'),
            self.closed(5, when='2026-11-22T12:00:00Z'),           # closed before the owner's call
            self.closed(6, pull_request={}),                       # a PR
            self.closed(7),                                        # proof on the issue
            self.closed(8),                                        # waived on the issue
        ]
        comments = {7: [comment(GOOD)], 8: [comment('Real-use proof waived: build script with no listener surface')]}
        gh = self.Gh(issues, comments)
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['waived'], report['flagged'], gh.writes), (1, 1, [], []))

    def test_proof_in_the_closing_prs_body_counts(self):
        gh = self.Gh([self.closed(9)], {}, timeline={9: [{'event': 'closed', 'commit_id': 'deadbee'}]},
                     pulls={'deadbee': [{'number': 30, 'body': 'Closes #9\n\n' + GOOD, 'created_at': '2026-11-22T09:00:00Z',
                                         'author_association': 'OWNER', 'user': {'login': 'x'}}]})
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['flagged'], gh.writes), (1, [], []))

    def test_grace_period_a_pr_that_names_another_issue_and_a_second_closure(self):
        recent = '2026-11-30T23:50:00Z'   # ten minutes before the test's "now": the proof may be a minute behind
        gh = self.Gh([self.closed(11, when=recent)], {})
        self.assertEqual(self.run_sweep(gh, apply=True)['flagged'], [])
        # The PR of the closing commit has a proof whose Issue line names another issue: it is not this issue's.
        gh = self.Gh([self.closed(12)], {}, timeline={12: [{'event': 'closed', 'commit_id': 'deadbee'}]},
                     pulls={'deadbee': [{'number': 31, 'body': 'Closes #99\n\n' + GOOD + 'Issue: #99\n', 'created_at': '2026-11-22T09:00:00Z',
                                         'author_association': 'OWNER', 'user': {'login': 'x'}}]})
        self.assertEqual(len(self.run_sweep(gh)['flagged']), 1)
        # Reopened once already (the sweep's marker is on the issue) and closed again by hand: left closed.
        gh = self.Gh([self.closed(13)], {13: [comment(proof.MARKER + '\nReopened')]})
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['again'], report['reopened'], gh.writes), ([13], [], []))

    def test_the_phone_plans_owner_pass_close_comment_is_not_reopened(self):
        gh = self.Gh([self.closed(16)], {16: [comment('Owner PASS on phone pass 2026-11-23, build abc1234.\nPlayed fine.')]})
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['flagged'], gh.writes), (1, [], []))

    def test_a_hand_close_with_proof_on_a_part_of_pr_passes_the_gate_and_the_sweep_alike(self):
        part_of = {'number': 34, 'merged_at': '2026-11-22T10:00:00Z', 'body': 'Part of #17', 'created_at': '2026-11-22T09:00:00Z',
                   'author_association': 'OWNER', 'user': {'login': 'x'}}
        proof_comment = comment(GOOD, '2026-11-22T11:00:00Z')
        gh = self.Gh([self.closed(17)], {34: [proof_comment]}, timeline={17: [
            {'event': 'closed', 'commit_id': None},
            {'event': 'cross-referenced', 'source': {'issue': {'number': 34, 'pull_request': {}, 'repository': {'full_name': 'o/r'}}}}]})
        gh.pull_by_number = {34: part_of}
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['flagged'], gh.writes), (1, [], []))
        # The same two sources, read the way `--issue 17 --pr 34` reads them, agree.
        items = proof.issue_items([]) + proof.timed_items(part_of, [proof_comment])
        self.assertTrue(proof.judge(proof.entries_for(items, 17)).ok)

    def test_a_cross_reference_from_another_repository_or_a_non_pr_is_skipped_not_an_error(self):
        gh = self.Gh([self.closed(18)], {}, timeline={18: [
            {'event': 'closed', 'commit_id': None},
            {'event': 'cross-referenced', 'source': {'issue': {'number': 5, 'pull_request': {}, 'repository': {'full_name': 'o/ops-private'}}}},
            {'event': 'cross-referenced', 'source': {'issue': {'number': 6, 'pull_request': {}, 'repository': {'full_name': 'o/r'}}}}]})
        orig = gh.api
        def api(path, paginate=False, method='GET', fields=None):
            if path == 'pulls/6':
                raise RuntimeError('404')
            return orig(path, paginate, method, fields)
        gh.api = api
        report = self.run_sweep(gh)
        self.assertEqual((len(report['flagged']), report['unknown']), (1, []))

    def merged_pr(self, number, body, comments=()):
        return {'number': number, 'merged_at': '2026-11-22T10:00:00Z', 'body': body, 'created_at': '2026-11-22T09:00:00Z',
                'author_association': 'OWNER', 'user': {'login': 'x'}}

    def xref(self, number):
        return {'event': 'cross-referenced', 'source': {'issue': {'number': number, 'pull_request': {}, 'repository': {'full_name': 'o/r'}}}}

    def test_a_pr_body_edited_after_the_reopening_counts_though_the_pr_was_opened_before_it(self):
        # The audit's scenario: PR opened T0, issue reopened T1, proof edited into the body, merged T2. Merge policy and
        # the sweep read it through the same verdict_for, so both accept it.
        pr = {**self.merged_pr(40, 'Closes #22\n\n' + GOOD), 'created_at': '2026-11-23T08:00:00Z', 'merged_at': '2026-11-25T10:00:00Z'}
        reopened = {'event': 'reopened', 'created_at': '2026-11-24T08:00:00Z'}
        gh = self.Gh([self.closed(22, when='2026-11-25T10:01:00Z')], {}, timeline={22: [reopened, {'event': 'closed', 'commit_id': 'deadbee'}]},
                     pulls={'deadbee': [pr]})
        self.assertEqual(self.run_sweep(gh)['proved'], 1)
        api = FakeApi({22: {'labels': [{'name': 'area: pass it on'}]}}, timelines={22: [reopened]})
        unmerged = {**pr, 'merged_at': None}
        self.assertEqual(proof.pr_blockers(api, 40, unmerged, [], lambda: ['aaaaaaa0' + 'b' * 32], lambda c: []), [])

    def test_an_issue_side_waiver_or_proof_from_before_a_reopening_does_not_clear_a_new_closing_pr(self):
        reopened = {'event': 'reopened', 'created_at': '2026-11-24T08:00:00Z'}
        old_waiver = comment('Real-use proof waived: copy change only, no listener audio', '2026-11-23T08:00:00Z')
        old_proof = comment(GOOD, '2026-11-23T08:00:00Z')
        for old in (old_waiver, old_proof):
            api = FakeApi({4783: {'labels': [{'name': 'area: pass it on'}]}}, {4783: [old]}, timelines={4783: [reopened]})
            reasons = proof.pr_blockers(api, 9, pull('Closes #4783'), [], lambda: ['aaaaaaa0' + 'b' * 32], lambda c: [])
            self.assertEqual(len(reasons), 1, old['body'][:30])
        # Without the reopening the same waiver stands.
        api = FakeApi({4783: {'labels': [{'name': 'area: pass it on'}]}}, {4783: [old_waiver]})
        self.assertEqual(proof.pr_blockers(api, 9, pull('Closes #4783'), [], lambda: ['aaaaaaa0' + 'b' * 32], lambda c: []), [])

    def test_a_pr_that_only_mentions_the_issue_speaks_for_nothing(self):
        # Scenario A: a Part-of PR's waiver (a fixture harness) must not excuse a hand close.
        waiver = 'Real-use proof waived: fixture harness only, no listener surface'
        for body in ('Part of #19\n\n' + waiver, 'See #19 for context.\n\n' + waiver, 'Follow-up to #19\n\n' + GOOD):
            with self.subTest(body=body[:30]):
                gh = self.Gh([self.closed(19)], {}, timeline={19: [{'event': 'closed', 'commit_id': None}, self.xref(35)]})
                gh.pull_by_number = {35: self.merged_pr(35, body)}
                self.assertEqual(len(self.run_sweep(gh)['flagged']), 1, body)
        # Scenario B: a proof for another issue, in a PR that closes that other issue and mentions this one.
        gh = self.Gh([self.closed(19)], {}, timeline={19: [{'event': 'closed', 'commit_id': None}, self.xref(36)]})
        gh.pull_by_number = {36: self.merged_pr(36, 'Closes #4790, follow-up to #19\n\n' + GOOD + 'Issue: #4790\n')}
        self.assertEqual(len(self.run_sweep(gh)['flagged']), 1)
        # A Part-of PR's proof does count; its waiver does not; a closing PR's waiver does.
        gh = self.Gh([self.closed(19)], {}, timeline={19: [{'event': 'closed', 'commit_id': None}, self.xref(37)]})
        gh.pull_by_number = {37: self.merged_pr(37, 'Part of #19\n\n' + GOOD)}
        self.assertEqual(self.run_sweep(gh)['proved'], 1)
        gh = self.Gh([self.closed(19)], {}, timeline={19: [{'event': 'closed', 'commit_id': None}, self.xref(38)]})
        gh.pull_by_number = {38: self.merged_pr(38, 'Closes #19\n\nReal-use proof waived: tooling only, no listener surface')}
        self.assertEqual(self.run_sweep(gh)['waived'], 1)

    def test_an_owner_pass_before_the_issue_was_reopened_proves_nothing_now(self):
        old_pass = comment('Owner PASS on phone pass 2026-11-23, build abc1234.', '2026-11-23T08:00:00Z')
        reopened = {'event': 'reopened', 'created_at': '2026-11-24T08:00:00Z'}
        gh = self.Gh([self.closed(20, when='2026-11-25T12:00:00Z')], {20: [old_pass]}, timeline={20: [reopened, {'event': 'closed', 'commit_id': None}]})
        self.assertEqual(len(self.run_sweep(gh)['flagged']), 1)
        fresh = comment('Owner PASS on phone pass 2026-11-25, build def5678.', '2026-11-25T09:00:00Z')
        gh = self.Gh([self.closed(20, when='2026-11-25T12:00:00Z')], {20: [old_pass, fresh]}, timeline={20: [reopened]})
        self.assertEqual(self.run_sweep(gh)['proved'], 1)
        # Never reopened: the pass stands.
        gh = self.Gh([self.closed(21)], {21: [old_pass]})
        self.assertEqual(self.run_sweep(gh)['proved'], 1)

    def test_a_pr_closing_a_listener_issue_is_not_cleared_by_an_owner_pass(self):
        api = FakeApi({4783: {'labels': [{'name': 'area: pass it on'}]}},
                      {4783: [comment('Owner PASS on phone pass 2026-11-24, build abc1234.')]})
        reasons = proof.pr_blockers(api, 9, pull('Closes #4783'), [], lambda: ['aaaaaaa0' + 'b' * 32], lambda c: [])
        self.assertEqual(len(reasons), 1)
        pass_in_pr = proof.pr_blockers(api, 9, pull('Closes #4783\n\nOwner PASS on phone pass x, build y'), [],
                                       lambda: ['aaaaaaa0' + 'b' * 32], lambda c: [])
        self.assertEqual(len(pass_in_pr), 1)

    def test_a_pr_whose_body_says_part_of_but_whose_commit_says_closes_still_counts(self):
        # merge policy reads body plus commit messages; the sweep reads the same text, or it would reopen what merge policy passed.
        gh = self.Gh([self.closed(14)], {}, timeline={14: [{'event': 'closed', 'commit_id': 'deadbee'}]},
                     pulls={'deadbee': [{'number': 32, 'body': 'Part of #14\n\n' + GOOD, 'created_at': '2026-11-22T09:00:00Z',
                                         'author_association': 'OWNER', 'user': {'login': 'x'}}]})
        gh.commits = {'deadbee': {'commit': {'message': 'Fix it\n\nCloses #14'}}}
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['flagged'], gh.writes), (1, [], []))

    def test_the_closing_pr_is_found_by_the_timeline_when_the_closed_event_has_no_commit(self):
        gh = self.Gh([self.closed(15)], {}, timeline={15: [
            {'event': 'closed', 'commit_id': None},
            {'event': 'cross-referenced', 'source': {'issue': {'number': 33, 'pull_request': {}}}}]})
        gh.pull_by_number = {33: {'number': 33, 'merged_at': '2026-11-22T10:00:00Z', 'body': 'Closes #15\n\n' + GOOD,
                                  'created_at': '2026-11-22T09:00:00Z', 'author_association': 'OWNER', 'user': {'login': 'x'}}}
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['proved'], report['flagged']), (1, []))

    def test_a_read_failure_is_reported_and_reopens_nothing(self):
        gh = self.Gh([self.closed(10)], {})
        gh.api_orig = gh.api
        def broken(path, paginate=False, method='GET', fields=None):
            if path.startswith('issues/10/timeline'):
                raise RuntimeError('boom')
            return gh.api_orig(path, paginate, method, fields)
        gh.api = broken
        report = self.run_sweep(gh, apply=True)
        self.assertEqual((report['reopened'], len(report['unknown'])), ([], 1))


class SampleViewAndSweepReopenTests(unittest.TestCase):
    """#7063: #6988's title names the sample late, and the sweep's own reopening must not discard the record."""

    REAL = 'the app\'s bundled sample paper ("Ten simple rules"), then the live Wikipedia article "Geneva drive".'

    def test_title_table(self):
        rows = {
            'the #6988 title': ('The app froze while scrolling the sample paper\'s Timeline', False),
            'curly apostrophe': ('The app hung while scrolling the sample paper\u2019s Margins', False),
            'replaced by the sample': ('My PDF import is replaced by the sample paper', True),
            'the listener\'s own link': ('My link opens the sample paper\'s Timeline', True),
            'instead': ('A PDF shows the sample paper\'s Timeline instead', True),
            'the sample\'s something else': ('A PDF gets the sample paper\'s figures', True),
            'the other sample': ('Freeze on the sample page\'s Timeline', True),
            'more after the view': ('The app froze when playing the sample paper\'s player instead of my PDF', True),
            'importing a PDF': ('Importing a PDF opens the sample paper\'s Timeline', True),
            'a shared link': ('A shared link plays in the sample paper\'s player', True),
            'from Files': ('PDF from Files shows the sample paper\'s Margins', True),
            'the app froze on a PDF first': ('The app froze while importing a PDF over the sample paper\'s Timeline', True),
        }
        for name, (title, held) in rows.items():
            with self.subTest(name):
                self.assertEqual(proof._fixture_problem(self.REAL, frozenset(), title), held)

    def verdict(self, events, extra=(), record=GOOD):
        comments = [comment(record, '2026-12-27T19:12:00Z'), *extra]
        return proof.verdict_for(1, comments, [], events).status

    def test_a_record_from_before_the_sweeps_own_reopening_still_counts(self):
        reopened = {'event': 'reopened', 'created_at': '2026-12-27T21:24:00Z'}
        sweeps = comment(proof.MARKER + '\nReopened: ...', '2026-12-27T21:24:01Z')
        self.assertEqual(self.verdict([reopened], [sweeps]), 'proved')
        # A person's reopening (no sweep comment, or one from another time, or one that only quotes the marker) ends it.
        self.assertEqual(self.verdict([reopened]), 'none')
        later = {'event': 'reopened', 'created_at': '2026-12-28T09:00:00Z'}
        self.assertEqual(self.verdict([reopened, later], [sweeps]), 'none')
        quoted = comment('It broke again. `' + proof.MARKER + '`', '2026-12-27T21:24:01Z')
        self.assertEqual(self.verdict([reopened], [quoted]), 'none')

    def test_a_bad_record_stays_bad_after_the_sweeps_reopening(self):
        record = re.sub(r'Real input: .*', 'Real input: a fixture', GOOD)
        reopened = {'event': 'reopened', 'created_at': '2026-12-27T21:24:00Z'}
        sweeps = comment(proof.MARKER, '2026-12-27T21:24:01Z')
        self.assertEqual(self.verdict([reopened], [sweeps], record), 'invalid')




class ShippedSampleTests(unittest.TestCase):
    """#6998: the sample paper's own issue (#6902) can be proved on the sample paper; nothing else can."""

    TITLE = 'The sample paper\'s Timeline opens with a junk "Table" made from the "Check for updates" badge'
    DESK = 'the app\'s own sample paper, "Ten simple rules for reading a scientific paper".'

    def test_table(self):
        page = 'The sample page does nothing when shared from Safari'
        rows = {
            'the #6902 record': (self.TITLE, self.DESK, False),
            'curly apostrophe, capitals': (self.TITLE, 'The App\u2019s Own Sample Paper', False),
            'built-in': (self.TITLE, 'the app\'s built-in sample paper', False),
            'bundled': (self.TITLE, 'the app\'s bundled sample paper on a simulator', False),
            'title says the app\'s': ('The app\'s sample paper loses its figures', self.DESK, False),
            'title says bundled': ('The bundled sample page will not share', 'the app\'s own sample page', False),
            'another app\'s, no owner named': (self.TITLE, 'the built-in sample paper in Adobe Acrobat', True),
            'the page, for a page issue': (page, 'the app\'s own sample page', False),
            'issue about something else': ('My PDF loses its figures', self.DESK, True),
            'title only says sample': ('Sample rows are wrong', self.DESK, True),
            'title only mentions it': ('My PDF import is replaced by the sample paper', self.DESK, True),
            'title mentions the page': ('Sharing a link opens the sample page instead', 'the app\'s own sample page', True),
            'title says sample pages': ('The sample pages of my PDF are skipped', 'the app\'s own sample page', True),
            'title says sample paperwork': ('The sample paperwork import', self.DESK, True),
            'page numbers of my PDF': ('Sample page numbers are wrong in my PDF', 'the app\'s own sample page', True),
            'another app\'s sample': (self.TITLE, 'the Preview app\'s sample paper', True),
            'another app\'s built-in sample': (self.TITLE, 'Preview\'s built-in sample paper', True),
            'a file in its style': (self.TITLE, 'the app\'s own sample paper-style PDF I made', True),
            'no title': ('', self.DESK, True),
            'the other sample': (self.TITLE, 'the app\'s own sample page', True),
            'a sample paper of my own': (self.TITLE, 'a sample paper I wrote', True),
            'bare the sample paper': (self.TITLE, 'the sample paper', True),
            'a fixtures file': (self.TITLE, 'fixtures/sample-paper.pdf', True),
            'fixtures beside the sample': (self.TITLE, self.DESK + ' and fixtures/a.pdf', True),
            'a mock of it': (self.TITLE, 'a mock of the app\'s own sample paper', True),
            'made-up data beside it': (self.TITLE, 'the app\'s built-in sample paper with synthetic rows', True),
            'test data beside it': (self.TITLE, 'the app\'s own sample paper as test data', True),
        }
        for name, (title, value, held) in rows.items():
            with self.subTest(name):
                self.assertEqual(proof._fixture_problem(value, frozenset(), title), held)

    def sweep_6902(self, title, real_input):
        record = re.sub(r'Real input: .*', f'Real input: {real_input}', GOOD)
        issue = {'number': 6902, 'title': title, 'state_reason': 'completed', 'closed_at': '2026-11-23T12:00:00Z',
                 'labels': [{'name': 'area: get it in'}], 'body': 'Seen on the sample paper.'}
        gh = SweepTests.Gh([issue], {6902: [comment(record)]})
        return proof.sweep(gh, dt.datetime(2026, 11, 1, tzinfo=dt.timezone.utc), now=dt.datetime(2026, 12, 1, tzinfo=dt.timezone.utc))

    def test_the_sweep_and_the_merge_check_read_the_issue_title(self):
        self.assertEqual(self.sweep_6902(self.TITLE, self.DESK)['flagged'], [])
        # The body mentions the sample paper, the title does not: still held.
        self.assertEqual([f['issue'] for f in self.sweep_6902('My PDF loses its figures', self.DESK)['flagged']], [6902])
        record = re.sub(r'Real input: .*', f'Real input: {self.DESK}', GOOD)
        for title, held in ((self.TITLE, 0), ('My PDF loses its figures', 1)):
            api = FakeApi({6902: {'title': title, 'labels': [{'name': 'area: get it in'}]}})
            reasons = proof.pr_blockers(api, 9, pull('Closes #6902\n\n' + record), [], lambda: ['aaaaaaa0' + 'b' * 32], lambda c: [])
            self.assertEqual(len(reasons), held, reasons)


class BesideARealInputTests(unittest.TestCase):
    """#7084: a test word that belongs to a real run, beside another real input. No label list, so no other rule helps."""

    TITLE = 'Now: after a long jump the playing sentence is sometimes not on screen'
    LINK = 'https://paulgraham.com/greatwork.html'
    SAMPLE = "the app's own sample paper"
    LONG = '"Synthetic data for low resource speech models.pdf"'

    def test_table(self):
        link, sample, long_name = self.LINK, self.SAMPLE, self.LONG
        rows = [
            (f'the live article {link} ("How to Do Great Work"), and {sample} "Ten simple rules".', False),
            (f'{sample} "Ten simple rules", and the live article {link}', False),
            (f'the article {link}, plus the app\u2019s built-in sample page', False),
            (f'real PDFs in Files: "Attention Is All You Need.pdf" and {long_name} from https://arxiv.org/abs/2401.1', False),
            (f'the article {link} and, from Files, `Another very long synthetic title.pdf` (https://arxiv.org/abs/2401.1)', False),
            (f'{long_name} and {link}', True),
            (f'{long_name} from http://localhost:8000/a.pdf', True),
            (f'the article {link}, plus "A synthetic article about reading.pdf"', True),
            (f'{link} and "Synthetic speech of the paper.mp3"', True),
            (sample, True),
            (f'{sample} and {sample}', True),
            (f'{link} timed out, so {sample}', True),
            (f'not {link} and {sample}', True),
            (f'the app said "open {link}" and {sample}', True),
            (f'https://github.com/Spoken-Margins/spoken-margins-native/issues/7055 and {sample}', True),
            (f'http://localhost:5173/a and {sample}', True),
            (f'{link} and a sample paper I wrote', True),
            (f'a synthetic PDF and {link}', True),
            ('`synthetic.pdf`', True),
            (f'"synthetic.pdf" and {link}', True),
            (f'"synthetic-test-paper-long.pdf" and {link}', True),
            (long_name, True),
            (f'{long_name} and "A very long synthetic title number two.pdf"', True),
            (f'PDFs made on this Mac: "Desk share test.pdf" and {long_name}', True),
            (f'"Desk share test.pdf" and "A long synthetic friend packet file.spokenmargins"', True),
            (f'"Desk share test.pdf" and `Contracts/fixtures/A very long synthetic title.pdf`', True),
            (f'"Desk share test.pdf" and "A very long synthetic fixture title.pdf"', True),
            (f'a mock beside {link}', True),
            (f'a fixture, {link} and {sample}', True),
            (f'{link} would not load, so I opened Library and {sample}', True),
            (f'the article {link} timed out and {sample} loaded', True),
            (f'{sample} and nothing from {link}', True),
            (f'{sample} and https://raw.githubusercontent.com/Spoken-Margins/spoken-margins-native/main/README.md', True),
            (f'{link}; "Share" sent a synthetic version of my report.pdf"', True),
            (f'{link} and I wrote "A synthetic article about reading.md"', True),
            (f'{link} and "My synthetic share test file.pdf"', True),
            (f'{link} (I printed it), "A synthetic article about reading.pdf"', True),
            (f'{link}, plus {long_name} \u2014 no Mac here, so I made that PDF for the run', True),
            (f'not on a phone: PDFs made on this Mac, {link} and {long_name}', True),
            (f'the article {link} (timed out), and {sample}', True),
            (f'{sample}, and {link}, which would not load', True),
            (f'the app said "open the page", {sample} and {link} didn\u2019t load', True),
            (f'{long_name}, not "Attention Is All You Need.pdf"', True),
            (f'"Desk share test.pdf" and {long_name}', True),
            (f'the article {link}, plus "A synthetic PDF of the paper.pdf"', True),
            (f'{link} and "Synthetic paper generated for the run.pdf"', True),
            (f'the app said "{sample} and {link}"', True),
            (f'the live article {link}, and {sample}; the app showed "Couldn\'t open this page"', True),
            (f'the article {link}, plus "Notes from a synthetic recording.mp3"', True),
            (f'{link} and "Reading list, synthetic copy.epub"', True),
            (f'"Notes I made for this run.pdf" and {long_name}', True),
            (f'the app said "Imported the paper.pdf" and {long_name}', True),
            (f'{link} (dead), and {sample}', True),
            (f'{link} (paywalled), and {sample}', True),
            (f'{link} and {sample}, which stayed blank', True),
            (f'the live article {link} (404), and {sample}', True),
            (f'{link} (403), and {sample}', True),
            (f'{link} (0 KB), and {sample}', True),
            (f'{link} (\u274c), and {sample}', True),
            (f'{sample}, and {link} \u2717', True),
            (f'the live article {link}, and {sample}; "Access denied"', True),
            (f'{long_name} and {link}; "Something went wrong"', True),
            (f'https://spoken-margins.github.io/a and {sample}', True),
            (f'the live article {link} ("How to Do Great Work", about 1 h 20 min, one long scene), and {sample} '
             '"Ten simple rules for reading a scientific paper".', False),
        ]
        for value, refused in rows:
            with self.subTest(value=value):
                self.assertEqual(proof._fixture_problem(value, labels=frozenset(), title=self.TITLE), refused)


class SharingTestKitPacketTests(unittest.TestCase):
    """Cole, 2026-12-02: a docs/sharing-test-kit packet counts as real input for an app sharing flow."""

    def test_kit_packet_with_synthetic_sender_is_real_input(self):
        real = 'A friend\'s Margins packet, `kit-1-episode-a.spokenmargins` from docs/sharing-test-kit: "Ada (synthetic test)", 4 Margins.'
        self.assertFalse(proof._fixture_problem(real))

    def test_other_fixture_words_still_count_beside_a_kit_packet(self):
        real = 'kit-1-episode-a.spokenmargins and a fixture episode from Contracts/fixtures/'
        self.assertTrue(proof._fixture_problem(real))

    def test_synthetic_without_the_kit_still_counts(self):
        self.assertTrue(proof._fixture_problem('A synthetic packet from "Ada (synthetic test)"'))

    def test_a_quoted_fixture_phrase_beside_a_kit_packet_still_counts(self):
        # #5709 audit on b425331: naming the kit must not hide every quoted phrase.
        real = 'kit-1-episode-a.spokenmargins from docs/sharing-test-kit, played on "a mock episode from the fixture folder"'
        self.assertTrue(proof._fixture_problem(real))
        self.assertTrue(proof._fixture_problem('kit-2-episode-b.spokenmargins and the “sample feed”'))

    def test_every_kit_sender_label_is_known_and_taken_out(self):
        self.assertIn('Ada (synthetic test)', proof.KIT_SENDERS)
        self.assertIn('Cy (synthetic test, wrong cut)', proof.KIT_SENDERS)
        self.assertFalse(proof._fixture_problem('kit-3-wrong-cut.spokenmargins from Cy (synthetic test, wrong cut), unquoted'))

    def test_generic_synthetic_words_count_even_beside_a_named_packet(self):
        # #7063: two audits showed any phrase rule lets a hand-made second packet through. Only kit.json's own
        # sender labels are the kit's words.
        for value in ('kit-1-episode-a.spokenmargins (synthetic friend)',
                      'kit-1-episode-a, a synthetic friend packet I made for the reply hop',
                      'kit-2-episode-b from a synthetic friend recording I made by hand'):
            with self.subTest(value):
                self.assertTrue(proof._fixture_problem(value, frozenset()))
        self.assertFalse(proof._fixture_problem('kit-1-episode-a.spokenmargins and kit-2-episode-b.spokenmargins from '
                                                'docs/sharing-test-kit on real Hacker Public Radio episodes', frozenset()))

    def test_the_refusal_says_to_name_the_packet(self):
        fields = proof.parse(re.sub(r'Real input: .*', 'Real input: two test-kit packets (synthetic friends)', GOOD))[0].fields
        self.assertIn('name its file', proof.problems_of(fields)[0])

    def test_a_lookalike_synthetic_sender_beside_a_kit_packet_still_counts(self):
        self.assertTrue(proof._fixture_problem('kit-1-episode-a.spokenmargins and "Zed (synthetic test)"'))


class AppLabelTests(unittest.TestCase):
    """#6247: the app's own button "Try it on a sample page" in a Real input is not a sample input (from #6145's proof).
    Only a quoted string the app shows, whose one fixture word is "sample", on a line that names a real link or file."""

    LABELS = frozenset({'try it on a sample page', 'pick a sample voice'})
    WIKI = 'https://en.wikipedia.org/wiki/Marginalia'

    def test_table(self):
        rows = {
            # quoted app label + a real link or file: real input
            'coach button, straight quotes': (f'Tapped "Try it on a sample page", which opened {self.WIKI} in Safari', False),
            'coach button, curly quotes': (f'The coach’s “Try it on a sample page.” page, {self.WIKI}', False),
            'coach button, code span': (f'`Try it on a sample page` opened {self.WIKI}', False),
            'label case and spacing differ': (f'"try it on a  SAMPLE page" opened {self.WIKI}', False),
            'Sample capitalised in a label, real file': ('"Pick a Sample Voice" tapped; Ep 279 PC20-279.mp3 from my Files', False),
            # #6247 Done when 1: a label next to the real screen it was used on
            'label in the coach on an iPhone': ('Tapped "Try it on a sample page" in the first-run Save pages from Safari coach on my iPhone', False),
            'label on the share sheet': ('"Try it on a sample page", then Spoken Margins on the iOS share sheet', False),
            'label on a named screen': ('"Pick a sample voice" on the Settings screen', False),
            # a link, file or kit packet in a code span beside the label (audit on 9f70554)
            'label, code-span link': (f'Tapped "Try it on a sample page", which opened `{self.WIKI}`', False),
            'label, code-span file': ('"Pick a sample voice" tapped; `PC20-279.mp3` from my Files', False),
            'code-span kit packet, label': ('`docs/sharing-test-kit/kit-1-episode-a.spokenmargins` imported after "Try it on a sample page"', False),
            'code-span label, code-span link': (f'`Try it on a sample page` opened `{self.WIKI}`', False),
            # the label alone, or with no real link or file: not shown to be real
            'label with no link or file': ('Tapped "Try it on a sample page"', True),
            'screen word only inside quotes': ('"Try it on a sample page" and "the Library screen"', True),
            'screenshot is not a screen': ('"Try it on a sample page", see the screenshot', True),
            'tabular, sheets and iPhoneish lookalikes': ('"Try it on a sample page" tabular sheets-free iPhoneish', True),
            'a sample screen': ('"Try it on a sample page" on a sample screen', True),
            'a mock screen': ('"Try it on a sample page" on a mock screen', True),
            'label with an example subdomain': ('"Try it on a sample page" opened https://news.example.com/a', True),
            'label with a .test host': ('"Try it on a sample page" opened https://site.test/a', True),
            'label with a .local host': ('"Try it on a sample page" opened http://mac.local:8080/a', True),
            'link only inside quotes': ('"Try it on a sample page" "https://en.wikipedia.org/wiki/Marginalia"', True),
            'label with an example.com link': ('"Try it on a sample page" opened https://example.com/page', True),
            'label with a localhost link': ('"Try it on a sample page" opened http://localhost:5173/', True),
            'label with a LAN dev server': ('"Try it on a sample page" opened http://192.168.1.20:5173/', True),
            'label with a private IP': ('"Try it on a sample page" opened http://10.0.0.2/', True),
            'label with a short IP': ('"Try it on a sample page" opened https://127.1/a', True),
            'label with a .lan host': ('"Try it on a sample page" opened https://nas.lan/a', True),
            'label with an .internal host': ('"Try it on a sample page" opened https://dev.internal/a', True),
            'label with an IPv6 host': ('"Try it on a sample page" opened http://[fe80::1]:8080/', True),
            'label with a code-span localhost link': ('"Try it on a sample page" opened `http://localhost:5173/`', True),
            'a negated screen': ('"Try it on a sample page", not on any screen', True),
            # a negation before a dropped label never reaches a fixture word after it (audit on aa9c9c3)
            'instead of the label, a sample page': (f'Instead of "Try it on a sample page", I used a sample page I wrote, at {self.WIKI}', True),
            'rather than the label, a sample feed': (f'Rather than "Try it on a sample page", a sample feed at {self.WIKI}', True),
            'not the label but a sample page': (f'Not the coach\'s "Try it on a sample page" but a sample page I wrote at {self.WIKI}', True),
            'without the label, a sample': (f'Without "Try it on a sample page", a sample at {self.WIKI}', True),
            # a repository doc is not a listener's file
            'label beside a repo doc': ('Tapped "Try it on a sample page" (J7, docs/journeys.md)', True),
            'label beside a contracts fixture path': ('"Try it on a sample page" then Contracts/fixtures/web-packets/a.spokenmargins', True),
            'code-span sample file': ('"Try it on a sample page" opened `sample.mp3`', True),
            # a quoted phrase that is not the app's text still counts
            'quoted sample, not an app label': (f'"a sample page I wrote" served at {self.WIKI}', True),
            'unquoted sample beside a real link': (f'The coach\'s sample page is {self.WIKI}', True),
            'app label plus another sample word': (f'"Try it on a sample page" and a sample feed, {self.WIKI}', True),
            'app label plus a fixture folder': (f'"Try it on a sample page" from the fixture folder, {self.WIKI}', True),
        }
        for word in ('mock', 'fake', 'test data', 'stub', 'fixture', 'synthetic'):
            rows[f'{word} quoted'] = (f'"a {word} page" at {self.WIKI}', True)
            rows[f'{word} unquoted'] = (f'a {word} page at {self.WIKI}', True)
            rows[f'{word} beside the app label'] = (f'"Try it on a sample page", then a {word} page, {self.WIKI}', True)
            rows[f'{word} negated'] = (f'not a {word}: {self.WIKI}', False)
        for name, (real, bad) in rows.items():
            with self.subTest(name):
                self.assertEqual(proof._fixture_problem(real, self.LABELS), bad, real)

    def test_only_sample_labels_are_read_from_the_sources(self):
        labels = proof.app_labels()
        self.assertIn('try it on a sample page', labels)   # SaveFromSafariCoach.tryIt
        for loads_the_sample in ('reset library and load sample', 'add sample source', 'sample added', 'yours, or a sample'):
            self.assertNotIn(loads_the_sample, labels)   # the built-in sample is the input: still a sample
        self.assertTrue(proof._fixture_problem(f'Tapped "Reset Library and Load Sample", then opened {self.WIKI}'))
        for key in labels:
            self.assertEqual({m.group(0).casefold() for m in proof.FIXTURE.finditer(key)}, {'sample'}, key)
        self.assertNotIn('a friend (synthetic)', labels)   # a test sender name in the web listener's sources

    def test_the_real_sources_let_the_6145_proof_through(self):
        real = f'The first-run coach\'s "Try it on a sample page" button, which opened {self.WIKI} through the iOS share sheet'
        self.assertFalse(proof._fixture_problem(real))
        self.assertTrue(proof._fixture_problem('The "Try it on a sample page" button'))

    def test_labels_come_from_code_not_comments_or_build_folders(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tree:
            root = Path(tree)
            (root / 'App').mkdir()
            (root / 'App' / 'View.swift').write_text(
                'Text("Try it on a sample page")\n/// Shows "A doc comment sample"\n/* "Block sample text" */\n', encoding='utf-8')
            (root / 'Web' / 'src').mkdir(parents=True)
            (root / 'Web' / 'src' / 'a.ts').write_text("// it's a sample comment's words\nconst x = 'Web sample label';\n", encoding='utf-8')
            (root / 'Packages' / 'P' / '.build' / 'checkouts' / 'dep').mkdir(parents=True)
            (root / 'Packages' / 'P' / '.build' / 'checkouts' / 'dep' / 'D.swift').write_text('let a = "Third party sample text"', encoding='utf-8')
            labels = proof.app_labels(root)
        self.assertEqual(labels, frozenset({'try it on a sample page', 'web sample label'}))

    def test_a_glob_in_a_string_is_not_a_block_comment(self):
        source = 'let types = ["audio/*", "image/*"]\nText("Try it on a sample page")\n/* real */ let b = "*/"\n'
        kept = proof._without_comments(source)
        self.assertIn('Try it on a sample page', kept)
        self.assertIn('"audio/*"', kept)
        self.assertNotIn('real', kept.replace('Try it on a sample page', ''))

    def test_a_tree_with_no_sources_keeps_the_strict_reading(self):
        import tempfile
        with tempfile.TemporaryDirectory() as empty:
            labels = proof.app_labels(Path(empty))
        self.assertEqual(labels, frozenset())
        self.assertTrue(proof._fixture_problem(f'"Try it on a sample page" opened {self.WIKI}', labels))

    def test_a_negation_before_a_kit_packet_never_reaches_past_it(self):
        self.assertTrue(proof._fixture_problem('Not kit-1-episode-a.spokenmargins, a sample feed', frozenset()))
        self.assertFalse(proof._fixture_problem('kit-1-episode-a.spokenmargins, not a sample feed', frozenset()))

    def test_lower_case_parser_words_are_not_labels(self):
        labels = proof.app_labels()
        self.assertNotIn('sample runs past the file', labels)   # Web/src/packet/m4a.ts error text
        self.assertNotIn('no sample description', labels)

    def test_the_kit_rule_and_the_label_rule_together(self):
        real = 'kit-1-episode-a.spokenmargins from docs/sharing-test-kit, after "Try it on a sample page"'
        self.assertFalse(proof._fixture_problem(real, self.LABELS))   # the kit packet is the real file
        self.assertTrue(proof._fixture_problem(real + ' and "a mock episode"', self.LABELS))


if __name__ == '__main__':
    unittest.main()
