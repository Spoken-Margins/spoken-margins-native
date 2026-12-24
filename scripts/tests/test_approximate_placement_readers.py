"""Every reader of "is this friend's Margin placed exactly, or roughly?" asks one helper (#6398).

A friend's podcast Margin placed by the words on one side of it only is a guess: `transcriptVerified` with the
`one-side.v1` algorithm version. Before #6398 each reader decided "approximate" from the evidence class alone
(`[.mapInterpolated, .timestampFallback]`), in seven files, so a new kind of guess would have read as "Placed here" and
"Transcript verified" wherever one reader was missed. Now they all ask
`ImportedAnchorResolution.isApproximatePlacement`. This scan fails when a new source decides approximateness from the
evidence class again, so the next reader uses the helper.

Allowed: the helper itself (`SharingModels.swift`); `StopLayerPlan.swift`, which asks whether a stop has a clock place
and no text place (a different question: where to draw it, not how sure it is); and the placement rules in
`SessionKitAudio`, which make placements rather than read them.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = [ROOT / "Packages/SessionKit/Sources", ROOT / "App"]
ALLOWED = {"SharingModels.swift", "StopLayerPlan.swift"}
# Deciding "approximate" from the class: an equality test or an array of the two guess classes.
PATTERNS = [
    re.compile(r"evidenceClass\s*(?:==|!=)\s*\.mapInterpolated"),
    re.compile(r"evidenceClass\s*(?:==|!=)\s*\.timestampFallback"),
    re.compile(r"\[\s*\.mapInterpolated\s*,\s*\.timestampFallback\s*\]"),
    re.compile(r"\[\s*\.timestampFallback\s*,\s*\.mapInterpolated\s*\]"),
]


def offenders(roots=SOURCES):
    found = []
    for root in roots:
        for path in sorted(root.rglob("*.swift")):
            if (path.name in ALLOWED or "SessionKitAudio" in path.parts or "Tests" in path.parts
                    or path.name.endswith("Tests.swift")):
                continue
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if line.lstrip().startswith("//"):
                    continue
                if any(pattern.search(line) for pattern in PATTERNS):
                    found.append(f"{path.relative_to(ROOT) if path.is_relative_to(ROOT) else path}:{number}: {line.strip()}")
    return found


class ApproximatePlacementReadersTest(unittest.TestCase):
    def test_no_reader_decides_approximate_from_the_class(self):
        found = offenders()
        self.assertEqual(found, [], "Use ImportedAnchorResolution.isApproximatePlacement (#6398):\n" + "\n".join(found))

    def test_the_scan_catches_each_form(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Reader.swift").write_text(
                "let a = resolution.evidenceClass == .mapInterpolated\n"
                "let b = r.evidenceClass != .timestampFallback\n"
                "let c = [.mapInterpolated, .timestampFallback].contains(x)\n"
                "// evidenceClass == .mapInterpolated in a comment is fine\n",
                encoding="utf-8")
            (root / "StopLayerPlan.swift").write_text("let a = r.evidenceClass == .mapInterpolated\n", encoding="utf-8")
            self.assertEqual(len(offenders([root])), 3)

    def test_the_helper_is_where_the_scan_says(self):
        models = (ROOT / "Packages/SessionKit/Sources/SessionKit/SharingModels.swift").read_text(encoding="utf-8")
        self.assertIn("public var isApproximatePlacement: Bool", models)


if __name__ == "__main__":
    unittest.main()
