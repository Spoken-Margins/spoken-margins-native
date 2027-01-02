#!/usr/bin/env python3
"""Wake sweep (#1598): what is idle or stuck right now, as a short action list. Stdlib, Python 3.9+.

The coordinator acts only when something wakes it, and stalled work used to wait for the owner to notice (56 stale
`in-progress` claims on 2026-10-14, the Mac idle beside eight Mac-only ready issues, a Test Desk check nobody
started, a finisher skipping PRs). Run this on every wake (an owner message, a Dial fire, the hourly dispatch),
act on what it prints, then reply:

  scripts/sm_sweep.py                  print the action list; change nothing
  scripts/sm_sweep.py --apply          also take the housekeeping steps below (stale claims, merged fixes, rules 16-18)
  scripts/sm_sweep.py --json           the same facts for scripts
  scripts/sm_sweep.py --status-json F  use a saved `scripts/sm_status.py --json` output (F or - for stdin)

It looks for twenty-three things:
  1. free Claude slots against the Dial (#589): its Threads box less the Claude threads active from their claim
     and stop notes (ops/dial/dial_gate.py's own reading), with the ready issues to start; Codex workers are
     counted against Codex's box and never against Claude's
  2. the Mac idle while Mac-only `ready` issues exist: no `where:mac` issue is in progress and not stale
  3. stale claims: an open `in-progress` issue with no comment, no commit on a `ws/<n>-` branch and no newly added
     label inside 6 hours, and whose claiming thread isn't active (owner's housekeeping call 2026-10-14). An open PR
     naming it keeps it on its own only when armed or labelled `owner-tap`/`needs-owner-tap`; any other open PR
     (a `needs-mac` one too) counts only by a commit, comment or Mac finisher step inside the 6 hours (#5699)
  4. armed PRs red on their head (from the PR snapshot, scripts/sm_status.py)
  5. open PRs with a `/lane T4` request unanswered for over an hour, or the Mac tick's `Test Desk: GO`, with no
     Test Desk seen working for an hour
  6. `needs-mac` PRs with no finisher comment or commit for an hour after the hand-off
  7. open issues triage hasn't finished with, however old: no `area:` label (or two), or no state label (2026-10-16:
     the daily triage looked only at issues filed since its last run, so 136 piled up unseen). Not the milestone: since
     2026-11-07 a milestone is only for a release on deck, so "no milestone" read 133 of 278 on every run (#3885)
  8. ready issues whose fix already merged (2026-10-22): a `Closes`, `Fixes` or `Resolves #N` PR is merged into the
     trunk, no open PR touches the issue and no claim is recent. Never one that still owes a check (#5657): an issue
     with a validation label (`agent-verify`, `validate-by-use`, `needs-human-validation`), or a listener-facing one
     that scripts/real_use_proof.py would not count as proved, since its proof sweep would reopen it within the hour.
     A closing keyword counts only in the PR's own words, as GitHub reads it: not inside code, a quote or a comment
     (#5461 quoted "`Closes #5312`" in prose and said `Part of #5312`)
  Drift between GitHub and the code (#3350, report only; the 2026-11-04 audit found each by hand):
  9. an open issue that a merged `Closes #N` PR into the trunk or `next` names, unless the issue was reopened after
     that merge or the PR was reverted (#3218 stayed open after #3315 merged; GitHub did not close it, and rule 8
     sees only `ready` issues)
  10. a `Revert #P` merged in the last 14 days where an issue #P names has no trusted comment since that mentions the
     revert (#3310 was reverted by #3320 and re-landed by #3323 with nothing on #460)
  11. an open issue whose newest trusted comment holds it on a PR that has merged since, or waits on `next`, which
     is frozen (#1612's newest note held it on #1154, merged into `next` on 2026-10-20)
  12. (folded into rule 7, #3885) an open issue with a milestone other than Later and no state label (#3521: #3391
     sat unseen for 39 hours); triage gives it a state, and only a person picks `ready`
  13. a `needs-owner` issue filed by a person or agent since 2026-11-10 with no `Checked:` line in its body or newest
     comments (#3872: on 2026-11-08 a stale record became a phone test the owner had already done)
  14. `needs-design` issues whose label is over 3 days old with no Design comment, while no design pass has posted
     its stop note in 24 hours (#3866: on 2026-11-12, 56 waited and none had ever been designed), and issues that
     have a Design comment but still carry the label. A Design comment older than the newest `needs-design` label
     does not count (#4343), and a cloud thread's pass note counts as a pass (2026-11-29)
  15. a workflow the VPS dispatch backstop keeps alive (ops/dispatch-backstop) with no run for twice its interval
     (#4937): GitHub's schedule dropped it and the backstop did not start it either. The backstop only logs to the
     VPS's journald, which nobody reads; a missing token, a 403 or a stopped timer showed nowhere else
  16. a PR nobody is moving (#5696; until 2026-12-02 it read only drafts): a draft, a PR the merge queue dropped (`needs-fix`)
     or a PR into a base other than the trunk with no commit for 24 hours, or a "do not merge" draft or an unarmed PR
     into the trunk with none for 7 days. The PR status snapshot reads only armed work into the trunk, and threads
     claim issues, not PRs. The Margins tab redesign (#4466, #4496, #4505) was built as three drafts naming only
     tracker #3216 in an owner session on 2026-11-17; the session was archived the next day, the Test Desk's FAIL
     report on #4496 went to "the author", and this rule's warning sat from 11-24 to 12-02 because there was no issue
     to hand a thread. So --apply files one (`ready`, one area, `where:mac` for an app sharing screen) for each such PR
     whose body names no open issue of its own, up to three a run, and adds `Part of #M` to the PR body; open
     issues that link to the PR are listed in it for the thread to check for a duplicate first. Not for an outside contributor's PR, and never a second time for one PR. An unarmed PR waiting on
     the owner (`owner-tap`, `needs-owner-tap`, `needs-owner`) is not stalled: rule 20 lists it
  17. an open issue with no queue state at all (2026-12-01: #4709, #5474 sat 9 days with `ready` left off and a
     comment saying why; rule 7 counted them among 60 and named only the oldest ten). Every open issue has one of:
     a queue/state label, the Later milestone, or a native GitHub "blocked by" link to an open issue. Each is listed
     by number, owner-asked and found-on-phone first; --apply comments once on up to ten (marker
     `sm-sweep:queueless`). A hold is a blocked-by link, never a sentence (rule 11's text search stays only as a
     backstop for old comments)
  18. a blocked-by link whose blockers are all done: closed, or open with a validation label and a merged
     Closes/Part-of PR (code landed, only a check is owed). Issues whose blockers finished over 30 days ago are
     listed, never labelled. --apply adds `ready`, or `needs-design` when the issue's newest Design comment is
     older than its blocker finished (the design may predate what that work changed), and drops `blocked`. An
     issue with `in-progress`, or named by Closes/Part of in an open non-draft PR, is only listed (`unblocked-held`):
     on 2026-12-19 #6519 got `ready` on top of its claim while PR #6592 built it (#6616)
  19. a `tracker` issue that got a Design comment in the last 24 hours (#5696): an approved design gets its own build
     issue the same day, in a listener area so it closes only with real-use proof; work hanging off a tracker has
     nothing for a thread to claim
  20. every PR waiting for the owner's merge tap, in either repository (#5696): a non-draft PR into the trunk touching
     the owner-tap paths without his `owner-tap` label, and every open non-draft PR in ops-private, where only he
     merges. Listed every run until it merges or closes, for the coordinator to ask him in the chat. Seven ops-private
     PRs (#6 to #18, from 2026-11-13) and #4441 waited up to 19 days: their only announcement was on GitHub, and
     scripts/owner_tap_alert.py's @mention reaches a GitHub app he doesn't read
  21. an `owner-asked` issue that still carries `needs-design` (2026-12-18). The owner's own asks never wait for a
     separate design pass: the thread that takes the issue runs the design pass itself (ops/claude/design-pass-brief.md),
     posts the **Design** comment, then builds it in the same PR. Twice a fix was meant to keep design passes from
     stalling work (#5476 on 2026-11-29, cloud design threads; #5616 and #5935 on 2026-12-01 and 12-07, a better
     brief and a flow review), and both still let #6026 and #5838 wait in `needs-design` for 9 and 12 days: the cloud
     design thread is started only by a dispatch step nobody ran after 2026-12-07, rule 14 (which should have said
     so) reads GraphQL that cloud sessions are refused, the flow review never ran, and no design pass of any kind ran
     after 2026-12-11. So this rule reads REST, is red, and --apply moves the issue itself: it removes `needs-design`,
     adds `ready` unless another state holds the issue, and comments once. Rule 18 sends an unblocked owner ask to
     `ready`, never back to `needs-design`
  22. a workflow whose last STARTUP_STREAK runs on one event all ended `startup_failure`, the newest in the last 24
     hours (#6453): from 2026-12-02 GitHub refused every `pull_request_target` run in this public repository, and
     four workflows failed at startup for 16 days, about 95 red runs a day, before anyone saw it
  23. an open `blocked` issue with no native "blocked by" link (#7158, report only): rule 18 reads only links, so four
     issues sat `blocked` for weeks after their blocker merged (#5214, #5198, #4587, #3902; found by hand on
     2026-12-30). The hold is read from the newest trusted comment that states one (a sentence with a hold word and
     a number, or one that names `blocked`). Issues whose named numbers are all closed or merged are listed first;
     the rest, including a hold that is no number (an upload, a phone-build cut, the owner's evidence), after them.
     No label changes from prose: the line asks for the link or the issue's real state
  Silent `in-progress` claims (#3247, #1507) are rule 3.

--apply also closes those (rule 8), commenting once and removing only `ready` and `in-progress`. Every other label,
including `found-on-phone` and `priority`, stays on the closed issue, and a failed validation reopens it with `regression` (owner, 2026-10-22). Readers of validation work
must therefore read closed issues too (#2448).

--apply releases a stale claim by removing `in-progress`, adding `ready` (unless the issue is `blocked`,
`needs-owner`, `deferred`, `validate-by-use`, `agent-verify`, `status: needs-human-validation` or `needs-design`, #3866) and commenting why.
When a trunk PR that closes the issue or says `Part of #N` merged after the claim began, it adds `agent-verify` with
`ready` and names that PR, so the issue returns as proof work, not as code work (#5443). It re-reads the issue's comments just before writing and does
nothing if any arrived. Rule 16's filing re-reads the PR the same way and skips one that changed, names a new issue or
was filed for already. Every other finding is printed for the coordinator to dispatch; nothing else is written.

Limits, stated so the output isn't over-trusted: the sweep reads GitHub, not sessions. A Test Desk or thread that has
posted nothing for an hour looks idle; confirm with the session list before starting a second. A claim whose thread
works on a branch not named `ws/<n>-…` and says nothing for 6 hours is released, as the standing call allows.
Anything it can't read is reported as unreadable and never turned into a release.

Exit codes: 0 the sweep ran (actions or none), 2 GitHub unreachable or unreadable (nothing partial is printed as
"nothing to do"). Needs GH_TOKEN or GITHUB_TOKEN (or `gh auth token`); --apply needs write access to issues.
About 40 to 85 GitHub calls a run, none of them model tokens. Rules 9 to 14 add about 6: GraphQL pages of the open
issues with their last three comments (100 a page), one page of PRs merged into `next`, one GraphQL lookup of the PRs
a hold names, and at most DRIFT_READ_CAP issue-comment reads for reverts; what the cap leaves out is printed.
Where GraphQL is refused (a cloud session, #7028) the same facts come from REST: one comment read per open issue with
comments, one events read per reopened or `needs-design` issue, and one read per PR number a hold names (about 530
calls more on 2026-12-26: 519 comment reads and 10 events reads for 535 open issues).
Rule 16 adds one page of open PRs, one commit read per unarmed PR, one issue read per issue a stalled PR names and one
timeline read per stalled PR with no issue of its own
Rule 3 adds one commit read per unarmed PR that names a claim nothing else proved active (#5699; none on 2026-12-13).
(about 10 calls on 2026-12-02); --apply files at most three issues, each with three more writes and two reads.
Rule 23 adds one comment read per `blocked` issue without a link and one read per number its hold names (about 15
calls on 2026-12-30, with eight such issues).
Rule 22 adds one read of the last day's startup failures and one short runs read per workflow and event in it.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import sys
import urllib.parse
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent / 'ops' / 'dial'))
sys.path.insert(0, str(HERE.parent / 'ops' / 'dispatch-backstop'))
import comment_trust  # noqa: E402  (#1822: only the owner's, collaborators' and the bot's comments are believed)
import dial_gate  # noqa: E402  (the Dial's own reading of the tick boxes, claim notes and usage breaker)
import real_use_proof  # noqa: E402  (rule 8: the proof sweep's own verdict and closing-keyword reading, #5657)
import sm_dispatch_backstop as backstop  # noqa: E402  (rule 15: which workflows it keeps alive, and what counts as a run)
import sm_status  # noqa: E402
from trunk import trunk_branch  # noqa: E402

DIAL_ISSUE, TICK_ISSUE, DESK_ISSUE = 589, 337, 184
STALE_AFTER = dt.timedelta(hours=6)          # a claim with no sign of life this long is released (2026-10-14)
T4_WAIT = dt.timedelta(hours=1)
FINISHER_WAIT = dt.timedelta(hours=1)
DESK_QUIET = dt.timedelta(hours=1)
TICK_STALE = dt.timedelta(hours=3)           # dial_gate.USAGE_MAX_AGE: past this the Mac counts as offline
USAGE_WINDOW = dt.timedelta(hours=12)         # dial_gate.main reads #337 this far back for the usage breaker
SNAPSHOT_MAX_AGE = dt.timedelta(minutes=10)  # --apply refuses a saved snapshot older than this
FINISHER_BUSY = 30                           # minutes: a finisher active more recently than this means the Mac is working
COMMENT_WINDOW = dt.timedelta(hours=24)      # the Dial gate's own window for claim and stop notes
CARD_RULE_FROM = '2026-11-10T00:00:00Z'    # rule 13 starts here; older cards were written before it existed
CHECKED_LINE = re.compile(r'^\W*checked:', re.I | re.M)
PROOF_LABEL = 'agent-verify'                  # #5443: a released claim whose code merged goes back as proof work
PART_OF = re.compile(r'\bpart\s+of\s+#(\d+)', re.I)   # #5443: a merged slice works on an issue without closing it
NEEDS_DESIGN = 'needs-design'                 # #3866: waits for a Design comment; never `ready` until then
SKIP_LABELS = {'in-progress', 'needs-owner', 'deferred', 'blocked', NEEDS_DESIGN}
OUTSIDE_LABEL = 'needs-triage-review'          # an issue by an untrusted author; only a collaborator can make it `ready`
HOLD_LABELS = {'blocked', 'needs-owner', 'deferred', 'validate-by-use', 'agent-verify',
               'status: needs-human-validation', NEEDS_DESIGN}   # a released claim isn't made `ready` with one of these
STATE_LABELS = {'ready', 'in-progress', 'needs-owner', 'deferred', 'blocked', 'parked', 'later', 'tracker',
                'validate-by-use', 'agent-verify', 'needs-human-validation', 'status: needs-human-validation',
                'type: research', OUTSIDE_LABEL, NEEDS_DESIGN}   # rule 7: any of these says what happens to the issue next
PARKED_MILESTONE = 'Later'                     # rule 7: the milestone itself is the state
AREA_PREFIX = 'area: '                         # rule 7: exactly one of these (docs/areas.md); none or two is untriaged
DEAD = ('mac-tick-stale',)
MERGED_PR_PAGES = 3                            # the newest 300 closed PRs into the trunk are as far back as a fix is looked for
FROZEN_BASE = 'next'                           # frozen since 2026-10-20 (#1492); its merged PRs never closed an issue
NEXT_PR_PAGES = 1                              # nothing new merges into it, so its newest 100 closed PRs are enough
OPEN_ISSUE_PAGES = 5                           # GraphQL pages of 100 open issues (about 270 on 2026-11-04)
REVERT_WINDOW = dt.timedelta(days=14)
DESIGN_WAIT = dt.timedelta(days=3)             # rule 14: a `needs-design` label this old counts as waiting on the pass
DESIGN_QUIET = dt.timedelta(hours=24)          # rule 14: no design-pass stop note this long while issues wait = stopped
DESIGN_HELD = {'blocked', 'deferred', 'in-progress', 'needs-owner', 'parked', 'tracker'}   # as design_queue.py
DESIGN_STOP = re.compile(r'Thread "[^\n]+?" stopping: design pass, \d+ of \d+ designed'
                         r'|Design pass by a cloud thread \(#3866\)')   # the Mac worker's or a cloud thread's (2026-11-29)
SCHEDULE_GAP = 2                               # rule 15: no run for this many intervals = schedule and backstop both missed
STALL_QUIET = dt.timedelta(hours=24)           # rule 16: a draft, dropped or off-main PR with no commit this long is stalled
KEPT_QUIET = dt.timedelta(days=7)              # rule 16: a "do not merge" draft or an unarmed trunk PR this quiet is stalled
KEEP_DRAFT = re.compile(r'\bdo[\s-]*not[\s-]*merge\b', re.I)   # rule 16: drafts meant to stay drafts (mutation proofs)
UNARMED_ON_PURPOSE = {'owner-tap', 'needs-owner-tap', 'needs-owner'}   # rule 16: unarmed while it waits on the owner (rule 20)
DROPPED_LABEL = 'needs-fix'                    # rule 16: scripts/merge_queue_dequeued.py's mark on a PR the queue removed
STALLED_FILE_CAP = 3                           # rule 16: issues filed per --apply run, so a backlog of old drafts trickles in
STALLED_MARK = '<!-- sm-sweep:stalled-pr -->'
STALLED_PART_OF = 'filed by scripts/sm_sweep.py rule 16'   # the line --apply adds to the PR body, after `Part of #M`
# Rule 16: an app path in the sharing flow (AGENTS.md, "A sharing change to an app screen": such work is `where:mac`).
SHARING_APP_PATH = re.compile(r'^App/.*(?:Shar|Arrival|Friend|Repl|Packet|Invite|Intro|Margins?Tab)', re.I)
APP_AREA_PATHS = ('App/', 'Web/', 'Site/', 'Packages/', 'Contracts/')   # rule 16: a PR touching these is listener work
DRIFT_READ_CAP = 10                            # REST comment reads for rule 10; past it a revert is listed as unchecked
LOOKUP_CAP = 100                               # PR numbers one GraphQL lookup may ask about
REVERT = re.compile(r'\breverts?\s+(?:PR\s+)?(?:[\w.-]+/[\w.-]+)?#(\d+)', re.I)
# A hold names its PR right after the hold word ("hold on PR #1154", "blocked behind #12", "until #12 merges"), so
# "PR #3306 armed · waiting on the owner's answers" is not read as a hold on #3306.
_HOLD = r'\b(?:hold|holds|held|holding|blocked|blocker|behind|until|waits?|waiting|depends|depending)'
HOLD_ON_PR = re.compile(_HOLD + r'(?:\s+(?:on|for|by|behind))?\s+(?:the\s+)?(?:PR\s+)?#(\d+)', re.I)
HOLD_ON_NEXT = re.compile(_HOLD + r'\b[^.\n]{0,60}?(?:`next`|\binto next\b|\bnext branch\b)', re.I)

# Rule 23: what makes a sentence state a hold, and how a comment names the label itself.
HOLD_WORD = re.compile(r'\b(?:blocked|blocker|block on|waits?|waiting|held (?:by|until|on|for|behind)|holds? (?:on|for|until)|'
                       r'behind|until|depends?|depending|needs(?= (?:PR )?#))\b|#\d+ (?:still )?blocks this\b|'
                       r'\b(?:when|once|after)\b[^\n]{0,60}?#\d+\s+(?:is |has )?(?:merges|merged|lands|closes|closed|ships|settles)\b',
                       re.I)
BLOCKED_NAMED = re.compile(r'`blocked`|\bblocked\b', re.I)
OTHER_HOLD = re.compile(r'\b(?:uploads?|testflight|phone[- ]build|next build|cuts?|exports?|diagnostics|evidence|owner|cole|'
                        r'phone|device)\b', re.I)   # rule 23: a hold that is more than a number
SENTENCE_END = re.compile(r'(?<=[.;!?])\s+|\n| · ')
NOT_A_HOLD_REF = re.compile(r'\b(?:part\s+of|closes|fixes|resolves)\s+#\d+', re.I)
NUMBER = re.compile(r'(?<![\w/])#(\d+)\b')
DESIGN_COMMENT = re.compile(r'^\s*\*\*Design\*\*', re.I)   # rule 18: how a Design pass starts its comment
QUEUELESS_MARK = '<!-- sm-sweep:queueless -->'
UNBLOCKED_MARK = '<!-- sm-sweep:unblocked -->'
QUEUELESS_COMMENT_CAP = 10                     # rule 17: comments written per --apply run
UNBLOCK_HOLD = HOLD_LABELS - {'blocked'}       # rule 18: `blocked` is the old hand label; the link replaces it
CLAIMED = 'in-progress'                        # rule 18 (#6616): a claimed issue is listed, never made `ready` again
PRIORITY_LABELS = ('priority', 'owner-asked', 'found-on-phone')
OWNER_ASKED = 'owner-asked'                    # rule 21: the owner asked for it himself (file-issue skill)
OWNER_DESIGN_MARK = '<!-- sm-sweep:owner-ask-design -->'
CHECK_OWED_LABELS = {PROOF_LABEL, 'validate-by-use', 'needs-human-validation',
                     'status: needs-human-validation'}   # rule 8 (#5657): the code merged but a check is still owed
CODE_DONE_LABELS = {PROOF_LABEL, 'validate-by-use', 'needs-human-validation', 'status: needs-human-validation',
                    'needs-owner'}      # rule 18: with a merged Closes/Part-of PR, an open blocker's code has landed
FRESH = dt.timedelta(days=30)               # rules 17, 18: older issues are listed for triage, never commented or labelled

RED, LOOK = sm_status.RED, sm_status.LOOK


def when(text):
    return dial_gate.parse_time(text) if text else None


def ago(now, then):
    minutes = int((now - then).total_seconds() // 60)
    return f'{minutes} min' if minutes < 120 else f'{minutes / 60:.1f} h'


# ---- Reading the Dial, the Mac tick and the queue ----------------------------------------------------------

def codex_slots(dial_body):
    """The Codex workers box: the lowest ticked number (two ticks take the cautious one), 0 when none."""
    group, ticked = None, []
    for line in dial_body.splitlines():
        heading = re.match(r'\s*\*\*(.+?)\*\*', line)
        if heading and not line.lstrip().startswith('-'):
            group = heading.group(1).strip().lower()
        elif line.strip() == '---':
            group = None
        box = re.match(r'\s*[-*]\s*\[[xX]\]\s*(\d+)', line)
        if box and group and group.startswith('codex workers'):
            ticked.append(int(box.group(1)))
    return min(ticked) if ticked else 0


def dial_now(status_comments):
    """The Dial gate status comment's `Now:` line (edited in place by the gate), or None when it isn't there."""
    for comment in reversed(status_comments):
        body = comment.get('body') or ''
        if dial_gate.STATUS_MARK in body:
            found = re.search(r'^- Now: (.*)$', body, re.M)
            return found.group(1).strip() if found else None
    return None


def latest_tick(comments):
    """The newest Mac tick on #337: when it posted, the Test Desk verdict line, and the finisher's last activity."""
    ticks = [c for c in comments if '(Mac tick' in ((c.get('body') or '').splitlines() or [''])[0]]
    if not ticks:
        return None
    body = ticks[-1]['body']
    desk = re.search(r'^\s*-\s*Test Desk:\s*(GO|STOP)\b', body, re.M)
    finisher = re.search(r'Mac finisher last active (\d+)\s*(min|minutes|h|hours)\b', body)
    runner = re.search(r'runner: (\d+) running, (\d+) queued', body)
    return {'at': ticks[-1]['created_at'], 'test_desk': desk.group(1) if desk else None,
            'finisher_idle_minutes': (int(finisher.group(1)) * (60 if finisher.group(2).startswith('h') else 1)
                                      if finisher else None),
            'runner_running': int(runner.group(1)) if runner else None,
            'runner_queued': int(runner.group(2)) if runner else None}


def issue_row(issue):
    return {'number': issue['number'], 'title': issue.get('title') or '', 'created_at': issue.get('created_at') or '',
            'labels': sorted(label['name'] for label in issue.get('labels', [])),
            'milestone': (issue.get('milestone') or {}).get('title'),
            # native "blocked by" links (issue_dependencies_summary): open blockers, and all blockers ever linked
            'open_blockers': (issue.get('issue_dependencies_summary') or {}).get('blocked_by', 0),
            'total_blockers': (issue.get('issue_dependencies_summary') or {}).get('total_blocked_by', 0)}


def queue_key(issue):
    """The coordinator's order (project instructions): `priority` first, then regressions, the owner's own asks
    (`owner-asked`, 2026-12-18: they had been left out, so a free slot took an older issue first), `found-on-phone`,
    then oldest."""
    labels = set(issue['labels'])
    return ('priority' not in labels, 'regression' not in labels, OWNER_ASKED not in labels,
            'found-on-phone' not in labels, issue['created_at'])


def startable(ready, in_progress):
    """Ready issues a thread may take: none of the skip labels, and no second `hot-file` thread at a time."""
    hot_busy = any('hot-file' in issue['labels'] for issue in in_progress)
    return sorted((i for i in ready if not set(i['labels']) & SKIP_LABELS
                   and not ('hot-file' in i['labels'] and hot_busy)), key=queue_key)


# ---- Stale claims ---------------------------------------------------------------------------------------------

def claim_state(evidence, now, window=STALE_AFTER):
    """('active' | 'stale' | 'unknown', why, last sign of life) for one `in-progress` issue.

    Active wins over unknown: a sign of life is certain even when another read failed. Unknown never releases.
    """
    seen = [t for t in (evidence.get('last_comment_at'), evidence.get('label_since'),
                        evidence.get('branch_commit_at'), evidence.get('pr_activity_at')) if t]
    last = max(seen) if seen else None
    if evidence.get('open_pr'):
        return 'active', f'open PR #{evidence["open_pr"]} {evidence.get("open_pr_why") or "is open"}', last
    if evidence.get('thread_active'):
        return 'active', f'its thread "{evidence["thread_active"]}" is active', last
    if last and now - when(last) < window:
        return 'active', f'a sign of life {ago(now, when(last))} ago', last
    if evidence.get('unknown'):
        return 'unknown', '; '.join(evidence['unknown']), last
    quiet = evidence.get('quiet_prs') or []
    held = (f'; open PR {", ".join(f"#{n}" for n in quiet)} {"is" if len(quiet) == 1 else "are"} neither armed nor '
            'moving') if quiet else ''
    return 'stale', (f'nothing since {last} ({ago(now, when(last))} ago)' if last else 'no sign of life on record') + held, last


def pr_holds_claim(row):
    """Why an open PR keeps its issue's claim alive on its own, or '' (#5699). Armed, or labelled as waiting on the
    owner's tap: the labels rule 16 calls unarmed on purpose (UNARMED_ON_PURPOSE), so never one of its stalled kinds.
    Any other open PR (unarmed, a draft, dropped by the queue, with the Mac finisher, an unlabelled owner-tap diff)
    counts only through a commit, comment or finisher step inside the window, so a throwaway or dropped PR no longer
    holds an issue `in-progress` for weeks (#3713 by #4695, #4438 by #4441). The owner-tap scope flag doesn't count on
    its own: it is set only when the diff was readable, so one failed read would flip a claim (audit on 9bed581)."""
    if row.get('draft'):
        return ''
    if row.get('armed'):
        return 'is armed'
    if row.get('tapped') or row.get('tap_listed'):
        return "waits on the owner's tap"
    return ''


def pr_signs_of_life(row, last_comment):
    """A quiet PR's dated signs of life the snapshot already holds: its newest comment, and for a `needs-mac` PR the
    hand-off and the finisher's last step (sm_status.mac_handoff)."""
    mac = row.get('mac') or {}
    return [t for t in (last_comment.get(row['number']), mac.get('since'), mac.get('finisher_active_at')) if t]


def gather_claim(api, number, now, ctx):
    """Collect the signs of life for one claimed issue, cheapest first, stopping at the first that proves it active."""
    prs = ctx.get('prs_for_issue', {}).get(number) or []
    live = [(row, pr_holds_claim(row)) for row in prs if pr_holds_claim(row)]
    quiet = [row for row in prs if not pr_holds_claim(row)]
    pr_comments = [t for row in quiet for t in pr_signs_of_life(row, ctx['last_comment'])]
    evidence = {'number': number, 'last_comment_at': ctx['last_comment'].get(number),
                'open_pr': live[0][0]['number'] if live else None, 'open_pr_why': live[0][1] if live else None,
                'quiet_prs': [row['number'] for row in quiet],
                'pr_activity_at': max([t for t in pr_comments if t], default=None),
                'thread_active': ctx['thread_for_issue'].get(number),
                'label_since': None, 'branch_commit_at': None, 'unknown': []}
    if not ctx['comments_complete']:
        evidence['unknown'].append('the repo-wide comment read was incomplete')
    if claim_state(evidence, now)[0] == 'active':
        return evidence
    for row in quiet:    # a quiet PR's head commit, read only when nothing cheaper proved the claim active
        if not row.get('head'):
            continue
        try:
            commit = api.get(f'commits/{row["head"]}')
            date = ((commit.get('commit') or {}).get('committer') or {}).get('date')
        except (sm_status.GitHubError, AttributeError) as error:
            evidence['unknown'].append(f'PR #{row["number"]} head commit unreadable: {error}')
            continue
        if date and (not evidence['pr_activity_at'] or date > evidence['pr_activity_at']):
            evidence['pr_activity_at'] = date
    if claim_state(evidence, now)[0] == 'active':
        return evidence
    try:
        evidence['label_since'] = sm_status.label_since(api.pages(f'issues/{number}/events'), 'in-progress')
        if evidence['label_since'] is None:
            evidence['unknown'].append('no "in-progress labeled" event found')
    except sm_status.GitHubError as error:
        evidence['unknown'].append(f'issue events unreadable: {error}')
    if claim_state(evidence, now)[0] == 'active':
        return evidence
    try:
        newest = None
        for ref in api.get(f'git/matching-refs/heads/ws/{number}-'):
            commit = api.get(f'commits/{ref["object"]["sha"]}')
            date = ((commit.get('commit') or {}).get('committer') or {}).get('date')
            newest = max(newest, date) if newest and date else (date or newest)
        own = ctx.get('claim_branch', {}).get(number)    # a cloud thread's branch, named in its claim note (#6999)
        date = dial_gate.branch_commit(api.get, own) if own else None
        evidence['branch_commit_at'] = max([d for d in (newest, date) if d], default=None)
    except (sm_status.GitHubError, KeyError, TypeError) as error:
        evidence['unknown'].append(f'branches unreadable: {error}')
    return evidence


def prs_by_issue(rows):
    """{issue: [open PR rows that name it]} from the snapshot, for rule 3's claim check (#5699)."""
    found = {}
    for row in rows:
        for n in (row.get('issues') or ([row['issue']] if row.get('issue') else [])):
            found.setdefault(n, []).append(row)
    return found


def release_note(issue, why, window=STALE_AFTER):
    hours = int(window.total_seconds() // 3600)
    held = sorted(set(issue['labels']) & HOLD_LABELS)
    merged = issue.get('merged_pr')
    if held:
        back = f'Not set back to `ready`: it carries {", ".join("`" + l + "`" for l in held)}.'
    elif merged:
        back = (f'Its code merged in #{merged["pr"]} on {merged["merged_at"][:10]}, so it is back on the queue as '
                f'`ready` + `{PROOF_LABEL}`: what is left is the real-use run (docs/workstreams/real-use-proof.md). '
                f'If code is still owed, take `{PROOF_LABEL}` off and say what is missing (#5443).')
    else:
        back = 'Back on the queue as `ready`.'
    return (f'Released by scripts/sm_sweep.py: this claim has had no commit, armed PR or comment for {hours} hours '
            f'({why}). {back} (Owner\'s housekeeping call, 2026-10-14.) A thread that is still working on it can '
            f'claim it again.')


def merged_fix_note(pr_number, merged_at):
    return (f'Closed by scripts/sm_sweep.py: fix merged in #{pr_number} on {merged_at[:10]}. Validation labels stay on; '
            'a failed check reopens it (2026-10-22 call).')


def release_merged_fix(api, row, now, window=STALE_AFTER):
    """Close one ready issue whose fix merged, keeping its labels but `ready` and `in-progress`. Re-reads the issue
    and its comments first; never raises."""
    number = row['number']
    try:
        since = (now - window).strftime('%Y-%m-%dT%H:%M:%SZ')
        if api.pages(f'issues/{number}/comments?since={since}'):
            return 'skipped: a comment arrived while the sweep ran'
        current = api.get(f'issues/{number}')
        names = {label['name'] for label in current.get('labels', [])}
        if current.get('state') != 'open' or 'ready' not in names:
            return 'skipped: no longer an open ready issue'
        api.post(f'issues/{number}/comments', {'body': merged_fix_note(row['pr'], row['merged_at'])})
        api.patch(f'issues/{number}', {'state': 'closed', 'state_reason': 'completed'})
        if 'in-progress' in names:
            api.delete(f'issues/{number}/labels/in-progress')
        api.delete(f'issues/{number}/labels/ready')
        return 'closed'
    except sm_status.GitHubError as error:
        return f'error: {error}'


def closed_pulls(api, base, pages):
    """The newest closed PRs into one base, each tagged with it; one batched read, not a search per issue."""
    found = api.pages(f'pulls?state=closed&base={urllib.parse.quote(base)}&sort=updated&direction=desc',
                      limit=pages, partial=True)
    return [dict(pull, _base=base) for pull in found]


def closed_by(pull):
    """The issue numbers a PR's title and body close, read as the merge policy reads a body: a keyword inside
    code, a quote or an HTML comment is someone's words being cited, not a claim (#5657: #5461 wrote "The worker's run
    rules asked for `Closes #5312`" and said `Part of #5312`)."""
    return set(real_use_proof.closing_issues(pull_text(pull), pull.get('number') or -1, ''))


def owes_check(row):
    """Rule 8 (#5657): a validation label says the code merged and a check is still owed, so closing would undo it."""
    return bool(CHECK_OWED_LABELS & set(row['labels']))


def proof_reader(api):
    """proved(row, pull): whether scripts/real_use_proof.py counts listener-facing issue <row> as proved (or waived),
    reading what its sweep reads (the issue's trusted comments and timeline, and the closing PR with its trusted
    comments). An unreadable record counts as not proved, so rule 8 never closes on a guess."""
    def proved(row, pull):
        number = row['number']
        try:
            comments = comment_trust.trusted_only(api.pages(f'issues/{number}/comments'))
            events = api.pages(f'issues/{number}/timeline')
            pr_comments = comment_trust.trusted_only(api.pages(f'issues/{pull["number"]}/comments'))
        except (sm_status.GitHubError, KeyError, TypeError):
            return False
        return real_use_proof.verdict_for(number, comments, [(pull, pr_comments, True)], events,
                                          title=row.get('title') or '').ok
    return proved


def merged_fixes(pulls, ready, ctx):
    """Ready issues a merged trunk PR says it closes, with no open PR on them, no recent claim and no check still owed:
    [{..issue, pr, merged_at}]. Issues left alone only because a check is owed are added to ctx['check_owed'], so rule 9
    doesn't ask for the same close.

    `pulls` is the closed-PR read of the trunk; None when it couldn't be read, and then so is the answer.
    ctx['proved'] is proof_reader's callable; without one, no listener-facing issue counts as proved.
    """
    if pulls is None:
        return None
    if not ready:
        return []
    fixed = {}
    for pull in pulls:
        if not pull.get('merged_at'):
            continue
        for number in closed_by(pull):
            if number not in fixed or pull['merged_at'] > fixed[number]['merged_at']:
                fixed[number] = {'pr': pull['number'], 'merged_at': pull['merged_at'], '_pull': pull}
    found = []
    owed = ctx.setdefault('check_owed', set())
    proved = ctx.get('proved') or (lambda row, pull: False)
    for row in ready:
        fix = fixed.get(row['number'])
        if not fix or ctx['pr_for_issue'].get(row['number']):
            continue
        evidence = {'last_comment_at': ctx['last_comment'].get(row['number']),
                    'thread_active': ctx['thread_for_issue'].get(row['number'])}
        if claim_state(evidence, ctx['now'])[0] == 'active':
            continue
        if owes_check(row) or (real_use_proof.listener_facing(row['labels']) and not proved(row, fix['_pull'])):
            owed.add(row['number'])
            continue
        found.append(dict(row, pr=fix['pr'], merged_at=fix['merged_at']))
    return found


def merged_work(pulls, api):
    """{issue: {pr, merged_at}}, read with .get or []: the newest merged trunk PR that closes an issue or says
    `Part of #N` (#5443) and changed more than documentation (#6619). None when the closed-PR read failed, so a release
    then falls back to plain `ready`, as before."""
    if pulls is None:
        return None
    found = {}
    for pull in pulls:
        if not pull.get('merged_at'):
            continue
        text = f'{pull.get("title") or ""}\n{pull.get("body") or ""}'
        for number in {int(n) for n in sm_status.CLOSING.findall(text) + PART_OF.findall(text)}:
            found.setdefault(number, []).append({'pr': pull['number'], 'merged_at': pull['merged_at']})
    return LandedWork(api, found)


def docs_only(files):
    """Whether a PR's changed files are all documentation: under docs/ or ending in .md."""
    names = [f.get('filename') or '' for f in files]
    return bool(names) and all(name.startswith('docs/') or name.endswith('.md') for name in names)


class LandedWork:
    """merged_work's answer. A decisions PR says `Part of #N` and changes only docs/decisions.md (#6381 for #6376 on
    2026-12-18), so the newest PR naming an issue is not its code: rule 18 set `ready` on #6608 because #6381 "merged
    #6376's code". Each issue's PRs are read newest first, and the first that changed more than documentation is its
    work. Files are read only for the issues asked about (claims and open blockers), one call per PR, cached; a PR
    whose files can't be read doesn't count."""

    def __init__(self, api, candidates):
        self._api, self._candidates, self._answers, self._docs = api, candidates, {}, {}

    def _is_docs(self, number):
        if number not in self._docs:
            try:
                self._docs[number] = docs_only(self._api.get(f'pulls/{number}/files?per_page=100') or [])
            except (sm_status.GitHubError, AttributeError, TypeError):
                self._docs[number] = True
        return self._docs[number]

    def get(self, number, default=None):
        if number not in self._answers:
            newest_first = sorted(self._candidates.get(number, []), key=lambda c: c['merged_at'], reverse=True)
            self._answers[number] = next((c for c in newest_first if not self._is_docs(c['pr'])), None)
        return self._answers[number] if self._answers[number] is not None else default

    def __getitem__(self, number):
        found = self.get(number)
        if found is None:
            raise KeyError(number)
        return found


# ---- Drift between GitHub and the code (rules 9 to 11 and 13, report only) --------------------------------------------

OPEN_ISSUES = """query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    issues(states: OPEN, first: 100, after: $after, orderBy: {field: CREATED_AT, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title body createdAt
        author { __typename }
        milestone { title }
        labels(first: 30) { nodes { name } }
        timelineItems(last: 1, itemTypes: [REOPENED_EVENT]) { nodes { ... on ReopenedEvent { createdAt } } }
        labeled: timelineItems(last: 20, itemTypes: [LABELED_EVENT]) { nodes { ... on LabeledEvent { createdAt label { name } } } }
        comments(last: 3) { nodes { createdAt body authorAssociation author { __typename login } } }
      }
    }
  }
}"""


def owner_name(api):
    owner, _, name = api.repo.partition('/')
    return {'owner': owner, 'name': name}


def open_issues(api):
    """Every open issue with its labels, its last reopening and its last three comments. A few GraphQL pages, or
    over REST where GraphQL is refused (a cloud session, #7028), so rules 9 to 14 read there too."""
    try:
        return _graphql_open_issues(api)
    except sm_status.GitHubError as error:
        if not sm_status.graphql_refused(error):
            raise
        return _rest_open_issues(api)


def _rest_open_issues(api):
    """open_issues' rows from REST: one comment read per issue with comments, and the events of only the issues
    whose reopening (rule 9) or `needs-design` label time (rule 14) a rule reads."""
    rows = []
    for node in sm_status.rest_open_issues(api, comments=3):
        reopened, labeled = [], []
        if node['reopened'] or NEEDS_DESIGN in node['labels']:
            events = api.pages(f'issues/{node["number"]}/events')
            reopened = [e['created_at'] for e in events if e.get('event') == 'reopened']
            labeled = [e['created_at'] for e in events
                       if e.get('event') == 'labeled' and (e.get('label') or {}).get('name') == NEEDS_DESIGN]
        rows.append({'number': node['number'], 'title': node['title'], 'body': node['body'],
                     'created_at': node['createdAt'], 'by_bot': node['author']['__typename'] == 'Bot',
                     'labels': sorted(node['labels']), 'milestone': (node.get('milestone') or {}).get('title'),
                     'reopened_at': max(reopened, default=None), 'design_since': max(labeled, default=None),
                     'comments': sorted(node['comments'], key=lambda c: c['createdAt'])})
    return rows


def _graphql_open_issues(api):
    rows, after = [], None
    for _ in range(OPEN_ISSUE_PAGES):
        page = api.graphql(OPEN_ISSUES, dict(owner_name(api), after=after))['repository']['issues']
        for node in page['nodes']:
            reopened = [n.get('createdAt') for n in node['timelineItems']['nodes'] if n.get('createdAt')]
            rows.append({'number': node['number'], 'title': node.get('title') or '', 'body': node.get('body') or '',
                         'created_at': node.get('createdAt') or '', 'by_bot': (node.get('author') or {}).get('__typename') == 'Bot',
                         'labels': sorted(l['name'] for l in node['labels']['nodes']),
                         'milestone': (node.get('milestone') or {}).get('title'),
                         'reopened_at': max(reopened) if reopened else None,
                         'design_since': max((n.get('createdAt') for n in (node.get('labeled') or {}).get('nodes') or []
                                              if (n.get('label') or {}).get('name') == NEEDS_DESIGN and n.get('createdAt')),
                                             default=None),
                         'comments': sorted(node['comments']['nodes'], key=lambda c: c['createdAt'])})
        if not page['pageInfo']['hasNextPage']:
            return rows
        after = page['pageInfo']['endCursor']
    raise sm_status.GitHubError(f'more than {OPEN_ISSUE_PAGES * 100} open issues')


def lookup_pulls(api, numbers):
    """{number: {number, merged_at, _base, title, body, head}} for the PRs among `numbers`, in one GraphQL read
    (one REST read each where GraphQL is refused). Issue numbers come back as nothing. The first LOOKUP_CAP numbers are asked about."""
    numbers = sorted(set(numbers))[:LOOKUP_CAP]
    if not numbers:
        return {}
    fields = ' '.join(f'n{n}: issueOrPullRequest(number: {n}) {{ ... on PullRequest {{ number mergedAt baseRefName '
                      f'headRefName title body }} }}' for n in numbers)
    try:
        data = api.graphql(f'query($owner: String!, $name: String!) {{ repository(owner: $owner, name: $name) {{ {fields} }} }}',
                           owner_name(api))['repository']
    except sm_status.GitHubError as error:
        if not sm_status.graphql_refused(error):
            raise
        return _rest_pulls(api, numbers)
    found = {}
    for node in data.values():
        if node and node.get('number'):
            found[node['number']] = {'number': node['number'], 'merged_at': node.get('mergedAt'),
                                     '_base': node.get('baseRefName'), 'title': node.get('title') or '',
                                     'body': node.get('body') or '', 'head': {'ref': node.get('headRefName') or ''}}
    return found


def _rest_pulls(api, numbers):
    """lookup_pulls over REST. A number that is not a PR answers 404 and is left out; any other failure raises."""
    found = {}
    for number in numbers:
        try:
            pull = api.get(f'pulls/{number}')
        except sm_status.GitHubError as error:
            if 'HTTP 404' in str(error):
                continue
            raise
        found[number] = {'number': number, 'merged_at': pull.get('merged_at'),
                         '_base': (pull.get('base') or {}).get('ref'), 'title': pull.get('title') or '',
                         'body': pull.get('body') or '', 'head': {'ref': (pull.get('head') or {}).get('ref') or ''}}
    return found


def pull_text(pull):
    return f'{pull.get("title") or ""}\n{pull.get("body") or ""}'


def reverts_of(pulls):
    """{reverted PR number: the newest merged PR that reverts it}."""
    found = {}
    for pull in pulls:
        if not pull.get('merged_at'):
            continue
        for number in {int(n) for n in REVERT.findall(pull_text(pull))}:
            if number not in found or pull['merged_at'] > found[number]['merged_at']:
                found[number] = pull
    return found


def merged_but_open(pulls, issues, skip=()):
    """Rule 9: open issues a merged closing PR names, newest fix first per issue. Skips an issue reopened after the
    merge (a failed validation reopens with `regression`, 2026-10-22) and a PR that was reverted."""
    reverted = set(reverts_of(pulls))
    fixed = {}
    for pull in pulls:
        if not pull.get('merged_at') or pull['number'] in reverted:
            continue
        for number in closed_by(pull):
            if number not in fixed or pull['merged_at'] > fixed[number]['merged_at']:
                fixed[number] = {'pr': pull['number'], 'merged_at': pull['merged_at'], 'base': pull.get('_base')}
    found = []
    for row in issues:
        fix = fixed.get(row['number'])
        if not fix or row['number'] in skip:
            continue
        if row.get('reopened_at') and row['reopened_at'] > fix['merged_at']:
            continue
        found.append({'number': row['number'], 'title': row['title'], **fix})
    return found


def unnoted_reverts(api, pulls, now, budget):
    """Rule 10: [{issue, pr, revert, merged_at}] for reverts merged in the window whose PR's issues say nothing of
    them since, and [(revert, pr)] the read budget left unchecked. `budget` is a one-item list, spent in place."""
    known = {pull['number']: pull for pull in pulls}
    recent = {number: revert for number, revert in reverts_of(pulls).items()
              if now - when(revert['merged_at']) <= REVERT_WINDOW}
    missing = [number for number in recent if number not in known]
    if missing:
        known.update(lookup_pulls(api, missing))
    found, unchecked = [], []
    for number, revert in sorted(recent.items()):
        original = known.get(number)
        issues = [n for n in sm_status.linked_issues(original) if n not in (number, revert['number'])] if original else []
        for issue_number in issues:
            if budget[0] <= 0:
                unchecked.append((revert['number'], number))
                break
            budget[0] -= 1
            since = comment_trust.trusted_only(api.pages(f'issues/{issue_number}/comments?since={revert["merged_at"]}'))
            if any(f'#{revert["number"]}' in (c.get('body') or '') or
                   (re.search(r'\brevert', c.get('body') or '', re.I) and f'#{number}' in (c.get('body') or ''))
                   for c in since):
                continue
            found.append({'issue': issue_number, 'pr': number, 'revert': revert['number'],
                          'merged_at': revert['merged_at']})
    return found, unchecked


def stale_holds(api, issues, pulls):
    """Rule 11: open issues whose newest trusted comment holds them on a PR merged after that comment, or on `next`."""
    newest = {}
    for row in issues:
        trusted = comment_trust.trusted_only(row['comments'])
        if trusted:
            newest[row['number']] = trusted[-1]
    known = {pull['number']: pull for pull in pulls if pull.get('merged_at')}
    named = {int(n) for number, comment in newest.items() for n in HOLD_ON_PR.findall(comment.get('body') or '')
             if int(n) != number}
    missing = [n for n in named if n not in known]
    if missing:
        known.update({n: p for n, p in lookup_pulls(api, missing).items() if p.get('merged_at')})
    found = []
    for row in issues:
        comment = newest.get(row['number'])
        if not comment:
            continue
        said, body, hit = comment['createdAt'], comment.get('body') or '', None
        for n in (int(x) for x in HOLD_ON_PR.findall(body)):
            pull = known.get(n)
            if n != row['number'] and pull and pull['merged_at'] > said:
                hit = {'pr': n, 'merged_at': pull['merged_at'], 'base': pull.get('_base')}
                break
        if not hit and HOLD_ON_NEXT.search(body):
            hit = {'pr': None, 'merged_at': None, 'base': FROZEN_BASE}
        if hit:
            found.append(dict(hit, number=row['number'], title=row['title'], said_at=said))
    return found


def no_state(row):
    """True when nothing says what happens to the issue next: no state label, not Later, no open blocked-by link."""
    return (row['milestone'] != PARKED_MILESTONE and not STATE_LABELS.intersection(row['labels'])
            and not row.get('open_blockers'))


def queueless(issues):
    """Rule 17: every open issue with no queue state, whatever its area label. Owner-asked, found-on-phone and
    priority issues first, then newest first (the old ones are a backlog, the new ones are this week's mistakes)."""
    rows = [row for row in issues if OUTSIDE_LABEL not in row['labels'] and no_state(row)]
    rows.sort(key=lambda row: (row['created_at'], row['number']), reverse=True)
    rows.sort(key=lambda row: not any(label in row['labels'] for label in PRIORITY_LABELS))
    return rows


def owner_asks_in_design(issues):
    """Rule 21 (2026-12-18): open `owner-asked` issues that still carry `needs-design`, oldest first. Read from the
    REST listing, so it works in a cloud session, where rule 14's GraphQL scan is refused."""
    rows = [row for row in issues if OWNER_ASKED in row['labels'] and NEEDS_DESIGN in row['labels']
            and OUTSIDE_LABEL not in row['labels']]
    return sorted(rows, key=lambda row: (row['created_at'], row['number']))


def unblocked(api, issues, landed, now, built_by=None):
    """Rule 18: issues with blocked-by links whose blockers are all done, and nothing else holds them. A blocker is
    done when it is closed, or open with `agent-verify` (its code merged; only the real-use run is owed, which would
    otherwise hold the next issue for days). Open blockers count only with a merged Closes/Part-of PR and one of
    CODE_DONE_LABELS (#5474 waited on #5472, whose code merged on 2026-12-01 and which stays open for an owner check). Returns rows with `recheck` set when the newest Design comment is
    older than the moment the last blocker finished.

    An issue a thread has claimed (`in-progress`) or an open non-draft PR builds (`built_by`: issue -> PR, from the
    snapshot's Closes/Part-of reading) is returned with `held` set and is never labelled (#6616: #6519 got `ready` on
    top of `in-progress` while PR #6592 was armed for it, and a second thread was started on it)."""
    built_by = built_by or {}
    found = []
    for row in issues:
        labels = set(row['labels'])
        if (not row.get('total_blockers') or 'ready' in labels or labels & UNBLOCK_HOLD or 'tracker' in labels
                or OUTSIDE_LABEL in labels):
            continue
        blockers = api.pages(f'issues/{row["number"]}/dependencies/blocked_by')
        done = []
        for blocker in blockers:
            names = {label['name'] for label in blocker.get('labels', [])}
            if blocker.get('state') == 'closed':
                done.append({'number': blocker['number'], 'at': blocker.get('closed_at') or '', 'how': 'closed'})
            elif names & CODE_DONE_LABELS and (landed or {}).get(blocker['number']):
                merged = landed[blocker['number']]
                done.append({'number': blocker['number'], 'at': merged['merged_at'],
                             'how': f'code merged in #{merged["pr"]}, only a check is still owed'})
            else:
                break
        else:
            if not done:
                continue
            comments = comment_trust.trusted_only(api.pages(f'issues/{row["number"]}/comments'))
            designs = [c['created_at'] for c in comments if DESIGN_COMMENT.search(c.get('body') or '')]
            design_at = max(designs) if designs else None
            finished = max(b['at'] for b in done)
            held = ('claimed (`in-progress`)' if CLAIMED in labels
                    else f'built by PR #{built_by[row["number"]]}' if row['number'] in built_by else None)
            found.append({'number': row['number'], 'title': row['title'], 'labels': sorted(labels),
                          'blockers': done, 'design_at': design_at, 'finished_at': finished, 'held': held,
                          'recheck': bool(design_at and finished and design_at < finished),
                          'old': bool(finished and (now - when(finished)) > FRESH)})
    return found


def named_hold(comments, own):
    """(numbers, said_at, other) of the hold the newest trusted comment states. A comment states one with a sentence that
    has a hold word or says `blocked`; a later comment that merely mentions a number (#5214's list of cases from #5238)
    doesn't replace it, and a later hold that names no number does. `other` is True when a hold sentence also names
    something no number stands for (an upload, the owner's evidence), so the numbers alone can't clear it."""
    for comment in reversed(comment_trust.trusted_only(comments)):
        body = comment.get('body') or ''
        if '<!-- sm-sweep:' in body:
            continue
        numbers, states, other = [], False, False
        for sentence in SENTENCE_END.split(body):
            if HOLD_WORD.search(sentence):
                numbers += [int(n) for n in NUMBER.findall(NOT_A_HOLD_REF.sub('', sentence)) if int(n) != own]
                other = other or bool(OTHER_HOLD.search(sentence))
                states = True
            states = states or bool(BLOCKED_NAMED.search(sentence))
        if states:
            return list(dict.fromkeys(numbers)), comment.get('created_at') or '', other
    return [], None, False


def number_state(api, number):
    """(done, words) for an issue or PR number a hold names. One that can't be read is not done."""
    try:
        row = api.get(f'issues/{number}')
        state, pull = row['state'], row.get('pull_request')
    except (sm_status.GitHubError, KeyError, TypeError):
        return False, 'unreadable'
    if state != 'closed':
        return False, 'open'
    if pull is None:
        return True, 'closed'
    return True, 'merged' if pull.get('merged_at') else 'closed without merging'


def blocked_holds(api, issues):
    """Rule 23: every open `blocked` issue with no native "blocked by" link (with one, rule 18 reads it), with what
    its trusted comments name as the hold. `cleared` only when at least one number is named and all are done."""
    rows, states = [], {}
    for issue in issues:
        if 'blocked' not in issue['labels'] or issue.get('total_blockers'):
            continue
        row = {'number': issue['number'], 'title': issue['title'], 'blockers': [], 'said_at': None, 'unread': False}
        try:
            numbers, row['said_at'], row['other'] = named_hold(api.pages(f'issues/{issue["number"]}/comments'),
                                                               issue['number'])
        except (sm_status.GitHubError, KeyError, TypeError):
            numbers, row['unread'], row['other'] = [], True, False
        for number in numbers:
            if number not in states:
                states[number] = number_state(api, number)
            row['blockers'].append({'number': number, 'done': states[number][0], 'state': states[number][1]})
        row['cleared'] = not row['other'] and bool(row['blockers']) and all(b['done'] for b in row['blockers'])
        rows.append(row)
    return sorted(rows, key=lambda row: row['number'])


def hold_words(row):
    if row['unread']:
        return f'#{row["number"]}: its comments could not be read'
    if not row['blockers']:
        return f'#{row["number"]}: names no issue or PR, so the sweep cannot judge it'
    named = ', '.join(f'#{b["number"]} {b["state"]}' for b in row['blockers'])
    more = ', and on something that is no number, which the sweep cannot judge' if row['other'] else ''
    return f'#{row["number"]}: held on {named}{more} (said {row["said_at"][:10]})'


def designs_on_trackers(issues, comments):
    """Rule 19 (#5696): open `tracker` issues that got a trusted **Design** comment in the comment window, as rows
    {number, title, at}. A design approved on a tracker has no issue of its own to build it, claim it or hold it to a
    real-use proof: prototype v3 of the Margins tab was approved on 2026-11-17 under tracker #3216 and built as drafts
    that nothing picked up for ten days. Reads nothing new: the comments are the sweep's 24-hour read."""
    trackers = {row['number']: row for row in issues if 'tracker' in row['labels']}
    found = {}
    for comment in comments:
        number = dial_gate.issue_number(comment)
        if number in trackers and DESIGN_COMMENT.search(comment.get('body') or ''):
            found[number] = {'number': number, 'title': trackers[number]['title'], 'at': comment['created_at']}
    return sorted(found.values(), key=lambda row: row['number'])


def needs_triage(issues):
    """Rule 7: an open issue without exactly one `area:` label, or without a state (a state label, or the Later
    milestone). The milestone itself says nothing, because most triaged issues keep none (#3885). Issues awaiting a
    collaborator's review (OUTSIDE_LABEL) are listed apart. Oldest first: REST returns newest first."""
    def untriaged(row):
        areas = [label for label in row['labels'] if label.startswith(AREA_PREFIX)]
        return len(areas) != 1 or no_state(row)
    return sorted((row for row in issues if OUTSIDE_LABEL not in row['labels'] and untriaged(row)),
                  key=lambda row: (row['created_at'], row['number']))


def unchecked_cards(issues):
    """Rule 13: cards for the owner that don't say where their facts came from. Scripts' own notices aren't cards."""
    def checked(row):
        return any(CHECKED_LINE.search(text or '') for text in [row['body']] + [c.get('body') for c in row['comments']])
    return [row for row in issues if 'needs-owner' in row['labels'] and not row['by_bot']
            and row['created_at'] >= CARD_RULE_FROM and not checked(row)]


def design_backlog(issues, recent, now, wait=DESIGN_WAIT, quiet=DESIGN_QUIET):
    """Rule 14 (#3866): {'waiting': rows whose `needs-design` label is older than `wait` with no Design comment among
    the newest three, oldest label first; 'designed': rows that have a Design comment but still carry the label;
    'quiet': True when no design pass stopped within `quiet` (None when the repo-wide comment read was incomplete)}.
    A row with no labelled event on record counts from its filing date."""
    import design_queue   # noqa: E402  (scripts/: the same Design-comment test the pass and its picker use)
    waiting, designed = [], []
    try:
        by_hand = set(design_queue.load_queue()['hold'])   # issues a person is designing; the pass leaves them alone
    except (OSError, ValueError, KeyError):
        by_hand = set()
    for row in issues:
        if NEEDS_DESIGN not in row['labels'] or row['number'] in by_hand:
            continue
        since = row.get('design_since')   # #4343: a Design older than the newest label is history
        if any(design_queue.is_design_comment(c) and (not since or c['createdAt'] >= since) for c in row['comments']):
            designed.append(row)
            continue
        since = row.get('design_since') or row['created_at']
        if (not set(row['labels']) & DESIGN_HELD and row['milestone'] != PARKED_MILESTONE and since
                and now - when(since) >= wait):
            waiting.append(dict(row, design_since=since))
    waiting.sort(key=lambda row: (row['design_since'], row['number']))
    quiet_now = None
    if recent is not None:
        quiet_now = not any(DESIGN_STOP.search(c.get('body') or '') and now - when(c['created_at']) < quiet
                            for c in recent)
    return {'waiting': waiting, 'designed': designed, 'quiet': quiet_now}


def drift(api, now, pulls, skip=(), recent=None):
    """Rules 9 to 14. Each part is None when its read failed, so a failure reads as unreadable, never as clean.
    `recent` is the last day's trusted repo comments (None when that read was incomplete), for rule 14."""
    out = {'merged_open': None, 'reverts': None, 'reverts_unchecked': [], 'holds': None,
           'unchecked_cards': None, 'design': None, 'errors': []}
    try:
        issues = open_issues(api)
    except (sm_status.GitHubError, KeyError, TypeError) as error:
        issues = None
        out['errors'].append(f'open issues: {error}')
    if issues is not None:
        out['unchecked_cards'] = unchecked_cards(issues)
        out['design'] = design_backlog(issues, recent, now)
    if issues is not None and pulls is not None:
        out['merged_open'] = merged_but_open(pulls, issues, skip)
    if pulls is not None:
        try:
            out['reverts'], out['reverts_unchecked'] = unnoted_reverts(api, pulls, now, [DRIFT_READ_CAP])
        except (sm_status.GitHubError, KeyError, TypeError) as error:
            out['errors'].append(f'reverts: {error}')
    if issues is not None:
        try:
            out['holds'] = stale_holds(api, issues, pulls or [])
        except (sm_status.GitHubError, KeyError, TypeError) as error:
            out['errors'].append(f'holds: {error}')
    if pulls is None:
        out['errors'].append('the merged-PR read failed')
    return out


def schedule_gaps(api, now, workflows=None, slots=None):
    """Rule 15 (#4937): the backstopped workflows whose newest counted run (the backstop's own `pick`) is older than
    SCHEDULE_GAP intervals, as rows {workflow, interval, minutes, event}; minutes is None when there is no run at all.
    Raises GitHubError when a read fails, so a failure is unreadable, never clean.
    A fixed-slot workflow (backstop.SLOTS, #5154) is a gap when its newest slot is SCHEDULE_GAP hours past with no run
    since; its row has `slot` ("HH:MM") and interval None. With `workflows` given, slots are off unless `slots` is."""
    if workflows is None and slots is None:
        workflows, slots = backstop.WORKFLOWS, backstop.SLOTS
    workflows, slots = workflows or {}, slots or {}
    gaps = []
    for workflow in dict.fromkeys([*workflows, *slots]):
        runs = (api.get(f'actions/workflows/{workflow}/runs?per_page=30') or {}).get('workflow_runs') or []
        run = backstop.pick(workflow, runs)
        minutes = None if run is None else int((now - when(run['created_at'])).total_seconds() // 60)
        interval = workflows.get(workflow)
        missed = slots.get(workflow) and backstop.missed_slot(now, slots[workflow], run,
                                                              grace=SCHEDULE_GAP * backstop.SLOT_GRACE)
        if (interval and (minutes is None or minutes >= SCHEDULE_GAP * interval)) or missed:
            gaps.append({'workflow': workflow, 'interval': interval, 'minutes': minutes,
                         'event': run and run.get('event'), 'slot': missed and f'{missed:%H:%M}'})
    return gaps


STARTUP_STREAK = 3          # rule 22: this many runs in a row on one event, all `startup_failure`
STARTUP_WINDOW = dt.timedelta(hours=24)


def startup_failures(api, now):
    """Rule 22 (#6453): workflows whose last STARTUP_STREAK runs on one event all ended `startup_failure`, the newest
    inside STARTUP_WINDOW, as rows {workflow, event, count, newest}; count is the day's startup failures for that pair.
    A workflow that stopped failing, or stopped being started on that event (a trigger removed), drops off after a day.
    Raises GitHubError when a read fails, so a failure is unreadable, never clean."""
    since = (now - STARTUP_WINDOW).strftime('%Y-%m-%dT%H:%M:%SZ')
    query = urllib.parse.urlencode({'status': 'startup_failure', 'created': f'>={since}', 'per_page': 100})
    failed = (api.get(f'actions/runs?{query}') or {}).get('workflow_runs') or []
    pairs = {}
    for run in failed:
        path = run.get('path') or ''
        if not path.startswith('.github/workflows/'):
            continue
        key = (path.rsplit('/', 1)[1].split('@')[0], run.get('event'))
        row = pairs.setdefault(key, {'workflow': key[0], 'event': key[1], 'count': 0, 'newest': run['created_at']})
        row['count'] += 1
        row['newest'] = max(row['newest'], run['created_at'])
    rows = []
    for (workflow, event), row in sorted(pairs.items()):
        if row['count'] < STARTUP_STREAK:
            continue
        query = urllib.parse.urlencode({'event': event, 'per_page': STARTUP_STREAK})
        last = (api.get(f'actions/workflows/{workflow}/runs?{query}') or {}).get('workflow_runs') or []
        if len(last) >= STARTUP_STREAK and all(r.get('conclusion') == 'startup_failure' for r in last[:STARTUP_STREAK]):
            rows.append(row)
    return rows


def stalled_prs(api, now, trunk=None):
    """Rule 16: open PRs nobody is moving, as rows {number, title, base, kind, committed_at, labels, named, own,
    trackers, closed, unknown}. Kinds, each by its head commit's age: `draft` (STALL_QUIET), `kept-draft` (a "do not
    merge" draft, KEPT_QUIET: a proof someone has to run), `dropped` (`needs-fix`: the merge queue removed it,
    STALL_QUIET), `off-main` (into another base, which nothing merges, STALL_QUIET) and `unarmed` (into the trunk with no
    `automerge`, KEPT_QUIET). committed_at is None when the commit couldn't be read (unknown is not fresh).
    `own` is the first issue the body names (real_use_proof.named_issues: Closes or Part of, outside code and quotes) that is open and not a `tracker`;
    `unknown` is True when an issue it names couldn't be read, so no issue is filed for it. Raises GitHubError when
    the PR list can't be read."""
    trunk = trunk or trunk_branch()
    rows, issues = [], {}

    def issue_of(number):
        if number not in issues:
            try:
                found = api.get(f'issues/{number}') or {}
                issues[number] = {'state': found.get('state'), 'pull': 'pull_request' in found,
                                  'labels': [label['name'] for label in found.get('labels') or []]}
            except sm_status.GitHubError:
                issues[number] = None
        return issues[number]

    for pull in api.pages('pulls?state=open&per_page=100'):
        labels = [label['name'] for label in pull.get('labels') or []]
        base = (pull.get('base') or {}).get('ref') or '?'
        title = pull.get('title') or ''
        if pull.get('draft'):
            kind, quiet = ('kept-draft', KEPT_QUIET) if KEEP_DRAFT.search(title) else ('draft', STALL_QUIET)
        elif base != trunk:
            kind, quiet = 'off-main', STALL_QUIET
        elif DROPPED_LABEL in labels:
            kind, quiet = 'dropped', STALL_QUIET
        elif 'automerge' not in labels and not set(labels) & UNARMED_ON_PURPOSE:
            kind, quiet = 'unarmed', KEPT_QUIET
        else:
            continue
        sha = (pull.get('head') or {}).get('sha') or ''
        committed = None
        if sha:
            try:
                info = api.get(f'commits/{sha}') or {}
                committed = ((info.get('commit') or {}).get('committer') or {}).get('date')
            except sm_status.GitHubError:
                committed = None
        if committed and now - when(committed) < quiet:
            continue
        named = real_use_proof.named_issues(pull.get('body') or '', pull['number'], getattr(api, 'repo', ''))
        own, trackers, closed, unknown = None, [], [], False
        for number in named:
            found = issue_of(number)
            if found is None:
                unknown = True
            elif found['pull']:
                continue        # `Part of #<PR>` names a PR, not a work item
            elif 'tracker' in found['labels']:
                trackers.append(number)
            elif found['state'] != 'open':
                closed.append(number)
            elif own is None:
                own = number
        # Only the body is read, never the PR's commits: for a PR into another base GitHub lists main's commits too,
        # which name unrelated issues, and a typo in a commit can't be edited away (audit of #5703). A commit naming
        # its own issue can mean one duplicate filing, which the filed issue's thread closes.
        # Open issues that link to the PR, listed for whoever takes the filed issue: one may already carry the work
        # (#5658 for #4496). Never a reason to skip filing: GitHub links every plain mention, and telling a follow-up
        # from a successor by its wording drew two audit findings on #5703, so a thread decides, not a regex.
        mentioned = []
        if own is None and not unknown:
            try:
                for event in api.pages(f'issues/{pull["number"]}/timeline?per_page=100'):
                    source = (event.get('source') or {}).get('issue') or {}
                    if (event.get('event') == 'cross-referenced' and source.get('state') == 'open'
                            and 'pull_request' not in source
                            and 'tracker' not in {label.get('name') for label in source.get('labels') or []}):
                        mentioned.append(source.get('number'))
            except sm_status.GitHubError:
                pass        # only a hint for the filed issue; its absence never stops or changes the filing
        rows.append({'number': pull['number'], 'title': title, 'base': base, 'kind': kind, 'committed_at': committed,
                     'mentioned': sorted(set(mentioned)),
                     'sha': sha, 'trusted': comment_trust.trusted(pull),
                     'labels': labels, 'body': pull.get('body') or '', 'named': named, 'own': own,
                     'trackers': trackers, 'closed': closed, 'unknown': unknown,
                     'named_labels': {n: issues[n]['labels'] for n in named if issues.get(n)}})
    return rows


def release(api, issue, why, now, window=STALE_AFTER):
    """Release one stale claim. Re-reads the issue's comments first; returns what happened, never raises."""
    number = issue['number']
    try:
        since = (now - window).strftime('%Y-%m-%dT%H:%M:%SZ')
        if api.pages(f'issues/{number}/comments?since={since}'):
            return 'skipped: a comment arrived while the sweep ran'
        current = api.get(f'issues/{number}')
        names = {label['name'] for label in current.get('labels', [])}
        if current.get('state') != 'open' or 'in-progress' not in names:
            return 'skipped: no longer an open in-progress issue'
        # in-progress comes off last, so a failed step leaves the claim in place for the next sweep to retry
        merged = issue.get('merged_pr')
        if not names & HOLD_LABELS:
            api.post(f'issues/{number}/labels', {'labels': ['ready', PROOF_LABEL] if merged else ['ready']})
        api.post(f'issues/{number}/comments',
                 {'body': release_note({'labels': sorted(names), 'merged_pr': merged}, why, window)})
        api.delete(f'issues/{number}/labels/{urllib.parse.quote("in-progress", safe="")}')
        return 'released'
    except sm_status.GitHubError as error:
        return f'error: {error}'


def unblock(api, row):
    """Rule 18's one write: `ready` (or `needs-design` for a stale Design) on an issue whose blockers are done. Re-reads
    the issue first; the label goes on before the comment, so a failed step is retried, never duplicated."""
    number = row['number']
    try:
        current = api.get(f'issues/{number}')
        names = {label['name'] for label in current.get('labels', [])}
        if row.get('held'):
            return f'skipped: {row["held"]}'
        if current.get('state') != 'open' or names & ({'ready', CLAIMED} | UNBLOCK_HOLD):
            return 'skipped: the issue changed while the sweep ran'
        if row.get('old'):
            return 'skipped: its blockers finished over 30 days ago, so triage decides, not the sweep'
        owner_ask = OWNER_ASKED in names
        label = NEEDS_DESIGN if row['recheck'] and not owner_ask else 'ready'
        api.post(f'issues/{number}/labels', {'labels': [label]})
        if 'blocked' in names:
            api.delete(f'issues/{number}/labels/blocked')
        done = '; '.join(f'#{b["number"]}: {b["how"]}' for b in row['blockers'])
        why = (f'Its newest Design comment ({row["design_at"][:10]}) is older than the work it waited on '
               f'(finished {row["finished_at"][:10]}), so a design pass re-checks it before anyone builds. '
               'Check what changed since, and the issues filed meanwhile in the same area.' if label == NEEDS_DESIGN
               else 'It is the owner\'s own ask, so the thread that takes it re-checks its Design against what changed '
               'and posts a new **Design** comment before building (rule 21).' if row['recheck']
               else 'Nothing else holds it.')
        api.post(f'issues/{number}/comments', {'body': f'{UNBLOCKED_MARK}\n**Unblocked by scripts/sm_sweep.py.** Every '
                 f'"blocked by" issue is done ({done}). Set `{label}`. {why}'})
        return f'set {label}'
    except sm_status.GitHubError as error:
        return f'error: {error}'


def free_owner_ask(api, row):
    """Rule 21's write: take `needs-design` off an owner ask and add `ready` unless another state holds it. Re-reads the
    issue first; labels go on before the comment, and the comment is posted once (marker), so a rerun repeats nothing."""
    number = row['number']
    try:
        current = api.get(f'issues/{number}')
        names = {label['name'] for label in current.get('labels', [])}
        if current.get('state') != 'open' or OWNER_ASKED not in names or NEEDS_DESIGN not in names:
            return 'skipped: the issue changed while the sweep ran'
        others = (names - {NEEDS_DESIGN}) & (STATE_LABELS | HOLD_LABELS)
        blocked = (current.get('issue_dependencies_summary') or {}).get('blocked_by', 0)
        parked = (current.get('milestone') or {}).get('title') == PARKED_MILESTONE
        added = not others and not blocked and not parked
        if added:      # `ready` goes on first, so a failed step never leaves the issue with no state
            api.post(f'issues/{number}/labels', {'labels': ['ready']})
        api.delete(f'issues/{number}/labels/{NEEDS_DESIGN}')
        if not any(OWNER_DESIGN_MARK in (c.get('body') or '') for c in api.pages(f'issues/{number}/comments')):
            held = ('Set `ready`.' if added else 'Left its other state as it is (' +
                    (', '.join(f'`{n}`' for n in sorted(others)) or
                     ('the Later milestone' if parked else 'an open "blocked by" link')) + ').')
            api.post(f'issues/{number}/comments', {'body': f'{OWNER_DESIGN_MARK}\n**Owner ask: design happens in the build '
                     f'thread (scripts/sm_sweep.py rule 21).** Removed `{NEEDS_DESIGN}`. {held} The owner\'s own asks '
                     'never wait for a separate design pass, because twice that pass stopped running and his asks sat '
                     'for days (#6026, #5838). The thread that takes this issue runs `ops/claude/design-pass-brief.md` '
                     'itself first: it posts the **Design** comment here, with its mockups, then builds that Design in '
                     'the same PR. A choice only the owner can make still goes to him as a **Decision for Cole**.'})
        return 'set ready' if added else 'removed needs-design'
    except sm_status.GitHubError as error:
        return f'error: {error}'


def flag_queueless(api, rows, now):
    """Rule 17's write: one comment on each of the first QUEUELESS_COMMENT_CAP issues with no queue state that has
    not had it yet. Never labels anything: a missing state is a decision for the triage, and the comment says so."""
    posted = 0
    try:
        for row in rows:
            if posted >= QUEUELESS_COMMENT_CAP:
                break
            if not (any(label in row['labels'] for label in PRIORITY_LABELS)
                    or now - when(row['created_at']) < FRESH):
                continue      # an old backlog issue is listed every run; commenting on 40 of them would be noise
            if any(QUEUELESS_MARK in (c.get('body') or '') for c in api.pages(f'issues/{row["number"]}/comments')):
                continue
            api.post(f'issues/{row["number"]}/comments', {'body': f'{QUEUELESS_MARK}\n**No queue state.** This issue has '
                     'none of `ready`, a GitHub "blocked by" link to an open issue, `needs-owner`, `needs-design`, '
                     '`deferred`, `agent-verify`, `validate-by-use`, `tracker` or the Later milestone, so no thread or '
                     'sweep will pick it up. Triage: complete it and add `ready` (file-issue skill), or give it its '
                     'real state. A hold is a "blocked by" link, not a sentence in a comment; the sweep adds `ready` '
                     'when the last blocker is done.'})
            posted += 1
        return f'commented on {posted}'
    except sm_status.GitHubError as error:
        return f'error: {error}'

STALL_WHY = {
    'draft': 'is a draft',
    'kept-draft': 'is a "do not merge" draft (a proof someone has to run, then close)',
    'dropped': 'was dropped from the merge queue (`needs-fix`)',
    'off-main': 'is stacked on another branch, so nothing ever merges it',
    'unarmed': 'is into the trunk but was never armed',
}


def stalled_detail(row, now):
    """Rule 16's line for one stalled PR: what stalls it, and what makes a thread pick it up."""
    quiet = (f'no commit for {ago(now, when(row["committed_at"]))}' if row['committed_at']
             else 'its head commit could not be read')
    head = f'#{row["number"]} {row["title"][:60]} (into `{row["base"]}`) {STALL_WHY[row["kind"]]}, {quiet}'
    if row['own']:
        todo = (f'its own issue #{row["own"]} owns the work: make sure #{row["own"]} is `ready` (or claimed by a live '
                'thread), not held on this PR')
    elif STALLED_PART_OF in row['body']:
        todo = ('rule 16 filed an issue for it earlier and that issue is closed: close the PR with a line saying why, '
                'or name the issue that now carries its work')
    elif not row['trusted']:
        todo = 'it is an outside contributor\'s PR, so no issue is filed from its text: a collaborator reads it and decides'
    elif row['unknown']:
        todo = 'an issue it names, or its links, could not be read, so no issue is filed this run'
    else:
        names = ('it names only ' + ', '.join(f'#{n}' for n in row['trackers'] + row['closed']) +
                 (' (trackers or closed issues)') if row['trackers'] or row['closed'] else 'it names no issue')
        todo = (f'{names}, so no thread can claim it: --apply files an issue to finish or close it (up to '
                f'{STALLED_FILE_CAP} a run)')
        if row.get('mentioned'):
            todo += ('; open issue(s) ' + ', '.join(f'#{n}' for n in row['mentioned']) + ' link to it, and the filed '
                     'issue asks its thread to check them for a duplicate first')
    if row['base'] != trunk_branch():
        todo += '; the work reaches `main` in one PR into `main` (AGENTS.md, "Branches")'
    return f'{head}: {todo}.'


def stalled_issue(row, files):
    """The labels and body of the issue rule 16 files for a stalled PR with no issue of its own (#5696)."""
    number = row['number']
    named = row['named_labels']
    areas = [label for n in row['trackers'] + row['closed'] for label in named.get(n, []) if label.startswith(AREA_PREFIX)]
    listener = any(path.startswith(APP_AREA_PATHS) for path in files)
    area = areas[0] if len(set(areas)) == 1 else ('area: housekeeping' if listener else 'area: groundwork')
    labels = [area, 'ready']
    mac = any(SHARING_APP_PATH.search(path) for path in files) or any('where:mac' in named.get(n, []) for n in named)
    if mac:
        labels.append('where:mac')
    quiet = row['committed_at'][:10] if row['committed_at'] else 'unknown (the head commit could not be read)'
    names = ', '.join(f'#{n}' + (' (tracker)' if n in row['trackers'] else ' (closed)' if n in row['closed'] else '')
                      for n in row['named']) or 'none'
    superseded = (f' Every issue it names is closed ({", ".join(f"#{n}" for n in row["closed"])}), so it may be '
                  'superseded: check that first.' if row['closed'] and not row['trackers'] else '')
    linked = ''
    if row.get('mentioned'):
        refs = ', '.join(f'#{n}' for n in row['mentioned'])
        linked = (f'\n0. First read {refs}, which link to the PR. If one already carries its work, add `Part of '
                  '#<that issue>` to the PR body and close this issue as a duplicate, naming it.')
    proof = ('\n4. A `**Real-use proof**` of the real link, file or screen, run start to finish, is on this issue or '
             'the PR, unless the PR is closed unmerged (docs/workstreams/real-use-proof.md).'
             if area != 'area: groundwork' else '')
    body = f"""{STALLED_MARK}
## Outcome
PR #{number} ("{row['title']}") either reaches `main` finished, tested and armed, or is closed with a line saying why, so its work stops sitting where no thread or rule picks it up.

## Evidence
`scripts/sm_sweep.py` rule 16 found PR #{number} stalled: it {STALL_WHY[row['kind']]}. Into `{row['base']}`; last commit {quiet}; labels: {', '.join(row['labels']) or 'none'}. Issues its body names: {names}. Threads claim issues, not PRs, so until this issue existed nothing could pick the PR up (the Margins tab draft #4496 sat ten days this way, #5696).{superseded}
Files it changes: {len(files)}{' (' + ', '.join(files[:8]) + ('…' if len(files) > 8 else '') + ')' if files else ''}.

## Done when{linked}
1. Decided from the PR and its comments, with the reason on this issue: finish it, or close it (superseded by a named PR or issue, abandoned, or a proof that ran).
2. If finished: one PR into `main` carries its commits (branch from `main` and bring them over, or retarget the PR to `main`), says `Closes #<this issue>` (or `Part of` while proof is owed), passes its checks and is armed (thread-workflow skill). A failing report on the PR is fixed, not re-requested.
3. If closed: the PR is closed with a comment naming why, and any part worth keeping has its own issue.{proof}

## Must not break
Whatever the PR touches: the journeys in docs/journeys.md, packets, the database and the owner's Library. A "do not merge" proof PR is closed, never merged.
"""
    title = f'Finish or close stalled PR #{number}: {row["title"]}'
    return (title if len(title) <= 120 else title[:119] + '…'), labels, body


def fileable(row):
    """Whether rule 16 may file an issue for this stalled PR: no open issue of its own in its body, nothing
    unreadable, not already filed for (its body carries the mark even after that issue closed: a closed filing was a
    decision, not a gap), and opened by one of ours, since an outsider's text never becomes a `ready` issue (#1822)."""
    return (not row['own'] and not row['unknown'] and row['trusted']
            and STALLED_PART_OF not in row['body'])


def file_stalled(api, row):
    """Rule 16's write (#5696): file the issue a stalled PR with no issue of its own needs, then name it in the PR's
    body (`Part of #M`) and comment on the PR. Re-reads the PR first and does nothing if it changed, already names an
    open issue, or carries this rule's mark, so a run never files twice. Never raises."""
    number = row['number']
    try:
        current = api.get(f'pulls/{number}')
        if current.get('state') != 'open' or (current.get('head') or {}).get('sha') != row['sha']:
            return 'skipped: the PR changed while the sweep ran'
        body = current.get('body') or ''
        if STALLED_PART_OF in body or set(real_use_proof.named_issues(body, number, getattr(api, 'repo', ''))) - set(row['named']):
            return 'skipped: the PR already names another issue'
        if any(STALLED_MARK in (c.get('body') or '') for c in api.pages(f'issues/{number}/comments')):
            return 'skipped: rule 16 already filed for it'
        files = [f['filename'] for f in api.pages(f'pulls/{number}/files')]
        title, labels, text = stalled_issue(row, files)
        made = api.post('issues', {'title': title, 'body': text, 'labels': labels})
        filed = made.get('number')
        if not filed:
            return 'error: GitHub returned no issue number'
        api.post(f'issues/{number}/comments', {'body': f'{STALLED_MARK}\n**Filed #{filed}** so a thread can claim this '
                 f'PR\'s work: it {STALL_WHY[row["kind"]]} and named no open issue of its own (`scripts/sm_sweep.py` '
                 'rule 16, #5696). Finish it into `main` or close it with a reason, on that issue.\n\n---\n'
                 '_Generated by [Claude Code](https://claude.ai/code)_'})
        api.patch(f'pulls/{number}', {'body': body.rstrip() + f'\n\nPart of #{filed} ({STALLED_PART_OF})'})
        return f'filed #{filed} ({", ".join(labels)})'
    except sm_status.GitHubError as error:
        return f'error: {error}'


# ---- Collecting the facts ---------------------------------------------------------------------------------

def collect(api, now, snapshot=None, ops_api=None):
    """Read everything the sweep needs. Raises GitHubError when a read the whole sweep depends on fails. ops_api reads
    the owner's private repo for rule 20; a saved snapshot already carries what it read."""
    iso = lambda moment: moment.strftime('%Y-%m-%dT%H:%M:%SZ')
    snapshot = snapshot or (sm_status.snapshot(api, now, ops_api=ops_api) if ops_api else sm_status.snapshot(api, now))
    dial_body = api.get(f'issues/{DIAL_ISSUE}').get('body') or ''
    dial = dial_gate.parse_dial(dial_body)
    dial['codex_threads'] = codex_slots(dial_body)
    status_comments = comment_trust.trusted_only(
        api.pages(f'issues/{DIAL_ISSUE}/comments?since={iso(now - dt.timedelta(hours=3))}'))
    tick_comments = comment_trust.trusted_only(api.pages(f'issues/{TICK_ISSUE}/comments?since={iso(now - USAGE_WINDOW)}'))
    usage = dial_gate.parse_usage(tick_comments)

    comments_complete = True
    try:
        comments = comment_trust.trusted_only(
            api.pages(f'issues/comments?since={iso(now - COMMENT_WINDOW)}&sort=created&direction=asc', limit=60))
    except sm_status.GitHubError:
        comments, comments_complete = [], False
    try:
        events = api.pages('events', limit=3, partial=True)
    except sm_status.GitHubError:
        events = []
    claimed = api.pages('issues?state=open&labels=in-progress')
    try:
        tapping = api.pages('issues?state=open&labels=needs-owner-tap')
    except sm_status.GitHubError:
        tapping = []

    def branch_date(branch):
        try:
            return dial_gate.branch_commit(api.get, branch)
        except (sm_status.GitHubError, KeyError, TypeError):
            return None    # gather_claim reads it again and reports the claim unreadable

    threads = dial_gate.parse_threads(comments, events, now, dial_gate.held_issues(claimed + tapping), branch_date)

    last_comment, desk_seen = {}, None
    for comment in comments:
        number = dial_gate.issue_number(comment)
        if number is not None:
            # an edited comment is a sign of life too (the pre-write re-check reads by update time)
            last_comment[number] = max(last_comment.get(number, ''), comment['created_at'],
                                       comment.get('updated_at') or '')
        if sm_status.is_desk_report(comment) or (number == DESK_ISSUE and
                                                 sm_status.comment_user(comment) != sm_status.LANE_BOT):
            desk_seen = max(desk_seen or '', comment['created_at'])

    def listing(label):
        found = api.pages(f'issues?state=open&labels={urllib.parse.quote(label)}')
        return [issue_row(i) for i in found if 'pull_request' not in i]
    ready, in_progress = listing('ready'), [issue_row(i) for i in claimed if 'pull_request' not in i]
    try:    # every open issue, however old: the daily triage once looked only at new ones. REST, not the GraphQL scan
        # rules 9 to 13 use, because GraphQL is not available from a Claude Code cloud session and rule 7 must work there
        open_rows = [issue_row(i) for i in api.pages('issues?state=open') if 'pull_request' not in i]
    except sm_status.GitHubError:
        open_rows = None
    untriaged = outside = None    # outside: opened by someone we don't trust, left for a collaborator (#1822)
    if open_rows is not None:
        untriaged = needs_triage(open_rows)
        outside = [row for row in open_rows if OUTSIDE_LABEL in row['labels']]

    active = [t for t in dial_gate.of_provider(threads) if t['state'] == 'active']
    codex_active = [t for t in dial_gate.of_provider(threads, 'codex') if t['state'] == 'active']
    ctx = {'last_comment': last_comment, 'comments_complete': comments_complete,
           'pr_for_issue': {n: row['number'] for row in snapshot['prs']
                            for n in (row.get('issues') or ([row['issue']] if row.get('issue') else []))},
           'prs_for_issue': prs_by_issue(snapshot['prs']),
           'thread_for_issue': {n: t['title'] for t in active + codex_active for n in t['issues']},
           'claim_branch': {t['issues'][-1]: t['branch'] for t in threads if t['issues'] and t['branch']}}
    ctx['now'] = now
    ctx['proved'] = proof_reader(api)
    trunk_pulls, pulls = None, None
    try:
        trunk_pulls = closed_pulls(api, trunk_branch(), MERGED_PR_PAGES)
        pulls = list(trunk_pulls)
        if trunk_branch() != FROZEN_BASE:
            pulls += closed_pulls(api, FROZEN_BASE, NEXT_PR_PAGES)
    except sm_status.GitHubError:
        pass    # trunk_pulls stays as read; pulls stays None, so rules 9 and 10 report unreadable
    merged = merged_fixes(trunk_pulls, ready, ctx)
    drifted = drift(api, now, pulls, skip={row['number'] for row in merged or []} | ctx.get('check_owed', set()),
                    recent=comments if comments_complete else None)
    if drifted.get('design') is None and open_rows is not None:
        # Rule 14 from the REST listing when the GraphQL scan is refused (every cloud session): without it the
        # design-idle alarm was silent in every cloud dispatch, and no design pass ran after 2026-12-11 (rule 21).
        # The listing has no comments or label times, so an issue counts from its filing date and a Design comment
        # left under a `needs-design` label reads as still waiting.
        drifted['design'] = dict(design_backlog([dict(row, comments=[]) for row in open_rows
                                                 if OWNER_ASKED not in row['labels']],   # rule 21 moves those
                                                comments if comments_complete else None, now), rest=True)
    try:
        gaps = schedule_gaps(api, now)
    except (sm_status.GitHubError, KeyError, TypeError, ValueError):
        gaps = None
    try:
        startups = startup_failures(api, now)
    except (sm_status.GitHubError, KeyError, TypeError, ValueError):
        startups = None
    try:
        drafts = stalled_prs(api, now)
    except (sm_status.GitHubError, KeyError, TypeError, ValueError):
        drafts = None
    landed = merged_work(trunk_pulls, api) or {}
    claims = []
    for issue in in_progress:
        evidence = gather_claim(api, issue['number'], now, ctx)
        state, why, last = claim_state(evidence, now)
        # Only a PR merged since this claim began says its work landed: an older slice may be why it was claimed.
        since_claim = landed.get(issue['number']) if state == 'stale' else None   # only a release reads it
        if since_claim and not (evidence.get('label_since') and since_claim['merged_at'] >= evidence['label_since']):
            since_claim = None
        claims.append(dict(issue, state=state, why=why, last_seen=last, merged_pr=since_claim))
    designs = None                # rule 19; None means the issue listing or the comment read was incomplete
    if open_rows is not None and comments_complete:
        designs = designs_on_trackers(open_rows, comments)
    owner_design = owner_asks_in_design(open_rows) if open_rows is not None else None   # rule 21
    holds = blocked_holds(api, open_rows) if open_rows is not None else None   # rule 23
    queue_less = free = None      # rules 17 and 18; None means the issue listing (or the dependencies read) failed
    if open_rows is not None:
        queue_less = queueless(open_rows)
        try:
            built_by = {n: row['number'] for row in snapshot['prs'] if not row.get('draft')
                        for n in (row['builds'] if 'builds' in row else row.get('closes') or [])}
            free = unblocked(api, open_rows, landed, now, built_by)
        except (sm_status.GitHubError, KeyError, TypeError) as error:
            free = None

    return {'now': now, 'snapshot': snapshot, 'dial': dial, 'dial_now': dial_now(status_comments), 'usage': usage,
            'tick': latest_tick(tick_comments), 'ready': ready, 'in_progress': claims, 'untriaged': untriaged, 'outside': outside, 'merged_fixes': merged, 'drift': drifted,
            'claude_active': [t['title'] for t in active], 'codex_active': [t['title'] for t in codex_active],
            'desk_seen': desk_seen, 'comments_complete': comments_complete, 'schedule_gaps': gaps,
            'startup_failures': startups,
            'stalled_prs': drafts, 'tracker_designs': designs, 'queueless': queue_less, 'unblocked': free,
            'owner_design': owner_design, 'blocked_holds': holds}


# ---- Deciding what to do ----------------------------------------------------------------------------------------

def slots(facts):
    dial, usage = facts['dial'], facts['usage']
    allowed, active = dial['threads'], len(facts['claude_active'])
    held = None
    if dial['mode'] == 'off' or allowed == 0:
        held = 'the Dial is Off'
    elif dial_gate.breaker_holds(dial, usage):   # not under Cloud max, which ignores usage
        held = 'HALT (usage breaker)'
    elif (facts['dial_now'] or '').startswith(('Holding', 'Off', 'Paced, but')):
        held = f'the Dial gate says: {facts["dial_now"]}'
    return {'mode': dial['mode'], 'claude_allowed': allowed, 'claude_active': active,
            'claude_free': 0 if held else max(0, allowed - active), 'held': held,
            'codex_allowed': dial['codex_threads'], 'codex_active': len(facts['codex_active'])}


def decide(facts, window=STALE_AFTER):
    """The action list, from the facts alone. Each action: rule, severity, detail, issues, prs."""
    now, actions = facts['now'], []

    def act(rule, severity, detail, issues=(), prs=(), **extra):
        actions.append(dict({'rule': rule, 'severity': severity, 'detail': detail, 'issues': list(issues),
                             'prs': list(prs)}, **extra))

    slot = slots(facts)
    claims = facts['in_progress']
    live = [c for c in claims if c['state'] != 'stale']
    ready = startable(facts['ready'], live)

    if dial_gate.breaker_holds(facts['dial'], facts['usage']):
        act('halt', RED, 'HALT (usage breaker): start nothing, and tell running threads to finish their commit, '
            'push, post their stop note and stop.')

    tick = facts['tick']
    if tick is None or now - when(tick['at']) > TICK_STALE:
        act('mac-tick-stale', LOOK, ('no Mac tick on #337 in 12 hours' if tick is None
                                     else f'the latest Mac tick is {ago(now, when(tick["at"]))} old') +
            ': the Mac may be offline, so the usage breaker and the Mac queue can\'t be read.')

    cloud = [i for i in ready if 'where:mac' not in i['labels']]
    if slot['claude_free'] and cloud:
        take = cloud[:slot['claude_free']]
        act('free-slots', LOOK, f'{slot["claude_free"]} Claude slot(s) free ({slot["claude_active"]} of '
            f'{slot["claude_allowed"]} active, Dial {slot["mode"]}): start a thread on ' +
            ', '.join(f'#{i["number"]} {i["title"][:50]}' for i in take) +
            f' ({len(cloud)} cloud-eligible ready)', issues=[i['number'] for i in take])
    elif slot['claude_free'] and not cloud:
        act('free-slots', LOOK, f'{slot["claude_free"]} Claude slot(s) free but no cloud-eligible ready issue.')

    mac_ready = [i for i in ready if 'where:mac' in i['labels']]
    mac_busy = [c for c in live if 'where:mac' in c['labels']]
    finisher = (tick or {}).get('finisher_idle_minutes')
    if finisher is not None and finisher < FINISHER_BUSY:
        mac_busy.append({'number': 0})     # the Mac finisher is working a hand-off
    if mac_ready and not mac_busy:
        act('mac-idle', LOOK, f'the Mac is idle with {len(mac_ready)} Mac-only ready issue(s) ' +
            ', '.join(f'#{i["number"]}' for i in mac_ready[:6]) + ('…' if len(mac_ready) > 6 else '') +
            ': no `where:mac` issue is in progress. ' + ('A Claude slot is free for a Mac thread.' if slot['claude_free']
                                                         else f'No Claude slot is free ({slot["held"] or "all busy"}).'),
            issues=[i['number'] for i in mac_ready[:6]])

    untriaged = facts.get('untriaged') or []
    if untriaged:
        oldest = min(untriaged, key=lambda row: row['created_at'])
        act('untriaged', LOOK, f'{len(untriaged)} open issue(s) lack exactly one `area:` label or a state label (oldest '
            f'#{oldest["number"]}, filed {oldest["created_at"][:10]}): the daily triage must label every one, not only the '
            'issues filed since its last run (owner overlay, Current focus: areas are labels).',
            issues=[row['number'] for row in untriaged[:10]])

    nowhere = facts.get('queueless') or []
    if nowhere:
        act('queueless', RED, f'{len(nowhere)} open issue(s) have NO queue state, so nothing will ever pick them up: ' +
            ', '.join(f'#{row["number"]}' for row in nowhere) + '. Each needs `ready` (complete it per the file-issue '
            'skill), or its real state: a GitHub blocked-by link for a hold, `needs-owner`, `needs-design`, `deferred`, '
            'or `later`. A comment that says why is not a state (#4709, #5474, 2026-12-01).',
            issues=[row['number'] for row in nowhere], rows=nowhere)
    asks = facts.get('owner_design')
    if asks:
        act('owner-ask-design', RED, f'{len(asks)} of the owner\'s own asks wait behind `needs-design`: ' +
            ', '.join(f'#{row["number"]} (since {row["created_at"][:10]})' for row in asks) + '. His asks never wait '
            'for a separate design pass (2026-12-18, #6026, #5838): --apply removes `needs-design` and adds `ready`, and '
            'the thread that takes each one designs it first (ops/claude/design-pass-brief.md), then builds it.',
            issues=[row['number'] for row in asks], rows=asks)
    elif 'owner_design' in facts and asks is None:
        act('owner-ask-unreadable', LOOK, 'rule 21 could not read the open issues, so an owner ask held in '
            '`needs-design` would not show.')
    if facts.get('queueless') is not None and facts.get('unblocked') is None:
        act('unblock-unreadable', LOOK, 'rule 18 could not read the blocked-by links, so a finished blocker would not '
            'show: an issue may be waiting on work that is done.')
    held = [row for row in facts.get('unblocked') or [] if row.get('held')]
    if held:
        act('unblocked-held', LOOK, 'every blocker is done, but already taken, so no label changes: ' +
            '; '.join(f'#{row["number"]} {row["held"]}' for row in held) + '.',
            issues=[row['number'] for row in held])
    for row in facts.get('unblocked') or []:
        if row.get('held'):
            continue
        done = ', '.join(f'#{b["number"]} ({b["how"]})' for b in row['blockers'])
        to = ('`needs-design`: its Design (' + row['design_at'][:10] + ') is older than the work it waited on, so '
              'a pass checks it first' if row['recheck'] else '`ready`')
        act('unblocked', LOOK, f'#{row["number"]} {row["title"][:60]}: every blocker is done ({done}); '
            f'set {to}', issues=[row['number']], unblock=row)

    holds = facts.get('blocked_holds')      # rule 23
    if 'blocked_holds' in facts and holds is None:
        act('blocked-unreadable', LOOK, 'rule 23 could not read the open issues, so a cleared `blocked` hold would not '
            'show.')
    fix = ('add the native "blocked by" link (an open issue) or give the issue its real state (`ready`, `needs-owner`, '
           '`needs-design`, `deferred`) and take `blocked` off; the sweep changes no label from a comment')
    for rule, rows, lead in (
            ('blocked-cleared', [r for r in holds or [] if r['cleared']],
             'whose named blockers are all closed or merged: check the hold is really over, then'),
            ('blocked-held', [r for r in holds or [] if not r['cleared']],
             'with no "blocked by" link still held or not judged: check each, and')):
        if rows:
            act(rule, LOOK, f'{len(rows)} `blocked` issue(s) {lead} {fix}. ' + '; '.join(map(hold_words, rows)) + '.',
                issues=[row['number'] for row in rows])

    outside = facts.get('outside') or []
    if outside:
        act('outside-issues', LOOK, f'{len(outside)} open issue(s) from outside the team wait for a collaborator to '
            f'read them and add `ready` by hand ({OUTSIDE_LABEL}); triage never does (#1822).',
            issues=[row['number'] for row in outside[:10]])

    for fix in facts.get('merged_fixes') or []:
        act('fix-merged', LOOK, f'#{fix["number"]} {fix["title"][:60]}: fix merged in #{fix["pr"]} on '
            f'{fix["merged_at"][:10]} and the issue is still `ready`; close it, keeping its other labels', issues=[fix['number']], fix=fix)

    gone = facts.get('drift') or {}
    for row in gone.get('merged_open') or []:
        act('merged-still-open', LOOK, f'#{row["number"]} {row["title"][:60]}: #{row["pr"]} says it closes it and merged '
            f'into `{row["base"]}` on {row["merged_at"][:10]}, but the issue is open; close it, keeping its validation '
            'labels (2026-10-22 call), or say on it why it stays open', issues=[row['number']], prs=[row['pr']])
    for row in gone.get('reverts') or []:
        act('revert-unnoted', LOOK, f'#{row["revert"]} reverted #{row["pr"]} on {row["merged_at"][:10]} and #{row["issue"]} '
            f'has no comment since that says so; note the revert (and any re-land) on #{row["issue"]}',
            issues=[row['issue']], prs=[row['revert'], row['pr']])
    if gone.get('reverts_unchecked'):
        act('revert-unchecked', LOOK, 'the read cap left these reverts unchecked: ' +
            ', '.join(f'#{r} of #{p}' for r, p in gone['reverts_unchecked']))
    for row in gone.get('holds') or []:
        why = (f'holds it on #{row["pr"]}, which merged into `{row["base"]}` on {row["merged_at"][:10]}' if row['pr']
               else f'waits on `{FROZEN_BASE}`, which is frozen since 2026-10-20')
        act('hold-lifted', LOOK, f'#{row["number"]} {row["title"][:60]}: its newest note ({row["said_at"][:10]}) {why}; '
            'check the code and close it or say what it waits on now', issues=[row['number']],
            prs=[row['pr']] if row['pr'] else [])
    cards = gone.get('unchecked_cards') or []
    if cards:
        act('unchecked-card', LOOK, f'{len(cards)} `needs-owner` issue(s) have no `Checked:` line (oldest #{cards[0]["number"]} '
            f'{cards[0]["title"][:60]}): check each fact (scripts/sm_live.py, docs/decisions.md), then add where it came from, '
            'or drop the ask if he has already answered (#3872)', issues=[row['number'] for row in cards[:10]])
    design = gone.get('design') or {}
    if design.get('waiting') and design.get('quiet') is not False:
        first = design['waiting'][0]
        quiet = ('no design pass has stopped in 24 hours' if design.get('quiet')
                 else 'the comment read was incomplete, so whether a pass ran is unknown')
        if design.get('rest'):
            quiet += ' (read over REST: ages count from filing, Design comments unread)'

        act('design-idle', LOOK, f'{len(design["waiting"])} `needs-design` issue(s) have waited over '
            f'{DESIGN_WAIT.days} days for a Design comment (oldest #{first["number"]}, labelled '
            f'{first["design_since"][:10]}) and {quiet}: no design pass is running. Run '
            '`scripts/design_queue.py --cloud` and start one cloud thread on its batch (dispatch skill, step 4); '
            'if none prints, read the Mac worker log (ops/claude/README.md) (#3866).',
            issues=[row['number'] for row in design['waiting'][:10]])
    if design.get('designed'):
        act('design-unlabelled', LOOK, f'{len(design["designed"])} issue(s) have a Design comment but still carry '
            '`needs-design`: swap it for `ready` unless something else holds it (#3866).',
            issues=[row['number'] for row in design['designed'][:10]])
    if gone.get('errors'):
        act('drift-unreadable', LOOK, 'rules 9 to 11, 13 and 14 could not read everything, so missing findings are not a clean '
            'bill: ' + '; '.join(gone['errors']))

    for claim in claims:
        if claim['state'] == 'stale':
            merged = claim.get('merged_pr')
            to = (f'release to `ready` + `{PROOF_LABEL}` (code merged in #{merged["pr"]})' if merged
                  else 'release to `ready`')
            act('stale-claim', LOOK, f'#{claim["number"]} {claim["title"][:60]}: {claim["why"]}; {to}',
                issues=[claim['number']], claim=claim)
        elif claim['state'] == 'unknown':
            act('claim-unreadable', LOOK, f'#{claim["number"]}: could not tell if the claim is stale ({claim["why"]}); '
                'not released', issues=[claim['number']])

    for row in facts['snapshot']['prs']:
        red = [f for f in row['flags'] if f['severity'] == RED]
        if row['armed'] and red:
            act('armed-red', RED, f'#{row["number"]} is armed but red on {row["head7"]}: ' +
                '; '.join(f'{f["code"]}: {f["detail"]}' for f in red), prs=[row['number']])

    waiting = [row for row in facts['snapshot']['prs']
               if row.get('t4_waiting') and now - when(row['t4_waiting']['at']) >= T4_WAIT]
    desk_running = bool(facts['desk_seen']) and now - when(facts['desk_seen']) < DESK_QUIET
    # a GO older than the desk's last sign has been acted on
    go = bool(tick and tick['test_desk'] == 'GO' and not (facts['desk_seen'] and facts['desk_seen'] > tick['at']))
    if (waiting or go) and not desk_running:
        why = [f'/lane T4 on #{row["number"]} waiting {ago(now, when(row["t4_waiting"]["at"]))}' for row in waiting]
        if go:
            why.append('the Mac tick says Test Desk: GO')
        seen = (f'last Test Desk sign {ago(now, when(facts["desk_seen"]))} ago' if facts['desk_seen']
                else 'no Test Desk sign in 24 hours')
        act('start-desk', LOOK, f'start a managed Test Desk (work list: scripts/desk-batch.py): {"; ".join(why)}; {seen}.',
            prs=[row['number'] for row in waiting])

    for row in facts['snapshot']['prs']:
        mac = row.get('mac')
        if mac and mac['since'] and not mac['finisher_active_at'] and now - when(mac['since']) >= FINISHER_WAIT:
            act('needs-mac-stuck', LOOK, f'#{row["number"]} went to the Mac finisher {ago(now, when(mac["since"]))} ago '
                'and has no finisher comment or commit since: ask the finisher\'s thread why it hasn\'t taken it '
                '(a pause explains an idle finisher, not a skipped PR).', prs=[row['number']])

    gaps = facts.get('schedule_gaps')
    if gaps:
        each = '; '.join(f'{g["workflow"]} ' + (f'last ran {g["minutes"]}m ago ({g["event"]})' if g['minutes'] is not None
                                                else 'has no run in its last 30')
                         + (f', due every {g["interval"]}m' if g.get('interval') else '')
                         + (f', missed its {g["slot"]} UTC slot' if g.get('slot') else '')
                         for g in gaps)
        act('schedule-gap', LOOK, f'{each}. GitHub\'s schedule dropped these and the VPS dispatch backstop did not start '
            'them: ask the Mac finisher\'s thread to read `journalctl -u sm-dispatch-backstop -n 20` on the VPS (a '
            'FAILED line names the cause; no lines means the timer is off). For the bridge and merge-stall, '
            'scripts/merge_outside_watch.py --apply dispatches them and tells the owner once (#6509); dispatch any other '
            'by hand meanwhile (#4866, #4937).', issues=[4866])

    startups = facts.get('startup_failures')      # rule 22
    if startups:
        each = '; '.join(f'{r["workflow"]} on `{r["event"]}`: {r["count"]} in 24 hours, newest {r["newest"]}'
                         for r in startups)
        act('startup-failure', RED, f'{each}. Every recent run of these ended `startup_failure`, so the job never '
            'started: GitHub refused the workflow before any step ran (a blocked event such as `pull_request_target` '
            'in a public repository, a bad `uses:`, a disabled action, or a YAML error). Open the newest run\'s page for '
            'GitHub\'s reason and file an issue (#6453).', issues=[6453])

    taps = facts['snapshot'].get('owner_taps')      # rule 20; absent from a snapshot saved before #5696
    if taps:
        waiting = taps['native'] + (taps['ops'] or [])
        if waiting:
            act('owner-tap', RED, f'{len(waiting)} PR(s) wait for Cole\'s merge tap, and he reads only the chat, never '
                'GitHub: ' + '; '.join(f'{w["repo"]} #{w["number"]} {w["title"][:50]}'
                                       + (f' ({w["age_days"]}d)' if w['age_days'] is not None else '') + f' {w["url"]}'
                                       for w in waiting) +
                '. Ask him in the project chat as a **Step for Cole** (the PR link, what it changes in one line, '
                'whether its checks and audit are clean, and the step: in spoken-margins-native he adds the `owner-tap` label or '
                'approves the current head (no merge button, #6832); in ops-private he taps Merge pull request). Once per '
                'PR per day: if the chat already asked today, don\'t repeat it. No agent merges these on his quoted words '
                '(owner, 2026-12-02, #5696).', prs=[w['number'] for w in waiting if w['repo'] == 'native'], taps=waiting)
        if taps['ops'] is None:
            act('owner-tap-unreadable', LOOK, f'rule 20 could not read the ops-private PRs ({taps["ops_error"] or "unknown"}), '
                'so a PR waiting for Cole\'s tap there would not show.')

    for row in facts.get('tracker_designs') or []:
        act('design-on-tracker', LOOK, f'#{row["number"]} {row["title"][:60]} is a `tracker` and got a Design comment '
            f'({row["at"][:10]}): file the issue that builds it the same day (file-issue skill: a listener area, so it '
            'closes only with real-use proof), move the Design there, and link it from the tracker. Work that hangs off a '
            'tracker has nothing for a thread to claim (#5696).', issues=[row['number']])

    over = linux_trial_action(facts.get('linux_trial'), now)
    if over:
        act('linux-trial-over', LOOK, over, issues=[facts['linux_trial']['issue']])

    stalled = facts.get('stalled_prs', [])     # collect always sets it; None means the read failed
    if stalled is None:
        act('stalled-unreadable', LOOK, 'rule 16 could not read the open PRs, so a stalled PR would not show.')
    for row in stalled or []:
        act('pr-stalled', LOOK, stalled_detail(row, now), prs=[row['number']],
            issues=[row['own']] if row['own'] else [], stalled=row)
    return actions, slot


def read_linux_trial(path=Path(__file__).resolve().parents[1] / 'LinuxApp' / 'trial.json'):
    """The Linux app check's trial (#7291), or None when there is none."""
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return None


def linux_trial_action(trial, now):
    """What to say once the Linux app check's trial is over (#7291), else None."""
    if not trial or now.date().isoformat() < trial['ends']:
        return None
    return (f'the Linux app check\'s trial ended {trial["ends"]}: start a thread to run `python3 LinuxApp/check.py --tally`, '
            f'post the verdict on #{trial["issue"]}, and then keep it (delete LinuxApp/trial.json), extend it once by two '
            'weeks, or delete LinuxApp/ and what README.md lists with it, by the issue\'s rules.')


def summary_line(slot, facts):
    codex = (f'; Codex {slot["codex_active"]} of {slot["codex_allowed"]} workers' if slot['codex_allowed'] else '')
    held = f' (not starting: {slot["held"]})' if slot['held'] else ''
    stale = sum(c['state'] == 'stale' for c in facts['in_progress'])
    return (f'Dial {slot["mode"]}: Claude {slot["claude_active"]} of {slot["claude_allowed"]} active, '
            f'{slot["claude_free"]} free{held}{codex}. Ready {len(facts["ready"])}, in progress '
            f'{len(facts["in_progress"])} ({stale} stale).')


def render(facts, actions, slot):
    lines = [f'Wake sweep {facts["now"].strftime("%Y-%m-%d %H:%MZ")}', summary_line(slot, facts)]
    if not actions:
        lines.append('Nothing to do.')
    for index, action in enumerate(actions, 1):
        applied = f' [{action["applied"]}]' if action.get('applied') else ''
        lines.append(f'{index}. {action["rule"].upper()}{" (!!)" if action["severity"] == RED else ""}: '
                     f'{action["detail"]}{applied}')
    if not facts['comments_complete']:
        lines.append('Note: the repo-wide comment read was incomplete, so no claim was judged stale.')
    return '\n'.join(lines)


def as_json(facts, actions, slot):
    return {'as_of': facts['now'].strftime('%Y-%m-%dT%H:%M:%SZ'), 'slots': slot, 'tick': facts['tick'],
            'dial_now': facts['dial_now'], 'counts': {'ready': len(facts['ready']), 'in_progress':
                                                      len(facts['in_progress'])},
            'actions': [{k: v for k, v in a.items() if k not in ('claim', 'fix', 'rows', 'unblock', 'stalled', 'taps')} for a in actions]}


def main(argv=None, api=None, now=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--apply', action='store_true', help='release stale claims, close ready issues whose fix merged, file issues for stalled PRs, flag queueless and unblocked issues, move owner asks out of needs-design (the only writes)')
    parser.add_argument('--json', action='store_true', help='print the actions as JSON')
    parser.add_argument('--status-json', metavar='FILE', help='a saved `sm_status.py --json` output; - is stdin')
    parser.add_argument('--repo', default=sm_status.REPO)
    args = parser.parse_args(argv)
    now = now or dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    try:
        injected = api is not None
        api = api or sm_status.GitHub(args.repo)
        saved = None
        if args.status_json:
            if args.status_json == '-':
                saved = json.load(sys.stdin)
            else:
                with open(args.status_json) as handle:
                    saved = json.load(handle)
        if args.apply and args.status_json and now - when(saved.get('as_of') or '1970-01-01T00:00:00Z') > SNAPSHOT_MAX_AGE:
            raise ValueError('--apply with --status-json needs a snapshot taken in the last 10 minutes: a stale one '
                             'cannot see PRs opened since, and their claims would look abandoned')
        ops_api = None if injected else sm_status.GitHub(sm_status.OPS_REPO)
        facts = collect(api, now, saved, ops_api)
        if not injected:
            facts['linux_trial'] = read_linux_trial()
        actions, slot = decide(facts)
        if args.apply:
            for action in actions:
                if action['rule'] == 'stale-claim':
                    action['applied'] = release(api, action['claim'], action['claim']['why'], now)
                elif action['rule'] == 'fix-merged':
                    action['applied'] = release_merged_fix(api, action['fix'], now)
                elif action['rule'] == 'unblocked':
                    action['applied'] = unblock(api, action['unblock'])
                elif action['rule'] == 'queueless':
                    action['applied'] = flag_queueless(api, action['rows'], now)
                elif action['rule'] == 'owner-ask-design':
                    done = [f'#{row["number"]}: {free_owner_ask(api, row)}' for row in action['rows']]
                    action['applied'] = '; '.join(done)
            filed = 0
            for action in sorted((a for a in actions if a['rule'] == 'pr-stalled' and fileable(a['stalled'])),
                                 key=lambda a: a['stalled']['committed_at'] or ''):
                if filed >= STALLED_FILE_CAP:
                    break
                action['applied'] = file_stalled(api, action['stalled'])
                filed += action['applied'].startswith('filed')
    except (sm_status.GitHubError, OSError, ValueError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 2
    print(json.dumps(as_json(facts, actions, slot), indent=2) if args.json else render(facts, actions, slot))
    return 0


if __name__ == '__main__':
    sys.exit(main())
