# Device Validation Checklist

For the Solid Ground evidence session after #1101 releases the phone, use the
[combined validation protocol](solid-ground-phone-validation.md). It maps each
remaining issue to the required observations and separates owner-phone checks
from controlled fault-injection tests.

## How a fix reaches the owner's phone

Since 2026-12-12 the owner's iPhone gets its everyday builds from TestFlight (his call, #6203; the route is #6036). No job on the Mac builds or installs a phone build on its own any more.

1. The fix merges into `main`.
2. `main-t3` (every app test on a hosted Mac, about 55 minutes) and `release-launch` (a Release build opened on a simulator held to an iPhone's 1 MB main stack, about 90 to 105 minutes, #6028) pass on that exact commit. `main-t3` runs every 3 hours and after a push.
3. `.github/workflows/testflight-owner.yml` runs at 10:00 and 22:00 UTC, started by the VPS dispatch backstop (`ops/dispatch-backstop/`; the workflow has no `schedule:` of its own). It takes the newest `main` commit that passed both checks, skips it when no app code changed, archives and uploads it (not internal-only, so it stays eligible for external release; about 30 minutes, then Apple's processing), and gives it to the group "Owner builds", which holds only him.
4. TestFlight offers the build on his phone.

Today that is roughly 3 to 15 hours from merge to TestFlight (an estimate from the run times measured on 2026-12-11 and 12-12, not a measured end-to-end figure), most of it waiting for the gate and the next slot; #6176 cuts the gate time. When a fix can't wait for the slot, a session starts `testflight-owner` by hand (`workflow_dispatch`); it uploads only a commit that passed the gate, as the slot does. Moving from a Mac-built development build to TestFlight kept his whole Library (`02c2160` to 38.2, 2026-12-12). Deleting the app and reinstalling it still loses the Library.

## Side-loading by hand from the Mac (fallback)

For when something goes wrong with TestFlight, or a fix is needed on the phone before the next upload. Nothing here runs on a timer; `ops/test_install_launchd.py` fails if a launchd job starts a phone build or an install.

- **Build:** `scripts/phone-build --commit <sha>` (or the Desktop **Build Spoken Margins for iPhone** button, which runs `scripts/phone-build-now.command`) builds a signed Release app on the Mac. `--source hosted` takes the GitHub-hosted build of `main` (`.github/workflows/phone-build.yml`) instead of building. It refuses any commit that has not passed both `main-t3` and `release-launch`, and there is no switch to skip that (2026-12-08, #6028). A pull request's commits never have those results, so trying a PR on the phone this way is not possible yet.
- **Siri AI test (#4814):** `scripts/phone-build --siri-test` builds the same app with both Margin actions offered to Siri AI. It needs Xcode 27.3 on the Mac, and iOS 27.3 with Apple Intelligence on the phone. In that build Siri no longer takes the App Shortcut phrases. The owner's own TestFlight builds carry the same tools since #6858 (`testflight-owner.yml`, Xcode 27.3), so the phrases don't come back with the next one; builds for other testers never carry them.
- **Install:** plug the iPhone in with a cable, unlock it, and double-click **Install Spoken Margins on iPhone** on the Desktop (a copy of `scripts/install-phone-build.command`), or run `xcrun devicectl device install app --device <phone> <app>`. It installs over the app, so the Library stays; it never uninstalls. It then opens that build's `test-plan.md`. The installer also installs the Watch app when the Watch is awake and near the phone (#3530).
- **Where builds live:** `~/SpokenMargins-phone/`, one folder per build (`<date-time>-<sha7>`), a `latest` link, and `installed.txt` (the commit on the phone). The three newest builds are kept.
- **Name the build in issues:** Settings > Version reads `0.1 (29) · 1a2b3c4`; the last part is the commit. Label phone-found issues `found-on-phone`.
- **Knowing it worked:** a by-hand build still posts a Mac notification ("Spoken Margins: new phone build") and writes `test-plan.md`; a signing failure posts "phone build needs you". The daily phone plan (`scripts/daily-phone-plan`) reuses the newest build in `~/SpokenMargins-phone/latest`, which is now only a by-hand one.
- **If signing fails:** the build prints what to click (keychain "Always Allow", Xcode > Settings > Accounts) and leaves `~/SpokenMargins-phone/last-failure.log`.
- **After a side-load,** the next TestFlight build installs over it and keeps the Library, as on 2026-12-12.

Use this when installing the iOS build on a real phone and testing against the local Gemma server on the laptop.

## Goal 1: Local Gemma Provider

- Start the app on desktop.
- Open Settings.
- Select `Ollama / Local Gemma`.
- Start Local Gemma or start your local server separately on `http://localhost:11434/v1`.
- Discover models and select the Gemma GGUF model.
- Leave the OpenAI API key empty.
- Probe the provider.
- Generate a Listening Map.
- Record at least one item interjection and summarize it.
- Continue a discussion from the summary.
- Confirm the laptop local server logs the requests and no OpenAI key is needed.

## Goal 2: iPhone Walking Loop

- Install the iOS app on the phone.
- Allow microphone and local-network permissions when prompted.
- Create or import an item.
- Import a text-based anthology PDF with a title/author page, a table of contents, and more than 12 destination-backed chapters. Confirm the Timeline contains one `Front Matter` entry followed by every chapter exactly once, and that selecting the first story starts at its body rather than at the title or contents pages.
- Start playback.
- Confirm James and Lily use bundled Supertonic output, system fallback uses the selected iOS voice, and both routes work through the speaker and AirPods.
- Measure Supertonic cold first audio (target ≤3 s), warm first audio (target ≤1 s), and sustained real-time factor (target ≤0.5).
- During a long native-text session, confirm playback starts after two Supertonic chunks, the text scrubber advances during buffered startup and after seeking, generation reports completed/total chunk progress, and a render taking more than 45 seconds is identified as delayed. Confirm generation continues through the full item while playing or paused and a temporary render gap waits without changing voices. When generation finishes, confirm the item becomes ordinary seekable generated media for restart and scrubbing, and its generated chapters appear as tappable Timeline rows. Tap Stop before completion and confirm playback continues with the iOS system voice, no later Supertonic chunk is scheduled, and device temperature begins recovering after the already-running inference call finishes.
- Run 100 chunks and 30 minutes of foreground/background narration; record resident-memory trend, memory warnings/jetsam, render gaps, and thermal state.
- From the phone, test play/pause, back, forward, interject, done, cancel, summarize, discuss, and addendum.
- Confirm source interjections keep nearby anchors and item percent.
- Confirm AI-response interjections keep AI-local percent labels.
- Export the session and confirm it includes the source, source interjections, AI response, AI-response interjections, and full item text when enabled.

## Goal 3: Lock Screen And Watch Controls

Current device-ready control paths:

- Native media and native live speech share the canonical compact-control command contract.
- The active audio route owns `MPRemoteCommandCenter`; inactive media handlers are removed while live speech is active.
- Live speech publishes `MPNowPlayingInfoCenter` state and handlers for play, pause, toggle, back, forward, previous, next, stop, and playback rate.
- Media playback retains position seeking and playback-rate commands through its native player route.
- Live speech maintains an interpolated presentation offset for UI/progress and a conservative chunk-start recovery offset for fallback and route loss.

Device checks:

- Start playback on iPhone.
- Change native-text speed repeatedly while speaking. Confirm audio changes rate immediately, pitch remains acceptable, the buffering indicator does not restart, and diagnostics do not record new renders for the active chunk.
- Lock the phone and confirm iOS exposes the native Now Playing controls for Supertonic speech.
- Test play/pause, back, forward, stop, and each advertised playback rate from the Lock Screen or Apple Watch Now Playing surface.
- Confirm exactly one command is applied per gesture and media playback does not start underneath live speech.
- After each command, unlock and confirm the app's play state, displayed progress, and resumed spoken text agree. Repeating pause/resume must not drift backward beyond the current sentence.
- While speech is playing, unplug headphones and reconnect them. Confirm playback pauses safely and an explicit resume continues from a valid text anchor.
- Repeat after backgrounding, locking, an incoming audio interruption, and a simulated or natural audio-route reset. Capture diagnostics for both `streamingPresentationOffset` and `streamingRecoveryOffset` when testing streamed assistant speech.

Remaining native extension work:

- Product-owner physical-device acceptance of the native Lock Screen path above.
- Watch package rendering remains out of scope; a future Watch app or Smart Stack surface should dispatch the same compact-control commands instead of creating a second transport.

## The Watch app closes at launch: reading its record (#3506)

The Watch keeps a small record of launches, failures and unclean endings (no Margin text, titles, addresses or audio) in `WatchDiagnostics.json` in its own storage, and sends it to the phone whenever it can. It is under Diagnostics in the export as `watchDiagnostics`.

**A launch that crashed, but a later launch worked.** Share Diagnostics from Settings on the phone and open the file. Under `watchDiagnostics`, look for:
- `previousLaunchNeverBecameActive`: a launch ended before the app reached the front. This is the crash-at-launch line.
- `previousRunEndedInFront`: the app was in front when it ended, so a crash or the system ending it.
- `failure` lines (`transferFailed`, `activationFailed`, `recordingStartFailed`, `recordingNotSaved`) with an error domain and code.
- `uncaughtException`: an Objective-C exception, by name. A Swift trap (a force unwrap, an index out of range) leaves no such line, only the two above.

**A Watch that crashes at every launch can't send anything.** The record stays on the Watch, so read the crash report itself from the phone:
1. On the iPhone, open Settings, Privacy & Security, Analytics & Improvements, then Analytics Data. (Share iPhone & Watch Analytics must be on in the same screen.)
2. Find the newest entries whose name starts with `SpokenMarginsWatchApp`. Watch crash reports are copied to the phone here, sometimes after a few minutes.
3. Open the newest one, tap the share button, and send the text to yourself. It holds the crash frames; a build from the rolling phone build or an upload keeps its dSYM, so the frames can be read.
4. If the list is empty, the Watch has not synced yet: leave both devices on Wi-Fi and charged, then look again.

## Goal 4: Offline AI Deferral

- Configure the phone to point at the laptop local AI endpoint.
- Turn off the laptop server or leave the network.
- Try summarize and discussion commands.
- Confirm pending AI tasks appear instead of losing the request.
- Keep listening and recording interjections.
- Restore laptop/server reachability.
- Retry pending tasks from Settings.
- Confirm the generated summaries/discussions complete and attach to the session.
