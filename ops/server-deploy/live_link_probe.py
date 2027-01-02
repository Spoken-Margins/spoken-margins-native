#!/usr/bin/env python3
"""Do the live hosts still route a share link (#7264)? Run after a server deploy and after a web deploy.

The health page touches no link route, so a deploy that lost one read as fine (#7025 was a route the web host never
had). This asks for a link that cannot exist and for the app's own pages, and checks that each answer comes from the
route it belongs to, by status and content type. It only sends GETs: it makes and deletes nothing, and reads no
listener's link. Links end after 30 days, so no standing test link can be opened end to end.

    python3 ops/server-deploy/live_link_probe.py --server https://spokenmargins.com   # after a server deploy
    python3 ops/server-deploy/live_link_probe.py --web https://app.spokenmargins.com  # after a web deploy

Exit 1 names every address that answered wrongly. Nothing is rolled back. Stdlib, Python 3.9+.

Cost and catch: a handful of GETs, a few seconds, on each approved deploy. It catches a route that stopped being
served while the health page stayed green. Waste signal: it goes red twice with the site working.
"""
from __future__ import annotations

import argparse
import sys
import time
import urllib.error
import urllib.request

# A well-formed id no link has.
NO_LINK = '0' * 32
ATTEMPTS = 4
PAUSE_SECONDS = 5


def get(url: str) -> tuple[int, str, bytes]:
    """(status, content type without parameters, the first 64 KB). Status 0 when there was no answer."""
    request = urllib.request.Request(url, headers={'User-Agent': 'spoken-margins-deploy-probe'})
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            return response.status, response.headers.get_content_type(), response.read(65536)
    except urllib.error.HTTPError as error:
        return error.code, error.headers.get_content_type(), error.read(65536)
    except OSError as error:
        return 0, '', str(error).encode()


# Each row: path, and the answers that mean "the right route answered": (status, content type, text the body holds).
# A server with links switched off answers 503 `disabled` from the same routes, which is routing that works.
def sealed(part: str):
    return (f'/l/{NO_LINK}/{part}', [(404, 'application/json', b'"not_found"'), (503, 'application/json', b'"disabled"')])


SERVER = [
    (f'/l/{NO_LINK}', [(404, 'text/html', b'<html'), (503, 'text/html', b'<html')]),
    sealed('preview'),
    sealed('packet'),
    sealed('reply'),
    ('/l/share-link-page.mjs', [(200, 'text/javascript', b''), (503, 'application/json', b'"disabled"')]),
    ('/l/card.png', [(200, 'image/png', b'PNG')]),
]
# The app's page, with the base tag that lets it load from a folder down.
APP = [(200, 'text/html', b'<base href="/"')]
WEB = [(f'/l/{NO_LINK}', APP), ('/q/', APP), ('/q', APP), ('/link.html', APP)]


def wrong(base: str, rows, fetch=get) -> list[str]:
    """One line for each row of `rows` that `base` answers from somewhere else."""
    found = []
    for path, answers in rows:
        status, kind, body = fetch(base.rstrip('/') + path)
        if not any(status == s and kind == k and text in body for s, k, text in answers):
            expected = ' or '.join(f'{s} {k}' for s, k, _ in answers)
            found.append(f'{base.rstrip("/")}{path}: answered {status} {kind or "nothing"}, expected {expected}')
    return found


def main(argv=None, fetch=get, sleep=time.sleep) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--server', action='append', default=[], help='a link server to check (repeatable)')
    parser.add_argument('--web', action='append', default=[], help='a web app host to check (repeatable)')
    parser.add_argument('--attempts', type=int, default=ATTEMPTS)
    args = parser.parse_args(argv)
    checks = [(base, SERVER) for base in args.server] + [(base, WEB) for base in args.web]
    if not checks:
        parser.error('name at least one --server or --web')
    problems: list[str] = []
    for attempt in range(args.attempts):
        if attempt:
            sleep(PAUSE_SECONDS)
        problems = [line for base, rows in checks for line in wrong(base, rows, fetch)]
        if not problems:
            print(f'Share-link routes answer on {", ".join(base for base, _ in checks)}.')
            return 0
    for line in problems:
        print(f'::error title=share-link routes::{line}')
    return 1


if __name__ == '__main__':
    sys.exit(main())
