# Test lane: what tests a change, and where it runs

This page says which tests a change needs and where each kind runs today. Since 2026-11-20 nothing tests a PR on the owner's Mac: the PR's checks and the merge queue run on GitHub-hosted machines, the app tests run on `main` (`main-t3`) or on a branch by request (`branch-t3`), and the Mac keeps only the Test Desk's simulator runs and the build and host-test slots that local sessions share. The per-PR lane that used to run there (`lane.yml`, `scripts/lane-runner.py`, three self-hosted runners) is retired and deleted (#4693, #4769); [docs/archive/test-lane-mac-lane.md](../archive/test-lane-mac-lane.md) keeps the page as it described it.

## Tiers: test what the change could have broken

Pick the **lowest tier that exercises what the diff could break**, and run it once. A tier doesn't include the tiers below it unless the row says so.

| Tier | What runs | Where | Typical cost | Use it for |
| --- | --- | --- | --- | --- |
| **T0** | Nothing, or a doc/link check | anywhere | 0 | Docs, research notes, charters |
| **T1** | The tests for the touched module only: `swift test --filter <Suite>` for SessionKit, or the stream's own Python/Node/server suite | Your own machine; or Linux for `SessionKitCoreTests` (Core, Persistence, AI, EPUB, Feeds): `scripts/run-sessionkit-linux-tests.sh`, run on dispatch by `hosted-sessionkit-linux.yml`; per PR, `hosted-portable.yml` runs them on Linux too (#3529) | 1–3 min | Pure logic: parsers, ranking, packet merge, text cleanup, resolvers; the share-link and map-upload server and the research code with tests (`research/B4`, `B2`, `D3`, `C1/tools`) |
| **T2** | Compile the app for simulator **and** device (the two `xcodebuild` commands in `AGENTS.md`), no simulator boot | Your Mac (`scripts/xcodebuild-lane`, build semaphore); in the merge queue, `hosted app: build (no tests)` | 4–10 min | Any change to `App/`, `project.yml`, or a SessionKit public API |
| **T3** | Targeted app-hosted XCTest (`-only-testing:` the touched test classes) in the Test Runner simulator | Hosted Mac: `branch-t3` on request, `main-t3` on `main` | 5–15 min | App orchestration: model/coordinator wiring, persistence through the app |
| **T4** | Named journeys from `docs/journeys.md`, or a one-off scenario the request spells out, driven with real taps and screenshots | The Test Desk on the owner's Mac, from a `/lane T4` comment | 10–40 min each | A one-off scenario a PR asks for; the named journeys run in the integration run |
| **T5** | Full regression: `--plan fast`, `--plan app`, every journey | `main-t3` and the integration run | 1–3 h | The integration run on `main`'s merged tip (see Three test levels) |
| **T6** | Owner on the phone | owner | owner time | Audible content, Bluetooth, Lock Screen, background, thermal. Batched per TestFlight build |

**Three test levels** (owner's decision, 2026-09-29). These replace per-milestone T3 and T4 and "T5 once per candidate":

1. **Per PR:** the author builds both targets locally before pushing (`AGENTS.md`, layer 2), and the PR's checks and the merge queue run the host tests on hosted machines before merge (What runs where, below). No per-PR T3 and no per-PR app build (owner, 2026-11-18, #4572): the queue compiles the app once per merge group that touches it, and a `branch-t3` run is optional and never holds the merge.
2. **Per batch:** the scheduled `main-t3` run on `main`'s head (every 3 hours and before the owner's phone builds, #4573) compiles the merged app and runs both app test plans, and the integration run on `main`'s merged tip, which builds the merged app, so a compile break from combined PRs shows there within minutes: `--plan app` and a screen tour for the critics, and every journey on a library shaped like the owner's and upgraded from Build 29. The scripted journeys (below) do not run on a tip: they run when a phone build is cut and before an upload (owner, 2026-11-07, #3669). The standing Test Desk runs it on each new tip (Starting the Test Desk). A real failure is reverted first: the desk opens a "Revert #N" PR for the culprit merge and files a `ready` + `regression` issue to re-land the change. Persistence, migration, packet-format and lane changes aren't reverted; the desk reports those to the owner on #184.
3. **Per candidate:** the owner's phone. The latest green integration run is the candidate. His phone gets builds from TestFlight (`testflight-owner.yml`, twice a day, only a commit `main-t3` and `release-launch` passed; 2026-12-12, #6203); a side-load from the Mac is by hand only. [How a fix reaches the owner's phone](../device-validation.md#how-a-fix-reaches-the-owners-phone) has the steps and the wait. A `release-launch` part that GitHub never gives a Mac is asked for once more in the same run (#7089); the part that ran is not run again.

**Rules of thumb**

- A change you could describe in one sentence, in one module, with a test that fails without it, stops at **T1**, or **T2** if it touched the app.
- Most PRs stop at T1 or T2. A T3 on a PR is optional and never holds the merge (#4572); the app-hosted tests run on `main` in `main-t3`. T4 per PR only for a one-off scenario the PR needs. Journeys and full regression run on the merged tip, not per PR or per milestone.
- **Escalate one tier** for anything touching the audio session, players, playback state, persistence/migrations, or packet import/export. These are where Build 28 → co-op went wrong. Escalating means more host tests (the `merge policy` check also holds an audio, persistence, packet or lane diff for a clean audit), plus an optional `branch-t3` run when you want to see the app tests pass; that request never holds the merge, so the scheduled `main-t3` run is what catches an app-test break.
- **Never escalate to T5 on a stream branch.** Full regression runs on `main`'s merged tip, in the integration run.
- **A change to playback, capture, import, sharing, the Library read path or a background job names the device conditions it can meet** (locked, backgrounded, relaunched, store busy, offline, an audio route change, a web packet, a Live Activity up, hot, a burst, a very long source) and writes a host test for each, from [device-conditions.md](device-conditions.md) (#3899). Phone-found bugs with a device condition behind them were 49% of the 144 on file, and most rows already have a SessionKit seam. The page's "Listener history" rows (finished, first run, already heard, other item playing) are named the same way (#4102).
- A new regression test must be run once **without** the fix and seen to fail (`AGENTS.md`). That run counts as T1, not an extra tier.
- **A change to the pipeline's own cost** (a new step, tier rule or per-PR check) states its "Cost and catch" in the PR (`AGENTS.md`): cost per run, how often, what it catches with evidence, and the signal that would show it's waste. The audit blocks it without one.
- When unsure, run `scripts/test-scope.py`, which maps a diff to its minimum tier and suggested test filters. If the tool and your judgment disagree, take the higher tier and say why in the PR.
- **On-device transcription is not checked in the simulator (#1522).** `SpeechTranscriber.isAvailable` is false in the iOS Simulator and its supported-locale list is empty (Apple Developer Forums threads 802969 and 806765), so "Failed to initialize recognizer" there is the runtime, not the app, and not a permission problem. App tests fake the transcriber. The real one is checked on the host by `RealSpeechTranscriberTests` in SessionKitTests (it synthesizes a clip with `say` and expects the words back; it skips with a reason if the Mac has no speech model). Don't mark a simulator transcription stall a regression; sound quality on a real phone stays the owner's check.

## Scripted journeys

Scripted journeys are UI tests in `App/SpokenMarginsAppUITests/` that each follow one journey from `docs/journeys.md` (owner's decision, 2026-09-30, #445). Threads draft them, the Test Desk proves them, and they count only after probation.

- **Where they run.** Not on a tip (owner, 2026-11-07, #3669): the hosted integration run took about 67 of its roughly 110 plan minutes on them, and the gating journey's 8 FAILs in 30 days opened no revert. They run on the commit a phone build is cut from, on each owner TestFlight build and upload to testers (the `owner-testflight/*` and `testflight/*` tags), and on the commit the owner says to upload; never as a per-PR gate. **They run on a GitHub-hosted Mac, never on the owner's (owner, 2026-12-17, #4840):** `.github/workflows/hosted-journeys.yml`. `scripts/phone-build` asks for the run when it delivers a build (`sm_integration_run.py --journeys-request <sha>` dispatches that workflow). **An upload to outside testers waits for them (#7267):** `testflight-upload.yml`'s `journeys` job (`scripts/journeys_gate.py`) reads the bot's report for the commit it would archive, before anyone is asked to approve. A red gating journey refuses, naming the script and the report. With no result it starts a journeys run and waits. An INCONCLUSIVE run or a runner fault is not a FAIL and gets one re-run; a second one refuses, and starting the upload again starts afresh. The owner's own twice-daily build (`testflight-owner.yml`) is never held. For an upload made from the Mac, run `ops/testdesk/sm_integration_run.py --journeys --sha <archived commit>` before assigning the build; it asks the same workflow, waits for the report, exits 0 only on PASS, and reuses an earlier PASS or FAIL for that commit unless you add `--again` (a FAIL that looks like a flake). Either way the result is `Lane report scripted-journeys-<sha7>` on #184, which the phone plan's "Scripted journeys" line reads (the daily phone-plan tick reads #184 every 10 minutes while the plan still waits, and rewrites it when that report lands). Per PR, a script only has to compile: `scripts/test-scope.py` puts `App/SpokenMarginsAppUITests/` at T2 and never adds its classes to a T3 request.
- **Who writes them.** A new script is written only when a journey actually broke on the owner's phone (an issue labelled `found-on-phone` or `regression`), named with that issue in the PR; any other flow change only updates a script it breaks (owner, 2026-11-12). Of 17 "Red at two cuts" issues, about 14 were fixed by changing only the script and 2 found listener bugs, so a script that goes red twice with no app change behind it is waste: delete it rather than patch it again.
- **Probation.** `TestPlans/scripted-journeys.json` is the one list the integration run reads. A new or changed script goes under `probation` in the same PR. It runs and is reported, but can't turn the integration run red. Each script's passes and bad runs are counted from the scripted-journeys reports on #184 (one run per phone build or upload; the hosted run keeps no state file, #4840), and the report names the scripts that are due (`journeys due to move:`). A promotion needs no person (#7267): the workflow's `promote` job (`scripts/journeys_promotion_pr.py`) moves the script in the listing and asks for the PR, which the project's App opens and arms. A demotion is made by hand (`ops/testdesk/journey_promotion.py --from-reports --apply`, then a PR into main), because moving a red script back would let the next upload through on the failure that held the last one. A script moves to `gating` after two passing runs in a row, and back to `probation` after two bad runs in a row. **Two cuts at most (owner, 2026-11-09, #3881).** A probation script that is red at two cuts in a row must end before the cut after that: fix the app (its own issue), fix the script, or delete the test. Probation covers a script's first runs; it is not a place where red stays. The scripted-journeys report leads with two lines (#3881): `new red since the last cut (<previous cut>; merges since #…)` and `must end (…)`, which names every probation script red at two or more cuts running. The run files one `ready` issue for each script named that has no open one (#7165); an INCONCLUSIVE run files nothing. The counts come from the journeys lines of the reports on #184, so a re-run of one commit is not a second cut. `scripts/test_inventory.py` rejects an entry that names no real UI test or no journey.
- **Every UI test runs somewhere (#3342).** `scripts/test_inventory.py` (in `--plan fast`) fails when a UI test method is in neither `TestPlans/scripted-journeys.json` nor the `ScreenTour` plan, the two UI plans the integration run runs. The retired plans (`ui`, `smoke`, `release`) don't count. A test is listed under `probation` or deleted; the 2026-10-21 rule is that a test no job runs neither blocks nor catches anything.
- **A gating journey that fails at a build.** The report names every merge since the last scripted-journeys PASS and files one issue per failing journey, with that range as the suspect. Journeys that stalled are one issue between them, which says to re-run before bisecting: those that stopped at the shared playback start wait (`[start wait]` in the failure), or where XCTest timed out on a frozen app ("Timed out while evaluating UI query" and the like). Stalled simulators once filed ten over two cuts (#5849, #5869). It opens no revert and searches for no culprit: a build spans many merges, and journeys are not re-run. The phone plan marks the build's scripted journeys `fail`. At an upload to testers, a FAIL refuses the upload.
- **What they don't cover.** Audible content, the Lock Screen, Bluetooth, and anything that only looks wrong. Agent-driven journeys and the owner's phone keep those.
- **How this differs from the retired plans.** `--plan ui` and `release` ran a broad route suite as a gate and stay retired (`AGENTS.md`). Scripted journeys are one short script per journey, each earning its place on probation.

A week after the first script gates, the desk's daily hand-off on #184 counts two things: regressions a script caught that the owner would otherwise have found on the phone, and simulator crashes or flakes the scripts caused. If the scripts caught nothing, or cost more desk time than they saved, that is the sign this was a mistake.

## What runs where

- **A PR push.** `hosted-portable.yml` runs `hosted fast: scope` and `hosted fast: portable` (`--plan fast-portable` and the Linux SessionKitCoreTests) on hosted Linux; `hosted-web.yml` runs the web build and Playwright on a hosted Mac when the diff reaches `Web/`; `merge policy` checks the PR's rules (its issue, signoff, an audit for audio, persistence, packet and lane diffs, the owner's tap for the paths in `scripts/owner_tap_paths.py`, a real-use proof for `Closes #N` on a listener-facing issue). The Mac jobs are skipped on a push, which reports success. The header of `hosted-portable.yml` says which repository variables choose this and their values.
- **The merge queue (#4693).** The `automerge` label puts a PR in GitHub's merge queue (`merge-queue-label-bridge.yml`) at the bridge's next sweep, which the VPS backstop starts every 15 minutes; arming is not instant (#6453). Each merge group is `main` plus the PRs ahead of it plus this one; it runs the required checks again, and on hosted Macs also `hosted fast: Mac rest` and `hosted app: build (no tests)` when the diff reaches their inputs. In a group both only build (#5281): `Mac rest` compiles SessionKit and its test targets with the Mac's Swift, runs the shipped-build guards on every group and the shipped build's packet and database checks when the diff reaches them, and runs no other Mac tests. Those (SessionKitTests and SessionKitTraceTests with BlackHole, `--plan fast-mac-rest`) run on `main` in `main-slow.yml` (`--plan main-mac`), or on a branch when you dispatch `hosted-portable.yml` on it. The required list is `scripts/required_checks.py`, with a snapshot in `scripts/ci_model.py`. A green group merges; a red one drops its PR, and the next sweep's first step (`scripts/merge_queue_dequeued.py --sweep`, in `merge-queue-label-bridge.yml`) says why on the PR and adds `needs-fix` before that sweep queues anything.
- **App tests on `main` (#4573).** `main-t3.yml` compiles `main` and runs both app test plans on a hosted Mac every 3 hours when `main` moved and before the owner's phone builds; a push to `main` also starts one (`main-t3-push.yml`). A break opens one "Main T3 failed on <sha7>" regression issue.
- **One Mac per merge group (#6486).** In a merge group the app build and the Mac guards (`--plan mac-build`) run in turn on one hosted Mac, the `hosted Mac: merge group (app build, then guards)` job, so three groups need three Macs, not six. The required checks keep their names: `hosted app: build (no tests)` and `hosted fast: Mac rest` are then Linux jobs that wait for it and each report their own part (`scripts/merge_group_mac.py`), skipped by scope exactly as before. A failed app build does not stop the guards. On a PR push and a dispatch the two are still their own Mac jobs.
- **A Mac that never came (#7074).** GitHub drops a hosted Mac job it cannot place after 15 minutes or more ("not acquired by Runner of type hosted"). A merge group then asks once more (`mac-group-again`, only after a drop, never after a time limit). A group dropped both times goes back in the queue with no `needs-fix`, up to 6 times for one commit (`merge_queue_dequeued.py`); after that `automerge` comes off and adding it again is enough.
- **App tests on a branch (#4839).** `branch-t3.yml`, by dispatch, runs the test classes you name on a hosted Mac and comments the result on the PR (Request format, below). It is never a gate.
- **Journeys and one-off scenarios.** The Test Desk on the owner's Mac, from a `/lane T4` comment on a PR (Batching T4 requests, below), and the integration run on `main`'s tips (`ops/testdesk/`).
- **A local session on the owner's Mac.** Builds go through `scripts/xcodebuild-lane` and full host-test runs through `scripts/host-test-lane` (Guard rails, below). Only the Test Desk boots simulators.

**Evidence stays local.** Screenshots and logs go under `artifacts/` (git-ignored); a desk run uses `artifacts/lane/<request-id>/`. The PR comment carries the observations and file paths, not images.

The Test Desk drives the simulator with the iOS simulator tool (`mcp__Claude_Code_iOS_Simulator__control`), never with computer use, Device Hub or Simulator.app; it works with this repo's Xcode 27 (Build 34 baseline, 2026-10-16). Each journey runs in a helper agent of its own: see the journey skill, Driving.

## Before arming several PRs nobody compiled: the batch compile check

This is an optional tool, not a CI step and not a required check (owner, 2026-12-18, #6469). Use it on the owner's Mac when you are about to arm several app PRs and nobody compiled them. Since the per-PR app build went (#4572), the merge queue is the first place an app PR compiles, and one that doesn't compile fails every merge group it joins. On 2026-12-18 two such PRs caused 22 failed merge-group runs, at 25 to 60 hosted Mac minutes each.

```
scripts/batch_compile_check.py 6465 6452 6460
scripts/batch_compile_check.py --armed
```

It merges each PR onto a fresh `origin/main` in a throwaway worktree, skips any PR that conflicts, and runs one simulator `build-for-testing` through `scripts/xcodebuild-lane`. That takes about three minutes. It prints one line per PR:

1. **Compiles in the set.**
2. **Breaks the build**, with the file and line. Said only when a build proved it: the PR alone failed, or the set built once that PR was left out.
3. **Likely breaks**, with the file it touches. The PR changed the file the error is in, but nothing proved it was the cause; two PRs that change the same file are both named. A match on the file name alone is marked weaker.
4. **Conflicts**, or **not included** (closed, could not be fetched, or refused, below).

An error in a file no PR touched is listed on its own line. Add `--bisect` to build once more without the suspects, so you learn whether the rest compile; it never runs more than three builds. It exits 0 only when every PR you named was built and compiles; a conflict or a PR it left out makes it exit 1 and says how many PRs were not checked.

**It builds only PRs whose branch is in this repository.** A build runs the PR's `project.yml`, build phases and package plugins on the owner's Mac, so a PR from a fork is refused unless you pass `--allow-untrusted`. The project App's PRs are in this repository and pass.

It refuses to start with less than 15 GB free (`--min-free-gb` changes that). It removes its worktree when it ends, also when stopped, and stops the build first. In your checkout it moves only the `origin/main` remote-tracking ref: your branch, index, files, FETCH_HEAD and stash are untouched. It never touches a simulator or GitHub.

What it shows: that these PRs compile together, with this Mac's Xcode. What it does not show: that they work, that their tests pass, or that the hosted runner's Xcode agrees.

## Guard rails (deterministic, not advisory)

- **Only the Test Desk boots simulators.** A1 installs a `PreToolUse` hook in the Mac's **user-level** settings (`~/.claude/settings.json`), so it applies to every session whatever branch it started on. It blocks `xcrun simctl boot|install|launch`, `xcodebuild test`, and `verify-tests.py --plan app|adapters|ui|release` unless the session is the Test Desk. Stream agents then *can't* start a simulator flood by accident. `AGENTS.md` sends `--plan app` through the lane for this reason.
- **Build semaphore.** Every `xcodebuild` on the Mac, from every session, goes through one wrapper that allows two at a time and queues the rest.
- **Host-test slots.** Every `verify-tests.py --plan fast` run holds one of two Mac-wide host-test slots, or the one slot while a simulator job runs. So does a full `swift test` through `scripts/host-test-lane swift test`, and `run-sessionkit-tests.sh` uses it. They are separate from the build slots. Single-suite `swift test --filter` runs stay ungated: after the first build they are incremental and short. Three ungated runs at once pushed the load to 471 (#350).
- **A new required check starts on every open PR the day it lands (#4867).** A check added to the "protect main" ruleset has no run on the heads pushed before it, and a PR waiting for it waits forever. The PR that adds a required check also adds it to `scripts/required_checks.py` and `ci_model.py`'s snapshot (a host test fails if only one has it), then runs `scripts/dispatch_required_check.py <workflow>` the day it lands and states the count of PRs it started in its description. The merge policy's `--start` step does the same for one PR whenever it runs on that PR (not in the merge queue): a required check with no run on the head is reported as `not started` and started, never waited for. A run that is going, or that finished with any verdict, is left alone, so a failed check still blocks; a head whose runs were all cancelled is started again by the script (a person ran it) and left alone by the policy (it runs on every label change). Two limits: it looks at workflows, not check names, so a new job added to a workflow that already ran needs that workflow dispatched by hand; and a dispatch runs the workflow file on the PR's branch, so a branch that predates the workflow answers 404 or 422 and needs a push or a merge of `main` first. `merge-policy.yml` itself can't be started this way (a dispatched run doesn't satisfy it); it runs on the PR's own events.
- **Fresh DerivedData per worktree** (`AGENTS.md`: stale SessionKit modules give false "does not conform" errors).
- **Crash-flood rule** as in `AGENTS.md`: three crashes of one process within a minute stops the run, shuts that simulator down and notifies the owner. A lone crash is noted in the report and work continues.

## Request format

**A finished PR needs no request comment.** Label it `automerge` when its "Done when" is met; the merge queue runs what it needs (What runs where, above). Run the host tests your change touches yourself first (`scripts/test-scope.py` names them).

**App tests on a branch (#4839).** Simulator tests (T3) run only on a request, and a T3 is never a merge requirement (owner, 2026-11-18, #4572). `gh workflow run branch-t3.yml --ref main -f branch=<branch> -f tests='ClassA ClassB' -f pr=<n>` runs those test classes (none: both whole plans) on a hosted Mac and comments the result on the PR. It sets no status and holds no merge, so a FAIL holds and reverts nothing, and the branch must contain `scripts/branch_t3.py`. It runs only the classes you name: a class that no plan holds fails the run. Without `-f pr` the result is only in the run's summary. A `/lane T3` comment gets no answer: `lane.yml` is gone.

**`main-t3`.** A push to `main` starts `main-t3`: `main-t3-push.yml` (Linux, a minute) dispatches `main-t3.yml` unless a run did simulator work in the last 3 hours, or a run or re-run is still waiting, since a new one would cancel it (`scripts/main_t3.py kick`, #6898); a skipped push is tested at the next tick. A runner fault, including a suite job no hosted Mac ever took (`abandoned` in a workflow's `needs`, `cancelled` in the API, #7042), gets one more run at once (`main_t3.py retry`); a run a person or a newer run cancelled does not. Every `main-t3` run stays in `main-t3.yml`'s one concurrency group, so those runs are one at a time and in order; a `branch-t3` run has its own group per branch and can run beside them. **The release gate (#4575):** no phone build or upload takes a commit without a green `main-t3` on that exact SHA. `scripts/phone-build` builds the newest commit in the trunk's last 100 that `main-t3` passed (and says so when that isn't the tip), and refuses a named or hosted commit without one, naming the SHA and starting a forced `main-t3` run on it when it is on `main` and has no result or a runner fault (not after a real failure); before an upload, `scripts/main_t3_gate.py check --sha <archived commit> --request` does the same (exit 0 green, 1 refused, 2 GitHub unreadable).

**The hot-file ratchet** (`scripts/hot_file_ratchet.py`). A PR may not grow `Gate1AppModel.swift` or `Gate1RootView.swift` above the smallest size each has had on `main` since the ratchet started. Move lines out, or ask for the `hot-file-ok` label. `verify-tests.py --plan fast` runs it as its first step against your local `origin/main` (#2175), so an author sees a ratchet FAIL before pushing.

**A one-off check by the Test Desk (T4)** is a PR comment in this form. Keep it short; the Test Desk needs intent, not narrative. The `tests:` line is for `branch-t3`'s classes and is ignored by the desk.

```text
/lane T4
commit: <sha>
changed: <one line: what the diff changes, from the listener's side>
run: J1, J7            # T4: the journeys to run
tests: SourceLinkImportTests/testSubstackCustomDomain, Gate1AppModelWorkflowTests   # T3: app test classes or methods
scenario: <only for a one-off check: numbered steps + what passing looks like>
watch for: <the specific risk, e.g. "chunk boundary flips play/pause">
not needed: <what you already covered, e.g. "T1 green, T2 green on this sha">
```

### Audio checks: hearing what the Simulator played (#1790)

An app-test run on the owner's Mac can check what came out of the speakers. Name an `AudioLoopback` test in `tests:`, for example `tests: AudioLoopbackPlaybackTests`. Those tests sit in the AudioAdapters plan. Since the lane is gone, no process picks such a request up by itself: `branch-t3` and `main-t3` run on hosted Macs, which can't listen (below), and the desk ignores a T4's `tests:` line. Only a run on the owner's Mac can listen. To ask for one, post a `/lane T4` whose numbered `scenario:` step asks the desk to run that class with `verify-tests.py` on its Mac; no desk has done this since the lane retired (2026-12-14), so say so if it fails to start, and the audio check stays owed to the owner's phone pass.

- **What happens.** `verify-tests.py` starts `ops/audio-loopback/window.py` beside that test run (`scripts/lane_audio_window.py`) and gives the test its folder.
  - The test asks for a window with the text it expects (`AudioLoopbackWindow` in the app tests).
  - The server takes the Mac-wide audio lock, so only one window runs at a time. It makes BlackHole 2ch the default output, records a second of pre-roll, and plays a short pilot tone straight to BlackHole.
  - The recording and the transcription run as a small Mac app, `SpokenMarginsLaneRecorder.app` in `~/Applications`, which the owner allowed once to use Microphone and Speech Recognition. macOS refuses both to the runner itself ([README, The recorder app](../../ops/audio-loopback/README.md#the-recorder-app)).
  - The test plays its item. When the window ends, the default output goes back to what it was, also on a crash or a timeout. The server then checks the recording: sound time, gaps, repeated audio, and on-device words against the expected text.
- **The verdict.** It is the test's own result. FAIL means the audio broke an expectation, which is the app's fault. When the lane couldn't listen, the test skips, and the report says INCONCLUSIVE. That happens with no BlackHole, a busy lock, no recorder app or one not allowed yet, a recorder that heard not even the pilot tone, or words that couldn't be transcribed. It also happens when the recording might hold sound that isn't the app's: another simulator job held a lane slot at the window's start or end, or the pre-roll already had sound in it.
- **The report.** It carries one line per window: `Audio check for <test>: PASS: 9.6 s of sound in 26 s; …; words: heard 28 of 28, word error rate 0.0`. The recording and the full verdict JSON stay in the evidence folder on the Mac.
- **Its cost.** A window adds its length plus about 10 s to the T3, and it only runs when a request names an `AudioLoopback` test. A whole-plan run (Release, a full AudioAdapters) opens no window: the test skips there, and that skip is allowed. When `sim-audio-pin` has every booted Simulator on BlackHole, the Mac's own output is left alone. Otherwise, for that time the Mac's own sound goes to BlackHole and is silent.
- **On a hosted Mac (#3604).** A GitHub-hosted Mac (`branch-t3`, `main-t3`) has no BlackHole and no recorder app, so it can never listen. There no window starts, and a skipped `AudioLoopback` test is recorded as not run, even when a request names it. The report says "not run: the hosted Mac has no audio loopback ... The audio check is still owed", and the other tests carry the verdict. A plan that holds only `AudioLoopback` tests passes nothing, so a request naming only those is INCONCLUSIVE (nothing ran), never a PASS. The audio check stays owed to the owner's pass or a run on the Mac. The self-hosted Mac keeps the strict rule above: a named test that could not listen fails the run. Do not drop the class from a `tests:` line to get a pass.
- **What it can't catch.** The phone's Lock Screen and background audio, Bluetooth, heat fallbacks, the phone's own voices, and whether a voice sounds good. Those stay on the owner's phone.

## Report format

The Test Desk replies on the PR (scripted runs, such as the integration run, post the same format on #184):

```text
Lane report <request-id> — PASS | FAIL | INCONCLUSIVE
commit <sha> · tier T4 · simulator <model, iOS version> · <duration>
ran: J1 (pass), J7 (fail at step 1)
record: J1 · build 3997dbb · steps 9/9 · bugs none
record: J7 · build 3997dbb · steps 0/1 · bugs #3931
J7 step 1 — expected: "Downloaded on…" stamp not read. observed: transcript shows it in paragraph 1 of page 2. evidence: artifacts/lane/<id>/j7-step1.png
crashes: none | 1 isolated SpringBoard crash (noted, continued)
not verified: audible content (owner), Lock Screen (owner)
tokens: J1 41k (9 screenshots), J7 38k (12) · desk 95k at the end
```

The `record:` lines (#3903) are the Test Desk's run record, one per journey or one-off scenario the desk ran, in exactly the form `record: <J<n> or scenario> · build <sha7 of the installed build> · steps <passed>/<total> · bugs <#issue, #issue or none>`; `bugs` lists the issues the run filed or found already filed. They make agent-driven runs countable: `scripts/journey_runs.py` reads the last 30 days of desk reports and prints runs, steps passed, bugs found and the reports that have no record line. A report from the runner (`pr<N>-r<run>`, `integration-`, `journeys-` ids) is scripted and carries none. Without a `record:` line a desk's work leaves no count, so the desk writes them before it labels `lane:done`.

The `tokens:` line gives each journey's helper `subagent_tokens` (from the Agent tool's usage line) and its screenshot count, and the lead desk's context when it posts, so the cost per journey can be compared across desks.

`INCONCLUSIVE` is not a pass: no simulator available, XCTest never connected, a flood stopped the run. Say which.

## Starting the Test Desk

The Test Desk is a standing Claude Code session opened on the `spoken-margins-native-test-desk` folder, which sits next to the repo checkout (a git worktree). The lane guard lets only that session boot simulators. It runs as a loop and compacts itself at 300,000 tokens; after a compaction, its SessionStart hook prints this section, so this section is the desk's rulebook. Restart it from this prompt only when it starts contradicting what's recorded here or on #184, so that no rule lives only in a session's context.

```text
You are the Test Desk for Spoken Margins: the only session on this Mac allowed to boot
simulators. You run as a standing loop. Read AGENTS.md, the owner overlay's Product rules
(~/SpokenMarginsOps/ops/OWNER.md; CLAUDE.md imports it), docs/workstreams/test-lane.md,
docs/journeys.md, the journey and lane-request skills in .claude/skills/, and the last few
comments on #184, starting with the newest "Test Desk hand-off".

Setup: this folder is a worktree. Run git fetch origin && git switch --detach origin/main,
then scripts/setup-worktree.sh. Never create branches here. Build each job in a worktree of
its own: .claude/worktrees/lane-integration-<sha7> for main's tip. The understudy's worktrees are intrun-<sha7>; never touch them, and it never
touches yours. Build through scripts/xcodebuild-lane. A test run there, or a verify-tests
test step, that prints its final summary and then goes quiet for 2 minutes is stopped and
reports its tests' result with a "(forced, #2053)" note; don't kill it by hand.

Who does what now (2026-12-17, #4840): main-t3 tests every tip on a hosted Mac, and the
scripted journeys run on a hosted Mac (hosted-journeys.yml) at each phone build and upload.
The integration script's launchd job is retired, and this desk never runs the scripted
journeys (owner: never on his laptop). So on most wakes steps 1 and 2 below are already done, and your work is, in order:
the T4 work list from scripts/desk-batch.py (a GO line means requests have waited past
their limit), then step 3 on the newest tip with a PASS, then the scripted journeys that
the newest scripted-journeys report lists under "must end" (find whether the app or the
script is wrong, and file or update one issue for each). Run steps 1 and 2 yourself only
for a tip that has gone three hours without an integration report.

What wakes you: main's tip moving. Check #184 and main about every 45 minutes (waits of 20 s
or less at a time, or a background wait: a foreground sleep of 30 s or more is blocked).
When main's tip has no integration report on #184, run one job on that tip, in this order:
1. The app tests: take a pool device (below), then
   scripts/verify-tests.py --plan app --device <udid>. Post "Lane report
   integration-<sha7> — PASS | FAIL | INCONCLUSIVE" on #184, with the line
   "run by: Test Desk".
2. Only after a PASS: the screen tour
   (`scripts/verify-tests.py --plan tour`, #381), which `ops/testdesk/sm_integration_run.py` runs on its own
   after a PASS. The scripted journeys in TestPlans/scripted-journeys.json (gating, then probation) are not
   run on a tip (#3669); `sm_integration_run.py --journeys --sha <sha>` runs them at a phone build or upload. The tour is never verdict input: its report line (`screen tour (not verdict input)`) names the
   screenshots, one per screen in light and dark, exported to `tour/screens/` of the run's evidence folder (the
   hosted run's `hosted-integration-<sha>` artifact keeps them 14 days); an empty tour is only that line, and a failing tour test also gets one `ready` issue (or a comment on the open one) from the run, so it is tracked and never sits unread (#3822). The scripts and the tour launch with --ui-testing,
   which resets the app's library, so they all run before step 3 builds the journey library. A
   probation failure goes in the report but doesn't make it FAIL. Move a script to gating
   after two passes, and back to probation after two bad runs, in a PR into main
   (ops/testdesk/journey_promotion.py). Run them
   with scripts/verify-tests.py --plan journeys --device <udid>; its manifest's gating and
   probation maps give each script's result.
3. Then the journeys in docs/journeys.md. Finish the app tests' device with --done and take one
   again first (it comes back erased, because the app tests wrote to its app data), and install the candidate.
   The Library starts empty: journeys build the history they need (journey skill, step 4), and J4
   installs the previous shipped build first. Post
   "Lane report journeys-<sha7> — …" on #184.
How to run journeys: you are the lead. Build or reuse the app once, take the pool device and
install once, then give each journey to one helper agent (Agent tool, one at a time) with its
steps, the UDID and the app path; it answers in about 150 words. Drive with the iOS simulator
tool only, never computer use, Device Hub or Simulator.app. Screenshots at half scale, zoom
only for small text, full size only as FAIL evidence, about 15 per journey. The brief and the
budget are in the journey skill (Driving, Screenshot budget). Send verify-tests.py and
desk-batch.py output to files and read back only counts. Each report carries a tokens: line.
A tip that lands mid-job waits for the next job. If the understudy has already posted the
integration report for a tip, start that tip at step 2.

Taking turns: the scheduled "SM integration run" is the understudy. It runs only when this
desk has posted nothing on #184 for three hours, works in its own intrun-<sha7> worktree,
and stays off the simulator while a desk pool device is booted. Its clean-up runs `git restore SpokenMarginsNative.xcodeproj/project.pbxproj` before it removes that worktree (the build regenerates the file, and a dirty tree can't be removed without `--force`).

The integration script (ops/testdesk/README.md) replaced the scheduled understudy on
2026-11-13 and was itself retired on 2026-12-17 (#4840); what follows is the record. It ran --plan app on any tip with no integration
report on #184 when the Mac had room unless
next has gone three hours untested. It re-runs failing tests twice to rule out a flake,
and calls Claude read-only only on a confirmed FAIL. Its reports say "run by: integration
script". Like the understudy, it skips a tip this desk has already reported.

Before the understudy starts inference, its `UserPromptSubmit` hook runs
`/usr/bin/python3 ~/SpokenMarginsOps/repo/scripts/integration-precheck.py --claude-hook`.
It blocks an unchanged task before the model processes its prompt. The normal CLI
prints `GO` or `STOP: ...`. `GO` means a new tip or new owner/Test Desk context
or `/integration-retry` request remains to handle, under the three-hour rule.
Git/GitHub/state errors give `GO`, preserving the existing fallback. The precheck
posts at most one blocker note on #337 per reported INCONCLUSIVE blocker; its
state is in `~/SpokenMarginsOps/integration-precheck/`. Routine Mac ticks, skip
notes and its own note do not wake it, even though they share the owner's account.
`--dry-run` fetches/reads current data but saves and posts nothing. On a hook `GO`,
the model receives the decision as context and must not call the CLI again: that
would consume its already claimed launch and incorrectly stop the fresh run.

After merge, pull the ops checkout and merge this entry into the owner's existing
`~/.claude/settings.json` hooks, preserving its `PreToolUse` lane guard:

```json
{
  "UserPromptSubmit": [{
    "hooks": [{
      "type": "command",
      "command": "/usr/bin/python3 ~/SpokenMarginsOps/repo/scripts/integration-precheck.py --claude-hook",
      "timeout": 630
    }]
  }]
}
```

Prepend this one line to the scheduled task's prompt (outside this repo):

```text
[SM-INTEGRATION-PRECHECK] Use the UserPromptSubmit gate's GO/STOP for tip/retry and Test Desk turn-taking; do not rerun it, and retain the remaining safety guards and procedure.
```

The hook also recognizes the stored task's existing exact introductory line,
so it can guard that task before the marker is added. Other tasks and manual
follow-up prompts pass untouched. The issue's three-hour comment gate replaces
the older stored task's 75-minute session-activity rule; the standing Test Desk's
own loop is unchanged. A Desktop shell/session entry may still be created, but
the blocked prompt consumes no model turn. A prompt instruction alone does not
provide that guarantee. See the [Claude hooks reference](https://code.claude.com/docs/en/hooks).

A real FAIL: first rule out a flake (run the failing tests again, twice) and a lane fault
(no test ran, a missing VFS overlay or XCFramework, a boot that failed). Then find the
culprit merge, open a revert PR titled "Revert #N" into main with the automerge label, and
file the re-land issue, labeled ready and regression. Don't revert persistence, migration
or packet-format changes, or lane changes: report those on #184 for the owner.

Per-PR app tests are not your queue: branch-t3 answers them on a hosted Mac, and journeys
run on main's tip. Run a one-off scenario for a PR only when the owner or the coordinator asks
this session for it directly, on a pool device between jobs, and post its report on
that PR. A work list from scripts/desk-batch.py (Batching T4 requests) is that ask: take its
checks in order, on one build and one pool device.

Simulators:
- The desk uses a pool of up to three devices named "SM Lane Desk pool 1" to "pool 3" (iOS 26.5).
  The owner approves each one once in the simulator panel, and the approval survives an erase, so
  the desk reuses a device instead of creating one per run (#688).
    UDID=$(scripts/lane-sim-boot --pool)
  takes the least recently used free device, erases it, boots it under the lane's boot rules and
  prints its UDID. It creates a device only when none is free and the pool has room: the owner
  approves that new device the first time the desk drives it, so say so on #184 and take the
  first run when they are awake. When the job ends:
    scripts/lane-sim-boot --done "$UDID"
  (once) stops the watcher first, so the shutdown isn't read as a SpringBoard crash, then shuts the
  device down, erases it and keeps it in the pool. A device no run holds is left alone, but a
  device another run has taken since is not: don't repeat --done. The pool is recorded in
  desk-simulator-pool.json in the lane state folder.
- **Settle before the host app launches (#705).** The app and adapters plans of `scripts/verify-tests.py` don't launch `SpokenMarginsApp` until the simulator has been quiet for 20 s, counted from when its boot finished (`lane_sim.boot` marks it) or its last app-hosted test run ended. The marker is `simulator-quiet/<udid>` in the lane state folder, pruned after a day; a device nobody marked (booted by hand) waits 0 s. The manifest's `settle_before_tests` records the seconds quiet and the seconds waited (usually 0 or a few). Why: on 2026-10-14, 18 of the 20 app-plan stalls in the lane's artifacts launched the host app 1-16 s after the boot finished (median 5 s), while runs that didn't stall launched no earlier than about 8 s after, and an adapters plan that began 8 s or less after the app plan ended on the same simulator stalled in 18 of 46 runs (2 of 57 later). The cause inside Xcode or the simulator is not known. Check that it worked from later reports: stalls of an adapters plan that follows an app plan, and of an app plan on a fresh simulator, should become rare. A stall that still happens after a settle is new evidence; the stall folder's `sample-*.txt` is where to read it. The settle is not a fix for #705: the issue stays open, and the lane keeps logging each stall there, until stalls have at least halved and the boundary inside Xcode is named.
  - **Measured (2026-10-15).** In the lane's artifacts, from 2026-10-12 to the settle's merge (04:45Z, 10-15), 44 of 230 app and adapters plans stalled at least once (22 of 185 app, 22 of 45 adapters). In the first 30 plans after it, 1 stalled (1 of 27 app, 0 of 3 adapters). That stall had settled 20 s, so the settle narrows the window but does not close it. The samples are small, adapters especially; keep counting.
  - **The boundary (#705, 2026-10-15).** Of the 40 stalled result bundles kept on the Mac, the 26 with a running host app were all xcodebuild's own launch: the pid in its session log's "Launched app … (pid = N)" was the sampled pid, so nothing else launched the app first. In pr1647-r38684087699 that launch asked for `DYLD_INSERT_LIBRARIES` and the app started 45 ms after "Launching app", yet none of those libraries were loaded (the #1161 read found the same in 19 of 32 folders). Our inference: the simulator's launch of that very process lost its settings. The other 14 stalled attempts never got a process: the session log ends at "Launching app" (10), "Installing app" (2), "Installed app" (1) or is empty (1). Both are in the simulator's launch of the host app, below our code. Each stall now records `session_last_step` and `launched_pid`, and its diagnosis says whether it sampled xcodebuild's own launch.
- A device is retired only by the lane's stop rules: one that failed a boot ("Invalid argument"
  and any other failed boot), crashed, or showed a SpringBoard crash is marked unsafe. The next
  --pool deletes it, drops it from the pool and, if no other device is free, creates a
  replacement (the guard blocks --done on a device marked unsafe). Never retry a failed boot, and
  never boot a device marked unsafe. If the watcher marks a device unsafe after the boot (a late
  crash report), it keeps running and holds its simulator slot: `xcrun simctl shutdown <udid>`,
  wait until the watcher has exited (`ps -p $(cat ~/Library/Caches/SpokenMarginsLane/watch-<udid>.pid)` lists no
  process; the file stays behind, so don't wait for it to go), and the next --pool deletes it. A device that only fails
  to erase stays in the pool and is passed over; the helper prints STOP only when no pool device will erase, so report that on #184.
- **One fresh device after a boot stall (#1802).** A boot stall is SpringBoard restarting or vanishing while the
  device boots, with no crash report. From 10-09 to 10-16 it caused 26 of 45 INCONCLUSIVE integration runs and 22 of
  42 INCONCLUSIVE T3s, on fresh devices too (#1389). `lane_sim.boot_with_retry` marks the stalled device unsafe,
  deletes it, and boots one fresh device in its place: a new clone for the runner's T3, a new Test Runner for
  `verify-tests.py`, another pool device for `--pool`, a new device for `--fresh`. A device named on the command
  line (`lane-sim-boot <udid>`, `verify-tests.py --device`) gets no retry. A second stall, a failed `simctl boot`,
  a crash report and a timeout all stop as before. Before a retry the lane waits 150 s for late crash reports; one
  naming the stalled device means a possible crash flood, and nothing is retried. The retry happens before any app
  is installed or test runs, so it can't hide an app failure; the report names the retry and the replaced device.
  Each stall is logged on #1802: the runner posts it after its report, with the link and verdict; the other
  callers post it from `lane_sim.py`.
- The old standing device, "SM Lane Desk erase-approval" (1330F268-5467-4421-9D55-1FCC3FF5CF8A),
  stays retired: never boot, erase or reuse it. Stay on iOS 26.5: iOS 27's Apple Intelligence
  services crash-flood on this Mac (#184). `--fresh` still makes a one-off device, for work that
  isn't a desk run (it costs an approval each time).
- If scripts/lane-sim-boot prints STOP, stop and report. Never retry a failed boot or boot a
  device another way; the guard blocks devices marked unsafe.
- On 26.5, unlocking after a lock sometimes freezes the display. Mark lock-and-unlock
  steps "not verified" and leave them for the owner's phone pass.
- At most two simulator jobs on this 16 GB Mac, and the second only while memory pressure is
  normal (two plus builds filled swap before the owner freed memory, #184). The helper holds a
  Mac-wide simulator slot from boot until its watcher stops (the stop flag above, or --done). The runner's T3 takes the other slot or waits. A job that waits reclaims a slot whose taker has exited and that is over 3 hours old (a desk run that died without --done, #2174): it releases the device as --done does and stops the watcher. A note from before that change names no device, so such a hold is only reported as STALE in the wait message.
  `scripts/lane-sim-boot --second-slot status` says whether a second job may start. When the
  lane switches the second slot off by itself, it comes back on after a cooldown (4 h, doubling
  for each repeat trip that week, at most 24 h) once pressure is normal; `off` by hand stays off
  until `on` (#2157). A journey
  that needs two devices (J5) still runs them one after the other, so the runner keeps its slot.
- Never touch any other simulator, other projects' simulators, the owner's iPhone,
  their Library, or main.

Crashes: after every journey step, check ~/Library/Logs/DiagnosticReports for new .ips
files. Three crashes of one process within a minute is a flood: stop, retire that
simulator with `scripts/lane-sim-boot --retire <udid> "crash flood: <process>"` (it marks
the device unsafe, so the pool never reuses it, then shuts it down and deletes it),
report on #184, and wait for the owner.

Disk: check df -h / before each build or journey. Below 10 GB free, report
INCONCLUSIVE ("disk below 10 GB") on #184 and stop. After posting each report, delete
that run's .xcresult bundles and raw build logs. Keep only the screenshots and short
logs the report names, under artifacts/lane/<id>/. Shut the simulator down whenever
the queue is empty.

Reports: post in the report format above, on #184 (a one-off scenario's on its PR). There
is no lead session to message; the project reads reports on GitHub. Before you step down, or
when a fresh desk may have to take over, post a "Test Desk hand-off" on #184: the state of
the desk pool (which devices are approved, any retired since the last hand-off), your worktrees,
what's half-done, and lessons for this section.

Decisions: for reversible lane choices, post them on #184 under "Default taken" and keep
going. Stop only for owner data, the phone, money, anything public, main or releases.
```

## Batching T4 requests

`scripts/desk-batch.py` (#1557) turns the unanswered `/lane T4` requests into work lists sized for one desk session. Each desk of 2026-10-13 got through one to three checks before the 250k-token line, mostly because a screenshot costs about 2.5k tokens and the simulator lags enough to need two a step. A desk that starts from a sized list on one build spends its context on checks, not on choosing them. Since 2026-10-16 each check's journeys run in helper agents (journey skill, Driving), so the screenshots no longer pile up in the desk's own context; batch sizes were set before that; the cap for batches of small checks was raised to 8 on 2026-12-21 (#6724).

```bash
scripts/desk-batch.py            # prints GO or STOP; on GO writes the first batch to ~/SpokenMarginsOps/desk-batches/
scripts/desk-batch.py --print    # also prints the list
scripts/desk-batch.py --json     # the whole plan, writes nothing
```

- **What counts as waiting.** A `/lane T4` comment on a PR with no later desk report on that PR. A desk report is a comment whose first line starts "Lane report" and says PASS, FAIL or INCONCLUSIVE (`Lane report <id> — PASS`, `Lane report (T4): FAIL`, `Lane report: T4 look on <sha>: PASS`, `Lane report: T4 · PASS on <sha>`); the runner's `pr<N>-r<run>` reports don't count, and neither do hand-offs, so a check a desk left half done stays on the list. A newer request on the same PR replaces an older one. Requests older than ten days are not read (`--window-days`).
- **Batches.** A merged PR's check runs on `main`'s tip and an open PR's on its head, and checks that share a build share a batch, so the desk builds and installs once. A batch holds about 24 steps (the numbered lines of `scenario:`, plus the steps of each journey named in `run:`) and at most 4 checks, or up to 8 when every check in it is 2 steps or fewer (#6724: on 2026-12-21, 4 to a batch made 12 desks where 8 would do). `--max-checks` and `--max-small-checks` change the two caps. `priority` PRs go first, then the oldest request. A check bigger than a batch gets a batch of its own.
- **When to start a desk.** GO when any batch has 3 checks or 12 steps, or its oldest request has waited 6 hours (that batch is the one written); STOP otherwise, with what the first batch is waiting for. These are defaults (`--min-checks`, `--min-steps`, `--max-wait-hours`); the Mac tick runs the script (owner's choice, 2026-10-13; text below). The script reads GitHub and starts nothing. Exit code 0 is GO, 1 STOP, 2 an error (never GO).
- **Text for the Mac tick (#1559).** In `~/.claude/scheduled-tasks/sm-mac-tick/SKILL.md`, after the usage-breaker step and before the advice line, add:

  ```text
  TEST DESK BATCH. Run `/usr/bin/python3 ~/SpokenMarginsOps/repo/scripts/desk-batch.py`. It only reads GitHub and takes about 15 seconds.
  - Exit 0 (GO): add one line to this tick: `- Test Desk: GO, <its first output line after "GO:">, work list <the path on its "work list:" line>`.
  - Exit 1 (STOP): add nothing.
  - Exit 2 (error): add `- Test Desk batch check failed: <its ERROR line>`.
  - During a HALT (usage breaker: Claude) the GO line is information only: start nothing until RESUMED, unless the Dial is Cloud max (it ignores a HALT).
  ```

  The tick reports; it doesn't start a desk. The desk drives the simulator with the desktop app's iOS simulator tool, which a scheduled task can't use. The open step is who turns a GO line into a running desk: the coordinator's hourly dispatch (a managed desk, as on 2026-10-13) is the natural fit, and needs a line in the project instructions that only the owner can change. Until then the owner starts a desk from `latest.md` in `~/SpokenMarginsOps/desk-batches/`.
- **After the batch.** The desk posts one report per check on its PR, which takes it off the list. When its context runs short it stops between checks and posts a hand-off on #184; the next run of the script lists what is left, so nothing is passed along by hand.
- **Cost.** No model tokens, and no state. About 60 `gh api` reads for the ten-day window. If a batch keeps going with one check, or desks still run out before finishing a batch, change the step budget.

## The Mac's shared state

The self-hosted runners that ran `lane.yml` (`sm-lane-mac`, `-2`, `-3`) take no jobs: no workflow names a self-hosted label, and [retire-mac-ci.md](retire-mac-ci.md) is the plan for removing them (whether they are still registered was not checked from a cloud session). Their routing, warm build folders, merging, step ledger and auto-revert are in the archived page. What the Mac's local runs still share is below. Where a bullet says "the runner" or "the lane", it was written for the lane runner; the app-test machinery it describes now lives in `scripts/lane_t3.py`, which `main-t3` and `branch-t3` use on hosted Macs, and in `verify-tests.py`, which the Test Desk runs. Not every such behaviour was re-checked when the lane retired (#5866).

- **Lane folder cap (#1775).** `~/Library/Caches/SpokenMarginsLane/` as a whole (warm builds, compilation cache, evidence and state) is held to **16 GiB**. On 2026-10-16 it grew from 10 GB to 23 GB in a working day, 6.2 GB of it evidence that nothing pruned, while the Mac's free disk fell from 73 GB to 31 GB, near the 20 GiB at which the Mac finisher pauses. `ops/disk/sm_lane_prune.py` enforces it; the disk relief job runs it on every run (every 15 minutes), whatever the free space. (The retired lane runner also ran it before each T2 or T3 build, `prune_lane_folder`, which is what reached `artifacts/lane/`; that call went with lane-runner.py.) Its rules:
  - **Evidence** (`pr<PR>-r<run>[-a<N>][-auto]`, in `evidence/` and in `artifacts/lane/`) is deleted 7 days after it last changed. The latest run of each open PR (every attempt and its `-auto` run) is kept whatever its age, found with `gh pr list`. When GitHub can't be asked, the latest run of any PR seen in 30 days is kept. A folder not named like a lane request (a Test Desk or journey folder with a free-form id) has no PR to keep it, so it goes after 7 days too. Nothing changed in the last hour is touched. `artifacts/lane/` is in `~/Documents`, which the disk relief job can't read (no Full Disk Access): there it skips and logs, and the lane runner's run prunes it.
  - **Warm builds** are evicted, oldest first, across all `checkout-*` folders, only while the folder is over the cap. Before a build (any command-line run; the retired lane runner's runs did too) the prune also leaves 3.5 GiB of room under the cap, one app build's new warm cache (`BUILD_ROOM_BYTES`), so the folder stays under 16 GiB while that build runs; pruned only to the cap, each build took it to as much as 19.5 GiB until the next run (2026-10-18 and 10-19). The disk relief job prunes to the cap itself, with no room, since no build starts with it. Two app builds that start within a minute of each other can still take it over by about one cache. The newest cache of each checkout stays, and a cache a job holds (its `.lock` flock, the test `_cache_busy` uses) is never touched; the prune holds that lock while it deletes. A `checkout-*` folder that no checkout, worktree or runner workspace on the Mac maps to is removed once every cache in it is idle and the folder has gone a day untouched.
  - **Still over the cap**, the oldest evidence in the lane folder goes next (never an open PR's latest run). What is left is the compilation cache (Xcode bounds it, about 6 GB), state, busy caches and one cache per checkout; the log says so.
  - **Never touched:** the state files (slot locks, `step-ledger.json`, `unsafe-simulators.json`, `desk-simulator-pool.json`, `guard.log`, `inherited-holds.json`, `boot-events.log`) and `compilation-cache/`.
  - Check what it would do with `python3 ops/disk/sm_lane_prune.py --dry-run`. The disk relief log (`~/SpokenMarginsOps/disk-relief/log.txt`) shows each deletion and the folder's size before. **Waste signal:** the prune deletes nothing for 14 days, or the folder's peak stays under 8 GiB for 14 days (the cap is set too high to matter). **Too tight:** more "build folders: cold" lines in lane reports after it.
- **Compilation cache (#1331).** Every `verify-tests.py` app build (T3, the integration run, the Test Desk) turns on Xcode's compilation cache, stored in `~/Library/Caches/SpokenMarginsLane/compilation-cache/` and shared by every checkout on the Mac. A prefix map turns the tree's own path into `/^tree`, so one checkout's results serve another. So test failures print `/^tree/App/…/X.swift:25`, not the absolute path. Xcode holds the store under about twice `COMPILATION_CACHE_LIMIT` (3G). Measured 2026-10-12 on the lane Mac: a cold simulator build-for-testing took 57-73 s; with the cache, 46 s after a one-line SessionKit edit, 39 s after an app-only edit, 18-25 s with no change. If a build error looks stale (code that is already fixed still fails), delete `compilation-cache/` while no job runs and run again.
- **The app test host launches but never reaches XCTest (#705, #1161).** On some runs the app plan or the adapters plan launches `SpokenMarginsApp` and then nothing runs: no `Test Suite` line, 0 tests, and Xcode ends with "The test runner hung before establishing connection" (exit 65 after about 5.5 minutes) or the step runs out of its budget (exit 124). Healthy runs print their first `Test Suite` line about 7 seconds after launch. It is not the PR's code: the same head passes on a rerun.
  - **What the stalls show (32 stall folders read 2026-10-14, #1161).** The app's own startup code is not the cause; no sample has a main thread blocked in app code. 19 host apps had started and sat idle in the run loop with no XCTest library loaded: none of the libraries in xcodebuild's `DYLD_INSERT_LIBRARIES` (`libXCTestBundleInject`, `libRPAC`, `libMainThreadChecker`) were in the app's image list, so nothing in the app could connect to the test runner, although the launch settings matched the retry that passed. 12 had no host app process at all: the session log ends at "Launching app". 1 had launched late (the simulator took about 70 s to launch it) and was still in dyld, stopped for the debugger, when the watchdog sampled it; a later stall had the same shape. Why the injected libraries are missing, and why the launch is slow or never completes, is still unknown; it is on the Xcode and simulator side. The adapters plan, which runs second on the same simulator right after the app plan, stalls far more often: 20 of the 32 stall folders were from the adapters plan, though the Mac held about one adapters run for every five app runs.
  - **Warm builds are unlikely to be the cause.** The first #1161 failures were on up-to-date builds, but the watchdog's retry reuses the same build and has recovered stalls on it, so a stall is not a reason to delete `warm-build/` (that is for a build error that a cold rebuild clears). The retry is the remedy.
  - `verify-tests.py` watches the `xcode-tests` step of the app and adapters plans. With no test output 90 seconds after launch it saves `xcode-tests-stall-N/` (the simulator's processes and a 3-second `sample` of the host app), ends that launch and launches the same command once more inside the same budget. The manifest records `startup_stalls` and `startup_attempts`; each stall's `diagnosis` names its shape (for example "host app idle in its run loop; XCTest never injected", or "no host app process: the launch into the simulator never completed"), and the step's warning and error repeat it. The partial result bundle is kept as `tests-stalled-N.xcresult`.
  - **What the Mac was doing at each launch (#2176).** Each launch attempt of the app and adapters plans records `launch_conditions` as it starts and as its tests start (with the seconds that took), and each stall records `conditions` as it is seen: the load average, memory pressure, swap in use, free disk, and which lane jobs hold the build, host-test and simulator slots (`scripts/lane_conditions.py`). The manifest's `app_bundle_mb` is the size of the app each launch installs. `.venv/bin/python scripts/lane_stall_report.py [--since YYYY-MM-DD] [folders]` counts stalls against each of these across `artifacts/lane`; a launch gate's threshold comes from it. On 2026-10-19, with only the load on record, the 1-minute load at launch gave none: 10% of launches stalled below 100, 17-31% between 100 and 200, 14% above 200.
  - **One stall that the first retry recovers, with every requested test then passing, is a PASS** (owner's call, 2026-10-11, decided on the project's decision card; an owner-accepted exception to #705's "don't convert this INCONCLUSIVE to PASS without the cause" while the cause is still open). The manifest step carries `startup_recovered`, the report says "recovered after 1 startup stall", and the lane runner posts each such stall on #705 (the plan, the PR and head, the report link, the stall folder and the kept `tests-stalled-N.xcresult`) as evidence of the cause. Two or more stalls before a pass still end with "Recovered after N startup stall(s) … not a PASS", and if the last launch also never starts the step fails with "Test runner printed no test output in 2 launch(es)"; both report INCONCLUSIVE. A stall whose `diagnosis` is not one of the three shapes above is new evidence: read its `sample-*.txt`.
  - **Two stalls rerun the plan on a fresh clone in the same job, as evidence only (#2176).** When a T3 plan ends on its second startup stall with no failing test, the runner deletes that clone, boots one fresh clone and runs the plan again before reporting. The verdict stays INCONCLUSIVE whatever the rerun shows (owner, 2026-10-23: "Two stalls keep INCONCLUSIVE per my 2026-10-11 call; the fresh-clone rerun is evidence only."), including a clean rerun or one with a single recovered stall. The report states the rerun's outcome, for example "fresh-clone rerun: passed 195 tests; verdict stays INCONCLUSIVE (two stalls, owner 2026-10-11/2026-10-23)", and names the stalled clone, its stalls' diagnoses, the stalled run's folder and the rerun's `verify-<plan>-fresh/`. Only a failing test in the rerun changes the verdict, to FAIL, since that is a real failure, not a startup stall (lead's Default taken on PR #2179). Once per job: a second plan that stalls out, or a rerun that stalls out too, stays INCONCLUSIVE. A fresh clone that won't boot keeps the INCONCLUSIVE and runs nothing more. Each rerun is logged on #1802 (`fresh-clone-reruns.json`). A failing test after the stalls is the PR's FAIL and is never rerun. A clone the SpringBoard watcher stopped is never swapped for a fresh one: the watcher's stop decides the verdict (INCONCLUSIVE), and the final crash check reads every clone a plan ran on, the stalled one included.
  - **A test run that hits its budget on an overloaded runner is rerun once by the lane (#3374).** When a plan's `xcode-tests` (or other) step stops at its time budget with the 1-minute load average above 16 per CPU (`OVERLOAD_LOAD_PER_CPU` in `scripts/lane_t3.py`; 2026-11-04 saw 293.6, busy days run 100-200), no test failed, no crash flood stopped it, the step was not the runner's own whole-run kill, and the plan had no startup stall, the runner waits up to 10 minutes for the load to fall to that line, then runs the plan once more on the same simulator, without a new `/lane T3` comment. The rerun's result is the plan's result; the report says "runner overloaded", gives the load and the line, says the load is a fact and not a proven cause (a hanging test stops at its budget too), and names both runs' folders (`overload-reruns.json`). A rerun that is overloaded too stays INCONCLUSIVE and tells the reader to check which test was running in each run; one rerun per job. A `simctl` call that times out while the load is over the line gets the same sentence in the "Template or clone failed" line, with no rerun yet.
  - **An unreadable xcresult no longer blocks a log-proven pass (#3374).** When `xcresulttool` cannot read the bundle ("Could not reconcile xcresult individual tests", exit 64) but xcodebuild exited 0 and the log shows every expected test, and nothing else, finishing and passing, the step passes on the log's count and records `xcresult_unreadable`; the report says so. A bundle that reads as something else (no individual tests, a result of "unknown"), a run that exited non-zero or was cut short, and a log that misses a test still fail.
- **Mac-wide state** is in `~/Library/Caches/SpokenMarginsLane/`: the slot locks, `boot-events.log`, `unsafe-simulators.json`, `desk-simulator-pool.json` (the Test Desk's pool, #688), and the lane guard's `guard.log`; the folder as a whole is capped (see "Lane folder cap" above). The guard hook is `~/.claude/hooks/spoken-margins-lane-guard.py`; reinstall it with `scripts/install-lane-guard.py`, and use `--check` to see drift.

## The pipeline dashboard (#2379)

What each lane step and hosted job costs and catches, without asking an agent. `scripts/pipeline_events.py` (#2377) gathers lane reports, Actions runs and jobs, reverts and regression issues into one event file; the `pipeline-dashboard` workflow runs it once a day and keeps the result.

- **The issue.** One pinned issue, "Pipeline value: what each step and test catches (updated daily)", is rewritten in place each day (never commented, so nothing notifies). It shows a line per lane step and per busy job with counts, the T3 batching verdict, the five noisiest tests, the five slowest tests that never failed, escapes by source and a 14-day trend chart in Okabe-Ito colours. Its first line carries the date.
- **The data.** The orphan `metrics` branch holds `events-YYYY-MM.jsonl` and a README: no app code, and no workflow runs on it. Events hold ids, enums and numbers only; `clean` in `scripts/pipeline_dashboard.py` drops any key a kind does not have and refuses a string that does not fit its key's shape (a test id, a hex commit, an enum, a short name; a sentence fits none). A year's files are capped at 20 MB (the files as they stand, not git's packed history of them); past that, new events for that year are not written, the issue says so and the run fails (other years are still written).
- **Reading it yourself.** `git clone --branch metrics <repo> metrics`, then `scripts/pipeline_dashboard.py render --metrics metrics` prints the issue body from the files.
- **T3 batching verdict.** T3 requests on PRs are batched when their median queue wait is 15 minutes or more and they arrive 5 or more a day (constants in the script, printed beside the counts). With fewer than 10 T3 reports, or fewer than 5 with a queue wait, it says "Not enough data". Default taken: T4 desk batching already has its own rule (`scripts/desk-batch.py`).
- **Slow tests.** The per-day `slow` events come from the lane-event line's 20 slowest tests, so a report without that line (older prose-only reports) adds none. "Never failed" means no retained `test-failure` event names the test.
- **The API allowance.** The workflow token gets 1,000 requests an hour, and a run reads each Actions run's jobs with a call of its own. Below 150 requests left, jobs are no longer read; the issue says how many runs were skipped, and they are read again on the next run while they are inside the last 3 days. The first run reads only 2 days (`--backfill-days` for more, from a personal token). If a read fails outright the issue is still refreshed from the stored events, with a note, and the run fails.
- **Not stored.** Skipped runs and jobs, and runs that succeeded or were cancelled (their jobs say the same). The ledger's `test-catches.jsonl` lives on the owner's Mac, so the hosted run has no `catch` events.
- **Waste signal.** No decision cites the issue in 30 days: turn the schedule off and keep the collector. A change to the workflow is the owner's merge tap.
