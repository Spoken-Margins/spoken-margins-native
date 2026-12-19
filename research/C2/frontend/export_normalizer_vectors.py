"""Write the normalizer's vectors, the part of export_for_swift.py that needs the normalizer only.

Run from anywhere:  python3 research/C2/frontend/export_normalizer_vectors.py
Writes (committed): frontend/test_normalizer_vectors.json  every normalizer_table.json input -> normalized text
Refreshes:          frontend/test_extra_vectors.json        the "normalized" text of its existing inputs
Needs no reference data, no numpy and no espeak. A normalizer change that alters a sentence of test_vectors.json
also changes its phonemes and Kitten ids, which only export_for_swift.py (with the reference data) can write, so
this stops instead and names the sentence.
"""
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from normalize import normalize  # noqa: E402


def write_table_vectors() -> int:
    rows = json.loads((HERE / "normalizer_table.json").read_text(encoding="utf-8"))["rows"]
    (HERE / "test_normalizer_vectors.json").write_text(json.dumps({
        "normalized": {row["text"]: normalize(row["text"]) for row in rows},
    }, ensure_ascii=False, indent=0) + "\n", encoding="utf-8")
    return len(rows)


def refresh_extra_vectors() -> int:
    path = HERE / "test_extra_vectors.json"
    extra = json.loads(path.read_text(encoding="utf-8"))
    changed = sum(normalize(t) != n for t, n in extra["normalized"].items())
    extra["normalized"] = {t: normalize(t) for t in extra["normalized"]}
    path.write_text(json.dumps(extra, ensure_ascii=False, indent=0) + "\n", encoding="utf-8")
    return changed


if __name__ == "__main__":
    sentences = json.loads((HERE / "test_vectors.json").read_text(encoding="utf-8"))["sentences"]
    moved = [s["text"] for s in sentences if normalize(s["text"]) != s["normalized"]]
    if moved:
        sys.exit("these test_vectors.json sentences now normalize differently; run export_for_swift.py with the "
                 "reference data to rewrite their phonemes and ids:\n" + "\n".join(moved))
    rows = write_table_vectors()
    changed = refresh_extra_vectors()
    print(f"table vectors: {rows} inputs; extra vectors: {changed} normalized texts changed")
