#!/usr/bin/env python3
"""Tell a PR's author why it left GitHub's merge queue, and cancel the runs of merge groups that no longer exist.

Step 5 of the merge queue move (#4693). It runs from main's copy and runs no PR code.

How it starts (#6453). It used to run on `pull_request_target: dequeued`, which GitHub blocks by default in public
repositories since 2026-12-02; from then on it never ran, and the label bridge's sweep queued failed PRs straight back
(#6375 three times and #6371 nineteen times on 2026-12-18). Now `--sweep` runs as the first step of every
merge-queue-label-bridge.yml run, before that run queues anything. It reads each open PR's `removed_from_merge_queue`
timeline events (GraphQL `RemovedFromMergeQueueEvent`) and handles the latest one exactly as the event used to be
handled (`notify`), once: the comment carries EVENT_MARKER with the event's id, and a removal with the workflow's own
marker is done. What the event payload carried, the timeline supplies: the reason (lower case there, `failed_checks`,
`manual`; every check here compares in upper case), and `beforeCommit`, which is the merge group's head commit, whose
parents are the base the group was built on and the PR head that failed (checked on #6375 and #6371's removals of
2026-12-18). A removal is skipped when it is older than the PR's latest arming label (adding `automerge` again is "fixed,
go") or older than HANDLED_BEFORE (the old workflow told those). The label bridge refuses to queue a PR whose latest
removal is still unhandled (`pending_removals`), so a failed mark here can never let a failed PR back in.

Two jobs, independent of each other:

1. Notify. One comment on the PR saying why it left the queue (the event's `reason`), naming the failed check of
   its latest merge-group run with a link when there is one, and how to get back in: fix, push, add `automerge`.
   A removal for a failure also gets the `needs-fix` label and loses `automerge`, so the label bridge
   (merge_queue_label_bridge.py) does not queue it again until someone adds `automerge` again, as with the old
   lane. A removal by hand means "stop": the PR loses `automerge` too, but gets no `needs-fix` since nothing
   failed. A group in which no check failed failed nothing in the PR: its only bad check was cancelled (a job's `timeout-minutes` ends as `cancelled`, not
   `timed_out`), or a check never reported before the queue's timeout (no Mac free for two hours). The first time,
   the PR keeps `automerge`, gets no `needs-fix`, and is set to merge again here with the queue token, so it goes
   back in without waiting for the bridge's sweep, which runs only when the VPS backstop or a schedule GitHub often
   drops starts it (#4937). A second such removal of the same PR is treated as a failure, so a job that hangs every
   time costs one retry, not a loop. A group whose only fault is a job GitHub never gave a hosted runner (#7074) is not
   counted there: it goes back in each time, up to NO_RUNNER_LIMIT times for one commit, and never gets `needs-fix`. A group whose every failed job failed in a setup step, or in a plan step on a
   network error from a host outside GitHub (a package, model or Homebrew download that a flaky runner or a host outage
   broke), failed nothing in the PR either (#4940): the same one retry, but after SETUP_RETRY_DELAY, so a short outage
   can end first. The retry is the label bridge's sweep, which queues the PR once the `not-before` time in this
   comment's marker has passed (the bridge reads that marker, so the two scripts agree on its format; a test checks
   it). A failed test step is the PR's, and gets `needs-fix` at once. `automerge` is removed only when the event shows the PR carries it (the owner's own Merge tap on an
   unlabelled PR has nothing to remove, and its comment says nothing about a label). A PR that merged keeps its labels. Each comment carries a hidden marker with the group head (or the PR
   head when no group ran), so a second event for the same group adds nothing; only the workflow's own comments
   count, since anyone can paste a marker into a comment on a public PR (#6453). A test that failed in a group of only
   the trunk and this PR is this PR's: the comment carries an `own-failure` marker for the PR's head commit, and the
   label bridge holds a commit with two of them out of the queue until a new push (#5281). After a failure removal it
   also turns auto-merge off and takes the PR out of the queue again if the bridge's sweep re-queued it first. A failed read logs a warning and exits 0: a notifier must not go red.

2. Cancel. When an entry leaves the queue GitHub rebuilds the groups behind it and sends `merge_group: destroyed`
   for the old ones, but Actions only triggers on `checks_requested`, so the old groups' runs keep their Macs until
   they finish. This cancels every queued or running workflow run on a `gh-readonly-queue/main/` branch whose head
   SHA is no longer any queue entry's head commit. The runs are listed first and the entries read second: a group's
   entry exists before its run does, so a run listed first never belongs to an entry created after the read. If
   the entry list can't be read, nothing is cancelled.

Run: `python3 scripts/merge_queue_dequeued.py --sweep` with GH_REPO set (the workflow step), or `--event FILE` for one
`dequeued` event payload.
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import time

QUEUE_PREFIX = 'gh-readonly-queue/main/'
LABEL = 'needs-fix'
ARM_LABEL = 'automerge'
MARKER = '<!-- merge-queue-dequeued head={head} -->'
# On a comment that let a cancelled group's PR stay armed; a second cancelled removal with one already there is
# treated as a failure.
RETRY_MARKER = '<!-- merge-queue-dequeued retry-after-cancel -->'
# #7074: a merge group whose only fault was that GitHub gave its job no hosted runner. It says nothing about the PR, so
# it is queued again without `needs-fix` and without spending the cancel retry above. The marker names the PR's head.
# From 2026-12-22 to 12-28 GitHub dropped 4 in 10 `xcode-27` jobs, and the PRs so held (#7033, #7067) had nothing to
# fix. After the limit the PR rests with `automerge` off, still without `needs-fix`: a shortage that long needs a person.
NO_RUNNER_MARKER = '<!-- merge-queue-dequeued no-runner head={head} -->'
NO_RUNNER_LIMIT = 6
ACTIVE = ('queued', 'in_progress', 'waiting', 'pending', 'requested')
FAILED = ('failure', 'timed_out', 'action_required', 'startup_failure')
# Event reasons that mean the PR itself needs work; anything else (merged, removed by hand) gets no label.
MANUAL_REASONS = ('MANUAL', 'DEQUEUED_MANUALLY')
NO_LABEL_REASONS = ('MERGE', 'MERGED', 'ALREADY_MERGED', *MANUAL_REASONS)
# The group's merge commit could not be built: the PR conflicts with main or with a PR ahead of it in the queue (#4942
# was dequeued with INVALID_MERGE_COMMIT on 2026-11-22 after #4941 and #4930 merged ahead of it). Merging main in fixes
# it, so it is a conflict, never a check that failed.
CONFLICT_REASONS = ('CONFLICT', 'INVALID_MERGE_COMMIT')
TRIES = 3

# A group that failed only in setup (#4940). The delay is a Default taken: long enough for a short outage or a runner
# flake to clear, short enough that a PR is not parked for hours. The bridge's sweep runs about every 15 minutes, so the
# PR is queued again within 15 minutes after it.
SETUP_RETRY_DELAY = datetime.timedelta(minutes=30)
# merge_queue_label_bridge.py reads this marker; it keeps its own copy of the pattern because the two workflows each
# check out only their own script. test_merge_queue_dequeued checks the two agree.
SETUP_RETRY_MARKER = '<!-- merge-queue-dequeued setup-retry not-before={when} -->'
TIME_FORMAT = '%Y-%m-%dT%H:%M:%SZ'
# #5281: a test failed in a group that held nothing but the trunk and this PR, so nothing else can have caused it. The
# marker names the PR's head commit; merge_queue_label_bridge.py (OWN_FAILURE, its own copy of the pattern) refuses to
# queue a commit that carries OWN_FAILURE_LIMIT of them, even on a re-arm, until a new push. On 2026-11-24 #5207 failed
# its groups three times on one commit (03:53, 10:38, 19:27 UTC), each time re-armed with no push, and every group
# built behind it failed with it: from 18:32 to 19:27 five groups failed its two catalog tests.
OWN_FAILURE_MARKER = '<!-- merge-queue-dequeued own-failure head={head} -->'
OWN_FAILURE_LIMIT = 2
DEQUEUE = 'mutation($id: ID!) { dequeuePullRequest(input: {id: $id}) { clientMutationId } }'

# Steps whose failure is the runner's, never the PR's code. The names are the real steps of the workflows that run in
# a merge group (hosted-portable.yml, hosted-web.yml); test_merge_queue_dequeued reads those files to keep the list
# true. A `uses:` step is named `Run <action>@<ref>` by Actions. A step that runs the PR's own code or manifests
# (npm ci, pip, go build, the LFS pointers it commits, the version a setup action reads from its files) is a plan step
# below, since its failure can be the PR's (review of #4940).
SETUP_STEPS = frozenset({
    'Set up job', 'Initialize containers', 'Complete job', 'Start the clock',
    'Unpack the compilation cache', 'Install BlackHole (virtual audio output)', 'Speech model cache',
    'Cache the Git LFS objects',
})
SETUP_STEP_PREFIXES = ('Run actions/', 'Post Run actions/')
# `actions/setup-*` reads a version from the PR's files, so it is a plan step.
PLAN_STEP_PREFIXES = ('Run actions/setup-',)
# Steps that only pass on the verdict of jobs the same run already reported (#6080): hosted-web's `web` job is red when
# a half of the Playwright suite is. Its failure is never judged itself; its run's other jobs are (failed_outside_pr).
# A gate red only because a half was cancelled is a cancel (only_cancelled_gates), as the one web job was before.
# #6486: hosted-portable's two Mac checks in a merge group read the one `mac-group` job the same way; both go red
# together when it was cancelled, so a gate never counts another gate as a failure behind it.
GATE_STEPS = frozenset({'Both halves passed', 'Read the merge-group Mac job'})
# Steps that run after an earlier failed step only to keep a record of it (a log upload, a timing line); they run no
# PR code. A later failed step of a job is read past the first one (job_failed_outside_pr) unless it is one of these
# or a setup step: since #6486 one Mac job builds the app and then runs the guards, so a later failed step can be the
# PR's own failure behind an earlier setup or network failure. test_merge_group_one_mac reads the workflows: every
# step that can run after a failed step is one of these, a setup step, or a step of `mac-group`'s guard part.
RECORD_STEPS = frozenset({
    'Keep the Linux test list', 'Keep the step logs', 'Report time', 'Keep the build log', 'How long it took',
    'Keep the Mac test list', 'List tests that passed on retry', 'Keep the Playwright report',
})
# Steps that can fail for the PR's reasons or the network's. They count as outside the PR only when the failing step's
# log ends in a network error from a host outside GitHub (EXTERNAL_HOSTS): `tools` inside the Mac plan failed on
# 2026-11-21 because download.onnxruntime.ai served a bad certificate (#4795), and that shows only in the step's log.
PLAN_STEPS = frozenset({
    'Portable fast plan', 'SessionKitCoreTests on Linux', 'SessionKit build and SessionKitCoreTests',
    'Build the app for the simulator (build-for-testing, no tests)', 'Mac rest of the fast plan',
    'Mac build (merge queue, no tests)', 'The Android core compiles and its tests pass',
    'The Android app compiles and its Kotlin tests pass', 'Fetch the Kitten voice',
    'Caddy and smserver for the Caddyfile tests', 'Python tools and Node packages', 'Python tools',
    'List LFS objects', 'Fetch LFS files', 'Install packages', 'Install Playwright browsers',
})
# Hosts the jobs fetch from at run time (scripts/ci_harness.py EXTERNAL_DOWNLOADS lists the jobs).
EXTERNAL_HOSTS = ('download.onnxruntime.ai', 'pypi.org', 'files.pythonhosted.org', 'registry.npmjs.org', 'github.com',
                  'githubusercontent.com', 'huggingface.co', 'hf.co', 'cdn.playwright.dev', 'playwright.azureedge.net',
                  'registry-1.docker.io', 'docker.io', 'ghcr.io', 'formulae.brew.sh', 'brew.sh')
NETWORK_ERROR = re.compile(
    r'certificate|\bSSL\b|\bTLS\b|Could not resolve host|Temporary failure in name resolution|Name or service not known|'
    r'nodename nor servname|Connection (?:timed out|reset|refused)|Operation timed out|Network is unreachable|'
    r'curl: \(\d+\)|ECONNRESET|ETIMEDOUT|ENOTFOUND|EAI_AGAIN|'
    r'\b5\d\d (?:Server Error|Bad Gateway|Service Unavailable|Gateway Time-?out)|HTTP(?: error)? 5\d\d', re.I)
# A failed test in the step's log tail makes the failure the PR's, whatever network words other lines carry: a test
# whose assertion message quotes a certificate error next to a github.com URL is still a failed test (#5070 audit).
# Only the forms a test runner prints for one failed test count, never a wrapper's word for a failed step: verify-tests
# ends every failed step with `<step>: 41s — FAILED`, a network failure included (second audit of #5070).
# verify-tests keeps each runner's raw output in the step's log file, so the job log shows only its own lines, and it
# prints the prefix `Failed: ` for a failed test and nothing else (verify-tests.py: `Failed: <unittest header> at
# <file:line>` from report_unittest_failures, `Failed: Module/Class/testX` from reconcile, `Failed: and N more`), at
# a line's start or inside its `Process exit 1; ...` error (third audit of #5070). The other forms are the runners'
# own, for a plan step that runs one directly: unittest's `FAIL:`/`ERROR: test (module.Class)`, pytest's
# `FAILED path::test`, Go's `--- FAIL: Test`, XCTest's `Test Case '-[...]' failed` and `error: -[...] : XCTAssert`,
# Swift Testing's `✘ Test ... failed` and a raised `AssertionError`. They are read after the Actions timestamp that
# starts every job-log line. test_merge_queue_dequeued builds verify-tests' lines with its own functions.
TEST_FAILURE = re.compile(
    r'(?:^|; )Failed: |^(?:FAIL|ERROR): \w+ \([\w.]+\)|^FAILED \S+::|'
    r"^\s*--- FAIL: \w|Test Case '-\[.+\]' failed|error: -\[.+\] : XCTAssert|✘ Test .+ (?:failed|recorded an issue)|"
    r'^\s*AssertionError\b')
LOG_TIMESTAMP = re.compile(r'^\ufeff?\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z ?')
LOG_TAIL_LINES = 80
JOB_IN_URL = re.compile(r'/job/(\d+)(?:/|$)')
RUN_IN_URL = re.compile(r'/actions/runs/(\d+)(?:/|$)')

# One removal, handled once (#6453): every comment for a removal found by the sweep carries the event's node id.
EVENT_MARKER = '<!-- merge-queue-dequeued event={id} -->'
# Removals before this were told by the `dequeued` workflow, whose last run started 2026-12-02T22:42:58Z; its first
# blocked start was 22:51:16Z. A removal in between may not have been told, and is told now.
HANDLED_BEFORE = '2026-12-02T22:45:00Z'
ARMING_LABELS = ('automerge', 'owner-tap')
# The part of a PR query both scripts read: the latest removals, and the label events that say when it was last armed
# or given `needs-fix`. merge_queue_label_bridge.py puts it in its own PR query.
TIMELINE_ITEMS = ('{ pageInfo { hasPreviousPage startCursor } nodes { __typename '
                  '... on RemovedFromMergeQueueEvent { id createdAt reason actor { __typename login } '
                  'beforeCommit { oid parents(first: 2) { nodes { oid } } } } '
                  '... on LabeledEvent { createdAt label { name } } ... on UnlabeledEvent { createdAt label { name } } '
                  '... on AutoMergeEnabledEvent { createdAt } ... on AutoMergeDisabledEvent { createdAt } } }')
# AUTO_MERGE_ENABLED_EVENT: once GitHub puts a PR in the queue, `autoMergeRequest` reads null (seen on all 17 queued PRs
# on 2026-12-19), so the bridge reads when the merge was set from this event (audit of #6485, finding 3).
# AUTO_MERGE_DISABLED_EVENT: an AutoMergeEnabledEvent followed by a disable or a removal belongs to an earlier arming
# (audit of #6485 at 0185689).
TIMELINE_TYPES = ('itemTypes: [REMOVED_FROM_MERGE_QUEUE_EVENT, LABELED_EVENT, UNLABELED_EVENT, AUTO_MERGE_ENABLED_EVENT, '
                  'AUTO_MERGE_DISABLED_EVENT]')
TIMELINE_FIELDS = f'timelineItems(last: 50, {TIMELINE_TYPES}) {TIMELINE_ITEMS}'
# One PR's timeline: the fresh read before a sweep acts on a removal, and older pages (`before`) when the latest 50
# events don't reach back to the `needs-fix` a re-arm must be compared with (TIMELINE_PAGES pages at most).
PR_TIMELINE_QUERY = '''query($owner: String!, $name: String!, $number: Int!, $before: String) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    timelineItems(last: 100, before: $before, %s) %s } }
}''' % (TIMELINE_TYPES, TIMELINE_ITEMS)
TIMELINE_PAGES = 5
OPEN_QUERY = '''query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(states: OPEN, first: 50, after: $after) {
      nodes { id number headRefOid baseRefName labels(first: 50) { nodes { name } } %s }
      pageInfo { hasNextPage endCursor }
    }
  }
}''' % TIMELINE_FIELDS

ENTRIES_QUERY = '''query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    mergeQueue(branch: "main") { entries(first: 100) { nodes { headCommit { oid } } } }
  }
}'''


class ReadFailed(Exception):
    pass


class GitHub:
    """`gh api` with a few tries for reads. The tests replace this class at the same boundary."""

    def __init__(self, repo, sleep=time.sleep):
        self.repo = repo
        self.sleep = sleep

    def _gh(self, args, data=None):
        return subprocess.run(['gh', 'api', *args], input=data, text=True, timeout=60, capture_output=True, check=True)

    def get(self, path):
        error = None
        for attempt in range(TRIES):
            try:
                return json.loads(self._gh([f'repos/{self.repo}/{path}']).stdout)
            except (subprocess.SubprocessError, OSError, ValueError) as caught:
                error = caught
                if attempt + 1 < TRIES:
                    self.sleep(2 * (attempt + 1))
        raise ReadFailed(f'GET {path}: {error!r}')

    def queue_heads(self):
        owner, name = self.repo.split('/', 1)
        error = None
        for attempt in range(TRIES):
            try:
                out = self._gh(['graphql', '-f', f'query={ENTRIES_QUERY}', '-F', f'owner={owner}', '-F', f'name={name}'])
                queue = json.loads(out.stdout)['data']['repository']['mergeQueue']
                nodes = (queue or {}).get('entries', {}).get('nodes') or []
                return {node['headCommit']['oid'] for node in nodes if node.get('headCommit')}
            except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as caught:
                error = caught
                if attempt + 1 < TRIES:
                    self.sleep(2 * (attempt + 1))
        raise ReadFailed(f'merge queue entries: {error!r}')

    def open_pulls(self):
        """Every open PR with its labels and TIMELINE_FIELDS, or raises ReadFailed."""
        owner, name = self.repo.split('/', 1)
        pulls, after = [], None
        while True:
            args = ['graphql', '-f', f'query={OPEN_QUERY}', '-F', f'owner={owner}', '-F', f'name={name}']
            if after:
                args += ['-f', f'after={after}']
            error = None
            for attempt in range(TRIES):
                try:
                    page = json.loads(self._gh(args).stdout)['data']['repository']['pullRequests']
                    break
                except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as caught:
                    error = caught
                    if attempt + 1 < TRIES:
                        self.sleep(2 * (attempt + 1))
            else:
                raise ReadFailed(f'open pull requests: {error!r}')
            pulls += page.get('nodes') or []
            if not (page.get('pageInfo') or {}).get('hasNextPage'):
                return pulls
            after = page['pageInfo']['endCursor']

    def timeline_page(self, number, before=None):
        """One page of a PR's timeline (PR_TIMELINE_QUERY), newest last: {'nodes': [...], 'pageInfo': {...}}."""
        owner, name = self.repo.split('/', 1)
        args = ['graphql', '-f', f'query={PR_TIMELINE_QUERY}', '-F', f'owner={owner}', '-F', f'name={name}',
                '-F', f'number={int(number)}']
        if before:
            args += ['-f', f'before={before}']
        error = None
        for attempt in range(TRIES):
            try:
                return json.loads(self._gh(args).stdout)['data']['repository']['pullRequest']['timelineItems']
            except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError) as caught:
                error = caught
                if attempt + 1 < TRIES:
                    self.sleep(2 * (attempt + 1))
        raise ReadFailed(f'timeline of #{number}: {error!r}')

    def now(self):
        return datetime.datetime.now(datetime.timezone.utc)

    def log_tail(self, job_id):
        """The last lines of a job's log before its first error line, or raises ReadFailed. A failed job's log is usually under a megabyte."""
        error = None
        for attempt in range(TRIES):
            try:
                lines = self._gh([f'repos/{self.repo}/actions/jobs/{job_id}/logs']).stdout.splitlines()
                # The failing step ends at the first `##[error]` line (`Process completed with exit code 1.`); the steps
                # after it (`if: always()` uploads, post steps) are not its output. Seen in a real log, 2026-11-23.
                end = next((i for i, line in enumerate(lines) if '##[error]' in line), len(lines))
                return '\n'.join(lines[max(0, end - LOG_TAIL_LINES):end])
            except (subprocess.SubprocessError, OSError) as caught:
                error = caught
                if attempt + 1 < TRIES:
                    self.sleep(2 * (attempt + 1))
        raise ReadFailed(f'job {job_id} log: {error!r}')

    def post(self, path, body):
        self._gh(['-X', 'POST', f'repos/{self.repo}/{path}', '--input', '-'], data=json.dumps(body))

    def requeue(self, number):
        """Set the PR to merge again (`gh pr merge`), with MERGE_QUEUE_TOKEN when the workflow passes it as
        QUEUE_TOKEN: an enqueue by GITHUB_TOKEN may get merge groups whose checks never start (see
        merge-queue-label-bridge.yml). True when it is set to merge."""
        env = dict(os.environ)
        if env.get('QUEUE_TOKEN'):
            env['GH_TOKEN'] = env['QUEUE_TOKEN']
        try:
            done = subprocess.run(['gh', 'pr', 'merge', str(number), '--repo', self.repo], env=env, text=True,
                                  timeout=90, capture_output=True)
        except (OSError, subprocess.SubprocessError):
            return False
        return done.returncode == 0 or 'already' in f'{done.stdout}{done.stderr}'.lower()

    def stop_merging(self, number, node_id, in_queue):
        """Auto-merge off, and out of the queue when it is in it, with the queue token (#5281). The label bridge's sweep
        can set a PR to merge again in the seconds between GitHub's removal and this script's `needs-fix` (#5207 at
        10:38:14 on 2026-11-24), and this script's label removal, made with GITHUB_TOKEN, wakes no bridge run to undo it.
        True when nothing is left set to merge."""
        env = dict(os.environ)
        if env.get('QUEUE_TOKEN'):
            env['GH_TOKEN'] = env['QUEUE_TOKEN']
        ok = True
        try:
            if in_queue and node_id:
                done = subprocess.run(['gh', 'api', 'graphql', '-f', f'query={DEQUEUE}', '-f', f'id={node_id}'], env=env,
                                      text=True, timeout=90, capture_output=True)
                ok = done.returncode == 0
            done = subprocess.run(['gh', 'pr', 'merge', str(number), '--repo', self.repo, '--disable-auto'], env=env,
                                  text=True, timeout=90, capture_output=True)
            text = f'{done.stdout}{done.stderr}'.lower()
            ok = ok and (done.returncode == 0 or 'not' in text or 'already' in text)
        except (OSError, subprocess.SubprocessError):
            return False
        return ok

    def delete(self, path):
        """DELETE; a 404 (already gone) is fine."""
        try:
            self._gh(['-X', 'DELETE', f'repos/{self.repo}/{path}'])
        except subprocess.CalledProcessError as error:
            if '404' not in f'{error.stdout or ""}{error.stderr or ""}':
                raise


def warn(message, out):
    print(f'::warning::{message}', file=out)


# --- notify -------------------------------------------------------------------------------------------------------

def latest_group_run(github, number):
    """The newest merge_group workflow run on one of this PR's queue branches (pr-<n>-<base>), or None."""
    prefix = f'{QUEUE_PREFIX}pr-{number}-'
    runs = github.get('actions/runs?event=merge_group&per_page=100').get('workflow_runs', [])
    mine = [run for run in runs if str(run.get('head_branch', '')).startswith(prefix)]
    return max(mine, key=lambda run: run.get('created_at', ''), default=None)


def failed_check(github, sha):
    """The most recently finished failed check run on the group head, or None."""
    runs = github.get(f'commits/{sha}/check-runs?per_page=100').get('check_runs', [])
    failed = [run for run in runs if run.get('conclusion') in FAILED]
    return max(failed, key=lambda run: run.get('completed_at') or '', default=None)


def cancelled_check(github, sha):
    """The most recently finished cancelled check run on the group head, or None."""
    runs = github.get(f'commits/{sha}/check-runs?per_page=100').get('check_runs', [])
    cancelled = [run for run in runs if run.get('conclusion') == 'cancelled']
    return max(cancelled, key=lambda run: run.get('completed_at') or '', default=None)


def failed_checks(github, sha):
    """Every failed check run on the group head (the latest per name, as the API lists them)."""
    runs = github.get(f'commits/{sha}/check-runs?per_page=100').get('check_runs', [])
    return [run for run in runs if run.get('conclusion') in FAILED]


def step_kind(name):
    """'setup' (never the PR's), 'plan' (the PR's unless its log shows an outside network error), 'gate' (the verdict
    of other jobs in the run, GATE_STEPS) or 'test'."""
    name = name or ''
    if name in GATE_STEPS:
        return 'gate'
    if name in PLAN_STEPS or name.startswith(PLAN_STEP_PREFIXES):
        return 'plan'
    return 'setup' if name in SETUP_STEPS or name.startswith(SETUP_STEP_PREFIXES) else 'test'


def outside_network_error(log):
    """Whether one line of a log names a host outside GitHub's runners and a network error together. Both on a line,
    so a test that prints "connection refused" while it checks its own error handling is not read as an outage, and
    never when the log shows a failed test (TEST_FAILURE)."""
    lines = [LOG_TIMESTAMP.sub('', line) for line in (log or '').splitlines()]
    if any(TEST_FAILURE.search(line) for line in lines):
        return False
    for line in lines:
        if NETWORK_ERROR.search(line) and any(host in line for host in EXTERNAL_HOSTS):
            return True
    return False


def only_no_runner(github, sha):
    """True when every bad check run of the group is a job GitHub never gave a hosted runner, or a gate red only over
    such a job (no_runner.never_started), and one of them is a gate the queue requires. A drop the group's second ask
    made good stays `cancelled` on the commit with its gates green: what failed that group is something else. A job that failed, hit its time limit or was cancelled by hand makes it False,
    and so does a read that fails: then it is judged as before."""
    try:  # merge-queue-label-bridge.yml checks no_runner.py out beside this file
        import no_runner
    except ImportError:  # pragma: no cover
        return False
    try:
        checks = github.get(f'commits/{sha}/check-runs?per_page=100').get('check_runs', [])
        bad = [check for check in checks if check.get('conclusion') in no_runner.ENDED_BADLY]
        idle = no_runner.never_started(bad, lambda check_id: github.get(f'check-runs/{check_id}/annotations?per_page=100'),
                                       no_runner.GROUP_GATES)
        return all(check.get('id') in idle for check in bad) and \
            any(check.get('name') in no_runner.GROUP_GATES for check in bad)
    except (ReadFailed, AttributeError, TypeError, KeyError):
        return False


def job_id_of(check):
    match = JOB_IN_URL.search(str(check.get('details_url') or check.get('html_url') or ''))
    if match:
        return int(match.group(1))
    return check.get('id') if isinstance(check.get('id'), int) else None


def failed_outside_pr(github, checks):
    """True when every failed job failed in a setup step, or in a plan step whose log ends in a network error from an
    outside host (#4940). A failed test step, a step this file does not know, or a read that failed is the PR's: the
    status quo, `needs-fix` at once. A job that failed in a gate step (GATE_STEPS, #6080) is judged by its own run's
    jobs: every job there that failed must be one of `checks` (so judged here), and a gate with no failed job behind
    it must have a cancelled one. Returns (outside, [(check name, step name)])."""
    seen = []
    if not checks:
        return False, seen
    judged = {check.get('name') for check in checks}
    try:
        steps = []
        for check in checks:
            job_id = job_id_of(check)
            if job_id is None:
                return False, seen
            failed = failed_steps(github, job_id)
            if not failed:
                return False, seen
            steps.append((check, job_id, failed))
        gates = {check.get('name') for check, _, failed in steps if step_kind(failed[0]) == 'gate'}
        for check, job_id, failed_names in steps:
            seen.append((check.get('name', '?'), failed_names[0]))
            if step_kind(failed_names[0]) == 'gate':
                behind = gate_run_jobs(github, check, gates)
                if behind is None:
                    return False, seen
                failed = [job for job in behind if job.get('conclusion') in FAILED]
                if any(job.get('name') not in judged for job in failed):
                    return False, seen   # a failed half the listing missed: judged as the PR's (audit of #6294)
                cancelled = [job for job in behind if job.get('conclusion') == 'cancelled']
                if not failed and not cancelled:
                    return False, seen
                # #6486: a job cancelled at its time limit after one of its steps failed (the app build's compile
                # error, then a hung guard step) is that step's failure, not a cancel.
                if any(cancelled_job_failed_in_pr(github, job) for job in cancelled):
                    return False, seen
                continue
            if not job_failed_outside_pr(github, job_id, failed_names):
                return False, seen
    except (ReadFailed, AttributeError):
        return False, seen
    return True, seen


def job_failed_outside_pr(github, job_id, failed_names):
    """Whether one job's failed steps (in order) all failed outside the PR. The first decides as before (#4940): a test
    step is the PR's, a plan step is outside only when the job's log ends in an outside network error. Every later
    failed step must be a setup or record step (RECORD_STEPS): since #6486 the merge group's one Mac job runs the
    guard steps after a failed app build, and a later plan or test step's log can't be read (the log is read up to its
    first error), so it is the PR's. A setup or network failure in one part never hides the PR's failure in another."""
    if not failed_names:
        return True
    first = step_kind(failed_names[0])
    if first in ('test', 'gate'):
        return False
    if first == 'plan' and not outside_network_error(github.log_tail(job_id)):
        return False
    return all(name in RECORD_STEPS or step_kind(name) == 'setup' for name in failed_names[1:])


def cancelled_job_failed_in_pr(github, job):
    """For a job of a gate's run that ended `cancelled`: True when one of its steps had failed for the PR's reasons
    before the cancel (job_failed_outside_pr), and when its steps can't be read (default-deny). False when no step
    failed, or only outside the PR: a cancel, as before."""
    steps = job.get('steps')
    if not isinstance(steps, list):
        if not isinstance(job.get('id'), int):
            return True
        steps = github.get(f'actions/jobs/{job["id"]}').get('steps') or []
    failed = failed_step_names(steps)
    if not failed:
        return False
    if not isinstance(job.get('id'), int):
        return True
    return not job_failed_outside_pr(github, job['id'], failed)


def failed_step_names(steps):
    """The names of the failed steps, in the order they ran."""
    failed = [step for step in steps or [] if step.get('conclusion') in FAILED]
    return [step.get('name') or '' for step in sorted(failed, key=lambda step: step.get('number') or 0)]


def failed_steps(github, job_id):
    """The names of a job's failed steps, in the order they ran (empty when none failed)."""
    return failed_step_names(github.get(f'actions/jobs/{job_id}').get('steps') or [])


def first_failed_step(github, job_id):
    """The name of a job's first failed step, or None when no step failed."""
    failed = failed_steps(github, job_id)
    return failed[0] if failed else None


def gate_run_jobs(github, gate, gates=()):
    """The other jobs of a gate's own run, read from the run, not the commit's check-run listing, whose first page of 100
    may not hold them; None when the run can't be named. The other gates being judged (`gates`, by name) are left
    out: they are red on the same jobs, not a failure of their own (#6486)."""
    match = RUN_IN_URL.search(str(gate.get('details_url') or gate.get('html_url') or ''))
    if not match:
        return None
    jobs = github.get(f'actions/runs/{match.group(1)}/jobs?per_page=100').get('jobs') or []
    return [job for job in jobs if job.get('name') != gate.get('name') and job.get('name') not in gates]


def only_cancelled_gates(github, checks):
    """True when every failed check is a gate (GATE_STEPS) whose run lost a job to a cancel and had none fail: a half
    that hung to its time limit or never got a Mac (#6080). Before the split that job was the required check and ended
    `cancelled`, so the caller treats this as a cancel, not a failure: the queue's cancel retry, and rerun-cancelled's
    re-run at once. A read that fails is False (then it is judged as a failure, as before)."""
    if not checks:
        return False
    try:
        for check in checks:
            job_id = job_id_of(check)
            if job_id is None or step_kind(first_failed_step(github, job_id)) != 'gate':
                return False
            behind = gate_run_jobs(github, check, {other.get('name') for other in checks})
            cancelled = [job for job in behind or [] if job.get('conclusion') == 'cancelled']
            if behind is None or any(job.get('conclusion') in FAILED for job in behind) or not cancelled:
                return False
            # #6486: a cancelled job whose step had already failed for the PR's reasons is that failure, not a cancel.
            if any(cancelled_job_failed_in_pr(github, job) for job in cancelled):
                return False
    except (ReadFailed, AttributeError):
        return False
    return True


BOT = 'github-actions[bot]'
SETUP_RETRY_SEEN = 'merge-queue-dequeued setup-retry'


def all_comments(github, number):
    """Every comment on the PR, a page of 100 at a time: a PR with lane, audit and bot comments passes 100, and a retry
    marker that falls off the first page would make the retry cap fail (review of #4940)."""
    found = []
    for page in range(1, 11):
        batch = github.get(f'issues/{number}/comments?per_page=100&page={page}')
        if not isinstance(batch, list):
            break
        found += batch
        if len(batch) < 100:
            break
    return found


def from_bot(comments):
    """The bodies of the workflow's own comments. Every marker this file or the label bridge acts on is read from these
    only: anyone can comment on a public PR, and a pasted marker must neither hold a PR nor let it back in (#6453)."""
    return [c.get('body') or '' for c in comments if (c.get('user') or {}).get('login') == BOT]


def retried_already(comments):
    """Whether the workflow's own comment carries the setup-retry marker. Anyone can comment, so a marker written by
    another account counts for nothing (AGENTS.md: text from outsiders is data)."""
    return any(SETUP_RETRY_SEEN in (c.get('body') or '') and (c.get('user') or {}).get('login') == BOT for c in comments)


def setup_retry_not_before(github):
    return (github.now() if hasattr(github, 'now') else datetime.datetime.now(datetime.timezone.utc)) + SETUP_RETRY_DELAY


def group_base(run):
    """The commit a merge group was built on: its branch is gh-readonly-queue/<trunk>/pr-<n>-<base sha>."""
    match = re.search(r'-([0-9a-f]{40})$', str((run or {}).get('head_branch', '')))
    return match.group(1) if match else None


def alone_on_trunk(github, run, trunk):
    """Whether the group held nothing but the trunk and this PR: its base commit is on the trunk itself, not another
    entry's group commit. Unknown counts as no, so a failed read never holds a PR out."""
    base = group_base(run)
    if not base:
        return False
    try:
        status = github.get(f'compare/{trunk}...{base}').get('status')
    except ReadFailed:
        return False
    return status in ('identical', 'behind')


def own_failures(comments, head):
    """How many of the workflow's own comments say this commit failed a group alone. Anyone can comment, so a marker
    from another account counts for nothing."""
    marker = OWN_FAILURE_MARKER.format(head=head)
    return sum(1 for c in comments if marker in (c.get('body') or '') and (c.get('user') or {}).get('login') == BOT)


def carries_arm_label(pr):
    return any((label or {}).get('name') == ARM_LABEL for label in pr.get('labels') or [])


def nothing_failed(reason, check):
    """A removal in which no check failed and that is not a conflict, a merge or a removal by hand: a cancelled
    check, or one that never reported before the queue's timeout. Nothing in the PR needs fixing."""
    upper = (reason or '').upper()
    return not check and upper not in NO_LABEL_REASONS and not is_conflict(reason)


def is_conflict(reason):
    upper = (reason or '').upper()
    return any(word in upper for word in CONFLICT_REASONS)


def setup_sentence(setup):
    """What failed, in a sentence, for a group that failed only in setup."""
    where = '; '.join(f'"{name}" in its step "{step}"' for name, step in setup['steps'])
    return f'Every failed job failed outside your code: {where}.'


def comment_body(number, reason, head, check, armed=True, cancelled=None, retry=False, requeued=None, setup=None,
                 own=None, no_runner=None):
    lines = [MARKER.format(head=head),
             f'**Left the merge queue** ({reason or "no reason given"}).']
    if own:
        lines[0] += '\n' + OWN_FAILURE_MARKER.format(head=own['head'])
    if no_runner:
        lines[0] += '\n' + NO_RUNNER_MARKER.format(head=no_runner['head'])
        lines.append(f'GitHub had no free machine for "{(cancelled or {}).get("name", "?")}" on the merge group `{head[:7]}` '
                     f'and dropped it before it ran: {(cancelled or {}).get("html_url", "")}. Nothing needs fixing in the PR.')
        if not armed:
            lines.append(f'It has no `{ARM_LABEL}` label, so nothing queues it again: tap Merge again, or add '
                         f'`{ARM_LABEL}`.')
        elif not retry:
            lines.append(f'That has now happened {no_runner["count"]} times to this commit, so `{ARM_LABEL}` came off until '
                         f'GitHub has machines again. To queue it again, add `{ARM_LABEL}`; no push is needed.')
        elif requeued:
            lines.append(f'It keeps `{ARM_LABEL}` and is set to merge again now (time {no_runner["count"]} of '
                         f'{NO_RUNNER_LIMIT}).')
        else:
            lines.append(f'It keeps `{ARM_LABEL}`; setting it to merge again failed here, so the label bridge\'s sweep '
                         f'will queue it.')
        return '\n\n'.join(lines)
    if setup and setup.get('when'):
        lines[0] += '\n' + SETUP_RETRY_MARKER.format(when=setup['when'])
        lines.append(f'{setup_sentence(setup)} That is a setup step or a download (a runner problem or a host that was '
                     f'down), so nothing needs fixing in the PR. Failed check: {check.get("html_url", "") if check else ""}')
        if armed:
            lines.append(f'It keeps `{ARM_LABEL}`. The label bridge\'s sweep sets it to merge again after '
                         f'{setup["when"]} (about {int(SETUP_RETRY_DELAY.total_seconds() // 60)} minutes), once. If it fails '
                         f'in a setup step again it is held as a failure.')
        else:
            lines.append(f'It has no `{ARM_LABEL}` label, so nothing queues it again: tap Merge again, or add '
                         f'`{ARM_LABEL}`.')
        return '\n\n'.join(lines)
    if nothing_failed(reason, check) and (cancelled or retry or 'TIME' in (reason or '').upper()):
        if cancelled:
            where = f'"{cancelled.get("name", "?")}" on the merge group `{head[:7]}` was cancelled, not failed: ' \
                    f'{cancelled.get("html_url", "")}'
        else:
            where = f'No check failed on the merge group `{head[:7]}`; one did not report before the queue\'s time ' \
                    f'limit (usually no runner was free)'
        if retry:
            lines[0] += '\n' + RETRY_MARKER
            lines.append(f'{where}. That usually means it ran out of time, so nothing needs fixing in the PR.')
            if not armed:
                # #4942 audit: a PR set to merge by hand, without the label, is queued again by nothing here.
                lines.append(f'It has no `{ARM_LABEL}` label, so nothing queues it again: tap Merge again, or add '
                             f'`{ARM_LABEL}`.')
            elif requeued:
                lines.append(f'It keeps `{ARM_LABEL}` and is set to merge again now, once.')
            else:
                lines.append(f'It keeps `{ARM_LABEL}`; setting it to merge again failed here, so the label bridge\'s '
                             f'sweep will queue it, once.')
            return '\n\n'.join(lines)
        again = 'It was cancelled on its last try too' if cancelled else 'That happened on its last try too'
        lines.append(f'{where}. {again}, so it is held as a failure this time.')
        lines.append(f'To get back in: find why that job does not finish, push, then add `{ARM_LABEL}` again.')
        return '\n\n'.join(lines)
    if reason.upper() in MANUAL_REASONS:
        if armed:
            lines.append(f'It was taken out by hand, so `{ARM_LABEL}` came off and it will not be queued again.')
            lines.append(f'To queue it again, add `{ARM_LABEL}` again.')
        else:
            lines.append('It was taken out by hand.')
        return '\n\n'.join(lines)
    if check:
        lines.append(f'Failed check: "{check.get("name", "?")}" on the merge group `{head[:7]}`: {check.get("html_url", "")}')
        if own:
            if own['count'] >= OWN_FAILURE_LIMIT:
                lines.append(f'That group held nothing but main and this PR, and commit `{own["head"][:7]}` has now failed '
                             f'that way {own["count"]} times, so the queue will not take this commit again, even if '
                             f'`{ARM_LABEL}` is added again. Push a fix.')
            else:
                lines.append(f'That group held nothing but main and this PR, so the failure is this PR\'s, not one ahead '
                             f'of it. If it was a flaky test, adding `{ARM_LABEL}` again retries this commit once; a second '
                             f'failure like this holds commit `{own["head"][:7]}` out of the queue until a new push.')
        if setup:
            lines.append(f'{setup_sentence(setup)} It was set to merge again once for that and failed the same way, so '
                         f'it is held as a failure this time.')
    elif is_conflict(reason):
        lines.append('The merge queue could not merge it onto main as it stands: it conflicts with main or with a PR '
                     'ahead of it in the queue. Merge main into the branch and resolve it.')
    else:
        lines.append(f'No failed check found on the merge group `{head[:7]}`.')
    again = f'add `{ARM_LABEL}` again' if armed else f'tap Merge again (or add `{ARM_LABEL}`)'
    lines.append(f'To get back in: fix it, push, then {again}.')
    return '\n\n'.join(lines)


def audit_holds(comments, head, removed_at=''):
    """Whether the newest audit of the PR's head had blocking findings when it left the queue (#6834): the label bridge
    took it out for that. A later audit doesn't count: the sweep can run after a clean re-audit."""
    try:  # both workflows that run this check lane_merge_rules.py out beside it
        import lane_merge_rules as rules
    except ImportError:  # pragma: no cover
        return False
    before = [c for c in comments if rules.trusted_comment(c)
              and (not removed_at or (c.get('created_at') or '') <= removed_at)]
    return bool(head) and bool(rules.blocking_audit(before, head))


def notify(github, event, out=sys.stdout):
    """Post the one comment and label. Returns what it did, for the tests and the log; never raises on a read.
    `event` is a `dequeued` payload, or one `removal_event` built from the timeline, which also names the group's run
    (`group_run`) and the removal's node id (`removal_id`)."""
    pr = event.get('pull_request') or {}
    number = pr.get('number')
    reason = event.get('reason') or ''
    removal_id = event.get('removal_id')
    if not number:
        warn('no pull request in the event', out)
        return 'skipped: no PR'
    if pr.get('merged') or reason.upper() in ('MERGE', 'MERGED', 'ALREADY_MERGED'):
        print(f'#{number} merged; nothing to say.', file=out)
        return 'skipped: merged'
    try:
        run = event['group_run'] if 'group_run' in event else latest_group_run(github, number)
        head = (run or {}).get('head_sha') or (pr.get('head') or {}).get('sha') or 'unknown'
        check = failed_check(github, run['head_sha']) if run and run.get('head_sha') else None
        cancelled = None
        if check and reason.upper() not in NO_LABEL_REASONS and not is_conflict(reason) \
                and only_cancelled_gates(github, failed_checks(github, run['head_sha'])):
            cancelled, check = check, None   # a gate red only because a half was cancelled: a cancel (#6080)
        if not cancelled and nothing_failed(reason, check) and run and run.get('head_sha'):
            cancelled = cancelled_check(github, run['head_sha'])
        dropped = bool(cancelled) and reason.upper() not in MANUAL_REASONS and only_no_runner(github, run['head_sha'])
        outside, steps = False, []
        if check and reason.upper() not in NO_LABEL_REASONS and not is_conflict(reason):
            try:
                outside, steps = failed_outside_pr(github, failed_checks(github, run['head_sha']))
            except ReadFailed:
                outside = False   # not knowing is the status quo: the PR is told it failed
        comments = all_comments(github, number)
        own = None
        if check and not outside and reason.upper() not in NO_LABEL_REASONS and not is_conflict(reason) \
                and alone_on_trunk(github, run, (pr.get('base') or {}).get('ref') or 'main'):
            pr_head = (pr.get('head') or {}).get('sha')
            if pr_head:
                own = {'head': pr_head, 'count': own_failures(comments, pr_head) + 1}
    except ReadFailed as error:
        warn(f'#{number}: could not read GitHub, no comment posted ({error})', out)
        return 'skipped: read failed'
    told = from_bot(comments)
    # A removal found by the sweep is keyed on its own event id: two removals of one commit with no group (two
    # conflicts) are two removals. A `dequeued` payload has no id and keys on the group head, as before.
    marker = EVENT_MARKER.format(id=removal_id) if removal_id else MARKER.format(head=head)
    if any(marker in body for body in told):
        print(f'#{number}: already told about {"that removal" if removal_id else "group " + head[:7]}.', file=out)
        return 'skipped: already told'
    if reason.upper() in MANUAL_REASONS and carries_arm_label(pr) \
            and audit_holds(comments, (pr.get('head') or {}).get('sha'), event.get('removed_at') or ''):
        # Not a "stop": `automerge` stays, so a clean audit of this head (an accepted finding) queues it again.
        if removal_id:
            marker = EVENT_MARKER.format(id=removal_id)  # the bridge queues nothing with an unmarked removal
        try:
            github.post(f'issues/{number}/comments', {'body': f'{marker}\n**Left the merge queue**: the audit of its head '
                                                             'has blocking findings. `automerge` stays; a clean audit of '
                                                             'the head queues it again.'})
        except (subprocess.SubprocessError, OSError) as error:
            warn(f'#{number}: could not post ({error!r})', out)
            return 'skipped: post failed'
        return 'told: audit hold'
    # A group nothing failed in (a cancelled check, or a queue timeout with no check reported) gets one retry.
    # MANUAL removals are not retried: they mean "stop".
    retry = nothing_failed(reason, check) and reason.upper() not in MANUAL_REASONS \
        and (bool(cancelled) or 'TIME' in reason.upper()) \
        and not any(RETRY_MARKER in body for body in told)
    armed = carries_arm_label(pr)
    idle = None
    if dropped:
        # #7074: GitHub had no machine. Not the PR's, and not the cancel retry, which is for a job that may hang.
        pr_head = (pr.get('head') or {}).get('sha') or 'unknown'
        count = sum(NO_RUNNER_MARKER.format(head=pr_head) in body for body in told) + 1
        idle = {'head': pr_head, 'count': count}
        retry = not armed or count < NO_RUNNER_LIMIT
    # A PR with no `automerge` (an owner-tap PR, or a Merge tapped by hand) is never retried here: the bridge would queue
    # an owner-tap PR without his tap, and a hand tap would spend its one retry on nothing.
    outside = outside and armed
    setup = {'steps': steps} if outside else None
    keyed = (EVENT_MARKER.format(id=removal_id) + '\n') if removal_id else ''
    try:
        if outside and not retried_already(comments):
            # One retry for a failure outside the PR: keep `automerge`, say when the bridge's sweep may queue it again.
            setup['when'] = setup_retry_not_before(github).strftime(TIME_FORMAT)
            github.post(f'issues/{number}/comments',
                        {'body': keyed + comment_body(number, reason, head, check, armed, setup=setup)})
            print(f'#{number}: group {head[:7]} failed only outside the PR; left armed for one retry after '
                  f'{setup["when"]}.', file=out)
            return 'told: setup retry'
        requeued = github.requeue(number) if retry and armed and hasattr(github, 'requeue') else None
        body = keyed + comment_body(number, reason, head, check, armed, cancelled, retry, requeued, setup,
                                    None if outside else own, idle)
        if retry:
            github.post(f'issues/{number}/comments', {'body': body})
            print(f'#{number}: nothing failed in group {head[:7]}; left armed for one retry'
                  f'{" and set to merge again" if requeued else ""}.', file=out)
            return 'told: retry'
        # The comment is what marks a sweep's removal as handled, so there it goes last: a label change that fails
        # leaves the removal unmarked, the bridge keeps the PR out, and the next sweep tries again (#6453).
        if not removal_id:
            github.post(f'issues/{number}/comments', {'body': body})
        elif rearmed_after(github, number, event.get('removed_at') or ''):
            # Someone added an arming label after this removal while the sweep ran: that is "fixed, go", and
            # `needs-fix` now would land after it and hold the PR until a second re-arm (review of #6485).
            print(f'#{number}: armed again since it left the queue; nothing to do.', file=out)
            return 'skipped: re-armed'
        stop(github, pr, reason, armed, out, needs_fix=not idle)
        if removal_id:
            github.post(f'issues/{number}/comments', {'body': body})
    except (subprocess.SubprocessError, OSError) as error:
        warn(f'#{number}: could not post ({error!r})', out)
        return 'skipped: post failed'
    print(f'#{number}: told why it left the queue (group {head[:7]}).', file=out)
    return 'told'


def rearmed_after(github, number, when):
    """Whether an arming label was added after `when`, read fresh (one timeline page). A failed read counts as no."""
    if not when or not hasattr(github, 'timeline_page'):
        return False
    try:
        page = github.timeline_page(number)
    except ReadFailed:
        return False
    return latest_label_event({'timelineItems': page}, 'LabeledEvent', ARMING_LABELS) > when


def stop(github, pr, reason, armed, out, needs_fix=True):
    """`needs-fix` for a removal that is the PR's, and `automerge` off for every removal left: merged PRs and a first
    cancelled group never get here, so each of these means "stop". `needs_fix` is False when GitHub ran out of machines (#7074): the PR only rests."""
    number = pr.get('number')
    if needs_fix and reason.upper() not in NO_LABEL_REASONS:
        github.post(f'issues/{number}/labels', {'labels': [LABEL]})
    if armed:
        github.delete(f'issues/{number}/labels/{ARM_LABEL}')
        # #5281: undo a re-queue that slipped in before the label above came off.
        if reason.upper() not in NO_LABEL_REASONS and hasattr(github, 'stop_merging'):
            pr_head = (pr.get('head') or {}).get('sha')
            try:
                in_queue = bool(pr_head) and pr_head in github.queue_heads()
            except ReadFailed:
                in_queue = True
            if not github.stop_merging(number, pr.get('node_id'), in_queue):
                warn(f'#{number}: could not make sure it is no longer set to merge', out)


# --- sweep (#6453) ------------------------------------------------------------------------------------------------

def timeline(pr):
    return ((pr.get('timelineItems') or {}).get('nodes')) or []


def latest_label_event(pr, kind, names):
    """The time of the PR's latest `kind` (LabeledEvent or UnlabeledEvent) for one of `names`, or ''."""
    return max((item.get('createdAt') or '' for item in timeline(pr)
                if item.get('__typename') == kind and ((item.get('label') or {}).get('name')) in names), default='')


MERGED_REASONS = ('MERGE', 'MERGED', 'ALREADY_MERGED')
FAILED_REASONS = ('FAILED_CHECKS', 'CI_FAILURE')


def failed_head(removal):
    """The PR head the removal's merge group was built from (the group commit's second parent), or None."""
    nodes = (((removal.get('beforeCommit') or {}).get('parents') or {}).get('nodes')) or []
    return nodes[1].get('oid') if len(nodes) > 1 else None


def pending_removals(pr):
    """The removals the sweep may still have to handle, oldest first (whether each was handled is the workflow's
    marker for its id, `removal_handled`). The label bridge reads this too, so the two agree.

    Only removals since HANDLED_BEFORE and since the latest time an arming label was added (a re-arm says "fixed,
    go"); never one whose reason is a merge (review of #6485: nothing to tell a merged PR); never one whose group was
    built from a commit that is no longer the PR's head (it was pushed since: the failure belongs to the old commit).
    Of those, the latest, unless it is a removal by hand from a PR no longer armed. Whoever did it, a person or an App
    or bot, a removal by hand from a PR that still carries an arming label means "stop" until the label is added
    again (the audit of #6485: skipping every bot's let the next sweep queue a PR a session acting as the App had taken
    out). The pipeline's own take-outs take the label off first (#6421, #6466 on 2026-12-18), so they get no comment.
    And when the latest is a removal by hand, the newest failed-checks removal before
    it too, first: #6375 failed three groups on 2026-12-18 and was then taken out by hand, and the failure is what its
    author needs to hear."""
    arm = latest_label_event(pr, 'LabeledEvent', ARMING_LABELS)
    head = pr.get('headRefOid')
    removals = sorted((item for item in timeline(pr) if item.get('__typename') == 'RemovedFromMergeQueueEvent'
                       and item.get('id') and (item.get('createdAt') or '') >= HANDLED_BEFORE
                       and (item.get('createdAt') or '') > arm
                       and (item.get('reason') or '').upper() not in MERGED_REASONS
                       and failed_head(item) in (None, head)),
                      key=lambda item: item.get('createdAt') or '')
    if not removals:
        return []
    latest = removals[-1]
    manual = (latest.get('reason') or '').upper() in MANUAL_REASONS
    out = []
    if manual:
        failed = [item for item in removals[:-1] if (item.get('reason') or '').upper() in FAILED_REASONS]
        if failed:
            out.append(failed[-1])
    armed = any(node.get('name') in ARMING_LABELS for node in ((pr.get('labels') or {}).get('nodes') or []))
    if armed or not manual:
        out.append(latest)
    return out


def removal_handled(removal, bot_bodies):
    """Whether one of the workflow's own comments carries this removal's marker."""
    marker = EVENT_MARKER.format(id=removal['id'])
    return any(marker in body for body in bot_bodies)


def removal_event(pr, removal):
    """The `dequeued` payload's fields `notify` reads, from the PR and its timeline event. The PR head that failed is
    the group commit's second parent; the group's base is its first."""
    commit = removal.get('beforeCommit') or {}
    parents = [node.get('oid') for node in ((commit.get('parents') or {}).get('nodes') or [])]
    group = None
    if commit.get('oid'):
        group = {'head_sha': commit['oid']}
        if parents and parents[0]:
            group['head_branch'] = f'{QUEUE_PREFIX}pr-{pr["number"]}-{parents[0]}'
    head = parents[1] if len(parents) > 1 and parents[1] else pr.get('headRefOid')
    return {'reason': removal.get('reason') or '', 'removal_id': removal['id'], 'group_run': group,
            'removed_at': removal.get('createdAt') or '',
            'pull_request': {'number': pr['number'], 'merged': False, 'node_id': pr.get('id'), 'head': {'sha': head},
                             'base': {'ref': pr.get('baseRefName') or 'main'},
                             'labels': list(((pr.get('labels') or {}).get('nodes')) or [])}}


def sweep(github, out=sys.stdout):
    """Handle every open PR's latest unhandled removal, then cancel dead group runs. 1 when the PR list could not be
    read or a removal could not be handled, so the step shows red; the bridge holds those PRs either way."""
    try:
        pulls = github.open_pulls()
    except ReadFailed as error:
        warn(f'could not list open PRs, marked nothing ({error})', out)
        cancel_dead(github, out)
        return 1
    failed = 0
    waiting = [(pr, removal) for pr in pulls for removal in pending_removals(pr)]
    print(f'{len(waiting)} removals from the merge queue since their PRs were last armed', file=out)
    for pr, removal in waiting:
        print(f'#{pr["number"]}: removed {removal.get("createdAt")} ({removal.get("reason") or "no reason"})', file=out)
        did = notify(github, removal_event(pr, removal), out)
        if did in ('skipped: read failed', 'skipped: post failed'):
            failed += 1
    cancel_dead(github, out)
    return 1 if failed else 0


# --- cancel -------------------------------------------------------------------------------------------------------

def of_live_groups(runs, get):
    """The runs whose merge group still has its queue branch, or None when the branches can't be read (#7179). A run
    of a destroyed group can stay `queued` for weeks, and GitHub refuses to cancel one that never got as far as its
    jobs (409), so no reader may take `queued` to mean someone is waiting. `get(path)` reads the repository's REST API.
    Read the runs before calling this, so a group made between the two reads is never judged dead."""
    if not runs:
        return []
    refs = get(f'git/matching-refs/heads/{QUEUE_PREFIX.rstrip("/")}')
    if not isinstance(refs, list):
        return None
    heads = {(ref.get('object') or {}).get('sha') for ref in refs}
    return [run for run in runs if run.get('head_sha') in heads]

def active_queue_runs(github):
    runs = {}
    for status in ACTIVE:
        for run in github.get(f'actions/runs?status={status}&per_page=100').get('workflow_runs', []):
            if str(run.get('head_branch', '')).startswith(QUEUE_PREFIX):
                runs[run['id']] = run
    return list(runs.values())


def cancel_dead(github, out=sys.stdout):
    """Cancel queued or running runs of destroyed merge groups. Returns the cancelled run ids."""
    try:
        runs = active_queue_runs(github)   # first: see the module docstring
        if not runs:
            return []
        live = github.queue_heads()         # second
    except ReadFailed as error:
        warn(f'could not read the runs or the queue, cancelled nothing ({error})', out)
        return []
    cancelled = []
    for run in runs:
        if run.get('head_sha') in live:
            continue
        try:
            github.post(f'actions/runs/{run["id"]}/cancel', {})
            cancelled.append(run['id'])
            print(f'Cancelled run {run["id"]} on {run.get("head_branch")}: its group left the queue.', file=out)
        except (subprocess.SubprocessError, OSError) as error:
            warn(f'could not cancel run {run["id"]} ({error!r})', out)
    return cancelled


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--sweep', action='store_true', help="handle every open PR's latest removal from the queue")
    mode.add_argument('--event', help='one `dequeued` event payload (JSON file)')
    args = parser.parse_args(argv)
    github = GitHub(os.environ['GH_REPO'])
    if args.sweep:
        return sweep(github)
    with open(args.event) as handle:
        event = json.load(handle)
    notify(github, event)
    cancel_dead(github)
    return 0


if __name__ == '__main__':
    sys.exit(main())
