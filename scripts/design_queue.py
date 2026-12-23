#!/usr/bin/env python3
"""Design queue (#3866): which `needs-design` issues the design pass takes next, as one batch. Stdlib, Python 3.9+.

An issue that changes what a listener sees or hears carries `needs-design` until an Opus pass posts its **Design**
comment (owner, 2026-11-09). On 2026-11-12 the backlog comb found 56 such issues and not one Design comment: the
routine #3866 asked for had never been built past its label. The Claude Mac worker (ops/claude/sm_claude_worker.py)
now runs a design pass when it has no PR or Mac issue to work on, and this script picks what that pass designs.

  scripts/design_queue.py           print the next batch and what is waiting; change nothing
  scripts/design_queue.py --json    the same for scripts
  scripts/design_queue.py --cloud   the batch a cloud Opus thread takes: only issues labelled over CLOUD_AFTER ago

Who designs (2026-11-29): the Mac worker takes a batch only when it has no PR or `where:mac` issue to work on, and on
2026-11-28 eight `where:mac` issues kept it from ever reaching 21 `needs-design` issues. So the hourly dispatch also
runs `--cloud` and starts one cloud Opus thread on the batch it prints (.claude/skills/dispatch/SKILL.md, step 4,
with ops/claude/design-pass-brief.md). An issue becomes cloud work once its `needs-design` label is CLOUD_AFTER old
and the Mac has not taken it; the cloud thread claims each member with `in-progress`, which the Mac worker skips.

The order:
  1. The batches in ops/claude/design-queue.json, in file order, each cut to the members still waiting. That list is
     the order the director set on #4187 on 2026-11-12; edit the file to change it.
  2. Then everything else waiting: `priority` first, then oldest. The first such issue anchors a batch, joined by
     the waiting issues that share a parent with it (`Part of #N`) or that it names, so one flow is designed once.

An issue is waiting when it is open, carries `needs-design`, has no current trusted **Design** comment, is not held
(`blocked`, `deferred`, `in-progress`, `needs-owner`, `parked`, `tracker`, or the Later milestone), and is not on the file's `hold`
list (issues a person is designing by hand). An issue with a trusted Design comment that still carries
`needs-design` is listed as `designed_unlabelled`: the swap was missed, and `scripts/sm_sweep.py` reports it.

A Design comment is current only when it is no older than the issue's newest `needs-design` label (`labeledAt`, from
the issue's events). On 2026-11-24 #4343 got `needs-design` back for a half its 2026-11-15 Design never covered, and
the old comment kept it in `designed_unlabelled`, so no pass ever took it. An issue with no `labeledAt` (an older
caller) counts every Design comment, as before.

The design pass's own stop note (`Thread "Claude Mac worker N" stopping: design pass, K of M designed`) is how a
batch is paced. The note sits on the anchor and names every member (`Batch: #1, #2.`), so it paces each of them: none
within FAULT_COOLDOWN of the last run it was in, and an issue whose last NO_PROGRESS_LIMIT runs in a week all
designed nothing is passed over (`stuck`), and so is one in MAX_FAULTS fault notes (`stopping: design pass not
run`, the model never ran) in a day. A batch that keeps failing therefore stops after the same few runs as one
issue would, instead of re-anchoring on each member in turn. `scripts/design_queue.py` prints the stuck ones.

Reads the open `needs-design` issues, their comments and their label events through `gh api` (REST, so it also
runs in a cloud session, where GraphQL is refused); writes nothing.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import comment_trust  # noqa: E402  (#1822: only the owner's, collaborators' and the bot's comments count)

REPO = 'Spoken-Margins/spoken-margins-native'
LABEL = 'needs-design'
QUEUE_FILE = HERE.parent / 'ops' / 'claude' / 'design-queue.json'
HELD_LABELS = {'blocked', 'deferred', 'in-progress', 'needs-owner', 'parked', 'tracker'}
PARKED_MILESTONE = 'Later'
MAX_BATCH = 8                                   # the largest batch on #4187; a bigger one will not fit one run
FAULT_COOLDOWN = dt.timedelta(minutes=30)       # as the worker's own FAULT_COOLDOWN
NO_PROGRESS_WINDOW = dt.timedelta(days=7)
NO_PROGRESS_LIMIT = 2                           # runs in a row that designed nothing before an anchor is passed over
CLOUD_AFTER = dt.timedelta(hours=4)             # a label this old that the Mac has not taken becomes cloud work (2026-11-29)

# A Design comment's first line is its heading: "**Design**", "## Design", "**Design (batch 1, 2 of 8)**".
# "Design pass: …", "Designed …" and "Design question" are not Design comments.
DESIGN_HEAD = re.compile(r'^\s*(?:#{1,6}\s*)?(?:\*\*|__)?\s*Design\s*(?:\*\*|__)?\s*(?:$|[(:—–-]|\*\*|__)')
# A Design update replaces some values of the Design above it and leaves the rest standing: "**Design update
# (2026-12-04): …**". It is not a Design on its own, so it never answers `needs-design` (#5780's audit missed one).
# A design pass answering an audit has headed the same kind of amendment "**Design ruling**" (#5603, #5873), so both
# headings are read (#6575); the audit sees either.
DESIGN_UPDATE_HEAD = re.compile(
    r'^\s*(?:#{1,6}\s*)?(?:\*\*|__)?\s*Design\s+(?:update|ruling)\s*(?:\*\*|__)?\s*(?:$|[(:—–-]|\*\*|__)', re.I)
# The Mac worker's note or a cloud design thread's (2026-11-29), so both pace a batch the same way.
STOP_NOTE = re.compile(r'Thread "[^"\n]+" stopping: design pass, (\d+) of (\d+) designed')
FAULT_NOTE = re.compile(r'Thread "Claude Mac worker \d+" stopping: design pass not run\b')   # never reached the model
FAULT_WINDOW = dt.timedelta(hours=24)
MAX_FAULTS = 3                                  # as the worker's MAX_FAULTS: past this the anchor waits for a person
PART_OF = re.compile(r'\b(?:part of|parent:?|sub-issue of)\s+#(\d+)', re.I)
MENTION = re.compile(r'(?<![\w/])#(\d+)\b')
# The worker's stop and fault notes name the whole batch ("Batch: #1, #2."), so every member is paced by every run
# it was in, wherever the note was posted. Without it a failing batch re-anchors on its next member at once.
BATCH_LINE = re.compile(r'\bBatch: (#\d+(?:, #\d+)*)\.')


def when(text: str) -> dt.datetime:
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00'))


def labels_of(issue: dict) -> set:
    return {(label.get('name') if isinstance(label, dict) else label) for label in issue.get('labels') or []}


def milestone_of(issue: dict):
    milestone = issue.get('milestone')
    return milestone.get('title') if isinstance(milestone, dict) else milestone


def first_line(text: str) -> str:
    return next((line for line in (text or '').splitlines() if line.strip()), '')


def is_design_comment(comment: dict) -> bool:
    """A trusted comment whose heading is **Design**."""
    return comment_trust.trusted(comment) and bool(DESIGN_HEAD.match(first_line(comment.get('body') or '')))


def is_design_update(comment: dict) -> bool:
    """A trusted comment whose heading is **Design update** or **Design ruling**: an amendment to the Design."""
    return comment_trust.trusted(comment) and bool(DESIGN_UPDATE_HEAD.match(first_line(comment.get('body') or '')))


# #5676: a PR that builds a designed issue in the app's code is audited against that Design (ops/codex/sm_codex_audit.py)
# and held for a clean audit of its head (scripts/lane_merge_rules.py merge_blockers, via scripts/merge_policy.py). Both
# sides ask designed_screen_issues, so no PR is audited for its Design without being held, nor held without an audit.
# #3658 shipped the spoken note without whole-note play, rename or export: a screen PR was never audited or held.
DESIGN_LINK_CAP = 3        # issues read per PR, in the order its body names them (the audit's own cap on linked issues)
APP_PREFIX = 'App/'
APP_TEST_TARGET = re.compile(r'^App/[^/]*Tests/')   # SpokenMarginsAppTests, SpokenMarginsAppUITests: tests, not screens


def screen_paths(paths) -> list:
    """The PR's paths in the app's own code (under App/, outside its test targets)."""
    return [p for p in paths if p.startswith(APP_PREFIX) and not APP_TEST_TARGET.match(p)]


def design_linked_issues(body, own_number: int, repo: str = REPO) -> list:
    """The issues a PR builds: `Closes #N` (or another closing keyword) and `Part of #N` in its body, outside code and
    quotes (real_use_proof.named_issues, as merge policy rule 7 reads them), the first DESIGN_LINK_CAP."""
    import real_use_proof
    return real_use_proof.named_issues(body or '', own_number, repo)[:DESIGN_LINK_CAP]


def designed_screen_issues(paths, body, own_number: int, comments_of, repo: str = REPO) -> list:
    """The issues whose trusted **Design** a PR builds in app code, or [] when it changes no app code or builds no
    designed issue. comments_of(n) reads issue n's comments; it is called only when the PR changes app code. A read
    that raises propagates, so the merge policy holds the PR rather than waving it through."""
    if not screen_paths(paths):
        return []
    return [n for n in design_linked_issues(body, own_number, repo)
            if any(is_design_comment(c) for c in comments_of(n) or [])]


def comment_time(comment: dict) -> str:
    return comment.get('createdAt') or comment.get('created_at') or ''


def labelled_since(issue: dict) -> str:
    """When the issue's newest `needs-design` label went on: `labeledAt` when known, else its filing date."""
    return issue.get('labeledAt') or issue.get('createdAt') or issue.get('created_at') or ''


def has_current_design(issue: dict) -> bool:
    """A trusted Design comment no older than the newest `needs-design` label (#4343). With no `labeledAt` known,
    any Design comment counts."""
    since = issue.get('labeledAt')
    return any(is_design_comment(c) and (not since or when(comment_time(c)) >= when(since))
               for c in issue.get('comments') or [])


def stop_notes(comments: list) -> list:
    """[(time, designed, of)] for the design pass's own stop notes, oldest first. Only trusted ones count."""
    out = []
    for comment in comment_trust.trusted_only(comments):
        match = STOP_NOTE.search(comment.get('body') or '')
        if match:
            out.append((when(comment.get('createdAt') or comment.get('created_at')), int(match[1]), int(match[2])))
    return sorted(out)


def fault_notes(comments: list) -> list:
    """Times of the design pass's fault notes (a run that never reached the model), oldest first. Trusted only."""
    return sorted(when(c.get('createdAt') or c.get('created_at')) for c in comment_trust.trusted_only(comments)
                  if FAULT_NOTE.search(c.get('body') or ''))


def pacing(comments: list, now: dt.datetime):
    """None when the issue may anchor a run now, else 'cooling' or 'stuck'. A fault (no model ran) cools the anchor
    for FAULT_COOLDOWN and never counts as a run that designed nothing; MAX_FAULTS in a day make it stuck."""
    notes = stop_notes(comments)
    faults = fault_notes(comments)
    last = max([n[0] for n in notes[-1:]] + faults[-1:], default=None)
    if last and now - last < FAULT_COOLDOWN:
        return 'cooling'
    if len([t for t in faults if now - t < FAULT_WINDOW]) >= MAX_FAULTS:
        return 'stuck'
    recent = [n for n in notes if now - n[0] < NO_PROGRESS_WINDOW][-NO_PROGRESS_LIMIT:]
    if len(recent) == NO_PROGRESS_LIMIT and all(designed == 0 for _, designed, _ in recent):
        return 'stuck'
    return None


def load_queue(path: Path = QUEUE_FILE) -> dict:
    data = json.loads(path.read_text())
    return {'hold': {int(n): why for n, why in (data.get('hold') or {}).items()},
            'batches': [{'name': b['name'], 'issues': [int(n) for n in b['issues']]} for b in data.get('batches') or []]}


def batch_members(body: str) -> set:
    match = BATCH_LINE.search(body or '')
    return {int(n) for n in re.findall(r'\d+', match[1])} if match else set()


def run_notes(issues: list) -> dict:
    """{issue number: the trusted design-pass notes on other issues whose Batch line names it}."""
    out: dict = {}
    for issue in issues:
        for comment in comment_trust.trusted_only(issue.get('comments') or []):
            body = comment.get('body') or ''
            if STOP_NOTE.search(body) or FAULT_NOTE.search(body):
                for n in batch_members(body) - {issue['number']}:
                    out.setdefault(n, []).append(comment)
    return out


def classify(issues: list, queue: dict, now: dt.datetime) -> dict:
    """Sort the open `needs-design` issues into waiting, designed-but-still-labelled, held, cooling and stuck."""
    out = {'waiting': [], 'designed_unlabelled': [], 'held': [], 'cooling': [], 'stuck': []}
    elsewhere = run_notes(issues)
    for issue in issues:
        names = labels_of(issue)
        if LABEL not in names or (issue.get('state') or 'OPEN').upper() != 'OPEN':
            continue
        comments = issue.get('comments') or []
        if has_current_design(issue):
            out['designed_unlabelled'].append(issue)
        elif names & HELD_LABELS or milestone_of(issue) == PARKED_MILESTONE or issue['number'] in queue['hold']:
            out['held'].append(issue)
        else:
            state = pacing(comments + elsewhere.get(issue['number'], []), now)
            out[state or 'waiting'].append(issue)
    return out


def rank(issue: dict) -> tuple:
    return ('priority' not in labels_of(issue), issue.get('createdAt') or '', issue['number'])


def parents(issue: dict) -> set:
    return {int(n) for n in PART_OF.findall(issue.get('body') or '')}


def mentions(issue: dict) -> set:
    return {int(n) for n in MENTION.findall(issue.get('body') or '')}


def next_batch(issues: list, queue: dict, now: dt.datetime):
    """{'name', 'issues': [numbers], 'source': 'queue' | 'flow'} for the next run, or None when nothing waits.

    Only a waiting issue anchors a batch; a stuck one may still ride in a batch another issue anchors."""
    sorted_out = classify(issues, queue, now)
    waiting = {i['number']: i for i in sorted_out['waiting']}
    riders = {**waiting, **{i['number']: i for i in sorted_out['stuck']}}
    for batch in queue['batches']:
        anchor = next((n for n in batch['issues'] if n in waiting), None)
        if anchor is None:
            continue
        # The anchor goes first: the worker re-checks numbers[0], and a stuck rider there would skip the run forever.
        members = [anchor] + [n for n in batch['issues'] if n in riders and n != anchor][:MAX_BATCH - 1]
        return {'name': batch['name'], 'issues': members, 'source': 'queue'}
    queued = {n for batch in queue['batches'] for n in batch['issues']}
    rest = sorted((i for n, i in waiting.items() if n not in queued), key=rank)
    if not rest:
        return None
    anchor = rest[0]
    family = parents(anchor)
    named = mentions(anchor)
    joined = [i for i in sorted((i for n, i in riders.items() if n not in queued and n != anchor['number']), key=rank)
              if (family and parents(i) & family) or i['number'] in named or anchor['number'] in mentions(i)]
    members = [anchor['number']] + [i['number'] for i in joined][:MAX_BATCH - 1]
    return {'name': f"#{anchor['number']} {anchor.get('title') or ''}".strip(), 'issues': members, 'source': 'flow'}


def cloud_batch(issues: list, queue: dict, now: dt.datetime, after: dt.timedelta = CLOUD_AFTER):
    """The batch a cloud thread takes (2026-11-29): next_batch over only the issues whose `needs-design` label is at
    least `after` old, so the Mac worker keeps the first hours. None when nothing has waited that long, or while a
    cloud design thread holds a claim."""
    # One cloud design thread at a time: it claims its batch with `in-progress` (the Mac worker changes no label),
    # so an open needs-design issue carrying it means a thread is still at work.
    if any(LABEL in labels_of(i) and 'in-progress' in labels_of(i) for i in issues):
        return None
    old = [i for i in issues if labelled_since(i) and now - when(labelled_since(i)) >= after]
    return next_batch(old, queue, now)


def gh_api(path: str) -> list:
    """Every row of a paged REST list: `gh api --paginate --jq '.[]'` prints one JSON object a line, whatever the
    page count (as the worker's Ops.gh_lines)."""
    out = subprocess.run(['gh', 'api', '--paginate', path, '--jq', '.[]'], capture_output=True, text=True, timeout=300)
    if out.returncode != 0:
        raise RuntimeError(f'gh api {path} failed: {(out.stderr or out.stdout).strip()[:300]}')
    return [json.loads(line) for line in (out.stdout or '').splitlines() if line.strip()]


def label_time(events: list) -> str:
    """The newest time `needs-design` was added, from an issue's REST events ('' when never)."""
    return max((e.get('created_at') or '' for e in events
                if e.get('event') == 'labeled' and (e.get('label') or {}).get('name') == LABEL), default='')


def stamp_label_times(issues: list, repo: str = REPO, events_of=None) -> list:
    """Set `labeledAt` on each issue from its events, so a Design comment older than the label stops counting."""
    events_of = events_of or (lambda n: gh_api(f'repos/{repo}/issues/{n}/events?per_page=100'))
    for issue in issues:
        issue['labeledAt'] = label_time(events_of(issue['number'])) or None
    return issues


def fetch(repo: str = REPO) -> list:
    """Open `needs-design` issues with labels, milestone, body, comments and `labeledAt`, through REST."""
    rows = gh_api(f'repos/{repo}/issues?state=open&labels={LABEL}&per_page=100')
    issues = [{'number': r['number'], 'title': r.get('title') or '', 'body': r.get('body') or '',
               'labels': r.get('labels') or [], 'createdAt': r.get('created_at') or '', 'state': r.get('state') or '',
               'milestone': r.get('milestone'),
               'comments': gh_api(f"repos/{repo}/issues/{r['number']}/comments?per_page=100")}
              for r in rows if not r.get('pull_request')]
    return stamp_label_times(issues, repo)


def report(issues: list, queue: dict, now: dt.datetime, cloud: bool = False) -> dict:
    sorted_out = classify(issues, queue, now)
    batch = cloud_batch(issues, queue, now) if cloud else next_batch(issues, queue, now)
    return {'batch': batch, 'counts': {k: len(v) for k, v in sorted_out.items()},
            'designed_unlabelled': [i['number'] for i in sorted_out['designed_unlabelled']],
            'stuck': [i['number'] for i in sorted_out['stuck']]}


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--cloud', action='store_true',
                        help=f'the batch for a cloud thread: labels at least {CLOUD_AFTER} old only')
    parser.add_argument('--repo', default=REPO)
    args = parser.parse_args(argv)
    try:
        issues = fetch(args.repo)
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'design_queue: GitHub unreadable: {error}', file=sys.stderr)
        return 2
    out = report(issues, load_queue(), dt.datetime.now(dt.timezone.utc), cloud=args.cloud)
    if args.json:
        print(json.dumps(out, indent=2))
        return 0
    counts = out['counts']
    print(f"needs-design: {counts['waiting']} waiting, {counts['held']} held, {counts['cooling']} cooling, "
          f"{counts['stuck']} stuck, {counts['designed_unlabelled']} designed but still labelled")
    batch = out['batch']
    which = 'Cloud batch' if args.cloud else 'Next batch'
    print(f"{which} ({batch['source']}): {batch['name']}: " + ', '.join(f'#{n}' for n in batch['issues'])
          if batch else f'{which}: none')
    if out['designed_unlabelled']:
        print('Designed, label not swapped: ' + ', '.join(f'#{n}' for n in out['designed_unlabelled']))
    if out['stuck']:
        print('Stuck (two runs designed nothing): ' + ', '.join(f'#{n}' for n in out['stuck']))
    return 0


if __name__ == '__main__':
    sys.exit(main())
