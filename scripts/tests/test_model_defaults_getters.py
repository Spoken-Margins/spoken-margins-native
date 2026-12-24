"""No computed property of the app model reads `UserDefaults` (#5741).

Screens read the model's properties from their bodies. A `UserDefaults` read answers from the process's copy until a
write marks it stale, and then waits on a synchronous round trip to the preferences daemon: on the desk's warm start
`NextMarginPill.body` -> `marginsAutoplay` -> `marginsAutoplayIncludesHeard` held the main thread 993 ms there. A
preference a body reads is kept in memory instead (`DefaultsCache`).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "App" / "SpokenMarginsApp" / "Sources" / "SpokenMarginsApp"
READ = re.compile(r"UserDefaults\.standard\.(bool|string|stringArray|integer|double|object|array|dictionary|data|url)\(forKey:")
# `var name: Type {` with no `=`: a computed property, read every time.
COMPUTED = re.compile(r"^\s*(?:@\w+\s+)*(?:(?:private|fileprivate|internal|public)\s+)?var\s+\w+\s*:\s*[^=]+\{")


# Getters left on `UserDefaults` because their key holds a dot, which key-value observing reads as a path, so
# `DefaultsCache` could not follow its writes (audit of PR #6215 at 785f9b3). All three serve the Library's Getting
# started section and Help, not the player. Name: the getter's `var` name.
DOTTED_KEY_GETTERS = {
    "gettingStartedOrder": "GettingStarted.pickedTileKey is firstRun.pickedTile",
    "gettingStartedOpenRows": "GettingStarted.shownTickedKey is gettingStarted.shownTickedV1",
    "isGettingStartedDismissed": "GettingStarted.dismissedKey is gettingStarted.dismissedV1",
}


def offenders() -> list[str]:
    found = []
    for path in sorted(SOURCES.glob("Gate1AppModel*.swift")):
        lines = path.read_text().splitlines()
        for number, line in enumerate(lines, 1):
            if not COMPUTED.match(line):
                continue
            body = line[line.index("{"):]
            depth = body.count("{") - body.count("}")
            index = number
            while depth > 0 and index < len(lines) and index - number < 12:
                body += "\n" + lines[index]
                depth += lines[index].count("{") - lines[index].count("}")
                index += 1
            name = re.search(r"var\s+(\w+)", line).group(1)
            if READ.search(re.sub(r"//[^\n]*", "", body)) and name not in DOTTED_KEY_GETTERS:
                found.append(f"{path.name}:{number}: {line.strip()[:100]}")
    return found


class ModelDefaultsGetterTests(unittest.TestCase):
    def test_no_model_getter_reads_user_defaults(self):
        self.assertEqual(offenders(), [], "keep the preference in memory (DefaultsCache), #5741")

    def test_every_allowed_getter_still_exists(self):
        text = "\n".join(p.read_text() for p in SOURCES.glob("Gate1AppModel*.swift"))
        for name in DOTTED_KEY_GETTERS:
            self.assertRegex(text, rf"var {name}\b", f"{name} is gone: take it off DOTTED_KEY_GETTERS")

    def test_the_scan_sees_a_getter_that_reads_defaults(self):
        line = '    var marginsAutoplayIncludesHeard: Bool { UserDefaults.standard.bool(forKey: Self.key) }'
        self.assertTrue(COMPUTED.match(line))
        self.assertTrue(READ.search(line))
        self.assertFalse(COMPUTED.match('    var x: Bool = UserDefaults.standard.bool(forKey: "k")'))


if __name__ == "__main__":
    unittest.main()
