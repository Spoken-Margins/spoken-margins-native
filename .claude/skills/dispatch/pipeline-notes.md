# Dispatch notes: stuck PRs, scripts that need care, open holds

Written 2026-12-04 by the dispatch thread, from five days of hourly runs. Facts seen in practice; each names the PR or run where it happened. The dispatch skill says what to do each hour; this says what to do when a PR doesn't move.

## Cloud session limits

- GitHub reads and writes go through `gh api` (REST). GraphQL is refused, so `sm_sweep.py` rules 9 to 11, 13 and 14 always print `DRIFT-UNREADABLE`. That is not a clean bill and cannot be fixed from a cloud session.
- `repos/.../commits/<sha>/check-runs` needs the full 40-character SHA. A short SHA returns nothing and looks like "no checks".
- `sm_sweep.py --apply` can run past 100 seconds. Wrap it in `timeout 110` or run it in the background; the same goes for `real_use_proof.py --sweep --apply`.
- A cloud session has no tool to start a thread or to message the Mac finisher's thread (it takes no message from other threads). Name the issue to the coordinator instead.
- `owner-tap` is Cole's own label; no agent adds it. `priority` on a bot-filed regression issue is the bot's; leave it.

## Stuck-PR patterns and the fix

1. **No checks at all on the head** (#5687, 2026-12-03: no workflow run, no status, 6 hours "blocked"). The head commit started no workflows. Check `actions/runs?head_sha=<full sha>`; if empty, `PUT pulls/N/update-branch` with `expected_head_sha`. The new head runs everything.
2. **`merge-queue-label-bridge` `startup_failure`** on `pull_request_target` (every run since 2026-12-02 22:51Z; also `signoff-check`, `merge-queue-dequeued` and `testflight-request`). Cause (#6481): since 2026-12-02 GitHub blocks `pull_request_target` by default in public repositories with no Actions event policy; the cure is an owner-made policy (Settings > Actions > Policies, Restrict events) allowing it for the files `scripts/tests/test_pull_request_target_policy.py` lists. An `owner-tap` or `automerge` PR is then never queued. `workflow_dispatch` still works: `POST actions/workflows/merge-queue-label-bridge.yml/dispatches -f ref=main -f 'inputs[pr]=N'`. The log should say "queued (GitHub adds it once its required checks pass)"; merge-group runs (`event=merge_group`) then appear (#5672).
3. **A required check cancelled** (`compat`, workflow `shipped-build-compat`, hit its 15-minute limit on #5757). Take the run id from the check's `details_url` and `POST actions/runs/<id>/rerun-failed-jobs`. One rerun; a second failure is a real issue.
4. **A clean audit that merge policy reads as blocking.** The audit wrote "I found no blocking issues." and `lane_merge_rules.audit_blocker` wants "No blocking findings" (#5716, hit on #5703 and #5769). Re-run the audit: `POST actions/workflows/claude-audit.yml/dispatches -f ref=main -f 'inputs[pr]=N'`. The same call starts an audit that never ran on a head (#5757, 3 hours with none).
5. **Red on `test_main_thread_reads.test_the_committed_baseline_matches_the_code`, while the test passes on main** (#5778, #5772, #5719). The baseline is empty, so each PR's own new main-thread read fails it. The message says "First list contains N additional elements" and names the first read. The fix is to move the read off the main thread, not to edit the baseline.
6. **Conflict.** The conflict resolver swaps `automerge` for `conflict-resolver`. If its merge is hard it comments and sets `needs-mac` for the Mac finisher (#5747, #5767). Neither is then armed; the finisher or a thread merges `main` and fixes the audit findings.
7. **Audit blocks on departing from a Design** (#5780): needs a thread to restore the Design values or a newer Design comment (#5786 is about the audit ignoring Design updates).
8. **`needs-fix` PRs with a conflict and no owner** (#5656, #5559, #5407, #4441): the sweep lists them as PR-STALLED every hour. They need one triage thread for all of them (Cole's 2026-11-26 rule), not one thread each.

## Main T3

- A `Main T3 failed on <sha>` issue closes itself on the first green run. A bisect that prints "could not decide ... flaky" means the failing class passed alone on the same commit; no culprit, no revert.
- A culprit gets `Main T3 red: #N broke ...` (`ready`, `regression`). Several fixes in a row can be needed (#5728 took #5738 then #5744).
- #5672's `retry` job starts one more run after a runner fault, never after a real failure. A hung test aborts the suite early (65 passed of about 2,200 on 2026-12-04); #5779 keeps its spindump.
- On 2026-12-04 the failing test differed run to run and the suite went green without a fix: flaky tests, not a bad merge.

## Scripts and checks

- `real_use_proof.py --issue N --pr M` prints `proved` or `waived`; `--sweep --apply` reopens a closed listener-facing issue with no proof. A PR that only adds tests may say `Real-use proof waived` (#5748).
- `sm_sweep.py --apply` releases claims quiet for 6 hours to `ready` + `agent-verify` when the code merged. Its UNBLOCKED lines for #24 and #25 are noise: both are parked in the Later milestone.
- "Merging has stalled" issues come from `github-actions` with `needs-area` and show as QUEUELESS. They close when something merges and are not queue work: give them `tracker` and `area: groundwork`.
- To list merges since a time, list closed PRs by `merged_at` and read `Closes|Part of #N` from each body; a `Part of` issue stays open as `agent-verify` or `in-progress`.
- The `workflow` ids: main-t3 423153286, claude-audit 410409138.

## Holds open on 2026-12-04 12:20Z (check before repeating)

- `deploy-web` has waited on Cole's Approve since 2026-12-02 22:26Z: old run 46985062757 (`1e998df`), newer 47011241432 (`556d1d2`) queued behind it. Reject the old one, approve the newer. No agent approves or rejects it.
- #5670 and #5675 are red only on `merge policy` (real-use proof owed).
- #5785 (#5475, replaces #5767) and #5747 (#1799) are with the conflict resolver.
- #5523 is `needs-owner` (found on phone); #5780 is blocked on its Design audit.
- The agent-verify queue, in order: #5689, #5685, #5637, #5731, #5514, #5547. All `ready` and unclaimed.
