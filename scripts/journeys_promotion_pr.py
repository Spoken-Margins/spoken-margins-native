#!/usr/bin/env python3
"""Ask for the PR that moves a scripted journey to `gating` once it has passed twice (#7267).

hosted-journeys.yml runs this after a report is posted on #184. Promotion used to wait for a person to run
ops/testdesk/journey_promotion.py and open a PR; the last one was 2026-11-28. This does the same move and hands the
PR to the project's App the way a cloud session does (scripts/open_cloud_prs.py): it pushes a claude/ branch whose
newest commit is an empty `PR:` request, then starts open-cloud-prs. The App's key never enters this workflow.

Promotions only. A demotion takes a check away, and since a red gating journey holds an upload (#7267), moving a
script back by itself would let the next upload through on the failure that held the last one. The report names
demotions and a person makes them.

Environment: GH_TOKEN (contents: write, actions: write, pull-requests: read, issues: read), GH_REPO.
Run in a checkout of main. Stdlib only.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Callable

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'ops' / 'testdesk'))
import journey_promotion  # noqa: E402

BRANCH = 'claude/journey-promotion'
LISTING = 'TestPlans/scripted-journeys.json'
BOT = ('github-actions[bot]', '41898282+github-actions[bot]@users.noreply.github.com')


def run(cmd: list, cwd: Path) -> str:
    done = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=120)
    if done.returncode:
        raise RuntimeError(f'{" ".join(cmd[:3])} failed: {(done.stderr or done.stdout).strip()[-300:]}')
    return done.stdout


def message(names: list, sha: str) -> str:
    one = len(names) == 1
    body = [f'PR: Move {len(names)} scripted journey{"" if one else "s"} to gating ({sha})', '',
            'No issue', '',
            f'{"This script" if one else "These scripts"} passed twice running on probation, so a failure now turns the '
            'journeys report red and holds an upload to testers (#7267). Made by '
            '`scripts/journeys_promotion_pr.py` from the reports on #184; no person ran it.', '',
            *(f'- {name}' for name in names), '',
            'PR-Labels: automerge']
    return '\n'.join(body) + '\n'


def promote(root: Path, bodies: list, sh: Callable = run, *, repo: str, say: Callable = print) -> bool:
    """True when a PR was asked for. Nothing is asked when no script is due or one is already open."""
    path = root / LISTING
    listing = json.loads(path.read_text())
    moves = journey_promotion.due(listing, journey_promotion.streaks_from_reports(bodies, listing))
    if not moves['promote']:
        say('No scripted journey is due to move to gating.')
        return False
    owner = repo.split('/', 1)[0]
    if json.loads(sh(['gh', 'api', f'repos/{repo}/pulls?state=open&head={owner}:{BRANCH}'], root) or '[]'):
        say(f'A promotion PR from {BRANCH} is already open.')
        return False
    sha = sh(['git', 'rev-parse', '--short=9', 'HEAD'], root).strip()
    names = [test.rsplit('/', 1)[-1] for test in moves['promote']]
    path.write_text(json.dumps(journey_promotion.apply(listing, {'promote': moves['promote'], 'demote': []}),
                               indent=2) + '\n')
    git = ['git', '-c', f'user.name={BOT[0]}', '-c', f'user.email={BOT[1]}']
    sh(git + ['commit', '-s', '-m', f'Move to gating after two passing runs: {", ".join(names)}', '--', LISTING], root)
    sh(git + ['commit', '-s', '--allow-empty', '--cleanup=verbatim', '-m', message(names, sha)], root)
    # The branch is this script's alone, and no PR from it is open: whatever it held has merged or was closed.
    sh(['git', 'push', '--force', 'origin', f'HEAD:refs/heads/{BRANCH}'], root)
    sh(['gh', 'api', '-X', 'POST', f'repos/{repo}/actions/workflows/open-cloud-prs.yml/dispatches', '-f', 'ref=main',
        '-f', f'inputs[branch]={BRANCH}'], root)
    say(f'Asked for a PR moving to gating: {", ".join(names)}')
    return True


def main(argv=None) -> int:
    argparse.ArgumentParser(description=__doc__.split('\n\n')[0]).parse_args(argv)
    promote(ROOT, journey_promotion.report_bodies(), repo=os.environ.get('GH_REPO') or
            'Spoken-Margins/spoken-margins-native')
    return 0


if __name__ == '__main__':
    sys.exit(main())
