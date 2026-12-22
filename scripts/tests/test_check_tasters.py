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
