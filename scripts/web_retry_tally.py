#!/usr/bin/env python3
"""Tally the web browser tests that passed only on their retry on #2176 (#7264; owner, 2026-10-24).

Each half of hosted-web.yml's Playwright suite writes its `flaky` tests, one a line, to a file that it uploads.
The web-retry-tally job runs this script from the PR's base, never the PR's code, with a token that may write
issues and nothing else. It posts one `flake-tally:` comment per test, as linux_core_tally.py does, and a test
with 3 or more in 7 days gets its own `Flaky:` issue. Best effort: a GitHub error is a warning, not a red run.

    HEAD_SHA=<sha> RUN_ID=<id> GH_REPO=<owner/repo> python3 scripts/web_retry_tally.py <folder of name files>

Cost and catch: one free Linux minute on a web run with a retry-pass. It catches a browser test that is starting to
fail on real timing, which the rerun hid. Waste signal: its `Flaky:` issues closed with no cause found, three running.
"""
from __future__ import annotations

import datetime as dt
import os
import re
import sys
from pathlib import Path

import flake_tally_report
import linux_core_tally

# `link-open.spec.ts › describe › title [phone]`, as the workflow writes it. The names come from the PR's own test
# titles, so anything else is dropped, and the characters that mention people or open a marker are removed.
NAME = re.compile(r'[\w./-]+\.spec\.ts › .{1,300} \[(?:phone|laptop|phone-chrome|phone-webkit|chrome-transcribe)\]')
# A run with more than this many is broken, not flaky: don't flood the tally.
MOST = 10


def names(folder: Path) -> list[str]:
    kept: list[str] = []
    for file in sorted(folder.rglob('*.txt')):
        for line in file.read_text(errors='replace').splitlines():
            line = ' '.join(re.sub(r'[`<>@]', '', line).split())  # the tally is read back word by word
            if NAME.fullmatch(line) and line not in kept:
                kept.append(line)
            elif line and line not in kept:
                print(f'Not a web test name, dropped: {line[:80]!r}', flush=True)
    if len(kept) > MOST:
        print(f'::warning title=web-retry-tally::{len(kept)} tests passed on retry; only the first {MOST} are tallied.', flush=True)
    return kept[:MOST]


def main(argv=None, environ=None, ops=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    environ = os.environ if environ is None else environ
    tests = names(Path(argv[0]))
    if not tests:
        print('No web retry-pass to tally.', flush=True)
        return 0
    repo = environ.get('GH_REPO') or flake_tally_report.REPO
    linux_core_tally.tally(tests, environ.get('HEAD_SHA') or 'unknown', environ.get('RUN_ID') or 'unknown', repo,
                           ops or linux_core_tally.GitHub(repo), dt.datetime.now(dt.timezone.utc),
                           where='in hosted-web run', label='web-retry-tally')
    return 0


if __name__ == '__main__':
    sys.exit(main())
