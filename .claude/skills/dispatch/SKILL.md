---
name: dispatch
description: The Spoken Margins coordinator's hourly dispatch - what to do with lane reports, audits, merges, the Mac finisher and Test Desk batches on automerge PRs. Use only in the hourly dispatch scheduled task or when the coordinator is asked to run dispatch by hand.
---

# Hourly dispatch

Runs at 20 past each hour as a scheduled task in the project. If there is nothing to do, end without posting.

When a PR won't move, read [pipeline-notes.md](pipeline-notes.md): stuck-PR patterns and their fixes, scripts that need care, and the holds open at the time it was written.

## 0. Gates

1. Read the Dial on #589. Off, or Paced and Holding: start nothing. Paced: if the latest Mac tick on #337 says `HALT (usage breaker: Claude)` (or an unscoped `HALT (usage breaker)`) with no later `RESUMED`, start nothing and tell running threads to finish their commit, push, post their stop note and stop. Cloud max: the breaker does not stop dispatch.
2. Follow the latest "advice for dispatch" line on #337 for pacing, unless the Dial is Cloud max.
3. Run `python3 scripts/sm_sweep.py` and act on what it prints; `--apply` releases stale claims. It looks for free Claude slots, the Mac idle while `where:mac` ready issues exist (start a Mac thread), `in-progress` claims quiet for 6+ hours, armed PRs red on their head, T4 requests waiting over an hour with no desk running (start a Test Desk), `needs-mac` PRs untouched for an hour, and draft PRs (into any base) with no commit for 24 hours. A stalled draft goes to a free thread to finish, test and arm, or is closed with a line saying why; nobody else watches drafts, and an owner session that built one may be archived. Before any status line, run `python3 scripts/sm_status.py` and name what you checked.

4. **Resolve threads waiting on non-decisions (Cole, 2026-11-22).** List the project's threads in the `blocked` state. For each, read its last ask. It is a real wait only if it is a decision only the owner can make and the thread can't go on without it. If it is a phone check, a by-ear check, a Diagnostics export, an "after the next build" step, a check of merged work, or "keep working under a HALT?", then: make sure the issue carries an `**Owner check**` comment with the steps and `needs-owner` (write the comment yourself from the thread's ask if it didn't), then resolve the thread. Under Cloud max the answer to a HALT question is always "keep going": message the thread to continue if its PR isn't armed, else resolve it. Never message the owner about it.

   Read the thread's own last message, not only its PR's checks. A red check on a thread's PR very likely puts the thread in "Waiting on you" too (all three rows of Cole's sidebar on 2026-11-22 had one; inferred, not isolated), and `list_threads` state is not the sidebar's group, so don't clear a thread because that state says `done`. A change under #4986 makes a PR that only waits on its audit or the owner's tap leave `merge policy` pending instead of red; once it has merged, a red `merge policy` is a real hold or a fault, and until then it can be either. If the thread's last turn is a wake turn that ended on a comment about a check, a status, or a promise of its own next step ("until the limit clears", "waiting on the audit"), the system's summary reads that as needing input: message the thread to end on exactly `Nothing needed from Cole.`, and add the thread and what its last turn said to `/mnt/project-files/notes/waiting-state-findings-2026-11-22.md`. A thread that stays waiting after that, with a last turn ending on exactly that line, is evidence against the rules in [thread-workflow](../thread-workflow/SKILL.md) section 8: record it there too, and don't guess.

5. **Proof and parked issues (Cole, 2026-11-22).** Run `python3 scripts/real_use_proof.py --sweep --apply`: it reopens any listener-facing issue closed as completed without a `**Real-use proof**` on the issue or on the PR that closed it, and comments why. Then run `python3 scripts/real_use_proof.py --parked`: each open `bug` or `found-on-phone` issue it lists is parked on `needs-owner` with neither a `**Repro attempt**` nor an `**Owner check**`. Take `needs-owner` off with `python3 scripts/owner_card_guard.py --answered N --how "parked without a repro attempt; back to the queue"` (a label taken off by hand comes back within the hour, #5269), comment that a repro attempt comes first (thread-workflow skill, section 5), and put it back to `ready` if it has the five headings (else complete it). Report nothing to the owner unless a sweep read failed twice running.

## 1. Work through new lane reports and Codex audits on `automerge` PRs

1. **"Revert #N" PRs and `regression` issues first.**
2. **Lane fault** (no test ran, runner offline, INCONCLUSIVE for a lane reason): one rerun. For T3, dispatch `branch-t3` again with the same `tests` and `pr` (lane-request skill, section 3); for host tests, remove and re-add `automerge`. File a `ready,regression` lane issue only if it fails the same way again. "Fails on main too: not this PR" is not a lane fault: the runner has filed that test's issue, so don't rerun.
3. **The PR's own FAIL:** hand it to the Mac finisher (format in the [thread-workflow skill](../thread-workflow/SKILL.md), section 5). A conflict with `main`, a failing cloud test, confirmed audit findings or a finisher hand-back: give it to a free thread, else a fresh one.
   **One owner per audit-blocked PR (Cole, 2026-12-04, #5799).** Before you give audit findings to a thread, read the PR's commits and comments since the audited sha. If anyone pushed after that sha (often the Mac worker), or a finisher or Mac-worker comment claims the PR, start no thread: the re-audit of the new head decides. On 2026-12-04, two fix threads ("Fix audit findings on good parts" and "on revised drafts") found the Mac worker had already fixed every finding before they started.
4. **A clean Codex audit naming a held PR's head:** remove and re-add `automerge`.

## 2. Merged PRs

For each PR merged into `main`, on each issue it closes: remove `in-progress` and comment naming the PR. Close internal work (groundwork: model-split moves, test fixes, lane, pipeline or ops fixes) with `sm-gh close-issue` against the merged PR. **Never close a listener-facing issue (any area but groundwork) by hand until `python3 scripts/real_use_proof.py --issue N --pr M` exits 0** (M is the merged PR); a merged fix without proof stays open as `agent-verify` or `status: needs-human-validation` below, and any status line says "merged, not yet shown working", never "fixed" (docs/workstreams/real-use-proof.md).

For a listener-facing fix, don't add `status: needs-human-validation` by default. Pick one:

- `agent-verify` when an agent can show it working (host test, real file, Diagnostics). Dispatch it as verification work, one thread per issue, ahead of new feature work.
- `validate-by-use` when the owner will meet it in ordinary listening, and only once the work is merged. Comment "Owner check: none. Leave this off the owner's plans.", take it out of any release milestone, and close it when Diagnostics, or his use with no complaint, show it working.
- `status: needs-human-validation` only for ears, hands on the phone, or taste: audio, Bluetooth, Lock Screen, background, design.
- When unsure, `agent-verify`.

## 3. The Mac finisher and the Test Desk

1. **Finisher watchdog:** if the Mac finisher has done nothing for over 45 minutes and no pause applies (a HALT outside Cloud max, disk under 20 GB, Dial Off), message its thread to restart. If the Mac is offline, tell the owner once, with the steps to wake it.
2. **Stuck hand-offs:** any `needs-mac` PR with no finisher comment or commit an hour after its hand-off gets a direct question to the finisher's thread asking why it hasn't taken it, even while a pause is on. Ask the finisher before ever asking the owner.
3. **Test Desk batches:** if the latest Mac tick on #337 has a `- Test Desk: GO` line and no desk is running, start one managed desk on the work list it names. Start nothing during a Claude HALT in Paced or Off mode; Cloud max ignores it.

## 3a. An smserver deploy waiting for Approve (#5403)

List waiting runs: `gh api 'repos/Spoken-Margins/spoken-margins-native/actions/workflows/smserver-deploy.yml/runs?status=waiting' --jq '.workflow_runs[] | [.id, .head_sha[:7], .created_at, .html_url] | @tsv'` (one call; never call the `pending_deployments` endpoint, a hook refuses it). For each run waiting at "Review deployments", post one **Step for Cole** in the project chat, once per run and again only after 24 hours with no Approve:

1. What ships: the run's preview summary (the job summary of its `preview` job, or the comment on the merged PR). Put its plain-words lines first ("This changes the Maps spending cap" and the like), then the running and target commits and the server commits between them.
2. The steps: open the run link, tap **Review deployments**, tick `smserver-deploy`, tap **Approve and deploy** (or **Reject** if the preview looks wrong).
3. What it blocks: the merged server change going live (name its PR).

**No agent approves or rejects an smserver-deploy run** (Cole, 2026-11-29). Agents act as his login, so GitHub can't tell. When a newer run queues behind a waiting one, say so in the same Step: approving the older one deploys the older commit.

Cost and catch: one read of waiting runs an hour (seconds, no tokens beyond the check), and one chat Step per server merge. It catches a server deploy sitting unapproved, as deploy-web did all day on 2026-11-23 (#5255). Waste signal: Steps posted for runs he had already approved.

## 3b. PRs waiting for Cole's merge tap, and stalled PRs (#5696)

1. **`OWNER-TAP` (sweep rule 20).** Every PR waiting for his merge tap, in either repository: a non-draft PR into `main` touching an owner-tap path (`scripts/owner_tap_paths.py`: `.github/`, the merge rules and the scripts the workflows run) without `owner-tap`, and every open non-draft ops-private PR. He reads only the chat, so post one **Step for Cole** in the project chat for each, once per PR per day while it stays open: the full PR link, what it changes in one or two plain sentences, whether its checks and audit are clean, and the step (open the link, tap **Merge pull request**, or for a `main` PR add the `owner-tap` label). Search the project chat for an earlier ask today first. **No agent merges an ops-private PR, or taps for him, on his quoted words** (Cole, 2026-12-02: "I don't trust that agents won't end up quoting each other as me instead"). If the line says ops-private couldn't be read, say so in the Step rather than guessing it is empty.
2. **`PR-STALLED` (sweep rule 16).** `--apply` files an issue for a stalled PR that names no open issue of its own (up to three a run); the queue then picks it up. For a PR whose own issue is named, check that issue is `ready` or claimed by a live thread, not `blocked` on that same PR or held by a dead claim; fix its state. When open issues already link to the PR, the filed issue lists them and its thread checks them for a duplicate first.
3. **`DESIGN-ON-TRACKER` (rule 19).** File the build issue (file-issue skill, "An approved design gets its own issue") and link it from the tracker.

Cost and catch: no new reads beyond the sweep's own. It catches seven ops-private PRs and native #4441 that waited up to 19 days for a tap nobody asked for in the chat, and #4496, which sat ten days with no issue. Waste signal: Steps for PRs he had already merged, or filed issues that threads close as noise.

## 4. Fill free slots

**Design work first (2026-11-29).** Run `python3 scripts/design_queue.py --cloud`. If it prints a cloud batch, start one Opus thread on it (one thread counts against the Dial like any other) before taking ready issues, titled "Design <batch name>". Its first message: the batch's issue numbers, and "Follow `ops/claude/design-pass-brief.md`, including its section *A cloud thread's pass*." Only one design thread runs at a time: while any `needs-design` issue carries `in-progress` (a design thread's claim), `--cloud` prints none. Its stop note on the batch's first issue paces the batch like a Mac run (30 minutes, then two runs that designed nothing pass an issue over as stuck). The Mac worker reaches design only when no `where:mac` issue waits, and on 2026-11-28 that left 21 `needs-design` issues untouched for days; the cloud batch takes only issues labelled over 4 hours ago, so the Mac keeps the first hours.

**Flow review, twice a week (Cole, 2026-12-07, #5935).** Run `python3 scripts/flow_review.py --due`. When it prints `due: <use case>`, start one Opus thread before taking ready issues (it counts against the Dial like any other), titled "Flow review <use case>". Its first message: the use case, and "Follow `ops/claude/flow-review-brief.md`." `not due: ...` means start nothing for it. The run posts its record on tracker #5946 at its start, so the next dispatch sees it and starts no second one; it is due again 84 hours after a run begins. It ranks only the queue's tail: when you pick ready issues, take them in `python3 scripts/flow_review.py --queue` order, which keeps the head tiers of the project instructions as they are and orders the rest by the latest rankings, then oldest. When `python3 scripts/flow_review.py --waste` prints `WASTE`, comment it on #5935 once for the newest run it names (look for that run's link there first). Start no flow review while a design thread is running, and no design thread while a flow review is: one Opus design-side thread at a time.

**Small admin jobs stay in the dispatch session (Cole, 2026-12-04, #5799).** Every new thread pays about 104k tokens before its first step, so don't start a fresh Opus thread for a job that needs no code change. That covers re-arming a PR, routing a proof to the Test Desk, checking that a merged fix is still on `main`, a label or queue-state fix, closing a finished issue, or a design ruling on one or two numbers that a Design already frames. The warm Sonnet dispatch session does these in its own run. A job that needs a code change, a new Design or a real-use proof run still gets a thread.

Start threads from the ready queue up to the Dial's thread count, in the queue order in the project instructions, one thread per issue. The thread builds the whole issue in one PR and keeps it until that PR is armed, even when the issue or its Design comment plans several steps; two PRs only when a database or packet change must ship first, and then the same thread writes both (Cole, 2026-11-23, [thread-workflow skill](../thread-workflow/SKILL.md)). An issue whose `Part of #N` first PR merged while its thread still holds the claim is not stale and not free. SessionKit issues first; one `hot-file` thread at a time. If an issue's files likely overlap a running thread, say so in a comment and in the new thread's first message. Start nothing else unless the owner asks. Never report the queue empty while `ready` issues remain; name each stuck one and its real reason instead. When a thread reports "nothing left", check the ready list yourself and dispatch what it skipped.
