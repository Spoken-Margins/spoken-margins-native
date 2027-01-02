"""The inventory of scans is whole and names real tests (#7270).

`scripts/swift_scan_backing.tsv` says, for each module in `swift_scan_tests.SCANS`, which behaviour test backs it or
that it guards the text only. This fails when a scan has no line, a line has no scan, or a named test is gone.
"""
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import swift_scan_tests  # noqa: E402

INVENTORY = ROOT / "scripts/swift_scan_backing.tsv"
TEXT_ONLY = "guards the text, not the behaviour"
SWIFT_TEST_FOLDERS = ("Packages/SessionKit/Tests", "App/SpokenMarginsAppTests", "App/SpokenMarginsAppUITests")


def rows(text: str) -> list[tuple[str, str]]:
    return [tuple(line.split("\t")[:2]) for line in text.splitlines() if line and not line.startswith("#")]


def test_sources() -> list[str]:
    paths = [path for folder in SWIFT_TEST_FOLDERS for path in (ROOT / folder).rglob("*.swift")]
    paths += (ROOT / "scripts/tests").glob("test_*.py")
    return [path.read_text(errors="ignore") for path in paths]


def exists(reference: str, sources: list[str]) -> bool:
    """Whether the class, or an extension of it, has the test method. Commented-out lines don't count."""
    match = re.fullmatch(r"(\w+)\.(test\w+)", reference)
    if not match:
        return False
    owner = re.compile(rf"\b(class|extension)\s+{match[1]}\b")
    method = re.compile(rf"\b(func|def)\s+{match[2]}\s*\(")
    for source in sources:
        live = re.sub(r"(?s)/\*.*?\*/", "", source)
        live = re.sub(r"(?m)^\s*(//|#).*$", "", live)
        # One block per top-level declaration, so a method of the next class isn't taken for this one's.
        blocks = re.split(r"(?m)^(?=(?:[@\w()]+[ \t]+)*(?:class|extension|struct|enum)[ \t]+\w)", live)
        if any(owner.search(block.split("\n", 1)[0]) and method.search(block) for block in blocks):
            return True
    return False


class SwiftScanBackingTests(unittest.TestCase):
    def test_every_scan_has_exactly_one_line(self):
        named = [row[0] for row in rows(INVENTORY.read_text())]
        self.assertEqual(sorted(named), sorted(swift_scan_tests.SCANS),
                         "add or remove the scan's line in scripts/swift_scan_backing.tsv")

    def test_every_line_says_text_only_or_names_tests_that_exist(self):
        sources = test_sources()
        missing = [f"{module}: {reference}" for module, backing in rows(INVENTORY.read_text()) if backing != TEXT_ONLY
                   for reference in backing.split("; ") if not exists(reference, sources)]
        self.assertEqual(missing, [], "a named behaviour test is gone: name another, or say the scan guards the text only")

    def test_the_lookup_refuses_a_test_that_is_not_there(self):
        sources = ["final class AlphaTests: XCTestCase {\n    func testOne() {}\n}\n"]
        sources.append("// func testGone() {}\nfinal class GammaTests {\n    // func testOff() {}\n}\nfinal class DeltaTests {\n    func testTheirs() {}\n}\n")
        self.assertTrue(exists("AlphaTests.testOne", sources))
        self.assertTrue(exists("DeltaTests.testTheirs", sources))
        for reference in ("GammaTests.testOff", "GammaTests.testTheirs"):
            self.assertFalse(exists(reference, sources), reference)
        for reference in ("AlphaTests.testTwo", "BetaTests.testOne", "AlphaTests", "testOne", ""):
            self.assertFalse(exists(reference, sources), reference)


if __name__ == "__main__":
    unittest.main()
