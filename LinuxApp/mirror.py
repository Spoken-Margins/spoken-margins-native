"""Copies Swift sources, changing only what Linux's compiler can't read. Line numbers and #filePath stay the original's."""
import json, os, pathlib, re

# One line of one file to break on purpose: {"file": name, "line": number, "new": text}. The original is never touched.
BREAK = json.loads(os.environ.get("SM_BREAK", "null"))

def balanced(text, start):
    """The index after the bracket that closes the one at `start`, reading past string literals and comments."""
    pair = {"(": ")", "{": "}", "[": "]"}; close = pair[text[start]]; opener = text[start]; depth = 0; i = start
    while i < len(text):
        c = text[i]
        if text.startswith('"""', i): i = text.index('"""', i + 3) + 3; continue
        if c == '"':
            i += 1
            while text[i] != '"':
                if text.startswith("\\(", i): i = balanced(text, i + 1); continue
                i += 2 if text[i] == "\\" else 1
        elif text.startswith("//", i): i = text.find("\n", i); continue
        elif c == opener: depth += 1
        elif c == close:
            depth -= 1
            if depth == 0: return i + 1
        i += 1
    raise ValueError("unbalanced")

def squash(s): return "\n" * s.count("\n")

def rewrite_entry(text):
    def sub(m):
        access, name, kind, value = m.group(1) or "", m.group(2), (m.group(3) or "").strip(), (m.group(4) or "nil").strip()
        if not kind: kind = "Bool" if value in ("true", "false") else value.split(".")[0].split("(")[0]
        return (f"private struct _Key_{name}: EnvironmentKey {{ nonisolated(unsafe) static let defaultValue: {kind} = {value} }}; "
                f"{access}var {name}: {kind} {{ get {{ self[_Key_{name}.self] }} set {{ self[_Key_{name}.self] = newValue }} }}")
    return re.sub(r"@Entry ((?:public |internal |fileprivate |private )?)var (\w+)(?::[ ]*([^=\n]+))?(?:[ ]*=[ ]*([^\n]+))?", sub, text)

def strip_macro(text, name, replacement=""):
    out, i = [], 0
    for m in iter(lambda: re.compile(rf"{re.escape(name)}\b").search(text, i), None):
        end = m.end()
        if end < len(text) and text[end] == "(": end = balanced(text, end)
        out += [text[i:m.start()], replacement, squash(text[m.start():end])]; i = end
    return "".join(out) + text[i:]

# Single expressions Linux's Foundation types differently. Each keeps its meaning.
PATCHES = [
    # Tests. Xcode 27's compiler or Apple's libraries accept the first form; the second means the same.
    ("        var fetched: [URL] = []", "        nonisolated(unsafe) var fetched: [URL] = []"), ("        var narrationCalls: [URL] = []", "        nonisolated(unsafe) var narrationCalls: [URL] = []"),
    ("        var pageCalls: [URL] = []", "        nonisolated(unsafe) var pageCalls: [URL] = []"),
    ("!(saved as AnyObject).isEqual(current)", "!NSDictionary(dictionary: [0: saved]).isEqual(to: [0: current])"),
    ("askSystem: { [unowned self] in await MainActor.run { promptsRaised += 1 } }", "askSystem: { nonisolated(unsafe) weak var me = self; return { await MainActor.run { me?.promptsRaised += 1 } } }()"),
    ("Thread.sleep(forTimeInterval: 0.3)\n        return SupertonicNarrationResult", "usleep(300_000)\n        return SupertonicNarrationResult"),
    ("fflush(stdout)", "fflush(nil)"), (".contains(.toggleButton)", ".contains(.button)"),
    ("visibleMediaChapters.map { chapter in\n                PlaybackTimelineEntry.mediaChapter(", "visibleMediaChapters.map { chapter -> PlaybackTimelineEntry in _ = 0\n                return PlaybackTimelineEntry.mediaChapter("),
    ("timelineListeningMapScenes.map { scene in\n                PlaybackTimelineEntry.listeningMapScene(", "timelineListeningMapScenes.map { scene -> PlaybackTimelineEntry in _ = 0\n                return PlaybackTimelineEntry.listeningMapScene("),
    ("model.selectedItem.listeningMapScenes.map { scene in\n                PlaybackTimelineEntry.listeningMapScene(", "model.selectedItem.listeningMapScenes.map { scene -> PlaybackTimelineEntry in _ = 0\n                return PlaybackTimelineEntry.listeningMapScene("),
    # Spelled out, because this compiler is slower than Xcode 27's at working these types out.
    ("let sourceEntries = (model.selectedItem.chapters", "let sourceEntries: [PlaybackTimelineEntry] = (model.selectedItem.chapters"),
    ("let position = (margin.resolution", "let position: Int = (margin.resolution"),
    (') ?? .plainText', ') ?? UTType.plainText'), (') ?? .data,', ') ?? UTType.data,'), (') ?? .audio,', ') ?? UTType.audio,'),
    ("26 * Self.heights[index] * swing", "26 * Self.heights[index] * CGFloat(swing)"),
    ("MainActor.assumeIsolated { WatchMarginReceiver.shared.processInbox() }", "MainActor.assumeIsolated { _ = WatchMarginReceiver.shared.processInbox() }"),
    ("NSAttributedString()", 'NSAttributedString(string: "")'),
    ("labels: labels), .commonModes)", "labels: labels), kCFRunLoopCommonModes)"),
    ('urls(forResourcesWithExtension: "txt", subdirectory: "licenses") ?? []', 'urls(forResourcesWithExtension: "txt", subdirectory: "licenses")?.map { $0 as URL } ?? []'),
    ("CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID()", "raw is Bool"),  # what the Linux branch of that file does
    ("final class DefaultsCache: NSObject", "final class DefaultsCache: KeyValueObserver"),
    # Linux announces no UserDefaults write, so a value kept from the first read would stay stale. Read each time.
    ("if loaded { defer { lock.unlock() }; return cached }", "if loaded && key.isEmpty { defer { lock.unlock() }; return cached }"),
    ("if !loaded { cached = read; loaded = true }", "cached = read; loaded = true"),
    (".enumerateSubstrings(in: trimmed.startIndex..., options: .bySentences)", ".standInEnumerateSentences(in: trimmed.startIndex...)"),
    ("if let task = vbrProbe.prefetch(url) {\n                Task.detached { [weak self] in", "if let task = vbrProbe.prefetch(url) { nonisolated(unsafe) weak var me = self\n                Task.detached { let `self` = me"),
    ("DispatchQueue.main.async(execute: install)", "nonisolated(unsafe) let call = install; DispatchQueue.main.async { call() }"),
    ("URLSessionConfiguration.background(withIdentifier:", "URLSessionConfiguration.standInBackground(withIdentifier:"),
    ("DispatchQueue.main.async(execute: completion)", "nonisolated(unsafe) let call = completion; DispatchQueue.main.async { call() }"),
]

def rewrite(text, app):
    text = re.sub(r"@objc(?:\([^)]*\))?(?=\s)", "", text)
    i = 0
    while (i := text.find("#selector(", i)) >= 0:
        end = balanced(text, i + 9); inner = text[i + 10:end - 1].replace('"', "'").replace("\n", " ")
        text = text[:i] + f'Selector("{inner}")' + text[end:]; i += 1
    text = re.sub(r"\bos\(iOS\)", "os(Linux)", text)
    # Read the Apple branch: the stand-ins put these names where Apple has them.
    text = re.sub(r"canImport\((FoundationNetworking|FoundationXML)\)", "canImport(NotOnApple)", text)
    text = text.replace("canImport(ObjectiveC)", "canImport(AppleFoundation)")
    for old, new in PATCHES: text = text.replace(old, new)
    if "@Entry" in text: text = rewrite_entry(text)
    if "@Generable" in text:
        text = re.sub(r"(@Generable(?:\([^\n]*\))?\s*\n(?:\w+ )?struct \w+)", r"\1: Generable", text)
        text = strip_macro(strip_macro(text, "@Generable"), "@Guide")
    n = 0
    while (m := re.search(r"^#Preview\b", text, re.M)):
        brace = m.end()
        if text[brace:brace + 1] == "(": brace = balanced(text, brace)
        brace = text.index("{", brace); end = balanced(text, brace)
        text = text[:m.start()] + squash(text[m.start():end]) + text[end:]; n += 1
    if app:
        text = re.sub(r"(class \w+ ?: ?)XCTestCase\b", r"\1AppTestCase", text)
        if "AppTestCase" in text: text = on_main(text)
        text = re.sub(r"^import XCTest$", "import XCTest; import AppleXCTest", text, flags=re.M)
        text = re.sub(r"^@main\b", "", text, flags=re.M)
        # On iOS SwiftUI brings UIKit's names with it.
        text = re.sub(r"^import SwiftUI$", "import SwiftUI; import UIKit", text, flags=re.M)
    # Foundation names Linux keeps elsewhere, or doesn't have.
    return re.sub(r"^((?:@\w+ )*import [\w. ]+)$", r"\1; import AppleFoundation", text, count=1, flags=re.M)

def on_main(text):
    """Apple lets a main-actor test class set itself up on the main actor. Linux's XCTest also runs these there, but doesn't say so."""
    i = 0
    for_this = re.compile(r"override (?:class |static )?func (?:setUp|tearDown|setUpWithError|tearDownWithError)\(\)( throws)? (?=\{)")
    while (m := for_this.search(text, i)):
        end = balanced(text, m.end()); call = ("try " if m[1] else "") + "MainActor.assumeIsolated { "
        text = text[:m.end() + 1] + " " + call + text[m.end() + 1:end - 1] + "} }" + text[end:]; i = m.end()
    return text

def broken(source):
    text = source.read_text()
    if not BREAK or source.name != BREAK["file"]: return text
    lines = text.split("\n"); lines[BREAK["line"] - 1] = BREAK["new"]; return "\n".join(lines)

def mirror(sources, out, app=False):
    """`sources` is [(file, name under out)]. Returns the copies."""
    out = pathlib.Path(out); out.mkdir(parents=True, exist_ok=True); copies = []
    for source, name in sources:
        text = f'#sourceLocation(file: "{source}", line: 1)\n' + rewrite(broken(source), app)
        copy = out / name
        if not copy.exists() or copy.read_text() != text: copy.write_text(text)
        copies.append(copy)
    for stale in set(out.glob("*.swift")) - set(copies): stale.unlink()
    return copies
