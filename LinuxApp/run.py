#!/usr/bin/env python3
"""Links the app's tests into one Linux program and runs them, one process a class, four at a time.

A test ends as: passed, failed, crashed, hung, skipped, or needs-apple. The last is any test that reached a stand-in which
can't answer as Apple's code would (AppleOnly.touch), whatever XCTest said about it. It is never counted as a pass."""
import argparse, collections, concurrent.futures as cf, json, os, pathlib, re, shutil, subprocess, sys, tempfile, time
import build, mirror
OUT, OBJS = build.OUT, build.OBJS
STAGE = OUT / "run"; EXE = STAGE / "App.app/SpokenMarginsApp"; RES = EXE.parent  # one flat folder, as on a phone

# Root can write to a read-only folder, which some tests check.
AS_A_USER = "setpriv --bounding-set=-dac_override,-dac_read_search,-fowner --inh-caps=-all" if os.geteuid() == 0 else ""

def discover():
    """{class: [(test, is async)]}, from the sources, since Linux has no Objective-C runtime to ask."""
    found = {}
    for source in build.test_sources():
        for m in re.finditer(r"^(?:\w+ )*(?:class (\w+) ?: ?XCTestCase|extension (\w+Tests)\b)[^\n]*\{\n(.*?)^\}", source.read_text(), re.M | re.S):
            for n, a in re.findall(r"^    (?:@\w+ )*func (test\w*)\(\)( async)?", m[3], re.M): found.setdefault(m[1] or m[2], []).append((n, bool(a)))
    return found

def write_main(tests, modules):
    lines = ["import XCTest", "import AppleOnly", "import Foundation", *[f"@testable import {m}" for m in modules], '''
func say(_ s: String) { let d = Array((s + "\\n").utf8); _ = d.withUnsafeBytes { write(3, $0.baseAddress, $0.count) } }
final class Watcher: NSObject, XCTestObservation {
    var failed: String?, skipped = false
    func testCaseWillStart(_ t: XCTestCase) { _ = AppleOnly.drain(); failed = nil; skipped = false; say("start\\t\\(t.name)") }
    func testCase(_ t: XCTestCase, didFailWithDescription d: String, inFile f: String?, atLine l: Int) { if failed == nil { failed = "\\((f ?? "").split(separator: "/").last ?? ""):\\(l) \\(d)".replacingOccurrences(of: "\\n", with: " ") } }
    func testCaseDidFinish(_ t: XCTestCase) { let needs = AppleOnly.drain().sorted().joined(separator: ", "); say("end\\t\\(t.name)\\t\\(failed ?? "")\\t\\(needs)\\t\\(t.testRun?.hasBeenSkipped == true ? 1 : 0)\\t\\(t.testRun?.testDuration ?? 0)") }
}
let wanted = Set((try! String(contentsOfFile: ProcessInfo.processInfo.environment["TESTS_TO_RUN"]!, encoding: .utf8)).split(separator: "\\n").map(String.init))
func main<T: XCTestCase>(_ n: String, _ f: @escaping @MainActor (T) throws -> Void) -> (String, (T) -> () throws -> Void) { (n, { c in { nonisolated(unsafe) let c = c; try MainActor.assumeIsolated { try f(c) } } }) }
func later<T: XCTestCase>(_ n: String, _ f: @escaping @MainActor (T) async throws -> Void) -> (String, (T) -> () throws -> Void) { (n, asyncTest({ c in { nonisolated(unsafe) let c = c; try await f(c) } })) }
var all: [XCTestCaseEntry] = []
''']
    for c, ts in sorted(tests.items()):
        lines.append(f"func add_{c}() {{ let t: [(String, ({c}) -> () throws -> Void)] = [")
        lines += [f'    {"later" if a else "main"}("{n}") {{ {"try await" if a else "try"} $0.{n}() }},' for n, a in ts]
        lines.append(f'].filter {{ wanted.contains("{c}." + $0.0) }}; if !t.isEmpty {{ all.append(testCase(t)) }} }}\nadd_{c}()')
    lines.append('_ = OpenDescriptorGuard()\nAppleOnly.heard = { say("touch\\t" + $0) }\nlet watcher = Watcher(); XCTestObservationCenter.shared.addTestObserver(watcher)\nXCTMain(all, arguments: [CommandLine.arguments[0]])')
    path = STAGE / "main.swift"; STAGE.mkdir(parents=True, exist_ok=True)
    text = "\n".join(lines) + "\n"
    if not path.exists() or path.read_text() != text: path.write_text(text)
    return path

def resources():
    """What Xcode copies into the app and its test bundle, as links."""
    shutil.rmtree(RES, ignore_errors=True); RES.mkdir(parents=True)
    root = build.ROOT; app = root / "App/SpokenMarginsApp/Resources"
    for p in [*[app / n for n in ("Supertonic", "Kitten", "Kokoro", "Legal", "VoiceCatalog", "Welcome", "InkJourneys", "SamplePaper")], root / "Contracts/voice-models/licenses",
              *[root / "App/SharedResources" / n for n in ("browserTextCapture.js", "Defuddle-LICENSE.txt", "BundledJavaScript-NOTICES.txt")], root / "Site/onboarding/catalog/v1/catalog.json",
              *[root / f"Contracts/fixtures/{n}" for n in ("items", "maps", "capabilities")], *(root / "App/TestFixtures").iterdir()]:
        copy(p, RES / p.name)
    shutil.copy(root / "App/SpokenMarginsApp/Info.plist", RES / "Info.plist")

def copy(a, b):
    # Links aren't found by Bundle, so these are second names for the same files.
    if not a.exists(): return  # an older commit
    if a.is_dir(): shutil.copytree(a, b, copy_function=os.link)
    else: os.link(a, b)

def link():
    tests = discover(); main = write_main(tests, ["SpokenMarginsAppTests"]); resources()
    objects = [o for o in OBJS.glob("*.o")] + [o for m in ("SessionKit", "SpokenMarginsApp", "SpokenMarginsAppTests") for o in newest(m)]
    (STAGE / "objects.txt").write_text("\n".join(map(str, objects)))
    cmd = ["swiftc", "-module-name", "AppTestsMain", "-swift-version", "5", "-suppress-warnings", "-Onone", *build.dep_flags(), "-I", str(build.DARWIN), str(main), f"@{STAGE / 'objects.txt'}", str(build.DEPS / "debug/libLinuxAppDeps.a"),
           "-lsqlite3", "-lz", "-lstdc++", "-lFoundationNetworking", "-lFoundationXML", "-o", str(EXE)]
    log = build.LOGS / "link.log"
    with open(log, "w") as f: code = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT, cwd=STAGE).returncode
    print("link", "ok" if code == 0 else f"FAILED, {log}", f"{len(tests)} classes, {sum(map(len, tests.values()))} tests"); return code == 0

def newest(module):
    """The objects of files the module still has."""
    table = json.loads((OBJS / module / "map.json").read_text())
    return [v["object"] for k, v in table.items() if k]

def in_linux_tls(log):
    """Whether the thread that crashed was inside OpenSSL. A request a test left running can die there while Linux tears
    the program down, which says nothing about the app."""
    start = re.search(r"^Thread \d+ crashed:", log, re.M)
    return bool(start) and "in libcrypto.so" in log[start.end():].split("\nThread ")[0]

def run_class(name, tests, limit):
    results, left = {}, [f"{name}.{t}" for t, _ in tests]
    while left:
        home = pathlib.Path(tempfile.mkdtemp(prefix=f"app-{name}-")); (home / "tmp").mkdir(); (home / "want").write_text("\n".join(left))
        env = {"PATH": os.environ["PATH"], "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home / "tmp"), "TESTS_TO_RUN": str(home / "want"), "XCTestConfigurationFilePath": "linux",
               "TZ": os.environ.get("TZ", "UTC"), "LANG": "en_US.UTF-8", "SPOKEN_MARGINS_IPHONE_STACK_LIMIT": "off"}
        log = OUT / "testlogs" / f"{name}.log"; log.parent.mkdir(exist_ok=True); lines = home / "lines"
        with open(log, "w") as f, open(lines, "w") as l:
            p = subprocess.Popen(["bash", "-c", f'exec {AS_A_USER} "{EXE}" 3>"{lines}"'], stdout=f, stderr=subprocess.STDOUT, env=env, cwd=STAGE, start_new_session=True)
            ended = "crashed"; seen = -1; since = time.time()
            while p.poll() is None:
                time.sleep(0.05); size = lines.stat().st_size
                if size != seen: seen, since = size, time.time(); waits = 3 if lines.read_text().rsplit('\n', 2)[-2:][0].startswith('touch') else limit
                elif time.time() - since > waits: ended = "hung"; os.killpg(p.pid, 9); p.wait()
        current, touched = None, []
        for line in lines.read_text().splitlines():
            part = line.split("\t")
            if part[0] == "start": current, touched = part[1], []
            elif part[0] == "touch": touched.append(part[1])
            elif part[0] == "end":
                _, test, failed, needs, skipped, seconds = part; current = None
                if 'UIWindowScene' in failed: needs = (needs + ', ' if needs else '') + 'a window'
                results[test] = {"result": "needs-apple" if needs else "skipped" if skipped == "1" else "failed" if failed else "passed", "why": failed, "needs": needs, "seconds": float(seconds)}
        if current:
            tail = [x for x in log.read_text(errors="replace").splitlines() if "Fatal error" in x or "Assertion" in x or "rash" in x]
            results[current] = {"result": "needs-apple" if touched else ended, "why": ended + " " + (tail or [""])[0][:400], "needs": ", ".join(sorted(touched)), "seconds": 0}
        elif p.returncode < 0 and ended != "hung" and all(t in results for t in left) and not in_linux_tls(log.read_text(errors="replace")):
            # A trap after the last test: every result is in, and the program still died.
            results[f"{name}.(after the last test)"] = {"result": "crashed", "why": f"died with signal {-p.returncode}, see {log}", "needs": "", "seconds": 0}
        shutil.rmtree(home, ignore_errors=True)
        rest = [t for t in left if t not in results]
        if len(rest) == len(left):
            for t in rest: results[t] = {"result": "crashed", "why": "never started: " + log.read_text(errors="replace")[-300:], "needs": "", "seconds": 0}
            rest = []
        left = rest
    return results

def main():
    p = argparse.ArgumentParser(); p.add_argument("classes", nargs="*"); p.add_argument("--out", default=str(OUT / "results.json")); p.add_argument("--jobs", type=int, default=10); p.add_argument("--limit", type=float, default=12)
    p.add_argument("--link", action="store_true"); p.add_argument("--only", help="a file of Class.test names"); a = p.parse_args()
    if a.link and not link(): return 2
    if a.link and not a.classes and not a.only: return 0
    tests = discover()
    if a.only:
        keep = set(pathlib.Path(a.only).read_text().split()); tests = {c: [t for t in ts if f"{c}.{t[0]}" in keep] for c, ts in tests.items()}; tests = {c: ts for c, ts in tests.items() if ts}
    if a.classes: tests = {c: tests[c] for c in a.classes}
    started = time.time(); results = {}
    with cf.ThreadPoolExecutor(a.jobs) as pool:
        for r in pool.map(lambda c: run_class(c, tests[c], a.limit), sorted(tests, key=lambda c: -len(tests[c]))): results.update(r); pathlib.Path(a.out).write_text(json.dumps(results, indent=0, sort_keys=True))
    pathlib.Path(a.out).write_text(json.dumps(results, indent=0, sort_keys=True))
    count = collections.Counter(r["result"] for r in results.values())
    print(f"{len(results)} tests in {time.time() - started:.0f} s:", ", ".join(f"{n} {k}" for k, n in count.most_common()))
    return 0 if set(count) <= {"passed", "skipped", "needs-apple"} else 1

if __name__ == "__main__": sys.exit(main())
