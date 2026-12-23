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

    /// Each render gets a file of its own (`token`), so a remake never writes over a file a player may still hold open.
    /// An `opening` file (#6498) is the start of a week whose rest is still being made, and its name says so.
    public static func audioFileName(weekStart: Date, token: String, opening: Bool = false, calendar: Calendar = .current) -> String {
        "week-\(dayStamp(weekStart, calendar: calendar))-\(token)\(opening ? openingSuffix : "").m4a"
    }

    private static let openingSuffix = "-opening"

    /// The week's record names only its opening's file (#6498): the file's end is where the rest goes on, not the end
    /// of the week. The player holds there and never reads it as finished; the record that names the whole week's file
    /// ends as any item does. By the file's name, so it travels with the record and needs no new field.
    public static func isOpening(_ item: Item) -> Bool {
        guard isListenBack(mediaType: item.mediaType), let stored = item.media?.url, let url = URL(string: stored) else { return false }
        return url.deletingPathExtension().lastPathComponent.hasSuffix(openingSuffix)
    }

    public static func chapterId(marginId: String) -> String { chapterPrefix + marginId }

    /// The Margin a chapter of the week plays, or nil for the opening and closing lines.
    public static func marginId(fromChapterId chapterId: String) -> String? {
        guard chapterId.hasPrefix(chapterPrefix) else { return nil }
        let id = String(chapterId.dropFirst(chapterPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// A Margin's key in the week: its session and id. A voice Margin's id (`ij-001`) repeats in every session, so the id
    /// alone could name two Margins.
    public static func marginKey(sessionId: String, id: String) -> String { "\(sessionId)/\(id)" }

    public static func marginKey(_ margin: Interjection) -> String { marginKey(sessionId: margin.sessionId, id: margin.id) }

    /// Whether a Margin id, or a key, names a thought saved while hearing the week.
    public static func isThought(marginId: String) -> Bool {
        marginId.hasPrefix(thoughtIdPrefix) || marginId.contains("/" + thoughtIdPrefix)
    }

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

    /// The week's folder under Application Support.
    public static func folder(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The file the week plays, found by name in today's Application Support: the stored URL names an older container
    /// after an update or restore, as interjection paths do. Nil for another item, or when the file is gone.
    public static func playbackURL(for item: some LibraryItemFields, applicationSupport: URL) -> URL? {
        guard isListenBack(mediaType: item.mediaType), let stored = item.media?.url, let url = URL(string: stored) else { return nil }
        let name = url.lastPathComponent
        guard name.hasPrefix("week-"), name.hasSuffix(".m4a") else { return nil }
        let file = folder(applicationSupport: applicationSupport).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Removes the week's earlier renders from `folder`, keeping the file named `keeping`.
    ///
    /// Compares file names, never whole URLs: a phone lists its folders under `/private/var/…` while Application Support
    /// is named `/var/…`, so comparing URLs took the file just made for an earlier one and deleted it, and the week
    /// opened with no audio (#6308).
    public static func removeEarlierRenders(in folder: URL, keeping fileName: String, fileManager: FileManager = .default) {
        guard let listed = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in earlierRenders(listed: listed, in: folder, keeping: fileName) { try? fileManager.removeItem(at: file) }
    }

    /// The week files of a listing of `folder` that are not `fileName`, by name: the listing may spell the folder
    /// differently from `folder` itself.
    public static func earlierRenders(listed: [URL], in folder: URL, keeping fileName: String) -> [URL] {
        listed.filter { $0.lastPathComponent.hasPrefix("week-") && $0.lastPathComponent != fileName }
    }

    /// Whether the week `itemId` has its rendered file in `folder`. A week whose file is gone can't play, so it is made
    /// again instead of opening a player with nothing to play (#6308).
    public static func hasRenderedFile(itemId: String, in folder: URL, fileManager: FileManager = .default) -> Bool {
        guard isListenBack(itemId: itemId), let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return false }
        let prefix = "week-" + itemId.dropFirst(idPrefix.count) + "-"
        return names.contains { $0.hasPrefix(prefix) && $0.hasSuffix(".m4a") }
    }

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
        /// Where each Margin's chapter starts in the file, in `marginIds` order, so a thought finds the Margin it answers.
        public var chapterStartsMs: [Int]
        /// Where the listener left the week, for "Paused · Margin 3 of 12".
        public var pausedAtMs: Int?
        /// Where each Margin's own part starts (after its lead-in), in `marginIds` order; empty when not known.
        public var voiceStartsMs: [Int]
        /// Margins played with no lead-in: the Now pane opens on "Your Margin" for them (Design). Nil in a week made
        /// before it was kept.
        public var noLeadInMarginIds: [String]?
        /// Margins on different items about the same thing, played together (`ListenBackPlan.similarGroups`, #6353). Nil in a
        /// week made before they were kept.
        public var similarGroups: [[String]]?
        /// Margins kept on this walk before a remake left them out (it leaves sorted Margins out), so its end and its
        /// note still hold them (`keptMarginIds`). Set only when the week it replaced wasn't heard to its end: a new
        /// walk starts with nothing kept. Nil in a week made fresh or before it was kept.
        public var carriedKeptMarginIds: [String]?
        /// Set while only the opening is made (#6498): how far the file reaches. The rest of the week is still being
        /// made, so its end is not the week's end. Nil for a whole week, and in a week made before it was kept.
        public var madeThroughMs: Int?
        /// Set once the week was in its opening's trailing silence (#6498): no resume starts past it. Nil otherwise, and
        /// in a week made before it was kept.
        public var resumeCap: ListenBackOpening.ResumeCap?

        public init(
            itemId: String, weekStart: Date, weekEnd: Date, madeAt: Date, marginIds: [String], fingerprints: [String: String],
            weekTotal: Int, sourceCount: Int, durationMs: Int, heardAt: Date? = nil, thoughtIds: [String] = [],
            chapterStartsMs: [Int] = [], pausedAtMs: Int? = nil, voiceStartsMs: [Int] = [], noLeadInMarginIds: [String]? = nil,
            similarGroups: [[String]]? = nil, carriedKeptMarginIds: [String]? = nil,
            madeThroughMs: Int? = nil, resumeCap: ListenBackOpening.ResumeCap? = nil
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
            self.chapterStartsMs = chapterStartsMs
            self.pausedAtMs = pausedAtMs
            self.voiceStartsMs = voiceStartsMs
            self.noLeadInMarginIds = noLeadInMarginIds
            self.similarGroups = similarGroups
            self.carriedKeptMarginIds = carriedKeptMarginIds
            self.madeThroughMs = madeThroughMs
            self.resumeCap = resumeCap
        }

        /// The first look at the whole week in the player after its opening's silence (#6498): where to move a place past
        /// the cap (`ListenBackOpening.ResumeCap`), or nil to leave it. The cap is done either way, so a later move by the
        /// listener (Next, a seek while paused) is never undone (audit on 1567d9e). Nil, with the cap kept, while the place
        /// isn't known.
        public mutating func settleResumeCap(placeMs: Int?) -> Int? {
            guard let cap = resumeCap, let placeMs else { return nil }
            resumeCap = nil
            return cap.seekMs(resumingAtMs: placeMs)
        }

        /// Only the opening is made: the rest is being made, or was cut off (a quit) and is made again on ▶.
        public var isOpeningOnly: Bool { madeThroughMs != nil }

        /// Whether `marginId` was played with no lead-in.
        public func hasNoLeadIn(_ marginId: String) -> Bool { noLeadInMarginIds?.contains(marginId) ?? false }

        /// The chapters a thought is placed by (`ListenBackThought.answeredMarginId`).
        public var chapters: [MediaTimelineChapter] {
            zip(marginIds, chapterStartsMs).map { id, start in
                MediaTimelineChapter(id: ListenBackItem.chapterId(marginId: id), title: "", startMs: start, transcriptSegmentId: "")
            }
        }

        /// Which Margin (1-based) plays at `ms`, for "Margin 3 of 12".
        public func marginNumber(atMs ms: Int) -> Int {
            guard !chapterStartsMs.isEmpty else { return 1 }
            return (chapterStartsMs.lastIndex { $0 <= ms } ?? 0) + 1
        }

        /// The Margin the player's Margins pane, Export and Share act on while the week is open (#5630 Design, Default
        /// taken 14): the one being heard, or the last one once the week has ended (within its last second, as the Now
        /// pane draws the end).
        public func actingMarginId(atMs ms: Int, ended: Bool) -> String? {
            guard !marginIds.isEmpty else { return nil }
            if ended || (durationMs > 0 && ms >= durationMs - 1_000) { return marginIds.last }
            return marginIds[min(max(marginNumber(atMs: ms), 1), marginIds.count) - 1]
        }

        /// The Margins still to hear from a pause at `ms`, in order (#5630 Design: "A paused episode is remade from its
        /// next Margin on"): the one paused in, unless its own voice had already started, then the ones after it. With no
        /// voice starts known, the one paused in counts as heard once its chapter began.
        public func remainingMarginIds(pausedAtMs ms: Int) -> [String] {
            guard !marginIds.isEmpty else { return [] }
            let index = min(max(marginNumber(atMs: ms), 1), marginIds.count) - 1
            let voiceStart = index < voiceStartsMs.count ? voiceStartsMs[index] : nil
            let pausedBeforeItsVoice = voiceStart.map { ms < $0 } ?? false
            return Array(marginIds[(pausedBeforeItsVoice ? index : index + 1)...])
        }

        /// Whether a remake of this week picks up where it was paused, and at which of the remake's Margins: the index in
        /// `newMarginIds` of the first Margin still to hear. Nil when the remake starts from its top: this week isn't
        /// paused (or was heard), the remake is another week (`weekStart` moves every day, so a week remade on a later
        /// day is a new one), or none of the Margins still to hear is in it. The card ("Paused · Margin k of n") and the
        /// make that ▶ starts both ask this, so the card never promises a pick-up that ▶ won't make (audit on ee9e97a).
        public func resumeIndex(inRemakeFor weekStart: Date, marginIds newMarginIds: [String]) -> Int? {
            guard heardAt == nil, let at = pausedAtMs, at > 0, self.weekStart == weekStart else { return nil }
            let left = Set(remainingMarginIds(pausedAtMs: at))
            return newMarginIds.firstIndex(where: left.contains)
        }

        /// Where a remade episode picks up: the chapter of its first Margin that was still to hear in the old one. Nil
        /// when none of them is left in it (each was deleted or hidden), so it starts as a new week would.
        public func resumeStartMs(remaining: [String]) -> Int? {
            let left = Set(remaining)
            guard let index = marginIds.firstIndex(where: left.contains), index < chapterStartsMs.count else { return nil }
            return chapterStartsMs[index]
        }
    }

    /// The current episode, when one is made.
    public var episode: Episode?
    /// Margins heard to the end of an earlier week: they score −5 so they don't repeat.
    public var heardMarginIds: Set<String>
    /// How the week was sorted on a walk (#6353). Nil until the first Margin is kept or goes by.
    public var sort: ListenBackSort?

    public init(episode: Episode? = nil, heardMarginIds: Set<String> = [], sort: ListenBackSort? = nil) {
        self.episode = episode
        self.heardMarginIds = heardMarginIds
        self.sort = sort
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
