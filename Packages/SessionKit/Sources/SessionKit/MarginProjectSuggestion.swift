import Foundation

/// The question the on-device model is asked about one Margin, and how its answer is read (#6061).
///
/// The model sees only what is on the phone: the item's title, the Margin's words, and for each project its name, its
/// "What goes here" and a few Margins already filed there. It answers a project's number, or 0 for none. Anything else
/// reads as none: a wrong guess costs the listener a tap, a made-up project would cost a note in the wrong folder.
public enum MarginProjectSuggestion {
    /// One project as the model sees it.
    public struct Candidate: Equatable, Sendable {
        public var id: String
        public var name: String
        public var note: String?
        /// Words of Margins already filed there, newest first.
        public var examples: [String]

        public init(id: String, name: String, note: String? = nil, examples: [String] = []) {
            self.id = id
            self.name = name
            self.note = note
            self.examples = examples
        }
    }

    /// The most projects one question carries; the on-device model's context is small.
    public static let maxProjects = 12
    public static let wordsLimit = 600
    public static let noteLimit = 200
    public static let exampleLimit = 140
    public static let examplesPerProject = 3
    /// The most Margins asked about in one pass, one at a time.
    public static let asksPerPass = 20
    /// The answer is a number: a few tokens are enough.
    public static let maximumResponseTokens = 6

    public static let instructions = """
    You sort a listener's notes into their projects. Each note is something they said or wrote while listening or in a \
    meeting. Read the note and the numbered projects. Answer with only the number of the one project the note belongs \
    to, or 0 if none of them clearly fits. Never explain.
    """

    /// The projects a question carries: the first `maxProjects`, in the listener's order.
    public static func shown(_ projects: [Candidate]) -> [Candidate] { Array(projects.prefix(maxProjects)) }

    public static func prompt(itemTitle: String?, words: String, projects: [Candidate]) -> String {
        var lines: [String] = []
        lines.append("Projects:")
        for (index, project) in shown(projects).enumerated() {
            var line = "\(index + 1). \(clip(project.name, 80))"
            if let note = project.note.map({ clip($0, noteLimit) }), !note.isEmpty { line += " - \(note)" }
            lines.append(line)
            for example in project.examples.prefix(examplesPerProject) {
                let text = clip(example, exampleLimit)
                if !text.isEmpty { lines.append("   Filed here before: \"\(text)\"") }
            }
        }
        lines.append("")
        if let title = itemTitle.map({ clip($0, 120) }), !title.isEmpty { lines.append("Heard in: \(title)") }
        lines.append("Note: \"\(clip(words, wordsLimit))\"")
        lines.append("")
        lines.append("Answer with one number from 0 to \(shown(projects).count).")
        return lines.joined(separator: "\n")
    }

    /// The project the answer names, or nil for 0, an out-of-range number or anything else. The reply counts as a number
    /// only when the number stands alone ("2", "2.", "Project 2", "Answer: 1"), so "Q3 planning project" or "None of them;
    /// maybe 2" is never read as a number. A reply that names a project instead counts only when exactly one project's
    /// name appears in it as whole words, so "None" never selects a project called "No" or "One".
    public static func parse(_ reply: String, projects: [Candidate]) -> String? {
        let shown = shown(projects)
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        // A reply that is exactly one project's name ("Q3 planning") is that project, not the number in its name.
        let exact = shown.filter { !fold($0.name).isEmpty && fold($0.name) == fold(trimmed) }
        if exact.count == 1 { return exact[0].id }
        if let match = trimmed.range(
            of: #"^(?:(?:answer|project|number)\s*[:#]?\s*)?#?(\d{1,3})\s*[.)]?$"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            let digits = trimmed[match].filter(\.isNumber)
            guard let number = Int(digits), number >= 1, number <= shown.count else { return nil }
            return shown[number - 1].id
        }
        let words = wordsOf(trimmed)
        guard let first = words.first, first != "none", first != "0" else { return nil }
        let named = shown.filter { project in
            let name = wordsOf(project.name)
            guard !name.isEmpty, name.count <= words.count else { return false }
            return (0...(words.count - name.count)).contains { Array(words[$0..<($0 + name.count)]) == name }
        }
        return named.count == 1 ? named[0].id : nil
    }

    /// Folded words: case and accents ignored, split on anything that isn't a letter or digit.
    static func wordsOf(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// What the model was asked against: names, notes and order. A change asks unanswered Margins again; examples don't
    /// count, or every filing would re-ask everything.
    public static func projectsKey(_ projects: [Candidate]) -> String {
        shown(projects).map { [$0.id, $0.name, $0.note ?? ""].joined(separator: "\u{1F}") }.joined(separator: "\u{1E}")
    }

    /// Words worth asking about: something the model can read.
    public static func usableWords(_ words: String?) -> String? {
        guard let words else { return nil }
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= 3 ? trimmed : nil
    }

    /// How one ask ended, as `runPass` reads it.
    public enum Ask: Equatable, Sendable {
        /// The model answered: the project's id, or nil for none of them.
        case answered(String?)
        /// The same words fail every time (a language the model doesn't support, a reply it can't decode, a refusal):
        /// kept as none, so this Margin isn't asked again and the Margins after it still are.
        case unanswerable
        /// The projects changed while the model answered: the answer is dropped, and the Margin is asked again against
        /// the new list.
        case projectsChanged
        /// A fault of the moment (busy, rate limited, cancelled, an error nobody classified): nothing is kept and the
        /// pass stops, to start again after `retryDelay`.
        case momentaryFailure
    }

    /// Why a pass stopped.
    public enum PassEnd: Equatable, Sendable {
        /// Nothing left to ask now, or the phone can't ask now (Low Power Mode, heat, the model not ready).
        case nothingDue
        /// The pass asked `asksPerPass` times with Margins maybe still due: the next pass starts after the usual pause.
        case capReached
        /// An ask failed for the moment: the next pass starts after `retryDelay`.
        case momentaryFailure
    }

    /// The wait before asking again after a momentary failure, doubling with each failure in a row up to ten minutes,
    /// so a fault that lasts never turns into a model call every second.
    public static func retryDelay(failuresInARow: Int) -> Duration {
        let doublings = min(max(failuresInARow - 1, 0), 5)
        return .seconds(min(30 * (1 << doublings), 600))
    }

    /// The wait before looking again while Margins are due but the phone can't ask now (Low Power Mode, heat, Apple
    /// Intelligence not ready). Nothing tells the app the model became ready, so without a look again a Margin the card
    /// counts as waiting once the phone can ask would have no pass coming (audit on 19c0792). Nil when nothing is due or
    /// the phone can ask. The wait starts at a minute and doubles with each look in a row up to ten minutes, so a phone
    /// that will never have the model (not eligible, Apple Intelligence off) looks at most six times an hour.
    public static func recheckWhileUnable(somethingDue: Bool, phoneCanAsk: Bool, looksInARow: Int = 1) -> Duration? {
        guard somethingDue, !phoneCanAsk else { return nil }
        let doublings = min(max(looksInARow - 1, 0), 4)
        return .seconds(min(60 * (1 << doublings), 600))
    }

    /// One pass of asks (#6061): `next` gives the oldest Margin still due, `ask` asks the model about it, and `record`
    /// keeps its answer. A Margin the model can never answer is kept as none and the pass goes on, so one such Margin
    /// never stops every suggestion after it (audit on d885302). The closures run on the caller's actor.
    public static func runPass<Due>(
        isolation: isolated (any Actor)? = #isolation,
        cap: Int = asksPerPass,
        next: () -> Due?,
        ask: (Due) async -> Ask,
        record: (Due, String?) -> Void
    ) async -> PassEnd {
        var asked = 0
        while asked < cap {
            guard let due = next() else { return .nothingDue }
            asked += 1
            switch await ask(due) {
            case .answered(let projectID): record(due, projectID)
            case .unanswerable: record(due, nil)
            case .projectsChanged: continue
            case .momentaryFailure: return .momentaryFailure
            }
        }
        return .capReached
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}

/// The words on the filing chip, the File all bar and the toasts (#6061).
public enum MarginFilingWords {
    public static let fileAll = "File all"
    public static let notFiled = "Not filed"
    public static let newProject = "New Project…"
    public static let fileEllipsis = "File…"

    public static func fileIn(_ project: String) -> String { "File in \(project)" }

    /// "File 2 as suggested".
    public static func barTitle(count: Int) -> String { "File \(count) as suggested" }

    /// "Spoken Margins 1 · House 1", or "3 projects" when more than two projects would wrap.
    public static func barCounts(_ counts: [(name: String, count: Int)]) -> String {
        if counts.count > 2 { return barProjects(counts.count) }
        return counts.map { "\($0.name) \($0.count)" }.joined(separator: " · ")
    }

    /// The bar's room while the phone is still suggesting: "Suggesting projects…" / "Reading 3 Margins on this phone".
    public static let findingTitle = "Suggesting projects…"
    public static func findingLine(waiting: Int) -> String {
        "Reading \(waiting) \(waiting == 1 ? "Margin" : "Margins") on this phone"
    }

    /// The bar's room once nothing is left to file as suggested.
    public static let settledTitle = "Nothing to file as suggested"
    public static let settledLine = "Each Margin's chip files it"

    /// The bar's title when "File N as suggested" won't fit on one line.
    public static func barShortTitle(count: Int) -> String { "File \(count)" }

    /// The counts line when the names won't fit on one line: "2 projects".
    public static func barProjects(_ count: Int) -> String { "\(count) \(count == 1 ? "project" : "projects")" }

    public static func barAccessibility(count: Int, counts: [(name: String, count: Int)]) -> String {
        let noun = count == 1 ? "Margin" : "Margins"
        return "File \(count) \(noun) as suggested: " + counts.map { "\($0.name) \($0.count)" }.joined(separator: ", ")
    }

    /// "Filed 2 Margins." / "Filed in House." / "Not filed."
    public static func filedAll(_ count: Int) -> String { "Filed \(count) \(count == 1 ? "Margin" : "Margins")." }
    public static func filedIn(_ project: String) -> String { "Filed in \(project)." }
    public static let unfiled = "Not filed."

    public static func chipAccessibility(_ state: MarginFiling.ChipState, name: (String) -> String?) -> String {
        switch state {
        case .suggested(let id): return "Suggested project: \(name(id) ?? "unknown")"
        case .filed(let id): return "Filed in \(name(id) ?? "a removed project")"
        case .none: return "Not filed"
        }
    }

    /// The project row's line in Settings: "Project · 14 filed".
    public static func projectRowLine(filed: Int) -> String { "Project · \(filed) filed" }

    /// The New Project sheet's line when the picked folder is already written by another folder.
    public static func folderTaken(by owner: String) -> String { "\(owner) already writes here. Pick another folder." }
}
