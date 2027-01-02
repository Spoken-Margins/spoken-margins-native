# The iPhone app's tests on Linux (on trial, #7291)

This compiles the whole app and most of its app-hosted tests on Linux, and runs them, with no Mac. It is a tool a session runs by hand. Nothing else runs it, no check depends on it, and **a Linux pass does not replace a Mac run.**

## Run it

You need Swift 6.2 (`swift --version`), `libsqlite3-dev` and `zlib1g-dev`.

    python3 LinuxApp/check.py                      # every test
    python3 LinuxApp/check.py PauseComparisonAppTests   # or only these classes
    python3 LinuxApp/check.py --tally              # count the trial's log

It builds what changed, runs the tests, repeats a failed one once, and ends with one line. Exit 0 is clean, 1 is a break, 2 means it couldn't run. The first run takes about 6 minutes on 4 cores, a later one under a minute plus the tests.

## What a result means

- **passed**: the test's own checks held, and it reached no stand-in that can't answer as Apple's code would.
- **needs-apple**: the test reached one (`AppleOnly.touch`), such as a player, a window or a drawn image. It is never a pass.
- **failed**: a new break. So is a crash or a hang, unless the test had already reached a stand-in. Then it counts as needs-apple, so a trap or deadlock after that point goes unseen.
- **known Linux-only**: listed in `known.json` with its reason. A listed test that starts passing is named, so take it off.
- **not compiled**: tests that draw a screen or read a PDF (`TESTS_LEFT_OUT` in `build.py`).

It also misses some compile errors: the check for data races across isolation (`sending … risks causing data races`) is switched off (`build.py`), because this compiler is older than Xcode's and refuses code a Mac accepts. A clean run can still fail to build on a Mac.

A pass here can't show that a screen looks right, that sound plays, or that Apple's framework does what the stand-in says.

## When it fails on code that is right

A stand-in has to grow when the app uses a new Apple API. If the error is in `StandIns/` or names an Apple type, add what's missing if that is quick. If it isn't, log a false alarm and move on. `mirror.py` changes the few things Linux's compiler can't read (`PATCHES`). Errors still name the original file and line.

## The trial

`trial.json` holds the end date. `check.py` prints it on every run, and `scripts/sm_sweep.py` reports the trial as over from that day, so the coordinator sees it. The rules for keeping, extending or deleting it are on #7291. How to log a run is in `.claude/skills/thread-workflow/SKILL.md`, step 4a. Deleting means this folder, that step, the `linux-trial-over` rule, `scripts/tests/test_linux_app_check.py` with its line in `scripts/swift_scan_tests.py`, and the `linux-app-check` entry in `docs/legal/third-party-components.json`. Delete it early if `main` stays uncompilable here for 3 days with no session able to fix it quickly.

## How it works

- `StandIns/` has a small module for each Apple framework the app imports. Each declares only what the app uses. Apple's SDK is not here, and nothing was copied from it.
- `mirror.py` copies the sources and rewrites them. `build.py` compiles the stand-ins, the SessionKit modules, the app and the tests. `run.py` links the tests into one program and runs each class in a process and a home folder of its own.
- To break one line on purpose, set `SM_BREAK='{"file": "Name.swift", "line": 12, "new": "…"}'`. The line changes in the copy, never in the source.
