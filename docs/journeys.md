# Core journeys

These are the checks that decide whether a build works. Unit tests protect the pieces; journeys show that the pieces add up to something a listener can use.

**How to run them**

- **Agent in the simulator.**
  - Build the current commit and install it on one simulator. Drive it with the iOS simulator tool (never computer use or Device Hub): real taps and screenshots, with no injected state or test-only launch arguments.
  - The Test Desk gives each journey to a helper agent of its own and keeps screenshots at half scale, about 15 per journey ([journey skill](../.claude/skills/journey/SKILL.md), Driving and Screenshot budget).
  - For each step, record what you observed: the screen, which item or Margin is playing, and whether its clock advanced.
  - Stop at the first failure, then report the step, expected and observed behavior, and a screenshot.
  - You cannot hear audio. A clock that advances shows the app believes it is playing, not that the right words are audible, so mark audible content "owner to confirm".
- **Owner on the phone.** Run the same journeys, listening. This is the only way a journey becomes `human_validated`.

Simulator driving pitfalls observed September 24:
- After typing text with the simulator tool, take a screenshot and confirm the whole value is present before tapping a submit button. Keystrokes and taps travel on different channels, so a quick tap can arrive before queued keystrokes. The app then receives a truncated URL, which shows up as a 404, `-1011` or "couldn't provide anything at that address" error rather than a real app bug.
- The app's Paste button reads the simulator pasteboard. `xcrun simctl pbcopy` did not reach it, so type values instead.
- iOS keyboard tips can appear over the keyboard and swallow the next tap. Screenshot before tapping near the bottom of the screen.
- Wait a few seconds after launch before the first tap. A cold Debug launch can show a blank screen for about 5 s.
- **The first listen on a fresh install opens the Terms of Use sheet. This is expected, not a bug.** Since #2853 it is one short screen ("Before you listen"): a summary, a "Read the complete Terms" link, and the two buttons, "Agree and Enable On-Device Voice" and "Use iOS Voice", all in view without scrolling (`SpokenMarginsTermsView.swift`). Tap "Use iOS Voice" (or Agree, if the run needs the on-device voice) and the play starts. Choosing an on-device voice in Settings still opens the complete Terms, with the two buttons at the end of the long text: swipe up until a swipe changes nothing on screen before deciding the sheet has no way out.
- **Before reporting a control as missing or a step as blocked, check the code.** Search the app source for the control's label (`grep -rn "<label>" App/SpokenMarginsApp/Sources`) and see where it is placed. If the code puts it somewhere you haven't reached (further down a scroll, behind a menu, after a sheet), go there first. Quote the file and line in a FAIL that still stands.

Driving with AXe (no simulator panel), observed October 18 on iOS 26.5 with Xcode 27:
- **Always pass `--tap-style physical`.** The default style answers "completed successfully" and changes nothing on screen.
- **The first AXe call after a boot or a launch can fail** with "No translation object returned for simulator". Wait a few seconds and try once more; the second call worked both times.
- **The accessibility tree includes views covered by a sheet.** With the "Follow a few favourites" sheet open, the Library's Start buttons were still listed, and a tap on one landed on the sheet. Close sheets first, and check with the OCR reader or a screenshot what is actually on top.
- **Some identifiers appear twice** (a group and its button share one). AXe then refuses the tap; use the label or the point instead.
- **In `axe batch`, a selector tap right after swipes can miss** an element that is plainly on screen (the complete Terms' "Use iOS Voice" button, reached from Settings), probably from a stale snapshot taken mid-scroll. Run the tap as its own command after the swipes, or pass `--ax-cache perStep`.
- **Long text is listed in full.** The complete Terms put every paragraph in the tree, about 7k characters; grep the ax-look output for what you need.

**Scripted journeys.** Some journeys also have a script: a UI test in `App/SpokenMarginsAppUITests/` that runs in the integration run, on probation until the Test Desk has seen it pass twice (`TestPlans/scripted-journeys.json`; rules in `docs/workstreams/test-lane.md`, Scripted journeys). A script never replaces the agent run or the owner's pass for the same journey.

Use a Library that already has content, not only a fresh install. Many of the worst bugs appeared only with real history: old containers, earlier builds' data, long episodes.

Steps are written in terms of what the listener wants, not exact button labels, so they stay valid as the UI changes.

**Starting state.** A journey step says where the listener starts, not only which screens they pass through (#4102). Name each of these that the step depends on:

- the item: not started, part way, at the end (99% and over), or marked complete;
- the listener's own Margins on it: none, or some, and whether any are friends' that they have not heard;
- the listener: first run or returning (a Library with history);
- what else is playing, and the entry point (Library row, item screen, Now, a link, the Share sheet).

A step that is true for "whatever state" (or "any", "every") must have a test for each state it names, or say which states have none. Unnamed states are where the owner's bugs have been: #4097 sat in "an item finished at 99%", which no step or test named. The states a PR or a Design comment must name are in [device-conditions.md](workstreams/device-conditions.md), "Listener history".

## J1 — Listen to an article

1. Add a web article, by pasting a URL (Paste on the Library card or in the Add sheet's field) or sharing from Safari.
   - Sharing from Safari: open the page, tap Share (in More on iOS 26), pick Spoken Margins. Pass: the card says "Sent <title> to Spoken Margins." and the page is in the Library with its text. "Could not read this share ... com.apple.property-list" is a fail: Safari dropped the preprocessor's result (#5338, #5522). The script `J1SafariShareJourneyUITests` runs this on https://example.com; the owner's own pages (darioamodei.com, the #5338 pages) stay with the agent run.
2. Start listening.
   - Pass: speech starts within a few seconds and the position advances.
3. Pause, lock the phone, then resume from the Lock Screen (owner step).
   - Pass: it resumes from the same sentence.
4. Read the article's text from More, step to another chapter and back without leaving the reader (#1579).
   - Pass: the chapter title changes and returns, a way back to the playing chapter shows while away, and playback is unchanged. The sentence being read is marked by a highlighter fill and a thick underline under every line it spans, in light and dark (#3736); the underline is what tells it apart, so check it without relying on the fill's colour.

## J2 — Podcast playback survives relaunch

1. Add a podcast episode and let it download.
   - Pass: once added, the Library row shows the episode's length, and the item screen's first pill shows the same length.
2. Play it, then scrub to about 20:00.
   - Pass: audio continues from 20:00.
3. Pause, force-quit the app, and reopen it.
   - Pass: the Library row and the item screen's length pill show the same length after reopening.
4. Scrub to a different point, or jump to a chapter, before pressing play. Then press play.
   - Pass: playback starts at the new point. There is no "seek failed" error and it does not jump back.

## J3 — Record a Margin and rejoin it

1. While a podcast plays, record a spoken Margin of about 10 seconds, then finish it.
   - Pass: the podcast resumes a few seconds before where it paused (3 seconds). An article, read live or played as prepared audio, resumes at the start of the sentence it paused in. The Margin appears on the item's timeline.
2. Keep listening for a minute, then open the Margin from the timeline and play it.
   - Pass: the Margin's own voice plays to the end.
3. Let the Margin play to its end. (The source was playing when you started the Margin.)
   - Pass: the source plays again by itself, where you were. It must not stay silent or stuck, and there is no Return to tap. On a podcast, your later spoken Margins play as playback reaches them. Stopping the Margin yourself leaves the source paused, and so does playing it over a source you had already paused. (Owner's call, 2026-10-14, #1538. "Play this moment" instead continues from its lead-in.)
4. Force-quit, reopen the app, and play the same Margin again.
   - Pass: it still plays. It must not say the recording is unavailable.
5. On the same podcast, go back a minute before the spoken Margin and write a Margin (the pencil). Go back before both and press Skim forward twice.
   - Pass: the first press lands at the written Margin with no lead-in and no voice, plays on, and the card says "Your Margin is here" with its words. The second press starts the spoken Margin's moment. A burst of written Margins a few seconds apart takes one press, and the card shows each one's words as the episode reaches it (#4938).
6. Open the episode's item screen, tap Start over, play, and record one more Margin. Then go back to the item screen (#5533).
   - Pass: the item screen's Margins pill shows the same number as the Library row and Share ("N of N selected"), after the second listen and just after Start over; the Listening sessions rows add up to it, and Review Margins stays. While a friend's new Margins are introduced at the top, the pill stays hidden.

## J4 — Old Margins still play after an update

1. Install the previous shipped build and record a Margin on a podcast and on an article.
2. Install the new build over it. Don't delete the app.
3. Play both Margins, and use "play this moment" / context on the podcast Margin.
   - Pass: both voices play and the source context opens.

## J5 — Share podcast Margins with someone else

This journey needs two installs: the sender's phone and a second device or simulator as the recipient.

The owner's one-phone version, with prepared packets and an episode that shares its intro with another, is the [sharing test kit](sharing-test-kit/README.md).

1. The sender shares an item that has several podcast Margins.
   - Pass: the packet is created without an error. A Margin with incomplete positioning evidence is flagged, not silently dropped.
2. The recipient opens the packet. They have not added the podcast beforehand.
   - Pass: the episode's screen opens with no Import sheet, saying who sent how many Margins; the episode is in their Library, and the shared Margins are listed with a placement status (placed, or placed roughly). A file that fails its check opens nothing and says "This file couldn't be opened." (#3291)
3. The recipient plays a placed Margin.
   - Pass: a short two-note chime, then the sender's voice plays, labeled with the sender's name, and the recipient's episode is at the Margin's moment. The owner checks by ear that the podcast audio matches what the Margin is about.
4. The recipient plays an unplaced Margin.
   - Pass: the same chime, then the voice, and the app does not pretend to know the position. This holds when the Margin is tapped in the Timeline too (#932). A muted layer has no chime.
5. Import the same packet again.
   - Pass: the episode's screen opens and nothing more is said: no duplicate Margins and no duplicate episode.

## J6 — Import a Listening Edition from Shortcuts

1. Run the webpage → Ask ChatGPT → Assemble → Import Shortcut described in `docs/pkm-workflows.md`.
   - Pass: the app opens on the imported item with its chapters, and playback has not started.
2. Pass malformed output, for example ChatGPT prose around the JSON.
   - Pass: a readable error names the problem.

## J7 — PDF

1. Import a text-based PDF and listen.
   - Pass: headers, footers and "Downloaded on …" stamps are not read aloud, and body text is.
2. Record a written Margin, then reopen it later.
   - Pass: it opens at the right passage.
3. Word (#4594). Copy `Contracts/fixtures/word/plain-paragraphs.docx` into the simulator's Files (On My iPhone), then Library, **+**, **Import from Files**, and pick it.
   - Pass: a Text row titled "The Gettysburg Address" (the title in the document's properties, not the file name). Play reads "Four score and seven years ago…" and the clock advances. A written Margin shows on the sentence it was written at.
   - Also pick `password-protected.docx` and `old-format.doc` from the same folder: nothing is added, and the banner says why (a password; the older .doc format, save it as .docx).
4. Word with Margins (#4595). On the Gettysburg item from step 3, write two written Margins on two different sentences, then tap **⋯** on the item screen.
   - Pass: the menu has **Export Word document with Margins** (it is not there on a PDF item or on an article, and it is dimmed on this item before any Margin exists). The sheet "Word document with your Margins" lists both Margins in text order with "On its sentence", no page numbers, and the footnote. **Export 2 comments** opens the share sheet with `The Gettysburg Address (with Margins).docx`; Save to Files, then open it in Files' preview or Quick Look and record whether the comments show (recorded, not required). The original `plain-paragraphs.docx` in Files is the same size as before.
5. Table and figure cards on Now (#4588). Import a PDF that has a captioned table and a captioned figure (a paper from `research/C1/corpus/manifest.json`, CC BY), open Now and play.
   - Pass: the table's picture sits in the text just before its caption, the figure's before its caption, each a white card with a hairline edge and no words on it. While the caption is read, the card stays at the top of the text with the caption under it, then the text goes back to its usual line. Tapping a card opens the full-screen picture, **Done** returns, and the clock kept advancing. A PDF imported before pictures were kept, an article and a podcast show no card. VoiceOver reads a card as "Table 2, page 7" with the hint that playback doesn't change.
6. Picture-only figures (#4587). Copy `App/TestFixtures/picture-only-figure.pdf` into the simulator's Files, import it, and open Timeline.
   - Pass: a **Figure 1** row and a **Figure 2** row, each at its caption with the picture; tapping the picture opens the viewer and **Done** returns; touching and holding a row offers **View figure**. On Now, each card sits just before its caption and holds while the caption is read. A PDF imported before this change shows no figure row; importing the same file from Files again gives that same single item (#6970), now with both figure rows.

## J8 — Collections

1. Long-press a Library item, choose Add to Collection, and make a collection such as "HIST 210" on the spot.
   - Pass: the collection is listed with this item checked.
2. Open Margins and open the scope picker.
   - Pass: the collection is listed above the single items. Choosing it shows only the Margins of items in it, and Export Sessions starts with only those sessions selected.
3. Delete the collection from the same sheet.
   - Pass: its items and their Margins are still there.
4. Make a course across tabs (#4343). Make "HIST 210" again from an item's Add to Collection. On Following, long-press a followed show, choose **Collections…**, and tick "HIST 210" (its second line reads "In your Library"). Tap the HIST 210 chip, then the line "In your Library · 1 saved" under the chips; on the collection screen that opens, tap "In Following · 1 show".
   - Pass: each line opens the other tab on that collection's screen. Rename it from either screen and both tabs show the new name; the rename alert says "Renames it in your Library and in Following." Delete it: the item stays in the Library and the show stays followed.
5. A Following collection fills itself in the Library (#5583). On Following, make a collection "Space news" with two followed podcasts, and save one episode from each. In the Library, choose Collections, then All Items, then Collections again. Then on Following remove one of the shows from "Space news" and come back.
   - Pass: "Space news" is a collection row holding both episodes, with no filing step, and neither episode is listed loose. All Items lists each episode once, with "in Space news" on its line. Its long-press menu has Show in Following and no Delete. After the show is removed, its episode leaves the row and is still in All Items.
6. The row names what ▶ starts (#5584). In Collections, with a collection of three items where one is part way and one has no picture, read the collection's row, tap its ▶, and let that entry finish.
   - Pass: under the name, the row shows the title of the entry ▶ starts, on its picture (its media symbol when it has none) above two card edges, and "3 of 3 unfinished" (or "N of M unfinished"). While it plays, ▶ is a pause button and VoiceOver reads "Now playing: <title>". When it finishes, the row names the entry now playing and the count is down by one. A fully finished collection reads "✓ All N finished" with no title and ▶ is Play Again; an empty one reads "No items" with no ▶.

## J9 — Hear a friend's new Margins before carrying on

1. Listen to a podcast episode well past its start, save a Margin of your own, and pause. Get a co-op packet from a friend for the same episode, with one Margin from before the place you reached, and import it.
   - Pass: the item screen shows two choices, "Play" and "Skip to <friend>'s Margins · N min" (the friend's name when one named friend sent them, otherwise "the Margins"), when no new Margin sits behind the place the listener has reached (not started, or the Margin is ahead of the place). When one does, the two choices follow the place (#4125): "Hear <friend>'s Margins first · N min" and "Listen without them", or "Play from the start" when the place is the very end (99% up to, not including, 100%); J14 step 2 has the rows. The Margin is marked new in the Timeline. Each fact is on the screen once above the choices (#3855): one "From <friend>" (the sender line; the card's own line is dropped while the intro shows and there is one friend) and one "1 Margin · about 1 min" (no chip). Scripted for not started, with that count (`testItemScreenOffersTwoChoicesForAFriendsNewMargin`) ; part way is not scripted on the item screen (`testHearAFriendsNewMarginThenCarryOnWhereYouWere` uses the Library row's Continue question, not these two choices), and there is no script for finished or at 99% (#4097). `docs/item-states.md` lists which states are covered.
2. Press "Play".
   - Pass: the episode plays at once, with no question first, and the friend's Margin plays in place when the episode reaches it. Until it does, the pinned card says "Next Margin in N min" (whole minutes, no clock; "in N sec" in the last 20 s) and "Plays by itself when you get there." (a Margin at the sender's own clock, from a packet whose episode length differs from the playing copy's by 10 s or more, says instead "Your copy is about 35 seconds shorter than <friend>'s, so Margins may be that far off.", or "longer", or "so Margins may not line up." past 20% of the length (#4175); with no length on either side or a smaller difference it keeps "Approximate position: ads can differ between copies."; the Test Desk checks both with a sharing-test-kit packet whose `durationMs` is changed by 33 s and one left as is), and its button says "Skip to just before <friend>" ("Skip to just before it" with no name); tapping it jumps to the lead-in and the button becomes "Skip to <friend> now". One button, never "item" or "review"; the card is as tall as its words, with no blank row. A Margin from before the place the listener is at is not skipped: the big button then reads "Hear <friend>'s Margins first" and plays it, with no question (owner, 2026-11-12, #4125; J14 step 2). "Skip to <friend>'s Margins" plays it. (Continue on the item's row in the Library still asks whether to hear the new Margin first.)
3. Back out, then choose "Skip to <friend>'s Margins" on the item screen (or "Hear new Margins first" on the Library row's question).
   - Pass: the episode jumps to about 20 s before the friend's Margin and plays on. The card is pinned at the top of the Now screen and says "Margin from <friend>" ("Shared Margin" when the packet names nobody), and never "1 of 1"; with two or more Margins it counts "1 of 2". A short two-note chime, then the friend's voice. For a Margin the friend wrote, the chime is followed by the iPhone's voice saying "<name> wrote:" and then the words, and the card says "Your phone's voice is reading <name>'s words." (never that the friend is speaking). The owner checks by ear that the lead-in sounds natural and that the reading does not pass for the friend's own voice. At the largest accessibility text size (AX5) the card stays on the screen, no taller than 75% of it, with every button tappable and the dock's play button still reachable; `J9HearNewMarginsJourneyUITests/testTheMarginCardFitsAtTheLargestTextSize` scripts that for the lead-in and the playing stage (#3597).
4. Let the voice finish.
   - Pass: the episode plays on from where the Margin ended, with no jump back (owner, 2026-11-06). The one exception is a Margin from before the place the listener had reached (step 1): when the review ends, the episode goes back to that place and carries on. The Margin is no longer marked new.
5. Repeat with three new Margins, one of them close to another. Use "Skip this Margin" (while a Margin plays, even when more follow; it ends the voice and the episode plays on), "Skip to just before <friend>" then "Skip to <friend> now" (between Margins, to move to the next one) and, at a lead-in, "Stop Margins" once each. While a Margin plays there is no Stop, only "Skip this Margin", "Start a minute earlier" and the pause control (the second not at AX3 and above; a can't-play listening keeps its quiet Stop Margins, because it has no lead-in to leave from, and has no "Start a minute earlier"). The title does not move between the Margins. Also press "Start a minute earlier" once inside a lead-in (between "Skip to <friend> now" and "Stop Margins") and once while a friend's voice plays (#4171).
   - Pass: close Margins play without an extra jump back. Stop pauses the episode where it is; if no Margin of the review has played yet, it goes back to where the listener was. Pause and Stop behave as they do for "Play this moment". "Start a minute earlier" moves the episode a minute further back than the lead-in it was in (from the voice, a minute before that Margin's own lead-in), the countdown grows by about a minute ("Margin from <friend> in 1:19"), the voice stops at once with no second voice over it, the same Margin plays again when the episode gets there, and the count ("2 of 3") stays. It is never on your own Margin, never far out between Margins (where "Skip to just before <friend>" shows), and not shown when the lead-in already starts at 0:00. A friend's Margin playing by itself (no review) offers it too, and the press starts a one-Margin lead-in of a minute; the episode plays on after it. At the default text size every button reads whole; with Start a minute earlier the run-up has two rows (#5707).
6. Back on the Now screen with the episode paused before the friend's Margins (#4447), with the item's own Margins and the friend's both ahead, press the Skim arrows either side of the chapter title, then open the Margins tab and tap the play button on a friend's row and on one of your own.
   - Pass: both Skim arrows are on the screen as soon as the Margins are, with no tap or play first, and the forward one is bright. Each press lands where its words say (the next Margin's lead-in, or the Margin itself when already inside it; a friend's Margin that is never read aloud is a stop too, step 8) and the pinned card names the Margin. Each Margins-tab play button jumps to 30 s before that Margin and plays it. Your own written Margin's Go-to moves to its own place and plays on, and the card says "Your Margin is here" (#4938). A friend's Margin that is never read aloud (reading turned off by the sender or by you, no voice on this phone for its words, or no readable words) has a Go-to button in place of Play, with an arrow and "Go to this moment" for its label, and "Not read aloud" at the end of its detail line (#4934): its tap moves the episode to the Margin's own place, with no lead-in and no voice and no tone, and plays on; the pinned card on Now says "Margin from <friend> is here" with the Margin's words and a Dismiss, and goes when you Dismiss it, press Skim, scrub away or the playhead is 30 s past. A Margin that cannot play says why, in words, and never does nothing. Every Margins-tab play tap also leaves one `margin.tap` line (a Skim that lands on a friend's Margin leaves one too) in the Diagnostics export (`origin` own or shared; `outcome` started, waiting, refused or dropped; `reason` for the last three), so a tap that did nothing says why (#4447); check the line for each play tap. A Go-to tap leaves no `margin.tap` line. Report what each press did and where the playhead landed. Owner-found regression: build 37, 2026-11-17. Scripted for the case behind the listener (#4447): `testMarginsTabPlayReachesAFriendsMarginFromFarPast` (the friend row's Play, saved near 20:00, the friend's Margin at 5:00, "Listen without them") and `testSkimArrowsAreOnTheNowScreenAndGoBackToAFriendsMargin` (both arrows are drawn, backward is enabled and lands at the Margin). A third script covers a silent Margin's Go-to from the same position (#4934, `testMarginsTabGoesToASilentFriendMarginWithNoVoice`, which relaunches with `SPOKEN_MARGINS_UI_TEST_COOP_SILENT=1`; the episode lands at 5:00 and the card shows). None covers a Margin ahead of the listener or your own Margin's row. Skim stopping at a silent Margin is step 8.
7. The same on an article or PDF (#4447): import a friend's packet for an article in the Library, open the article, open the Margins tab and tap the play button on the friend's row.
   - Pass: the play button is enabled whenever the row shows a place, jumps the text to that passage and offers the friend's Margin there (the pinned card names it). A friend's Margin that is never read aloud has the Go-to button here too: it moves the text to the passage and reading carries on from there, with the Margin's words on the pinned card (#4934). A Margin with no place in this copy says why, in words, and never does nothing. With that friend's Margins switched off, the button is disabled for a Margin at a passage (and a tap by any other route says they are off). Before this the button was disabled for every Margin placed by its text, because it asked for a time in the item. Each play tap leaves one `margin.tap` line, as in step 6 (`shared/refused/margins_off` for a Margin whose friend is switched off).
8. Skim at a friend's Margin that is never read aloud (#4934): with the item screen's choice taken ("Listen without them"), the friend's Margin behind the listener (saved near 20:00, the Margin at 5:00) and again with the episode paused before it, press Skim backward and Skim forward.
   - Pass: a silent Margin is a Skim stop like a chapter. The press moves the episode to the Margin's own place, with no lead-in, no voice and no tone, and plays on (a paused episode starts playing), and the pinned card on Now says "Margin from <friend> is here" with the Margin's words and a Dismiss. The next press in the same direction goes on to the stop beyond it, or finds none, and never lands on the same silent Margin again, whether the seek landed a second early or the listener played a little on. A Margin the sender or you turned reading off for, or whose words no voice on this phone can read, behaves the same; turn reading back on and it is a voiced stop again, with its lead-in. The Skim press leaves one `skim.press` line with `outcome` `went_to_silent_margin`. Scripted for both directions (`testSkimGoesToASilentFriendMarginBothWays`; "never the same stop again" is checked by the app-hosted `testBackTwiceFromTheEndDoesNotRepeatTheSilentStop`, not by this script, which relaunches with `SPOKEN_MARGINS_UI_TEST_COOP_SILENT=1` and sits on probation). The article half stays with the Test Desk's run: there is no article co-op seed. That nothing is spoken is the owner's by ear.
9. The row door (#5704). From a fresh install, add the episode and open a friend's packet for it, go to the Library and tap ▶ on the episode's row (not Play on the item page). Then Back, ▶ again and "Start with unheard Margins". Repeat on a copy with a saved place behind the friend's Margin.
   - Pass: ▶ brings up the same arrival preview as Play on the item page ("<friend> left N Margins" and its starts), with nothing playing first and the Library left as it was under it. Back returns to the Library, nothing has played, and the item page is never seen on the way out. "Start with unheard Margins" plays the lead-in to the first unheard Margin. On the started copy the row asks "New Margins to hear" as before, and the preview does not show. Club, show and followed-show ▶ go the same way. Host-tested by `FriendArrivalRowStartTests` (the row's gate) and app-hosted by `testLibraryRowPlayOnAFriendsUnstartedItemOpensTheArrivalPreview`; no scripted journey.

## J10 — Everything local works with the product server unreachable

The offline check (#1842): no cloud is needed to listen, capture or export. Install a Debug build and launch it with the product server's host swapped for one that never resolves:

`xcrun simctl launch <udid> com.spokenmargins.native -SMServerHost offline.invalid`

Every server feature (server config, share links, Listening Maps, the bridge and source catalog, the guided tour) then fails as if the server were down, and the app sends the real server nothing. Release builds ignore the argument. Relaunch without it to go back to the real server.

1. Import an article and a PDF; play each with Kitten and with an iOS voice.
   - Pass: both play and the clock advances, with no wait on the network.
2. Record a spoken and a written Margin.
   - Pass: both show on the item.
3. Export a `.spokenmargins` packet and import it on a second simulator. While the Test Desk has only one simulator slot, reinstall the app on the same simulator and import it there.
   - Pass: the item and its Margins arrive, and each Margin opens at its passage.
4. While an item plays, open a share link: `xcrun simctl openurl <udid> 'https://spokenmargins.com/l/0123456789abcdef0123456789abcdef#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'`. The app still recognises the real host and fetches the packet from the swapped one. Keep the `#` part: a link without its key is called cut off before the app asks the server, so it would never test the network. If Safari opens instead of the app, the universal link didn't route on this simulator: report that, and don't count it as a pass or a fail. (The app has no way to create a share link yet, only to open one.) Then play a podcast episode, which asks for its Listening Map.
   - Pass: the share link shows a sheet headed "You're offline." with Try Again, Close and Get Help (#3801, #5268); Get Help opens the help at "The link or file won't open. What now?" with no network, and Done comes back to the same sheet; closing it leaves the item as it was, the map is quietly absent, and playback keeps going.

The script `J10OfflineJourneyUITests` runs part of this with the host swapped: it plays a seeded article and an imported PDF with the iOS voice, records a spoken and a written Margin on the article, builds and verifies the packet up to the import review, and opens step 4's share link. Hosted simulators never route the universal link, so the script hands the same link over inside the app's own scheme, `spokenmargins://ui-test-share-link?url=<the link, percent-encoded>`, which only a Debug UI-test launch accepts (#1842). Importing an article yourself, Kitten, the second simulator and the Listening Map stay with this agent run, and a script pass never stands in for it.
5. On a Library that holds a reply box (a link made with `SM_LINK_REPLIES` on, J12's browser variant), bring the app to the front and pull to refresh on Following (#4675).
   - Pass: nothing shows and nothing stops playing. Relaunch without the swapped host: the next time the app comes to the front, any answer waiting in the box arrives once, with its banner.

## J11 — A new listener reaches a first Margin

The first minute (#2855, #2854). Start from a fresh install: delete the app from the simulator (not just a relaunch), install the candidate, and launch it. Write each step as what the listener wants; the buttons are only where they find it.

Measure while you go. Start a stopwatch at the first launch, and count every tap from that moment. Report, for each of the two finish lines below, the seconds and the taps, next to the previous candidate's numbers from the last J11 report (the Test Desk keeps them in its journey notes). A candidate that needs more taps than the previous one, or more than 6 to the first Margin, is a failure of this journey even if every step passes.

1. Open the app for the first time and pick something to hear: tap Just listen under the four pictures, then on "What do you want to hear first?" tap A podcast, then Listen on a show.
   - Pass: the screen opens on the four pictures (Grow your notes, Write your essay, Give feedback, Keep in touch), one playing at a time, with "Guided start · 1 of 3" and Skip, and no drawer opens by itself. A podcast named this way takes one more tap than before #6008 (6 to the first Margin is still the ceiling); the baseline resets with this change for that reason only. Listen starts that show's newest episode without a visit to the Library, and Now Playing shows "Guided start · 2 of 3".
   - Finish line 1: audio is playing. Record seconds and taps from launch. Whether it is audible is "owner to confirm".
2. Open the app for the first time again, tap Just listen, then How it works.
   - Pass: the Terms screen comes first, one short screen with both buttons in view; accepting or choosing the iOS voice plays the Welcome.
3. While audio plays, add your first Margin.
   - Pass: exactly one prompt, "Say what you're thinking", asks for it, at the first paragraph break (on a podcast, the first chapter within five minutes, else after a minute), not as audio starts. The eyebrow reads "3 of 3" and Add a Margin has a ring. The tour coach and the checklist strip are not on screen with it. Tapping it explains the microphone in a sentence, then iOS asks. Allow it (a test simulator always allows, per AGENTS.md): the recording starts, and saving it puts the Margin on the item. The prompt does not come back. Guided start done once your Margin has played back (#5873): hear it land plays it ("Your Margin in 0:05", then your voice), and only then does the eyebrow say "Guided start done" for a moment, then go. Stopping the playback before it is heard ends the guide quietly, with no done line.
   - Finish line 2: the first Margin is saved. Record seconds and taps from launch. Microphone behaviour on a real phone is "owner to confirm".
4. Repeat step 3 from a fresh install, and answer "Don't Allow" to the microphone.
   - Pass: a written Margin opens at the same place, with a line saying the microphone is off.
5a. From a fresh install, tap each picture (#6008): Grow your notes and Keep in touch show something to hear; Write your essay and Give feedback open Files (or the sample paper). After the first Margin that fits, Grow your notes shows "your note", the essay "Your page has begun", feedback "Send the paper back" on pause, Keep in touch "Send this Margin".
5. From a fresh install, try the other tiles after Just listen: An article (copy a link, tap Paste) and A PDF or doc (pick a PDF in Files). Each plays what was picked after the Terms. Offline, after Just listen, the taster rows (which say "You're offline"), See all, A podcast and An article dim where they are; nothing moves and there is no strip.
   - The article's other route (#5837): with nothing copied, An article › Save pages from Safari › Try it on a sample page opens the real iOS share sheet over the coach; More › Edit › + by Spoken Margins › ✓, then tap Spoken Margins. The coach turns to "Saved to your Library" with Marginalia, and Play it plays it after the Terms. Pass: the share sheet lists Spoken Margins (in the row or under More), the coach's picture and lit step move together, Skip closes it, and once a share has arrived the article sheet no longer shows the button.
6. Open the Library after the first Margin, and open the other tabs (#5873, #5836).
   - Pass: Library: Getting started, the Margin row ticking; no tour row or strip; the Add sheet's two tiles and its paste bar; no Export until a Margin exists. In order, "Getting started" lists "Make your first Margin" (Try it), then the row that fits the tile picked (An article: "Save pages from Safari", Set up, which opens the Save pages from Safari coach; otherwise "Follow a show you like", Browse), then the other. The Margin row shows ticked on this visit and is gone from the next. The Add sheet (the plus) shows Find a Podcast and Import from Files, with the paste-or-type bar ("Paste text or a link") at the bottom, and nothing else until the first Margin has been heard back. The Margins tab shows no Export button until a Margin of your own exists. Listening options shows no Conversation panel during the first session. Help (Settings › Help & Diagnostics) opens on "How it works · 2 min" and the open Getting started rows.
7. Fresh install; before opening the app, share a page from Safari (Share, then Spoken Margins), then open it (#5626).
   - Pass: the pick opens on "You sent this" with that page's title, site and length on one card, and no "Added … to Library." banner over it. Play, then Agree on the Terms: it plays, with "Guided start · 2 of 3". "Pick something else" shows the four tiles; Skip lands on the Library with the page as a row.

The script `J11FirstMinuteJourneyUITests` runs steps 2 and 3 with stand-in microphone and speech services (`SPOKEN_MARGINS_UI_TEST_FIRST_RUN=1` wipes the defaults and the Library, then seeds nothing), asserts the Terms buttons are reachable, and attaches the seconds and taps. A podcast, an article and a PDF need the network or Files, so step 1, step 5, the real microphone prompt and the "Don't Allow" fallback stay with this agent run, and a script pass never stands in for them.

## J12 — The sharing loop, from the sender to a friend and back

The whole loop (#3222, part of #3216), with an eye on the human side: how many taps, how long each wait is, and where a first-time friend could get lost. It needs two installs (a second simulator), or a prepared packet in place of the friend ([sharing test kit](sharing-test-kit/README.md)). Count taps and time each wait with a stopwatch, and report both for every step.

1. The sender adds a podcast episode by searching for its name, and plays well into it.
   - Pass: the episode is in the Library and plays. Record taps from launch to the first audio.
2. The sender records two Margins, one after the other.
   - Pass: each saves on the item without leaving the playback screen, and the episode carries on. With a third Margin recorded, the sender taps the star at the right of two of the three rows in Nearby Margins (the Margins pane has the same star): each fills at once, its row reads "My Margin · Starred", the episode does not pause, and no sheet opens (#4173). Share then starts from the two stars, both included in the list. With nothing starred, Share starts with every Margin selected, as before.
3. The sender taps Share and sends the Margins to the friend.
   - Pass: the Share Margins list (#4647) shows every Margin in one column, each included card with all the words that go, and Share opens the system share sheet; "Preview what your friend gets" shows the file size. Record the packet size at this send, the seconds from Preview what your friend gets to the size showing, and the taps from the playback screen to the share sheet. The route is Share on the playback screen, then Share on the list (#1507): two taps, with no scrolling; more than two is a fail. From the item screen the route is Share in its header (or Share Margins in its options menu), then Share on the list (#4229): also two taps. Every Share of an item's Margins (the playback screen, the item screen and the Margins tab) holds your Margins from every listening pass of the item, not only the newest (#4688). With nothing of the listener's own to send, that Share shows the "Nothing to share yet" alert instead. The Export screen has Share at its top right, and the Share Margins sheet (not the reply sheet) has Export next to Cancel: each opens the other for the same item in one tap, without sending or writing anything (#5306). On a Margin recorded seconds ago on a podcast (#3839), the card opens with a clock step, "Finding the exact moment for this Margin. Keep the episode playing a few more seconds." while the episode plays, or "Play the episode for about 12 seconds…" when it is paused or another item plays; the same step sits above Share link in the pinned bar, and both go on their own when the sample lands, with Share never blocked. A Margin recorded seconds ago usually has no words yet either: its card then starts with a words step, "Getting this Margin's words ready. It's added when they're ready.", the badge "Waiting for words", and the pinned line "Getting the words ready for your new Margin. A few seconds." (the only pinned line when both waits are on). When the words land, the card shows them with no step or badge and the sender stays where they are, unless the sender had typed their own words over the stand-in, which stay as typed (their other choices never hold the words back); a Margin shared before they land goes with its stand-in words. Record a capture of the card with the step showing, one with it gone, one with the words step showing then gone, and one of an older podcast Margin, which shows the quiet "find this Margin by its words" note and no step. Then each included card reads, top to bottom (#4647): the header row (Starred or Margin, the version, and the Included switch; a tap anywhere on it switches the Margin in or out), the steps, "Your words" (or "Your words, with changes") and all the words, the change summary, "Show what changed" or "Edit words", the cleanup line, "Your friend gets" as a menu with its caption, one Listen button named for the version (none with Words only), the run-up row where #4171 adds it, and "More for this Margin". With cleanup on, the words show cleaned at once and only "Listen without ums" and the preview row wait for the voices; Share tapped while they are made shows "Getting N Margins ready…" with "Stop sharing", then goes on by itself. Count scroll reversals from opening the list to the share sheet. On an item whose Listening Map has model-written scene text and whose source isn't marked public (a PDF from Files after Prepare Listening Map), the list (Review on a reply sheet) shows "Listening Map titles and summaries for N scenes won't be sent, because this source isn't confirmed as freely available online." above the Margins, and Preview's What is included says "Listening Map included, without titles and summaries for N scenes"; on the tour's podcast neither shows (#4635).
   - Also save a copy of the packet to Files from the share sheet; step 8 opens it (#4910).
4. The friend (second simulator) opens the packet. They have not added the episode beforehand.
   - Pass: the episode appears in their Library and the Margins are listed. The Margins tab and the Now tab show the Margins without leaving the screen or restarting (#3263). Record the seconds from opening the packet to the Margins being listed. Opened from a link (not a file), the item screen shows one line under "From <sender>", "When you open these Margins, <sender> can see that you did.", with Don't tell <sender> (#5275); nothing is asked before Play.
5. The friend hears the Margins in both modes (the big button, and "Hear new Margins first").
   - Pass: a short two-note chime, then the sender's voice, at the right place in the episode. A Margin the sender wrote is read aloud by the iPhone's voice, introduced as "<name> wrote:", after the same chime; if the reading is still being made when the listener taps, a short "getting ready" line shows and the card stays up. It then plays, or a line says it could not be read aloud (a short note takes a few seconds; a stuck speech service takes up to about half a minute, or more for a very long note, and can take longer when earlier readings are also stuck). A note with nothing the voice can read (only emoji or only a link) is not offered at all. A note that no installed voice can read whole (a script with no installed voice, or Urdu, Persian or Kazakh letters the Arabic voice skips) is offered, then says "This Margin can't be read aloud on this iPhone.", stays new and plays nothing. Record the seconds from import to the first audio and the taps it took. The owner checks by ear that the voice and the place match.
   - A friend on a fresh install (#6008): their item opens first. Once they have heard every Margin that can play (or finished the item) and arrive on the Library with nothing playing, the four pictures show once, with Close and no eyebrow.
6. The friend replies to a Margin, in voice once and in writing once, then sends the replies back.
   - Pass: each reply is saved at that moment of the episode. Record the packet size at this send. The route is Share on the playback screen, then Share link (or Share in a build without links): two taps, with no scrolling, as step 3 (#3792). The sheet is headed "Share replies with <friend>" (or "Share your Margins with <friend>" when none of the new Margins is linked as a reply) and opens on its review with one row for each Margin going and no editor open until a row is tapped; the cleanup question does not appear; the first link shows "Share as a link?" once. Check it for an answer made within 20 seconds of the friend's Margin and for one made later. Under "Share replies with <friend>" the sheet says "These arrive marked new, so <friend> can hear just them." (#4785); "Share your Margins with <friend>" has no such line.
7. The sender opens the replies packet.
   - Pass: the item says who the replies are from and how many ("Replies from <friend>", "2 replies to your Margins"), with no line explaining what a Margin is (#3889). In "Skip to <friend>'s replies" each reply plays right after the Margin it answers (#3257), the written one read aloud as "<name> wrote:" and the words. When the episode plays on instead, a reply plays at its own place without the Margin it answers. The sender can reply again.
   - On an episode the sender has finished (catch-up, #4785): the big button reads "Hear <friend>'s replies · N min" and the second "Play from the start" ("Continue" part way through a re-listen). The big button plays each reply after the Margin it answers, then pauses right after the last reply instead of playing the episode on. The pinned card reads "You're caught up with <friend>" / "That's everything new on this episode. You don't need to answer.", with "Let <friend> know" (the share sheet with "Heard your reply on “<title>”.") and "Dismiss". The finished session is unchanged, and the episode leaves Unfinished.
8. The sender opens the saved copy of their own first packet from Files (#4910).
   - Pass: the banner says "Nothing new: these are your own Margins". The item screen shows no friend intro and no layer card for the sender. The Margins tab lists each of the sender's Margins once, under Mine, and none under Shared. Following has no row for the sender. The friend's replies from step 7 still count, still thread under the sender's Margins on the Margins tab, and on the Timeline still say which Margin they answer.

**Browser friend variant (#4675, [reply mailbox](design/reply-mailbox.md)).** Run it from a build with `SM_LINK_REPLIES` on (it follows `SM_SHARE_LINK_CREATION`) against a server with the `replies` switch on. In step 3 the sender taps Share link; the friend opens that link in a phone browser (Safari, or Playwright WebKit at phone width) instead of the app.
- 6a. The friend hears the sender's first Margin end (#5802). Pass: "Answer <sender>" shows with **Aa** and a mic in the bar above Write and Record for about 8 seconds while the episode plays on, with the sender's words in the line under Play, and nothing on the arrival screen before it. The friend taps the mic, speaks, and taps **Send to <sender>** (it replaces "Stop and save" on a link that takes answers): the episode doesn't jump back, "Sent to <sender>" shows in that bar with "They'll get it the next time they open Spoken Margins." in the line under Play, and playback resumes. On a fresh browser where the friend never answers, the card "Leave Margins on your own podcasts and articles" with **See what it does** and **Get the app** shows once after the sender's last Margin, in place of that bar and Write and Record; See what it does plays the four ink animations. Nothing that arrives on its own moves a button on Now or Margins (#6682).
- 6b. The friend records one Margin and writes one, ticks both and taps "Send to <sender>". Pass: the button reads "Sending…", then "Sent to <sender>. They'll get it the next time they open Spoken Margins.", and each row that went carries **Sent**. "Send as a file instead" stays offered. Reloading the page keeps the **Sent** tags.
- 7b. The sender brings Spoken Margins to the front (or pulls to refresh on Following); a sender who only shares podcasts, or chose "Use iOS Voice", has never accepted the voice Terms, and that must not matter. Pass: within a few seconds the top banner reads "<name> answered you on <title>" with Open, playback is untouched, and Open shows the item, headed "Replies from <name>" ("from a friend" with no name), where the big button ("Hear <name's> reply first · N min", or "Hear the reply first" with no name, as the Test Desk saw it) plays each answer after the Margin it answers. The friend card offers no "Tell <name> you got it" for an answer that came through the link. On the answer's card, About offers "Stop answers through this link" and "Report this answer". After Stop Answers, a second send from the browser shows "This link can't take answers any more. Send them to <sender> as a file instead." with the file button. Report with its toggle on hides the answer on the phone.
- With the server unreachable at 7b, nothing shows; the next time the app comes to the front (after 2 minutes) the answer arrives (see J10).

**Introduction link variant (#4784).** The sender makes the link on the Mac with `scripts/make-share-link --intro <packet>` (the only way to make one). The friend opens it in a phone browser.
- 6c. The friend plays the episode and writes one Margin. Pass: the saved card reads "Your Margin is saved in this browser. It stays here unless you share it."; the Share section is headed "Share your Margins", its caption reads "Your Margins stay in this browser. Share them as a file with anyone you like. They open it in Spoken Margins and hear each one at its moment.", its name hint reads "So whoever you share with knows who these are from. Kept in this browser.", and the sender's name appears nowhere in the section. There is no "Send to <sender>" button. Save as a file says only "Saved 1 Margin as <file>.". Closing the tab and coming back to the episode from Library shows the same words. Nothing reaches the sender.
- 6d. The friend opens the same link in the iPhone app instead (tapped, or pasted into the field at the bottom of the Add sheet). Pass: the item screen shows the sender line but not "When you open these Margins, <sender> can see that you did." and no "Don't tell" button, and pressing Play sends no `POST /l/<id>/opened`. After the friend writes one Margin, the pinned card reads "Your Margin is saved at <time>" and "It stays on this phone unless you share it."; Share opens headed "Share your Margins" with "Your Margins stay on this phone unless you share them. Share them with anyone you like.", and the sender's name appears nowhere on the sheet. A link the iPhone made (a conversation link) still shows the notice, "Share replies with <sender>" and "To send it to <sender>, tap Share below."

The script `J12SharingLoopJourneyUITests` runs step 2, step 3 up to the package details (not the system share sheet; it counts the taps and fails above two), and, with the friend's packet as a fixture (`SPOKEN_MARGINS_UI_TEST_COOP`, as J9), steps 4 and 5's offer, the in-place play and the Margins tab. It attaches the taps and seconds per step and the packet size. A test, `testFriendArrivalToFirstMarginSeconds` (#3788), opens the friend's item from the Library, taps "Skip to …" as soon as it shows and attaches the seconds from the item screen's first frame to the friend's Margin playing (about 10 s is the goal; it is reported, never asserted); the episode is already in the Library there, so the Files route with the episode absent stays with the agent run. A second test, `testAnAnswerOpensTheReplySheetOnItsReceipt` (#3792), records one Margin on the friend's item and checks step 6's sheet: the reply heading, one row, no editor, no navigator, Share reachable at one tap past the player's Share. The fixture imports the friend's Margin at launch, so the script cannot catch #3263 (Margins missing until a restart); step 4 of the agent run does. Adding the episode by search needs the network, the system share sheet and the second install are outside what a script can drive, and replying then importing back needs both, so step 1's search, step 3's share sheet, and steps 6 and 7 stay with the agent run. A script pass never stands in for them, and audible content stays with the owner. Two more methods script step 3's item-screen route (#4688): `testTheItemScreenSharesYourMarginsInTwoTaps` (Share in the header, the review, at most two taps, then ⋯ with Share Margins above Export, Export opening the Export screen, then Share on the Export screen opening the Share Margins sheet in one tap and Export on that sheet coming back to the Export screen for the same episode in one tap, #5306) and `testTheItemScreenSaysWhyWithOnlyAFriendsMargins` (the “Nothing to share yet” alert, and the item screen after OK).

## J13 — Following lists friends and shows together, newest first

Following puts every friend who sent Margins and every followed show in one list, ordered by what changed most recently (#3343, part of #3216). A friend sorts by the later of their newest Margin's recorded time and when the listener received the packet; a show sorts by its newest episode that no rule sets aside (with no rule on, simply its newest episode; #4046). Quiet shows stay in their own section below.

1. Use a Library with at least five friends and three shows. Some friends should be newer than some shows and older than others. Include one show with no episodes and one friend whose packet was recorded long ago but opened today.
2. Open Following. Record the rows top to bottom with each row's name and its second line ("3 Margins on 1 episode" for a friend, the new-episode count for a show).
   - Pass: friends and shows are mixed, newest first. The friend whose old packet was opened today sits with today's rows, not a month down. The show with no episodes is last among the shows. The Quiet section is below the list.
3. Tap a friend who sent Margins on one item.
   - Pass: that item opens directly.
4. Go back and tap a friend who sent Margins on several items.
   - Pass: an items screen opens, newest first. Each item shows its title, the Library's kind and source line, progress or played state, and "N Margins" with how many are new, in words. Tapping an item opens it.
5. Import a packet from a friend who gave no name (a nameless file, or the web page's "Your friend"), then open Following.
   - Pass: an "A friend" row sits first with "N new" tag on its initial, and tapping it opens the item (or the items screen when there are several). A friend who does have a name keeps their own row.
6. With an empty Library, open Following.
   - Pass: "You're not following anything yet" shows. With the offline profile, "Showing the last local snapshot" shows above the list.

Check the row text against #3291 ("Cole", "3 Margins on 1 episode") and that VoiceOver reads each friend row as "<name>, <summary>, N new" (the last part only when something is new). A show's "N new" sits on its picture (a friend's on the initial), "99+ new" above 99, and VoiceOver still says the exact count. A show's date and "In Library" each sit on whole lines, never broken inside a word. At the largest accessibility size the row stacks (picture and Play on top, or picture and › for a show with nothing to play; text at full width below), no title breaks inside a word, and the last row scrolls fully clear of the mini player. No step may rely on red or green alone. The ordering rules have host tests (`FollowingFeedTests`); this journey covers what they cannot: the built list, the quiet section and the items screen.

## J14 — Coming back to a friend's Margins after hearing the episode

A listener with history on an episode receives a friend's Margins (#4100, part of the flow audit; the owner met this on his phone on 2026-11-11, #4097 and #4098). No other journey starts from a listener who has already finished the episode. Each step says where it starts, in one line. Run each row on its own, from a Library that has the episode with the history named.

**Rows** (the listener's history on the episode):
- **Row 1, heard to the end:** a saved place at 99% (about 24:50 of 25:00). Continue resumes it at its end. By hand: play the episode, scrub to about 24:50 and pause.
- **Row 2, marked complete:** marked complete by hand, with no saved place. By hand: "Mark complete" on a fresh episode.
- **Row 3, not started:** no saved place, not marked.
- **Row 4, finished by listening:** the session reached 100%. Continue starts again from 0 ("Replay"). By hand: let an episode play to its end.
- **Last second (#5701):** rows 2 and 4, or a place at 98% or 99% on a completed episode, with the friend's Margin in the episode's last second instead of five minutes in. The item screen must still say "Play" and "Skip to <friend>'s Margins", and the Margin's voice must play. `J14LastSecondFriendsMarginJourneyUITests` checks the two buttons in all four states and plays the voice in the two completed ones at 98% and 100% (state matrix rows 17 and 37). By hand, also do this: load another item (an audiobook), open the friend's episode without starting it, and check the Lock Screen offers no "Next Margin" for it.

**Packet** is the friend's first packet unless a step says it is a reply to the listener's own Margin. **Entry point** is where the listener starts.

1. Start from a row above, with the friend's packet not yet imported. Packet: first packet, one Margin five minutes in, which is behind the place in row 1 and ahead of it in rows 2, 3 and 4 (a session at 100% starts again from 0, so nothing is behind it: `PlayRule.swift:143-146`). Import it. Entry point: the packet opened from Files or a share.
   - Pass: the episode is in the Library, and its row shows the friend's Margin as new. The Library's state filter hides an episode whose history is "complete", so use "All" to see it; note what the default view shows.
2. Open the episode's screen. Entry point: the Library row, then the item screen.
   - Pass, rows 2 and 3 (the Margin is ahead of the place or there is none): two choices, "Play" and "Skip to <friend>'s Margins · N min". The Margin is marked new in the Timeline. Pass, row 1 (the Margin is behind the place, which is at the end): the choices are "Hear <friend>'s Margins first · N min" and "Play from the start" (#4125). The big button plays the Margin with no question and then goes back to the saved place (owner, 2026-11-12: "If I haven't heard her margin before and I just imported her margins ... play should do that"); "Play from the start" begins at 0, with the Margin ahead and new. At a mid-way place with the Margin behind it the second choice reads "Listen without them" and resumes the place. Row 4 (finished at 100%) offers the same two choices as rows 2 and 3, "Play" and "Skip to <friend>'s Margins · N min", with the Margin ahead of 0 (`ItemListeningChoices.swift:144-155`); "Replay" shows only when no unheard friend Margin waits. Step 4 is the Library row's Continue, which asks (#4097).
3. Choose "Skip to <friend>'s Margins".
   - Pass: the episode goes to about 20 s before the Margin (about 4:40) and the pinned card says "Margin from <friend>" with a lead-in, then the Margin plays. The episode does not start at its end, and the clock is nowhere near the listener's old place.
4. Back out, and press Continue on the episode's Library row. Entry point: Library row Continue. Row 1 only, where Continue would otherwise resume at the end.
   - Pass: Continue asks "hear the new Margins first?" before anything plays (#4097, #474); it never lands at the end with the friend's Margins skipped. The question's second choice follows the place as the item screen's does (#4125): "Play from the start" when the place is 99% up to, not including, 100% (row 1), "Listen without them" at a mid-way place. Row 4 (Replay) and rows 2 and 3 (Continue plays from the start) ask nothing, and the Margin plays in place when the episode reaches it.
5. Leave playback to the Library.
   - Pass: the episode can be found again from the Library with the filter on "All", with its place or its completed mark as it was.
   - **Fails today, issue #3794:** in the Library's default view an episode that is complete (rows 1, 2 and 4: marked complete, or listened to 99% or more) is hidden ("Completed hidden"), and nothing there says where the friend's Margins went. Record what the default view shows after leaving playback, and do not count the default view as a pass until the issue closes.
6. Reply case: Start from row 1 or 4 after the listener has recorded a Margin of their own at 12:00. Packet: the friend's reply to that Margin. Import it. Entry point: the packet opened from Files or a share, then the Margins tab, scope Everything, filter Shared.
   - Pass: each reply is listed under its episode, and an item heading opens the episode's screen (step 2). The episode counts as finished, so its screen is in catch-up (#4785): "Hear <friend>'s replies · N min" and "Play from the start". The big button plays the listener's own Margin and then the reply, pauses after it, and the pinned card says "You're caught up with <friend>". A Margin started within 20 s of the reply's end is offered as a reply to it (#5238). The 99% or finished session is unchanged afterwards, and a new listening session holds the run.
   - Also pass (#4098, #4105): the Shared list groups by item, newest arrival first, with the caption "Newest arrivals first · Margins in play order"; each row reads "Name · time" and tapping one plays that moment (or opens its details when it has no place); on Mine, while friend Margins are unheard, the top row "N new Margins from <friend> · <item>" opens the item, and the Shared chip shows "N new". The owner's words, 2026-11-11: "no way to open up the item I was just sent by my phone that I want to listen to". Record screenshots of Mine (with the row) and Shared.
7. After step 1's import, from rows 1, 2 and 4 (an episode that counts as finished), with a Library that has newer items. Entry point: the Library tab with its default view and sort (Unfinished, Recently Added), then Following, then the Margins tab (#4101).
   - Pass: the default Library view lists the episode first, below the Continue row when another item is loaded, with the friend's Margins marked new. Following lists the friend first with "N new". The Margins tab shows the "N new Margins from <friend>" row on Mine and the episode's group first on Shared. Hear the Margins, and the episode leaves the default view again. Host test: `FriendArrivalDoorsTests` (SessionKit); the screens themselves stay with the agent run.
8. Catch-up on the Library row and the item screen (#4785). Start from rows 1, 2 and 4 after step 6's reply, and once from a re-listen at 40% after row 4. Entry point: the item screen, then the Library row's play button.
   - Pass: catch-up never shows the arrival preview, from the item screen's Play or the row's ▶, even on an item marked complete with no session (#5704). The item screen shows "Hear <friend>'s replies · N min" (or "Hear <friend>'s new Margins" when a brand-new Margin came with the reply) and "Play from the start", or "Continue" for the re-listen. The run pauses after the last reply and ends on the caught-up card. From the re-listen at 40%, the card adds "Play picks up where you were, at <the re-listen's clock>."; Play, the row's Continue, or a relaunch before Play resumes there, and a scrub first keeps the scrubbed place (#5238); "Stop Margins" mid-run shows no card and leaves the rest new. The Library row's play button asks "New replies to hear" with "Hear <friend>'s replies", the second choice by the item screen's rule, and Cancel. With one reply left unplayed, the card reads "<friend>'s replies have played" / "1 stays marked new." with only Dismiss. Host tests: `ConversationCatchUpTests` and `CatchUpPlaceTests` (SessionKit).

The script `J14ComeBackToAFriendsMarginsJourneyUITests` runs rows 1 (from the Library row, from the item screen's big button with a check of both button labels, and from the item screen's big button asking nothing, #4125), 2 and 3, one test each, each with its own history from the seed hooks `SPOKEN_MARGINS_UI_TEST_PODCAST_PLACE` (a saved place, in seconds) and `SPOKEN_MARGINS_UI_TEST_PODCAST_COMPLETED=1` (marked complete by hand). Both apply only to the launch that seeds the podcast; the relaunch with `KEEP_LIBRARY=1` and `COOP=1` imports the friend's Margin the way J9 does, so the import in step 1 and the packet's own file are not covered. The script checks steps 2, 3 and 5 for rows 1 to 3 and step 4 for row 1. It sets the Library to "All" because the default view hides a completed episode (#3794, step 5), so it proves the episode is findable once the filter allows it, and nothing about the default view; its step 5 asserts only that the Library row exists. Row 4 is seeded by `PODCAST_PLACE=1500` (the end of the episode, a finished session); the script does not run it yet, because no run has shown what its item screen offers. Step 1's import from Files, step 6 and the default Library view (step 5) stay with the agent run. A script pass never stands in for them, and audible content stays with the owner.

## J15 — Import a meeting transcript

A listener adds a transcript file from a meeting app (#2997, Design plan PR 4). Zoom gives a `.vtt` or a `.txt`, Teams a `.vtt` or a `.docx`, Meet and Webex a `.vtt` or `.srt`, Otter a `.txt`. The file becomes its own Library item, read aloud with the speaker named when the speaker changes, and it takes Margins. Open In and AirDrop (PR 5a) add steps 13 to 16; the share sheet (PR 5b) adds steps 17 to 21; Google Doc links and Meet's file names (#2998) add steps 22 to 27.

**Fixtures:** `WRITE_TRANSCRIPT_FIXTURES=1 swift test --filter TranscriptFixtureFilesTests` (in `Packages/SessionKit`) writes the eight fixtures, a Teams-style `.docx`, a short essay as `.txt` and `.docx`, and Meet's notes and transcript `.docx` under Google's names (#2998) to `artifacts/transcript-fixtures/`. Copy them into the simulator's Files (On My iPhone).

1. Library tab, **+**, **Import from Files**. The Add sheet's tile reads "A document, book, transcript, audiobook or Margins packet". Pick `teams.vtt`.
   - Pass: `.vtt`, `.srt` and `.docx` are selectable in the picker (greyed out before). The sheet closes. A banner says "Added <title> to Library." with **Play now** (**Play next** when something is loaded). The new row reads "about N min · Transcript" with a speech-bubble icon, at the top of Recently Added.
2. Open the row.
   - Pass: the screen is titled "Transcript". Under the title a meeting line reads, for example, "Meeting on Wed 4 Mar, 10:00 · under 1 min · Alice Example and Ben Sample" (the date form depends on the file: time of day only, or no start, for a file without a date).
3. **Start listening**.
   - Pass: Now Playing reads "Alice Example: Welcome everyone…", then "Ben Sample: …" when the speaker changes. The clock advances. No timestamp is spoken.
4. Add a written Margin (the pencil), then open the Margins tab.
   - Pass: the Margin's place line shows the meeting clock where a text item shows "paragraph N", for example "00:06 · Today".
5. Import `teams.vtt` again.
   - Pass: the same banner, no second row, the row back at the top of Recently Added. The Margin from step 4 is still on the item.
6. Import `generic.srt`, a Teams-style `.docx`, and the Zoom captions `.txt`, one at a time.
   - Pass: each is a Transcript row (the `.srt` and `.vtt` of one meeting are one item, because the id comes from the words).
7. Import the essay `.txt`.
   - Pass: a Text row, exactly as before this feature. The banner is today's.
8. Import the essay `.docx`.
   - Pass: a Text row, as for the essay `.txt` (#4594: a Word file that isn't a transcript is a document).
9. Pick `teams.vtt` and `notes.md` together.
   - Pass: one banner, "Imported 2 files." When one of them can't be added, it says "Imported 1 file. 1 couldn't be added: <name>."
10. Share the Margins of the transcript item from its Margins tab.
    - Pass: the review does not offer to include the whole text (a transcript is never embedded); it shows the line it shows for a text item the friend must supply.
11. Quick Folder: with the Zoom captions `.txt` in the folder, tap **Add and open** on it.
    - Pass: the transcript's item screen opens, and the file leaves the folder list.
12. Run J1, J3 and J7 step 2 on the transcript item.
    - Pass: they pass as for any text item.
13. In Files (On My iPhone), touch and hold `teams.vtt`, tap **Share** and pick Spoken Margins in the list of apps (or tap the file, then **Share**, then Spoken Margins; **Open In** reads the same on an iPad). Do it with the Library open, then again with something loaded in Now Playing.
    - Pass: the app comes forward on the screen it was on, with no navigation: a live session or a recording in progress is not disturbed. A banner says "Added <title> to Library." (with **Play now** when nothing is loaded, **Play next** when something is). One Transcript row, at the top of Recently Added.
14. Open the Zoom captions `.txt` and the essay `.txt` the same way, then `notes.md`.
    - Pass: the Zoom file is a Transcript row; the essay and `notes.md` are Text rows with today's banner ("Imported 1 source file."). No screen changes.
15. Open a `.csv` (any file with another plain-text type) with Spoken Margins.
    - Pass: nothing is added; a banner says "Spoken Margins can't add “<name>”. It adds meeting transcripts (.vtt, .srt, .docx, .txt) and text or Markdown files."
    - Also select two transcripts in Files at once and share them to Spoken Margins: both are added, one after the other, and neither is refused with "Another source is already importing."
16. Open the same `.vtt` from a file in iCloud Drive that is not downloaded.
    - Pass: it downloads and is added, or the banner says "“<name>” couldn't be read. If it's in iCloud Drive, open it in Files so it downloads, then try again." Nothing is left half-added.
17. In Files (On My iPhone), touch and hold `teams.vtt`, tap **Share**, and in the list of actions below the row of apps tap **Spoken Margins** (the share extension, with the waveform icon; not an app in the top row, which is Open In, steps 13 to 16). Do it again with `generic.srt` and a Teams-style `.docx`.
    - Pass: the card says "Sent <name without its extension> to Spoken Margins." and closes by itself (it stays until Done with VoiceOver on). Nothing is parsed in the extension. Open Spoken Margins: a banner says "Added <title> to Library." (with **Play now** when nothing is loaded), the screen is the one it was on, and there is one Transcript row at the top of Recently Added. With several files shared one after another before opening the app, one banner says "Added N to Library." (Selecting two files and sharing them at once copies only the first, as every other share does.)
18. Share the Zoom captions `.txt`, then the essay `.txt`, the same way.
    - Pass: the card says "Sent <name> to Spoken Margins." for both. In the app the Zoom file is a Transcript row; the essay is a Text row with today's banner. No screen changes.
19. Share the essay `.docx` the same way.
    - Pass: the card says "Sent essay to Spoken Margins." In the app it is a Text row, as from + › Import from Files (#2998: one Word rule everywhere). It is not added again at the next foreground.
20. Share a `.vtt` larger than 10 MB (`python3 -c "print('WEBVTT\n' + ('00:00:01.000 --> 00:00:02.000\nA: x\n\n' * 400000))" > artifacts/big.vtt`, about 14 MB).
    - Pass: the card says "“big.vtt” is larger than 10 MB, so nothing was added." with **Done**. Opening the app adds nothing.
21. Share `teams.vtt`, then force-quit Spoken Margins (swipe it away in the app switcher) before opening it. Open it, wait, then send it to the background and open it again.
    - Pass: one Transcript row. The banner appears once. The second foreground adds nothing.
22. Meet's files (#2998). Share `Budget sync - 2026_12_03 10_00 GMT - Notes by Gemini.docx` and `Design review - 2026_12_02 15_00 GMT - Transcript.docx` the same way.
    - Pass: the cards say "Sent Budget sync notes · 3 Dec to Spoken Margins." and "Sent Design review · 2 Dec to Spoken Margins." (the date in the phone's own form). In the app the notes are a Text row titled "Budget sync notes · 3 Dec", the transcript a Transcript row titled "Design review · 2 Dec".
23. A private Google Doc link, in the app (#2998). Copy `https://docs.google.com/document/d/<a private Doc's id>/edit`, then Library **+**, and tap Paste in the field at the bottom of the Add sheet.
    - Pass: the Add sheet shows "Send a copy from Google Docs" in place of its tiles: "This Doc opens only with your Google sign-in.", four numbered tiles (⋯ at the top, Share & export, Send a copy › Word, Spoken Margins), "Then, in your Library" over a dashed "Your Doc" row, and a pinned **Open in Google Docs ↗** (**Get Google Docs ↗** without the Docs app). The ring walks the tiles; with Reduce Motion on, nothing moves and the outlines stay. Back returns to the tiles. Nothing is added.
24. The same link from Mail or Notes: touch and hold it, **Share › Spoken Margins** (the share extension).
    - Pass: the card says "Opening the Google Doc…", then grows into the same four tiles, the first reading "Open it, tap ⋯", with **Done** at the top. Nothing is added when the app next opens, and it does not fetch the Doc again.
25. Share the same link with the phone offline, then open the app online.
    - Pass: the card says "Sent link to Spoken Margins." In the app a banner says "That Google Doc is private, so it wasn't added." with **Show how**, which opens the four tiles as a sheet.
26. An open Doc ("anyone with the link can view"), shared from Mail and pasted with the Add sheet's Paste.
    - Pass: no tiles. The card says "Sent <the Doc's short title> to Spoken Margins."; Paste closes the sheet. One row, titled from Google's file name.
27. A published Doc (`…/pub`), a Sheets link and a Drive file link.
    - Pass: the published Doc is read as a web page, as before. A Sheets or Drive link that asks for a sign-in says "Spoken Margins couldn't read this page: the site asked for a sign-in." with **Open in Safari**, and adds nothing (never a "Sign in – Google Accounts" article).

Not testable in a simulator: AirDrop from a Mac and a real iCloud download (steps 13 to 16). The owner's check is in the issue (C8 in `docs/design/live-sessions/SITUATIONS.md`). Also phone-only: that Spoken Margins is offered in the Share action list for a real `.vtt` and `.srt` from Files (the extension's activation rule matches `public.text`, `public.url` and Word).

Airplane Mode changes nothing (J10): the whole flow is local. The script for this journey is not written: scripts follow breaks found on the phone.

## J16 — Move a misfiled Margin from a live session to an item

A listener made Margins in a live session (a quick session from the Watch or the Action button, or a named one) that belong on a Library item (#4233, Design 7a). Move to an Item puts them on the item: at the place the item was playing when each was made, when that place was saved, and otherwise on the item without a place. The move can be undone from its banner.

**Starting state:** a podcast with a known length that has been played (J1), and a quick live session holding three Margins: one spoken while that podcast played, one spoken with nothing playing, and one Mark. A written Margin may stand in for a spoken one.

1. Open the live session, then its Margins pane.
   - Pass: the pane's header has **Move…** (`liveSession.margins.move.button`). Each Margin row offers the VoiceOver action "Move to an Item".
2. Tap **Move…**.
   - Pass: the "Move to an Item" sheet reads "Moving 2 Margins" (the Mark is not counted), with **Choose…** beside it. Under "Playing when you made it" the podcast reads "Was playing then"; other started items are under "Recently played". The search field reads "Search your Library".
3. Tap **Choose…**.
   - Pass: "Choose Margins" lists all three in the pane's order. The two that can move show a filled circle and VoiceOver reads them as Selected. The Mark is dimmed with "A Mark has no words or recording to move." and can't be ticked. Untick both: **Done** dims. Tick both again and tap **Done**.
4. Type part of the podcast's title in the search, in another case or without its accents.
   - Pass: the podcast is still listed. Type a word no title has: "No started item matches “<word>”."
5. Clear the search and tap the podcast.
   - Pass: the dialog asks "Move 2 Margins to “<title>”?" and says 1 will sit where it was playing and 1 had no playback place saved. The button reads "Move 2 Margins".
6. Tap **Move 2 Margins**.
   - Pass: the sheet closes. A banner says "Moved 2 Margins to “<title>”." with **Undo**. The live session now shows only the Mark.
7. Open the podcast's Margins tab and its Timeline.
   - Pass: the placed Margin sits at the time it was made (not at the podcast's resume point) and plays from there. The other reads "No place" and sorts after every placed entry. Neither is listed twice. The spoken Margin that had no words gains them once transcription finishes.
8. Back in the live session, tap **Undo** on the banner while it shows (or repeat steps 2 to 6 and then Undo).
   - Pass: "Margins put back." Both are in the live session again, with any words found meanwhile. The podcast no longer lists them.
9. Move one Margin from its own sheet: open a spoken Margin in the pane, tap **Move to an Item…** (`marginDetail.move.button`).
   - Pass: the sheet reads "Moving this Margin", with no **Choose…**; the back button returns to the Margin.
10. In a quick session that was never renamed, move every Margin it has (no Mark).
    - Pass: the session closes after the move and is gone from the list of sessions. Undo brings it back with its Margins.
11. Move a Margin, then star or edit it on the item, then tap Undo.
    - Pass: nothing changes; the banner says "Couldn't put the Margins back. They've changed on “<title>”."
12. On the finish card of a live session with Margins, tap **Move Margins to an Item…** (`liveSession.finish.move.button`).
    - Pass: the same sheet, with a **Cancel** button. With no Margins left, Line Up and Save as Notes are dimmed.

Not testable in a simulator: a Margin spoken on the Watch while the phone played, and a move interrupted by force-quitting the app (the next launch removes the moved Margins from the session before the Watch inbox is filed). The owner's check is on the issue. What the Watch side has and lacks in tests: [What no journey covers: the Watch app](#what-no-journey-covers-the-watch-app).

The script for this journey is not written: scripts follow breaks found on the phone.

## J17 — Your AI round trip

A listener asks their own AI (Claude, ChatGPT or another) for a crash course and brings the list back (#5472; four job tiles since #5604, Design 2026-12-03). Spoken Margins runs no AI; the listener copies the brief and pastes the reply.

**Starting state:** a fresh install (nothing followed, no list yet), online.

1. Open Settings › Connected Apps › Your AI.
   - Pass: "What should your AI help with?" over four tiles: New shows, Crash course, For a friend (plum), and Tidy my shows dimmed with "Follow a few shows first" (`yourAI.job.tidy`, not a button). Under them, "Bring it back": **Paste your AI's reply** with no "Last" line, **Choose a file**, and Quick Folder reading "Not chosen". The footnote reads "Nothing goes to an AI unless you copy or share it."
2. Tap **Crash course** (`yourAI.job.crashCourse`).
   - Pass: a sheet on "What do you want to learn?" with example chips; Next (`aiBrief.next`) is off while the field is blank; three progress dots.
3. Tap the "Soil" chip (under the field: "Or attach a syllabus in your AI's chat."), Next. On "Where are you starting?" Next stays off until a pick; tap **Know the basics**, Next. On "How much time do you have?" keep **About an hour** (the others: An afternoon, A long day, Every morning), Next.
   - Pass: the brief reads "Your crash course brief", then one panel: "Soil" with its level and time ("… · about an hour"), **What you've heard** reading "Nothing heard yet" on a fresh install, and the **My Margins' words** switch, off (#5872). The buttons are **Send to My AI** (`aiBrief.send`) and **Paste your AI's reply** (`aiBrief.paste`); the toolbar's ⋯ (`aiBrief.more`) holds **Copy Brief Only**.
4. Tap ⋯ (`aiBrief.more`), then **Copy Brief Only** (`aiBrief.copy`).
   - Pass: **Paste your AI's reply** (`aiBrief.paste`) is the main button, with **Copy brief again** under it.
5. Put a valid titled reply on the pasteboard (typed into Notes, then Select All and Copy; simulator `pbcopy` doesn't reach the app), and tap **Paste your AI's reply**. Allow Paste if iOS asks.
   - Pass: "Reading your AI's reply…", then "In your Library" with the collection row, its first three entries numbered, and a pinned **Play All** (`aiBrief.playAll`); no banner shows behind the sheet. **Play All** starts the first item and closes the sheet; back on Your AI, the Paste row reads "Last: <title> · today".
6. Copy the brief itself (Copy brief again) and tap **Paste your AI's reply** on Your AI.
   - Pass: the prompt message shows, and nothing is added.
7. Copy a reply without its `schemaVersion` line and use + › Paste.
   - Pass: "Your AI's list is missing its format line. Ask it for the JSON block again, in the format from the prompt." shows, and no text item is added.

7. With Settings › About › Labs › **Find the good parts with your AI** on (`labs.goodParts`), open a text item of 20 minutes or more (`Contracts/fixtures/link-list/long-essay-with-appendices.txt` brought in as text) and tap ⋯ › **Find the good parts** (`item.menu.findGoodParts`). Tap **Ask your AI** and close the share sheet, then copy `Contracts/fixtures/link-list/brief-with-stops.json` (its one entry with stops applies to the open item) and **Paste your AI's reply** (`goodParts.paste`) (#5475).
   - Pass: the sheet goes large with "3 stops from Claude", the strip with three dots, three rows (`goodParts.stop.1` to `.3`), and two under "Not found in this copy". **Add 3 stops** (`goodParts.add`) closes it; ❯❯ on Now lands on stop 1 with the card "Stop from Claude is here" and "1 of 3", and the scrubber shows three ticks. Playback and the listener's own Margins are unchanged.

8. Research stops (#5872). Copy `Contracts/fixtures/link-list/research-with-stops.json` and **Paste your AI's reply**, then open the collection it makes in the Library.
   - Pass: the detail line ends "· N stops from Claude"; the header's first button is **Play the Stops** (`library.collection.playStops`), then Play All; Add to Queue is in ⋯; each source with stops has dots and "2 stops · 1 heard before" under it; the foot reads **What next?** (`library.collection.whatNext`).
   - Tap **Play the Stops**. Pass: the first source opens at its first stop with the card "Stop from Claude is here", "Stop 1 of N" and **Next Stop** (`stopCard.nextStop`); the mini-player reads "Stop 1 of N". Tap **Next Stop** until the last stop of the first source, then once more: the next source opens at its first stop. A podcast stop's card says "is about here". On the last stop there is no Next Stop and the count ends "· Last stop". Doing nothing keeps the source playing.
   - Tap **What next?**: the sheet "The next round" shows the sources line, "Your N Margins here" with its switch on, "Stops you skipped", and **Send to My AI** (`whatNext.send`).

Not testable in a simulator: what a real AI does with the prompt (asks first, then lists) and which share targets take the prompt and the file together. The owner's real-use proof is on the issue.

The script for this journey is not written: scripts follow breaks found on the phone.

**Variant: New shows** (#5474). A listener asks their AI for a named collection of shows and follows it.

1. On Your AI, tap **New shows** (`yourAI.job.newShows`).
   - Pass: a sheet opens on "What should the collection be about?" with the example chips; Next (`aiBrief.next`) is off while the field is blank.
2. Tap the "Space news" chip, Next, tick **Podcasts**, Next, keep **A handful**, Next.
   - Pass: the brief reads "You'll get back", "Space news", "Up to 5 shows · a collection on Following".
3. Tap **Copy brief to my AI** (`aiBrief.copy`).
   - Pass: the first circle reads "Copied", and the button becomes **Paste your AI's reply** (`aiBrief.paste`).
4. Put `Contracts/fixtures/link-list/follow-list-v1.json` on the pasteboard (typed into Notes, then Select All and Copy) and tap **Paste your AI's reply**.
   - Pass: the preview "Space news" is pushed in the sheet: first row "New collection “Space news”" with "2 shows · on Following", both shows under New, and **Follow 2**.
5. Tap **Follow 2**, then the collection row on the result.
   - Pass: "Following 2 new shows"; the row closes the sheet and shows the "Space news" collection on Following.
6. Copy plain chat text and tap Paste on a fresh brief.
   - Pass: "That's the chat, not the collection yet. …" in the ochre box; nothing is added.

**Variant: Tidy my shows** (#5604). A listener with followed shows asks their AI to group some of them.

1. With at least two shows followed, open Your AI and tap **Tidy my shows** (`yourAI.job.tidy`).
   - Pass: "Which of your shows go together?" with example chips and two progress dots.
2. Tap "Science", Next, keep **A full shelf**, Next.
   - Pass: the brief shows four of the listener's own show covers, "Science", "Shows you already follow · a collection on Following", and the lock line "The brief lists the <n> shows you follow."
3. Tap **Copy brief to my AI**, paste the brief into Notes.
   - Pass: it lists each followed show as "name — link", with the links the app follows.

**Variant: For a friend** (#5604). Name left blank: the brief reads "For a friend", "About an hour · a collection in your Library"; a pasted titled reply shows "In your Library" as in step 5.

## J18 — Rules from your AI round trip

A listener sends their own listening to their own AI, talks it over, and turns on the rules it writes (#4050). Spoken Margins runs no AI; the listener shares a file and pastes the reply back.

**Starting state:** at least one followed show with episodes, and something played or added in the last 30 days. No rules reply read before (the Talk card shows in full). For step 8, one of the listener's own Margins.

1. Following › the Collections button (top right) › **Rules**.
   - Pass: the soft-green **Talk it over with your AI** card is above Suggested (`rules.talk.talk`), with the three-tile strip and **Send my listening**.
2. Tap **Send my listening** (`rules.talk.send`).
   - Pass: the **Send my listening** sheet shows the file as a picture: "Last 30 days · <from> – <to>", the played, shows and Margins counts, up to three shows with "<f> of <n> finished", Margin chips as grey bars, and "How to write rules for Spoken Margins".
3. Tap **View ›**, then Back. Turn on **Include what my Margins say**.
   - Pass: "Your listening file" shows the Markdown with "## For your AI" and one JSON block; with the switch on, the chips show the newest Margins' first words.
4. Tap **Send to my AI** (`sendListening.send`), then pick Save to Files (or any target) and finish.
   - Pass: "Preparing…" briefly, then the share sheet with `Spoken Margins listening <date>.md`; after it finishes, the sheet closes and the card reads **Waiting for your AI’s rules** with **Paste reply** and **Send again**.
5. Put a reply holding a valid `spokenmargins.rules` block on the pasteboard (typed into Notes, then Select All and Copy; `Contracts/fixtures/ai-rules/listening-rules-valid.json` with a real follow id and collection name), return, and tap **Paste reply** (Allow Paste if iOS asks).
   - Pass: "Reading…", then a **From your AI · <time>** group with one card per usable rule: its sentence, the AI's reason, "Would skip <m> of the last <n>" (or mark) with up to two titles, **Turn on** and **No thanks**; unusable rules under "<n> couldn’t be used" with reasons.
6. Tap **Turn on** on one card and **No thanks** on another.
   - Pass: the first card leaves and its rule is in On with "From your AI · <time>"; the second leaves; after the last card, the Talk card comes back as **Talk it over again**. The show's screen gains "Skipped by your rules (N)" for a skip rule.
7. Copy plain text with no rules block and tap **Paste reply** again (from Talk it over again › Send my listening › finish, to get the waiting card back).
   - Pass: "No rules in that copy. Ask your AI for “the rules block for Spoken Margins”, then paste again." in ochre, nothing changes.
8. With a reply whose `worthSending` names one of the listener's own Margins, paste it through + › Paste.
   - Pass: the Add sheet closes, Following opens Rules, and **Worth sending to a friend** lists that Margin drawn as a Margin; tapping it opens that Margin, where Share is.

Not testable in a simulator: what a real AI does with the file (asks first, then writes the block) and which share targets take a Markdown file. The owner's real-use proof is on the issue.

The script for this journey is not written: scripts follow breaks found on the phone.

## J19 — Mix with other audio

A listener who likes music under their listening arms mixing in Settings, then turns it on for one item, lowers the other app and sets the voice level; nothing mixes by itself and opening the app never stops another app (#4677, #6018, #6326). Manual: no scripted test.

**Starting state:** "Show “Mix with Other Audio”" off (Settings › Listening), a music app installed, and two downloaded podcast episodes queued so one auto-advances into the next.

1. Start music in the music app, then open Spoken Margins with an episode paused on Now Playing.
   - Pass: the music keeps playing; no Spoken Margins card appears on the Lock Screen or in Control Center (#6326).
2. Settings › Listening: turn on **Show “Mix with Other Audio”**. Go back to the episode.
   - Pass: the player's secondary row shows **Mix**, off.
3. Tap **Mix** (it shows a checkmark), then Play.
   - Pass: the episode plays and the music keeps playing under it; Listening options then shows the **Spoken Margins level** slider and **Lower Background Audio**, off. The slider changes the voice's level. Mix works the same if tapped after Play.
4. Turn on **Lower Background Audio**.
   - Pass: the music lowers at once; turn it off and the music comes back to its level.
4b. From the Library, open an episode that is not next in the queue and tap **Mix** on it. Go back to the first episode, pause it and press Play.
   - Pass: the first still shows Mix on, with its level slider and Lower Background Audio, and keeps mixing with the music lowered, also after the Play. The other episode shows Mix on without a slider until it plays.
5. Let the first episode end into the next one in the queue (or skip to its end).
   - Pass: the next episode starts alone: the music stops, Mix is off, and the Lock Screen controls are Spoken Margins'. Mix belongs to the session you tapped it in, so it ended with the first episode's session. Open the first episode again and press Play: it also starts alone, with Mix off, because a replay is a new session. The other episode from step 4b, which you tapped before it started, still shows Mix on, and pressing Play on it mixes that one session only.
6. While the episode plays alone, start the music app with Spoken Margins in the background, and wait 30 s.
   - Pass: the episode pauses and stays paused; it never comes back over the music by itself (#6018). Play in Spoken Margins then resumes it.
7. Turn the Settings switch off while Mix is on.
   - Pass: Mix goes away from the player and the episode plays alone.

Not testable in a simulator: what is audible (the balance and the duck) and the background interruption in step 6; those are the owner's ears and a device.

The script for this journey is not written: scripts follow breaks found on the phone.

## J20 — Book club: start, invite, join, post, hear, hide, leave

A listener starts a book club, a friend joins it, both post Margins, and each hears the other's (#1799, [club mailbox](design/club-mailbox.md)). The Design asked for this journey as "J15 Book club"; J15 to J19 were taken by then, so it is J20. This is the path the real-use proof for #1799 follows. It needs two installs (a second simulator), and the proof is recorded on the issue.

**Needs:** a build with `SM_CLUB_CREATION` on (Debug builds and phone builds have it) and a server with the `clubs` switch on. With either off, nothing about clubs shows: the + sheet has no "Start a book club" row, and the check that follows is the first thing to run. Use test simulators only, and fixtures, never a real Library.

**Starting state.** Both simulators: returning listeners with a Library, the Terms accepted, online. The starter (simulator A) has at least two Margins of their own, on one item, with no club yet. The friend (simulator B) has no club. Neither has hidden anyone.

1. Gate check. On simulator A, tap + on Following.
   - Pass: the "Add to Following" sheet has a last row, "Start a book club", with "Hear friends' Margins on what you're all reading". With the build flag or the server switch off, the row is not there. Record which was on.
2. Start. Tap "Start a book club".
   - Pass: the "New book club" sheet shows the picture (your phone, a locked box, friends), "Club name", "Your name", the two lines ("Only people with the invite link can open it. We can't." and "To remove someone, start a new club.") and "What our server keeps". The button is off until the name has a letter. Enter a name and tap "Start club and invite". Nothing was sent to the server before this tap: record it from the server's count, not from the code.
3. Invite. The system share sheet opens with "Join <club> on Spoken Margins" and the link.
   - Pass: the link is `https://…/c/<id>#<key>`. Send it to simulator B (Messages, or copy it into a note). Close the share sheet. The club screen opens with the club name as its title, "Book club" above it, and one pinned button: "Post your Margins" (A has Margins) or "Invite friends" (A has none).
4. Join. On simulator B, tap the `/c/` link, or paste it into + › "Paste a link to a show, a list or a club" and tap Follow. Type the whole value, then screenshot before tapping (see the pitfalls above).
   - Pass: the Join sheet opens with "You're invited", "Join a book club", "Your name", "You'll hear everything posted so far." and "Join". It shows no club name yet: nothing is sent before Join. Tap Join. The club screen opens with the club's name and fills in as posts open ("Getting the club's Margins · N of M", then the rows). Following has a club row with a circle of faces. Once, open the link in a browser instead and tap the page's "Open in Spoken Margins": it reaches the same sheet.
5. Post. On simulator A, with new Margins on the club's items (or Margins made after starting the club), open the club.
   - Pass: the pinned button reads "Post N new Margins". Tap it. The "Post Margins" sheet lists each item with Margins not yet posted, the items holding them ticked, the club's faces, and "Everyone in the club hears these. A post can't be taken back." Tap "Post N Margins". The sheet closes with "Posted to <club>". The pinned button goes away (or reads "Invite friends"). Record the seconds from tap to the notice.
6. Hear. On simulator B, bring the app to the front, or pull down on Following.
   - Pass: the club row shows "N new" and its second line names the poster and the newest item. Open the club: the item is there with A's Margins under it, each with the unread dot, in the order of their moments in the item. Tap ▶ on one Margin: it plays in place, and the clock advances. Tap the item's ▶ instead: on an item B never started, the arrival preview ("<A> left N Margins") shows before anything plays, as from the item page (#5704); on one B has started, the new-Margins offer ("Hear new Margins first", "Listen without them") shows before anything plays. Tap the item's row: its item screen opens, and the item is in B's Library with the unread dot. The owner checks by ear that the voice and the place match.
   - Then B posts one Margin of their own (step 5 from B). On A, pull down on Following: A's own posts do not come back, and B's Margin arrives with "1 new". Record that neither phone shows a Margin twice.
7. Hide. On simulator B, long-press one of A's Margins in the club.
   - Pass: the menu offers "Play from here", "Hide this Margin", "Hide this sender" and "Report this Margin…", with none drawn red. Tap "Hide this sender": the message names the club ("Their Margins from <club> will disappear from every list and from playback on this phone. Nothing is deleted, and you can show them again in Settings."). Confirm. A's Margins leave the club screen, Following and playback. Settings › Hidden senders lists A, and Show again brings the Margins back.
   - Then, with A shown again, hide or report one of A's posts ("Hide this Margin" on each of its Margins, or "Report this Margin…" › Report) and open its item: no card from A, not an empty one (#5818). Settings › Hidden Margins › Show again brings the card back.
   - An answer through one of your reply boxes goes the same way: hide its last Margin, and its card goes too. The item's ⋯ menu then shows a section named for the answer ("Ana's answer") with "Report this answer" and, until answers are stopped, "Stop answers through this link" (#5818).
8. Leave. On simulator B, tap ⋯ › "Leave club".
   - Pass: it asks "Leave <club>?" with "The Margins you got stay, under each friend on Following. You can come back with the invite link." Tap Leave. The club row is gone from Following, and A's Margins that B received are listed under A on Following, with their unheard ones still new. Tapping the invite link again opens the Join sheet.

**Also check, once per run.**
- Offline: with simulator B offline, the club screen shows "Offline. What you have still plays." and Post is off. Back online, one pull clears the banner.
- Ended: after the server ends the club (a Test Desk club past its 7 or 90 days, or one the owner took down), the club screen reads "Book club · ended", shows the reason, keeps the threads playable, and pins "Start a new club".
- Report: ⋯ › "Report this club…" opens the report form, which says "Reporting ends this club for everyone in it." Do not send it from a real club.
- No push, no background fetch: a post made while B is closed does not show on B until B opens the app or pulls.
- At the largest accessibility size, the pinned button becomes the last row of the list, with the same label.

Not testable in a simulator: the system share sheet's real targets, a tapped `/c/` link from Messages on a device (it needs `/c/*` in the live app-site association, which the owner deploys after the build reaches testers), and what the voices sound like. The owner's phone step comes after the production `clubs` switch is on, and is "join a club the Test Desk made and hear a member's new Margin".

Host tests (SessionKit, real temporary files and SQLite): the club record, the new count and the ticked rule, the row's words, merging that keeps a club's layers apart from a friend's, friend rows that leave out club layers and take them back after Leave, ten members posting three packets each to one transport, the status mapping, and `/c/` link parsing. They do not stand in for any step here.

The script for this journey is not written: scripts follow breaks found on the phone.

## J21 — Margins on a book heard elsewhere

A listener hears an audiobook in another app or reads a paper book, makes Margins in live sessions over several days, and finds them all on one page for that book (#1989). This is the path the real-use proof for #1989 follows.

**Starting state:** no book items in the Library. A spoken Margin may be replaced by a written one.

1. Open Live (the live session screen) and look at the start screen.
   - Pass: four tiles, including "New audiobook" and "New paper book", and no "Pick up" list yet.
2. Tap "New audiobook", type a title and author, type a start time such as 1:02:00, and tap the start button.
   - Pass: the button reads "Start at 1:02:00" before the tap. The session starts and its header names the book.
3. Make three Margins, then tap End.
   - Pass: the End sheet asks where you stopped, with "Time in the book" and "+ Chapter". Leave it empty: "End at about …" shows an estimate from the start time and the session length. Type 1:41:20 instead: the button reads "End at 1:41:20". Choose to keep it in this book and save.
4. Open the book from the Library.
   - Pass: the Library row shows the book's cover tile and a start circle, and its line says where you stopped. The book page shows the session's range, its three Margins as cards each with "about" and a time, and a pinned "Start Session" button. The navigation title reads "Book".
5. Open Live again.
   - Pass: "Pick up" lists the book with "stopped at 1:41:20". Tap it, start, make one Margin, and End at a later time.
6. Open the book again.
   - Pass: the newest session's Margins are on top; the first session is a row below with its date and range. No Margin is listed twice. Long-press the older session: "Change Where I Stopped…" changes its end, and the row updates.
7. Open the Margins tab.
   - Pass: the book's Margins say where in the book they were made (a time or a page), never a percent.
8. In Live, tap "New paper book", start at page 112, make a Margin, End at page 130, and save as a new book.
   - Pass: a second book in the Library, its Margin reads "p. 112" or near it, and the first book is unchanged.
9. On the book page, ⋯ › "Edit Title and Author…", then "Mark as Finished", then "Mark Not Finished".
   - Pass: the title updates in the Library and on Pick up; a finished book leaves Pick up and comes back when marked not finished. "Share Margins" is still in the menu once.
10. Resume the newest session from the Watch board or the Lock Screen card (if available), make one more Margin, and End.
    - Pass: the session is filed back into the same book once; the book page lists it once.
11. ⋯ › "Delete Book" and confirm.
    - Pass: the book leaves the Library and Pick up; the other book stays.

Not testable in a simulator: a photo of a page taken on the phone, and Margins spoken on the Watch. The owner's check is on the issue. For the Watch side, see [What no journey covers: the Watch app](#what-no-journey-covers-the-watch-app).

The script for this journey is not written: scripts follow breaks found on the phone.

## J22 — Sleep timer with a queue

A listener with more queued falls asleep and playback stops where they said: at the end of the item, or after their minutes, wherever those fall in the queue (#5736). Manual: no scripted test.

**Starting state:** three downloaded podcast episodes A, B and C, with A open on Now Playing and B then C in the play queue.

1. Play A. Tap More, then the moon chip in Listening options.
   - Pass: the popover leads with **End of Episode** and A's minutes left (`playback.sleepTimer.endOfItem`), then four chips 15, 30, 45 and 60 min. End of Chapter shows only for an episode with chapters, before its last.
2. Tap **End of Episode**, then Done.
   - Pass: the popover closes, the moon reads A's minutes, and Now Playing's tag reads "Sleep at episode end". Reopen the moon: the readout, "Stops when this episode ends", a strip with the moon at the end of the first segment, **+15 min** and **Turn Off**.
3. Skip to the last few seconds of A and let it end.
   - Pass: nothing else starts. A banner says "Stopped at the end of the episode." The dock offers **Next**, and the Library's play queue still lists B then C.
4. Tap **Next**.
   - Pass: B starts from its own place and leaves the queue; C stays.
5. Set **15 min** with less than 15 minutes left in B, lock the simulator, and wait for B to end.
   - Pass: C starts by itself and the countdown carries on without resetting; the cue, fade and pause come inside C when the 15 minutes are up.

Not testable in a simulator: the cue and fade by ear, and real locked background playback; those are the owner's device.

The script for this journey is not written: scripts follow breaks found on the phone.

## J23 — Hear less of a followed show

A listener triaging a followed show's episodes says what they want less of from one **Hear less…** control, and finds every choice listed in Rules with its undo (#5875). Manual: no scripted test.

**Starting state:** two followed shows, A with at least three unplayed episodes whose titles share one word of four or more letters (say "crypto") and B with any episodes. Neither show is Quiet and no rule skips that word.

1. Following › New: long-press an episode of A about the word › **Hear less…** › **Not this episode**. Do the same for a second one (or swipe left and tap **Hear less…**).
   - Pass: the sheet closes at each tap; the episode leaves New; the top banner reads "Not this episode: <title>." with **Undo**.
2. Open **Hear less…** on the third episode about the word.
   - Pass: the sheet shows four rows, smallest first: Not this episode, Skip episodes about with up to three word chips, Quiet A, No more A. When the learner has suggested the word, its chip comes first with an ochre dot and the line "You passed on N about <word>" (else any word will do). Tap that chip: the sheet closes and the banner reads "Skipping A episodes about “<word>”." with **Undo**; A's screen gains "Skipped by your rules (N)".
3. Open **Hear less…** on any episode of A › **Quiet A**.
   - Pass: banner "A is Quiet." with **Undo**; A moves to Following's Quiet group. A's screen's **Hear less** row reads "Quiet · skipping “<word>”".
4. Following › the Collections button › **Rules**.
   - Pass: Talk it over and Suggested are above a **Hear less** group listing Quiet shows (1, A) and Episodes passed on (2, "Newest: <title>"); the word rule is in On. Open Episodes passed on, tap **Bring back** on one: it leaves the list. Back, open Quiet shows, tap **Hear as usual**: the list empties and pops back; A leaves Following's Quiet group.
5. On an episode of B: **Hear less…** › **No more B**.
   - Pass: banner "No more B." with **Undo**; B leaves Following. Rules › Hear less › Hidden shows lists B with **Show again**. Tap **Undo** on the banner instead (repeat the step to try it): B is followed again, back in its collections, and is not in Hidden shows.

Not testable in a simulator: a real followed show's feed over days (the owner's real-use proof on the issue).

The script for this journey is not written: scripts follow breaks found on the phone.

## What no journey covers: the Watch app

No journey or scripted journey runs the Watch app, and it has no test target of its own (#6526). What a host test reaches, and what still needs a real Watch paired with a real phone, is named here so it isn't left implied.

Host-tested in SessionKit, on the code the Watch app compiles by path:
- Which held Margins are handed to WatchConnectivity, and that one whose recording file is missing is skipped and keeps its row (`WatchRecordingFolder.sendable`, `WatchLinkGlueTests`).
- Adopting leftover recordings at launch, and never adopting one the Watch said didn't save or the listener deleted (`WatchRecordingFolder.adopt` and `orphanCandidates`, `WatchLinkGlueTests`, `WatchRecordingFolderTests`).
- The saved state's read, part by part (`WatchLinkStateFileTests`), and the ledger and board decisions (`WatchContractTests` and the other `Watch*Tests`).
- A scan that every WatchConnectivity callback and key-value observation is `@Sendable` and every delegate method `nonisolated` (`WatchCallbackIsolationGuardTests`). It checks the words, not the wake itself.
- `WatchLinkGlueTests` also fails if `WatchLink` makes those two decisions inline again.

Not covered by any test; only a person with a paired Watch shows these:
- Recording on the Watch microphone, the "speak now" and stop haptics, and the level bars.
- A recording across an interruption (a call arriving, Siri, another app taking audio). `WatchMarginCapture` has no interruption handler, so what the file holds afterwards is unknown.
- The two WatchConnectivity lanes end to end: a file transfer, the phone's "filed" answer and the recording's removal, the fast lane's reply and clock, and a hello after the phone comes back in reach.
- A background wake (`hasContentPending`) finishing its refresh task once the delivered answers are saved.
- The watch-face complication's one tap, and a phone Live Activity opening the Watch app from the Smart Stack.

## Writing scripted journeys

The Test Desk keeps this guide. Threads writing a first pass follow it, and the desk corrects it when a script teaches it something.

- **One script per journey.** Name the class after the journey (for example `J3RecordAndRejoinJourneyUITests`) and follow the journey's steps in order, one `XCTContext.runActivity` per step, so a failure names the step.
- **Find controls by identifier.** Use the app's `accessibilityIdentifier`s (`home.screen`, `playback.screen`, `playback.play.button`, and so on, dot-separated with the area first), never visible text, which changes with copy edits. If a control has no identifier, add one in the same PR.
- **Wait, don't sleep.** Use `waitForExistence(timeout:)` or an `XCTNSPredicateExpectation` on the state you need, with a timeout of a few seconds and a message that says what didn't appear. No fixed `sleep` except to prove that something does *not* change, such as a paused clock.
- **Starting state.** The hooks exist only in Debug builds; a Release build ignores `--ui-testing` (#517). A script launched with `--ui-testing` resets the app's library and seeds its own, so the desk runs scripts before building the journey library. Seed only through the `SPOKEN_MARGINS_UI_TEST_*` hooks, which `UITestingLaunchSeed` in SessionKit lists: `SOURCE_TEXT` for an article, `PODCAST=1` for a downloaded 25-minute episode, `PDF=1` for a generated PDF imported through the Files import, `PUBLISHER_VOICE=1` for an article that plays its publisher's own recording (a downloaded tone, "Harbour at dawn (publisher voice)") through a map that leaves its third and fourth sentences out, where a "Play from here" jump on a left-out sentence must light that sentence (#6744; the tone has no words, so this checks the light, not what is heard), `RECORDING=1` for a recorder that saves a real tone file and a fixed transcript, `KEEP_LIBRARY=1` on a relaunch that must keep what the first launch left, and `COOP=1` on that relaunch to import one new Margin from a friend ("Sam", five minutes in) onto the seeded podcast, `PODCAST_PLACE=<seconds>` and `PODCAST_COMPLETED=1` beside `PODCAST=1` for a listener with history on the episode, a saved place or marked complete by hand (J14), and `FIRST_RUN=1` for a fresh install that seeds nothing: the app's defaults and the Library are wiped, and the first-run flow (Welcome sample, pick screen, Terms, first Margin prompt) runs as shipped instead of being kept out of the way (J11).
- **What to assert.** What a listener could see: the screen, the item or Margin that is playing, a clock that advances or holds, a control that is there and enabled. Not audio, not exact times or percentages, not layout pixels, and not anything that "looks wrong" but isn't a state; those stay with the agent run and the owner.
- **Keep it short.** A script should finish in a few minutes. A long soak test is not a journey script.
