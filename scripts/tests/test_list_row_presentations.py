"""No sheet, cover, file picker, confirmation or alert is presented from inside a List or Form row (#5615).

A presentation attached to a view inside a `List`/`Form` row goes away whenever the list re-hosts that row and comes back
as a new screen: the listener sees it flash or bounce and loses what was open on it. It reached the owner's phone three
times in that shape: #4091 twice (the Live row's cover on a Library row) and #5610 (Settings' "Where your Margins go"
sheet on its Form row, Build 39, `screenRebuilds` MarginDestinationSheet:180x30). The tracker (#4337) sees it only after
it happens, on a phone; this scan sees it in the source.

How it reads the code. From every `List {` and `Form {` it follows what the rows are built from: views named in the
block (`SomeRow(...)`, through their `body`), the screen's own `@ViewBuilder` members it names (`notesSection`), View
extension modifiers it calls (`.libraryItemRowFlows(...)`), and closures handed to a helper or a view that puts them in
a list (`settingsPage("Notes") { rows }`, `ReportFormSheet { top }`). A sheet's or a link's own content is a new
screen, not part of the row, so it is not followed. Any `trackedSheet`, `trackedFullScreenCover`, `.fileImporter`,
`.fileExporter`, `.confirmationDialog`, `.alert` or `.popover` reached that way fails.

A row asks the screen's `ListRowPresenter` instead (ListRowPresenter.swift), and the screen applies
`.listRowPresenterHost()` to the list. Two more checks hold that together: every list whose rows read the presenter
has the host on it (a row with no host does nothing), and a screen with the host has no `.fileImporter` of its own,
since SwiftUI runs only one of several chained importers.

The inventory of 2026-12-10 (`python3 scripts/tests/test_list_row_presentations.py --inventory` prints the live one):
all seven found were moved to the presenter. QuickFolderPickerButton's folder picker (Settings' Notes & Files page,
the Quick Folder screen, Your AI, the Quick Folder files screen); MarginOutputDestinationsSection's Reselect picker
(Settings); GrownNotesDestinationSections' Change Folder picker and Remove question (the destination screen);
SourceInboxRow's Unfollow question (the Quick Folder files screen, a show's screen); FollowingListCards' "Changes to
<list>" sheet and refusal alert (Following). Presentations on a list itself (`List { ... }.sheet`) or on a pushed
screen are outside every row and safe; the scan does not report them.

What it cannot see: a row built from a closure stored in a variable and called later, or a list made by UIKit. The
app-hosted rehost tests (`MarginDestinationSettingsSheetRehostTests`, `LiveSessionCoverRehostTests`) cover what the
real list does.
"""
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App"
HOST_FILE = "ListRowPresenter.swift"

TYPE_DECL = re.compile(r"\b(struct|class|enum|extension|actor)\s+([A-Za-z_][\w.]*)[^{;]*?\{")
MEMBER_DECL = re.compile(r"\b(?:(var)\s+([A-Za-z_]\w*)([^{}=;\n]*)|(func)\s+([A-Za-z_]\w*)([^{};]*?))\{")
FUNC_DECL = re.compile(r"\bfunc\s+([A-Za-z_]\w*)\s*(<[^>{]*>)?\s*\(")
CONTAINER = re.compile(r"(?<![\w.])(List|Form)\s*(?=[({])")
PRESENT = re.compile(
    r"(?<![\w])(trackedSheet|trackedFullScreenCover|fileImporter|fileExporter|confirmationDialog|alert|popover)\s*\(")
# Calls whose closures build a new screen, not part of the row.
NEW_SCREEN = re.compile(
    r"(?<![\w])(trackedSheet|trackedFullScreenCover|sheet|fullScreenCover|popover|navigationDestination|NavigationLink)"
    r"\s*(?=[({])"
    # A row's `presenter.present(id:) { Sheet() }` is shown by the list's host, outside the row (#6061).
    r"|(?<=\.)(present)\s*(?=[({])")
TYPE_REF = re.compile(r"(?<![\w.])([A-Z]\w*)\s*(?=[({])")
IDENT = re.compile(r"(?<![\w.])(?:self\.)?([a-z_]\w*)\b(?!\s*:)")
DOTTED = re.compile(r"\.([a-z]\w*)\s*\(")
READS_PRESENTER = re.compile(r"\\\.listRowPresenter\)")
HOST_CALL = re.compile(r"\.listRowPresenterHost\s*\(")


def blank(text: str) -> str:
    """Comments and string contents become spaces; offsets and line breaks stay."""
    out = list(text)
    i, n = 0, len(text)

    def fill(a, b):
        for k in range(a, min(b, n)):
            if out[k] != "\n":
                out[k] = " "

    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            fill(i, j)
            i = j
        elif text.startswith("/*", i):
            depth, j = 0, i
            while j < n:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                    if depth == 0:
                        break
                else:
                    j += 1
            fill(i, j)
            i = j
        elif text.startswith('"""', i):
            j = text.find('"""', i + 3)
            j = n if j < 0 else j + 3
            fill(i + 3, j - 3)
            i = j
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] not in '"\n':
                j += 2 if text[j] == "\\" else 1
            fill(i + 1, j)
            i = j + 1
        else:
            i += 1
    return "".join(out)


def match(code: str, i: int, o: str, c: str) -> int:
    depth = 0
    for j in range(i, len(code)):
        if code[j] == o:
            depth += 1
        elif code[j] == c:
            depth -= 1
            if depth == 0:
                return j
    return len(code) - 1


def skip_space(code: str, j: int) -> int:
    while j < len(code) and code[j] in " \t\n":
        j += 1
    return j


class Tree:
    def __init__(self, sources: dict):
        self.code = {p: blank(t) for p, t in sources.items()}
        self.types = {p: [] for p in self.code}  # path -> [(open, close, name)]
        self.views = set()
        self.members = {}  # (type, member) -> [(path, open, close)]
        for p, code in self.code.items():
            for m in TYPE_DECL.finditer(code):
                o = m.end() - 1
                name = m.group(2).split(".")[-1]
                self.types[p].append((o, match(code, o, "{", "}"), name))
                if m.group(1) in ("struct", "extension") and re.search(r":[^{]*\b(View|ViewModifier)\b", code[m.start():o]):
                    self.views.add(name)
        for p, code in self.code.items():
            for (o, e, name) in self.types[p]:
                for m in MEMBER_DECL.finditer(code, o + 1, e):
                    if self.enclosing(p, m.start()) != (o, e, name) or code[o:m.start()].count("{") - code[o:m.start()].count("}") != 1:
                        continue
                    mname, header = m.group(2) or m.group(5), m.group(3) or m.group(6) or ""
                    if re.search(r"View|body", mname + header):
                        b = m.end() - 1
                        self.members.setdefault((name, mname), []).append((p, b, match(code, b, "{", "}")))
        self.presenter_readers = {name for p, code in self.code.items() for (o, e, name) in self.types[p]
                                  if READS_PRESENTER.search(code, o, e) and Path(p).name != HOST_FILE}

    def enclosing(self, p, i):
        best = None
        for (o, e, name) in self.types[p]:
            if o < i < e and (best is None or o > best[0]):
                best = (o, e, name)
        return best

    def line(self, p, i):
        return self.code[p].count("\n", 0, i) + 1

    def new_screens(self, code, s, e):
        """Ranges inside [s, e) that build a new screen: a presentation's or a link's arguments and first closure."""
        out = []
        for m in NEW_SCREEN.finditer(code, s, e):
            j = m.end()
            if j < e and code[j] == "(":
                k = match(code, j, "(", ")")
                if m.group(1) != "NavigationLink" or "destination" in code[j:k]:
                    out.append((j, k))
                j = k + 1
            j = skip_space(code, j)
            if j < e and code[j] == "{":
                out.append((j, match(code, j, "{", "}")))
        return out

    def containers(self):
        """[(path, open, close, label)] of every `List {` and `Form {` block."""
        out = []
        for p, code in self.code.items():
            for m in CONTAINER.finditer(code):
                j = m.end()
                if code[j] == "(":
                    j = skip_space(code, match(code, j, "(", ")") + 1)
                if j < len(code) and code[j] == "{":
                    out.append((p, j, match(code, j, "{", "}"), f"{m.group(1)} at {Path(p).name}:{self.line(p, m.start())}"))
        return out

    def wrapped(self, root):
        """Closures that callers hand to a helper or a view which puts them inside this list."""
        p, s, e, why = root
        code = self.code[p]
        enc = self.enclosing(p, s)
        if not enc:
            return []
        out = []
        # A function: `func page(..., content: () -> C) -> some View { Form { content() } }`.
        best = None
        for m in FUNC_DECL.finditer(code, enc[0], s):
            po = m.end() - 1
            pc = match(code, po, "(", ")")
            b = code.find("{", pc)
            if 0 <= b < s and match(code, b, "{", "}") >= e:
                best = (m.group(1), code[po + 1:pc])
        if best:
            name, params = best
            closures = {pm.group(1) for pm in re.finditer(r"(\w+)\s*:\s*(?:@\w+\s+)*\([^)]*\)\s*->", params)}
            if any(re.search(rf"(?<![\w.]){c}\s*\(\s*\)", code[s:e]) for c in closures):
                out += self._callers(name, enc[2], why, same_type=True)
        # A view: `struct Sheet<Top: View> { let top: Top; var body { Form { top } } }`.
        head = code[max(0, code.rfind("struct", 0, enc[0])):enc[0]]
        generics = set(re.findall(r"(\w+)\s*:\s*View\b", head.split(">")[0])) if "<" in head else set()
        props = {m.group(1) for m in re.finditer(r"\b(?:let|var)\s+(\w+)\s*:\s*([^\n={]+)", code[enc[0]:enc[1]])
                 if "->" in m.group(2) or m.group(2).strip() in generics}
        if any(re.search(rf"(?<![\w.]){q}\b(?!\s*:)", code[s:e]) for q in props):
            out += self._callers(enc[2], enc[2], why, same_type=False)
        return out

    def _callers(self, name, type_name, why, same_type):
        out = []
        for p, code in self.code.items():
            ranges = [(o, e) for (o, e, n) in self.types[p] if n == type_name] if same_type else [(0, len(code))]
            for (o, e) in ranges:
                for cm in re.finditer(rf"(?<![\w.]){name}\s*\(", code[:e]):
                    if cm.start() < o:
                        continue
                    po = cm.end() - 1
                    pc = match(code, po, "(", ")")
                    tag = f"{why} via {name}(...) at {Path(p).name}:{self.line(p, cm.start())}"
                    if not same_type:
                        for bm in re.finditer(r"\{", code[po:pc]):
                            b = po + bm.start()
                            if code[po:b].count("{") == code[po:b].count("}"):
                                out.append((p, b, match(code, b, "{", "}"), tag))
                    j = skip_space(code, pc + 1)
                    if j < len(code) and code[j] == "{":
                        out.append((p, j, match(code, j, "{", "}"), tag))
        return out

    def scan(self):
        """({(path, line, call): why} presentations in rows, [(label, why)] lists whose rows ask an absent host)."""
        found, unhosted = {}, []
        for root in self.containers():
            p0, s0, e0, label = root
            reached, readers = self._reach([root] + self.wrapped(root), found)
            if readers and not self.hosted(p0, e0):
                unhosted.append((label, ", ".join(sorted(readers))))
        return found, unhosted

    def hosted(self, p, close):
        """The host is applied to this list: in the modifiers after its closing brace, before the member ends."""
        code = self.code[p]
        end = len(code)
        for spans in self.members.values():
            for (mp, ms, me) in spans:
                if mp == p and ms < close < me:
                    end = min(end, me)
        tail = code[close + 1:end]
        stop = re.search(r"\n\s*(?:let|var|return|if|for|switch|case|default)\b", tail)
        return bool(HOST_CALL.search(tail[:stop.start()] if stop else tail))

    def _reach(self, work, found):
        seen, readers = set(), set()
        work = list(work)
        while work:
            p, s, e, why = work.pop()
            if (p, s) in seen:
                continue
            seen.add((p, s))
            code = self.code[p]
            skip = self.new_screens(code, s, e)

            def live(i):
                return not any(a <= i <= b for a, b in skip)

            for m in PRESENT.finditer(code, s, e):
                if live(m.start()):
                    found.setdefault((p, self.line(p, m.start()), m.group(1)), why)
            for m in TYPE_REF.finditer(code, s, e):
                if live(m.start()) and m.group(1) in self.views:
                    if m.group(1) in self.presenter_readers:
                        readers.add(m.group(1))
                    for (mp, ms, me) in self.members.get((m.group(1), "body"), []):
                        work.append((mp, ms, me, f"{why} > {m.group(1)}"))
            for m in DOTTED.finditer(code, s, e):
                if live(m.start()):
                    for (mp, ms, me) in self.members.get(("View", m.group(1)), []):
                        work.append((mp, ms, me, f"{why} > .{m.group(1)}"))
            enc = self.enclosing(p, s)
            if enc:
                if enc[2] in self.presenter_readers:
                    readers.add(enc[2])
                for m in IDENT.finditer(code, s, e):
                    if live(m.start()):
                        for (mp, ms, me) in self.members.get((enc[2], m.group(1)), []):
                            work.append((mp, ms, me, f"{why} > {m.group(1)}"))
        return seen, readers

    def hosts_with_own_importer(self):
        """Types that apply the host and also attach a `.fileImporter` of their own."""
        hosting = {n for p, code in self.code.items() for (o, e, n) in self.types[p] if HOST_CALL.search(code, o, e)}
        out = []
        for p, code in self.code.items():
            if Path(p).name == HOST_FILE:
                continue
            for (o, e, n) in self.types[p]:
                if n in hosting and self.enclosing(p, o + 1) == (o, e, n):
                    for m in re.finditer(r"\.fileImporter\s*\(", code[o:e]):
                        inner = self.enclosing(p, o + m.start() + 1)
                        if inner and inner[2] == n:
                            out.append(f"{Path(p).name}:{self.line(p, o + m.start())} ({n})")
        return out


def app_sources(root: Path = ROOT) -> dict:
    app = root / "App"
    found = {}
    for path in sorted(app.rglob("*.swift")):
        if any(part.endswith("Tests") for part in path.relative_to(app).parts):
            continue
        found[path.relative_to(root).as_posix()] = path.read_text(encoding="utf-8", errors="replace")
    return found


def report(found: dict) -> str:
    return "\n".join(f"  {Path(p).name}:{line} {call}  <- {why}" for (p, line, call), why in sorted(found.items()))


# The shape Build 39 shipped (#5610), cut down: Settings' Form holds the row, and the row attaches the sheet.
PRE_5610 = {
    "App/X/SettingsScreen.swift": """
struct SettingsScreen: View {
    var body: some View {
        NavigationStack {
            Form {
                notesSection
            }
            .navigationTitle("Settings")
        }
    }
    @ViewBuilder
    private var notesSection: some View {
        MarginOutputSettingsSection(info: $info) // a comment with a .fileImporter( in it
    }
}
""",
    "App/X/PKMSettingsViews.swift": """
struct MarginOutputSettingsSection: View {
    var body: some View {
        Section("Where your Margins go") {
            MarginDestinationSettingsRow(model: model)
        }
    }
}
""",
    "App/X/MarginDestinationSheet.swift": """
struct MarginDestinationSettingsRow: View {
    @State private var isPresented = false
    var body: some View {
        Button("Where your Margins go") { isPresented = true }
        .trackedSheet(isPresented: $isPresented, onDismiss: {}) {
            MarginDestinationSheet(model: model)
        }
    }
}
struct MarginDestinationSheet: View {
    var body: some View {
        Form {
            Button("Notes") {}
        }
        .alert("Can't save", isPresented: $failed) {}
    }
}
""",
}


class ListRowPresentationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tree = Tree(app_sources())
        cls.found, cls.unhosted = cls.tree.scan()

    def test_no_row_presents_a_sheet_picker_or_question(self):
        self.assertEqual(self.found, {}, "Presented from inside a List/Form row; ask the screen's ListRowPresenter "
                         "instead (ListRowPresenter.swift, #5615):\n" + report(self.found))

    def test_every_list_whose_rows_ask_the_presenter_hosts_it(self):
        self.assertEqual(self.unhosted, [], "These lists' rows ask `listRowPresenter` but the list has no "
                         ".listRowPresenterHost(), so the ask does nothing: " + repr(self.unhosted))

    def test_a_hosting_screen_has_no_file_importer_of_its_own(self):
        self.assertEqual(self.tree.hosts_with_own_importer(), [], "SwiftUI runs only one of chained importers; pick "
                         "files through the screen's presenter (`listRowPresenterHost(presenter)`)")

    def test_it_fails_on_the_settings_row_build_39_shipped(self):
        found, _ = Tree(PRE_5610).scan()
        self.assertEqual(sorted((Path(p).name, call) for (p, _, call) in found),
                         [("MarginDestinationSheet.swift", "trackedSheet")],
                         "the pre-#5610 row's sheet is found, the sheet's own Form and alert are a new screen: " + report(found))

    def test_a_presentation_on_the_list_itself_or_in_a_link_destination_is_outside_the_rows(self):
        sources = {"App/X/A.swift": """
struct A: View {
    var body: some View {
        List {
            NavigationLink("Open") { B() }
            NavigationLink(destination: B()) { Text("B") }
            Button("Go") {}
                .trackedSheet(isPresented: $x) { B() }
        }
        .confirmationDialog("Sure?", isPresented: $y) {}
    }
}
struct B: View {
    var body: some View {
        Text("b").alert("b", isPresented: $z) {}
    }
}
"""}
        found, _ = Tree(sources).scan()
        self.assertEqual([call for (_, _, call) in found], ["trackedSheet"], report(found))

    def test_a_row_reached_through_a_helper_closure_and_a_view_modifier_is_seen(self):
        sources = {"App/X/S.swift": """
struct S: View {
    var body: some View {
        page("Notes") { notes }
    }
    private func page<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        Form { content() }
    }
    @ViewBuilder private var notes: some View {
        Text("n").rowFlows()
    }
}
extension View {
    func rowFlows() -> some View { modifier(RowFlows()) }
}
private struct RowFlows: ViewModifier {
    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $p, allowedContentTypes: [.folder]) { _ in }
    }
}
"""}
        found, _ = Tree(sources).scan()
        self.assertEqual([call for (_, _, call) in found], ["fileImporter"], report(found))

    def test_a_sheet_a_row_asks_the_presenter_for_is_a_new_screen(self):
        sources = {"App/X/A.swift": """
struct A: View {
    var body: some View {
        Form {
            Row()
        }
        .listRowPresenterHost()
    }
}
struct Row: View {
    @Environment(\\.listRowPresenter) private var presenter
    var body: some View {
        Button("New") { presenter?.present(id: "new") { NewSheet() } }
    }
}
struct NewSheet: View {
    @StateObject private var presenter = ListRowPresenter()
    var body: some View {
        Form { Text("n") }
            .alert("Can't", isPresented: $x) {}
            .listRowPresenterHost(presenter)
    }
}
"""}
        found, unhosted = Tree(sources).scan()
        self.assertEqual(found, {}, report(found))
        self.assertEqual(unhosted, [])

    def test_a_row_that_asks_with_no_host_on_its_list_is_reported(self):
        row = """
struct Row: View {
    @Environment(\\.listRowPresenter) private var presenter
    var body: some View { Button("x") { presenter?.alert("x") } }
}
"""
        bare = {"App/X/R.swift": row, "App/X/L.swift": "struct L: View {\n var body: some View {\n  List {\n   Row()\n  }\n  .listStyle(.plain)\n }\n}\n"}
        hosted = {"App/X/R.swift": row, "App/X/L.swift": "struct L: View {\n var body: some View {\n  List {\n   Row()\n  }\n  .listStyle(.plain)\n  .listRowPresenterHost()\n }\n}\n"}
        self.assertEqual([r for _, r in Tree(bare).scan()[1]], ["Row"])
        self.assertEqual(Tree(hosted).scan()[1], [])


if __name__ == "__main__":
    if "--inventory" in sys.argv:
        tree = Tree(app_sources())
        found, unhosted = tree.scan()
        print(report(found) or "  no presentation inside a List/Form row")
        for label, readers in unhosted:
            print(f"  unhosted: {label} ({readers})")
        sys.exit(0)
    unittest.main()
