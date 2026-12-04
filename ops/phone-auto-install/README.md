# Twice-daily phone install

The owner asked on 2026-12-01 for a job on his Mac that keeps his iPhone on main's newest good build with nobody at the keyboard, and with no TestFlight. `scripts/phone-auto-install` is that job, and `com.spokenmargins.phone-auto-install` runs it at 06:00 and 18:00, the Mac's local time.

Each run:

1. Finds the newest commit on main that passed CI: the newest commit in main's history with a green `main-t3` status (every app test on a hosted Mac), the same gate as every other phone build (`scripts/main_t3_gate.py`).
2. Does nothing when that commit changes no app code since the last build. App code is `App/`, `Packages/`, `Contracts/`, `Config/`, `Site/onboarding/`, `project.yml` and the Xcode project: the paths `project.yml` builds into the app. A docs, scripts or CI change builds the same app, so it is not worth an install. It also never steps the phone back to an older commit than the last build.
3. Otherwise builds it here with `scripts/phone-build --no-tests --commit <sha>`: a signed Release build on this Mac, through `scripts/xcodebuild-lane`, with the build's own disk, memory and one-at-a-time guards.
4. Installs the newest build over the app on the one paired iPhone, over Wi-Fi or a cable (`xcrun devicectl device install app`). Installing over the app keeps the Library and recordings; it never uninstalls. A build that never reached the phone (the phone was away) is installed on the next run.
5. Writes `~/SpokenMargins-phone/installed.txt` in the Desktop installer's format, and posts a Mac notification: "new build on your iPhone", or what failed.

The log is `~/SpokenMargins-phone/auto-install.log`. A run that finds nothing to do logs one line.

## Install, run once by hand, remove

From the ops checkout:

```zsh
cd ~/SpokenMarginsOps/repo
```

```zsh
python3 ops/install-launchd.py --install phone-auto-install
```

```zsh
launchctl kickstart gui/$(id -u)/com.spokenmargins.phone-auto-install
```

```zsh
python3 ops/install-launchd.py --remove phone-auto-install
```

`scripts/phone-auto-install --dry-run` says what a run would do and changes nothing.

## What the phone needs

The iPhone must be paired with this Mac (it is once Xcode or the Desktop installer has used it with a cable) and on the same Wi-Fi network. Developer Mode stays on. A locked phone usually still installs; if a run fails with a lock message, the next run tries again.

## Cost and catch

1. Cost per run: a few `git` and `gh` calls when nothing changed. When app code changed, one Release build (about 5 to 15 minutes of the Mac, through the shared build slot) and one install over Wi-Fi (about a minute).
2. How often: twice a day.
3. What it is for: the owner's phone was on a 5-day-old build on 2026-12-01 because the hosted phone builds had expired and the 10-minute `phone-build` poll in hosted mode had found nothing 500 times in a row. This puts main on his phone without him doing anything.
4. The waste signal: `installed.txt` stops moving while main's app code changes, or the log shows the same failure on several runs in a row.
