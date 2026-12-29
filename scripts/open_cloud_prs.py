#!/usr/bin/env python3
"""Open the pull request for a branch a cloud session pushed, as the project's GitHub App (#4915, route 1).

Why: a cloud session reaches GitHub only through the cloud's proxy, which puts the owner's credential on every request
(probe of 2026-11-23, #4915). A PR the session opens is therefore authored by the owner, and GitHub never lets a PR's
author approve it, so the owner could not approve cloud PRs that touch the files he holds (.github/CODEOWNERS). So a
cloud session only pushes, and .github/workflows/open-cloud-prs.yml, which runs from `main` only, opens the PR as
`spoken-margins-agent[bot]`.

How a session asks: the newest commits of its branch include a *request commit*: an empty commit (it changes no file;
`git commit --allow-empty` with nothing staged) whose message is

    PR: <the PR title>

    <the PR body, markdown, with `Closes #N` or `Part of #N`>

    PR-Labels: automerge          (optional; only the labels in ALLOWED_LABELS are applied)
    Signed-off-by: ...

A branch is picked only when all of these hold (`pick`): its name starts with `claude/`; its newest commit is at most
MAX_AGE_DAYS old; no open PR has it as its head; and one of its newest HISTORY commits *ahead of `main`* is a request
commit that is newer than every earlier (merged or closed) PR's head on that branch. Only commits ahead of `main`
count: merged PRs leave their request commits on `main`, so every branch cut from it carries old ones in its history.

Earlier PRs (#5745): a cloud session may push only the branch it was given, so its follow-up after a merge (or the
second PR of a two-PR split) comes on the same branch. Such a branch is picked again once a new request commit sits
above the last earlier PR's head: in the branch's newest commits, the request comes before any earlier PR's head
commit (`newer_than_earlier_prs`). A squash-merged PR's commits stay ahead of `main` on a branch that wasn't restarted,
so its old request commit is below its head and never counts again. A branch restarted from `main` holds no earlier
head, and anything ahead of `main` on it is new. A rebase or an amend rewrites the old head and request commit, so a
request whose title an earlier PR on the branch already has never counts either (`branch_request`): a follow-up needs
a title of its own. A closed or merged PR is never reopened: a new PR is opened.

Another branch's request (#7142): a branch cut from another branch before that one merged carries its request commit,
and #7141 opened with #7111's title and text that way. So a request commit that is part of another branch's pull request
is passed over (`Borrowed`): an open one, a closed one, or one that merged without that commit reaching `main` (squash or
rebase). The
branch is picked once it has a request commit of its own. Nothing from the branch is checked out or run: its commits
are read as API data (GraphQL `compare` from `main`), and the title and body go to GitHub as JSON strings.

Two modes, two tokens (see the workflow):
  * `find` reads with the workflow's own read-only token and prints the picked branch names as JSON. One GraphQL page
    per 100 `claude/` branches, then the first lines of the commits ahead of `main` for the recent ones with no PR, then
    full messages for the few whose first lines include a request.
  * `open --only <json>` runs with the App token. It re-reads those branches the same way (never trusting the find
    job's output for anything but which names to look at), opens the PR and adds the allowed labels.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass

PREFIX = 'claude/'
BASE = 'main'
MAX_AGE_DAYS = 7
HISTORY = 20
# A dispatched run leaves a branch pushed this recently to that branch's own dispatch (#6691); the scheduled sweep and
# the dispatched runs after this long pick it up if its own dispatch failed.
OWN_DISPATCH_GRACE = dt.timedelta(minutes=10)
ALLOWED_LABELS = frozenset({'automerge'})
# Branch names GitHub allows that are also safe to echo into a summary; a workflow_dispatch input is held to this too.
BRANCH_RE = re.compile(r'^claude/[A-Za-z0-9._/-]{1,200}$')
SUBJECT_RE = re.compile(r'^PR:[ \t]*(?P<title>\S.*?)\s*$')
HEADLINE_RE = re.compile(r'^PR:[ \t]*\S')
TRAILER_RE = re.compile(r'^(?P<key>[A-Za-z][A-Za-z0-9-]*):[ \t]*(?P<value>.*?)\s*$')
TRAILER_KEYS = {'signed-off-by', 'co-authored-by', 'pr-labels'}
TITLE_MAX = 200
BODY_MAX = 60_000  # GitHub's limit is 65,536 characters; leave room for the footer


@dataclass(frozen=True)
class Request:
    title: str
    body: str
    labels: tuple[str, ...]


def parse_request(message: str | None) -> Request | None:
    """The PR a request commit asks for, or None when the message is not one (or asks for an empty title or body)."""
    lines = (message or '').replace('\r\n', '\n').split('\n')
    match = SUBJECT_RE.match(lines[0]) if lines else None
    if not match:
        return None
    title = match.group('title')[:TITLE_MAX]
    rest = lines[1:]
    # Trailers: known-key lines peeled off the bottom of the message. Peeling line by line, not by paragraph, also
    # removes a `Signed-off-by` that `git commit -s` glued onto a body paragraph ending in a `Key: value` line.
    labels: list[str] = []
    end = len(rest)
    while end:
        line = rest[end - 1]
        m = TRAILER_RE.match(line)
        if not line.strip():
            end -= 1
        elif m and m.group('key').lower() in TRAILER_KEYS:
            if m.group('key').lower() == 'pr-labels':
                for label in re.split(r'[,\s]+', m.group('value')):
                    if label in ALLOWED_LABELS and label not in labels:
                        labels.append(label)
            end -= 1
        else:
            break
    body = '\n'.join(rest[:end]).strip('\n')
    if not body.strip():
        return None
    return Request(title=title, body=body[:BODY_MAX], labels=tuple(labels))


def parse_time(text: str) -> dt.datetime:
    return dt.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=dt.timezone.utc)


def earlier_heads(ref: dict) -> set[str] | None:
    """Head commits of the merged or closed PRs that had this branch as their head, or None when the branch must not
    be picked: it has an open PR, or its PR list can't be read whole (missing, or more PRs than the page holds)."""
    prs = ref.get('associatedPullRequests') or {}
    total = prs.get('totalCount')
    if total is None:
        return None
    if total == 0:
        return set()
    nodes = prs.get('nodes')
    if not isinstance(nodes, list) or len(nodes) < total:
        return None
    heads = set()
    for node in nodes:
        head = (node or {}).get('headRefOid')
        if (node or {}).get('state') not in ('MERGED', 'CLOSED') or not head:
            return None  # open, or unreadable: never a second PR for a branch with an open one
        heads.add(head)
    return heads


def recent_candidates(refs: list[dict], now: dt.datetime, max_age_days: int = MAX_AGE_DAYS) -> list[str]:
    """Full branch names (`claude/...`) that are recent, have no open PR, and whose tip is not an earlier PR's head
    (nothing new since a merged or closed PR). `refs` are GraphQL ref nodes from refs(refPrefix:
    "refs/heads/claude/"), whose `name` lacks the prefix."""
    names = []
    for ref in refs:
        name = PREFIX + (ref.get('name') or '')
        target = ref.get('target') or {}
        when = target.get('committedDate')
        if not BRANCH_RE.match(name) or not when:
            continue
        heads = earlier_heads(ref)
        if heads is None or (heads and target.get('oid') in heads):
            continue
        if now - parse_time(when) > dt.timedelta(days=max_age_days):
            continue
        names.append(name)
    return sorted(names)


def earlier_titles(ref: dict) -> set[str]:
    """Titles of the PRs that had this branch as their head, as `parse_request` would cut them."""
    nodes = (ref.get('associatedPullRequests') or {}).get('nodes') or []
    return {(node.get('title') or '')[:TITLE_MAX] for node in nodes if node and node.get('title')}


def newer_than_earlier_prs(history: list[dict], heads: set[str]) -> list[dict]:
    """A branch's newest commits ahead of `main` (newest first), cut at the first earlier PR's head: only these can
    ask for a new PR. Everything from that head down was already in that PR."""
    for i, commit in enumerate(history):
        if commit.get('oid') in heads:
            return history[:i]
    return history


def is_empty(commit: dict) -> bool:
    """A request commit changes no file (`git commit --allow-empty`), so an ordinary commit that happens to start with
    `PR:` (say "PR: tidy review notes" plus a paragraph) never opens a PR nobody asked for. Missing counts as not empty."""
    return commit.get('additions') == 0 and commit.get('deletions') == 0 and not commit.get('changedFilesIfAvailable')


def branch_request(ref: dict, history: list[dict], borrowed=None) -> tuple[str, Request] | None:
    """(oid, request) a branch asks for now: its newest request commit above every earlier PR's head that is not
    another branch's (`borrowed(branch, oid, request)`), unless an earlier PR on the branch already has that title
    (the same request rewritten by a rebase or an amend)."""
    name = PREFIX + (ref.get('name') or '')
    found = find_request(newer_than_earlier_prs(history, earlier_heads(ref) or set()),
                         lambda oid, request: bool(borrowed and borrowed(name, oid, request)))
    if found and found[1].title in earlier_titles(ref):
        return None
    return found


def find_request(history: list[dict], skip=lambda oid, request: False) -> tuple[str, Request] | None:
    """(oid, request) for the newest request commit among a branch's newest commits ahead of `main` (newest first),
    passing over those `skip` refuses."""
    for commit in history:
        if not is_empty(commit):
            continue
        request = parse_request(commit.get('message'))
        if request and not skip(commit.get('oid') or '', request):
            return commit.get('oid') or '', request
    return None


def pick(refs: list[dict], histories: dict[str, list[dict]], now: dt.datetime,
         max_age_days: int = MAX_AGE_DAYS, borrowed=None) -> list[str]:
    """Branch names that should get a PR, from the ref list and each branch's newest commits ahead of `main`."""
    by_name = {PREFIX + (ref.get('name') or ''): ref for ref in refs}
    return [name for name in recent_candidates(refs, now, max_age_days)
            if branch_request(by_name[name], histories.get(name) or [], borrowed)]


def pr_body(request: Request, branch: str, oid: str) -> str:
    return (f'{request.body}\n\n---\n_Opened by `open-cloud-prs` for branch `{branch}` from request commit '
            f'{oid[:9]} (#4915): the session pushed, and the project\'s App opened the PR so the owner can review it._')


# ---------------------------------------------------------------------------------------------------- GitHub I/O

# The PRs that had a branch as their head (`Ref.associatedPullRequests` lists head-ref PRs): their state and head
# commit and title. A branch with more than PR_PAGE of them is never picked (earlier_heads).
PR_PAGE = 30
PR_FIELDS = (f'associatedPullRequests(first: {PR_PAGE}, states: [OPEN, CLOSED, MERGED]) '
             '{ totalCount nodes { number state headRefOid title } }')

REFS_QUERY = '''query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    refs(refPrefix: "refs/heads/claude/", first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { name PR_FIELDS
              target { ... on Commit { oid committedDate } } }
    }
  }
}'''.replace('PR_FIELDS', PR_FIELDS)


def branches_query(names: list[str], full: bool = True) -> str:
    """For each branch: the ref (PR count, commit date) and its newest HISTORY commits ahead of `main`."""
    fields = ('oid message' if full else 'oid messageHeadline') + ' additions deletions changedFilesIfAvailable'
    refs, compares = [], []
    for i, name in enumerate(names):
        qualified = json.dumps('refs/heads/' + name)
        refs.append(f'r{i}: ref(qualifiedName: {qualified}) {{ name '
                    f'{PR_FIELDS} '
                    'target { ... on Commit { oid committedDate } } }')
        compares.append(f'c{i}: compare(headRef: {qualified}) {{ aheadBy commits(last: {HISTORY}) {{ nodes {{ {fields} }} }} }}')
    return ('query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) { '
            + ' '.join(refs) + f' base: ref(qualifiedName: "refs/heads/{BASE}") {{ ' + ' '.join(compares) + ' } } }')


class GitHub:
    def __init__(self, repo: str, run=subprocess.run):
        self.owner, self.name = repo.split('/', 1)
        self.repo = repo
        self._run = run

    def _call(self, args: list[str], payload: dict | None = None):
        done = self._run(['gh', 'api', *args], input=json.dumps(payload) if payload is not None else None,
                         capture_output=True, text=True)
        try:
            answer = json.loads(done.stdout or 'null')
        except ValueError:
            answer = None
        return done, answer

    def _gh(self, args: list[str], payload: dict | None = None):
        done, answer = self._call(args, payload)
        if done.returncode != 0:
            # gh prints only "gh: Validation Failed (HTTP 422)" on stderr; GitHub's detail ("A pull request already
            # exists for ...") is in the JSON it prints on stdout. Keep both.
            detail = ' '.join(part.strip() for part in (done.stderr, done.stdout) if part and part.strip())
            raise RuntimeError(f"gh api {args[0]} failed: {detail[:600]}")
        return answer

    def graphql(self, query: str, allow_missing: bool = False, **variables):
        """GraphQL data. With allow_missing, NOT_FOUND errors (a branch deleted since it was listed) leave a null in the
        data instead of failing; gh exits non-zero for them but still prints the data."""
        payload = {'query': query, 'variables': {'owner': self.owner, 'name': self.name, **variables}}
        done, answer = self._call(['graphql', '--input', '-'], payload)
        errors = (answer or {}).get('errors') or []
        tolerated = allow_missing and errors and all(e.get('type') == 'NOT_FOUND' for e in errors)
        if not isinstance(answer, dict) or answer.get('data') is None or (errors and not tolerated) \
                or (done.returncode != 0 and not tolerated):
            detail = json.dumps(errors)[:300] if errors else (done.stderr or done.stdout or '').strip()[:300]
            raise RuntimeError(f'GraphQL failed: {detail}')
        return answer['data']

    def claude_refs(self) -> list[dict]:
        refs, after = [], None
        while True:
            page = self.graphql(REFS_QUERY, after=after)['repository']['refs']
            refs.extend(page['nodes'])
            if not page['pageInfo']['hasNextPage']:
                return refs
            after = page['pageInfo']['endCursor']

    def branches(self, names: list[str], full: bool = True) -> tuple[list[dict], dict[str, list[dict]]]:
        """Ref nodes (prefix stripped, as claude_refs gives them) and, newest first, each branch's newest commits ahead
        of `main`: full messages, or only first lines (`messageHeadline`), which is all `find` needs for most."""
        refs, ahead = [], {}
        size = 25 if full else 50
        for start in range(0, len(names), size):
            chunk = names[start:start + size]
            repo = self.graphql(branches_query(chunk, full), allow_missing=True)['repository']
            base = repo.get('base') or {}
            for i, name in enumerate(chunk):
                node, comparison = repo.get(f'r{i}'), base.get(f'c{i}')
                if not node or not comparison:
                    continue  # deleted since it was listed
                refs.append({**node, 'name': name[len(PREFIX):]})
                commits = ((comparison.get('commits') or {}).get('nodes') or []) if comparison.get('aheadBy') else []
                ahead[name] = list(reversed(commits))  # compare lists oldest first
        return refs, ahead

    def open_pr(self, branch: str, request: Request, oid: str) -> int:
        answer = self._gh([f'repos/{self.repo}/pulls', '-X', 'POST', '--input', '-'],
                          {'title': request.title, 'head': branch, 'base': BASE, 'body': pr_body(request, branch, oid)})
        return answer['number']

    def commit_prs(self, oid: str) -> list[dict]:
        """PRs GitHub links to a commit. For one not on `main` these are the open PRs whose branch holds it."""
        return self._gh([f'repos/{self.repo}/commits/{oid}/pulls?per_page=100']) or []

    def pr_commit_oids(self, number: int) -> set[str]:
        """The commits of one PR, merged or not (GitHub lists at most 250)."""
        oids: set[str] = set()
        for page in (1, 2, 3):
            answer = self._gh([f'repos/{self.repo}/pulls/{number}/commits?per_page=100&page={page}']) or []
            oids.update(commit['sha'] for commit in answer)
            if len(answer) < 100:
                break
        return oids

    def open_pr_numbers(self, branch: str) -> list[int]:
        """Numbers of the open PRs into `main` with this branch as their head, lowest first."""
        query = f'repos/{self.repo}/pulls?head={self.owner}:{branch}&base={BASE}&state=open&per_page=100'
        answer = self._gh([query])
        return sorted(pr['number'] for pr in answer or [] if isinstance(pr, dict) and pr.get('number'))

    def close_pr(self, number: int) -> None:
        self._gh([f'repos/{self.repo}/pulls/{number}', '-X', 'PATCH', '--input', '-'], {'state': 'closed'})

    def add_labels(self, number: int, labels: tuple[str, ...]) -> None:
        self._gh([f'repos/{self.repo}/issues/{number}/labels', '-X', 'POST', '--input', '-'], {'labels': list(labels)})


class Borrowed:
    """The number of another branch's PR that holds a request commit, or None when the request is this branch's own
    (#7142). Raises RuntimeError when GitHub can't say, so nothing is opened on a guess.

    GitHub links a commit off `main` to open PRs only, so a closed or squash- or rebase-merged PR is looked for by the
    title the request gave it, among the `claude/` branches' PRs, and confirmed by that PR's commit list."""

    def __init__(self, gh: 'GitHub', refs: list[dict] | None = None):
        self.gh, self._refs, self._cache = gh, refs, {}

    def __call__(self, branch: str, oid: str, request: Request) -> int | None:
        if (branch, oid) not in self._cache:
            self._cache[branch, oid] = self._holder(branch, oid, request)
        return self._cache[branch, oid]

    def _holder(self, branch: str, oid: str, request: Request) -> int | None:
        for pr in self.gh.commit_prs(oid):
            if (pr.get('head') or {}).get('ref') != branch:
                return pr['number']
        if self._refs is None:
            self._refs = self.gh.claude_refs()
        for ref in self._refs:
            if PREFIX + (ref.get('name') or '') == branch:
                continue
            for pr in (ref.get('associatedPullRequests') or {}).get('nodes') or []:
                if (pr and pr.get('state') in ('MERGED', 'CLOSED') and (pr.get('title') or '')[:TITLE_MAX] == request.title
                        and oid in self.gh.pr_commit_oids(pr['number'])):
                    return pr['number']
        return None


def has_request_headline(history: list[dict]) -> bool:
    """Cheap first pass: does any of these commits' first line look like `PR: <title>`?"""
    return any(HEADLINE_RE.match(c.get('messageHeadline') or '') and is_empty(c) for c in history)


def waited_past_own_dispatch(refs: list[dict], now: dt.datetime) -> set[str]:
    """Branch names whose tip is at least OWN_DISPATCH_GRACE old: their own session's dispatch would have run by now."""
    names = set()
    for ref in refs:
        when = (ref.get('target') or {}).get('committedDate')
        if when and now - parse_time(when) >= OWN_DISPATCH_GRACE:
            names.add(PREFIX + (ref.get('name') or ''))
    return names


def find(gh: GitHub, now: dt.datetime, extra: list[str] | None = None) -> list[str]:
    """Most recent `claude/` branches have no PR and never ask for one (188 of 338 on 2026-11-23), so first read only
    first lines, then full messages for the few branches whose first lines include a request.

    A scheduled run (no `extra`) sweeps every branch. A dispatched run takes its own branch, and another branch only
    once that branch's tip is OWN_DISPATCH_GRACE old (#6691): a fresh branch is left to its own session's dispatch, so a
    run for branch A never picks a branch B pushed at the same moment. It still rescues an older one, because the VPS
    backstop and the sweep's rule 15 count any run as one, so a dispatched run must not leave another session's failed
    dispatch behind."""
    refs = gh.claude_refs()
    candidates = set(recent_candidates(refs, now))
    if extra:
        candidates = (candidates & waited_past_own_dispatch(refs, now)) | set(extra)
    names = sorted(candidates)
    if not names:
        return []
    all_refs = refs
    refs, headlines = gh.branches(names, full=False)
    heads = {PREFIX + (ref.get('name') or ''): earlier_heads(ref) or set() for ref in refs}
    asking = [name for name in names
              if has_request_headline(newer_than_earlier_prs(headlines.get(name) or [], heads.get(name, set())))]
    if not asking:
        return []
    refs, ahead = gh.branches(asking)
    borrowed = Borrowed(gh, all_refs)

    def report(branch: str, oid: str, request: Request) -> int | None:
        number = borrowed(branch, oid, request)
        if number:  # stderr: stdout is the JSON the workflow reads
            print(f'{branch}: request commit {oid[:9]} is part of #{number}, not this branch\'s own', file=sys.stderr)
        return number

    picked = []
    for name in asking:
        try:
            picked += pick([ref for ref in refs if PREFIX + (ref.get('name') or '') == name], ahead, now,
                           borrowed=report)
        except RuntimeError as err:  # pass it on: the open job asks again and fails the run if GitHub still can't say
            print(f'{name}: could not check whose request this is ({err})', file=sys.stderr)
            picked.append(name)
    return picked


def keep_one_pr(gh: GitHub, branch: str, number: int) -> tuple[int, str]:
    """After opening #number, make sure the branch has one open PR (#6691). GitHub does not refuse a second PR for a
    head when two runs ask in the same second (#6688 and #6689, 2026-12-20), so every run that opened a PR looks again
    and closes every open PR on the branch but the lowest, the first one opened. The run that opened last sees both
    unless GitHub's list lags its create; the workflow's one concurrency group is the main guard, this is the backstop. Returns (the PR kept, a problem to log or '')."""
    try:
        numbers = gh.open_pr_numbers(branch)
    except RuntimeError as err:
        return number, f'could not check for a duplicate PR ({err})'
    if len(numbers) < 2:
        return number, ''
    kept = numbers[0]
    problems = []
    for extra in numbers[1:]:
        try:
            gh.close_pr(extra)
        except RuntimeError as err:
            problems.append(f'duplicate #{extra} NOT closed ({err}): close it by hand')
    return kept, '; '.join(problems)


def open_prs(gh: GitHub, names: list[str], now: dt.datetime, log=print) -> tuple[list[tuple[str, int]], int]:
    """Open each qualifying branch's PR. Returns (opened, failures); a failure is a PR or label call GitHub refused."""
    opened, failures = [], 0
    wanted = sorted({n for n in names if BRANCH_RE.match(n)})
    if not wanted:
        return opened, failures
    refs, ahead = gh.branches(wanted)
    by_name = {PREFIX + (ref.get('name') or ''): ref for ref in refs}
    borrowed = Borrowed(gh)
    for name in pick(refs, ahead, now):
        try:
            found = branch_request(by_name[name], ahead[name], borrowed)
        except RuntimeError as err:
            log(f'{name}: not opened: could not check whose request this is ({err})')
            failures += 1
            continue
        if not found:
            log(f"{name}: not opened: its request commit is part of another branch's PR; add one of its own")
            continue
        oid, request = found
        try:
            number = gh.open_pr(name, request, oid)
        except RuntimeError as err:
            if 'already exists' in str(err):  # a run that raced this one opened it
                log(f'{name}: already has a PR')
            else:
                log(f'{name}: not opened: {err}')
                failures += 1
            continue
        line = f'{name}: opened #{number} "{request.title}"'
        kept, problem = keep_one_pr(gh, name, number)
        if problem:
            line += f'; {problem}'
            failures += 1
        if kept != number:
            log(f'{line}; closed it as a duplicate of #{kept}, which a run racing this one opened')
            continue
        if request.labels:
            try:
                gh.add_labels(number, request.labels)
                line += f' with {", ".join(request.labels)}'
            except RuntimeError as err:  # the PR exists now, so no later run retries the label
                line += f'; labels {", ".join(request.labels)} NOT added ({err}): add them by hand'
                failures += 1
        log(line)
        opened.append((name, number))
    return opened, failures


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('mode', choices=['find', 'open'])
    parser.add_argument('--repo', default=os.environ.get('GITHUB_REPOSITORY', 'Spoken-Margins/spoken-margins-native'))
    parser.add_argument('--only', help='JSON list of branch names to look at (open: required)')
    parser.add_argument('--branch', default='', help='one branch to look at (workflow_dispatch input); empty = all')
    args = parser.parse_args(argv)
    now = dt.datetime.now(dt.timezone.utc)
    gh = GitHub(args.repo)
    if args.branch and not BRANCH_RE.match(args.branch):
        print(f'not a claude/ branch name: {args.branch!r}', file=sys.stderr)
        return 2
    if args.mode == 'find':
        names = find(gh, now, [args.branch] if args.branch else None)
        print(json.dumps(names))
        return 0
    names = json.loads(args.only or '[]')
    if not isinstance(names, list) or not all(isinstance(n, str) for n in names):
        print('--only must be a JSON list of strings', file=sys.stderr)
        return 2
    lines = []
    opened, failures = open_prs(gh, names, now, log=lambda line: (print(line), lines.append(line)))
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a', encoding='utf-8') as fh:
            fh.write('\n'.join(['## open-cloud-prs', *[f'- {line}' for line in lines or ['nothing to open']]]) + '\n')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
