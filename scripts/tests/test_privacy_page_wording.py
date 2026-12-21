"""The privacy page's owner-approved sentences (#6539, approved 2026-12-21) and the behaviour each one describes.

The words are the owner's: a sentence changes only with his yes. The claims they replaced were false (a 2026-12-18 audit),
so no page of the site may say them again.
"""
import json
import re
import unittest
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "Site"
APP = ROOT / "App/SpokenMarginsApp"
SERVER = ROOT / "research/B4/server"

APPROVED = {
    "voices": "Extra voices come from their publishers, mostly Hugging Face, plus a few licence files from other sites and "
              "our own server. Nothing from your library is sent.",
    "followed shows": "Followed shows and websites are checked when the app opens or returns to the foreground, and now and "
                      "then in the background when iOS allows it.",
    "reported links": "If a link is reported as child sexual abuse material, we keep the locked copy and the full link the "
                      "reporter sent for one year, so it can be passed to the authorities.",
    "web listener": "The web listener keeps your shows and Margins in your browser. Searches go to Apple. If a show can't be "
                    "read directly and you agree, our server fetches it for you. The speech model comes from Hugging Face.",
}
RETIRED = (
    "does not pass through our server",
    "come straight from their publishers",
    "checked for new items automatically when the app opens or returns to the foreground.",
)


class Paragraphs(HTMLParser):
    """The text of each <p>, with the whitespace collapsed."""

    def __init__(self, html: str):
        super().__init__()
        self.found: list[str] = []
        self.inside = False
        self.feed(html)

    def handle_starttag(self, tag, attrs):
        if tag == "p":
            self.inside = True
            self.found.append("")

    def handle_endtag(self, tag):
        if tag == "p":
            self.inside = False

    def handle_data(self, data):
        if self.inside:
            self.found[-1] = re.sub(r"\s+", " ", self.found[-1] + data)


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


class PrivacyPageWordingTests(unittest.TestCase):
    def test_each_approved_sentence_is_on_the_page_once(self):
        paragraphs = Paragraphs(read(SITE / "privacy/index.html")).found
        for name, words in APPROVED.items():
            self.assertEqual(sum(p.count(words) for p in paragraphs), 1, name)

    def test_no_page_repeats_a_claim_they_replaced(self):
        for page in SITE.rglob("*.html"):
            words = " ".join(Paragraphs(read(page)).found)
            for claim in RETIRED:
                self.assertNotIn(claim, words, page.relative_to(ROOT))

    def test_voice_files_come_mostly_from_hugging_face_and_our_server_sends_only_licences(self):
        catalog = json.loads(read(APP / "Resources/VoiceCatalog/catalog-snapshot.json"))
        urls = []

        def collect(value):
            if isinstance(value, dict):
                for key, inner in value.items():
                    urls.extend(inner) if key == "sources" else collect(inner)
            elif isinstance(value, list):
                for inner in value:
                    collect(inner)

        collect(catalog)
        hosts = [urlsplit(url).hostname for url in urls]
        self.assertGreater(hosts.count("huggingface.co"), len(hosts) / 2)
        ours = [url for url in urls if urlsplit(url).hostname == "spokenmargins.proximitytoprogress.com"]
        self.assertTrue(ours, "no voice file comes from our server now: the sentence needs the owner")
        for url in ours:
            self.assertIn("/licenses/", url)

    def test_the_other_sentences_still_match_the_code(self):
        sources = APP / "Sources/SpokenMarginsApp"
        self.assertIn("BGAppRefreshTaskRequest(", read(sources / "FollowedSourceBackgroundRefreshController.swift"))
        self.assertIn("FollowedSourceBackgroundRefreshController.shared.register()", read(sources / "SpokenMarginsApp.swift"))
        self.assertIn("return from.UTC().AddDate(1, 0, 0)", read(SERVER / "internal/links/hold.go"))
        self.assertIn("if (!options.consent) throw new NeedsRelayConsent(url);", read(ROOT / "Web/src/sources/read.ts"))
        self.assertIn("https://itunes.apple.com/search", read(ROOT / "Web/src/sources/search.ts"))
        self.assertIn("HUGGING_FACE = 'https://huggingface.co'", read(ROOT / "Web/src/transcribe/catalog.ts"))


if __name__ == "__main__":
    unittest.main()
