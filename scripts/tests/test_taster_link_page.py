"""The taster link's page without the app (Site/t/, #6514).

Node runs scripts/tests/taster_link_page.test.mjs on the Node .nvmrc names, found the way the web step finds it; this
file checks what Node can't: the page fetches only our own catalog and sends the browser nowhere but a catalog page. If
no suitable Node is installed the test fails; it never skips.
"""
import importlib.util
import re
import subprocess
import sys
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))
PAGE = ROOT / "Site" / "t"

spec = importlib.util.spec_from_file_location("verification_for_taster_link_page", SCRIPTS / "verify-tests.py")
verification = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verification)


class TasterLinkPageNodeTests(unittest.TestCase):
    def test_the_page_tests_pass_on_the_pinned_node(self):
        node = verification.node_for_nvmrc() / "node"
        result = subprocess.run([str(node), "--test", "scripts/tests/taster_link_page.test.mjs"],
                                cwd=ROOT, capture_output=True, text=True, timeout=120)
        tail = "\n".join((result.stdout + result.stderr).splitlines()[-40:])
        self.assertEqual(result.returncode, 0, tail)


class TasterLinkPagePromisesTests(unittest.TestCase):
    def test_the_page_asks_only_for_the_sites_own_catalog(self):
        source = (PAGE / "page.js").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r'new URL\("([^"]+)"', source), ["/onboarding/catalog/v1/catalog.json"])
        for stored in ("localStorage", "sessionStorage", "document.cookie", "indexedDB"):
            self.assertNotIn(stored, source)

    def test_the_page_has_no_inline_script_for_the_sites_csp(self):
        html = (PAGE / "index.html").read_text(encoding="utf-8")
        scripts = re.findall(r"<script\b([^>]*)>(.*?)</script>", html, re.S)
        self.assertEqual(scripts, [(' type="module" src="./page.js"', "")])

    def test_the_association_file_does_not_list_t_yet(self):
        # The app must ship the route in a build testers run before iOS sends /t/ links to it (#6514, Done when 2);
        # the second PR adds the line.
        aasa = (ROOT / "Site" / ".well-known" / "apple-app-site-association").read_text(encoding="utf-8")
        self.assertNotIn("/t/", aasa)


if __name__ == "__main__":
    unittest.main()
