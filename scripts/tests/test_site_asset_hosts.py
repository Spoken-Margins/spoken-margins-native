"""Site pages take their stylesheets, scripts and pictures from the host that served them, never the old one (#7213)."""
import unittest
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "Site"
OLD_HOST = "spokenmargins.proximitytoprogress.com"


class Loads(HTMLParser):
    """Every attribute value of a page's link, script and img tags that names the old host."""

    def __init__(self, page: str) -> None:
        super().__init__()
        self.found: list[str] = []
        self.feed(page)

    def handle_starttag(self, tag, attrs):
        if tag in ("link", "script", "img"):
            self.found += [value for _, value in attrs if value and OLD_HOST in value.lower()]


class SiteAssetHostTests(unittest.TestCase):
    def test_no_page_loads_from_the_old_host(self):
        pages = sorted(SITE.rglob("*.html"))
        self.assertTrue(pages)
        offenders = {str(page.relative_to(ROOT)): found for page in pages
                     if (found := Loads(page.read_text(encoding="utf-8")).found)}
        self.assertEqual(offenders, {})


if __name__ == "__main__":
    unittest.main()
