"""The #6353 grouping trial: same rule as SessionKit's SimilarMargins, and counts only in its output."""

import io
import json
import sqlite3
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import week_grouping_trial as trial  # noqa: E402

TABLE = ROOT / "Packages/SessionKit/Tests/SessionKitCoreTests/Fixtures/similar-margins-table.json"
SWIFT = ROOT / "Packages/SessionKit/Sources/SessionKit/SimilarMargins.swift"


class SameRuleAsThePhone(unittest.TestCase):
    def test_the_shared_table(self):
        pairs = json.loads(TABLE.read_text())["pairs"]
        self.assertGreaterEqual(len(pairs), 10)
        for pair in pairs:
            a, b = trial.content_words(pair["a"]), trial.content_words(pair["b"])
            self.assertEqual(trial.go_together(a, b), pair["together"], pair["name"])

    def test_constants_and_stop_words_match_the_swift(self):
        swift = SWIFT.read_text()
        self.assertIn(f"minimumShared = {trial.MINIMUM_SHARED}", swift)
        self.assertIn(f"minimumOverlap = {trial.MINIMUM_OVERLAP}", swift)
        self.assertIn(f"maximumSize = {trial.MAXIMUM_SIZE}", swift)
        block = swift.split("static let stopWords: Set<String> = [", 1)[1].split("]", 1)[0]
        swift_words = {w.strip().strip('"') for w in block.replace("\n", " ").split(",") if w.strip()}
        self.assertEqual(swift_words, trial.STOP_WORDS)

    def test_groups_like_the_swift_tests(self):
        entries = [("noah", "salaried middle management"), ("sour", "starter feeding schedule"),
                   ("hf", "selling to salaried middle managers"), ("hf", "middle salaried management again"),
                   ("bake", "sourdough starter feeding")]
        self.assertEqual(trial.groups(entries), [[0, 2], [1, 4]])


class CountsOnly(unittest.TestCase):
    def test_a_store_report_holds_no_words_titles_or_ids(self):
        secret = "Zanzibar marmalade spreadsheet"
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "store.sqlite"
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE records (kind TEXT, id TEXT, session_id TEXT, item_id TEXT, payload TEXT)")
            rows = [("a", "item-secret-1", f"{secret} one", "2026-12-07T10:00:00Z"),
                    ("b", "item-secret-2", f"{secret} two", "2026-12-08T10:00:00Z"),
                    ("c", "item-secret-3", "unrelated words here", "2026-12-09T10:00:00Z")]
            for margin_id, item, words, made in rows:
                payload = {"id": margin_id, "itemId": item, "transcript": words, "createdAt": made, "status": "active"}
                db.execute("INSERT INTO records VALUES ('interjection', ?, 's', ?, ?)", (margin_id, item, json.dumps(payload)))
            db.commit()
            db.close()
            out = io.StringIO()
            with redirect_stdout(out):
                trial.main(["--store", str(path)])
        text = out.getvalue()
        result = json.loads(text)
        self.assertEqual(result["margins_in_those_weeks"], 3)
        self.assertEqual(result["groups"], 1)
        self.assertEqual(result["margins_in_groups"], 2)
        for leak in ("Zanzibar", "marmalade", "item-secret", "unrelated"):
            self.assertNotIn(leak, text)


if __name__ == "__main__":
    unittest.main()
