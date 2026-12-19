"""The normalizer against normalizer_table.json, and its vectors against the reference.

Needs the normalizer only (no reference data, no numpy), so it runs anywhere:
    python3 -m unittest research/C2/frontend/test_normalizer_table.py
"""
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from normalize import normalize  # noqa: E402


class NormalizerTable(unittest.TestCase):
    def test_every_row_says_what_it_must(self):
        rows = json.loads((HERE / "normalizer_table.json").read_text(encoding="utf-8"))["rows"]
        self.assertGreaterEqual(len(rows), 60)
        failures = []
        for row in rows:
            spoken = normalize(row["text"])
            missing = [s for s in row.get("has", []) if s not in spoken]
            present = [s for s in row.get("not", []) if s in spoken]
            if missing or present:
                failures.append(f"{row['text']!r} -> {spoken!r} (missing {missing}, unwanted {present})")
        self.assertEqual(failures, [], f"{len(failures)} of {len(rows)} rows fail:\n" + "\n".join(failures))

    def test_generated_vectors_are_current(self):
        """The Swift port is checked against these; regenerate with export_normalizer_vectors.py."""
        vectors = json.loads((HERE / "test_normalizer_vectors.json").read_text(encoding="utf-8"))["normalized"]
        extra = json.loads((HERE / "test_extra_vectors.json").read_text(encoding="utf-8"))["normalized"]
        sentences = json.loads((HERE / "test_vectors.json").read_text(encoding="utf-8"))["sentences"]
        stale = [t for t, n in {**vectors, **extra}.items() if normalize(t) != n]
        stale += [s["text"] for s in sentences if normalize(s["text"]) != s["normalized"]]
        self.assertEqual(stale, [], "vectors out of date: run export_normalizer_vectors.py")


if __name__ == "__main__":
    unittest.main()
