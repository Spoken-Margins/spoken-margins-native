import Foundation

/// What the Export and Export Sessions screens call each choice, and what they say about it (#4956).
///
/// The screens used internal names ("AI Handoff Markdown", "Full JSON Archive", "Scope", "AI Turns") with no
/// caption, so a listener couldn't tell which format their notes app reads or what a toggle adds. Every word the
/// screens show lives here so a host test pins it; the views only lay these out.
///
/// Since #5605 the screens show no captions: each #4956 caption is the row's VoiceOver hint, and the Contents picker is
/// folded into the Margins and Summaries and AI Replies switches (`ExportInclusion`). The stored keys and the engine are
/// unchanged: the tags are the UserDefaults values the app already stores and the engine reads
/// (`SessionEngine.scopedExportInterjections`, `scopedExportTurns`).

/// The Format picker: Markdown or JSON.
public enum ExportFormatChoice: String, CaseIterable, Sendable {
    case markdown
    case json

    public static let heading = "Format"

    /// `"json"` is JSON; any other stored value is Markdown, as the renderer treats it.
    public init(storedFormat: String) {
        self = storedFormat == ExportFormatChoice.json.rawValue ? .json : .markdown
    }

    public var label: String {
        switch self {
        case .markdown: return "Markdown"
        case .json: return "JSON"
        }
    }

    /// The one line under the Format row, always present so the rows below never move (#5605).
    public var footnote: String {
        switch self {
        case .markdown: return "For notes apps and AI chats."
        case .json: return "For scripts. Spoken Margins can't import it back."
        }
    }

    /// The Format picker's VoiceOver hint: the longer #4956 words.
    public var caption: String {
        switch self {
        case .markdown:
            return "A text file with headings, for notes apps such as Obsidian, or to paste into an AI chat."
        case .json:
            // Not called a backup: no app code reads an export back in, and no recording goes in it.
            return "Structured data for scripts and developer tools. Spoken Margins can't import it back."
        }
    }
}

/// How the engine reads a stored `exportScope`. The screens no longer show a Contents picker (#5605): the Margins and
/// Summaries and AI Replies switches stand for it (`ExportInclusion`), but scopes older builds stored still read here.
public enum ExportContents: CaseIterable, Sendable {
    case noMargins
    case myMargins
    case everything

    /// The value the old picker wrote for this choice.
    public var tag: String {
        switch self {
        case .noMargins: return "original"
        case .myMargins: return "source_interjections"
        case .everything: return "full_session"
        }
    }

    /// How a saved scope is read. The engine treats `original`/`source_only` alike, and
    /// `source_interjections`/`original_with_interjections` alike; anything else exports everything.
    public init(storedScope: String) {
        switch storedScope {
        case "original", "source_only": self = .noMargins
        case "source_interjections", "original_with_interjections": self = .myMargins
        default: self = .everything
        }
    }

    /// The engine drops every Margin for this scope, whatever the Margins switch says.
    public var leavesOutMargins: Bool { self == .noMargins }

    /// The engine drops every summary and AI reply (and Margins on them), whatever their switch says.
    public var leavesOutReflections: Bool { self != .everything }
}

/// The Margins and Summaries and AI Replies switches, which stand for the old Contents picker (#5605).
///
/// What a switch shows is what the engine will export from the stored values, so a scope an older build saved reads
/// true. Flipping either switch writes `full_session` with both booleans, so the most common file (everything, AI off)
/// keeps today's contents, Margins on AI replies included. The cost, taken on #5605: the old "My Margins" file (Margins
/// on the source only) can't be chosen any more; a listener who saved it keeps that file until they touch either switch.
public struct ExportInclusion: Equatable, Sendable {
    public var margins: Bool
    public var reflections: Bool

    public init(margins: Bool, reflections: Bool) {
        self.margins = margins
        self.reflections = reflections
    }

    /// The stored values one flip writes.
    public struct Stored: Equatable, Sendable {
        public let scope: String
        public let margins: Bool
        public let reflections: Bool
    }

    /// What the two switches show for the stored scope and flags. The engine's `target` and `selected_interjections`
    /// scopes are never stored by these screens, and read as everything.
    public static func shown(storedScope: String, storedMargins: Bool, storedReflections: Bool) -> ExportInclusion {
        let contents = ExportContents(storedScope: storedScope)
        return ExportInclusion(
            margins: storedMargins && !contents.leavesOutMargins,
            reflections: storedReflections && !contents.leavesOutReflections
        )
    }

    /// What to store when the listener sets the switches to these values: always `full_session`.
    public static func write(margins: Bool, reflections: Bool) -> Stored {
        Stored(scope: ExportContents.everything.tag, margins: margins, reflections: reflections)
    }
}

/// The Include switches.
public enum ExportToggle: CaseIterable, Sendable {
    case sourceText
    case spokenNoteText
    case sourceLink
    case listeningMap
    case margins
    case reflections

    public var title: String {
        switch self {
        case .sourceText: return "Source Text"
        case .spokenNoteText: return "Spoken Note Text"
        case .sourceLink: return "Source Link"
        case .listeningMap: return "Listening Map"
        case .margins: return "Margins"
        case .reflections: return "Summaries and AI Replies"
        }
    }

    /// The row's VoiceOver hint: the #4956 caption, no longer drawn (#5605).
    public var hint: String {
        switch self {
        case .sourceText: return "The full text of the article, PDF or document."
        case .spokenNoteText: return "Your note's own words, from each recording."
        case .sourceLink: return "The web address, and a PDF's citation, so you can find the original."
        case .listeningMap: return "The source's overview and chapters."
        case .margins: return "What you said or wrote, each with what you were hearing. Includes Margins on summaries and AI replies."
        case .reflections: return "Summaries and pasted AI answers from Reflect on this session."
        }
    }

    /// The row's SF Symbol (#5605).
    public var symbolName: String {
        switch self {
        case .sourceText: return "text.justify.left"
        case .spokenNoteText: return "waveform"
        case .sourceLink: return "link"
        case .listeningMap: return "map"
        case .margins: return "text.alignleft"
        case .reflections: return "sparkles"
        }
    }

    /// The Export screen's order (#5605): what the listener made first, then what describes the source.
    public static let screenOrder: [ExportToggle] = [.margins, .reflections, .sourceLink, .listeningMap]
}

/// The fifth Include row, which depends on the item (#5605).
public enum ExportSourceTextRow: Equatable, Sendable {
    /// An article, PDF or document; a podcast or audio file (`available` false) draws no row.
    case sourceText(available: Bool)
    /// A spoken note: its own text switch.
    case spokenNoteText
    /// Export Sessions: Source Text, then Spoken Note Text when a picked session is a spoken note.
    case sourceTextAndSpokenNote(showsSpokenNote: Bool)

    /// The switches this row draws, in order.
    public var toggles: [ExportToggle] {
        switch self {
        case .sourceText(let available): return available ? [.sourceText] : []
        case .spokenNoteText: return [.spokenNoteText]
        case .sourceTextAndSpokenNote(let showsSpokenNote): return showsSpokenNote ? [.sourceText, .spokenNoteText] : [.sourceText]
        }
    }
}

/// The Session menu's short label on the Export screen (#5605): "Today 15:05 · 3 Margins". The menu's own rows keep the
/// full date with the % complete.
public enum ExportSessionLabel {
    public static func short(date: Date?, marginCount: Int, now: Date, calendar: Calendar, locale: Locale) -> String {
        let count: String
        switch marginCount {
        case 0: count = "No Margins"
        case 1: count = "1 Margin"
        default: count = "\(marginCount) Margins"
        }
        guard let date else { return "Older session · \(count)" }
        let time = DateFormatter()
        time.locale = locale
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.dateStyle = .none
        time.timeStyle = .short
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "Today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            day = "Yesterday"
        } else {
            let dayFormatter = DateFormatter()
            dayFormatter.locale = locale
            dayFormatter.calendar = calendar
            dayFormatter.timeZone = calendar.timeZone
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            dayFormatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
            day = dayFormatter.string(from: date)
        }
        return "\(day) \(time.string(from: date)) · \(count)"
    }
}

/// Other words on the Export Sessions screen.
public enum ExportScreenWords {
    public static let batchHeading = "What to Include"
    public static let batchJumpHint = "Jumps to What to Include and the Export button."
}
