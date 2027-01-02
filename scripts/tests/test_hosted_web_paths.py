"""The hosted web check runs for every file the web build and the browser tests read (#7264).

The list is worked out from the files themselves: every path in Web/vite.config.ts, Web/e2e and Web/src (unit tests
aside: they run on every PR) that reaches outside Web/. A new outside read that the filter does not match fails here. A
path is seen when written as one string (`../../x/y` or `research/B4/…`), not when joined from separate words."""
import os
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / '.github/workflows/hosted-web.yml').read_text()
TOP = sorted(p.name for p in ROOT.iterdir() if p.is_dir() and not p.name.startswith('.') and p.name not in ('Web', 'artifacts', 'node_modules'))
# Their own Playwright configs, run by hand; hosted-web runs neither.
NOT_RUN = ('Web/e2e/a11y/', 'Web/e2e/capture/')
# What the job reads that no source file names: the Node version it installs.
JOB_READS = ('.nvmrc',)
LITERAL = re.compile(r"'([^'\n]*)'|\"([^\"\n]*)\"|`([^`\n]*)`")

# `join(repo, 'Site', 'quiz')`, `resolve(here, '..', '..', 'x')`: the path is spread over the arguments.
CALL = re.compile(r"""\b(?:join|resolve)\(\s*(\w+)\s*((?:,\s*(?:'[^'\n]*'|"[^"\n]*")\s*)+),?\s*\)""")


def web_filter():
    return re.compile(re.search(r"grep -qE '([^']+)' \"\$list\"", WORKFLOW).group(1))


def sources():
    yield ROOT / 'Web/vite.config.ts'
    for folder in ('Web/e2e', 'Web/src'):
        for path in sorted((ROOT / folder).rglob('*')):
            name = path.relative_to(ROOT).as_posix()
            if path.suffix in ('.ts', '.tsx', '.js', '.mjs') and '.test.' not in path.name and not name.startswith(NOT_RUN):
                yield path


def outside_reads(text, path):
    """Repo paths outside Web/ that the source at `path` (repo-relative) names; a folder ends in /."""
    text = re.sub(r'(?m)^\s*(//|\*|/\*).*$', '', text)
    found = set()
    for base, args in CALL.findall(text):
        parts = [a or b for a, b in re.findall(r"""'([^'\n]*)'|"([^"\n]*)\"""", args)]
        if base in ('repo', 'root'):
            found |= repo_path(os.path.normpath(os.path.join(*parts)))
        elif '..' in parts:
            found |= repo_path(os.path.normpath(os.path.join('Web' if base == 'web' else os.path.dirname(path), *parts)))
    for groups in LITERAL.findall(text):
        literal = next((g for g in groups if g), '')
        prefixed = re.match(r'\$\{\w+\}', literal)           # `${repo}research/…`, `${web}../Design/…`
        rest = literal[prefixed.end():] if prefixed else literal
        rest = rest.split('${')[0].split('?')[0]             # `…/web-packets/${name}`, `…/index.html?raw`
        if rest.startswith('../') or rest.startswith('./'):
            base = 'Web' if prefixed else os.path.dirname(path)
            target = os.path.normpath(os.path.join(base, rest))
        elif '/' in rest and rest.split('/')[0] in TOP:
            target = os.path.normpath(rest)
        else:
            continue
        found |= repo_path(target)
    return found


def repo_path(target):
    if target.startswith(('..', 'Web/')) or target in ('Web', '.', 'artifacts') or target.startswith('artifacts/'):
        return set()
    real = ROOT / target
    return {target + '/' if real.is_dir() else target} if real.exists() else set()


def all_reads():
    reads = {}
    for source in sources():
        name = source.relative_to(ROOT).as_posix()
        for target in outside_reads(source.read_text(), name):
            reads.setdefault(target, name)
    return reads


def missed(pattern, reads):
    # A folder is read as a whole, so the filter must match any file in it.
    return sorted(f'{t} (read by {by})' for t, by in reads.items()
                  if not pattern.search(t + 'probe.file' if t.endswith('/') else t))


class HostedWebPaths(unittest.TestCase):
    def test_every_outside_read_runs_the_web_check(self):
        reads = all_reads()
        for known in ('research/B4/server/', 'research/B4/deploy/caddy-web.caddy', 'Design/ink-journeys/',
                      'Contracts/fixtures/margins-control-center/cases.json'):
            self.assertIn(known, reads, 'the scan no longer sees a read it used to')
        self.assertEqual(missed(web_filter(), reads), [])

    def test_what_the_job_itself_reads_and_the_rest_of_the_listed_folders(self):
        for path in JOB_READS + ('.github/workflows/hosted-web.yml', 'Web/src/app/db.ts', 'research/B4/server/internal/api/clubs.go',
                                 'research/B4/contracts/fixtures/link-stub-replies.json'):
            self.assertRegex(path, web_filter())

    def test_docs_and_app_changes_still_skip_it(self):
        for path in ('README.md', 'docs/areas.md', 'App/SpokenMarginsApp/Sources/x.swift', 'research/B4/README.md',
                     'Packages/SessionKit/Sources/SessionKit/x.swift', 'scripts/test-scope.py',
                     'docs/sharing-test-kit/procedure.md', 'docs/sharing-test-kit/README.md'):
            self.assertNotRegex(path, web_filter())

    def test_a_path_spread_over_join_arguments_is_seen(self):
        spec = ("join(repo, 'Site', 'index.html'); join(repo, 'project.yml');"
                " resolve(here, '..', '..', 'docs', 'areas.md')")
        self.assertEqual(outside_reads(spec, 'Web/e2e/new.spec.ts'), {'Site/index.html', 'project.yml', 'docs/areas.md'})

    def test_a_new_outside_read_is_seen(self):
        spec = "const a = join(repo, 'docs/areas.md'); const b = new URL('../../scripts/trunk.py', import.meta.url);"
        self.assertEqual(outside_reads(spec, 'Web/e2e/new.spec.ts'), {'docs/areas.md', 'scripts/trunk.py'})
        self.assertEqual(len(missed(web_filter(), dict.fromkeys(outside_reads(spec, 'Web/e2e/new.spec.ts'), 'new'))), 2)


if __name__ == '__main__':
    unittest.main()
