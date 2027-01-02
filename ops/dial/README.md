# Dial gate: Paced with the Mac asleep

The usage figure comes only from the Mac tick on #337, and threads run in the cloud without the Mac. So since #3518 a report that is out of date no longer stops the work by itself.

1. **A report under 3 hours old reads at face value**, as it always did. A Mac that is awake holds no earlier than before.
2. **An older report is charged for what ran since it (#4111).** The estimate adds 0.33 points an hour for the whole age (the idle rate), plus 0.55 points for each hour a Claude thread was active since the report, read from the claim and stop notes. Three threads running all the time add up to the old 2 points an hour. Any part of the age the gate could not read threads for (the repo's comment read hit its page cap) is charged at the full 2 points an hour, so missing data holds more, never less. Paced holds when the estimate reaches the hold line (stop line minus 3) or runs more than 10 points ahead of the trend, and the status comment says it is an estimate and shows the thread-hours it charged. Before #4111 the full 2 points an hour was charged for the whole age, so a gate that was holding (nothing running) still saw usage climb: on 2026-11-12 a 65% report 12 hours old read 90% while real usage was 66%.
3. **A report from before this week's reset** counts up from 0% at the reset.
4. **A newest Mac tick whose number can't be read** holds Paced until a readable one arrives, so a changed format can't pass an old, lower number off as current (#7053).
5. **No report in 8 days** holds. A `HALT (usage breaker: Claude)` holds until its `RESUMED`, including one from before the reset.
6. **An unanswered fire with no thread active** is retried after 30 minutes, then 1, 2 and 3 hours. With a thread active it waits 3 hours.

The Mac worker (`ops/claude/sm_claude_worker.py`) keeps the plain 3-hour hold: it runs on the Mac, so a stale report there means something is wrong.

**Re-measure the rates** (`IDLE_BURN`, `THREAD_BURN` and the 2-point `STALE_BURN` they must add up to with three threads) when the thread count or the plan changes. Read every `Claude N% used` (bold or plain) from #337 with its `created_at`, take the points gained over 6-hour and 12-hour spans inside one week, and look at the high end. The gaps where the Mac was off and the gate was holding read low (0.09 to 0.33 points an hour): that is the idle rate, and the top of it is `IDLE_BURN`. For `THREAD_BURN`, divide the busy-span gain, less the idle rate, by the thread-hours in that span.

**The sign it's wrong:** the first report after a long gap comes in above the estimate on the status comment's edit log for that time (GraphQL `userContentEdits` on the comment marked `dial-gate-status`).

# Usage breaker, per provider

The usage breaker stops work when a weekly allowance is running ahead of its line. Since 2026-10-09 (owner) it is decided **per provider**: a provider over its line halts only the work that runs on that provider. Claude over its line halts Claude threads, the Mac finisher, the SM integration run and the Dial gate's wake-ups. Codex over its line halts Codex tasks. Before this, either provider over its line halted both.

The thresholds, the stop line and the trend rule are unchanged. Only the scope of the halt changed.

## Cloud max ignores the breaker (2026-11-21)

Cloud max on the Dial means "ignore usage". The Mac tick's own rule (Claude use above the week's share gone plus 10) does not read the Dial, so on 2026-11-21, with Cloud max set for the week, the tick posted `HALT (usage breaker)` at 15% used and 4.9% of the week gone, and the coordinator, the Mac worker and the sweep stopped.

Every reader in this repository now asks `dial_gate.breaker_holds(dial, usage_info)` instead of reading `halted` alone: a Claude HALT holds under Paced and Off, and holds nothing under Cloud max. That covers the Mac worker (`pacing_hold`), `scripts/sm_sweep.py` (its slots and its `halt` action), the Dial gate's status line and `ops/away/away_check.py`. The Mac worker's disk and memory holds stay. Paced and Off are unchanged.

Not in this repository, so the owner or the Mac finisher applies it: the tick's rule in `sm-mac-tick/SKILL.md`, the coordinator's project instructions, and the finisher and integration prompts. Until they read the Dial, a HALT can still appear on #337 under Cloud max, and the coordinator's project-instruction rule will still obey it. The text below for the tick covers the first. Its Cloud max rule is on the Mac since 2026-11-22 (the 03:17Z tick on #337 posted `RESUMED (usage breaker: Claude)` and "breaker off: Cloud max"); the parser call, the Off rule and the Mode on every pace line still wait for a Mac thread to paste them (#4865).

The tick reads the Mode with this gate's own parser, `dial_gate.py --parse-dial`, which takes the #589 body on stdin and prints what the gate reads from it as JSON. So the tick and the gate can't disagree about the Mode. It posts a new Claude HALT only under Paced. Under Cloud max it posts a RESUMED if a HALT stood; under Off it posts no new Claude marker, since nothing wakes under Off anyway. Its pace line always names the Mode, so a reader can see why a HALT did or didn't appear.

## What lives where

1. **The decision** is made by the `SM Mac tick` scheduled task on the Mac (`~/.claude/scheduled-tasks/sm-mac-tick/SKILL.md`), outside this repository. It reads both providers' usage and posts the result on #337. The text below goes there.
2. **Claude-side readers** act on a Claude halt only: the Dial gate (`dial_gate.py`, deployed on the VPS), the coordinator's dispatch rule, the Mac finisher and the SM integration run (their prompts and the project instructions, outside this repository).
3. **Codex-side tasks** (the Codex worker, retired by #1195, unloaded by the owner on 2026-10-17 and deleted by #1853) never read the tick, so a Claude halt never stopped them. The worker holds on Codex's own stop line and trend. The audit (`sm_codex_audit.py`) is a Claude task since #1195, but it does not read the tick either: it is a merge gate and costs little, so a Claude halt does not pause it (a Default taken, veto on #1195).

## Marker format

The marker is `HALT (usage breaker: <providers>)` or `RESUMED (usage breaker: <providers>)`, with `Claude`, `Codex` or `Claude, Codex`. An unscoped `HALT (usage breaker)` is the old wording and means every provider.

- **The tick's advice line** names the halted providers and what each halt means:
  - `advice for dispatch: HALT (usage breaker: Codex): Codex tasks pause; Claude threads continue.`
  - `advice for dispatch: HALT (usage breaker: Claude): start no new Claude threads; Codex tasks continue.`
  - `advice for dispatch: HALT (usage breaker: Claude, Codex): start nothing.`
  - With no halt, no marker.
- **A change of state** gets its own comment, opening with `**HALT (usage breaker: <providers>)**` or `**RESUMED (usage breaker: <providers>)**` and one line of why. A halt stays until a RESUMED names that provider; a later tick without a marker does not clear it.

`dial_gate.py` reads these: a Claude halt holds Paced mode, a Codex-only halt changes nothing, and the status comment on #589 names the halted providers. It reads the scoped form on the advice line, and both forms when a comment opens with the marker, so the old wording on an advice line holds nothing until the tick is updated.

## Text for the Mac tick

In the usage-breaker step of `SKILL.md`, keep the test (U > E + 10, or U ≥ 90), its resume rule, the state file and the phone push as they are, and make the provider and Mode rules say the text below. In the tick's pace line (its status step), name the Mode as the text says.

```text
USAGE BREAKER, per provider. Apply the existing breaker test (the same thresholds and stop line) to Claude and to Codex separately, each against its own usage and its own share of the week gone. Never let one provider's result halt the other.
- First read the Mode on the Dial (#589) with the gate's parser: `cd ~/Documents/GitHub/spoken-margins-native && gh issue view 589 --json body -q .body | python3 <(git show origin/main:ops/dial/dial_gate.py) --parse-dial`. Its `mode` is `paced`, `cloud max` or `off`. If the command fails, use the "I read:" line of the comment marked `dial-gate-status` on #589, and say so in the pace line. The Mode is Claude's; Codex is tested as before whatever it says.
- Paced: test Claude as before.
- Cloud max: Claude is never in the halted set. Post `**RESUMED (usage breaker: Claude)** · Dial is Cloud max` if the last marker was a HALT, remove Claude's entry from the breaker state file, and say "breaker off: Cloud max" in the pace line.
- Off: post no new HALT or RESUMED for Claude; Claude keeps whatever state it had. Say "breaker idle: Dial is Off" in the pace line. A HALT left standing under Off holds nothing the Off Dial doesn't already hold; when the Dial goes back to Paced, the next tick tests Claude and posts RESUMED if it passes.
- Every pace line names the Mode it read, for example "Dial: Paced".
- Halted set = the providers that fail the test, with Claude placed by its Mode as above. Compare it with the last HALT or RESUMED marker on #337.
- If a provider joined the set, post `**HALT (usage breaker: <providers>)** · <provider> N% used, M% of its week gone.` as its own comment. If one left it, post `**RESUMED (usage breaker: <providers>)** · <why>`. Name only the providers that changed.
- The last line of every tick: `- advice for dispatch:` followed by `HALT (usage breaker: <providers>): <what pauses and what continues>` when the set is not empty, using the wording in ops/dial/README.md, otherwise the usual pacing advice.
- Claude halted: your own Claude work (SM integration run, Mac finisher) pauses. Codex halted: only Codex tasks pause; run the Claude work as usual.
```

## Text for the project instructions and the Claude loops

In the coordinator's project instructions, replace the `USAGE BREAKER (overrides everything)` paragraph with:

```text
USAGE BREAKER (per provider, overrides everything for Claude work)
Before starting any thread, read the latest Mac tick on #337. On HALT (usage breaker: Claude) or an unscoped HALT (usage breaker): start nothing, and tell running threads to finish their current commit, push, post their stop note, report in one line and stop. Resume only after a later RESUMED (usage breaker: Claude) or unscoped RESUMED. A HALT that names only Codex does not stop Claude threads, the Mac finisher or the Dial relay.
```

The Mac finisher's pause rule (`artifacts/finisher-prompt.md` on the Mac) and the SM integration run's prompt change the same way: pause for `HALT (usage breaker: Claude)` and an unscoped HALT, not for a Codex-only HALT.

## Apply it

1. Paste the tick text into `sm-mac-tick/SKILL.md` and the instruction text into the project instructions and the finisher and integration prompts.
2. Redeploy the Dial gate: `ops/dial/deploy.sh <ssh-host> --dry-run`, then `--enable`. With a normal (non-root) login the root steps run through `sudo` and ask for its password at the terminal, once per root step (#4848), so an unattended session can't deploy it.
3. The next tick on #337 should name the halted provider. Until the tick is updated, its old unscoped HALT still reads as every provider to anything that reads it.

## Tests

```zsh
python3 -m unittest discover -s ops/dial
```

`scripts/verify-tests.py --plan fast` runs them too, as the `ops-dial` step.
