# Test Desk working notes

What a Test Desk session learned by doing, kept on disk so the desk can compact hard and start the next job from here
instead of from its own long history. [SKILL.md](SKILL.md) is the rulebook; this file is the how-to and the traps.
**After each job, add any new trap here** (one line under "Traps", with the date and the issue).

## Simulator pool

- The pool is in `~/Library/Caches/SpokenMarginsLane/desk-simulator-pool.json`. As of 2026-12-04 it holds
  `SM Lane Desk pool 1` (`43D45FA0…`) and `SM Lane Desk pool 2` (`85681B4D…`), iPhone 17, both healthy.
- Take one: `UDID=$(scripts/lane-sim-boot --pool 2>/tmp/pool.err)`. Stdout is only the UDID; the progress lines go
  to stderr. A first boot after an erase takes 1 to 3 minutes. Run it in the foreground with a 10-minute timeout,
  or in the background and wait for the task to end; don't poll it.
- Give it back once: `scripts/lane-sim-boot --done "$UDID"` (prints `released: watcher stopped, shut down, erased and
  kept in the desk pool`). A second `--done` can shut down another run that has since taken the device.
- Build before you take the device: a simulator slot halves the build slots, and nothing runs while a device boots.
- Never mute the Mac or set its volume (no `osascript … set volume`): on 2026-12-11 it muted the owner's AirPods
  again and again. Simulator sound is already pinned to BlackHole. If a run needs silence, mute the app or the
  simulator, never the Mac. Never change the Mac's default input or output.

## Two ways to check a screen

1. **Real taps (journeys, proofs).** Install the app, drive it with AXe (`axe tap --id … --tap-style physical`),
   read the screen with `scripts/ax-look "$UDID"`, and capture with `xcrun simctl io "$UDID" screenshot <png>`.
   Text size: `xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large` (AX5) and back with
   `large`. Use this whenever the request says "real use", a link, a file or a tap.
2. **Look harness (a screen's look only).** For "how does screen X look in light/dark at default/AX5" when the
   state is hard to reach by taps (a book club with a waiting post, a server answer). An XCTest mounts the SwiftUI
   view in a `UIWindow` with seeded records and prints each picture into the test log. It is not a real-use proof;
   say "look harness, seeded records, no taps" in the report.

## Look harness

Files: [look/ClubLookTests.swift.template](look/ClubLookTests.swift.template) (book club, PRs #5747 and #5790)
and [look/look_decode.py](look/look_decode.py).

1. In your own worktree, check out the PR head detached (`git checkout --detach <sha>`). The write guard lets a
   session write only in its own worktree, `artifacts/` and its scratchpad, so a new `lane-<sha>` worktree for the
   test file is refused: use the session's worktree and put it back afterwards.
2. Copy the template to `App/SpokenMarginsAppTests/ClubLookTests.swift`, keep or write the one test you need, and
   delete the header comment lines if you like. The project uses synchronized folders, so no `project.yml` or
   `xcodegen` step is needed.
3. Build: `../../../scripts/xcodebuild-lane -project SpokenMarginsNative.xcodeproj -scheme SpokenMarginsApp
   -destination 'generic/platform=iOS Simulator' build-for-testing > build.log 2>&1` (from a worktree under
   `.claude/worktrees/`). Check `grep -c "TEST BUILD SUCCEEDED" build.log`; a full build from clean is 5 to 8 min.
4. Take a pool device, then run only that test:
   `../../../scripts/xcodebuild-lane test-without-building -xctestrun .build/dd/Build/Products/SpokenMarginsApp_iphonesimulator27.2-arm64.xctestrun -destination "id=$UDID" -only-testing:SpokenMarginsAppTests/ClubLookTests/<test> > test.log 2>&1`.
5. Decode: `python3 .claude/skills/journey/look/look_decode.py test.log <main checkout>/artifacts/lane/<id> <prefix>`.
   It prints `ok <name>` per picture. Pictures are 2x; a `tall` mount is 804 x 4800, so crop before reading.
6. `grep "SMNODE <shot>" test.log` lists every label and identifier on a shot with its frame: read it before the
   picture, it is far cheaper and settles most "is X on screen" questions.
7. Clean up: `--done` the device, delete the test file, `git checkout -- <any app file you edited>`, `rm -rf .build`,
   switch back, `git status` clean.

Harness recipes:
- **Light and dark:** after `mount`, set `mounted.window.overrideUserInterfaceStyle = .light` or `.dark`.
- **AX5:** `ContentSizeCategory.accessibilityExtraExtraExtraLarge` in `mount`.
- **Before/after with no "before" screen on main:** revert just the changed line in the PR build, rebuild, rerun,
  decode with prefix `before-`. Sample pixel colours with PIL to report the change in numbers.
- **Seeding a club:** `makeModel()` in the template saves an episode, two friends' imported layers (Ana, Ben), own
  Margins and a joined club "Thursday Readers". Add more `ClubRecord`s with `store.saveClub`, then
  `await model.clubs.reloadRecords()`. A post waiting for its book is `waitingPosts: [ClubRecord.WaitingPost(seq:,
  lastTried:, firstSeen:)]`. Own Margins made after `joinedAt` are postable, so the pinned button reads "Post N new
  Margins" rather than "Invite friends" unless `joinedAt` is after them.
- **Face colour:** a name's face tone is FNV-1a of the folded name, mod 3, into plum, ochre, slate: "Ben" is ochre,
  "Ana" plum; an unnamed creator shows a "?" face.
- **Following list:** call `PaperSourcesState.shared.load(model:)` and set `model.followingShowListLoaded = true`
  before mounting `ExperienceSourcesScreen`, with a `CatalogDrawerModel(store: nil, …)` environment object.

## Uploading pictures

`SendUserFile` copies files into the project folder (`/mnt/project-files/`, flat, keeps the file name). Copy to
scratchpad names with the requested prefix first (`5747-…png`). A thread message attaches at most 6 files; the
rest stay in the folder. It can't make subfolders: a request for `/mnt/project-files/evidence/<id>/` lands flat as
`/mnt/project-files/<id>-<name>.png`; say so in the report.

## App-test attachments (XCTAttachment pictures)

When a request names app tests and their attachments: build as in Look harness step 3, take a device, run
`test-without-building ... -resultBundlePath <dir>/tests.xcresult -only-testing:SpokenMarginsAppTests/<Class>/<test>`,
then `xcrun xcresulttool export attachments --path <dir>/tests.xcresult --output-path <dir>/att`. The exported files
have generated names: map them with `manifest.json` (`suggestedHumanReadableName` to `exportedFileName`) and copy
to the requested names before uploading.

## Traps

- 2026-12-03, #5773: an id shared by two elements (`writtenMargin.text`) makes `axe tap --id` fail; tap the
  element's frame centre from `ax-look` instead.
- 2026-12-03, #5537: the first listen on a fresh install opens the Terms sheet and swallows the next tap; tap
  `terms.decline.button` ("Use iOS Voice"), then repeat the step.
- 2026-12-03, #5537: at AX5 a swipe that starts on the Follow-playback overlay doesn't scroll; start near y 250.
- 2026-12-04, #5747: the write guard refuses a command that writes a test file into a new worktree; the whole
  command is refused, so nothing is created. Use the session's own worktree (Look harness, step 1).
- 2026-12-04: `gh -R "$REPO"` with the repo in a quoted variable broke; pass `-R Spoken-Margins/spoken-margins-native`.
- 2026-12-04, #5790: a request's "expected" can miss a code path (pinned "Invite friends" vs "Post N new Margins");
  read the code, capture both cases, and report which one the request's state gives.
- 2026-12-04, #5625: a coordinator's named head can lag the PR (it named 1083167; the head was 0961521, a `PR:`
  request commit with no diff). Check `gh pr list -R Spoken-Margins/spoken-margins-native --head <branch>` and
  test the real head; say which in the report.
- 2026-12-04, #5625: a real Share as Link from a Debug build uploads to the live share server (Debug sets
  `SM_SHARE_LINK_CREATION`). That is the owner's server, so the desk doesn't do it; report it as not run.
- 2026-12-04, #5790: a PR gets no app build of its own, so its head may not compile. Build the exact head before taking
  a device. A before/after harness can use only APIs that `main` has too.
- 2026-12-04: `look_decode.py` needs its output folder to exist.
- 2026-12-06, #5601: simctl's text size names: `accessibility-large` is accessibility2, `accessibility-extra-large` is
  accessibility3.
- 2026-12-06, #5601: app tests that use `AccessibilityAutomation` can leave the device with an empty accessibility tree
  (`ax-look` prints nothing), even after an app relaunch. Do the taps first and the tests last, or take a fresh device.
- 2026-12-06, #5601: when an app test fails on a PR, run the same class on the PR's base, on the same device model,
  before saying who broke it.
- 2026-12-06, #5601: an iPhone SE isn't in the pool. `xcrun simctl create "SM Lane Desk SE <issue>"
  com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation com.apple.CoreSimulator.SimRuntime.iOS-26-5`, then
  `scripts/lane-sim-boot <udid>`; `--done` deletes it.
- 2026-12-06, #5601: `PlaybackPaneSwitchReachTests` can fail while the live player looks right at the same size. Its
  "scrolled out of view" means the dock is taller than its cap, not that the switch is off screen. Report both results.
- 2026-12-06, #5601: after the first written Margin a "Where should your Margins go?" sheet can open over the player and
  take the next tap. Since #5554 it has no Not now: tap the "In the app" row (`marginDestination.answer.keep_here`) or
  swipe the sheet down; the card then says "Kept in your Margins tab." for 45 s. With the keyboard up, save with `writtenMargin.save.keyboard.button`.
- 2026-12-06, #5601: `simctl openurl file://` is refused for a packet under `~/Documents` and works from the scratchpad.
- 2026-12-06, #5601: a friend's reply on one device: Share > Send as a file writes the packet to the app's
  `Library/Application Support/SpokenMargins/SharedPackages/`; copy it out, build a `coop-packet` plan whose `replyTo`
  is `margin-0001`, and open the result.
- 2026-12-06, #5810: after `xcrun simctl pbcopy`, Paste & go took the link. The system share sheet shows nothing in
  `ax-look`; tap the app's icon by position from a screenshot.
- 2026-12-07, #5898: to turn a simulator on its side with nobody at the Mac, run a throwaway UI test that only sets
  `XCUIDevice.shared.orientation = .landscapeLeft` (append it to a file in `App/SpokenMarginsAppUITests/`, never commit
  it). The app kept running and the side it was on stayed after the test; AXe worked after it. The simulator tool's
  `rotate` needs the owner's click for a new device.
- 2026-12-07, #5898: replaying a finished item never shows Mark complete. To check the dock past 75%, play a fresh one.
  Searching "one minute news" in Find a Podcast gives real 1-minute episodes.
- 2026-12-07, #5898: to drag the player's bar, `axe swipe … --duration 1.5 --delta 2` from the thumb; at 0.8 s with the
  default delta it didn't move. Read the bar's y just before, since a text-size change scrolls the dock.
- 2026-12-07, #5965: after a UI test run, terminating and reinstalling the app left `ax-look` empty and AXe taps not
  landing while the app was idle; a relaunch didn't help. A throwaway UI test that activates the app, sets `.portrait`
  and reads `app.buttons.count` brought both back.
- 2026-12-07, #5962: a SwiftUI section that fills its rows in `onAppear` on an empty `Group` never draws, and host tests
  still pass. Look at a new section on a fresh install.
- 2026-12-07, #5967: Settings rows drop their icon tiles at accessibility sizes, by design. Check tiles at
  `extra-extra-extra-large`, the largest size that shows them.
- 2026-12-08, #5971: an erased device's microphone follows the Mac's default input, which is the owner's real one. Right
  after every `--pool`, before installing the app, run `python3 ops/audio-loopback/sim_input_guard.py --pin "$UDID"`.
- 2026-12-08, #5971: `ax-look` also lists controls behind a sheet, so an id tap can land on the sheet. A script that kept
  tapping after a miss under "Where should this go?" started a recording from the real microphone. Stop at the first
  missed tap, and check that the sheet is gone before the next one.
- 2026-12-08, #5971: a hand-made device (the iPhone SE line above) booted by UDID gets no first-boot allowance, so one
  early SpringBoard restart stops it. Three in a row stopped that way. Use `--pool` or `--fresh`.
- 2026-12-08, #5514: a hand-made SE did boot on its one attempt (ready in 60 s). Use one only when the job needs an SE.
- 2026-12-08, #5514: on the SE on its side a swipe from y 50 or less opens Notification Center; `ax-look` still prints
  the app under it, and a tap can hit the Live Activity (it has a microphone button). Start at y 60 and check a
  screenshot when a swipe moves nothing. Close it with a swipe up from the bottom edge.
- 2026-12-08, #5685: on the article screen, start a scroll above the pinned Continue and Skip to your Margins buttons
  (y 410 on an SE); from on top of them nothing moves.
- 2026-12-08, #5971: at AX5, compare icons with the same ones at AX3. A fixed-size, clipped button cut the arrows off
  back and forward while the ids, labels and frames all read fine.
- 2026-12-08, #5978: after switching commits, a leftover `.build/dd` failed the build with "has no member", and a
  piped `grep` hid the failure, so the old app was installed and tested. Delete `.build/dd` first, and find
  `BUILD SUCCEEDED` in the log before installing.
- 2026-12-08, #5978: to tell a new fault from an old one, install the kept `main` build (`scripts/sim-build-latest`) on
  the same device and look at the same screen. It showed one fault was already on `main` and the other was the PR's.
- 2026-12-08, #5978: to judge a fade, record with `simctl io recordVideo`, pull every frame (`ffmpeg -fps_mode
  passthrough`, without `-frame_pts`, which overwrote frames) and measure the spot's brightness per frame. Check coming
  and going apart, several times each: a pill that faded in vanished in one frame going out.
- 2026-12-08, #5993: a simulator's main thread has an 8 MB stack, an iPhone's 1 MB, so a stack overflow that crashes a phone
  never shows here. `vmmap <pid>` on the `Stack … thread 0` line shows what was touched (resident plus swapped). To hold
  the app to the phone's limit, attach `lldb` after launch, `mprotect` the 16 KB page that ends 1,008 KB below the
  stack's top to 0, detach, then open the screen.
- 2026-12-08, #5993: measure in Release with `-xcconfig Config/PhoneBuild.xcconfig`; 89e4337 did not compile in Release
  without it. Debug can compile while Release crashes the compiler (#5996).
- 2026-12-08, #5993: `ax-look` came back empty after a UI-test turn and a relaunch; the next UI-test turn brought it back.
- 2026-12-08, #5993: a slow drag on the player's bar moved nothing; Forward 15 seconds taps did.
- 2026-12-08, #5993: from 6d42bcb on, every simulator launch sets the iPhone's 1,008 KB stack limit itself (#5995), so the
  `lldb` step above is only for older builds. `vmmap` shows the stack's size as 1008K when it is on. Launch with
  `SIMCTL_CHILD_SPOKEN_MARGINS_IPHONE_STACK_LIMIT=off` to turn it off and measure how far over a screen goes.
- 2026-12-08, #5993: a stack check that only resumes playback misses the item page. Tap a Library row too, with another
  item playing and with nothing playing; the phone crashed there.
- 2026-12-08, #6015: when `ax-look` is empty after a test run, do a UI-test turn and don't relaunch the app after it.
- 2026-12-08, #6015: Back, Share and the player's options menu can share an id with a second copy, so a tap by id fails.
  Take the tap point from `ax-look`.
- 2026-12-08, #6015: an image left by a stopped script is the previous one. Check the script finished before judging it.
- 2026-12-08, #6015: `--done` a device only after reading new notes from the coordinator. One more check on the same
  screens cost a fresh device and its items.
- 2026-12-08, #5989: to tell article order from newest-listen-first, put a newer listen's Margin between two older ones.
  One at the lowest place looks the same either way.
- Never tap `playback.interject.button` or a Record button without a fresh `sim_input_guard.py` pass chained in the
  same command (SKILL.md step 3a).
- 2026-12-09, #6017: on the simulator's Wi-Fi, opening or "Play now" on a podcast episode also downloads it, so the
  streamed-episode path (StreamedPodcastLandmarks, landmark clips in a packet) never runs on the desk. Say so, don't fake it.
- 2026-12-09: Diagnostics is Settings › Developer › expand "Developer tools", then `settings.diagnostics.button`.
- 2026-12-09, #5535/#6071: an image caption merges with the sentence after it, so "Next sentence" from a caption skips one.
  Pick a start sentence away from captions when checking step sizes.
- 2026-12-09, #5449: the Add drawer's episode search lives at Following › `sources.manageFeeds` › Browse; the first
  `sources.manageFeeds` tap often does nothing, so check the sheet and tap once more. With the Library search field
  focused, tab-bar id taps fail; dismiss the keyboard first. A query named in an issue can age out of the feed: check
  the feed and Apple's search, then use a current episode of the same shape and say so in the proof.
- 2026-12-10, PR 6092: a thread session's write guard refuses a separate `.claude/worktrees/lane-<id>` worktree; build
  in the thread's own worktree at the PR head instead.
- 2026-12-10: after `simctl install` and `launch`, `scripts/ax-look` can print nothing until a UI test touches the app.
  Running any XCUITest once (the rotate test) brings the tree back.
- 2026-12-10: Add to Library refuses `127.0.0.1` and `localhost` links, so a local stall server can't fake a start that
  gives up. Say the give-up line was not reproduced.
- 2026-12-10: "Preparing voice…" with the iOS voice lasts about 0.6 s, too short for ax polling. Catch it with
  `xcrun simctl io <udid> recordVideo` and ffmpeg frames at 15 fps.
- 2026-12-10: taps made while the "Your Margin is saved" card is up after Save & resume can open "Send it to
  someone". Swipe the sheet down; never tap Send this Margin.
- 2026-12-10, delete-crash repro: long text through `axe type` outruns the app. Keys keep arriving for up to a minute
  and the accessibility tree errors ("No translation object returned") or goes stale meanwhile, while the app is fine.
  Poll `scripts/ax-look` until it answers, check the field, then tap Add. Keep typed text under about 100 characters.
- 2026-12-10: the full swipe on a Library row needs the drag to cover most of the row. A quick swipe may only open it;
  a row whose centre moved left is open, not deleted. Drag the open row left again, slowly.
- 2026-12-10: Build 39 (fb350449) has the older Add sheet: "Link or Podcast", type, then `sourceLink.import.button`.
  Newer builds type in the bar at the bottom. Wait for the sheet to close before tapping anything near the top right.
- 2026-12-11, PR 6142: Safari's share sheet cells don't show in `ax-look`. After Safari's More (344,816) and "Share",
  Spoken Margins was at (245,637) for a page and (156,636) for a long-pressed link; check a screenshot first. A tip over
  a fresh Safari closes at (364,620).
- 2026-12-11, PR 6142: a shared page brings its own text, so the first-run "Getting it…" card never shows. To see it,
  share a link instead: `axe touch -x … -y … --down --up --delay 1.2` on a link in Safari, Share…, Spoken Margins.
- 2026-12-11, PR 6142: Safari's toolbar button: Page Menu (114,816), Manage Extensions, the switch at (330,222), Done,
  then terminate Safari and reopen the page. "Open this page in Spoken Margins?" sits under the extension's popup: tap
  the popup's Done (357,451), then Open (340,441). The page opens but waits for Start listening, as on `main`.
- 2026-12-11, PR 6140: a screen that needs a server answer can still be hand-tapped. A throwaway app-hosted test seeds a
  temporary database, stubs the server calls, shows the screen in a `UIWindow` and waits on a command file. Run it with
  `scripts/xcodebuild-lane … test-without-building` and tap with AXe. It is a look, not a real-use proof.
- 2026-12-11, PR 6140: a leftover build folder failed a commit switch with "cannot find … in scope". `.build` is a link:
  delete the folder it points to under `~/Library/Caches/SpokenMarginsBuilds/` as well.
- 2026-12-11, #6157: on a friend's item, Play opens a chooser ("Start with unheard Margins", "Start from the
  beginning", "Episode first"); `ax-look` still shows the item screen behind it, so read a screenshot.
- 2026-12-11, #6157: a friend's Margin that has played won't play again in the same listen, even with Autoplay on
  All Margins. Each check that needs it playing needs a fresh install. Kit Margins are 2 to 4 seconds long: loop on
  `ax-look` until `importedCommentary.returnToSource` shows, then pause at once.
- 2026-12-11, #6157: a proof's Real input must name a `docs/sharing-test-kit` packet (`kit-….spokenmargins`); a
  packet made with the co-op tool reads as a fixture to `scripts/real_use_proof.py`. The kit has no Margin at an
  item's end: kit-1's last is text-only at 7:00. `simctl openurl` can't open a file inside the repo (Operation not
  permitted): copy it to the scratchpad first.
- 2026-12-11, #6157: `sim_input_guard.py` can say NOT PINNED on a pool device that was fine earlier. Run it with
  `--pin` once, then the plain guard before each Record tap.
- 2026-12-11, #6130: a big Library without touching the container: copy text files (the repo's docs/*.md as .txt)
  to the scratchpad and `simctl openurl` each one, 1.2 s apart; each becomes a Library item.
- 2026-12-11: `simctl io` hung on a pool device (a screenshot ran 5 minutes, recordVideo wouldn't stop). Kill your
  own processes, `--done` it once and take another pool device; don't retry on the hung one.
- 2026-12-11, #5628: the 8-hour live-session end can't be reached without moving timestamps in the app's
  container, which the desk doesn't do; the issue's Owner check asks for it, so ask the coordinator first.
- 2026-12-13, #5755: open the item screen's options menu (⋯) by `item.options.menu`, not by its label: the label
  follows the source's noun ("Text options", "Episode options", "PDF options").

## Queue state

On 2026-12-04 17:30Z the desk had no open job. Done that day: #5773 (Margins filter widths), #5537 (grouped
Timeline links, PASS on PR #5780), #5747 (ochre face, look harness), #5790 (club with a waiting post, PASS),
#5625 (share link Messages card, two app tests PASS, attachments uploaded).
Known and reported, not fixed: at AX5 the club screen hides the big club name and breaks the item title with an
orphan comma; the club screen with only a waiting post is blank apart from its header and button.
