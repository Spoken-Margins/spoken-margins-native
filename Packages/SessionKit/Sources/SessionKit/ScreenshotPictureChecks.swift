import Foundation

/// The pictures a screenshot shortcut put on Margins, waiting for the listener's one look on the next app open (#5838).
/// The owner's design (2026-12-05): "was that a mistake? Did you not want to give that to Spoken Margins?", with Delete.
///
/// A picture is listed only when the shortcut asked for it ("Check the Picture Later" on Add Voice Margin or Add Margin),
/// and only once its Margin is filed into a live or quick session. The list is a small JSON file beside the live
/// sessions, not the database, and nothing of it goes in a packet or an export. Each check names a Margin, not a file:
/// a Margin moved, lined up into the Library, deleted, or whose picture is gone is simply not asked about.
public struct ScreenshotPictureChecks: Codable, Equatable, Sendable {
    public struct Check: Codable, Equatable, Sendable {
        public var sessionId: String
        public var marginId: String
        public var addedAt: Date
        /// "session/margin", the same id as the row it gives.
        public var id: String { "\(sessionId)/\(marginId)" }

        public init(sessionId: String, marginId: String, addedAt: Date) {
            self.sessionId = sessionId
            self.marginId = marginId
            self.addedAt = addedAt
        }
    }

    public static let fileName = "screenshot-checks.json"
    /// A runaway shortcut can't grow the list without end: only the newest are kept.
    public static let maxChecks = 200

    public var checks: [Check]

    public init(checks: [Check] = []) {
        self.checks = checks
    }

    public mutating func add(_ check: Check) {
        checks.removeAll { $0.sessionId == check.sessionId && $0.marginId == check.marginId }
        checks.append(check)
        if checks.count > Self.maxChecks { checks.removeFirst(checks.count - Self.maxChecks) }
    }

    /// One row of the sheet: a Margin that still has the picture the shortcut gave it.
    public struct Row: Equatable, Sendable, Identifiable {
        public var sessionId: String
        public var sessionTitle: String
        public var margin: LiveSessionMargin
        public var id: String { "\(sessionId)/\(margin.id)" }
    }

    /// The rows to ask about, oldest first: only Margins still in one of `sessions` with a picture that keeps the rules.
    /// A session already lined up into the Library drops out: its item shows the same picture file, so it isn't asked.
    public func rows(in sessions: [LiveSession]) -> [Row] {
        checks.compactMap { check in
            guard let session = sessions.first(where: { $0.id == check.sessionId }), session.savedItemId == nil,
                  let margin = session.margins.first(where: { $0.id == check.marginId }),
                  margin.validPhoto != nil else { return nil }
            return Row(sessionId: session.id, sessionTitle: session.title, margin: margin)
        }
    }

    /// What dropping a row's picture does to its Margin: the picture goes; the Margin goes too only when it has neither
    /// words nor a voice, since a Margin with nothing left would be empty.
    public enum Removal: Equatable, Sendable {
        case picture
        case margin
    }

    public static func removal(for margin: LiveSessionMargin) -> Removal {
        let hasWords = !margin.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasWords || margin.audioPath != nil ? .picture : .margin
    }

    // MARK: Words

    public static let title = "Keep these screenshots?"
    public static func subtitle(sessionTitles: [String]) -> String {
        var distinct: [String] = []
        for title in sessionTitles where !distinct.contains(title) { distinct.append(title) }
        return distinct.count == 1
            ? "Your screenshot shortcut put them on Margins in \(distinct[0])."
            : "Your screenshot shortcut put them on Margins in your live sessions."
    }

    public static let willBeRemovedLine = "picture will be removed"

    /// The sheet's button: "Keep all", or how many pictures it removes.
    public static func buttonTitle(removing count: Int) -> String {
        switch count {
        case 0: "Keep all"
        case 1: "Remove 1 picture"
        default: "Remove \(count) pictures"
        }
    }

    // MARK: File

    /// Reads the list; an absent or unreadable file is an empty list (a check is a courtesy, never a reason to fail).
    public static func load(from url: URL) -> ScreenshotPictureChecks {
        guard let data = try? Data(contentsOf: url) else { return .init() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(ScreenshotPictureChecks.self, from: data)) ?? .init()
    }

    public func save(to url: URL) throws {
        if checks.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// The screenshot shortcut the Help page draws, block by block, and the rule it follows (#5838). The listener builds it
/// once in Shortcuts; the app ships no shortcut file (a shared link would be published under someone's account).
public enum ScreenshotShortcutRecipe {
    /// What the shortcut does after its checks. The owner's calls (2026-12-05): it "only actually completes when there's
    /// a live session going", and "you don't do the screenshot flow for a live session if you're on a phone call".
    public enum Outcome: Equatable, Sendable {
        /// End quietly: nothing is recorded, typed or handed over.
        case stop
        /// Record Audio, then Add Voice Margin with the recording and the screenshot.
        case record
    }

    public static func outcome(isLiveSessionRunning: Bool, isCallOn: Bool) -> Outcome {
        isLiveSessionRunning && !isCallOn ? .record : .stop
    }

    public enum Glyph: String, Sendable {
        case trigger, check, screenshot, record, add
    }

    public struct Step: Equatable, Sendable {
        public let glyph: Glyph
        public let text: String
    }

    /// The blocks, in order. The action names are the app's own ("Is a Live Session Running?", "Is a Call On?", #6388)
    /// and Shortcuts' ("Take Screenshot", "Record Audio").
    public static let steps: [Step] = [
        Step(glyph: .trigger, text: "Back Tap, or When a screenshot is taken"),
        Step(glyph: .check, text: "Is a Live Session Running? · no → stop"),
        Step(glyph: .check, text: "Is a Call On? · yes → stop"),
        Step(glyph: .screenshot, text: "Take Screenshot, or the one just taken"),
        Step(glyph: .record, text: "Record Audio"),
        Step(glyph: .add, text: "Add Voice Margin with the screenshot, Check the Picture Later on")
    ]

    public static let title = "Margins from screenshots"
    public static let noSetupFrames = ["Screenshot", "Copy and Delete", "Paste here"]
    public static let shortcutGroupTitle = "Or let a shortcut do it"
    public static let openShortcutsTitle = "Open Shortcuts"
}
