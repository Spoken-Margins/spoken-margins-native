"""A quote link opened without the app (#7025) is answered by plain files, so only the normal web and site deploys are
needed: `Site/q/` hands spokenmargins.com/q#… to the web listener, and deploy-web.sh puts the app's page at q/.
"""
import re
import shutil
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / 'Site/q/index.html'
SCRIPT = ROOT / 'Site/q/go.js'

HARNESS = """
const link = {};
let went = null;
globalThis.document = { getElementById: (id) => (id === 'open' ? link : null) };
globalThis.window = { location: { hash: process.argv[1], replace: (to) => { went = to; } } };
require(process.argv[2]);
console.log(JSON.stringify([went, link.href]));
"""


class QuoteLinkPageTests(unittest.TestCase):
    def test_the_site_page_runs_only_its_own_script(self):
        html = PAGE.read_text()
        # An inline script would be refused by the site's Content-Security-Policy; a relative path would break at /q.
        self.assertEqual(re.findall(r'<script([^>]*)>(.*?)</script>', html, re.S), [(' src="/q/go.js"', '')])
        self.assertIn('id="open" href="https://app.spokenmargins.com/q/"', html)

    @unittest.skipUnless(shutil.which('node'), 'node is not installed')
    def test_the_hash_is_carried_to_the_web_listener_unchanged(self):
        for fragment in ('', '#episode=https%3A%2F%2Fexample.com%2Fa.mp3&at=23:10&quote=a+b&note=100%25+%26+more'):
            out = subprocess.run(['node', '-e', HARNESS, fragment, str(SCRIPT)],
                                 check=True, capture_output=True, text=True).stdout.strip()
            to = 'https://app.spokenmargins.com/q/' + fragment
            self.assertEqual(out, f'["{to}","{to}"]')

    def test_the_web_deploy_builds_the_quote_page(self):
        script = (ROOT / 'research/B4/deploy/deploy-web.sh').read_text()
        self.assertIn('cp "${dist}/link.html" "${dist}/q/index.html"', script)


if __name__ == '__main__':
    unittest.main()
