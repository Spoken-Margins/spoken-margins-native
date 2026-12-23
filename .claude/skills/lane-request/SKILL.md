---
name: lane-request
description: Pick the test tier for a Spoken Margins change and ask the Mac test lane for a T2–T5 run (app build, app-hosted XCTest, journeys) on a pushed commit, arm the PR and move on, and read a lane report when picking up a FAIL. Use before asking for any simulator or app test, before labelling a PR automerge, when picking up a lane FAIL, or when a command was blocked by the lane guard.
---

# Asking the test lane for a run

The contract is [docs/workstreams/test-lane.md](../../../docs/workstreams/test-lane.md): tiers, request format, report format. This skill is the how-to.

## 1. Pick the tier

Run the scope tool from your worktree:

```bash
scripts/test-scope.py
```

It compares your branch (uncommitted files included) with `origin/main`, prints the minimum tier, the reason for each file, and what to run. Use `--base <ref>` for another base, or `--files <paths>` for a list. If you think the tier should be higher, use the higher one and say why in the request.

## 2. Run what you can yourself

- **T1** (host tests): run only the commands the scope tool printed for the files you changed (Cole, 2026-11-23); the lane and the merge queue run the full suites, so don't run the whole `--plan fast` yourself. In a new worktree, run `scripts/setup-worktree.sh` once first; it links the main checkout's `.venv` and `node_modules`.
- **T2** (compile for simulator and device): Mac sessions run it themselves with `scripts/xcodebuild-lane` (the two commands in `AGENTS.md`). The wrapper waits for a Mac-wide build slot, so a queue message isn't an error. Cloud sessions can't build; ask the lane.
- **T3 and up** need a simulator. Only the Test Desk session may boot one. In any other session the lane guard hook blocks `simctl boot/install/launch`, `xcodebuild test`, `verify-tests.py --plan app|adapters|...`, and opening Simulator.app. Don't work around it; ask the lane.

## 3. Ask the lane

A PR doesn't need a T3 to merge: arm it per section 4, and ask for a T3 only when you want to see the app tests pass. It never holds the merge (#4572), and `main` gets a scheduled T3 (`main-t3`, #4573).

**T3 is a `branch-t3` dispatch now (#4839).** `lane.yml` is off, so a `/lane T3` comment gets no answer. Push the branch (a branch in this repository that contains `scripts/branch_t3.py`), then:

```bash
gh workflow run branch-t3.yml --ref main -f branch=<branch> -f tests='ClassA ClassB/testMethod' -f pr=<n>
```

A hosted Mac runs those classes (`scripts/test-scope.py` suggests them; empty runs both whole plans, about 80 minutes) and comments PASS, FAIL or a runner fault on PR `<n>` (the first run, 45250843509, took 32 minutes for six classes, longer if no hosted Mac is free). Without `pr` the result is only in the run's summary. A newer dispatch for the same branch replaces one still running. It sets no status and no `lane:queued` label is needed. The `/lane T3` format below stays for the record until the lane is deleted (`docs/workstreams/retire-mac-ci.md`, step 6); steps 1 to 3 below are for T4 and T5.

1. Push your branch. The lane tests the pushed commit, not your working tree, and merges the newest `main` in itself. Merge `origin/main` in first only if the PR conflicts with `main` (AGENTS.md, "Merge `main` into a branch only when you must").
2. On your draft PR into `main`, post the request exactly in the format from test-lane.md, then add the `lane:queued` label:

   ```bash
   gh pr comment <pr> --body-file <request.txt>
   gh pr edit <pr> --add-label lane:queued
   ```

   A T3 request, for example:

   ```text
   /lane T3
   commit: 1bc676d
   changed: the Library remembers each tab's navigation
   tests: ExperiencePresentationTests, Gate1AppModelWorkflowTests/testRestoresSelection
   watch for: tab switch resets the path
   not needed: T2 green on 1bc676d
   ```

   Keep it short.
   - For T3, put the app test classes or methods on their own `tests:` line. `scripts/test-scope.py` suggests them. The runner adds test-scope's classes for your diff anyway, so `tests:` only needs what those classes leave out.
   - For T4, `run:` names the journeys (`J1, J7`).
   - Use `scenario:` only for a one-off check, with numbered steps and what passing looks like.
   - `watch for:` names the specific risk.
   - `not needed:` lists what you already ran on this commit.
3. For T4/T5 on the Mac, you may also message the `test-desk` session as a doorbell ("lane request on PR #N"). The PR comment is always the real request.
   `scripts/desk-batch.py` collects the unanswered T4 requests into work lists for a desk ([test-lane.md](../../../docs/workstreams/test-lane.md), Batching T4 requests), so a T4 request needs a numbered `scenario:` (its steps size the batch).

**Who takes it.**
- **T2 and T3** go to the self-hosted runner. It starts within a minute or so of the label, or later if other PRs are queued. It tests your PR merged into `main`, on a temporary iOS 26.5 simulator for T3.
- **T4 and T5** go to the Test Desk.
- Ask for each tier in its own comment. The runner answers the newest T2/T3 request it hasn't reported on, and leaves `lane:queued` in place while a T4/T5 request is waiting.

**Newer pushes and repeats.**
- A newer push replaces a queued request: the lane tests only the newest commit.
- Asking again for the same commit, tier and tests after a PASS or FAIL gets a link to that report, not a rerun. After INCONCLUSIVE, asking again does run again.

## 4. Arm the PR, then move on

A PR is done when it's armed, and it holds the whole issue: one PR per issue, two only when a database or packet change must ship first (Cole, 2026-11-23; owner overlay `OWNER.md`, "How to work"). Never stop before that:

1. If you changed Swift, run `scripts/hot_file_ratchet.py` (5 seconds) after `git fetch origin main`. It is the lane's first check: if it says "Move N lines out of it, or ask the desk for the hot-file-ok label", move the lines out of `Gate1AppModel.swift` or `Gate1RootView.swift` into a focused type before you push. A lane FAIL on the ratchet costs a queue trip of hours (#2175). With `hot-file-ok` granted, set `SM_HOT_FILE_OK=1`.
2. Push. Merge `origin/main` in first only when the PR conflicts with `main`, or when it got no lane run because its branch was last pushed before the lane workflow changed on `main` (GitHub builds the run from the PR's merge ref, which it doesn't refresh when `main` moves, #221). The runner merges the newest `main` in itself, so don't merge it in just to refresh.
3. A T3 is optional and never holds the merge (#4572); `main` gets a scheduled T3 (#4573). If you want one anyway, dispatch `branch-t3` (section 3). For a T4, adding a label that's already on the PR triggers nothing, so if `lane:queued` was already there (a T4 waiting), remove it and add it again. The PR must target `main` from a branch in this repository.
   Optional, on the owner's Mac: when you are about to arm several app PRs that nobody compiled, `scripts/batch_compile_check.py <PR numbers>` compiles them together on `origin/main` in about three minutes and names any PR that breaks the build ([test-lane.md](../../../docs/workstreams/test-lane.md#before-arming-several-prs-nobody-compiled-the-batch-compile-check)). It is not required.
4. Add `automerge` once the issue's "Done when" holds; don't wait for a T3. The runner then runs the host tests and builds the diff needs, and runs again on every push while the label stays ([test-lane.md](../../../docs/workstreams/test-lane.md), Request format).
5. Post a short summary on the PR. A project thread then posts its stop note and ends. If a check or review event on the PR wakes the thread afterwards, that turn ends on exactly `Nothing needed from Cole.` whatever else it did ([thread-workflow skill](../thread-workflow/SKILL.md), section 8, #4986); the coordinator starts a fresh thread for the next issue ([thread-workflow skill](../thread-workflow/SKILL.md)). A session on the Mac takes the next Mac-only `ready` issue.

**Don't retry or wait.** Once armed, don't watch for the run to start, don't re-check after a few minutes, and don't set timers, reminders or check-ins on your own PRs. The runner merges on PASS. What happens otherwise is the project's hourly dispatcher's job:
- **FAIL on the PR's own code**, or a conflict with `main`: the dispatcher gives the fix to whoever is free.
- **Runner fault** (no run starts, the runner is offline, or INCONCLUSIVE because of the lane: no simulator, XCTest never connected, a failed boot, a crash flood, low disk): the dispatcher asks for one more run, and files an issue labelled `ready` and `regression` only if it fails the same way again.

A `branch-t3` runner fault is re-run by dispatching it again with the same `tests`, because re-adding `automerge` starts only the host tests and builds. A fault in those is re-run by removing and re-adding `automerge`. An identical T4 or T5 request for the same head and `main` commit that already has a PASS or FAIL report isn't run again; the lane links the earlier report. A `branch-t3` dispatch always runs.

## 5. Read a report (the dispatcher and fix-up threads)

The lane replies on the PR with `Lane report <id> — PASS | FAIL | INCONCLUSIVE`. The thread that armed the PR has moved on by then; this section is for the dispatcher and for the thread it gives a fix to.

- **INCONCLUSIVE is not a pass.** It means no simulator, XCTest never connected, a crash flood stopped the run, or `main` didn't merge into the head (the report names the files). The report says which. A merge conflict is the PR's to fix; the rest are runner faults. Its check stays green (only FAIL turns it red), so read the report, and don't treat it as a pass.
- **FAIL** names the step, what was expected, what was observed, and a local evidence path (`artifacts/lane/<id>/…` on the Mac). A fix-up thread fixes the first failure, pushes (the `automerge` label reruns the lane on every push), and the thread moves on. A T3 FAIL doesn't hold the merge; fix the failure it names like any other bug, and dispatch `branch-t3` again (section 3) only if you want to see it pass. A `branch-t3` result is a comment that opens `**branch-t3 passed**`, `**branch-t3 FAILED**` or `**branch-t3 did not finish**` (a runner fault) with the commit, and lists the failing tests and messages; its evidence is the run's `branch-t3-evidence` artifact.
- **Held for the audit.** The runner won't merge an audio, persistence, packet or lane diff, or app code (outside its test targets) whose PR says `Closes` or `Part of` an issue with a trusted **Design** comment (#5676), until the newest "Claude audit on `<sha7>`" (or older "Codex audit (Astra) on `<sha7>`") comment names the PR's head commit and its verdict line opens with "No blocking findings" (#441). Confirmed findings go to whoever is free, like a FAIL. A clean audit that lands after the automerge run finished needs one new run, because a comment starts none. The audit script (`ops/codex/sm_codex_audit.py`) starts it: it removes and re-adds `automerge` once per clean audit. Nobody else re-adds it for that audit (#521). The dispatcher re-arms only when the script has not: no `automerge` labeled event is newer than the audit comment. **An audit that blocks only on the PR description** (a missing "Cost and catch", `Closes #N` where it should say `Part of #N`) is cleared by fixing the description, never by a throwaway commit: the script audits the same head again on its next tick (up to two such re-audits per head). Comment `/claude audit` after the fix to ask for it explicitly (#1643). Details in `ops/codex/README.md`.
- **One re-arm, one run.** Before you remove and re-add `automerge` for any reason, read the PR's label events (`gh api repos/Spoken-Margins/spoken-margins-native/issues/<pr>/events`). If an `automerge` labeled event is newer than the head's newest lane report, a run is already queued: leave the label alone. A label change also wakes the PR's own thread, and a thread that re-arms on that wake starts a run nobody asked for (#521).
- **Re-arm only after a push (owner, 2026-11-24).** A PR that left the merge queue on a failure carries `needs-fix`. Remove it and add `automerge` again only after you push a commit that fixes the failure the notifier's comment names. Never re-arm the same commit: a merge group takes about 25 minutes to answer, and a re-arm within a minute of the failure can't have read it. On 2026-11-24 sessions re-armed #5207 twice that way, and every group built behind it failed again. If you believe the failure was a flaky test and not your code, say so on the PR with the run link and leave it for the coordinator; don't re-arm. A failure outside the PR (a setup step, a download) needs nothing from you: the notifier leaves `automerge` on and the bridge queues it again once. Since #5316, the bridge itself refuses a commit that failed twice in a group with nothing else in it.
- **Lane auto-revert (retired with the lane, #4769).** The lane runner used to revert a lane change followed by two runner faults and file a `ready` + `regression` issue to re-land it ("Lane auto-revert:" on #337; [docs/archive/test-lane-mac-lane.md](../../../docs/archive/test-lane-mac-lane.md)). Nothing does that now. A thread taking such an old issue starts from the two reports it names.
- **No run started.** Check the PR's base (`main`, from a branch in this repository), whether `main` has been merged in since the lane workflow last changed, and the runners: `gh api repos/Spoken-Margins/spoken-margins-native/actions/runners` should show `sm-lane-mac online`.
- **"not verified"** lists what the lane can't check (audible content, Lock Screen, Bluetooth). Those belong to the owner's T6 pass, so carry them into your milestone report.
