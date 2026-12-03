# Item screen state matrix: a podcast episode after a friend's Margins arrive

What the episode's screen offers in each of 40 states, which tests check that exact state, and how often it happens. Read from `main` at `77362315a` on 2026-12-02 (#5700). Update it when the item screen's choices change. The words come from the code; nothing here was seen on a simulator.
"Sam" stands for the friend, and N is the minutes the code counts. With several friends the words say "the Margins" instead of "Sam's Margins" (`ItemListeningChoices.swift:188-197`).
Coverage labels: **end to end** means a scripted UI test opens the real screen from a seeded store and checks the words. **Rule only** means a unit test feeds the rule hand-made inputs. **Journey doc only** means docs/journeys.md has the step but no script runs it. **None** means nothing checks it.

## Three facts that collapse the grid

1. **The hand mark only matters with a reply.** Marking complete sets `sourceCompletedAt` and nothing else (`ManualItemCompletion.swift:3-5,12`). The button reads it only through catch-up, which needs the item finished *and* a reply to one of your own Margins (`ConversationCatchUp.swift:20-22`, wired at `ExperienceItemDetailScreen.swift:686-689`). Everywhere else the "yes" row shows the same as the "no" row.
2. **At 99% or more the app marks the item complete itself.** Saving a session at 99% or more sets `sourceCompletedAt` (`SessionEngine.swift:6966-6972`). The item also counts as finished from the session alone (`ItemFinishedRule.swift:22-23`, `PreparationChunkGate.swift:32-37`). So "near end" and "finished", not marked, only happen if the listener un-marks the episode by hand, and even then catch-up still applies.
3. **Two states can't happen.** "Behind the place" needs a place the episode resumes. There's none with no progress, and a 100% session starts again from 0 (`PlayRule.swift:143-157`; tests `PlayRuleTests.swift:356` "not started" and `:361` "finished: replays from 0, none behind").

Inputs: the plain button is "Replay" only when the session can't resume, meaning it's finished or at 100% (`SessionContinuation.swift:22-24`, `ExperienceItemDetailScreen.swift:723-726`). The place counts as "at the end" from 99% up to, but not including, 100% (`PlayRule.swift:180-182`). The percent is rounded down (`SessionEngine.swift:4550-4553`).

## The matrix

| # | Progress | Marked complete | Friend Margins | Code shows (big button / second choice) | Coverage | Likelihood |
|---|---|---|---|---|---|---|
| 1 | None | No | None | "Start listening" / nothing (`ItemListeningChoices.swift:162`) | Rule only: `ItemListeningChoicesTests.testNoFriendMarginsKeepTheSingleButtonAndItsWords` :87 | High. Every new episode starts here |
| 2 | None | No | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" (:144-155) | **End to end**: J9 `testItemScreenOffersTwoChoicesForAFriendsNewMargin` (checks "Play" at J9:139, "Skip to" at :142); J14 `testNotStartedOffersTheFriendsMargins` :106; J12 `testFriendArrivalToFirstMarginSeconds` :353 | High. A friend sends an episode you haven't heard |
| 3 | None | No | Unheard, behind | Can't happen: no place, so nothing is behind (`PlayRule.swift:147-150`) | n/a | n/a |
| 4 | None | No | Heard | "Start listening" if hearing them left no session; otherwise "Continue" (row 14). Depends on whether "Skip to" saved a place, which this row doesn't say | Rule only: :87 | Low. Hearing the Margins usually leaves a place |
| 5 | None | No | Unheard reply | "Play" / "Skip to Sam's reply · N min" (:144-155, naming :175-181) | Rule only: `testSkipNamesRepliesWhenEveryWaitingMarginIsOne` :106; `ConversationCatchUpTests.testWithNoCatchUpTheButtonsAreTodays` :137 | Low. A reply needs a Margin of yours, which usually means you listened |
| 6 | None | Yes | None | "Start listening" (the mark changes nothing here) | Rule only: :87 | Low |
| 7 | None | Yes | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" | **End to end**: J14 `testMarkedCompleteStillOffersTheFriendsMargins` :99 (checks "Skip to" at J14:140; checks the big button exists but not its words, :141) | Medium. You mark an episode done and a friend shares it later |
| 8 | None | Yes | Unheard, behind | Can't happen | n/a | n/a |
| 9 | None | Yes | Heard | Same as row 4 | Rule only | Low |
| 10 | None | Yes | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Play from the start" (`ItemListeningChoices.swift:111-125`; no session, so it starts new, `PlayRule.swift:225-231`). It says "replies" even for one (`ConversationCatchUp.swift:42`) | Rule only: `ConversationCatchUpTests.testCatchUpOutranksEveryOtherStateOnTheItemScreen` :113, `testACatchUpRunNeverMovesAFinishedSessionOrOneAtTheEnd` :155 ("no session (finished by the mark)"). Journey doc only: J14 step 8, row 2 (`journeys.md:276`) | Low |
| 11 | Part way | No | None | "Continue" / nothing (:162) | Rule only: :88; layout only `ItemStartControlsLayoutTests` :27 | High. The everyday state |
| 12 | Part way | No | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" | Rule only: `ItemListeningChoicesTests` :31 and :167 row B; `PlayRuleTests` :357 "before the first Margin". The script the J9 doc names doesn't cover this (see disagreements) | Medium. Only Margins later than your place |
| 13 | Part way | No | Unheard, behind | "Hear Sam's Margins first · N min" / "Listen without them" (:126-142) | **End to end**: `ScreenTourTests` :244-250 (place about 84%, Sam at 5:00; checks the "Hear " prefix and that the second choice exists). Rule: :167 row C; `PlayRuleTests` :358 | Medium. Part way through, a friend's mid-episode Margin is usually behind you |
| 14 | Part way | No | Heard | "Continue" | Rule only for the button. The model's unheard list going empty once heard: `MediaPlaybackInterruptionTests` :565, `WrittenMarginPlayEntryPointsAppTests` :344 | High. Where every share ends up |
| 15 | Part way | No | Unheard reply | Ahead of the place: "Play" / "Skip to Sam's reply · N min". Behind it: "Hear Sam's reply first · N min" / "Listen without them". Which one depends on where the reply sits, which this row doesn't say | Rule only: :106; :222 (`testTheFirstButtonNamesWhoseAndWhatLikeTheSkipChoice`, "Hear Sam's replies first") | Medium. You're re-listening when a reply lands |
| 16 | Part way | Yes | None | "Continue" | Rule only | Low. Marked done mid-episode |
| 17 | Part way | Yes | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" | Rule only | Low (but see the 2026-12-02 case below: the code puts it here) |
| 18 | Part way | Yes | Unheard, behind | "Hear Sam's Margins first · N min" / "Listen without them" | Rule only | Low |
| 19 | Part way | Yes | Heard | "Continue" | Rule only | Low |
| 20 | Part way | Yes | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Continue" (under 99% resumes, so `resumesShortOfEnd` is true: `ExperienceItemDetailScreen.swift:678`, `PlayRule.swift:225-231`) | Rule only: `ConversationCatchUpTests` :126-130 (the re-listen case); `CatchUpPlaceTests` :26. Journey doc only: J14 step 8, "re-listen at 40%" | Low |
| 21 | Near end (99%) | No | None | "Continue" (99% still resumes: `SessionContinuation.swift:23`) | Rule only | Low. Needs an un-mark (fact 2); otherwise it's row 26 |
| 22 | Near end | No | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" | **None** for this pairing: no test puts a Margin after a 99% place. `PlayRuleTests` :359 puts every Margin behind; `FriendMarginsPlanTests` :53 too | Low. Needs an un-mark |
| 23 | Near end | No | Unheard, behind | "Hear Sam's Margins first · N min" / "Play from the start" (:135-138) | **End to end**: J14 `testSavedPlaceAtTheEndOffersTheFriendsMarginsOnTheItemScreen` :60 (checks "Play from the start" at :72), `testItemScreenPlayDoesNotSkipAFriendsMarginsBehindTheSavedPlace` :81. Rule: :167 row D; `PlayRuleTests` :417 | To the code this is row 28: the J14 seed's 99% session counts as finished (fact 2) |
| 24 | Near end | No | Heard | "Continue" | Rule only | Low. Needs an un-mark |
| 25 | Near end | No | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Play from the start" (99% never resumes for catch-up) | Rule only: `ConversationCatchUpTests` :160 ("a session at 99%"), :113 | Low. Needs an un-mark |
| 26 | Near end | Yes | None | "Continue" | Rule only: :88 | High. Podcasts often stop just short of 100% |
| 27 | Near end | Yes | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min". A Margin with no usable time counts as behind instead, which gives row 28 (`FriendMarginsPlan.swift:39`) | **None** for this exact state: no test or script puts a Margin after a place at the end. Rule only for the words: `ItemListeningChoicesTests` :31 | Medium. A closing thought in the last seconds; the owner's case is next to this |
| 28 | Near end | Yes | Unheard, behind | "Hear Sam's Margins first · N min" / "Play from the start" | **End to end**: J14 rows 1b and 1c (:60, :81). The seed sets no hand mark, but its 99% session makes the item count as finished. Rule: :167 row D | High. You finish, then a friend's mid-episode Margins arrive |
| 29 | Near end | Yes | Heard | "Continue" | Rule only | High |
| 30 | Near end | Yes | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Play from the start" | Rule only: `ConversationCatchUpTests` :113, :160. Journey doc only: J14 steps 6 and 8, row 1 | Medium-High. The conversation loop: you finished, sent a Margin, Sam answered |
| 31 | Finished (100%) | No | None | "Replay" (:159-160) | Rule only: :89 | Low. Needs an un-mark |
| 32 | Finished | No | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min". Play starts again from 0 and the Margins play in place | Rule only: :31 (finished: true). The J14 doc expects "Replay" (see disagreements). The row 4 script isn't run (`journeys.md:279`) | Low. Needs an un-mark |
| 33 | Finished | No | Unheard, behind | Can't happen: 100% starts from 0 | n/a | n/a |
| 34 | Finished | No | Heard | "Replay" | Rule only | Low |
| 35 | Finished | No | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Play from the start" | Rule only: `ConversationCatchUpTests` :113 | Low |
| 36 | Finished | Yes | None | "Replay" | Rule only: :89 | High |
| 37 | Finished | Yes | Unheard, ahead | "Play" / "Skip to Sam's Margins · N min" | Rule only: :31. Journey doc only, and it expects different words: J14 row 4 says "Replay" | High. Both of you heard it to the end, then Sam shares |
| 38 | Finished | Yes | Unheard, behind | Can't happen | n/a | n/a |
| 39 | Finished | Yes | Heard | "Replay" | Rule only | High |
| 40 | Finished | Yes | Unheard reply | Catch-up: "Hear Sam's replies · N min" / "Play from the start" | Rule only: `ConversationCatchUpTests` :113, :155 ("a finished session at 100%"). Journey doc only: J14 steps 6 and 8, row 4 | Medium-High. A reply on an episode you finished |

Things the rows don't hold that change the words:
1. **Turned down in this run.** After "Listen without them", the behind list is empty, so rows 13, 18, 23 and 28 go back to "Play" / "Skip to …" until relaunch (`PlayRule.swift:164-170`, `ExperienceItemDetailScreen.swift:672`).
2. **Audio still being made.** With no friend Margins, the button reads "Listen now" (:157-158).
3. **A Margin that can't play is left out of the unheard list altogether**, and the screen then acts as if there were none. That covers a recording that's missing, a written Margin with no voice file yet, a Margin the item's clock can't place, a hidden sender, or a copy of your own Margin (`Gate1AppModel+SharedMarginReview.swift:37-60`, `SharedMarginReview.swift:93-101`).

## The owner's case, 2026-12-02

- **State:** marked complete yes; place 13:41 of 13:49.6; one unheard friend Margin at 13:49, ahead of the place.
- **Row:** by his description it's row 27 (near end). By the code's arithmetic it's row 17: 821.0 s of 829.6 s is 98.96%, which rounds down to 98% (`SessionEngine.swift:4552`), so the place isn't "at the end". Either way the Margin is after the place, so it isn't behind (`FriendMarginsPlan.swift:39`). It isn't a reply, so there's no catch-up.
- **What the code would show:** "Play" / "Skip to <friend>'s Margins · 1 min".
- **What he saw:** "Continue" alone. That's the branch for no unheard friend Margins plus a session that can resume (`ItemListeningChoices.swift:156-162`).
- **So the button rule isn't the fault.** The unheard list was empty when the screen drew. The candidates are the filters in fact 3 above: the Margin already marked heard, no playable file or voice file, the clock filter, a hidden sender, or the open item's layers not yet holding the import (`Gate1AppModel+SharedMarginReview.swift:37-41`).
- **Inference, not checked:** a Margin placed 0.6 s before the episode's end is the kind of edge where the placement or clock filters could drop it. His Diagnostics export or a repro with a Margin in the last second would settle it.
- **No test covers this state.** Every script seeds the friend's Margin at 5:00 (J14:15, J9:14).

## Where docs/journeys.md disagrees with the code

1. **J14 row 4, finished with a Margin ahead.** `journeys.md:263` says the screen shows "Replay". The code gives "Play" / "Skip to Sam's Margins · N min" (`ItemListeningChoices.swift:144-155`), and a unit test asserts exactly that (`ItemListeningChoicesTests.swift:31-41`, finished: true).
2. **J14 step 1** (`journeys.md:260`) says the 5:00 Margin is "behind the place in rows 1 and 4". At 100% nothing is behind, because Play starts from 0 (`PlayRule.swift:143-146`, `PlayRuleTests.swift:361`). Step 2's own row 4 sentence says "ahead of 0", so the doc contradicts itself.
3. **J9's "scripted for part way" claim** (`journeys.md:140`) points at `testHearAFriendsNewMarginThenCarryOnWhereYouWere`. That test never opens the item screen. It uses the Library row's Continue question (`J9HearNewMarginsJourneyUITests.swift:81-89`), and its Margin sits behind the place, which would be the "Hear … first" state, not "Play" / "Skip to". The part-way item screen is actually checked only by `ScreenTourTests` (row 13), and row 12 isn't checked at all.
4. **J14 row 2's script** checks the "Skip to" words but only that the big button exists, not that it says "Play" (`J14…UITests.swift:140-141`).

## Gaps that matter (High or Medium-High rows with only rule or doc coverage), ranked

1. **Row 37: finished and complete, a friend's Margins ahead.** "Play" / "Skip to …". This is the most common share state ("we both heard it"). It's rule only, the doc expects "Replay", and the row 4 seed exists but isn't scripted.
2. **Row 27: near end and complete, a Margin after the place.** This is the owner's real failure, and nothing covers it. Everything seeds the Margin at 5:00.
3. **Rows 30 and 40: catch-up on a finished or near-end episode.** "Hear Sam's replies" / "Play from the start". The whole reply loop is rule only plus J14 steps 6 and 8, with no script and no app-hosted test of the store, model and button together.
4. **Row 26: near end and complete, no friend Margins.** "Continue". It's rule only, but it's what the owner saw, and it's the fallback for any Margin the unheard list drops.
5. **Rows 36 and 39: finished, nothing new or all heard.** "Replay". Rule only and low risk.
6. **Row 29: near end, all heard.** "Continue". Rule only and low risk.
7. **Row 12 (Medium): part way with a Margin ahead.** Rule only, and the J9 doc claims a script that doesn't cover it.

No app-hosted XCTest builds the item screen's choices from a real store. The only tests of the store, model and button together are the scripted UI journeys (J9, J12, J14, ScreenTour), and they run at phone cuts, not per PR (`AGENTS.md`, "Scripted journeys").
