#!/usr/bin/env python3
"""Builds the iPhone app and its unit tests on Linux against stand-ins for Apple's frameworks. See README.md."""
import argparse, concurrent.futures as cf, hashlib, os, pathlib, re, shutil, subprocess, sys, time
HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
OUT = HERE / ".build"
sys.path.insert(0, str(HERE))
import mirror
STAND = HERE / "StandIns"
DEPS = OUT / "deps"
MODS = OUT / "modules"
DARWIN = OUT / "darwin"     # the Darwin stand-in, seen only by the app
OBJS = OUT / "objects"
LOGS = OUT / "logs"
# A stand-in compiles after the ones it imports.
STANDINS = ["AppleOnly", "Combine", "CryptoKit", "os", "CoreGraphics", "Security", "QuartzCore", "UniformTypeIdentifiers", "AppleFoundation",
            "SwiftUI", "UIKit", "CoreMedia", "AudioToolbox", "MediaToolbox", "AVFoundation", "MediaPlayer", "Speech", "ShazamKit",
            "NaturalLanguage", "CoreML", "ImageIO", "Accelerate", "OnnxRuntimeBindings", "PDFKit", "WebKit", "Vision",
            "UserNotifications", "BackgroundTasks", "WatchConnectivity", "EventKit", "CallKit", "Network", "QuickLook", "MetricKit",
            "FoundationModels", "DeviceCheck", "LinkPresentation", "CoreMotion", "WidgetKit", "ActivityKit", "AppIntents",
            "PhononTTS", "KokoroPipeline", "AppleXCTest"]

def dep_flags():
    flags = ["-I", str(DEPS / "debug/Modules"), "-I", str(MODS)]
    for m in DEPS.glob("debug/*.build/module.modulemap"):
        flags += ["-Xcc", f"-fmodule-map-file={m}"]
    for m in DEPS.glob("checkouts/*/Sources/*/include/module.modulemap"):
        flags += ["-Xcc", f"-fmodule-map-file={m}"]
    flags += ["-I", str(DEPS / "checkouts/ZIPFoundation/Sources/CZLib")]
    flags += ["-Xcc", f"-fmodule-map-file={ROOT}/Packages/SessionKit/Linux/SQLite3/module.modulemap"]
    return flags

def swiftc(name, sources, extra=(), modules=MODS, wmo=True, typecheck=False):
    """Compiles one module when a source or flag changed. Returns (name, ok, seconds)."""
    for d in (modules, OBJS, LOGS): d.mkdir(parents=True, exist_ok=True)
    started = time.time()
    # -parse-as-library is wrong for no file here: the app's entry point is @main.
    cmd = ["swiftc",  "-module-name", name, "-parse-as-library", "-Onone", "-suppress-warnings", *dep_flags(), *extra]
    if typecheck: cmd += ["-typecheck", "-enable-batch-mode", "-j4"]
    else:
        cmd += ["-emit-module", "-emit-module-path", str(modules / f"{name}.swiftmodule")]
        if wmo: cmd += ["-wmo", "-emit-object", "-o", str(OBJS / f"{name}.o")]
        else: cmd += batch(name, sources)
    cmd += [str(s) for s in sources]
    log = LOGS / f"{name}.log"
    with open(log, "w") as f: code = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT, cwd=OUT).returncode
    return name, code == 0, time.time() - started

def batch(name, sources):
    """One object per file, compiled four at a time, and only the files a change reaches."""
    import json
    folder = OBJS / name; folder.mkdir(parents=True, exist_ok=True)
    table = {"": {"swift-dependencies": str(folder / "module.swiftdeps")}}
    for s in map(pathlib.Path, sources):
        table[str(s)] = {"object": str(folder / f"{s.stem}.o"), "swift-dependencies": str(folder / f"{s.stem}.swiftdeps")}
    (folder / "map.json").write_text(json.dumps(table))
    return ["-c", "-incremental", "-enable-batch-mode", "-j4", "-output-file-map", str(folder / "map.json")]

def report(result):
    name, ok, seconds = result
    text = (LOGS / f"{name}.log").read_text(errors="replace")
    errors = text.count("error:")
    print(f"{'ok  ' if ok else 'FAIL'} {name} {seconds:.0f}s" + ("" if ok else f" ({errors} errors, {LOGS / (name + '.log')})"), flush=True)
    return ok

def build_deps():
    # Built again when the pins change, and after a build that didn't finish.
    pins = hashlib.sha256(b"".join((HERE / "Deps" / n).read_bytes() for n in ("Package.swift", "Package.resolved"))).hexdigest()
    stamp = DEPS / "built-from"
    if not stamp.exists() or stamp.read_text() != pins:
        subprocess.run(["swift", "build", "--package-path", str(HERE / "Deps"), "--scratch-path", str(DEPS)], check=True)
        stamp.write_text(pins)

def build_standins(only=None):
    ok = report(swiftc("Darwin", (STAND / "Darwin").glob("*.swift"), modules=DARWIN)) if not only else True
    wanted = only or STANDINS
    imports = {m: {w for f in (STAND / m).glob("*.swift") for w in re.findall(r"^(?:@_exported )?import (\w+)", f.read_text(), re.M)} & set(wanted) - {m} for m in wanted}
    done, bad, running = set(), set(), {}
    with cf.ThreadPoolExecutor(4) as pool:
        while len(done) + len(bad) < len(wanted):
            for m in wanted:
                if m not in done | bad and m not in running.values() and imports[m] <= done:
                    running[pool.submit(swiftc, m, sorted((STAND / m).glob("*.swift")), ("-swift-version", "5"))] = m
            if not running: break
            finished, _ = cf.wait(running, return_when=cf.FIRST_COMPLETED)
            for f in finished:
                m = running.pop(f); (done if report(f.result()) else bad).add(m)
    skipped = set(wanted) - done - bad
    if skipped: print("not tried, something they import failed:", *sorted(skipped))
    return ok and not bad

KIT = ROOT / "Packages/SessionKit"
KITS = {  # module: (folder, modules it needs)
    "SessionKit": ("Sources/SessionKit", []), "SessionKitSpeechFrontEnd": ("Sources/SessionKitSpeechFrontEnd", []),
    "SessionKitPersistence": ("Sources/SessionKitPersistence", ["SessionKit"]), "SessionKitAudio": ("Sources/SessionKitAudio", ["SessionKit"]),
    "SessionKitSharing": ("Sources/SessionKitSharing", ["SessionKit"]), "SessionKitAI": ("Sources/SessionKitAI", ["SessionKit"]),
    "SessionKitEPUB": ("Sources/SessionKitEPUB", ["SessionKit"]), "SessionKitFeeds": ("Sources/SessionKitFeeds", ["SessionKit"]),
    "SessionKitPDF": ("Sources/SessionKitPDF", ["SessionKit"]),
    "SessionKitSupertonic": ("Sources/SessionKitSupertonic", ["SessionKit", "SessionKitAudio", "SessionKitSpeechFrontEnd"]),
    "ShippedSessionKit": ("Tests/ShippedReader/SessionKit", []), "ShippedSessionKitSharing": ("Tests/ShippedReader/SessionKitSharing", ["ShippedSessionKit"]),
    "ShippedPacketReader": ("Tests/ShippedReader/Reader", ["ShippedSessionKit", "ShippedSessionKitSharing"]),
}
APP = ROOT / "App"
CONDITIONS = ["DEBUG", "SM_LOCKED_MARGIN_SPIKE", "SM_SHARE_LINK_CREATION", "SM_LINK_REPLIES", "SM_CLUB_CREATION", "SM_QUOTE_LINKS"]

def named(files):
    """Gives each file a name of its own, since one folder holds them all."""
    seen, out = set(), []
    for f in files:
        name = f.name
        while name in seen: name = "_" + name
        seen.add(name); out.append((f, name))
    return out

def swift_files(folder, skip=()):
    return sorted(f for f in folder.rglob("*.swift") if f.name not in skip)

def build_kits(only=None):
    wanted = {m: KITS[m] for m in (only or KITS)}
    done, bad, running = set() if not only else set(KITS) - set(only), set(), {}
    with cf.ThreadPoolExecutor(4) as pool:
        while True:
            for m, (folder, needs) in wanted.items():
                if m not in done | bad and m not in running.values() and set(needs) <= done:
                    copies = mirror.mirror(named(swift_files(KIT / folder)), OUT / "mirror" / m)
                    running[pool.submit(swiftc, m, copies, ("-swift-version", "5" if m == "SessionKitSupertonic" else LANG, "-DDEBUG", "-enable-testing"), MODS, m != "SessionKit")] = m
            if not running: break
            finished, _ = cf.wait(running, return_when=cf.FIRST_COMPLETED)
            for f in finished:
                m = running.pop(f); (done if report(f.result()) else bad).add(m)
    return not bad and len(done) >= len(wanted)

# The container's Swift 6.2 refuses hops in SessionKitSupertonic that Xcode 27's newer compiler allows, so that one module
# is read as Swift 5.
LANG = os.environ.get("SM_LANG", "6")

def app_sources():
    sources = swift_files(APP / "SpokenMarginsApp/Sources", [
        "WatchPackageRenderCoordinator.swift",
        "MarginNoteIntent.swift",  # built by Apple's schema macros, which have no stand-in; nothing else uses it
    ])
    sources += swift_files(APP / "Gate2Shared/Sources") + swift_files(APP / "SharedSources") + swift_files(APP / "GoogleDocSteps")
    sources += [KIT / f"Sources/SessionKit/{n}.swift" for n in ("LiveSessionMarkInbox", "CompactCommandInbox", "HandoffPayloadID")]
    sources += [APP / f"SpokenMarginsGate2Widget/Sources/{n}.swift" for n in ("Gate2LiveActivityWidget", "LiveSessionActivityWidget")]
    return [s for s in sources if s.exists()] + sorted((HERE / "AppExtras").glob("*.swift"))

def app_flags():
    return ["-swift-version", LANG, "-I", str(DARWIN), "-enable-testing", "-Xllvm", "-sil-disable-pass=send-non-sendable", "-Xfrontend", "-solver-expression-time-threshold=60", "-Xfrontend", "-solver-memory-threshold", "-Xfrontend", "4000000000", *[f"-D{c}" for c in CONDITIONS]]

def build_app(typecheck):
    copies = mirror.mirror(named(app_sources()), OUT / "mirror/SpokenMarginsApp", app=True)
    return report(swiftc("SpokenMarginsApp", copies, app_flags(), wmo=False, typecheck=typecheck))

# Each draws a screen, or reads a PDF, and looks at the result. Nothing here could run them, so they aren't compiled.
TESTS_LEFT_OUT = [f"{n}Tests.swift" for n in """AccessibilityFixProof ClubScreenLargeText FriendCardLeavingLayout FriendHelpButton LiveSessionMarginDetailApp
MarginDestinationSettingsSheetRehost NativeTextReaderView NowBackToPlayingLayout NowLongJump NowPodcastTranscriptReopen PDFClipRenderer PDFStructuredTextExtractor
PlayQueueLayout PlaybackBarAccessibility PlaybackBarRenderer PlaybackLeadingToolbar PlaybackPaneSwitchReach PresentationRebuild PresentationRebuildListRow
ScreenStackBudget ShareSheetHeaderBarLayout ShareSheetReturnLayout TrashPausedItemOnScreen""".split()]

def test_sources():
    return swift_files(APP / "SpokenMarginsAppTests", ["Gate4WatchPackageRenderTests.swift", *TESTS_LEFT_OUT]) + swift_files(APP / "ShareRouting") + sorted((HERE / "TestExtras").glob("*.swift"))

def build_tests(typecheck):
    copies = mirror.mirror(named(test_sources()), OUT / "mirror/SpokenMarginsAppTests", app=True)
    return report(swiftc("SpokenMarginsAppTests", copies, app_flags(), wmo=False, typecheck=typecheck))

if __name__ == "__main__":
    p = argparse.ArgumentParser(); p.add_argument("stage"); p.add_argument("names", nargs="*"); a = p.parse_args()
    build_deps()
    stages = {"standins": lambda: build_standins(a.names), "kits": lambda: build_kits(a.names),
              "typecheck": lambda: build_app(True), "app": lambda: build_app(False), "typecheck-tests": lambda: build_tests(True), "tests": lambda: build_tests(False)}
    sys.exit(0 if stages[a.stage]() else 1)
