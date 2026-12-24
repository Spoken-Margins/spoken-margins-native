#!/usr/bin/env python3
"""Weekly check of the web listener's, the page-reading scripts' and the server's dependencies for known
vulnerabilities (#6273, found by the MASVS assessment #6197, CODE-3).

Three scans, each of code that ships:

  web      `npm audit --omit=dev` in Web/: every production package of the web listener is bundled into the site.
  bundles  `npm audit --omit=dev` at the repository root, but only for packages esbuild compiles into the page-reading
           scripts the app ships (the "<bundle>.js: a, b" lines of BundledJavaScript-NOTICES.txt). The root's other
           production packages (linkedom and its css-what, pulled in by defuddle for Node) never reach a phone, so
           they are listed and not flagged.
  server   `govulncheck -json ./...` in research/B4/server: a vulnerability whose code the server calls is flagged;
           one only imported is listed. govulncheck must be built with, and run under, the toolchain named in go.mod
           (GOTOOLCHAIN=local), or it fails to type-check the standard library.

The app's Swift packages are not scanned here: package-watch.yml already checks every Swift pin against GitHub's
advisory database each week (scripts/package_watch.py, kind `advisory`).

An npm finding is flagged at moderate severity or above. A scan that can't run ("could not check") is flagged too,
so a broken scan never reads as a clean week.

    scripts/dep_vuln_watch.py                     run the scans, print the report; exit 1 if anything is flagged
    scripts/dep_vuln_watch.py --json FILE         also write the findings as JSON
    scripts/dep_vuln_watch.py --issue             file the report on the one open "Dependency watch" issue and exit 0
                                                  (needs GITHUB_TOKEN and GITHUB_REPOSITORY): opens it when something
                                                  is flagged, comments only when the findings changed, and posts
                                                  nothing on a clean run with no issue open.

Standard library only, plus npm and govulncheck on PATH.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import comment_trust  # noqa: E402  (whose issue counts as ours)

ROOT = Path(__file__).resolve().parents[1]
WEB = 'Web'
SERVER = 'research/B4/server'
# The notices the bundle build writes (Tools/BrowserExtraction/bundleConfig.mjs LICENSE_DIRECTORIES).
NOTICES = ('App/SharedResources/BundledJavaScript-NOTICES.txt',
           'App/SpokenMarginsShareExtension/Resources/BundledJavaScript-NOTICES.txt')
API = 'https://api.github.com'
TITLE = 'Dependency watch: a known vulnerability in shipped code'
MARKER = re.compile(r'<!-- dep-vuln-watch: (\S+) -->')
FLAG_SEVERITIES = ('moderate', 'high', 'critical')
BUNDLE_LINE = re.compile(r'^\S+\.js:\s*(.+)$')


# ---------- pure helpers (tested) ----------

def bundled_packages(texts):
    """The npm package names compiled into the shipped scripts, from the notices files' '<name>.js: a, b' lines."""
    names = set()
    for text in texts:
        for line in text.splitlines():
            match = BUNDLE_LINE.match(line.strip())
            if match and match.group(1).strip() != 'no third-party packages':
                names.update(part.strip() for part in match.group(1).split(',') if part.strip())
    return names


def npm_findings(scan, audit, shipped=None):
    """Findings from one `npm audit --json` report. `shipped` is the set of package names that ship (None: all do).
    Only a package's own advisories are listed (a `via` that names another package is that package's finding)."""
    if not isinstance(audit, dict) or 'vulnerabilities' not in audit:
        detail = (audit or {}).get('error', {}) if isinstance(audit, dict) else {}
        reason = detail.get('summary') or detail.get('code') or 'npm audit gave no report'
        return [could_not_check(scan, reason)]
    out = []
    for name, entry in sorted(audit['vulnerabilities'].items()):
        ships = shipped is None or name in shipped
        for via in entry.get('via', []):
            if not isinstance(via, dict):
                continue
            severity = via.get('severity') or entry.get('severity') or 'unknown'
            ident = (via.get('url') or '').rstrip('/').rsplit('/', 1)[-1] or str(via.get('source', ''))
            out.append({
                'scan': scan, 'package': name, 'id': ident, 'severity': severity,
                'title': via.get('title', ''), 'url': via.get('url', ''), 'range': via.get('range', ''),
                'fix': 'fix available' if entry.get('fixAvailable') else 'no fix yet',
                'flagged': ships and severity in FLAG_SEVERITIES,
                'note': '' if ships else 'not compiled into a shipped script',
            })
    return out


def json_stream(text):
    """The objects of govulncheck's -json output: pretty-printed JSON objects one after another, not one document."""
    decoder, objs, i = json.JSONDecoder(), [], 0
    while True:
        while i < len(text) and text[i].isspace():
            i += 1
        if i >= len(text):
            return objs
        obj, i = decoder.raw_decode(text, i)
        objs.append(obj)


def go_findings(scan, text):
    """One finding per OSV entry in a govulncheck -json stream: flagged when the server calls the vulnerable code
    (the trace's first frame names a function), listed when it only imports the package or requires the module."""
    try:
        objs = json_stream(text)
    except ValueError as err:
        return [could_not_check(scan, f'unreadable govulncheck output ({err})')]
    if not any('config' in obj for obj in objs):
        return [could_not_check(scan, 'govulncheck gave no report')]
    osv = {obj['osv']['id']: obj['osv'] for obj in objs if 'osv' in obj}
    seen = {}
    for obj in objs:
        finding = obj.get('finding')
        if not finding or not finding.get('trace'):
            continue
        first = finding['trace'][0]
        entry = seen.setdefault(finding['osv'], {'called': False, 'module': first.get('module', ''),
                                                 'version': first.get('version', ''),
                                                 'fixed': finding.get('fixed_version', '')})
        entry['called'] = entry['called'] or bool(first.get('function'))
    out = []
    for ident, entry in sorted(seen.items()):
        record = osv.get(ident, {})
        aliases = ', '.join(record.get('aliases') or [])
        out.append({
            'scan': scan, 'package': f"{entry['module']} {entry['version']}".strip(), 'id': ident,
            'severity': 'called' if entry['called'] else 'not called',
            'title': record.get('summary', '') + (f' ({aliases})' if aliases else ''),
            'url': f'https://pkg.go.dev/vuln/{ident}', 'range': '',
            'fix': f"fixed in {entry['fixed']}" if entry['fixed'] else 'no fix yet',
            'flagged': entry['called'],
            'note': '' if entry['called'] else 'the server does not call the vulnerable code',
        })
    return out


def could_not_check(scan, reason):
    return {'scan': scan, 'package': '', 'id': 'could-not-check', 'severity': 'could not check', 'title': reason,
            'url': '', 'range': '', 'fix': '', 'flagged': True, 'note': ''}


def report(findings, scans):
    """Markdown report and a signature of the flagged findings (stable across runs when nothing changed)."""
    flagged = [f for f in findings if f['flagged']]
    lines = []
    for scan in scans:
        rows = [f for f in findings if f['scan'] == scan]
        lines.append(f'### {scan}')
        if not rows:
            lines.append('- no known vulnerability')
        for f in rows:
            mark = 'FLAGGED' if f['flagged'] else 'listed'
            what = f"**{f['package']}** " if f['package'] else ''
            link = f" {f['url']}" if f['url'] else ''
            extra = '; '.join(part for part in (f['fix'], f['note']) if part)
            lines.append(f"- {mark}: {what}{f['id']} ({f['severity']}): {f['title']}{link}" + (f' [{extra}]' if extra else ''))
        lines.append('')
    keys = sorted(f"{f['scan']}|{f['package']}|{f['id']}" for f in flagged)
    sig = hashlib.sha256('\n'.join(keys).encode()).hexdigest()[:16] if keys else 'clean'
    head = f'{len(flagged)} flagged finding(s) in {len(scans)} scan(s).'
    if not flagged:
        head += ' Nothing flagged in shipped code.'
    return head + '\n\n' + '\n'.join(lines).rstrip(), sig, bool(flagged)


def issue_action(issue_open, last_sig, sig, flagged):
    """What to do with the one issue: 'open', 'comment' or 'nothing'. A clean run with no issue open posts nothing; a
    run whose findings read exactly as the last report on the open issue posts nothing either."""
    if not issue_open:
        return 'open' if flagged else 'nothing'
    return 'nothing' if last_sig == sig else 'comment'


# ---------- running the scans ----------

def run(args, cwd):
    try:
        out = subprocess.run(args, cwd=ROOT / cwd, capture_output=True, text=True, timeout=600)
    except (OSError, subprocess.TimeoutExpired) as err:
        return None, str(err)
    return out, out.stderr


def npm_audit(cwd):
    # --package-lock-only: the lockfile is the record of what ships, and no install is needed to read it.
    out, err = run(['npm', 'audit', '--omit=dev', '--package-lock-only', '--json'], cwd)
    if out is None:
        return {'error': {'summary': err}}
    try:
        return json.loads(out.stdout or 'null')
    except ValueError:
        lines = (err or '').strip().splitlines()
        return {'error': {'summary': lines[-1] if lines else 'npm audit printed no JSON'}}


def govulncheck():
    out, err = run(['govulncheck', '-json', './...'], SERVER)
    if out is None or out.returncode != 0:
        last = (err or '').strip().splitlines()[-1:] or [f'exit {getattr(out, "returncode", "?")}']
        return [could_not_check('server', f'govulncheck failed: {last[0]}')]
    return go_findings('server', out.stdout)


def twice(scan):
    """A scan, tried once more if it could not check, so one dropped connection doesn't open the issue."""
    found = scan()
    return scan() if any(f['id'] == 'could-not-check' for f in found) else found


def scan_all():
    shipped = bundled_packages((ROOT / name).read_text() for name in NOTICES if (ROOT / name).exists())
    findings = twice(lambda: npm_findings('web', npm_audit(WEB)))
    findings += twice(lambda: npm_findings('bundles', npm_audit('.'), shipped))
    findings += twice(govulncheck)
    return findings, ('web', 'bundles', 'server')


# ---------- the issue ----------

def api(method, path, body=None):
    token = os.environ.get('GITHUB_TOKEN', '')
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(API + path, data=data, method=method, headers={
        'Accept': 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'spoken-margins-dep-vuln-watch',
        **({'Authorization': f'Bearer {token}'} if token else {}),
        **({'Content-Type': 'application/json'} if data is not None else {})})
    with urllib.request.urlopen(req, timeout=30) as response:
        return json.loads(response.read() or b'null')


def issue_creators():
    return comment_trust.TRUSTED_BOTS + tuple(f'{slug}[bot]' for slug in comment_trust.TRUSTED_APP_SLUGS)


def file_issue(text, sig, flagged, run_url, repo, call=api):
    issues = []
    for creator in issue_creators():
        query = urllib.parse.urlencode({'state': 'open', 'per_page': 100, 'creator': creator})
        issues += [i for i in call('GET', f'/repos/{repo}/issues?{query}') or []
                   if i.get('title') == TITLE and 'pull_request' not in i]
    issues.sort(key=lambda issue: issue['number'], reverse=True)
    last_sig = None
    if issues:
        comments = call('GET', f"/repos/{repo}/issues/{issues[0]['number']}/comments?per_page=100") or []
        marks = [m.group(1) for c in [issues[0]] + comments for m in MARKER.finditer(c.get('body') or '')]
        last_sig = marks[-1] if marks else None
    action = issue_action(bool(issues), last_sig, sig, flagged)
    body = f'{text}\n\nRun: {run_url}\n\n<!-- dep-vuln-watch: {sig} -->'
    if action == 'open':
        call('POST', f'/repos/{repo}/issues', {'title': TITLE, 'body': body, 'labels': ['ready', 'area: groundwork']})
    elif action == 'comment':
        call('POST', f"/repos/{repo}/issues/{issues[0]['number']}/comments", {'body': body})
    return action


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--json', metavar='FILE')
    parser.add_argument('--issue', action='store_true')
    parser.add_argument('--run-url', default='')
    args = parser.parse_args(argv)
    findings, scans = scan_all()
    text, sig, flagged = report(findings, scans)
    print(text)
    if args.json:
        Path(args.json).write_text(json.dumps(findings, indent=1) + '\n')
    if args.issue:
        # Filed: the issue carries the findings, so exit 0. Any other non-zero exit (an API error, a crash) then turns
        # the scheduled run red instead of passing for a filing that never happened.
        print('issue:', file_issue(text, sig, flagged, args.run_url, os.environ['GITHUB_REPOSITORY']))
        return 0
    return 1 if flagged else 0


if __name__ == '__main__':
    sys.exit(main())
