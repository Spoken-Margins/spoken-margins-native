"""scripts/check_tasters.py (#6005): a quote is found through tags, entities, curly quotes and line breaks, and a
missing quote or a failed fetch fails the run. Offline: the pages are strings."""
import importlib.util
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("check_tasters", SCRIPTS / "check_tasters.py")
check_tasters = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_tasters)

QUOTE = "So how does anyone ever develop a value system that’s more than a few bullet points?"


def catalog(*tasters):
    return {"packs": [{"id": f"pack-{i}", "taster": {"url": f"https://example.com/{i}", "quote": quote}}
                      for i, quote in enumerate(tasters)] + [{"id": "no-taster"}]}


class QuoteFoundTests(unittest.TestCase):
    def test_found_through_markup_entities_and_line_breaks(self):
        page = ("<html><head><style>p{}</style><script>var x = 'So how';</script></head><body><p>So how does "
                "<em>anyone</em> ever\n develop a value&nbsp;system that&#8217;s more than a few bullet points?</p>")
        self.assertTrue(check_tasters.quote_found(QUOTE, page))

    def test_straight_and_curly_quotes_are_the_same(self):
        self.assertTrue(check_tasters.quote_found(QUOTE.replace("’", "'"), f"<p>{QUOTE}</p>"))
        self.assertTrue(check_tasters.quote_found(QUOTE, "<p>" + QUOTE.replace("’", "&#39;") + "</p>"))

    def test_a_tag_before_punctuation_leaves_no_gap(self):
        self.assertTrue(check_tasters.quote_found("the costs of code requirements.",
                                                  "<p>the costs of <a href='#'>code requirements</a>.</p>"))

    def test_an_edited_passage_is_not_found(self):
        self.assertFalse(check_tasters.quote_found(QUOTE, "<p>So how does anyone develop values?</p>"))
        self.assertFalse(check_tasters.quote_found(QUOTE, "<script>" + QUOTE + "</script>"), "scripts are not the page's words")


class RunTests(unittest.TestCase):
    def run_main(self, data, pages):
        def fetcher(url):
            if url not in pages:
                raise OSError("unreachable")
            return pages[url]
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "catalog.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            out = io.StringIO()
            with redirect_stdout(out):
                status = check_tasters.main(["--catalog", str(path)], fetcher=fetcher)
        return status, out.getvalue()

    def test_every_quote_found_passes(self):
        status, out = self.run_main(catalog(QUOTE), {"https://example.com/0": f"<p>{QUOTE}</p>"})
        self.assertEqual(status, 0)
        self.assertIn("1 of 1", out)

    def test_a_missing_quote_and_a_failed_fetch_are_listed_and_fail(self):
        status, out = self.run_main(catalog(QUOTE, QUOTE, QUOTE),
                                    {"https://example.com/0": f"<p>{QUOTE}</p>", "https://example.com/1": "<p>changed</p>"})
        self.assertEqual(status, 1)
        self.assertIn("pack-1: quote not found", out)
        self.assertIn("pack-2: could not fetch", out)
        self.assertIn("1 of 3", out)


if __name__ == "__main__":
    unittest.main()


FEED = """<?xml version="1.0"?><rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Show</title>
<item><guid>other</guid><enclosure url="https://audio.example.com/other.mp3"/></item>
<item><guid>ep-42</guid><enclosure url="https://audio.example.com/42.mp3"/>
<podcast:transcript url="https://t.example.com/42.html" type="text/html"/>
<podcast:transcript url="https://t.example.com/42.vtt" type="text/vtt"/></item>
</channel></rss>"""

VTT = """WEBVTT

0:28:17.100 --> 0:28:22.890
<v Speaker 1>she did. But that's not quite the end of the story.

0:28:24.270 --> 0:28:27.690
<v Speaker 1>Let's go back to that crucial moment when Vice Admiral

0:28:27.770 --> 0:28:31.690
<v Speaker 1>Fleming and Captain Surfering Hansen stood in front of the
"""

EPISODE_QUOTE = "Let’s go back to that crucial moment when Vice Admiral Fleming and Captain Surfering Hansen stood"


def episode_taster(guid="ep-42", ads=False, quote=EPISODE_QUOTE):
    return {"quote": quote, "episode": {"feedURL": "https://feeds.example.com/show.xml", "guid": guid, "adsShiftTimes": ads}}


def getter(lengths=(1000, 1000), feed=FEED, vtt=VTT):
    served = list(lengths)

    def get(url, headers=None):
        if url.endswith("show.xml"):
            return feed.encode(), {}
        if url.endswith(".vtt"):
            return vtt.encode(), {}
        if url.endswith(".mp3"):
            return b"ab", {"Content-Range": f"bytes 0-1/{served.pop(0) if served else 1000}"}
        raise OSError(f"unexpected fetch {url}")
    return get


class EpisodeTasterTests(unittest.TestCase):
    def test_a_placed_quote_with_steady_audio_passes(self):
        self.assertEqual(check_tasters.check_episode("p", episode_taster(), getter()), [])

    def test_the_quote_is_placed_where_the_app_places_it(self):
        segments = check_tasters.transcript_segments(VTT, "text/vtt")
        self.assertEqual(check_tasters.quote_start_ms(EPISODE_QUOTE, segments), 1_704_270)
        self.assertEqual(check_tasters.quote_start_ms("Let's go back to that critical moment when Vice Admiral Fleming", segments),
                         1_704_270, "one word may differ")
        self.assertIsNone(check_tasters.quote_start_ms("Let's come back to that critical moment when Vice Admiral Fleming", segments))
        self.assertIsNone(check_tasters.quote_start_ms("too short here", segments))

    def test_an_episode_gone_from_the_feed_fails(self):
        problems = check_tasters.check_episode("p", episode_taster(guid="gone"), getter())
        self.assertEqual(len(problems), 1)
        self.assertIn("no longer in its feed", problems[0])

    def test_an_episode_past_the_apps_item_limit_fails(self):
        items = "".join(f"<item><guid>g{i}</guid></item>" for i in range(check_tasters.FEED_ITEM_LIMIT))
        feed = FEED.replace("<item><guid>other</guid>", items + "<item><guid>other</guid>")
        problems = check_tasters.check_episode("p", episode_taster(), getter(feed=feed))
        self.assertIn("past the 200", problems[0])

    def test_a_quote_not_in_the_transcript_fails(self):
        problems = check_tasters.check_episode("p", episode_taster(quote="Words this episode never says out loud at any point"), getter())
        self.assertIn("quote not placed", problems[0])

    def test_audio_that_changes_length_needs_the_ads_flag(self):
        problems = check_tasters.check_episode("p", episode_taster(ads=False), getter(lengths=(1000, 1200)))
        self.assertIn("adsShiftTimes is false", problems[0])
        self.assertEqual(check_tasters.check_episode("p", episode_taster(ads=True), getter(lengths=(1000, 1200))), [])

    def test_main_counts_episode_tasters_and_fails_on_one(self):
        data = {"packs": [{"id": "p", "podcastTaster": episode_taster(guid="gone")}]}
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(data, handle)
        out = io.StringIO()
        with redirect_stdout(out):
            code = check_tasters.main(["--catalog", handle.name], fetcher=lambda url: "", getter=getter())
        self.assertEqual(code, 1)
        self.assertIn("0 of 1 episode tasters placed", out.getvalue())
