"""#4573: the scheduled main T3's decisions, its `main-t3` status and its failure issue (scripts/main_t3.py).

#4575's release gate reads the status this writes, so its context, states and description limit are contract.
"""
from __future__ import annotations

import datetime
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import main_t3 as M  # noqa: E402

NOW = datetime.datetime(2026, 11, 18, 12, 0, tzinfo=datetime.timezone.utc)
SHA = 'a' * 40
GREEN = 'b' * 40


def status(state, hours_ago=1.0, context=M.CONTEXT):
    when = NOW - datetime.timedelta(hours=hours_ago)
    return {'context': context, 'state': state, 'created_at': when.strftime('%Y-%m-%dT%H:%M:%SZ')}


def manifest(passed=(), failed=None, retried=()):
    tests = {t: {'status': 'passed'} for t in passed}
    for test, messages in (failed or {}).items():
        tests[test] = {'status': 'failed', 'retry_failures': list(messages)}
    for test in retried:
        tests[test] = {'status': 'passed', 'passed_on_retry': True}
    return {'status': 'verified' if not failed else 'failed', 'steps': [{'name': 'xcode-tests', 'tests': tests}]}


class ShouldRunTests(unittest.TestCase):
    def test_launch_only_still_runs_a_main_t3_that_never_ran_but_never_forces_a_green_one(self):
        """#6028, audit on a1695ca."""
        import unittest.mock as mock
        args = mock.Mock(sha='a' * 40, force=True, retry_of='', launch_only=True)
        for found, expected in (([status('success'), status('error', context=M.LAUNCH_CONTEXT)], 'false'),
                                ([status('error', context=M.LAUNCH_CONTEXT)], 'true')):
            with mock.patch.object(M, 'statuses', return_value=found), \
                    mock.patch.object(M, 'write_outputs') as out, mock.patch.object(M, 'write_summary'):
                M.command_decide(args)
            self.assertEqual(out.call_args.kwargs, {'run': expected, 'launch': 'true'}, found)

    def test_the_release_launch_decides_on_its_own_status(self):
        """#6028: main-t3 green does not stop a missing, faulted or lost Release launch from running at the next tick."""
        launch = M.LAUNCH_CONTEXT
        self.assertTrue(M.should_run([status('success')], NOW, context=launch)[0])
        self.assertTrue(M.should_run([status('success'), status('error', context=launch)], NOW, context=launch)[0])
        self.assertFalse(M.should_run([status('success', context=launch)], NOW, context=launch)[0])
        self.assertTrue(M.should_run([status('pending', 100, context=launch)], NOW, context=launch)[0], 'lost run')
        self.assertFalse(M.should_run([status('pending', 0.2, context=launch)], NOW, context=launch)[0])
        self.assertTrue(M.should_run([status('success', context=launch)], NOW)[0], 'main-t3 still runs on its own')

    def test_a_commit_with_no_main_t3_status_runs(self):
        self.assertTrue(M.should_run([], NOW)[0])
        self.assertTrue(M.should_run([status('success', context='lane'), status('failure', context='ci')], NOW)[0])

    def test_a_final_status_skips(self):
        for state in ('success', 'failure'):
            with self.subTest(state=state):
                run, why = M.should_run([status(state)], NOW)
                self.assertFalse(run)
                self.assertIn(state, why)

    def test_the_newest_main_t3_status_decides_whatever_the_listing_order(self):
        self.assertFalse(M.should_run([status('error', 3), status('success', 1)], NOW)[0])
        self.assertFalse(M.should_run([status('success', 1), status('error', 3)], NOW)[0])

    def test_a_fresh_pending_skips_and_a_lost_one_runs(self):
        self.assertFalse(M.should_run([status('pending', 1)], NOW)[0])
        self.assertTrue(M.should_run([status('pending', 6)], NOW)[0])

    def test_one_runner_fault_gets_one_retry_and_no_more(self):
        self.assertTrue(M.should_run([status('error', 1), status('pending', 2)], NOW)[0])
        self.assertFalse(M.should_run([status('error', 1), status('pending', 2), status('error', 4),
                                       status('pending', 5)], NOW)[0])

    def test_a_failure_is_never_run_again_on_the_same_commit(self):
        # Owner, 2026-11-18: in-run retries already separate flakes, so a red result gets no second full run, even
        # when an earlier attempt on the commit was a runner fault, or the failure is old.
        for history in ([status('failure', 1)], [status('failure', 1), status('error', 3)],
                        [status('failure', 30)], [status('failure', 1), status('pending', 2)]):
            with self.subTest(history=[s['state'] for s in history]):
                self.assertFalse(M.should_run(history, NOW)[0])

    def test_force_always_runs(self):
        self.assertTrue(M.should_run([status('success')], NOW, force=True)[0])


class ResultsTests(unittest.TestCase):
    def test_a_rerun_replaces_the_first_run_and_a_fresh_clone_counts_only_its_failures(self):
        found = {'verify-app': manifest(passed=['T/A/test1'], failed={'T/A/test2': ['first']}),
                 'verify-app-retry': manifest(passed=['T/A/test1', 'T/A/test2']),
                 'verify-adapters': manifest(passed=['T/B/test1']),
                 'verify-adapters-fresh': manifest(passed=['T/B/test1'], failed={'T/B/test9': ['boom']})}
        results = M.collect_results(M.pick_manifests(found))
        self.assertEqual(results['passed'], 3)
        self.assertEqual(results['failed'], [('T/B/test9', ['boom'])])

    def test_failures_keep_their_messages_once_and_retries_are_named(self):
        found = {'verify-app': manifest(passed=['T/A/ok'], failed={'T/A/bad': ['XCTAssertEqual failed', 'XCTAssertEqual failed']},
                                        retried=['T/A/flaky'])}
        results = M.collect_results(M.pick_manifests(found))
        self.assertEqual(results['passed'], 2)
        self.assertEqual(results['failed'], [('T/A/bad', ['XCTAssertEqual failed'])])
        self.assertEqual(results['retried'], ['T/A/flaky'])

    def test_no_manifest_is_no_result(self):
        self.assertEqual(M.collect_results(M.pick_manifests({})), {'passed': 0, 'failed': [], 'retried': []})


class StatusTests(unittest.TestCase):
    def test_states_map_from_the_lane_verdicts(self):
        self.assertEqual(M.VERDICT_STATE, {'PASS': 'success', 'FAIL': 'failure', 'INCONCLUSIVE': 'error'})

    def test_an_unexpected_skip_that_repeats_is_mains_failure_not_a_runner_fault(self):
        # #7016: main-t3 on c2006d2 ended `error` ("runner fault: app: Unexpected skip: ...") with 2545 passed and none
        # failed, and so on every commit after #6730: a test drawn only in the SE's window skipped on the iPhone 17.
        skipped = 'SpokenMarginsAppTests/PlaybackPaneSwitchReachTests/testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage'
        details = ['shared build before simulator boot took 6m03s (reused: False); evidence: /w/verify-build/manifest.json',
                   f'app: Unexpected skip: {skipped} (see /w/verify-app/xcode-tests.log). evidence: /w/m.json',
                   'app: passed on retry: none', '']
        results = {'passed': 2545, 'failed': [], 'retried': []}
        # The first time on a commit it keeps its one retry.
        self.assertEqual(M.state_after_unexpected_skips('error', results, details, False), ('error', results))
        # The status c2006d2 got, cut to 140 characters, and the line this run writes.
        earlier = [{'context': M.CONTEXT, 'state': 'error', 'description':
                    'runner fault: app: Unexpected skip: SpokenMarginsAppTests/PlaybackPaneSwitchReachTests/'
                    'testOnItsSideAfterTheTextSizeDropsNowStillShowsThe...'}]
        self.assertTrue(M.skip_seen_before(earlier, [skipped]))
        line = M.description('error', results, details)
        self.assertEqual(line, M.truncate(
            'runner fault: unexpected skip: PlaybackPaneSwitchReachTests/'
            'testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage', M.DESCRIPTION_LIMIT))
        self.assertTrue(M.skip_seen_before([{'state': 'error', 'description': line}], [skipped]))
        self.assertFalse(M.skip_seen_before([{'state': 'error', 'description': 'runner fault: no simulator'}], [skipped]))
        self.assertFalse(M.skip_seen_before([{'state': 'success', 'description': line}], [skipped]))
        state, after = M.state_after_unexpected_skips('error', results, details, M.skip_seen_before(earlier, [skipped]))
        self.assertEqual(state, 'failure')
        self.assertEqual([test for test, _ in after['failed']], [skipped])
        self.assertEqual(M.description(state, after, details),
                         '1 failed: PlaybackPaneSwitchReachTests/testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage')
        self.assertIn('#7016', after['failed'][0][1][0])

    def test_a_different_skip_on_the_retry_is_no_repeat(self):
        # Audit on 428205f: run 1 skipped a voice test on a wedged voice service, run 2 a render test on a hot Mac.
        first = M.description('error', {'passed': 9},
                              ['app: Unexpected skip: SpokenMarginsAppTests/SystemVoiceRuntimeTests/testA (see x)'])
        self.assertFalse(M.skip_seen_before([{'state': 'error', 'description': first}],
                                            ['SpokenMarginsAppTests/RenderAheadChargingWindowTests/testB']))
        self.assertTrue(M.skip_seen_before([{'state': 'error', 'description': first}],
                                           ['SpokenMarginsAppTests/SystemVoiceRuntimeTests/testA']))

    def test_the_status_line_names_the_skip_even_after_another_fault_line(self):
        # Audit on 428205f: an overload rerun note came first, so the line had no skip and the retry missed the repeat.
        details = ['app: overloaded at the first attempt (load 9.1); reran the plan once',
                   'app: Unexpected skip: SpokenMarginsAppTests/A/a; Unexpected skip: SpokenMarginsAppTests/B/b (see x)']
        self.assertEqual(M.description('error', {'passed': 9}, details), 'runner fault: unexpected skip: A/a (+1 more)')

    def test_a_line_naming_several_skips_names_each_once(self):
        # verify-tests.py joins a step's errors with '; '.
        line = 'app: Unexpected skip: SpokenMarginsAppTests/A/a; Unexpected skip: SpokenMarginsAppTests/B/b (see x)'
        self.assertEqual(M.unexpected_skips([line, line, 'adapters: passed on retry: none']),
                         ['SpokenMarginsAppTests/A/a', 'SpokenMarginsAppTests/B/b'])
        self.assertEqual(M.unexpected_skips(['the build said Unexpected skip: x', '']), [])

    def test_a_skip_beside_a_real_failure_is_named_once_and_other_faults_stay_runner_faults(self):
        skipped = 'SpokenMarginsAppTests/A/testB'
        line = [f'app: Unexpected skip: {skipped} (see x)']
        state, results = M.state_after_unexpected_skips(
            'error', {'passed': 3, 'failed': [(skipped, ['boom'])]}, line + line, True)
        self.assertEqual((state, results['failed']), ('failure', [(skipped, ['boom'])]))
        # No skip, no test passed, or a run that already passed or failed: unchanged.
        none = {'passed': 0, 'failed': []}
        self.assertEqual(M.state_after_unexpected_skips('error', none, line, True), ('error', none))
        some = {'passed': 9, 'failed': []}
        self.assertEqual(M.state_after_unexpected_skips('error', some, ['The cloned simulator did not boot'], True),
                         ('error', some))
        self.assertEqual(M.state_after_unexpected_skips('failure', some, line, True), ('failure', some))

    def test_descriptions(self):
        self.assertEqual(M.description('success', {'passed': 1870, 'retried': []}, []), '1870 passed')
        self.assertEqual(M.description('success', {'passed': 5, 'retried': ['x']}, []), '5 passed, 1 on retry')
        failed = [('SpokenMarginsAppTests/Foo/testBar', []), ('SpokenMarginsAppTests/Baz/testQux', [])]
        self.assertEqual(M.description('failure', {'passed': 3, 'failed': failed}, []),
                         '2 failed: Foo/testBar, Baz/testQux')
        self.assertTrue(M.description('error', {}, ['', 'The cloned simulator did not boot']).startswith(
            'runner fault: The cloned simulator did not boot'))
        self.assertIn('no test result', M.description('failure', {'failed': []}, ['Build before simulator boot: x']))

    def test_the_status_line_names_the_fault_not_the_build_time(self):
        # 846e7e5 (2026-11-21): 1899 app tests passed, the adapters plan could not fetch a licence text, and the status
        # said "runner fault: shared build before simulator boot took 7m44s".
        details = ['shared build before simulator boot took 7m44s (reused: False); evidence: /w/verify-build/manifest.json',
                   'boot of the cloned simulator took 2m25s (memory pressure at boot: normal)',
                   'app: passed on retry: none',
                   'adapters: Process exit 2 (see /w/verify-adapters/supertonic-model.log).',
                   'template preparation and simulator clone took 11m02s']
        self.assertEqual(M.description('error', {'passed': 1899, 'failed': []}, details),
                         'runner fault: adapters: Process exit 2 (see /w/verify-adapters/supertonic-model.log).')
        self.assertTrue(M.description('failure', {'failed': []}, details).startswith(
            'failed, no test result: adapters: Process exit 2'))
        for neutral in details[:3] + details[4:]:  # all neutral: the first still shows, as before
            with self.subTest(neutral=neutral[:30]):
                self.assertEqual(M.first_problem([neutral], 'none'), neutral)
        self.assertEqual(M.first_problem(['', ''], 'none'), 'none')
        # Recovered-stall lines (lane-runner.py 2699, 3020, 3023) are also information, found by the review of this change.
        for recovered in ('boot stall on the first clone (A), so it was deleted and one fresh clone (B) booted in 40s',
                          "tolerated one SpringBoard change in the first 30 s of the first boot (owner's rule)",
                          'app: recovered after 1 startup stall (xcode-tests printed no test output) and counts as a PASS'):
            with self.subTest(recovered=recovered[:30]):
                self.assertEqual(M.first_problem([recovered, 'adapters: Process exit 2'], 'none'), 'adapters: Process exit 2')
        self.assertEqual(M.first_problem(['app: passed on retry: Foo/testBar', 'x failed'], 'none'), 'x failed')
        self.assertEqual(M.first_problem(['Build before simulator boot: Process exit 74'], 'none'),
                         'Build before simulator boot: Process exit 74')

    def test_every_description_fits_githubs_limit(self):
        many = [(f'SpokenMarginsAppTests/Class{i}/testSomethingLong{i}', []) for i in range(40)]
        for state, results, details in (('failure', {'failed': many}, []), ('error', {}, ['x ' * 200]),
                                        ('failure', {'failed': []}, ['y' * 500]), ('success', {'passed': 10**9}, [])):
            with self.subTest(state=state):
                text = M.description(state, results, details)
                self.assertLessEqual(len(text), M.DESCRIPTION_LIMIT)
                self.assertLessEqual(len(M.status_payload(state, 'u', text)['description']), M.DESCRIPTION_LIMIT)
        self.assertTrue(M.description('failure', {'failed': many}, []).endswith('...'))

    def test_payload_is_the_contract(self):
        self.assertEqual(M.status_payload('failure', 'https://run', 'd'),
                         {'state': 'failure', 'context': 'main-t3', 'target_url': 'https://run', 'description': 'd'})
        with self.assertRaises(ValueError):
            M.status_payload('cancelled', 'u', 'd')


class IssueTests(unittest.TestCase):
    results = {'passed': 10, 'failed': [('SpokenMarginsAppTests/Foo/testBar', ['XCTAssertTrue failed - nope'])],
               'retried': []}

    def test_last_green_is_the_newest_success_other_than_the_tested_commit(self):
        nodes = [{'oid': SHA, 'status': {'context': {'state': 'SUCCESS'}}}, {'oid': 'c' * 40, 'status': None},
                 {'oid': 'd' * 40, 'status': {'context': {'state': 'FAILURE'}}},
                 {'oid': GREEN, 'status': {'context': {'state': 'SUCCESS'}}}]
        for here, parent in zip(nodes, nodes[1:] + [None]):
            here['parents'] = {'nodes': [{'oid': parent['oid']}] if parent else []}
        self.assertEqual(M.last_green(nodes, exclude=SHA), GREEN)
        self.assertIsNone(M.last_green(nodes[1:3]))

    def test_last_green_follows_ancestry_not_commit_date(self):
        """#6721: GitHub lists a history by commit date, so a parent whose clock ran ahead is listed before its child."""
        child, parent = 'e' * 40, 'f' * 40
        at = lambda oid, up, state: {'oid': oid, 'parents': {'nodes': [{'oid': up}] if up else []},
                                     'status': {'context': {'state': state}}}
        nodes = [at(SHA, child, 'FAILURE'), at(parent, None, 'SUCCESS'), at(child, parent, 'SUCCESS')]
        self.assertEqual(M.last_green(nodes, exclude=SHA), child)
        self.assertIn('parents(first: 1)', M.HISTORY_QUERY)

    def test_body_names_tests_messages_green_and_merges_and_round_trips_its_state(self):
        body = M.issue_body(SHA, 'https://run', self.results, [], GREEN, ['abc1234 Merge pull request #1'])
        self.assertTrue(body.startswith(M.MARKER))
        self.assertIn('`Foo/testBar`: XCTAssertTrue failed - nope', body)
        self.assertIn(f'Last green `main-t3`: `{GREEN}`', body)
        self.assertIn('abc1234 Merge pull request #1', body)
        state = M.issue_state({'body': body})
        self.assertEqual(state['first_failed'], SHA)
        self.assertEqual(state['failed'], ['SpokenMarginsAppTests/Foo/testBar'])
        self.assertEqual(M.issue_title(SHA), 'Main T3 failed on aaaaaaa')

    def test_an_update_keeps_the_first_failing_commit(self):
        body = M.issue_body('e' * 40, 'u', self.results, [], None, [], first_failed=SHA)
        self.assertEqual(M.issue_state({'body': body})['first_failed'], SHA)
        self.assertIn('none in the last 300 commits', body)

    def test_a_build_failure_lists_what_the_run_said(self):
        body = M.issue_body(SHA, 'u', {'passed': 0, 'failed': []}, ['Build before simulator boot: error'], None, [])
        self.assertIn('- Build before simulator boot: error', body)

    def test_the_body_fits_githubs_limit(self):
        many = {'passed': 0, 'failed': [(f'T/C/test{i}', ['m' * 400]) for i in range(500)]}
        self.assertLessEqual(len(M.issue_body(SHA, 'u', many, ['d'] * 100, GREEN, ['x' * 200] * 500)), M.BODY_LIMIT)

    def test_dedupe_finds_only_the_trusted_marked_open_issue(self):
        ours = {'number': 7, 'body': M.issue_body(SHA, 'u', self.results, [], None, []),
                'user': {'login': 'github-actions[bot]'}, 'author_association': 'NONE'}
        stranger = dict(ours, number=3, user={'login': 'someone'}, author_association='NONE')
        unmarked = dict(ours, number=2, body='Main T3 failed on aaaaaaa')
        pull = dict(ours, number=1, pull_request={})
        self.assertEqual(M.find_open_issue([stranger, unmarked, pull, ours])['number'], 7)
        self.assertIsNone(M.find_open_issue([stranger, unmarked, pull]))
        collaborator = dict(stranger, number=5, author_association='MEMBER')
        self.assertEqual(M.find_open_issue([ours, collaborator])['number'], 5)

    def test_a_tampered_state_marker_reads_as_none(self):
        self.assertEqual(M.issue_state({'body': '<!-- main-t3-state: {not json} -->'}), {})
        self.assertEqual(M.issue_state(None), {})

    def test_still_failing_note_names_new_and_fixed_tests(self):
        note = M.still_failing_note('e' * 40, 'u', self.results, ['SpokenMarginsAppTests/Old/testGone'])
        self.assertIn('Newly failing: Foo/testBar.', note)
        self.assertIn('Now passing: Old/testGone.', note)


class LaneRunnerCouplingTests(unittest.TestCase):
    """main_t3.py drives lane_t3.py's T3 machinery; a rename there must fail here, not on the hosted Mac."""

    def test_the_lane_runner_still_has_what_the_main_run_calls(self):
        lane = M.load_lane_t3()
        for name in ('_run_t3_grouped', 'log_retry_passes', 'RepoTally', 'T3_TIMEOUT'):
            with self.subTest(name=name):
                self.assertTrue(hasattr(lane, name))
        self.assertEqual(sorted(lane.PLANS), sorted(M.PLANS))

    def test_an_empty_selector_list_runs_the_whole_plan(self):
        lane = M.load_lane_t3()
        _, _, ran, _ = lane.run_plans({'app': []}, lambda plan, selectors, output: manifest(passed=['T/A/test1']),
                                      Path('/nonexistent'))
        self.assertEqual(len(ran), 1)
        self.assertIn('1 passed', ran[0])


# The two lines main-t3 ended on, on 2b42a32 on 2026-11-28 (runs 46202525033 and 46203035950).
NOT_READY = ('Template or clone failed: not ready after 900s; shut down (not marked unsafe). '
             'Memory pressure at boot: normal.')
UNSAFE = 'Template or clone failed: The T3 template was unsafe or did not shut down; it was deleted and no clone was made.'
BUILT = 'shared build before simulator boot took 3m1s (reused: True); evidence: x/manifest.json'
# The lines hosted T3 ended on when `simctl shutdown` of the template timed out under overload (#4438): PR #4411's
# reports pr4411-r43943880108 and pr4411-r44005132790, and branch-t3 run 46572515799 on #5559.
SHUTDOWN_TIMEOUT_4411_A = ("Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', "
                           "'E449AC94-0000-0000-0000-000000000000']' timed out after 120 seconds. Runner overloaded: the "
                           "load average 634.257 is above the overload line of 48 (16 per CPU); this is the machine, not this PR")
SHUTDOWN_TIMEOUT_4411_B = ("Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', "
                           "'56FF4386-0000-0000-0000-000000000000']' timed out after 120 seconds. Runner overloaded: the "
                           "load average 637.901 is above the overload line of 48 (16 per CPU); this is the machine, not this PR")
SHUTDOWN_TIMEOUT_5559 = ("Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', "
                         "'5F1CAAB8-7080-4A93-B33A-70F1AE334BB8']' timed out after 120 seconds. Runner overloaded: the "
                         "load average 247.735 is above the overload line of 48 (16 per CPU); this is the machine, not this PR")


class FakeLane:
    """lane_t3.py with _run_t3_grouped replaced by scripted outcomes; records each request id."""

    T3_TIMEOUT = 0

    def __init__(self, *outcomes):
        self.outcomes, self.requests, self.waits = list(outcomes), [], []

    def overload_line(self):
        return 48

    def wait_for_quiet_runner(self, line):
        self.waits.append((line, len(self.requests)))
        return 120.0, 30.5

    @staticmethod
    def duration(seconds):
        return f'{int(seconds) // 60}m{int(seconds) % 60}s'

    def _run_t3_grouped(self, grouped, request_id, evidence):
        self.requests.append(request_id)
        (evidence / 'simulator-clone.log').write_text(f'clone log of {request_id}\n')
        return self.outcomes.pop(0)


class TemplateRetryTests(unittest.TestCase):
    """#5469: a template or clone fault before any test gets one more template in the same job, never more."""

    def test_which_runs_get_one_more_template(self):
        def unsafe(why):
            return UNSAFE.replace('shut down;', f'shut down ({why});')

        cases = [
            (('INCONCLUSIVE', 'no simulator', [BUILT, NOT_READY]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe('state Booted after release')]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe("gone from simctl's device list after release")]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe('no reason recorded')]), True),
            # A crash report, a watcher stop or an already-retried stall was judged stop-worthy: no second template.
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe('late crash report SpringBoard-1.ips')]), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe('marked unsafe: SpringBoard restarted (pid 1 -> 2) after boot')]), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, unsafe('marked unsafe: late crash report for template boot: x.ips; state Booted after release')]), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, 'Template or clone failed: SpringBoard-2.ips while booting. The device is shut down and marked unsafe.']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, 'Template or clone failed: Boot stall, then the one retry on a fresh device (B) failed too: the device shut itself down 30s into its boot. First boot (A): not ready after 900s']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, NOT_READY + ' Look: a possible crash flood.']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, UNSAFE]), False),  # the old message, which said no reason
            # #4438: a simctl call that timed out names no crash, so it gets one more template.
            (('INCONCLUSIVE', 'no simulator', [BUILT, "Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', 'X']' timed out after 120 seconds"]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, SHUTDOWN_TIMEOUT_4411_A]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, SHUTDOWN_TIMEOUT_4411_B]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, SHUTDOWN_TIMEOUT_5559]), True),
            (('INCONCLUSIVE', 'no simulator', [BUILT, "Template or clone failed: Command '['xcrun', 'simctl', 'clone', 'X', 'Y']' timed out after 120 seconds"]), True),
            # A timeout next to a crash word still gets no second template.
            (('INCONCLUSIVE', 'no simulator', [BUILT, 'Template or clone failed: the release timed out after 120 seconds. The device is marked unsafe: crashed during boot: SpringBoard-1.ips']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, 'Template or clone failed: the release timed out after 120 seconds. The device is marked unsafe: no reason recorded']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, 'Template or clone failed: the shutdown after a stop timed out after 120 seconds. The device is marked unsafe: simctl boot hung for 120s']), False),
            (('INCONCLUSIVE', 'no simulator', [BUILT, "Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', 'X']' timed out after 120 seconds", 'Template or clone failed: SpringBoard-2.ips while booting.']), False),
            (('INCONCLUSIVE', 'no simulator', ['Build before simulator boot: timed out']), False),
            (('INCONCLUSIVE', 'no simulator', ["The Mac's simulator slots stayed busy"]), False),
            (('INCONCLUSIVE', 'cloned iPhone 17, iOS 26.5', [BUILT, 'XCTest never connected']), False),
            (('FAIL', 'no simulator', [BUILT, NOT_READY]), False),
            (('PASS', 'cloned iPhone 17, iOS 26.5', [BUILT]), False),
            (('INCONCLUSIVE', 'no simulator', []), False),
        ]
        for (verdict, where, details), expected in cases:
            with self.subTest(verdict=verdict, where=where, details=details):
                self.assertEqual(M.template_fault_retry(verdict, where, details), expected)

    def run_suite(self, lane):
        import tempfile
        from unittest import mock
        folder = Path(tempfile.mkdtemp())
        marks = getattr(lane, 'marks', None) or [set(), set()] * 4
        with mock.patch.object(M, 'load_lane_t3', return_value=lane), \
                mock.patch.object(M, 'unsafe_marks', side_effect=marks), \
                mock.patch.object(M, 'collect_results', return_value={'passed': 5, 'failed': [], 'retried': []}):
            return M.run_suite(SHA, '42', folder, log_retries=False), folder

    def test_a_device_marked_unsafe_during_the_attempt_gets_no_second_template(self):
        # #4438 audit on 7d4bb58: a crash stop, then a cleanup release whose shutdown timed out; the details show only
        # the timeout, but the unsafe mark made during the attempt still refuses the retry.
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, SHUTDOWN_TIMEOUT_4411_A], 'none', ''))
        lane.marks = [{'OLD'}, {'OLD', 'NEW'}]
        (verdict, _, _, _, _), _ = self.run_suite(lane)
        self.assertEqual((verdict, len(lane.requests), lane.waits), ('INCONCLUSIVE', 1, []))

    def test_an_unsafe_mark_from_before_the_attempt_does_not_block_the_retry(self):
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, SHUTDOWN_TIMEOUT_4411_A], 'none', ''),
                        ('PASS', 'cloned iPhone 17, iOS 26.5', 'app: 5 passed', [BUILT], 'none', 'cc'))
        lane.marks = [{'OLD'}, {'OLD'}]
        (verdict, _, _, _, _), _ = self.run_suite(lane)
        self.assertEqual((verdict, len(lane.requests)), ('PASS', 2))

    def test_a_template_fault_then_a_good_template_passes(self):
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, NOT_READY], 'none', ''),
                        ('PASS', 'cloned iPhone 17, iOS 26.5', 'app: 5 passed', [BUILT], 'none', 'cc'))
        (verdict, ran, details, _, _), folder = self.run_suite(lane)
        self.assertEqual(verdict, 'PASS')
        self.assertEqual(lane.requests, [f'main-{SHA[:7]}-42', f'main-{SHA[:7]}-42-r'])
        self.assertIn('Template retry (#5469): attempt 1 ended before any test: ' + NOT_READY, details)
        self.assertEqual((folder / 'simulator-clone-attempt-1.log').read_text(), f'clone log of main-{SHA[:7]}-42\n')
        self.assertEqual(M.description('success', {'passed': 5}, details), '5 passed')

    def test_two_template_faults_end_as_a_runner_fault_naming_the_second(self):
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, NOT_READY], 'none', ''),
                        ('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, UNSAFE], 'none', ''))
        (verdict, _, details, _, _), _ = self.run_suite(lane)
        self.assertEqual(verdict, 'INCONCLUSIVE')
        self.assertEqual(len(lane.requests), 2)  # one retry, never a third template
        self.assertEqual(M.VERDICT_STATE[verdict], 'error')
        self.assertTrue(M.description('error', {}, details).startswith('runner fault: Template or clone failed: The T3'))

    def test_a_shutdown_timeout_under_overload_waits_for_the_load_then_retries_once(self):
        # #4438: both #4411 reports, in a row, as one job would meet them: one retry, after the load wait.
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, SHUTDOWN_TIMEOUT_4411_A], 'none', ''),
                        ('PASS', 'cloned iPhone 17, iOS 26.5', 'app: 5 passed', [BUILT], 'none', 'cc'))
        (verdict, _, details, _, _), _ = self.run_suite(lane)
        self.assertEqual(verdict, 'PASS')
        self.assertEqual(lane.waits, [(48, 1)])  # waited after the first attempt, before the second
        retry = [d for d in details if d.startswith('Template retry')]
        self.assertEqual(retry, ['Template retry (#5469): attempt 1 ended before any test: ' + SHUTDOWN_TIMEOUT_4411_A
                                 + ' Waited 2m0s for the load to fall before the retry (load then 30.5).'])

    def test_two_shutdown_timeouts_stay_inconclusive_and_report_both(self):
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, SHUTDOWN_TIMEOUT_4411_A], 'none', ''),
                        ('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, SHUTDOWN_TIMEOUT_4411_B], 'none', ''))
        (verdict, _, details, _, _), _ = self.run_suite(lane)
        self.assertEqual((verdict, len(lane.requests)), ('INCONCLUSIVE', 2))
        self.assertIn(SHUTDOWN_TIMEOUT_4411_B, details)
        self.assertTrue(any(SHUTDOWN_TIMEOUT_4411_A in d for d in details if d.startswith('Template retry')))

    def test_a_timeout_with_no_overload_retries_without_waiting(self):
        plain = "Template or clone failed: Command '['xcrun', 'simctl', 'shutdown', 'X']' timed out after 120 seconds"
        lane = FakeLane(('INCONCLUSIVE', 'no simulator', 'nothing', [BUILT, plain], 'none', ''),
                        ('PASS', 'cloned iPhone 17, iOS 26.5', 'app: 5 passed', [BUILT], 'none', 'cc'))
        (verdict, _, _, _, _), _ = self.run_suite(lane)
        self.assertEqual((verdict, len(lane.requests), lane.waits), ('PASS', 2, []))

    def test_a_fault_after_the_plans_started_is_never_retried(self):
        # A release that hung after both plans ran lands on the same 'no simulator' path (lane_t3.py); the plans
        # must not run twice.
        self.assertFalse(M.template_fault_retry('INCONCLUSIVE', 'no simulator', [BUILT, NOT_READY], plans_started=True))
        import tempfile
        folder = Path(tempfile.mkdtemp())
        (folder / 'verify-build').mkdir()
        self.assertFalse(M.plans_started(folder))
        (folder / 'verify-app').mkdir()
        self.assertTrue(M.plans_started(folder))

    def test_a_real_failure_is_never_retried(self):
        lane = FakeLane(('FAIL', 'cloned iPhone 17, iOS 26.5', 'app: 1 failed', [BUILT, 'A/testB failed'], 'none', ''))
        (verdict, _, _, _, _), _ = self.run_suite(lane)
        self.assertEqual((verdict, len(lane.requests)), ('FAIL', 1))


def job(name, conclusion='success', hours_ago=1.0, status='completed'):
    started = NOW - datetime.timedelta(hours=hours_ago)
    return {'name': name, 'status': status, 'conclusion': conclusion, 'started_at': started.strftime('%Y-%m-%dT%H:%M:%SZ')}


def run(run_id, hours_ago, *jobs):
    created = NOW - datetime.timedelta(hours=hours_ago)
    return {'id': run_id, 'created_at': created.strftime('%Y-%m-%dT%H:%M:%SZ'), 'jobs': list(jobs)}


DECIDE = 'decide: has main moved since its last main-t3?'
T3 = 'main-t3: the whole app suite on main'
FLOOR = datetime.timedelta(minutes=M.FLOOR_MINUTES)


def listing(runs, url):
    """GitHub's run listing for `url`, filtered by its `status` parameter."""
    wanted = url.partition('status=')[2].partition('&')[0]
    return json.dumps({'workflow_runs': [r for r in runs if not wanted or r.get('status') == wanted]})


class PushFloorTests(unittest.TestCase):
    """#4839: a push to main starts main-t3, but two simulator runs are never closer than the floor. Without the
    floor, a day of merges would start a 100-minute run per merge."""

    def start(self, runs, current=''):
        return M.recent_work_start(runs, NOW, FLOOR, current)

    def test_no_recent_run_means_no_floor(self):
        self.assertIsNone(self.start([]))

    def test_a_simulator_run_inside_the_floor_holds_the_push(self):
        self.assertIsNotNone(self.start([run(1, 2.5, job(DECIDE), job(T3, hours_ago=2.4))]))

    def test_a_run_older_than_the_floor_does_not(self):
        self.assertIsNone(self.start([run(1, 3.5, job(DECIDE), job(T3, hours_ago=3.4))]))

    def test_a_run_whose_simulator_job_was_skipped_did_no_work(self):
        # the decide job said "already tested", so the t3 job never started
        self.assertIsNone(self.start([run(1, 0.5, job(DECIDE), job(T3, conclusion='skipped'))]))

    def test_a_cancelled_simulator_job_did_no_work(self):
        self.assertIsNone(self.start([run(1, 0.5, job(T3, conclusion='cancelled'))]))

    def test_a_run_still_going_counts_even_when_it_began_long_ago_within_the_floor(self):
        running = job(T3, conclusion=None, status='in_progress', hours_ago=1.7)
        self.assertIsNotNone(self.start([run(1, 1.8, job(DECIDE), running)]))

    def test_this_run_does_not_hold_itself(self):
        self.assertIsNone(self.start([run(7, 0.1, job(DECIDE), job(T3, conclusion=None, status='queued'))], current='7'))

    def test_only_the_simulator_job_counts_not_any_job(self):
        self.assertIsNone(self.start([run(1, 0.5, job(DECIDE))]))

    def test_it_returns_the_newest_start(self):
        found = self.start([run(1, 2.5, job(T3, hours_ago=2.4)), run(2, 1.5, job(T3, hours_ago=1.4))])
        self.assertEqual(found, NOW - datetime.timedelta(hours=1.4))

    def test_a_job_with_no_start_time_uses_its_runs_creation(self):
        queued = {'name': T3, 'status': 'queued', 'conclusion': None, 'started_at': None}
        self.assertIsNotNone(self.start([run(1, 0.2, queued)]))


class KickTests(unittest.TestCase):
    """A push to main dispatches main-t3.yml unless a run did simulator work inside the floor. The Mac runs stay in
    main-t3.yml's one concurrency group. (Four audits of an earlier design, where push runs sat in a group of their own
    beside the ticks, each found a new way two concurrent runs could write the wrong result; one group, in order,
    removes the class, and a dispatched run decides from the head's own status like a tick.)"""

    def kick(self, runs, floor_minutes=M.FLOOR_MINUTES, listed=()):
        import argparse
        from unittest import mock
        dispatched = []

        class FixedNow(datetime.datetime):
            @classmethod
            def now(cls, tz=None):
                return NOW
        clock = type('clock', (), {'datetime': FixedNow, 'timezone': datetime.timezone, 'timedelta': datetime.timedelta})
        def fake_gh(*args, **kw):
            if args[0] == 'api':
                return listing(listed, args[1])
            dispatched.append(args)
            return ''
        with mock.patch.object(M, 'recent_runs', lambda now, floor: runs), \
                mock.patch.object(M, 'gh', fake_gh), \
                mock.patch.object(M, 'repo', lambda: 'o/r'), \
                mock.patch.object(M, 'write_summary', lambda text: None), \
                mock.patch.object(M, 'datetime', clock):
            M.command_kick(argparse.Namespace(floor_minutes=floor_minutes, ref='main'))
        return dispatched

    def test_with_no_run_inside_the_floor_it_dispatches_main_t3_on_the_trunk(self):
        self.assertEqual(self.kick([]), [('workflow', 'run', 'main-t3.yml', '-R', 'o/r', '--ref', 'main')])

    def test_a_simulator_run_inside_the_floor_holds_the_push(self):
        self.assertEqual(self.kick([run(1, 2.5, job(DECIDE), job(T3, hours_ago=2.4))]), [])

    def test_a_run_that_only_decided_to_skip_does_not_hold_the_push(self):
        self.assertEqual(len(self.kick([run(1, 0.5, job(DECIDE), job(T3, conclusion='skipped'))])), 1)

    def test_a_run_older_than_the_floor_does_not(self):
        self.assertEqual(len(self.kick([run(1, 3.5, job(T3, hours_ago=3.4))])), 1)

    def test_a_waiting_rerun_of_a_run_older_than_the_floor_holds_the_push(self):
        """#6898: a push's dispatch cancelled a re-run of launch jobs that was waiting in the concurrency group. The
        re-run keeps its run's old `created_at`, so recent_runs never sees it."""
        rerun = {'id': 5, 'status': 'pending', 'event': 'workflow_dispatch', 'run_attempt': 2,
                 'created_at': '2026-01-01T00:00:00Z'}
        self.assertEqual(self.kick([], listed=[rerun]), [])

    def test_a_run_waiting_in_any_state_holds_the_push(self):
        for status in M.WAITING_STATES:
            self.assertEqual(self.kick([], listed=[{'id': 5, 'status': status}]), [], status)

    def test_a_run_going_or_done_does_not_hold_the_push_as_waiting(self):
        runs = [{'id': 5, 'status': 'completed'}, {'id': 6, 'status': 'in_progress'}]
        self.assertEqual(len(self.kick([], listed=runs)), 1)

    def test_it_reads_and_writes_no_commit_status(self):
        # it must not claim, settle or touch the head's status: that is main-t3.yml's, one run at a time
        import inspect
        source = inspect.getsource(M.command_kick)
        self.assertNotIn('set_status', source)
        self.assertNotIn('statuses(', source)


class WorkflowTests(unittest.TestCase):
    """main-t3.yml is the trunk's one simulator run (owner, 2026-11-18)."""
    ROOT = Path(__file__).resolve().parents[2]

    def load(self, name):
        import yaml
        data = yaml.safe_load((self.ROOT / '.github/workflows' / name).read_text())
        return data.get('on', data.get(True))  # PyYAML reads a bare `on:` key as True

    def test_it_ticks_every_3_hours_and_before_the_owners_phone_builds(self):
        crons = [c['cron'] for c in self.load('main-t3.yml')['schedule']]
        self.assertEqual(crons, ['17 */3 * * *', '30 13 * * *', '30 22 * * *'])  # 6:30 and 15:30 America/Phoenix

    def test_main_t3_itself_has_no_push_trigger_and_one_concurrency_group_for_every_run(self):
        # Push-started runs in a group of their own ran beside the ticks and raced them (four audits of 4844). Every
        # Mac run is in this one group, and the push only dispatches.
        import yaml
        data = yaml.safe_load((self.ROOT / '.github/workflows/main-t3.yml').read_text())
        self.assertNotIn('push', self.load('main-t3.yml'))
        self.assertEqual(data['concurrency'], {'group': 'main-t3', 'cancel-in-progress': False})
        # The bisect job (#4574) runs in the same run, so the group holds every probe too; no job has a group of its own.
        self.assertEqual(sorted(data['jobs']), ['bisect', 'decide', 'release-launch', 'release-launch-again',
                                                'release-launch-status', 'release-launch-unplaced', 'retry', 't3'])  # release-launch: #6028; its two parts' joined status: #6176
        self.assertEqual(data['jobs']['release-launch']['if'], "needs.decide.outputs.launch == 'true'")
        self.assertIn('launch', data['jobs']['decide']['outputs'])
        self.assertIn('launch_only', self.load('main-t3.yml')['workflow_dispatch']['inputs'])  # #6028
        self.assertIn('$LAUNCH_ONLY', (self.ROOT / '.github/workflows/main-t3.yml').read_text())
        self.assertEqual([name for name, job in data['jobs'].items() if 'concurrency' in job], [])
        self.assertEqual(data['jobs']['decide']['permissions'], {'contents': 'read', 'statuses': 'read'})

    def test_a_push_to_main_dispatches_main_t3_through_its_own_small_workflow(self):
        import yaml
        text = (self.ROOT / '.github/workflows/main-t3-push.yml').read_text()
        data = yaml.safe_load(text)
        self.assertEqual(self.load('main-t3-push.yml'), {'push': {'branches': ['main']}})
        (job,) = data['jobs'].values()
        self.assertEqual(job['runs-on'], 'ubuntu-latest')
        self.assertEqual(job['permissions'], {'contents': 'read', 'actions': 'write'})
        self.assertEqual(data['concurrency']['cancel-in-progress'], False)
        self.assertIn('main_t3.py kick', job['steps'][-1]['run'])
        self.assertNotIn('statuses', text.split('permissions:', 2)[-1].split('jobs:')[0])

    def test_the_floor_names_the_simulator_job_the_workflow_has(self):
        import yaml
        jobs = yaml.safe_load((self.ROOT / '.github/workflows/main-t3.yml').read_text())['jobs']
        self.assertTrue(jobs['t3']['name'].startswith(M.RUN_JOB_PREFIX))
        self.assertFalse(jobs['decide']['name'].startswith(M.RUN_JOB_PREFIX))

    def jobs(self):
        import yaml
        return yaml.safe_load((self.ROOT / '.github/workflows/main-t3.yml').read_text())['jobs']

    def test_the_bisect_job_runs_only_after_a_red_t3_and_never_after_an_error(self):
        """#4574: `error` and `success` prove nothing about a culprit; only `failure` names merges to bisect."""
        jobs = self.jobs()
        self.assertEqual(jobs['t3']['outputs']['state'], '${{ steps.run.outputs.state }}')
        bisect = jobs['bisect']
        self.assertEqual(bisect['needs'], ['decide', 't3'])  # t3 needs decide, so the trunk gate still holds
        # !cancelled(), not always(): a run the owner cancels must not hold a Mac and the concurrency group for
        # 4 hours or open a revert (audit on b0d3d2f). It still runs after the failed t3 job a red main makes.
        self.assertEqual(bisect['if'], "${{ !cancelled() && needs.t3.outputs.state == 'failure' }}")

    def test_a_runner_fault_dispatches_one_retry_and_a_real_failure_never_does(self):
        """#5671: two runner faults in a row on 12-02 left main unchecked for hours, each waiting for the next tick.
        The retry job starts one more run after `error` or a setup step that died before the suite (no state, not
        started), never after a test failure (that is the bisect job's), a green suite, a suite that began and was
        killed (a timeout), or from a run that is itself the retry."""
        jobs = self.jobs()
        self.assertEqual(jobs['t3']['outputs']['started'], '${{ steps.run.outputs.started }}')
        retry = jobs['retry']
        self.assertEqual(retry['needs'], ['decide', 't3'])
        # `abandoned` (what `needs` calls a job no hosted Mac took, #7074) and `cancelled` too (#7042). The script then reads why, so a person's cancel does nothing.
        self.assertEqual(retry['if'], "${{ always() && !inputs.retry_of && needs.decide.outputs.run == 'true' && "
                         "(needs.t3.result == 'abandoned' || needs.t3.result == 'cancelled' || (!cancelled() && needs.t3.result == 'failure' && "
                         "(needs.t3.outputs.state == 'error' || "
                         "(needs.t3.outputs.state == '' && needs.t3.outputs.started != 'true')))) }}")
        self.assertEqual(retry['runs-on'], 'ubuntu-latest')
        self.assertEqual(retry['permissions'], {'contents': 'read', 'actions': 'write', 'checks': 'read'})  # no status or issue write
        self.assertEqual(retry['env']['T3_RESULT'], '${{ needs.t3.result }}')
        self.assertEqual(retry['env']['SHA'], '${{ needs.decide.outputs.sha }}')  # the faulted commit, not a newer head
        self.assertIn('scripts/main_t3.py retry --sha "$SHA" --run-id "$GITHUB_RUN_ID"', retry['steps'][-1]['run'])
        self.assertIn('--t3-result "$T3_RESULT"', retry['steps'][-1]['run'])

    def retry(self, runs, force=False, result='failure', annotations=()):
        import argparse
        from unittest import mock
        dispatched, summary = [], []

        def fake_gh(*args, **kw):
            if args[0] == 'api' and args[1] == 'repos/o/r/actions/runs/9/jobs?per_page=100':
                return json.dumps({'jobs': [{'id': 1, 'name': 'decide: has main moved since its last main-t3?'},
                                            {'id': 2, 'name': 'main-t3: the whole app suite on main'}]})
            if args[0] == 'api' and '/check-runs/' in args[1]:
                self.assertEqual(args[1], 'repos/o/r/check-runs/2/annotations?per_page=100')  # the suite job's own
                if annotations is None:
                    raise RuntimeError('HTTP 502')
                return json.dumps([{'annotation_level': 'failure', 'message': m} for m in annotations])
            if args[0] == 'api':
                return listing(runs, args[1])
            dispatched.append(args)
            return ''
        with mock.patch.object(M, 'gh', fake_gh), mock.patch.object(M, 'repo', lambda: 'o/r'), \
                mock.patch.object(M, 'write_summary', summary.append):
            M.command_retry(argparse.Namespace(sha='a' * 40, run_id='9', force=force, ref='main', t3_result=result))
        return dispatched, ' '.join(summary)

    def test_the_retry_dispatches_the_faulted_commit_marked_as_the_retry(self):
        dispatched, summary = self.retry([{'id': 9, 'status': 'in_progress', 'event': 'schedule'},
                                          {'id': 8, 'status': 'completed', 'event': 'schedule'}])
        self.assertEqual(dispatched, [('workflow', 'run', 'main-t3.yml', '-R', 'o/r', '--ref', 'main', '-f', 'sha=' + 'a' * 40,
                                       '-f', 'force=false', '-f', 'retry_of=9')])
        self.assertIn('dispatched one retry of run 9', summary)

    def test_a_suite_job_no_hosted_mac_took_is_retried(self):
        """#7042: run 52039719403 (12-27): the job ended `cancelled` with no step run, and main got no result."""
        for result in ('abandoned', 'cancelled'):
            dispatched, summary = self.retry([], result=result, annotations=[
                'The job was not acquired by Runner of type hosted even after multiple attempts'])
            self.assertEqual([d[:3] for d in dispatched], [('workflow', 'run', 'main-t3.yml')], result)
            self.assertIn('retry_of=9', dispatched[0])

    def test_a_cancelled_suite_job_is_not_retried(self):
        """The annotations GitHub wrote on 12-26 for a person's cancel and a newer run; then nothing readable."""
        for annotations in (['The run was canceled by @uncomposed.'],
                            ['Canceling since a higher priority waiting request for main-t3 exists'],
                            ['The job was not acquired by Runner of type hosted', 'The operation was canceled.'],
                            [], None):
            for result in ('abandoned', 'cancelled'):
                dispatched, summary = self.retry([], result=result, annotations=annotations)
                self.assertEqual(dispatched, [], (result, annotations))
                self.assertIn('no retry', summary)

    def test_the_retry_never_cancels_a_waiting_run(self):
        """Audit on 640e3d6: GitHub keeps one pending run per concurrency group and a new one cancels it, so a retry
        dispatched while the 13:30 tick waits would push out the run before the owner's phone build."""
        for status in M.WAITING_STATES:
            dispatched, summary = self.retry([{'id': 9, 'status': 'in_progress'},
                                              {'id': 10, 'status': status, 'event': 'schedule'}])
            self.assertEqual(dispatched, [], status)
            self.assertIn('10 (schedule) is already waiting', summary)

    def test_the_retry_is_not_held_by_its_own_run(self):
        self.assertEqual(M.waiting_runs([{'id': 9, 'status': 'queued'}], '9'), [])

    def test_the_suite_marks_itself_started(self):
        import inspect
        source = inspect.getsource(M.command_run)
        self.assertLess(source.index("write_outputs(started='true')"), source.index('set_status('))

    def test_the_retry_run_says_so_in_its_decision(self):
        inputs = self.load('main-t3.yml')['workflow_dispatch']['inputs']
        self.assertEqual(inputs['retry_of']['default'], '')
        decide = self.jobs()['decide']['steps'][-1]
        self.assertEqual(decide['env']['RETRY_OF'], '${{ inputs.retry_of }}')
        self.assertIn('${RETRY_OF:+--retry-of "$RETRY_OF"}', decide['run'])
        self.assertEqual(M.retry_note(''), '')
        self.assertIn('the one retry of run 46850538209 after its runner fault', M.retry_note('46850538209'))

    def test_the_bisect_job_has_its_own_clock_history_and_the_rights_it_uses(self):
        jobs = self.jobs()
        bisect = jobs['bisect']
        self.assertEqual(bisect['timeout-minutes'], 240)  # scripts/main_t3_bisect.py's budget assumes 240
        self.assertEqual(bisect['runs-on'], jobs['t3']['runs-on'])
        self.assertEqual(bisect['permissions'], {'contents': 'read', 'statuses': 'read', 'issues': 'write', 'actions': 'read'})
        # The App's key lives in this environment, like the decide job's.
        self.assertEqual(bisect['environment'], jobs['decide']['environment'])
        checkout = bisect['steps'][0]
        self.assertEqual(checkout['with']['fetch-depth'], 0)
        self.assertEqual(checkout['with']['ref'], '${{ needs.decide.outputs.sha }}')
        # Probes build older commits with the t3 job's Swift packages (#4664).
        self.assertEqual(bisect['env']['SM_SPM_DIR'], jobs['t3']['env']['SM_SPM_DIR'])
        self.assertIn('Restore the Swift packages', [step.get('name') for step in bisect['steps']])

    def test_the_bisect_job_reads_the_red_runs_evidence_and_runs_the_script_without_a_status_write(self):
        text = (self.ROOT / '.github/workflows/main-t3.yml').read_text()
        bisect = text[text.index('\n  bisect:'):]
        self.assertIn('gh run download "$GITHUB_RUN_ID" --name main-t3-evidence', bisect)
        self.assertIn('scripts/main_t3_bisect.py bisect --sha "$SHA" --run-url "$RUN_URL" --evidence "$EVIDENCE"', bisect)
        self.assertNotIn('statuses: write', bisect)  # main-t3's status stays as the t3 job set it
        self.assertNotIn('cache/save', bisect)  # probes build old commits; only a green main saves the cache

    def test_the_revert_token_is_minted_after_the_bisection_and_reaches_only_the_revert_step(self):
        """An App installation token lives one hour and a bisection up to four: minted before it, the token would have
        expired by the time the revert pushes. No probe of an older commit runs with a write token either."""
        import sys
        sys.path.insert(0, str(self.ROOT / 'scripts'))
        import main_t3_bisect
        steps = self.jobs()['bisect']['steps']
        names = [step.get('name') for step in steps]
        bisect_at, mint_at, revert_at = (names.index('Bisect the red commit'), names.index('The App token for the revert'),
                                         names.index('Revert the culprit'))
        self.assertLess(bisect_at, mint_at)
        self.assertEqual(revert_at, mint_at + 1)
        mint, revert = steps[mint_at], steps[revert_at]
        self.assertTrue(mint['uses'].startswith('actions/create-github-app-token@'))
        self.assertEqual(mint['uses'], self.jobs()['decide']['steps'][0]['uses'])  # one pinned version
        self.assertTrue(mint['continue-on-error'])  # no token: the culprit issue says why, the job stays as it was
        self.assertEqual({k: v for k, v in mint['with'].items() if k.startswith('permission-')},
                         {'permission-contents': 'write', 'permission-pull-requests': 'write',
                          'permission-issues': 'write'})
        self.assertEqual(revert['env'][main_t3_bisect.REVERT_TOKEN_ENV], '${{ steps.revert-token.outputs.token }}')
        self.assertIn('scripts/main_t3_bisect.py revert --evidence "$EVIDENCE"', revert['run'])
        # Both run only when `bisect` left a request, under the file name the script writes.
        for step in (mint, revert):
            self.assertEqual(step['if'], "steps.bisect.outputs.revert == 'true'")
        self.assertIn(f'"$EVIDENCE/{main_t3_bisect.REVERT_REQUEST}"', steps[bisect_at]['run'])
        # The token and the key appear nowhere else in the job.
        text = (self.ROOT / '.github/workflows/main-t3.yml').read_text()
        bisect_text = text[text.index('\n  bisect:'):]
        self.assertEqual(bisect_text.count('steps.revert-token.outputs.token'), 1)
        self.assertEqual(bisect_text.count('secrets.SM_APP_PRIVATE_KEY'), 1)
        self.assertNotIn(main_t3_bisect.REVERT_TOKEN_ENV, str(self.jobs()['bisect']['env']))

    def test_hosted_integration_no_longer_runs_on_a_push(self):
        self.assertEqual(list(self.load('hosted-integration.yml')), ['workflow_dispatch'])


CERT_LOG = '''Resolve Package Graph
failed downloading 'https://download.onnxruntime.ai/pod-archive-onnxruntime-c-1.24.2.zip' which is required by binary target 'onnxruntime': downloadError("The certificate for this server is invalid.")
xcodebuild: error: Could not resolve package dependencies:
  failed downloading 'https://download.onnxruntime.ai/pod-archive-onnxruntime-c-1.24.2.zip' which is required by binary target 'onnxruntime': downloadError("The certificate for this server is invalid.")
'''


class PackageFetchFaultTests(unittest.TestCase):
    """#4664: run 44855924738 on 915828e failed in 67 s on a TLS certificate error from download.onnxruntime.ai and
    stayed red until main moved. A network fault while resolving packages is a runner fault (`error`, one retry)."""
    NONE = {'passed': 0, 'failed': [], 'retried': []}

    def test_a_download_or_certificate_error_while_resolving_is_a_fetch_fault(self):
        self.assertTrue(M.package_fetch_fault(CERT_LOG))
        for cause in ('Could not resolve host: github.com', 'The network connection was lost.', 'Failed to clone',
                      'fatal: unable to access https://github.com/x/y.git', 'The operation timed out.',
                      'Connection reset by peer'):
            with self.subTest(cause=cause):
                self.assertTrue(M.package_fetch_fault(f'xcodebuild: error: Could not resolve package dependencies:\n  {cause}'))

    def test_a_resolution_error_with_no_network_cause_is_main_s_own(self):
        for text in ('xcodebuild: error: Could not resolve package dependencies:\n  Dependencies could not be resolved '
                     'because no versions of x match the requirement 9.9.9',
                     'xcodebuild: error: Could not resolve package dependencies:',
                     '',
                     'error: failed downloading a model file',  # not a package resolution error
                     'FollowListsScreen.swift:33:37: error: function declares an opaque return type'):
            with self.subTest(text=text[:40]):
                self.assertFalse(M.package_fetch_fault(text))

    def test_only_a_run_that_ran_no_test_becomes_a_runner_fault(self):
        self.assertEqual(M.state_after_build_fault('failure', self.NONE, True), 'error')
        self.assertEqual(M.state_after_build_fault('failure', self.NONE, False), 'failure')
        self.assertEqual(M.state_after_build_fault('failure', {'passed': 5, 'failed': [], 'retried': []}, True), 'failure')
        self.assertEqual(M.state_after_build_fault('failure', {'passed': 0, 'failed': ['A/testB'], 'retried': []}, True), 'failure')
        self.assertEqual(M.state_after_build_fault('success', {'passed': 5, 'failed': [], 'retried': []}, True), 'success')
        self.assertEqual(M.state_after_build_fault('error', self.NONE, True), 'error')

    def test_it_reads_the_build_log_in_the_evidence_folder(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            evidence = Path(folder)
            self.assertFalse(M.fetch_fault_in_builds(evidence))
            (evidence / 'verify-build').mkdir()
            (evidence / 'verify-build' / 'build-for-testing.log').write_text('error: type mismatch')
            self.assertFalse(M.fetch_fault_in_builds(evidence))
            (evidence / 'verify-build' / 'build-for-testing.log').write_text(CERT_LOG)
            self.assertTrue(M.fetch_fault_in_builds(evidence))

    def test_the_faulted_commit_runs_again_once_then_waits(self):
        self.assertTrue(M.should_run([status('error')], NOW)[0])
        self.assertFalse(M.should_run([status('error'), status('error', hours_ago=3)], NOW)[0])


class CommandLineTests(unittest.TestCase):
    def test_a_short_sha_is_refused(self):
        with self.assertRaises(SystemExit):
            M.main(['decide', '--sha', 'abc1234'])


if __name__ == '__main__':
    unittest.main()
