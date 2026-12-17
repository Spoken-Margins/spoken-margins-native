import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import dep_vuln_watch as dv  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
REPO = 'Spoken-Margins/spoken-margins-native'


def npm_report(name='css-what', severity='moderate', ident='GHSA-4x64-245j-54h4'):
    return {'auditReportVersion': 2, 'vulnerabilities': {
        name: {'name': name, 'severity': severity, 'fixAvailable': True, 'via': [
            {'source': 1, 'name': name, 'title': 'a flaw', 'url': f'https://github.com/advisories/{ident}',
             'severity': severity, 'range': '<8.1.0'}]},
        'css-select': {'name': 'css-select', 'severity': severity, 'via': ['css-what']}}}


CLEAN_NPM = {'auditReportVersion': 2, 'vulnerabilities': {}, 'metadata': {}}

# The shape govulncheck v1.11.0 -json prints: pretty-printed objects one after another.
GO_STREAM = '\n'.join(json.dumps(obj, indent=2) for obj in [
    {'config': {'scanner_name': 'govulncheck', 'go_version': 'go1.27.3'}},
    {'osv': {'id': 'GO-2026-6859', 'summary': 'HTTP/1 server crash', 'aliases': ['CVE-2026-97054']}},
    {'osv': {'id': 'GO-2026-7000', 'summary': 'imported only'}},
    {'finding': {'osv': 'GO-2026-6859', 'fixed_version': 'v1.27.4',
                 'trace': [{'module': 'stdlib', 'version': 'v1.27.3'}]}},
    {'finding': {'osv': 'GO-2026-6859', 'fixed_version': 'v1.27.4',
                 'trace': [{'module': 'stdlib', 'version': 'v1.27.3', 'package': 'net/http', 'function': 'Read'},
                           {'module': 'spokenmargins.dev/bridge', 'function': 'Fetch'}]}},
    {'finding': {'osv': 'GO-2026-7000', 'fixed_version': 'v1.27.5',
                 'trace': [{'module': 'stdlib', 'version': 'v1.27.3', 'package': 'net/mail'}]}},
])


class FakeGitHub:
    """Answers the calls file_issue makes, and records the writes."""

    def __init__(self, issues=(), comments=()):
        self.issues, self.comments, self.writes = list(issues), list(comments), []

    def __call__(self, method, path, body=None):
        if method == 'POST':
            self.writes.append((path, body))
            return {}
        if '/comments' in path:
            return self.comments
        return self.issues


class ParserTests(unittest.TestCase):
    def test_web_finding_at_moderate_is_flagged(self):
        found = dv.npm_findings('web', npm_report())
        self.assertEqual([(f['package'], f['id'], f['flagged']) for f in found],
                         [('css-what', 'GHSA-4x64-245j-54h4', True)])  # css-select's via names a package: not its own

    def test_low_severity_is_listed_not_flagged(self):
        self.assertFalse(dv.npm_findings('web', npm_report(severity='low'))[0]['flagged'])

    def test_root_package_not_in_a_shipped_bundle_is_listed_not_flagged(self):
        """css-what reaches the root's production tree through defuddle -> linkedom, but esbuild never bundles it."""
        found = dv.npm_findings('bundles', npm_report(), shipped={'defuddle', 'turndown'})
        self.assertFalse(found[0]['flagged'])
        self.assertIn('not compiled', found[0]['note'])
        self.assertTrue(dv.npm_findings('bundles', npm_report(name='turndown'), shipped={'turndown'})[0]['flagged'])

    def test_npm_error_is_flagged_as_could_not_check(self):
        found = dv.npm_findings('web', {'error': {'code': 'ENOTFOUND', 'summary': 'registry unreachable'}})
        self.assertEqual((found[0]['id'], found[0]['flagged']), ('could-not-check', True))

    def test_go_called_is_flagged_imported_is_listed(self):
        found = {f['id']: f for f in dv.go_findings('server', GO_STREAM)}
        self.assertTrue(found['GO-2026-6859']['flagged'])
        self.assertIn('CVE-2026-97054', found['GO-2026-6859']['title'])
        self.assertEqual(found['GO-2026-6859']['fix'], 'fixed in v1.27.4')
        self.assertFalse(found['GO-2026-7000']['flagged'])

    def test_go_without_a_report_is_could_not_check(self):
        for text in ('', 'not json', json.dumps({'progress': {}})):
            with self.subTest(text=text):
                self.assertEqual(dv.go_findings('server', text)[0]['id'], 'could-not-check')

    def test_bundled_packages_read_from_the_real_notices(self):
        names = dv.bundled_packages((ROOT / n).read_text() for n in dv.NOTICES)
        self.assertIn('defuddle', names)
        self.assertNotIn('linkedom', names)
        self.assertNotIn('no third-party packages', names)

    def test_signature_is_stable_and_ignores_listed_findings(self):
        flagged = dv.npm_findings('web', npm_report())
        listed = dv.npm_findings('web', npm_report(name='other', severity='low'))
        _, sig_a, _ = dv.report(flagged, ('web',))
        _, sig_b, _ = dv.report(flagged + listed, ('web',))
        self.assertEqual(sig_a, sig_b)
        self.assertEqual(dv.report(listed, ('web',))[1], 'clean')


class RetryTests(unittest.TestCase):
    def test_a_scan_that_could_not_check_is_tried_once_more(self):
        answers = [[dv.could_not_check('web', 'blip')], []]
        self.assertEqual(dv.twice(lambda: answers.pop(0)), [])
        self.assertEqual(answers, [])

    def test_a_clean_scan_runs_once(self):
        calls = []
        dv.twice(lambda: calls.append(1) or [])
        self.assertEqual(calls, [1])


class IssueTests(unittest.TestCase):
    def file(self, findings, github):
        text, sig, flagged = dv.report(findings, ('web', 'bundles', 'server'))
        return dv.file_issue(text, sig, flagged, 'https://run', REPO, call=github)

    def test_fixture_finding_opens_the_issue(self):
        github = FakeGitHub()
        self.assertEqual(self.file(dv.npm_findings('web', npm_report()), github), 'open')
        path, body = github.writes[0]
        self.assertEqual(path, f'/repos/{REPO}/issues')
        self.assertEqual(body['title'], dv.TITLE)
        self.assertEqual(body['labels'], ['ready', 'area: groundwork'])
        self.assertIn('<!-- dep-vuln-watch: ', body['body'])

    def test_clean_report_opens_nothing(self):
        github = FakeGitHub()
        self.assertEqual(self.file(dv.npm_findings('web', CLEAN_NPM), github), 'nothing')
        self.assertEqual(github.writes, [])

    def test_same_findings_on_the_open_issue_post_nothing(self):
        findings = dv.npm_findings('web', npm_report())
        sig = dv.report(findings, ('web', 'bundles', 'server'))[1]
        issue = {'number': 7, 'title': dv.TITLE, 'body': f'x <!-- dep-vuln-watch: {sig} -->'}
        github = FakeGitHub(issues=[issue])
        self.assertEqual(self.file(findings, github), 'nothing')
        self.assertEqual(github.writes, [])

    def test_changed_findings_comment_on_the_open_issue(self):
        issue = {'number': 7, 'title': dv.TITLE, 'body': 'x <!-- dep-vuln-watch: aaaa -->'}
        github = FakeGitHub(issues=[issue])
        self.assertEqual(self.file(dv.npm_findings('web', CLEAN_NPM), github), 'comment')
        self.assertEqual(github.writes[0][0], f'/repos/{REPO}/issues/7/comments')

    def test_a_pull_request_with_the_title_is_not_the_issue(self):
        github = FakeGitHub(issues=[{'number': 9, 'title': dv.TITLE, 'pull_request': {}}])
        self.assertEqual(self.file(dv.npm_findings('web', npm_report()), github), 'open')


class WorkflowTests(unittest.TestCase):
    def test_runs_on_a_schedule_and_never_per_pr(self):
        text = (ROOT / '.github/workflows/dep-vuln-watch.yml').read_text()
        self.assertIn('schedule:', text)
        self.assertNotIn('pull_request', text)
        self.assertIn('scripts/dep_vuln_watch.py --issue', text)
        self.assertIn('GOTOOLCHAIN: local', text)  # govulncheck must run under go.mod's toolchain


if __name__ == '__main__':
    unittest.main()
