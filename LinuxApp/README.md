# The iPhone app's tests on Linux (draft)

This compiles the whole app and most of its app-hosted tests on Linux, and runs them, with no Mac. It is an experiment on a draft branch. Nothing runs it, and no check depends on it.

## Run it

You need Swift 6.2 (`swift --version`), and `libsqlite3-dev` and `zlib1g-dev`.

    python3 LinuxApp/build.py standins      # Apple's frameworks, as far as the app names them
    python3 LinuxApp/build.py kits          # SessionKit and its siblings
    python3 LinuxApp/build.py app           # the app (`typecheck` finds compile errors only)
    python3 LinuxApp/build.py tests
    python3 LinuxApp/run.py --link          # one program from all of it
    python3 LinuxApp/run.py                 # every test, or name classes

To break one line on purpose, set `SM_BREAK='{"file": "Name.swift", "line": 12, "new": "…"}'` and run `build.py app`. The line changes in the copy, never in the source.

## How it works

- `StandIns/` has a small module for each Apple framework the app imports. Each declares only what the app uses. Apple's SDK is not here, and nothing was copied from it.
- `mirror.py` copies the sources and changes the few things Linux's compiler can't read. Errors still name the original file and line.
- `run.py` links the tests into one program and runs each class in a process and a home folder of its own.

## What a result means

- **passed**: the test's own checks held, and it reached no stand-in that can't answer as Apple's code would.
- **needs-apple**: the test reached one (`AppleOnly.touch`), such as a player, a window or a drawn image. It is never counted as a pass, even when XCTest said it passed.
- **failed**, **crashed**, **hung**: as named.

A pass here is not a simulator pass. It can't show that a screen looks right, that sound plays, or that Apple's framework does what the stand-in says. A stand-in can be wrong, and it has to grow when the app uses a new Apple API. Until it does, the build fails on code that is right.

The test files that draw a screen or read a PDF are listed in `TESTS_LEFT_OUT` in `build.py` and aren't compiled.
