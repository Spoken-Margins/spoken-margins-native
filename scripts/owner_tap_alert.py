#!/usr/bin/env python3
"""Tell the owner's phone when a PR into next waits only for his merge tap (#2047).

No agent merges a PR touching `.github/`, the merge rules or a script the CI runs (owner rules 2026-10-09 and
2026-12-10, the list in scripts/owner_tap_paths.py); the owner merges those himself. Nothing told him when
one was ready: every agent comment is posted under his own account, and GitHub never notifies anyone of their
own activity. On 2026-10-18 #1964, #1966, #2038 and #1885 sat waiting only for his tap.

Run in GitHub Actions as `github-actions[bot]` (see "Where it runs" below), for each open PR into the base that
touches those paths and is ready, it posts one comment that @mentions the owner. The GitHub mobile app pushes
mentions by default, and tapping the push opens the PR. A PR is ready when all of these hold (`readiness`):

1. it is not a draft, and its head is in this repository (no forks);
2. GitHub says it merges cleanly (`mergeable` true; an unknown answer waits for the next run);
3. no check run or commit status on the head failed or is still running (this workflow's own job is ignored), the
   `workflow files parse` check (workflow-files.yml, the guard tests) has passed on the head as a `pull_request` run,
   and the base has not changed `.github/workflows/` or the guard test since the base commit that run merged with
   (compared by what the paths hold at that commit and now, not by date or a file list). That check tests the merge
   of the head with the base as it was at the PR's last push, so a base that gained a rule afterwards leaves a green
   check that never ran the rule: #2641 merged that way and broke `main` (#2711, #2714). A stale PR is not ready, and
   one that was already alerted gets a single "hold your tap, update the branch" comment, with no clean audit
   follow-up under it;
4. if a Claude (or legacy Codex) audit names the head, the newest one opens "No blocking findings". With no audit
   of the head the PR is still ready, and the alert says so: on 2026-10-18 none of the four PRs above had a lane
   report or an audit, because nothing arms a PR the runner can't merge, so waiting for one would never alert;
5. no alert names this head yet. The alert carries `<!-- owner-tap-alert: <full head sha> -->`, so a new push
   alerts again once it is ready and a re-run never repeats one.

Persistent label (owner, 2026-10-22). While a PR qualifies for his tap (every rule above except "no alert names this
head yet", so it keeps the label after the alert), it carries `needs-owner-tap`, so he can filter for what waits on
him. The label is created when missing. It comes off when the PR stops qualifying (new head with failing or pending
checks, a blocking audit, a conflict, a draft) or no longer touches the owner-tap paths, and a sweep of every open
PR also strips it from closed and merged PRs. A PR the owner has already tapped loses it and gets no alert, so the
list is what still waits on him (#4939): his `owner-tap` label, or (owner, 2026-11-24) his approving review of the
current head, the same rule merge_policy.py reads (scripts/owner_review_tap.py). The reviews are read only for an
owner-tap PR without the label, and his review (submitted or dismissed) starts owner-tap-alert.yml, so the label
comes off when he approves. Adding and
removing it needs `issues: write` and `pull-requests: write` on the job token: with `pull-requests: read` GitHub
answered every label and comment write on a PR with 403, so no PR got the label or an alert (every run read on
2026-11-22, 02:21 to 05:19 UTC, ended in that 403; #4939). The list: https://github.com/Spoken-Margins/spoken-margins-native/pulls?q=is%3Apr+is%3Aopen+label%3Aneeds-owner-tap

An alert posted before the audit says so. When the audit of that head lands afterwards (the audit script audits an
owner-tap PR once its checks finish and then asks for a check, #2052), one follow-up comment says "no blocking
findings" or names the blocking verdict, so his tap rests on the audit either way. One follow-up per head.

Only trusted comments are read (scripts/comment_trust.py, #1822), so after the repository goes public a
stranger's look-alike audit or alert marker can't start or stop an alert.

Any doubt (an API error, a head that moved during the run) posts nothing for that PR; the next run tries again.

Where it runs. The alert must come from the bot, so it is posted only inside GitHub Actions:
  * at the end of hosted-portable.yml and shipped-build-compat.yml (their `owner-tap-alert` job, `--pr N`), so it is
    decided when a PR's checks finish. A workflow_dispatch can't start it: GitHub reads a workflow's dispatch
    trigger from main, which doesn't carry this one until #1492 (hosted-app-macos.yml records the same limit);
  * in owner-tap-alert.yml when the PR gets the `owner-tap-check` label (`--pr N --clear-label owner-tap-check`).
From the Mac, where `gh` is the owner and a comment would notify nobody, `--via-label owner-tap-check` checks the
same rules and, for a ready PR, removes and re-adds that label instead of commenting; the labeled run posts. The
audit script re-adds the label after auditing an owner-tap PR.

  python3 scripts/owner_tap_alert.py --pr N [--clear-label owner-tap-check]       (in Actions)
  python3 scripts/owner_tap_alert.py --via-label owner-tap-check [--pr N]           (on the Mac)
  python3 scripts/owner_tap_alert.py --dry-run

GH_TOKEN (Actions) and GH_REPO (owner/name) come from the environment; --mention defaults to the repository's
owner. Stdlib only.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import comment_trust  # noqa: E402
import owner_tap_paths as owner_tap_list  # noqa: E402  (checked out with this file, #6113)
try:  # the workflows check out a few files; one that predates this module still runs, on the label alone
    import owner_review_tap  # noqa: E402
except ImportError:  # pragma: no cover
    owner_review_tap = None
try:  # the same for no_runner (#6822): without it every check that ended badly is a failure, as before
    import no_runner  # noqa: E402
except ImportError:  # pragma: no cover
    no_runner = None

# The owner-tap paths: scripts/owner_tap_paths.py, the one list (#6113).
OWNER_LOGIN = 'uncomposed'  # who to @mention; the repo's owner is the org after #2169
OWNER_TAP_FILES = owner_tap_list.OWNER_TAP_FILES
OWNER_TAP_PREFIXES = owner_tap_list.OWNER_TAP_PREFIXES
# The audit formats (scripts/lane_merge_rules.py AUDITS, AUDIT_SHA, CLEAN_AUDIT). A test keeps them equal.
AUDITS = ('**Codex audit (Astra)', '## Codex audit', '**Claude audit on `')
AUDIT_SHA = re.compile(r'`([0-9a-f]{7,40})`')
CLEAN_AUDIT = re.compile(r'no (blocking )?findings\b', re.I)
MARKER = '<!-- owner-tap-alert: {sha} -->'
MARKER_RE = re.compile(r'<!-- owner-tap-alert: ([0-9a-f]{40}) -->')
FOLLOWUP_MARKER = '<!-- owner-tap-audit: {sha} -->'
FOLLOWUP_RE = re.compile(r'<!-- owner-tap-audit: ([0-9a-f]{40}) -->')
NO_AUDIT_TEXT = 'no Claude audit covers this head'  # what an alert posted before the audit says (alert_body)
# The job that runs this script (the same name in all three workflows): it is running on the head while it checks it.
OWN_CHECKS = {'owner-tap-alert'}
# Gates, not tests (#4693): "merge policy" stays red until the PR has its audit and the owner's `owner-tap` label. A
# red gate must not count as a failed check here, or the audit script (which reads this) never audits an owner-tap PR
# and this alert never tells the owner it is ready: each waits on the other.
# The job is named apart from the check it writes (#4986), and that check is a commit status, not a check run (#5162),
# so both lists below skip these names.
GATE_CHECKS = {'merge policy', 'merge policy run'}
# Checks whose cancelled run is no failure (#5249). lane-conflicts' `check` runs in one concurrency group and every run
# sweeps all armed PRs, so a burst of pushes cancels older runs by design and the newest run covers the cancelled one.
# Read as failed, it kept the audit off #5161, #5177, #5185 and #5186 for 3 to 4 hours until each was re-run by hand.
# Only names listed here: a cancelled `compat` or `signoff` has checked nothing, so it still holds the audit and the
# alert. A job GitHub never gave a runner (no_runner.py, #6822) reads as `waiting`, which still holds both unless GitHub
# requires that check before a merge anyway (the audit's rule). A test keeps each name a lane-conflicts job and out of the required set (scripts/required_checks.py).
CANCEL_SUPERSEDED_CHECKS = {'check'}
LABEL = 'owner-tap-check'  # the Mac's and the audit script's way to ask Actions for a check (--via-label)
OWNER_TAP_LABEL = 'owner-tap'  # the owner's own tap (merge_policy.py reads it); a PR that carries it no longer waits on him
MERGEABLE_TRIES = 4  # GitHub works `mergeable` out on the first read after a push; ask again a few times (#4939)
MERGEABLE_WAIT = 5  # seconds between those reads
TAP_LABEL = 'needs-owner-tap'  # persistent: this PR waits only for the owner's merge tap
TAP_LABEL_DESCRIPTION = "Waits only for the owner's merge tap (.github, merge-rules or CI script change)"
TAP_LABEL_COLOR = '0075ca'  # blue
ALREADY_ALERTED = 'already alerted on'
# The check that runs scripts/tests/test_workflow_files.py on every PR (workflow-files.yml, #2596) and what that test
# reads. A PR that touches .github/ is ready only when this check is green on its head, was a `pull_request` run
# (which tests the merge of the head with the base), and the base has not changed any of these paths since the base
# commit it tested: GitHub tests the merge with the base as it was at the PR's last push, so #2641 passed it on
# 2026-10-25, the base then gained the continue-on-error rule, and the tap merged a red result (#2711, #2714). The
# comparison is by commit (the run's recorded base against the base now), not by date: a re-run of the job keeps
# the original merge commit but starts later, and a merged PR's own commits keep their old dates.
GUARD_CHECK = 'workflow files parse'
GUARD_PATHS = ('.github/workflows', 'scripts/tests/test_workflow_files.py')
RUN_ID = re.compile(r'/actions/runs/(\d+)/')
STALE_MARKER = '<!-- owner-tap-stale: {sha} -->'
STALE_RE = re.compile(r'<!-- owner-tap-stale: ([0-9a-f]{40}) -->')
FAILED = {'failure', 'timed_out', 'cancelled', 'action_required', 'startup_failure', 'stale'}


def owner_tap_paths(files: list[dict]) -> list[str]:
    """The changed paths only the owner merges, counting both sides of a rename (REST pulls/N/files shape)."""
    paths = set()
    for f in files:
        paths.update(p for p in (f.get('filename'), f.get('previous_filename')) if p)
    return sorted(p for p in paths if owner_tap_list.is_owner_tap(p))


def is_audit(body: str) -> bool:
    heading = body.partition('\n')[0].rstrip()
    return body.startswith(AUDITS[:2]) or bool(re.fullmatch(r'\*\*Claude audit on `[0-9a-f]{7,40}`\*\*', heading))


def head_audit_verdict(comments: list[dict], head: str) -> str | None:
    """The verdict line of the newest trusted audit whose heading names the head, or None when there is none."""
    verdict, newest = None, ''
    for c in comment_trust.trusted_only(comments):
        body = (c.get('body') or '').lstrip()
        if not is_audit(body):
            continue
        heading, _, rest = body.partition('\n')
        if any(head.startswith(sha) for sha in AUDIT_SHA.findall(heading)) and (c.get('created_at') or '') >= newest:
            newest = c.get('created_at') or ''
            verdict = next((line.strip() for line in rest.splitlines() if line.strip()), '')
    return verdict


def alerted(comments: list[dict], head: str) -> bool:
    return any(head in MARKER_RE.findall(c.get('body') or '') for c in comment_trust.trusted_only(comments))


def checks_state(check_runs: list[dict], statuses: list[dict],
                 unplaced: set[int] = frozenset()) -> tuple[str, list[str]]:
    """('failed' | 'pending' | 'waiting' | 'ok', names) for the head's check runs (newest per name) and commit
    statuses. `unplaced` is no_runner.never_started's answer: those checks have no result, so the head is `waiting`
    (for a runner) when nothing failed or is still running."""
    failed, pending, waiting = [], [], []
    for run in check_runs:
        name = run.get('name') or '?'
        if name in OWN_CHECKS or name in GATE_CHECKS:
            continue
        if run.get('status') != 'completed':
            pending.append(name)
        elif run.get('id') in unplaced:
            waiting.append(name)
        elif run.get('conclusion') == 'cancelled' and name in CANCEL_SUPERSEDED_CHECKS:
            continue  # superseded by a newer sweep (#5249), above
        elif run.get('conclusion') in FAILED:
            failed.append(name)
    seen = set()
    for status in statuses:  # newest first from the API: the first per context is the current one
        context = status.get('context') or '?'
        if context in seen or context in GATE_CHECKS:
            continue
        seen.add(context)
        if status.get('state') in ('failure', 'error'):
            failed.append(context)
        elif status.get('state') == 'pending':
            pending.append(context)
    if failed:
        return 'failed', failed
    if pending:
        return 'pending', pending
    if waiting:
        return 'waiting', waiting
    return 'ok', []


def qualifies(ready: bool, why: str) -> bool:
    """Whether a `readiness` answer means the PR waits for the owner's tap: ready, or ready but already alerted."""
    return ready or why.startswith(ALREADY_ALERTED)


def guard_run(check_runs: list[dict]) -> dict | None:
    """The head's run of the workflow-files check, or None when it has not run (or its workflow would not parse)."""
    return next((run for run in check_runs if run.get('name') == GUARD_CHECK), None)


def labelled_tap(pr: dict) -> bool:
    """Whether the PR carries the owner's `owner-tap` label (the REST pulls/N shape)."""
    return any(label.get('name') == OWNER_TAP_LABEL for label in pr.get('labels') or [])


def tapped(pr: dict, reviews: list[dict] | None = None) -> str:
    """How the owner has tapped the PR ('' when he has not): his `owner-tap` label, or his approving review of the
    current head (owner_review_tap.owner_approved; REST pulls/N/reviews shape)."""
    if labelled_tap(pr):
        return f'`{OWNER_TAP_LABEL}` label'
    if owner_review_tap and reviews and owner_review_tap.owner_approved(reviews, pr['head']['sha']):
        return f'his approval of {pr["head"]["sha"][:7]}'
    return ''


def readiness(pr: dict, files: list[dict], check_runs: list[dict], statuses: list[dict],
              comments: list[dict], repo: str, guard_stale: str = '', reviews: list[dict] | None = None,
              unplaced: set[int] = frozenset()) -> tuple[bool, str]:
    """(ready, why) for one open PR. `pr` is the REST pulls/N shape. `guard_stale` is why the head's
    workflow-files check no longer vouches for the merge with the base ('' when it does; `guard_staleness`).
    `reviews` is the PR's reviews (pulls/N/reviews), for the owner's approval."""
    head = pr['head']['sha']
    tap = owner_tap_paths(files)
    if not tap:
        return False, 'no owner-tap paths'
    how = tapped(pr, reviews)
    if how:
        return False, f'already tapped ({how})'
    if pr.get('draft'):
        return False, 'draft'
    if (pr['head'].get('repo') or {}).get('full_name') != repo:
        return False, 'head is not in this repository'
    if pr.get('mergeable') is None:
        return False, 'GitHub has not worked out mergeability yet'
    if not pr.get('mergeable') or pr.get('mergeable_state') == 'dirty':
        return False, 'conflicts with the base'
    state, names = checks_state(check_runs, statuses, unplaced)
    if state != 'ok':
        state = 'waiting for a runner' if state == 'waiting' else state
        return False, f'checks {state}: {", ".join(sorted(set(names)))}'
    guard = guard_run(check_runs)
    if guard is None:
        return False, f'`{GUARD_CHECK}` has not run on this head'
    if guard.get('conclusion') != 'success':
        return False, f'`{GUARD_CHECK}` did not pass ({guard.get("conclusion")})'
    if guard_stale:
        return False, f'`{GUARD_CHECK}` is not current: {guard_stale}; update the branch from the base'
    verdict = head_audit_verdict(comments, head)
    if verdict is not None and not CLEAN_AUDIT.match(verdict):
        return False, f'the audit of {head[:7]} has blocking findings'
    if alerted(comments, head):
        return False, f'{ALREADY_ALERTED} {head[:7]}'
    return True, 'ready: ' + ', '.join(tap)


def alert_body(pr: dict, tap: list[str], mention: str, audited: bool) -> str:
    head = pr['head']['sha']
    shown = ', '.join(f'`{p}`' for p in tap[:5]) + (f' and {len(tap) - 5} more' if len(tap) > 5 else '')
    audit = ('the Claude audit of this head found no blocking findings' if audited else NO_AUDIT_TEXT)
    # His tap is the label or an approving review (merge_policy.py), never the merge button, which `merge policy` blocks
    # until one of them is there (#6832). GitHub refuses an approval of one's own PR, so it is not offered on one.
    own = ((pr.get('user') or {}).get('login') or '').casefold() == mention.casefold()
    approve = '' if own else f' Or approve head `{head[:7]}` in a review; a later push needs a new approval.'
    # The bridge's sweep queues it, not the label event; `needs-fix` (a failed queue run) stops the sweep.
    stuck = any(label.get('name') == 'needs-fix' for label in pr.get('labels') or [])
    then = ('It still will not queue: it carries `needs-fix` from a failed queue run, which needs a fix first.' if stuck
            else 'The merge queue then picks it up by itself, usually within about 15 minutes, with no merge button '
                 'to press.')
    return (f'@{mention} ready for your merge tap. This PR touches {shown}, which only you merge. '
            f'On head `{head[:7]}` it merges cleanly, its checks passed, and {audit}. '
            f'Your tap: add the `{OWNER_TAP_LABEL}` label (it also covers later pushes to this PR).{approve} '
            f'{then}\n\n'
            '_Posted by the owner-tap alert (scripts/owner_tap_alert.py, #2047): one alert per head._\n'
            + MARKER.format(sha=head))


def stale_warned(comments: list[dict], head: str) -> bool:
    return any(head in STALE_RE.findall(c.get('body') or '') for c in comment_trust.trusted_only(comments))


def stale_body(head: str, mention: str, stale: str) -> str:
    return (f'@{mention} hold your tap on head `{head[:7]}`: this PR\'s `{GUARD_CHECK}` check no longer vouches for '
            f'the merged result ({stale}). '
            'Update the branch from the base; the new push runs the check again and alerts again once it is ready.\n\n'
            '_Posted by the owner-tap alert (scripts/owner_tap_alert.py, #2714): one warning per head._\n'
            + STALE_MARKER.format(sha=head))


def followed_up(comments: list[dict], head: str) -> bool:
    return any(head in FOLLOWUP_RE.findall(c.get('body') or '') for c in comment_trust.trusted_only(comments))


def alerted_without_audit(comments: list[dict], head: str) -> bool:
    """An alert named this head and said no audit covered it."""
    return any(head in MARKER_RE.findall(c.get('body') or '') and NO_AUDIT_TEXT in (c.get('body') or '')
               for c in comment_trust.trusted_only(comments))


def followup_verdict(pr: dict, comments: list[dict], repo: str) -> str | None:
    """The audit verdict line when a follow-up is due: the head was alerted before its audit, the audit has landed
    since, and no follow-up names the head. None for a draft, a fork, or anything else."""
    head = pr['head']['sha']
    if pr.get('draft') or (pr['head'].get('repo') or {}).get('full_name') != repo:
        return None
    if not alerted_without_audit(comments, head) or followed_up(comments, head):
        return None
    return head_audit_verdict(comments, head)


def followup_body(head: str, mention: str, verdict: str) -> str:
    if CLEAN_AUDIT.match(verdict):
        result = 'it found no blocking findings.'
    else:
        result = f'it has blocking findings, so hold your tap until they are fixed. Its verdict: {verdict[:200]}'
    return (f'@{mention} the Claude audit of head `{head[:7]}` landed after the alert above: {result}\n\n'
            '_Posted by the owner-tap alert (scripts/owner_tap_alert.py, #2052): one follow-up per head._\n'
            + FOLLOWUP_MARKER.format(sha=head))


class GitHubApi:
    def __init__(self, repo: str):
        self.repo = repo

    def _run(self, args: list[str]) -> str:
        return subprocess.run(['gh', 'api', *args], text=True, timeout=60, capture_output=True, check=True).stdout

    def get(self, path: str):
        return json.loads(self._run([f'repos/{self.repo}/{path}']))

    def get_all(self, path: str) -> list:
        pages = json.loads(self._run(['--paginate', '--slurp', f'repos/{self.repo}/{path}']))
        out = []
        for page in pages:
            if isinstance(page, dict) and 'check_runs' in page:
                out.extend(page['check_runs'])
            elif isinstance(page, list):
                out.extend(page)
            else:
                out.append(page)
        return out

    def comment(self, number: int, body: str) -> None:
        self._run(['-X', 'POST', f'repos/{self.repo}/issues/{number}/comments', '-f', f'body={body}'])

    def contents(self, path: str, ref: str):
        """The contents API answer for a path at a ref (a file's object or a directory's entries), None when the path
        does not exist there."""
        try:
            return self.get(f'contents/{path}?ref={ref}')
        except subprocess.CalledProcessError as exc:
            if 'HTTP 404' not in (exc.stderr or ''):
                raise
            return None

    def remove_label(self, number: int, label: str) -> None:
        """Remove a label from the PR; one it doesn't carry is not an error."""
        try:
            self._run(['-X', 'DELETE', f'repos/{self.repo}/issues/{number}/labels/{label}'])
        except subprocess.CalledProcessError as exc:
            if 'HTTP 404' not in (exc.stderr or ''):
                raise

    def add_tap_label(self, number: int) -> None:
        """Add `needs-owner-tap`, creating the label first when the repository lacks it."""
        try:
            self._run(['-X', 'POST', f'repos/{self.repo}/labels', '-f', f'name={TAP_LABEL}',
                       '-f', f'color={TAP_LABEL_COLOR}', '-f', f'description={TAP_LABEL_DESCRIPTION}'])
        except subprocess.CalledProcessError as exc:
            if 'HTTP 422' not in (exc.stderr or ''):  # 422: the label exists already
                raise
        self._run(['-X', 'POST', f'repos/{self.repo}/issues/{number}/labels', '-f', f'labels[]={TAP_LABEL}'])

    def closed_with_tap_label(self) -> list[int]:
        """Closed or merged PRs that still carry `needs-owner-tap` (one call, newest first)."""
        found = self.get_all(f'issues?state=closed&labels={TAP_LABEL}&per_page=100')
        return [i['number'] for i in found if 'pull_request' in i]

    def readd_label(self, number: int, label: str) -> None:
        """Remove and add the label, so GitHub sends a `labeled` event even when the PR already carried it."""
        self.remove_label(number, label)
        self._run(['-X', 'POST', f'repos/{self.repo}/issues/{number}/labels', '-f', f'labels[]={label}'])


def guard_staleness(api: 'GitHubApi', number: int, pr: dict, check_runs: list[dict]) -> str:
    """Why the head's green workflow-files check does not vouch for the merge with the base now, or '' when it does
    (or when there is no green check, which readiness reports itself). The check must be a `pull_request` run on this
    head with the base commit it merged recorded; GUARD_PATHS must hold the same at that commit as on the base now.
    An API error propagates: any doubt posts nothing."""
    run = guard_run(check_runs)
    if run is None or run.get('conclusion') != 'success':
        return ''
    found = RUN_ID.search(run.get('details_url') or '')
    if not found:
        return 'its workflow run is unknown'
    workflow_run = api.get(f'actions/runs/{found.group(1)}')
    tested = next((p for p in workflow_run.get('pull_requests') or [] if p.get('number') == number), None)
    if workflow_run.get('event') != 'pull_request' or workflow_run.get('head_sha') != pr['head']['sha'] or not tested:
        return 'it did not test the merge of this head with the base'  # a dispatch run tests the head alone
    changed = sorted(path for path in GUARD_PATHS
                     if guard_content(api, path, tested['base']['sha']) != guard_content(api, path, pr['base']['ref']))
    return f'the base changed {", ".join(changed)} since the commit it tested' if changed else ''


def guard_content(api: 'GitHubApi', path: str, ref: str):
    """What a guard path holds at a ref: the blob sha of a file, or the (name, sha) of each entry of a directory
    (a changed subtree changes its entry's sha), None when it is absent. Exact, with no cap on how much else the base
    changed (the compare API lists at most 300 files, and the guard test sorts late in that list)."""
    found = api.contents(path, ref)
    if isinstance(found, list):
        return sorted((entry['name'], entry['sha']) for entry in found)
    return found['sha'] if found else None


def sync_tap_label(api: GitHubApi, number: int, pr: dict, waits: bool, dry_run: bool) -> None:
    """Make the PR carry `needs-owner-tap` exactly while it waits for the owner's tap; no write when it already does."""
    has = any(label.get('name') == TAP_LABEL for label in pr.get('labels') or [])
    if dry_run or waits == has:
        return
    try:
        if waits:
            api.add_tap_label(number)
        else:
            api.remove_label(number, TAP_LABEL)
    except subprocess.SubprocessError as exc:  # a label is a convenience: never block the alert, the next run retries
        print(f'#{number}: could not update `{TAP_LABEL}`: {(getattr(exc, "stderr", "") or "").strip()[:160]}')


def get_pr(api: GitHubApi, number: int) -> dict:
    """The single-PR read, asked again while GitHub has not worked out `mergeable` (it does so lazily, so a PR pushed
    seconds ago answers null and would otherwise keep a stale label until some later event, #4939)."""
    pr = api.get(f'pulls/{number}')
    for _ in range(MERGEABLE_TRIES - 1):
        if pr.get('mergeable') is not None:
            break
        time.sleep(MERGEABLE_WAIT)
        pr = api.get(f'pulls/{number}')
    return pr


def check_pr(api: GitHubApi, number: int, mention: str, dry_run: bool, via_label: str | None = None) -> str:
    files = api.get_all(f'pulls/{number}/files?per_page=100')
    if not owner_tap_paths(files):
        sync_tap_label(api, number, api.get(f'pulls/{number}'), False, dry_run)  # it may carry the label from before
        return 'no owner-tap paths'
    pr = get_pr(api, number)  # the single-PR read is the one that carries `mergeable`
    head = pr['head']['sha']
    # The owner's approval is his tap too; read only when the label doesn't already say so (one call).
    reviews = [] if labelled_tap(pr) or not owner_review_tap else api.get_all(f'pulls/{number}/reviews?per_page=100')
    runs = api.get_all(f'commits/{head}/check-runs?filter=latest&per_page=100')
    statuses = api.get_all(f'commits/{head}/statuses?per_page=100')
    comments = api.get_all(f'issues/{number}/comments?per_page=100')
    stale = guard_staleness(api, number, pr, runs)
    unplaced = (no_runner.never_started(runs, lambda i: api.get_all(f'check-runs/{i}/annotations?per_page=100'))
                if no_runner else set())
    if pr.get('mergeable') is not None:  # GitHub still working it out: leave the label as it is until the next run
        sync_tap_label(api, number, pr,
                       qualifies(*readiness(pr, files, runs, statuses, comments, api.repo, stale, reviews, unplaced)),
                       dry_run)
    if stale and alerted(comments, head) and not stale_warned(comments, head):  # alerted, then the base moved on
        if dry_run:
            return 'stale warning due (dry run, nothing posted)'
        if via_label:
            api.readd_label(number, via_label)
            return f'stale warning due, `{via_label}` re-added for Actions to post it'
        if api.get(f'pulls/{number}')['head']['sha'] != head:
            return 'head moved during the check'
        if stale_warned(api.get_all(f'issues/{number}/comments?per_page=100'), head):
            return f'already warned on {head[:7]}'
        api.comment(number, stale_body(head, mention, stale))
        return 'stale warning posted'
    verdict = followup_verdict(pr, comments, api.repo)
    if verdict is not None and not stale:  # alerted before the audit, which has landed since (#2052). A stale head
        # already carries the hold warning; a clean follow-up under it would read as a go-ahead (#2714).
        if dry_run:
            return 'audit follow-up due (dry run, nothing posted)'
        if via_label:
            api.readd_label(number, via_label)
            return f'audit follow-up due, `{via_label}` re-added for Actions to post it'
        if api.get(f'pulls/{number}')['head']['sha'] != head:
            return 'head moved during the check'
        if followed_up(api.get_all(f'issues/{number}/comments?per_page=100'), head):
            return f'already followed up on {head[:7]}'
        api.comment(number, followup_body(head, mention, verdict))
        return 'audit follow-up posted'
    ready, why = readiness(pr, files, runs, statuses, comments, api.repo, stale, reviews, unplaced)
    if not ready:
        return why
    if api.get(f'pulls/{number}')['head']['sha'] != head:
        return 'head moved during the check'
    tap = owner_tap_paths(files)
    body = alert_body(pr, tap, mention, head_audit_verdict(comments, head) is not None)
    if dry_run:
        return why + ' (dry run, nothing posted)'
    if via_label:  # the owner's own comment would notify nobody: ask the labeled Actions run to post it
        api.readd_label(number, via_label)
        return why + f', `{via_label}` re-added for Actions to post the alert'
    if alerted(api.get_all(f'issues/{number}/comments?per_page=100'), head):  # another run posted meanwhile
        return f'already alerted on {head[:7]}'
    api.comment(number, body)
    return why + ', alert posted'


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--repo', default=os.environ.get('GH_REPO', ''))
    ap.add_argument('--base', help='the base branch (default: the trunk)')
    ap.add_argument('--mention', help='login to @mention (default: the repository owner)')
    ap.add_argument('--pr', type=int, help='check only this PR')
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--via-label', metavar='LABEL', help='for a ready PR, re-add this label instead of commenting')
    ap.add_argument('--clear-label', metavar='LABEL', help='with --pr: remove this label after the check')
    args = ap.parse_args(argv)
    args.mention = args.mention or OWNER_LOGIN
    if not args.repo or not re.fullmatch(r'[A-Za-z0-9_.-]+', args.mention):
        ap.error('need --repo (or GH_REPO) and a plain --mention login')
    if args.clear_label and not args.pr:
        ap.error('--clear-label needs --pr')
    if args.base is None and not args.pr:  # #1492: the trunk (scripts/trunk.py). A single PR needs no trunk (#2270).
        from trunk import trunk_branch
        args.base = trunk_branch()
    api = GitHubApi(args.repo)
    if args.pr:
        numbers = [args.pr]
    else:
        numbers = [p['number'] for p in api.get_all(f'pulls?state=open&base={args.base}&per_page=100')]
    failures = 0
    for number in numbers:
        try:
            print(f'#{number}: {check_pr(api, number, args.mention, args.dry_run, args.via_label)}')
        except (subprocess.SubprocessError, ValueError, KeyError) as exc:  # this PR waits for the next run
            failures += 1
            detail = (getattr(exc, 'stderr', '') or str(exc)).strip().splitlines()
            print(f'#{number}: skipped, {type(exc).__name__}: {detail[0][:160] if detail else ""}')
    if args.clear_label and not args.dry_run:
        try:  # so the next re-add sends a fresh labeled event
            api.remove_label(args.pr, args.clear_label)
        except subprocess.SubprocessError as exc:
            print(f'#{args.pr}: could not remove `{args.clear_label}`: {(getattr(exc, "stderr", "") or "").strip()[:160]}')
    if not args.pr and not args.dry_run:  # a full sweep also clears the label from PRs that closed or merged
        try:
            for number in api.closed_with_tap_label():
                api.remove_label(number, TAP_LABEL)
                print(f'#{number}: closed, `{TAP_LABEL}` removed')
        except (subprocess.SubprocessError, ValueError, KeyError) as exc:
            print(f'could not clear `{TAP_LABEL}` from closed PRs: {(getattr(exc, "stderr", "") or str(exc)).strip()[:160]}')
    print(f'{len(numbers)} open PRs{f" into {args.base}" if args.base else ""} checked, {failures} skipped on errors')
    return 0


if __name__ == '__main__':
    sys.exit(main())
