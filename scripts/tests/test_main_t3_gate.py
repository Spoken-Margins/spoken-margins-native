"""#4575: the release gate on main's scheduled app tests (scripts/main_t3_gate.py).

It reads the `main-t3` status scripts/main_t3.py writes and the `release-launch` status scripts/release_launch.py
writes (#6028), so the contexts and the states are shared contract.
"""
from __future__ import annotations

import io
import json
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import main_t3 as T3  # noqa: E402
import main_t3_gate as G  # noqa: E402

SHA = 'a' * 40
OLD = 'b' * 40


def st(state, when='2026-11-23T10:00:00Z', context=G.CONTEXT, url=None):
    return {'context': context, 'state': state, 'created_at': when, 'target_url': url}


def launch(state, when='2026-11-23T10:00:00Z', url=None):
    return st(state, when, context=G.LAUNCH_CONTEXT, url=url)


def node(oid, t3=None, launch_state=None):
    """A history node as HISTORY_QUERY returns it, with each check under its alias."""
    status = {G.ALIASES[G.CONTEXT]: t3 and {'state': t3}, G.ALIASES[G.LAUNCH_CONTEXT]: launch_state and {'state': launch_state}}
    return {'oid': oid, 'status': status}


class FakeGh:
    """Answers the gate's gh calls: `statuses` is a list or None (GitHub down); `dispatch` says whether a run starts."""

    def __init__(self, statuses=None, nodes=None, dispatch=True, down=False):
        self.statuses, self.nodes, self.dispatch, self.down = statuses or [], nodes, dispatch, down
        self.calls = []

    def __call__(self, *args):
        self.calls.append(args)
        if args[:2] == ('workflow', 'run'):
            return '' if self.dispatch else None
        if self.down:
            return None
        if args[:2] == ('api', 'graphql'):
            return json.dumps({'data': {'repository': {'object': {'history': {'nodes': self.nodes or []}}}}})
        return json.dumps(self.statuses)

    def dispatched(self):
        return [c for c in self.calls if c[:2] == ('workflow', 'run')]


def run(argv, gh):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        code = G.main(argv, gh=gh)
    return code, out.getvalue(), err.getvalue()


class ContractTests(unittest.TestCase):
    def test_reads_the_context_main_t3_writes(self):
        self.assertEqual(G.CONTEXT, T3.CONTEXT)


class NewestStateTests(unittest.TestCase):
    def test_newest_main_t3_status_wins_and_other_contexts_are_ignored(self):
        statuses = [st('failure', '2026-11-23T09:00:00Z'), st('success', '2026-11-23T11:00:00Z', url='u'),
                    st('failure', '2026-11-23T12:00:00Z', context='lane')]
        self.assertEqual(G.newest_state(statuses), ('success', 'u'))

    def test_a_later_failure_overrides_an_earlier_success(self):
        statuses = [st('success', '2026-11-23T09:00:00Z'), st('failure', '2026-11-23T11:00:00Z')]
        self.assertEqual(G.newest_state(statuses)[0], 'failure')

    def test_none_and_junk(self):
        for statuses in (None, [], ['x', 3], [st('success', context='main-t3-old')]):
            self.assertEqual(G.newest_state(statuses), (None, None), statuses)


class NewestGreenTests(unittest.TestCase):
    def test_first_green_in_history_order(self):
        nodes = [{'oid': SHA, 'status': None}, node(OLD, 'SUCCESS', 'SUCCESS'), node('c' * 40, 'SUCCESS', 'SUCCESS')]
        self.assertEqual(G.newest_green(nodes), OLD)

    def test_a_green_commit_that_contains_another_wins_whatever_their_dates(self):
        """2026-12-21: 4be2da5 contained d7f597e but was dated two minutes earlier, so GitHub listed it second."""
        def merge(oid, *parents, green=True):
            made = node(oid, 'SUCCESS', 'SUCCESS') if green else node(oid)
            return {**made, 'parents': {'nodes': [{'oid': p} for p in parents]}}
        older, newer, between = 'd' * 40, '4' * 40, 'b' * 40
        self.assertEqual(G.newest_green([merge(older, OLD), merge(newer, older, 'e' * 40)]), newer)
        self.assertEqual(G.newest_green([merge(older, OLD), merge(newer, between), merge(between, older, green=False)]), newer)
        self.assertEqual(G.newest_green([merge(newer, older), merge(older, OLD)]), newer, 'the usual order still holds')
        self.assertEqual(G.newest_green([merge(older, OLD), merge(newer, OLD)]), older, 'neither contains the other: list order')
        self.assertIn('parents(first: 10) { nodes { oid } }', G.HISTORY_QUERY)

    def test_main_t3_green_alone_is_not_green(self):
        """#6028: 89e4337 had main-t3 green and still crashed on the phone; the Release launch must pass too."""
        nodes = [node(SHA, 'SUCCESS', None), node('c' * 40, 'SUCCESS', 'FAILURE'), node('d' * 40, None, 'SUCCESS'),
                 node(OLD, 'SUCCESS', 'SUCCESS')]
        self.assertEqual(G.newest_green(nodes), OLD)

    def test_the_query_asks_for_both_checks_under_their_aliases(self):
        for context, alias in G.ALIASES.items():
            self.assertIn(f'{alias}: context(name: "{context}")', G.HISTORY_QUERY)

    def test_failure_pending_error_and_missing_are_not_green(self):
        nodes = [node(SHA, s, s) for s in ('FAILURE', 'PENDING', 'ERROR')]
        nodes += [node(OLD), None, {'status': node('', 'SUCCESS', 'SUCCESS')['status']}]
        self.assertIsNone(G.newest_green(nodes))
        self.assertIsNone(G.newest_green(None))


class GreenInHistoryTests(unittest.TestCase):
    def test_reads_the_history_and_reports_github_down(self):
        gh = FakeGh(nodes=[node(OLD, 'SUCCESS', 'SUCCESS')])
        self.assertEqual(G.green_in_history(gh, 'o/r', SHA), (OLD, True))
        self.assertEqual(G.green_in_history(FakeGh(down=True), 'o/r', SHA), (None, False))

    def test_a_malformed_answer_counts_as_unread(self):
        self.assertEqual(G.green_in_history(lambda *a: '{"data": null}', 'o/r', SHA), (None, False))
        self.assertEqual(G.green_in_history(lambda *a: 'not json', 'o/r', SHA), (None, False))


class PagedGh:
    """#6704: answers the history query a page at a time, as GitHub does, from one long list of nodes."""

    def __init__(self, nodes, page=G.HISTORY_PAGE):
        self.nodes, self.page, self.calls = nodes, page, []

    def __call__(self, *args):
        self.calls.append(args)
        cursor = next((a.split('=', 1)[1] for a in args if a.startswith('cursor=')), None)
        start = int(cursor) if cursor else 0
        end = start + self.page
        info = {'hasNextPage': end < len(self.nodes), 'endCursor': str(end)}
        history = {'pageInfo': info, 'nodes': self.nodes[start:end]}
        return json.dumps({'data': {'repository': {'object': {'history': history}}}})


class PagedHistoryTests(unittest.TestCase):
    """#6704: on 2026-12-19 the only green commit sat 145 commits behind the tip, past the one page that was read."""

    def history(self, green_at=None, length=300):
        nodes = [node(f'{i:040x}', 'FAILURE' if i % 3 else None, None) for i in range(length)]
        if green_at is not None:
            nodes[green_at] = node('e' * 40, 'SUCCESS', 'SUCCESS')
        return nodes

    def test_a_green_commit_150_back_is_found(self):
        gh = PagedGh(self.history(green_at=150))
        self.assertEqual(G.green_in_history(gh, 'o/r', SHA), ('e' * 40, True))
        self.assertEqual(len(gh.calls), 2)
        self.assertFalse(any(a.startswith('cursor=') for a in gh.calls[0]), 'the first page sends no cursor')
        self.assertIn('cursor=100', gh.calls[1])

    def test_a_green_commit_on_the_first_page_reads_one_page(self):
        gh = PagedGh(self.history(green_at=3))
        self.assertEqual(G.green_in_history(gh, 'o/r', SHA), ('e' * 40, True))
        self.assertEqual(len(gh.calls), 1)

    def test_no_green_commit_anywhere_still_says_none(self):
        gh = PagedGh(self.history(length=250))
        err = io.StringIO()
        with redirect_stderr(err):
            self.assertEqual(G.green_in_history(gh, 'o/r', SHA), (None, True))
        self.assertEqual(len(gh.calls), 3)
        self.assertEqual(err.getvalue(), '', 'the whole history was read, so no cap line')

    def test_the_cap_stops_the_read_and_says_so(self):
        gh = PagedGh(self.history(green_at=G.HISTORY_DEPTH + 5, length=G.HISTORY_DEPTH + 50))
        err = io.StringIO()
        with redirect_stderr(err):
            self.assertEqual(G.green_in_history(gh, 'o/r', SHA), (None, True))
        self.assertEqual(len(gh.calls), G.HISTORY_MAX_PAGES)
        self.assertIn('(the cap)', err.getvalue())
        self.assertIn(SHA[:7], err.getvalue())

    def test_a_later_page_github_cannot_answer_counts_as_unread(self):
        pages = iter([PagedGh(self.history())('api', 'graphql'), None])
        self.assertEqual(G.green_in_history(lambda *a: next(pages), 'o/r', SHA), (None, False))

    def test_the_query_pages(self):
        for part in ('$cursor: String', 'after: $cursor', 'hasNextPage', 'endCursor', f'first: {G.HISTORY_PAGE}'):
            self.assertIn(part, G.HISTORY_QUERY)


class RefusalTests(unittest.TestCase):
    def test_every_refusal_names_the_sha(self):
        for state in (None, 'pending', 'failure', 'error', 'odd'):
            line = G.refusal(SHA, state)
            self.assertIn(SHA, line)
            self.assertIn('#4575', line)
        self.assertIn('could not be read', G.refusal(SHA, None, read=False))
        self.assertIn('runner fault', G.refusal(SHA, 'error'))


class CheckCommandTests(unittest.TestCase):
    def test_green_is_allowed(self):
        code, out, _ = run(['check', '--sha', SHA], FakeGh([st('success', url='https://x/run'), launch('success')]))
        self.assertEqual(code, 0)
        self.assertIn(f'allowed {SHA}', out)
        self.assertIn('https://x/run', out)

    def test_main_t3_green_without_a_green_release_launch_is_refused(self):
        """#6028: the gate fails without the Release launch, naming that check."""
        for launch_statuses, words in (([], 'no release-launch run'), ([launch('failure')], 'release-launch failed'),
                                       ([launch('pending')], 'release-launch run is still going')):
            code, _, err = run(['check', '--sha', SHA], FakeGh([st('success')] + launch_statuses))
            self.assertEqual(code, 1, launch_statuses)
            self.assertIn(words, err)

    def test_a_missing_release_launch_requests_only_that_check(self):
        """#6028 audit on 8e15b82: main-t3 already green is not run through the whole suite again."""
        gh = FakeGh([st('success'), launch('error')])
        code, _, err = run(['check', '--sha', SHA, '--request'], gh)
        self.assertEqual(code, 1)
        self.assertEqual(len(gh.dispatched()), 1)
        self.assertIn('launch_only=true', gh.dispatched()[0])
        self.assertIn('started a release-launch run', err)
        gh = FakeGh([st('error'), launch('success')])
        run(['check', '--sha', SHA, '--request'], gh)
        self.assertNotIn('launch_only=true', gh.dispatched()[0])

    def test_a_real_failure_of_either_check_speaks_first(self):
        self.assertEqual(G.combine({G.CONTEXT: 'error', G.LAUNCH_CONTEXT: 'failure'}), ('failure', G.LAUNCH_CONTEXT))
        self.assertEqual(G.combine({G.CONTEXT: 'success', G.LAUNCH_CONTEXT: 'error'}), ('error', G.LAUNCH_CONTEXT))
        self.assertEqual(G.combine({G.CONTEXT: None, G.LAUNCH_CONTEXT: 'success'}), (None, G.CONTEXT))
        self.assertEqual(G.combine({G.CONTEXT: 'success', G.LAUNCH_CONTEXT: 'success'}), ('success', ''))

    def test_not_green_is_refused_with_the_sha(self):
        for statuses in ([], [st('failure')], [st('error')], [st('pending')]):
            gh = FakeGh(statuses)
            code, _, err = run(['check', '--sha', SHA], gh)
            self.assertEqual(code, 1, statuses)
            self.assertIn(f'refused {SHA}', err)
            self.assertEqual(gh.dispatched(), [], 'check without --request starts nothing')

    def test_request_starts_a_forced_run_unless_one_is_going(self):
        gh = FakeGh([st('error')])
        code, _, err = run(['check', '--sha', SHA, '--request'], gh)
        self.assertEqual(code, 1)
        self.assertEqual(gh.dispatched(), [('workflow', 'run', 'main-t3.yml', '--repo', G.DEFAULT_REPO, '-f', f'sha={SHA}',
                                             '-f', 'force=true')])
        self.assertIn('started a main-t3 run', err)
        gh = FakeGh([st('pending')])
        run(['check', '--sha', SHA, '--request'], gh)
        self.assertEqual(gh.dispatched(), [])

    def test_a_real_failure_starts_no_run_that_would_fail_again(self):
        gh = FakeGh([st('failure')])
        code, _, err = run(['check', '--sha', SHA, '--request'], gh)
        self.assertEqual(code, 1)
        self.assertEqual(gh.dispatched(), [])
        self.assertIn('started no run', err)

    def test_a_short_or_malformed_sha_is_refused_before_github_is_asked(self):
        for bad in ('abc1234', 'g' * 40, SHA + 'a', ''):
            gh = FakeGh([st('success')])
            with self.assertRaises(SystemExit) as stop, redirect_stderr(io.StringIO()):
                G.main(['check', '--sha', bad, '--request'], gh=gh)
            self.assertEqual(stop.exception.code, 2, bad)
            self.assertEqual(gh.calls, [], bad)
        self.assertFalse(G.request(FakeGh(), G.DEFAULT_REPO, 'abc1234'))

    def test_github_down_exits_2_and_starts_nothing(self):
        gh = FakeGh(down=True)
        code, _, err = run(['check', '--sha', SHA, '--request'], gh)
        self.assertEqual(code, 2)
        self.assertIn('could not be read', err)
        self.assertEqual(gh.dispatched(), [])

    def test_a_non_list_answer_is_unread(self):
        code, _, _ = run(['check', '--sha', SHA], lambda *a: '{"message": "Not Found"}')
        self.assertEqual(code, 2)


class RequestCommandTests(unittest.TestCase):
    def test_request(self):
        self.assertEqual(run(['request', '--sha', SHA], FakeGh())[0], 0)
        code, _, err = run(['request', '--sha', SHA], FakeGh(dispatch=False))
        self.assertEqual(code, 2)
        self.assertIn('could not start', err)


if __name__ == '__main__':
    unittest.main()
