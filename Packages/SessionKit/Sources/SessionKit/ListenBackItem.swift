import Foundation

/// How the weekly Listen Back episode (#5630) sits in the store: one ordinary `Item`, with no new database shape.
///
/// Like a spoken note (`SpokenNoteItem`), its `mediaType` is a free-text string, `listen_back`, so the previous build
/// reads the row as a text item whose text is the episode's script. The audio is a plain file under Application Support
/// (`ListenBack/week-<start>.m4a`), and the chapters, one per Margin, are its saved transcript timeline.
///
/// The week item is the app's own: it is kept out of the Library, its search, the queue, collections, exports, packets,
/// Continue and every other list of the listener's items (`isHiddenFromListener`).
public enum ListenBackItem {
    public static let mediaType = "listen_back"
    public static let referenceType = "listen_back"
    public static let idPrefix = "listen-back-"
    public static let chapterPrefix = "lb-"
    /// Ids of Margins saved while hearing the week: thoughts on the Margin being heard (`ListenBackThought`).
    public static let thoughtIdPrefix = "ij-thought-"
    public static let folderName = "ListenBack"

    public static func isListenBack(mediaType: String) -> Bool {
        mediaType.lowercased() == Self.mediaType
    }

    public static func isListenBack(itemId: String) -> Bool {
        itemId.hasPrefix(idPrefix)
    }

    /// Items whose audio is a file the app made on the phone and plays as native audio, never read aloud as text: a spoken
    /// note (#3662) and the week (#5630). Sites about playing a local file ask this; sites about notes themselves
    /// (takes, transcripts, export, the Library row) keep asking `SpokenNoteItem.isSpokenNote`.
    public static func isNativeGeneratedAudio(mediaType: String) -> Bool {
        SpokenNoteItem.isSpokenNote(mediaType: mediaType) || isListenBack(mediaType: mediaType)
    }

    /// Whether an item is never shown to the listener as one of theirs: the week episode is the app's own.
    public static func isHiddenFromListener(mediaType: String) -> Bool {
        isListenBack(mediaType: mediaType)
    }

    /// `listen-back-2026-12-02` for a week starting on 2 December, in the listener's calendar.
    public static func itemId(weekStart: Date, calendar: Calendar = .current) -> String {
        idPrefix + dayStamp(weekStart, calendar: calendar)
    }

    public static func audioFileName(weekStart: Date, calendar: Calendar = .current) -> String {
        "week-\(dayStamp(weekStart, calendar: calendar)).m4a"
    }

    public static func chapterId(marginId: String) -> String { chapterPrefix + marginId }

    /// The Margin a chapter of the week plays, or nil for the opening and closing lines.
    public static func marginId(fromChapterId chapterId: String) -> String? {
        guard chapterId.hasPrefix(chapterPrefix) else { return nil }
        let id = String(chapterId.dropFirst(chapterPrefix.count))
        return id.isEmpty ? nil : id
    }

    public static func isThought(marginId: String) -> Bool { marginId.hasPrefix(thoughtIdPrefix) }

    /// "Dec 2–8", or "Nov 28 – Dec 4" across a month.
    public static func dateRange(weekStart: Date, weekEnd: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let month = DateFormatter()
        month.calendar = calendar
        month.locale = locale
        month.timeZone = calendar.timeZone
        month.setLocalizedDateFormatFromTemplate("MMM d")
        let day = DateFormatter()
        day.calendar = calendar
        day.locale = locale
        day.timeZone = calendar.timeZone
        day.setLocalizedDateFormatFromTemplate("d")
        let sameMonth = calendar.component(.month, from: weekStart) == calendar.component(.month, from: weekEnd)
        return sameMonth
            ? "\(month.string(from: weekStart))–\(day.string(from: weekEnd))"
            : "\(month.string(from: weekStart)) – \(month.string(from: weekEnd))"
    }

    /// "Your week · Dec 2–8": the episode's title on Now Playing, the Lock Screen and the Live Activity.
    public static func title(weekStart: Date, weekEnd: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        "Your week · \(dateRange(weekStart: weekStart, weekEnd: weekEnd, calendar: calendar, locale: locale))"
    }

    /// The week's item. Its text is the spoken script, so a previous build shows the words; the media is the rendered
    /// file. Chapters are saved separately as its transcript timeline (`ListenBackRendered.timeline`).
    public static func makeItem(plan: ListenBackPlan, audioURL: URL, durationMs: Int, createdAt: Date, calendar: Calendar = .current) -> Item {
        let id = itemId(weekStart: plan.weekStart, calendar: calendar)
        return Item(
            id: id,
            title: title(weekStart: plan.weekStart, weekEnd: plan.weekEnd, calendar: calendar),
            mediaType: mediaType,
            text: plan.script,
            externalReference: id,
            status: "ready",
            externalReferenceType: referenceType,
            media: ItemMedia(sourceType: .nativeMediaFile, url: audioURL.absoluteString, durationMs: durationMs,
                             nativeMediaId: "listen-back-audio-\(id)"),
            transcriptId: transcriptId(itemId: id),
            createdAt: createdAt
        )
    }

    public static func transcriptId(itemId: String) -> String { "transcript-\(itemId)" }

    private static func dayStamp(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// What the week remembers between launches (#5630): a plain JSON file beside the episode, so there is no database
/// change and a previous build ignores it.
public struct ListenBackHistory: Codable, Equatable, Sendable {
    public struct Episode: Codable, Equatable, Sendable {
        public var itemId: String
        public var weekStart: Date
        public var weekEnd: Date
        public var madeAt: Date
        /// The Margins it plays, in order, with a fingerprint of each one's words and audio when it was made, so an edit
        /// or a delete remakes it.
        public var marginIds: [String]
        public var fingerprints: [String: String]
        /// How many own Margins the week held when it was made, for "12 of 31 Margins".
        public var weekTotal: Int
        public var sourceCount: Int
        public var durationMs: Int
        /// Set when it was heard to the end.
        public var heardAt: Date?
        /// Thoughts saved while hearing it (`ListenBackThought`).
        public var thoughtIds: [String]

        public init(
            itemId: String, weekStart: Date, weekEnd: Date, madeAt: Date, marginIds: [String], fingerprints: [String: String],
            weekTotal: Int, sourceCount: Int, durationMs: Int, heardAt: Date? = nil, thoughtIds: [String] = []
        ) {
            self.itemId = itemId
            self.weekStart = weekStart
            self.weekEnd = weekEnd
            self.madeAt = madeAt
            self.marginIds = marginIds
            self.fingerprints = fingerprints
            self.weekTotal = weekTotal
            self.sourceCount = sourceCount
            self.durationMs = durationMs
            self.heardAt = heardAt
            self.thoughtIds = thoughtIds
        }
    }

    /// The current episode, when one is made.
    public var episode: Episode?
    /// Margins heard to the end of an earlier week: they score −5 so they don't repeat.
    public var heardMarginIds: Set<String>

    public init(episode: Episode? = nil, heardMarginIds: Set<String> = []) {
        self.episode = episode
        self.heardMarginIds = heardMarginIds
    }

    public static let fileName = "history.json"

    public static func load(from folder: URL) -> ListenBackHistory {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let history = try? JSONDecoder.listenBack.decode(ListenBackHistory.self, from: data) else { return ListenBackHistory() }
        return history
    }

    public func save(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder.listenBack.encode(self)
        try data.write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// Marks the episode heard to the end: its Margins join the heard set.
    public mutating func markHeard(at date: Date) {
        guard var episode else { return }
        episode.heardAt = date
        heardMarginIds.formUnion(episode.marginIds)
        self.episode = episode
    }
}

private extension JSONDecoder {
    static var listenBack: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension JSONEncoder {
    static var listenBack: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
