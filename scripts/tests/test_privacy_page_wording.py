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
ANDROID = ROOT / "Android"

APPROVED = {
    "voices": "Extra voices come from their publishers, mostly Hugging Face, plus a few licence files from other sites and "
              "our own server. Nothing from your library is sent.",
    "followed shows": "Followed shows and websites are checked when the app opens or returns to the foreground, and now and "
                      "then in the background when iOS allows it.",
    "reported links": "If a link is reported as child sexual abuse material, we keep the locked copy and the full link the "
                      "reporter sent for one year, so it can be passed to the authorities.",
    "web listener": "The web listener keeps your shows and Margins in your browser. Searches go to Apple. If a show can't be "
                    "read directly and you agree, our server fetches it for you. The speech model comes from Hugging Face.",
    "install code": "To make a link, your phone makes a random code for this copy of the app. Our server uses it to check "
                    "the app is real and to count reports, and deletes it after 90 days without use. If your links were "
                    "reported, it keeps a note of that, with no name, which can last longer.",
}
# The Android section (approved 2026-12-24). Each sentence, and the code that makes it true.
ANDROID_APPROVED = {
    "It asks Android to leave its data out of your phone's backup":
        ("app/src/main/AndroidManifest.xml", 'android:allowBackup="false"'),
    "The app asks only for the on-device kind, and sends your recording to no other service.":
        ("core/recording/src/main/kotlin/com/spokenmargins/recording/Speech.kt", "createOnDeviceSpeechRecognizer("),
    "the app uses only voices that work without the internet":
        ("core/voices/src/main/kotlin/com/spokenmargins/core/voices/SystemVoices.kt", "!it.isNetworkConnectionRequired"),
    "deletes its cookies and stored data afterward":
        ("core/data/src/main/kotlin/com/spokenmargins/data/importing/PageReader.kt", "removeAllCookies("),
    "about every six hours in the background":
        ("core/data/src/main/kotlin/com/spokenmargins/data/following/FollowingRefresh.kt", "(6, TimeUnit.HOURS)"),
    "about every 30 minutes in the background when Android allows it":
        ("core/data/src/main/kotlin/com/spokenmargins/data/notes/NotesWorker.kt", "(30, TimeUnit.MINUTES)"),
    "Your access token or key is locked with a key held in Android's Keystore.":
        ("core/data/src/main/kotlin/com/spokenmargins/data/notes/AndroidNotes.kt", "KeystoreSecretStore("),
    # Share links, approved 2026-12-25. Only a build given a Cloud project makes them.
    "Some test builds can make a share link and take answers through it":
        ("app/build.gradle.kts", 'gradleProperty("smPlayCloudProject").getOrElse("0")'),
    "asks Google to confirm that the app and phone are genuine":
        ("core/data/src/main/kotlin/com/spokenmargins/data/sharing/LinkProof.kt", "IntegrityManagerFactory.createStandard("),
    "a scrambled form of the ID Android gives it on your phone":
        ("core/data/src/main/kotlin/com/spokenmargins/data/sharing/LinkProof.kt", "Settings.Secure.ANDROID_ID"),
    "The Android app has no setting to hide \u201cOpened\u201d on links you send.":
        ("bridge/Sources/AndroidCore/Handlers/LinkMakingHandlers.swift", "receiptsOn: true"),
}
CALENDAR = ("A meeting's name, people and notes go into its session. They leave the phone when you share that session, and the "
            "name also goes with its Margins if you send Margins to Readwise or a notes folder.")
CALENDAR_RETIRED = ("Nothing from your calendar is sent anywhere", "Your calendar stays on this phone")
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

    def test_the_android_section_matches_the_android_app(self):
        page = " ".join(Paragraphs(read(SITE / "privacy/index.html")).found)
        for words, (path, code) in ANDROID_APPROVED.items():
            self.assertEqual(page.count(words), 1, words)
            self.assertIn(code, read(ANDROID / path), words)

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

    def test_the_install_code_is_deleted_after_90_idle_days_unless_a_sender_was_reported(self):
        self.assertRegex(read(SERVER / "cmd/smserver/main.go"), r'"idle-days", 90\b')
        self.assertIn("A sender on the ladder keeps their file", read(SERVER / "internal/senders/senders.go"))

    def test_calendar_words_in_settings_and_the_permission_prompt(self):
        views = APP / "Sources/SpokenMarginsApp/CalendarLinkViews.swift"
        for path in (views, ROOT / "project.yml", APP / "Info.plist"):
            words = read(path)
            self.assertIn(CALENDAR, words, path.relative_to(ROOT))
            for claim in CALENDAR_RETIRED:
                self.assertNotIn(claim, words, path.relative_to(ROOT))
        # Why the name is mentioned: the session takes the meeting's title, and Readwise highlights carry the item's.
        self.assertIn("title: meeting.title", read(APP / "Sources/SpokenMarginsApp/LiveSessionController.swift"))
        self.assertIn("export.item.title", read(ROOT / "Packages/SessionKit/Sources/SessionKit/ReadwiseHighlightClient.swift"))


if __name__ == "__main__":
    unittest.main()
