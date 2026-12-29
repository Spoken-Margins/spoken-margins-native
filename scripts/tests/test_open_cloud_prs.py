"""#4915 route 1: which pushed cloud branches get a PR opened by the App, and what the PR says."""
import datetime as dt
import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import open_cloud_prs as ocp  # noqa: E402

NOW = dt.datetime(2026, 11, 23, 18, 0, tzinfo=dt.timezone.utc)
FRESH = '2026-11-23T17:00:00Z'
STALE = '2026-11-10T17:00:00Z'
REQUEST = ('PR: Fix the stuck timeline\n\nThe timeline froze after a thermal pause.\n\nCloses #123\n\n'
           'PR-Labels: automerge\nSigned-off-by: Cole <c@example.com>\n')


def empty(oid, message):
    """A commit as GraphQL gives it; request commits change no file."""
    return {'oid': oid, 'message': message, 'additions': 0, 'deletions': 0, 'changedFilesIfAvailable': 0}


def work(oid, message):
    return {'oid': oid, 'message': message, 'additions': 5, 'deletions': 1, 'changedFilesIfAvailable': 1}


def ref(name, when=FRESH, prs=0, tip=None):
    """A ref node. `prs` is a count (no PR list: unreadable unless 0) or a list of (state, head oid) pairs."""
    pulls = ({'totalCount': prs} if isinstance(prs, int)
             else {'totalCount': len(prs),
                   'nodes': [{'state': st, 'headRefOid': head, 'title': f'Earlier PR {head}'} for st, head in prs]})
    return {'name': name, 'associatedPullRequests': pulls, 'target': {'committedDate': when, 'oid': tip}}


class ParseRequestTests(unittest.TestCase):
    def test_title_body_and_labels(self):
        request = ocp.parse_request(REQUEST)
        self.assertEqual(request.title, 'Fix the stuck timeline')
        self.assertEqual(request.body, 'The timeline froze after a thermal pause.\n\nCloses #123')
        self.assertEqual(request.labels, ('automerge',))

    def test_closes_and_part_of_survive(self):
        for line in ('Closes #4915', 'Part of #4915'):
            with self.subTest(line):
                self.assertIn(line, ocp.parse_request(f'PR: t\n\n{line}\n').body)

    def test_markdown_headings_stay_in_the_body(self):
        body = ocp.parse_request('PR: t\n\n## What this changes\n\n- a\n\n## How you checked it\n\nPart of #1').body
        self.assertTrue(body.startswith('## What this changes'))
        self.assertIn('## How you checked it', body)

    def test_neighbouring_subjects(self):
        table = {
            'PR: x\n\nbody': 'x',
            'PR:x\n\nbody': 'x',
            'PR:   spaced title   \n\nbody': 'spaced title',
            'PR:\ttab\n\nbody': 'tab',
            'PR: x\r\n\r\nwindows body\r\n': 'x',
            'PR: Ünïcode – title\n\nbody': 'Ünïcode – title',
            'pr: lower case\n\nbody': None,
            'PR : space before colon\n\nbody': None,
            ' PR: leading space\n\nbody': None,
            'Fix: PR: not at start\n\nbody': None,
            'PR:\n\nbody': None,
            'PR:    \n\nbody': None,
            'PRs: plural\n\nbody': None,
            '': None,
            'PR: no body': None,
            'PR: only trailers\n\nSigned-off-by: a <a@b>': None,
        }
        for message, title in table.items():
            with self.subTest(message):
                request = ocp.parse_request(message)
                self.assertEqual(request.title if request else None, title)
        self.assertIsNone(ocp.parse_request(None))

    def test_long_title_and_body_are_cut_to_github_limits(self):
        request = ocp.parse_request('PR: ' + 'a' * 500 + '\n\n' + 'b' * 70_000)
        self.assertEqual(len(request.title), ocp.TITLE_MAX)
        self.assertEqual(len(request.body), ocp.BODY_MAX)

    def test_only_allowed_labels_are_taken(self):
        # owner-tap stands in for the owner's approval: a session must never be able to ask the bot to add it.
        request = ocp.parse_request('PR: t\n\nbody\n\nPR-Labels: owner-tap, automerge automerge, needs-owner-tap\n')
        self.assertEqual(request.labels, ('automerge',))

    def test_trailers_are_peeled_line_by_line_from_the_bottom(self):
        # `git commit -s` glues Signed-off-by onto a last paragraph that ends in a `Key: value` line.
        request = ocp.parse_request('PR: t\n\nbody\n\nNote: this is prose\nPR-Labels: automerge\n'
                                    'Signed-off-by: A <a@b>\n')
        self.assertEqual(request.body, 'body\n\nNote: this is prose')
        self.assertEqual(request.labels, ('automerge',))

    def test_a_known_key_above_body_text_stays_in_the_body(self):
        request = ocp.parse_request('PR: t\n\nPR-Labels: automerge\nthen prose\n')
        self.assertEqual(request.labels, ())
        self.assertIn('PR-Labels: automerge', request.body)


class SelectionTests(unittest.TestCase):
    def test_recent_branches_with_no_readable_open_pr(self):
        refs = [ref('fresh'), ref('old', when=STALE), ref('merged', prs=1), ref('closed-or-open', prs=2),
                ref('bad name;rm'), {'name': 'no-commit', 'associatedPullRequests': {'totalCount': 0}, 'target': {}},
                {'name': 'missing-count', 'target': {'committedDate': FRESH}}]
        self.assertEqual(ocp.recent_candidates(refs, NOW), ['claude/fresh'])

    def test_age_limit_is_inclusive_of_the_edge(self):
        edge = (NOW - dt.timedelta(days=ocp.MAX_AGE_DAYS)).strftime('%Y-%m-%dT%H:%M:%SZ')
        just_over = (NOW - dt.timedelta(days=ocp.MAX_AGE_DAYS, seconds=1)).strftime('%Y-%m-%dT%H:%M:%SZ')
        self.assertEqual(ocp.recent_candidates([ref('edge', when=edge), ref('over', when=just_over)], NOW),
                         ['claude/edge'])

    def test_only_branches_with_a_request_commit_are_picked(self):
        refs = [ref('asks'), ref('asks-older'), ref('silent'), ref('has-pr', prs=1)]
        histories = {
            'claude/asks': [empty('a1', REQUEST)],
            'claude/asks-older': [work('b2', 'Fix typo'), empty('b1', REQUEST)],
            'claude/silent': [work('c1', 'Work in progress\n\nCloses #9')],
            'claude/has-pr': [empty('d1', REQUEST)],
        }
        self.assertEqual(ocp.pick(refs, histories, NOW), ['claude/asks', 'claude/asks-older'])

    def test_branches_whose_earlier_prs_are_merged_or_closed(self):
        # #5745: a cloud session may push only its own branch, so a follow-up after a merge comes on the same branch.
        refs = [ref('merged-nothing-new', prs=[('MERGED', 'm1')], tip='m1'),
                ref('merged-new-request', prs=[('MERGED', 'n1')], tip='n3'),
                ref('merged-new-work-only', prs=[('MERGED', 'w1')], tip='w2'),
                ref('open', prs=[('OPEN', 'o1')], tip='o2'),
                ref('merged-then-open', prs=[('MERGED', 'p1'), ('OPEN', 'p2')], tip='p3'),
                ref('closed-new-request', prs=[('CLOSED', 'c1')], tip='c2'),
                ref('two-merged-new-request', prs=[('MERGED', 't1'), ('MERGED', 't3')], tip='t4'),
                ref('restarted-from-main', prs=[('MERGED', 'gone')], tip='r2'),
                ref('page-short', prs=[('MERGED', 'x1')], tip='x2')]
        refs[-1]['associatedPullRequests']['totalCount'] = 2  # more PRs than the page shows
        histories = {
            'claude/merged-nothing-new': [empty('m1', REQUEST), work('m0', 'Fix')],
            'claude/merged-new-request': [empty('n3', 'PR: Follow-up\n\nCloses #7'), work('n2', 'More'),
                                          empty('n1', REQUEST), work('n0', 'Fix')],
            'claude/merged-new-work-only': [work('w2', 'More'), empty('w1', REQUEST), work('w0', 'Fix')],
            'claude/open': [empty('o2', REQUEST), empty('o1', REQUEST)],
            'claude/merged-then-open': [empty('p3', REQUEST), empty('p2', REQUEST), empty('p1', REQUEST)],
            'claude/closed-new-request': [empty('c2', REQUEST), empty('c1', REQUEST)],
            'claude/two-merged-new-request': [empty('t4', REQUEST), empty('t3', REQUEST), work('t2', 'x'),
                                              empty('t1', REQUEST)],
            'claude/restarted-from-main': [empty('r2', REQUEST), work('r1', 'New start')],
            'claude/page-short': [empty('x2', REQUEST), empty('x1', REQUEST)],
        }
        self.assertEqual(ocp.recent_candidates(refs, NOW),
                         ['claude/closed-new-request', 'claude/merged-new-request', 'claude/merged-new-work-only',
                          'claude/restarted-from-main', 'claude/two-merged-new-request'])
        self.assertEqual(ocp.pick(refs, histories, NOW),
                         ['claude/closed-new-request', 'claude/merged-new-request', 'claude/restarted-from-main',
                          'claude/two-merged-new-request'])
        oid, request = ocp.find_request(ocp.newer_than_earlier_prs(histories['claude/merged-new-request'], {'n1'}))
        self.assertEqual((oid, request.title), ('n3', 'Follow-up'))

    def test_an_old_request_below_a_merged_head_never_counts_again(self):
        # Squash merges leave the branch's own commits ahead of main; the merged PR's request must not reopen it.
        refs = [ref('b', prs=[('MERGED', 'h')], tip='new')]
        histories = {'claude/b': [work('new', 'Next change'), empty('h', REQUEST), work('h0', 'Fix')]}
        self.assertEqual(ocp.pick(refs, histories, NOW), [])

    def test_a_rebased_or_amended_request_with_an_earlier_pr_title_never_counts(self):
        # A rebase onto main after a squash merge rewrites the merged head (h -> h') and its request (r -> r'), so the
        # head cut finds nothing; the earlier PR's title still marks r' as the request it already opened.
        merged = ref('b', prs=[('MERGED', 'h')], tip="r'")
        merged['associatedPullRequests']['nodes'][0]['title'] = 'Fix the stuck timeline'
        rebased = {'claude/b': [empty("r'", REQUEST), work("w'", 'Fix')]}
        self.assertEqual(ocp.pick([merged], rebased, NOW), [])
        followed = {'claude/b': [empty('n', 'PR: Second part\n\nCloses #5'), work('w2', 'More'),
                                 empty("r'", REQUEST), work("w'", 'Fix')]}
        self.assertEqual(ocp.pick([merged], followed, NOW), ['claude/b'])
        same_title = {'claude/b': [empty('n', REQUEST), work('w2', 'More'), empty("r'", REQUEST)]}
        self.assertEqual(ocp.pick([merged], same_title, NOW), [])

    def test_newest_request_wins(self):
        oid, request = ocp.find_request([empty('n', 'PR: new\n\nbody'), empty('o', 'PR: old\n\nbody')])
        self.assertEqual((oid, request.title), ('n', 'new'))

    def test_a_commit_that_changes_files_is_never_a_request(self):
        # "PR: tidy review notes" plus a paragraph is ordinary work, not an ask for a PR.
        self.assertIsNone(ocp.find_request([work('w', 'PR: tidy review notes\n\nMoved the notes.')]))
        self.assertIsNone(ocp.find_request([{'oid': 'x', 'message': 'PR: t\n\nbody'}]))  # fields missing
        rename_only = {**empty('r', 'PR: t\n\nbody'), 'changedFilesIfAvailable': 1}
        self.assertIsNone(ocp.find_request([rename_only]))

    def test_branch_names_held_to_the_claude_prefix(self):
        for name, ok in {'claude/x': True, 'claude/a/b-c_d.e': True, 'claude/': False, 'main': False,
                         'claudex/y': False, 'claude/x y': False, 'claude/$(id)': False, 'claude/x;rm': False}.items():
            with self.subTest(name):
                self.assertEqual(bool(ocp.BRANCH_RE.match(name)), ok)


def fake_github(branches, ahead=None, fail_open=False, fail_label=False, fail_open_other=False, open_after=None,
                fail_close=False, held=None, pr_commits=None, fail_commit_prs=False):
    """A GitHub whose `gh api` answers from `branches` ({name: (ref node, history newest first)}); `ahead` names, per
    branch, the oids not on main (default: all of them). `open_after` is the open PR numbers the head lists after the
    PR is opened (default: none listed). `held` is {oid: [(open PR number, head branch)]}, `pr_commits`
    {PR number: oids}. Returns (gh, calls)."""
    calls = []

    def run(cmd, input=None, **kwargs):
        args = cmd[2:]
        payload = json.loads(input) if input else None
        calls.append((args, payload))
        if args[0] == 'graphql':
            query = payload['query']
            if 'refs(refPrefix' in query:
                nodes = [node for node, _ in branches.values()]
                answer = {'data': {'repository': {'refs': {'pageInfo': {'hasNextPage': False}, 'nodes': nodes}}}}
            else:
                repo, base, errors, i = {}, {}, [], 0
                full = 'oid message ' in query
                while f'r{i}: ref(qualifiedName: ' in query:
                    name = query.split(f'r{i}: ref(qualifiedName: "refs/heads/')[1].split('"')[0]
                    if name in branches:
                        node, history = branches[name]
                        keep = set((ahead or {}).get(name, [c['oid'] for c in history]))
                        commits = [{**{k: v for k, v in c.items() if k != 'message'},
                                    'message' if full else 'messageHeadline':
                                    c['message'] if full else c['message'].split('\n')[0]}
                                   for c in history if c['oid'] in keep]
                        repo[f'r{i}'] = node
                        base[f'c{i}'] = {'aheadBy': len(commits), 'commits': {'nodes': list(reversed(commits))[-20:]}}
                    else:
                        repo[f'r{i}'], base[f'c{i}'] = None, None
                        errors.append({'type': 'NOT_FOUND', 'message': f'Could not resolve head ref {name}'})
                    i += 1
                repo['base'] = base
                answer = {'data': {'repository': repo}, **({'errors': errors} if errors else {})}
                if errors:
                    return subprocess.CompletedProcess(cmd, 1, json.dumps(answer), 'gh: Could not resolve head ref')
        elif '/commits/' in args[0]:
            if fail_commit_prs:
                return subprocess.CompletedProcess(cmd, 1, '{"message": "Server Error"}', 'gh: Server Error (HTTP 502)\n')
            oid = args[0].split('/commits/')[1].split('/')[0]
            answer = [{'number': n, 'head': {'ref': head}} for n, head in (held or {}).get(oid, [])]
        elif '/commits?' in args[0]:
            number = int(args[0].split('/pulls/')[1].split('/')[0])
            answer = [{'sha': oid} for oid in (pr_commits or {}).get(number, [])]
        elif args[0].endswith('/pulls'):
            if fail_open:
                # As real gh prints a 422 (checked 2026-11-23): the short message on stderr, GitHub's JSON on stdout.
                body = {'message': 'Validation Failed', 'status': '422',
                        'errors': [{'resource': 'PullRequest', 'code': 'custom',
                                    'message': f"A pull request already exists for o:{payload['head']}."}]}
                return subprocess.CompletedProcess(cmd, 1, json.dumps(body), 'gh: Validation Failed (HTTP 422)\n')
            if fail_open_other:
                body = {'message': 'Resource not accessible by integration', 'status': '403'}
                return subprocess.CompletedProcess(cmd, 1, json.dumps(body),
                                                   'gh: Resource not accessible by integration (HTTP 403)\n')
            answer = {'number': 900}
        elif '/pulls?head=' in args[0]:
            answer = [{'number': n} for n in reversed(open_after or [])]
        elif '/pulls/' in args[0] and 'PATCH' in args:
            if fail_close:
                return subprocess.CompletedProcess(cmd, 1, '{"message": "Not Found"}', 'gh: Not Found (HTTP 404)\n')
            answer = {'state': 'closed'}
        elif args[0].endswith('/labels'):
            if fail_label:
                body = {'message': 'Resource not accessible by integration', 'status': '403'}
                return subprocess.CompletedProcess(cmd, 1, json.dumps(body),
                                                   'gh: Resource not accessible by integration (HTTP 403)\n')
            answer = []
        else:
            answer = []
        return subprocess.CompletedProcess(cmd, 0, json.dumps(answer), '')
    return ocp.GitHub('o/r', run=run), calls


class EndToEndTests(unittest.TestCase):
    BRANCHES = {
        'claude/asks': (ref('asks'), [empty('a1', REQUEST)]),
        'claude/silent': (ref('silent'), [work('s1', 'wip')]),
    }

    def test_find_reads_full_messages_only_for_branches_that_ask(self):
        gh, calls = fake_github(self.BRANCHES)
        self.assertEqual(ocp.find(gh, NOW), ['claude/asks'])
        full_queries = [p['query'] for a, p in calls if a[0] == 'graphql' and 'oid message ' in p['query']]
        self.assertEqual(len(full_queries), 1)
        self.assertNotIn('claude/silent', full_queries[0])
        self.assertFalse([a for a, _ in calls if '-X' in a], 'find must only read')

    def test_a_request_commit_already_on_main_does_not_count(self):
        # Merged PRs leave their request commits on main; a branch cut from main must not look like it asks.
        branches = {'claude/new-work': (ref('new-work'), [work('n1', 'Start the work'),
                                                          empty('m1', REQUEST)])}
        gh, _ = fake_github(branches, ahead={'claude/new-work': ['n1']})
        self.assertEqual(ocp.find(gh, NOW), [])
        self.assertEqual(ocp.open_prs(gh, ['claude/new-work'], NOW, log=lambda _: None), ([], 0))

    def test_the_branch_own_request_wins_over_an_older_one_merged_in_from_main(self):
        branches = {'claude/b': (ref('b'), [work('merge', 'Merge main'),
                                            empty('old', 'PR: someone else\n\nPart of #1'),
                                            empty('mine', REQUEST)])}
        gh, calls = fake_github(branches, ahead={'claude/b': ['merge', 'mine']})
        self.assertEqual(ocp.open_prs(gh, ['claude/b'], NOW, log=lambda _: None), ([('claude/b', 900)], 0))
        post = [p for a, p in calls if a[0].endswith('/pulls')][0]
        self.assertEqual(post['title'], 'Fix the stuck timeline')

    def test_a_follow_up_after_a_merge_opens_a_new_pr_end_to_end(self):
        branches = {
            'claude/follow': (ref('follow', prs=[('MERGED', 'h1')], tip='h2'),
                              [empty('h2', 'PR: Second part\n\nCloses #5\n\nPR-Labels: automerge'),
                               work('w', 'Feature'), empty('h1', REQUEST), work('w0', 'Schema')]),
            'claude/done': (ref('done', prs=[('MERGED', 'd1')], tip='d1'), [empty('d1', REQUEST)]),
            'claude/busy': (ref('busy', prs=[('OPEN', 'b1')], tip='b2'), [empty('b2', REQUEST), empty('b1', REQUEST)]),
        }
        gh, calls = fake_github(branches)
        self.assertEqual(ocp.find(gh, NOW), ['claude/follow'])
        opened = ocp.open_prs(gh, ['claude/follow', 'claude/done', 'claude/busy'], NOW, log=lambda _: None)
        self.assertEqual(opened, ([('claude/follow', 900)], 0))
        post = [p for a, p in calls if a[0].endswith('/pulls')]
        self.assertEqual([p['title'] for p in post], ['Second part'])
        self.assertIn('from request commit h2 ', post[0]['body'])

    def test_queries_ask_for_each_pr_state_and_head(self):
        for query in (ocp.REFS_QUERY, ocp.branches_query(['claude/x'])):
            self.assertIn('nodes { number state headRefOid title }', query)
            self.assertIn('oid committedDate', query)

    def test_open_creates_the_pr_with_body_footer_and_allowed_labels(self):
        gh, calls = fake_github(self.BRANCHES)
        self.assertEqual(ocp.open_prs(gh, ['claude/asks', 'claude/silent'], NOW, log=lambda _: None),
                         ([('claude/asks', 900)], 0))
        posts = [(a[0], p) for a, p in calls if '-X' in a]
        self.assertEqual(posts[0][0], 'repos/o/r/pulls')
        self.assertEqual(posts[0][1]['head'], 'claude/asks')
        self.assertEqual(posts[0][1]['base'], 'main')
        self.assertEqual(posts[0][1]['title'], 'Fix the stuck timeline')
        self.assertIn('Closes #123', posts[0][1]['body'])
        self.assertIn('open-cloud-prs', posts[0][1]['body'])
        self.assertEqual(posts[1], ('repos/o/r/issues/900/labels', {'labels': ['automerge']}))

    def test_open_rechecks_and_ignores_names_it_was_handed_that_do_not_qualify(self):
        branches = {**self.BRANCHES, 'claude/has-pr': (ref('has-pr', prs=1), [empty('h', REQUEST)])}
        gh, calls = fake_github(branches)
        self.assertEqual(ocp.open_prs(gh, ['claude/has-pr', 'main', 'claude/gone', 'claude/silent'], NOW,
                                      log=lambda _: None), ([], 0))
        self.assertFalse([a for a, _ in calls if '-X' in a])

    def test_a_branch_deleted_since_it_was_listed_is_skipped_not_fatal(self):
        gh, _ = fake_github(self.BRANCHES)
        self.assertEqual(ocp.open_prs(gh, ['claude/gone', 'claude/asks'], NOW, log=lambda _: None),
                         ([('claude/asks', 900)], 0))

    def test_a_race_that_already_opened_the_pr_is_logged_not_counted(self):
        gh, _ = fake_github(self.BRANCHES, fail_open=True)
        lines = []
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lines.append), ([], 0))
        self.assertIn('already has a PR', lines[0])

    def test_a_refused_pr_is_a_failure(self):
        gh, _ = fake_github(self.BRANCHES, fail_open_other=True)
        lines = []
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lines.append), ([], 1))
        self.assertIn('not opened', lines[0])

    def test_a_dispatch_for_one_branch_still_sweeps_every_branch(self):
        # The backstop counts any run; a branch-only run must not leave another session's failed dispatch behind.
        branches = {**self.BRANCHES, 'claude/other': (ref('other'), [empty('o1', REQUEST)])}
        gh, _ = fake_github(branches)
        self.assertEqual(ocp.find(gh, NOW, ['claude/asks']), ['claude/asks', 'claude/other'])

    def test_two_runs_racing_on_one_branch_leave_the_first_pr_open(self):
        # #6691: #6688 and #6689 opened in the same second from one head. The run that opened the later PR sees both,
        # closes its own and adds no label to it.
        gh, calls = fake_github(self.BRANCHES, open_after=[899, 900])
        lines = []
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lines.append), ([], 0))
        writes = [(a[0], p) for a, p in calls if '-X' in a]
        self.assertEqual(writes[1:], [('repos/o/r/pulls/900', {'state': 'closed'})])
        self.assertIn('duplicate of #899', lines[0])

    def test_the_run_that_opened_first_closes_a_later_duplicate_and_keeps_its_labels(self):
        gh, calls = fake_github(self.BRANCHES, open_after=[900, 901])
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lambda _: None), ([('claude/asks', 900)], 0))
        writes = [(a[0], p) for a, p in calls if '-X' in a]
        self.assertEqual(writes[1:], [('repos/o/r/pulls/901', {'state': 'closed'}),
                                      ('repos/o/r/issues/900/labels', {'labels': ['automerge']})])

    def test_the_duplicate_check_reads_only_this_branch_open_prs_into_main(self):
        gh, calls = fake_github(self.BRANCHES, open_after=[900])
        ocp.open_prs(gh, ['claude/asks'], NOW, log=lambda _: None)
        reads = [a[0] for a, _ in calls if '/pulls?head=' in a[0]]
        self.assertEqual(reads, ['repos/o/r/pulls?head=o:claude/asks&base=main&state=open&per_page=100'])

    def test_a_duplicate_that_cannot_be_closed_is_a_failure(self):
        gh, _ = fake_github(self.BRANCHES, open_after=[899, 900], fail_close=True)
        lines = []
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lines.append), ([], 1))
        self.assertIn('NOT closed', lines[0])

    def test_a_dispatch_for_branch_a_never_picks_a_branch_b_pushed_at_the_same_moment(self):
        # #6691: two sessions pushed and dispatched two seconds apart; each run picked both branches.
        just_now = '2026-11-23T17:59:00Z'
        branches = {'claude/a': (ref('a', when=just_now), [empty('a1', REQUEST)]),
                    'claude/b': (ref('b', when=just_now), [empty('b1', REQUEST)])}
        gh, _ = fake_github(branches)
        self.assertEqual(ocp.find(gh, NOW, ['claude/a']), ['claude/a'])
        self.assertEqual(ocp.find(gh, NOW, ['claude/b']), ['claude/b'])
        self.assertEqual(ocp.find(gh, NOW), ['claude/a', 'claude/b'])  # the scheduled sweep takes both

    def test_a_dispatch_rescues_a_branch_once_its_own_dispatch_had_time_to_run(self):
        branches = {'claude/a': (ref('a', when='2026-11-23T17:59:00Z'), [empty('a1', REQUEST)]),
                    'claude/b': (ref('b', when='2026-11-23T17:50:00Z'), [empty('b1', REQUEST)])}
        gh, _ = fake_github(branches)
        self.assertEqual(ocp.find(gh, NOW, ['claude/a']), ['claude/a', 'claude/b'])

    def test_a_refused_label_is_a_failure_and_the_pr_still_counts_as_opened(self):
        gh, _ = fake_github(self.BRANCHES, fail_label=True)
        lines = []
        self.assertEqual(ocp.open_prs(gh, ['claude/asks'], NOW, log=lines.append), ([('claude/asks', 900)], 1))
        self.assertIn('NOT added', lines[0])

    def test_other_graphql_errors_still_fail(self):
        def run(cmd, input=None, **kwargs):
            return subprocess.CompletedProcess(cmd, 0, json.dumps({'data': None, 'errors': [{'type': 'FORBIDDEN'}]}), '')
        with self.assertRaises(RuntimeError):
            ocp.GitHub('o/r', run=run).branches(['claude/x'])

    def test_main_rejects_a_dispatch_input_outside_the_prefix(self):
        self.assertEqual(ocp.main(['find', '--branch', 'main']), 2)


class BorrowedRequestTests(unittest.TestCase):
    """#7142: claude/b starts from claude/a's unmerged branch, so it carries a's request commit (#7111 -> #7141)."""

    A_REQUEST = 'PR: Keep the button still\n\nPart of #6349\n\nPR-Labels: automerge'
    OWN = 'PR: Keep the cards still\n\nCloses #7112'
    INHERITED = [work('b2', 'More'), work('merge', 'Merge main'), empty('a-req', A_REQUEST), work('a1', 'Work')]

    def other(self, state):
        """claude/a as the branch list shows it, with its PR #7111 in `state`."""
        node = ref('a', prs=[(state, 'a-head')], tip='a-head')
        node['associatedPullRequests']['nodes'][0].update(number=7111, title='Keep the button still')
        return (node, [empty('a-req', self.A_REQUEST)])

    def run_both(self, history, state='OPEN', **kwargs):
        branches = {'claude/a': self.other(state), 'claude/b': (ref('b'), history)}
        gh, calls = fake_github(branches, **kwargs)
        picked = ocp.find(gh, NOW)
        lines = []
        opened = ocp.open_prs(gh, ['claude/b'], NOW, log=lines.append)
        titles = [p['title'] for a, p in calls if a[0].endswith('/pulls') and '-X' in a]
        return picked, opened, titles, lines

    def test_an_open_pr_request_opens_nothing(self):
        picked, opened, titles, lines = self.run_both(self.INHERITED, held={'a-req': [(7111, 'claude/a')]})
        self.assertEqual((picked, opened, titles), ([], ([], 0), []))
        self.assertIn('not opened', lines[0])

    def test_a_squash_merged_pr_request_opens_nothing(self):
        # GitHub links a commit off main to open PRs only, so this one is found by title and confirmed by its commits.
        picked, opened, titles, _ = self.run_both(self.INHERITED, 'MERGED', pr_commits={7111: ['a1', 'a-req']})
        self.assertEqual((picked, titles), ([], []))

    def test_a_closed_pr_request_opens_nothing(self):
        # Closing the other PR (say this branch supersedes it) must not hand its title and label to this branch.
        picked, opened, titles, _ = self.run_both(self.INHERITED, 'CLOSED', pr_commits={7111: ['a1', 'a-req']})
        self.assertEqual((picked, titles), ([], []))

    def test_the_same_title_on_an_unrelated_merged_pr_does_not_block(self):
        picked, _, titles, _ = self.run_both(self.INHERITED, 'MERGED', pr_commits={7111: ['zz']})
        self.assertEqual((picked, titles), (['claude/b'], ['Keep the button still']))

    def test_its_own_request_above_the_inherited_one_opens(self):
        picked, _, titles, _ = self.run_both([empty('b-req', self.OWN), *self.INHERITED],
                                             held={'a-req': [(7111, 'claude/a')]})
        self.assertEqual((picked, titles), (['claude/b'], ['Keep the cards still']))

    def test_its_own_request_below_a_merged_in_one_opens(self):
        picked, _, titles, _ = self.run_both([*self.INHERITED, empty('b-req', self.OWN)],
                                             held={'a-req': [(7111, 'claude/a')]})
        self.assertEqual((picked, titles), (['claude/b'], ['Keep the cards still']))

    def test_the_branch_own_open_pr_is_not_another_branch(self):
        _, _, titles, _ = self.run_both([empty('b-req', self.OWN)], held={'b-req': [(9, 'claude/b')]})
        self.assertEqual(titles, ['Keep the cards still'])

    def test_when_github_cannot_say_nothing_opens_and_the_run_fails(self):
        picked, opened, titles, _ = self.run_both(self.INHERITED, fail_commit_prs=True)
        self.assertEqual((picked, opened, titles), (['claude/b'], ([], 1), []))


class WorkflowTests(unittest.TestCase):
    """The token never meets branch code: schedule and dispatch only, the App token only in the job that opens."""

    def setUp(self):
        import yaml
        self.text = (ocp_root() / '.github/workflows/open-cloud-prs.yml').read_text()
        self.workflow = yaml.safe_load(self.text)

    def test_triggers_are_schedule_and_dispatch_only(self):
        on = self.workflow.get('on', self.workflow.get(True))
        self.assertEqual(set(on), {'schedule', 'workflow_dispatch'})

    def test_only_the_open_job_has_the_environment_and_neither_checks_out_a_branch(self):
        jobs = self.workflow['jobs']
        self.assertNotIn('environment', jobs['find'])
        self.assertEqual(jobs['open']['environment'], 'agent-identity')
        for job in jobs.values():
            for step in job['steps']:
                if 'actions/checkout' in step.get('uses', ''):
                    self.assertNotIn('ref', step.get('with') or {})
                    self.assertFalse((step.get('with') or {}).get('persist-credentials', True))

    def test_every_run_shares_one_concurrency_group(self):
        # #6691: per-branch groups let two full sweeps run side by side and open one branch's PR twice.
        group = self.workflow['concurrency']['group']
        self.assertEqual(group, 'open-cloud-prs')
        self.assertFalse(self.workflow['concurrency']['cancel-in-progress'])
        for job in self.workflow['jobs'].values():
            self.assertNotIn('concurrency', job)

    def test_dispatch_input_reaches_the_shell_through_env_only(self):
        self.assertNotIn('${{ inputs.branch }}', '\n'.join(
            step.get('run', '') for job in self.workflow['jobs'].values() for step in job['steps']))


def ocp_root():
    return Path(__file__).resolve().parents[2]


if __name__ == '__main__':
    unittest.main()
