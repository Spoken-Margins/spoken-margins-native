import Foundation

/// One of the listener's own Margins that the week could play (#5630), with everything the planner needs to score it,
/// order it and write its part of the script. The app's `ListenBackWeek` builds these from the Margins list; the
/// renderer resolves the audio by `marginId`.
public struct ListenBackCandidate: Equatable, Sendable {
    /// What a Margin or reply sounds like.
    public enum Voice: Equatable, Sendable {
        /// A recording; `words` stands in, read aloud, when the file is missing.
        case recorded(durationMs: Int, words: String?)
        /// Written words, read aloud by the system voice in the week only.
        case written(words: String)
    }

    /// What plays before the Margin (`ListeningMoment.Use.listenBack`).
    public enum LeadIn: Equatable, Sendable {
        /// The 8 s of the source just before the Margin, from the local copy.
        case sourceAudio
        /// The sentence before the anchor, or the context text saved with the Margin, read aloud.
        case read(String)
        /// The friend's Margin this one answers ("Your reply to Sam"): theirs plays first.
        case friendMargin(senderName: String, marginId: String, voice: Voice)
        case none
    }

    /// A friend's reply to this Margin, heard after it.
    public struct Reply: Equatable, Sendable {
        public var marginId: String
        public var senderName: String
        public var voice: Voice

        public init(marginId: String, senderName: String, voice: Voice) {
            self.marginId = marginId
            self.senderName = senderName
            self.voice = voice
        }
    }

    /// The Margin's key in the week (`ListenBackItem.marginKey`: session and id), or a friend's Margin id.
    public var marginId: String
    public var itemId: String
    public var sourceTitle: String
    /// The show or site, for the Now pane's line. Nil when unknown.
    public var sourceLine: String?
    /// The #777 place line ("Ch. 3 · 21:03"), for the Now pane and the Timeline's chapter title.
    public var placeLine: String?
    /// The source chapter it sits in, spoken when it changes.
    public var chapterTitle: String?
    /// The Margin's place in its source, in the source's unit, for notebook order. Nil when it has none.
    public var position: Int?
    /// Source time, for media, to tell clustered Margins apart by where they sit rather than when they were made.
    public var mediaTimeMs: Int?
    public var createdAt: Date
    public var voice: Voice
    public var isStarred: Bool
    public var leadIn: LeadIn
    public var replies: [Reply]
    /// True when the source can't be played from here ("Play from here" is hidden): it was deleted, is an outside
    /// book, or the Margin is on an AI reply.
    public var cannotKeepListening: Bool

    public init(
        marginId: String, itemId: String, sourceTitle: String, sourceLine: String? = nil, placeLine: String? = nil,
        chapterTitle: String? = nil, position: Int? = nil, mediaTimeMs: Int? = nil, createdAt: Date, voice: Voice,
        isStarred: Bool = false, leadIn: LeadIn = .none, replies: [Reply] = [], cannotKeepListening: Bool = false
    ) {
        self.marginId = marginId
        self.itemId = itemId
        self.sourceTitle = sourceTitle
        self.sourceLine = sourceLine
        self.placeLine = placeLine
        self.chapterTitle = chapterTitle
        self.position = position
        self.mediaTimeMs = mediaTimeMs
        self.createdAt = createdAt
        self.voice = voice
        self.isStarred = isStarred
        self.leadIn = leadIn
        self.replies = replies
        self.cannotKeepListening = cannotKeepListening
    }
}

/// The week's episode as a script (#5630): which Margins, in what order, and every piece of sound in turn. Pure; the
/// renderer (`ListenBackRenderer`) turns it into one file.
public struct ListenBackPlan: Equatable, Sendable {
    /// One piece of the episode, in order.
    public enum Segment: Equatable, Sendable {
        /// Words read by the system voice.
        case line(String)
        /// The source's lead-in audio before this Margin (`ListeningMoment.rule(for: .listenBack).leadInMs`).
        case leadInAudio(marginId: String)
        /// The app's Margin tone, before the listener's voice.
        case tone
        /// The listener's recorded Margin.
        case marginAudio(marginId: String)
        /// A friend's recorded Margin: a reply after the listener's, or the one the listener answered, before it.
        case friendAudio(marginId: String)
        /// Silence between Margins.
        case gap(ms: Int)
    }

    public struct Part: Equatable, Sendable {
        /// The Margin this part plays (its chapter is `ListenBackItem.chapterId(marginId:)`), or nil for the opening
        /// and closing lines.
        public var marginId: String?
        public var segment: Segment
    }

    /// One Margin in the episode.
    public struct Stop: Equatable, Sendable {
        public var candidate: ListenBackCandidate
        public var score: Int
        /// The Timeline's title for its chapter: "<source> · <place line>".
        public var chapterTitle: String
    }

    public var weekStart: Date
    public var weekEnd: Date
    /// Every own Margin of the week, before the pick: "12 of 31 Margins".
    public var weekTotal: Int
    public var stops: [Stop]
    public var parts: [Part]
    public var estimatedMs: Int
    public var sourceCount: Int
    /// Margins on different items about the same thing, played one after another (`SimilarMargins`, #6353): each
    /// thread's Margin ids in the order they play. Empty when nothing goes together.
    public var similarGroups: [[String]] = []
    /// How many of the week's Margins were left out as already sorted. When any were, the week holds only Margins still
    /// to hear, so a remade paused week starts from its top rather than seeking past Margins never heard (#6353 review).
    public var sortedLeftOut: Int = 0

    /// Every spoken line, in order: the week item's text, so a previous build shows the words.
    public var script: String {
        parts.compactMap { if case .line(let text) = $0.segment { text } else { nil } }.joined(separator: "\n")
    }

    /// Whether every Margin of the week fits: the card says "9 Margins" rather than "9 of 9 Margins".
    public var holdsWholeWeek: Bool { stops.count == weekTotal }

    public var marginIds: [String] { stops.map(\.candidate.marginId) }
}

/// Picks "the poignant ones" for the week, with no AI (#201, #5630), and writes the script.
public enum ListenBackPlanner {
    public static let windowDays = 7
    public static let minimumMargins = 3
    public static let minimumDays = 2
    public static let budgetMs = 15 * 60_000
    public static let msPerWord = 400
    public static let gapMs = 500
    public static let toneMs = 300
    public static let clusterMs = 120_000

    /// The rolling week that ends now: the last seven days, labelled by dates (never empty on a Monday).
    public static func window(now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(windowDays - 1), to: today) ?? today
        return (start, now)
    }

    /// Whether the card shows at all: 3 or more own Margins in the last 7 days, made on 2 or more days, so a first session
    /// never sees it.
    public static func isEligible(createdAt dates: [Date], now: Date, calendar: Calendar = .current) -> Bool {
        let (start, end) = window(now: now, calendar: calendar)
        let inWeek = dates.filter { $0 >= start && $0 <= end }
        guard inWeek.count >= minimumMargins else { return false }
        return Set(inWeek.map { calendar.startOfDay(for: $0) }).count >= minimumDays
    }

    /// The score that picks the week's Margins.
    public static func score(_ candidate: ListenBackCandidate, among all: [ListenBackCandidate], heardMarginIds: Set<String>) -> Int {
        var score = 0
        if candidate.isStarred { score += 3 }
        if !candidate.replies.isEmpty { score += 2 }
        let clustered = all.contains { other in
            guard other.marginId != candidate.marginId, other.itemId == candidate.itemId else { return false }
            if let a = candidate.mediaTimeMs, let b = other.mediaTimeMs { return abs(a - b) <= clusterMs }
            return abs(other.createdAt.timeIntervalSince(candidate.createdAt)) * 1_000 <= Double(clusterMs)
        }
        if clustered { score += 1 }
        switch candidate.voice {
        case .recorded(let durationMs, _): if durationMs >= 20_000 { score += 1 }
        case .written(let words): if wordCount(words) >= 25 { score += 1 }
        }
        if heardMarginIds.contains(candidate.marginId) { score -= 5 }
        return score
    }

    /// The plan, or nil when the week doesn't qualify.
    public static func plan(
        candidates: [ListenBackCandidate], now: Date, heardMarginIds: Set<String> = [], sortedMarginIds: Set<String> = [],
        calendar: Calendar = .current
    ) -> ListenBackPlan? {
        let (start, end) = window(now: now, calendar: calendar)
        let wholeWeek = candidates.filter { $0.createdAt >= start && $0.createdAt <= end }
        guard isEligible(createdAt: wholeWeek.map(\.createdAt), now: now, calendar: calendar) else { return nil }
        // Margins already sorted on a walk (kept or let go, #6353) don't come round again while the week holds others.
        // A week sorted to the end is the whole week again, as a heard week was before: Play again still plays it.
        let unsorted = wholeWeek.filter { !sortedMarginIds.contains($0.marginId) }
        let week = unsorted.isEmpty ? wholeWeek : unsorted

        let scored = week.map { ($0, score($0, among: week, heardMarginIds: heardMarginIds)) }
        var chosen: [(ListenBackCandidate, Int)]
        let frameMs = estimate(frameLines(marginCount: week.count, sourceCount: Set(week.map(\.itemId)).count))
        let everything = frameMs + week.reduce(0) { $0 + estimateStop($1) }
        if everything <= budgetMs {
            chosen = scored
        } else {
            chosen = []
            var used = frameMs
            let byScore = scored.sorted { a, b in
                a.1 != b.1 ? a.1 > b.1 : a.0.createdAt != b.0.createdAt ? a.0.createdAt > b.0.createdAt : a.0.marginId < b.0.marginId
            }
            for entry in byScore {
                let cost = estimateStop(entry.0)
                if used + cost <= budgetMs {
                    chosen.append(entry)
                    used += cost
                }
            }
        }
        guard !chosen.isEmpty else { return nil }

        // Sources in the order the listener first left a Margin on them that week; within a source, notebook order.
        var firstSeen: [String: Date] = [:]
        for candidate in week { firstSeen[candidate.itemId] = min(firstSeen[candidate.itemId] ?? candidate.createdAt, candidate.createdAt) }
        chosen.sort { a, b in
            let (ca, cb) = (a.0, b.0)
            if ca.itemId != cb.itemId {
                let (fa, fb) = (firstSeen[ca.itemId] ?? ca.createdAt, firstSeen[cb.itemId] ?? cb.createdAt)
                return fa != fb ? fa < fb : ca.itemId < cb.itemId
            }
            let (pa, pb) = (ca.position ?? .max, cb.position ?? .max)
            if pa != pb { return pa < pb }
            return ca.createdAt != cb.createdAt ? ca.createdAt < cb.createdAt : ca.marginId < cb.marginId
        }
        // Margins about the same thing on different items play one after another, from where the thread's first one
        // falls (#6353). The week stays one straight episode: nothing jumps, the order is only chosen before it's made.
        let groups = SimilarMargins.groups(chosen.map { .init(marginId: $0.0.marginId, itemId: $0.0.itemId, words: similarWords(of: $0.0.voice)) })
        if !groups.isEmpty {
            let threadOf = Dictionary(groups.enumerated().flatMap { index, ids in ids.map { ($0, index) } }, uniquingKeysWith: { a, _ in a })
            let byId = Dictionary(chosen.map { ($0.0.marginId, $0) }, uniquingKeysWith: { a, _ in a })
            var ordered: [(ListenBackCandidate, Int)] = []
            var placed = Set<String>()
            for entry in chosen where !placed.contains(entry.0.marginId) {
                let ids = threadOf[entry.0.marginId].map { groups[$0] } ?? [entry.0.marginId]
                for id in ids where !placed.contains(id) {
                    if let member = byId[id] { ordered.append(member) }
                    placed.insert(id)
                }
            }
            chosen = ordered
        }
        let followers = Set(groups.flatMap { $0.dropFirst() })

        let sourceCount = Set(chosen.map(\.0.itemId)).count
        var parts: [ListenBackPlan.Part] = frameLines(marginCount: chosen.count, sourceCount: sourceCount).opening
            .map { .init(marginId: nil, segment: .line($0)) }
        var stops: [ListenBackPlan.Stop] = []
        var lastItem: String?
        var lastChapter: String?
        for (candidate, score) in chosen {
            let id = candidate.marginId
            var stopParts: [ListenBackPlan.Segment] = []
            if candidate.itemId != lastItem {
                // A thread's next Margin says why it comes now: "Goes with that one. Hard Fork."
                if followers.contains(id) { stopParts.append(.line(goesWithLine)) }
                stopParts.append(.line(sentence(candidate.sourceTitle)))
                lastChapter = nil
            }
            if case .friendMargin(let name, _, _) = candidate.leadIn {
                stopParts.append(.line("Your reply to \(name)."))
            } else if let chapter = candidate.chapterTitle, chapter != lastChapter {
                stopParts.append(.line(sentence(chapter)))
            }
            lastItem = candidate.itemId
            lastChapter = candidate.chapterTitle
            switch candidate.leadIn {
            case .sourceAudio: stopParts.append(.leadInAudio(marginId: id))
            case .read(let text): stopParts.append(.line(text))
            case .friendMargin(let name, let friendId, let voice): stopParts += voiceParts(voice, name: name, marginId: friendId, own: false)
            case .none: break
            }
            stopParts += voiceParts(candidate.voice, name: nil, marginId: id, own: true)
            for reply in candidate.replies {
                stopParts += voiceParts(reply.voice, name: reply.senderName, marginId: reply.marginId, own: false)
            }
            stopParts.append(.gap(ms: gapMs))
            parts += stopParts.map { .init(marginId: id, segment: $0) }
            stops.append(.init(candidate: candidate, score: score, chapterTitle: chapterTitle(candidate)))
        }
        parts += frameLines(marginCount: chosen.count, sourceCount: sourceCount).closing.map { .init(marginId: nil, segment: .line($0)) }

        return ListenBackPlan(
            weekStart: start, weekEnd: end, weekTotal: week.count, stops: stops, parts: parts,
            estimatedMs: parts.reduce(0) { $0 + estimate($1.segment, plan: chosen.map(\.0)) }, sourceCount: sourceCount,
            similarGroups: groups, sortedLeftOut: wholeWeek.count - week.count)
    }

    /// "Planet Money · Ch. 3 · 21:03": the Timeline's title for a Margin's chapter.
    public static func chapterTitle(_ candidate: ListenBackCandidate) -> String {
        if case .friendMargin(let name, _, _) = candidate.leadIn { return "\(candidate.sourceTitle) · Your reply to \(name)" }
        guard let place = candidate.placeLine?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty else {
            return candidate.sourceTitle
        }
        return "\(candidate.sourceTitle) · \(place)"
    }

    public static func openingLine(marginCount: Int, sourceCount: Int) -> String {
        let margins = marginCount == 1 ? "1 Margin" : "\(marginCount) Margins"
        let sources = sourceCount == 1 ? "1 episode or article" : "\(sourceCount) episodes and articles"
        return "Your week. \(margins) from \(sources)."
    }

    public static let closingLine = "That's your week."
    /// Spoken before a Margin that goes with the one just heard, on another item (#6353).
    public static let goesWithLine = "Goes with that one."

    /// A Margin's words for `SimilarMargins`: what was written, or what was said; nothing for a recording with no words yet.
    static func similarWords(of voice: ListenBackCandidate.Voice) -> String {
        switch voice {
        case .written(let words): words
        case .recorded(_, let words): words ?? ""
        }
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    private static func frameLines(marginCount: Int, sourceCount: Int) -> (opening: [String], closing: [String]) {
        ([openingLine(marginCount: marginCount, sourceCount: sourceCount)], [closingLine])
    }

    private static func estimate(_ frame: (opening: [String], closing: [String])) -> Int {
        (frame.opening + frame.closing).reduce(0) { $0 + wordCount($1) * msPerWord }
    }

    private static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        return ".!?".contains(last) ? trimmed : trimmed + "."
    }

    private static func voiceParts(_ voice: ListenBackCandidate.Voice, name: String?, marginId: String, own: Bool) -> [ListenBackPlan.Segment] {
        switch voice {
        case .recorded:
            let intro: [ListenBackPlan.Segment] = name.map { [.line("\($0) replied.")] } ?? []
            return own ? [.tone, .marginAudio(marginId: marginId)] : intro + [.friendAudio(marginId: marginId)]
        case .written(let words):
            let intro = name.map { "\($0) wrote:" } ?? "You wrote:"
            return (own ? [.tone] : []) + [.line("\(intro) \(words)")]
        }
    }

    /// What one Margin costs in time, its lines included, for the 15-minute fill.
    static func estimateStop(_ candidate: ListenBackCandidate) -> Int {
        var ms = msPerWord * (wordCount(candidate.sourceTitle) + wordCount(candidate.chapterTitle ?? "")) + gapMs
        switch candidate.leadIn {
        case .sourceAudio: ms += ListeningMoment.rule(for: .listenBack).leadInMs
        case .read(let text): ms += wordCount(text) * msPerWord
        case .friendMargin(_, _, let voice): ms += 3 * msPerWord + estimate(voice, intro: 2)
        case .none: break
        }
        ms += toneMs + estimate(candidate.voice, intro: 2)
        for reply in candidate.replies { ms += estimate(reply.voice, intro: 2) }
        return ms
    }

    private static func estimate(_ voice: ListenBackCandidate.Voice, intro: Int) -> Int {
        switch voice {
        case .recorded(let durationMs, _): durationMs
        case .written(let words): (wordCount(words) + intro) * msPerWord
        }
    }

    private static func estimate(_ segment: ListenBackPlan.Segment, plan candidates: [ListenBackCandidate]) -> Int {
        func voice(_ id: String) -> ListenBackCandidate.Voice? {
            for candidate in candidates {
                if candidate.marginId == id { return candidate.voice }
                if let reply = candidate.replies.first(where: { $0.marginId == id }) { return reply.voice }
                if case .friendMargin(_, id, let voice) = candidate.leadIn { return voice }
            }
            return nil
        }
        switch segment {
        case .line(let text): return wordCount(text) * msPerWord
        case .leadInAudio: return ListeningMoment.rule(for: .listenBack).leadInMs
        case .tone: return toneMs
        case .marginAudio(let id), .friendAudio(let id):
            if case .recorded(let ms, _) = voice(id) { return ms }
            return 0
        case .gap(let ms): return ms
        }
    }
}

/// When the week must be made again (#5630).
public enum ListenBackStaleness {
    public enum Verdict: Equatable, Sendable {
        /// The episode stands.
        case fresh
        /// A newer week is wanted: make it once this one has ended (or now, when none is under way).
        case newerWeek
        /// A Margin in it was deleted or edited, or a friend's reply was hidden: remake before it plays again.
        case remakeBeforePlaying
    }

    public static let maxAge: TimeInterval = 7 * 24 * 3_600

    /// A short, stable fingerprint of what a Margin sounds like in the week: its state and its recording, or a written
    /// one's words. A voice Margin's transcript arriving changes nothing heard, so it doesn't remake the week.
    public static func fingerprint(_ margin: Interjection) -> String {
        let written = margin.captureKind == .written || margin.audioPath == nil
        let sound = written ? (margin.displayText ?? margin.cleanedTranscript ?? margin.transcript ?? "") : (margin.audioPath ?? "")
        return fnv1a("\(margin.status)|\(written ? "w" : "v")|\(sound)")
    }

    public static func verdict(
        episode: ListenBackHistory.Episode, ownMargins: [Interjection], visibleSharedIds: Set<String>, now: Date
    ) -> Verdict {
        // Keyed by session and id (`ListenBackItem.marginKey`), as the episode's Margins are.
        let byId = Dictionary(ownMargins.map { (ListenBackItem.marginKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        for id in episode.marginIds {
            guard let margin = byId[id], margin.status == "active" else { return .remakeBeforePlaying }
            if let stored = episode.fingerprints[id], stored != fingerprint(margin) { return .remakeBeforePlaying }
        }
        for key in episode.fingerprints.keys where key.hasPrefix("reply:") {
            if !visibleSharedIds.contains(String(key.dropFirst("reply:".count))) { return .remakeBeforePlaying }
        }
        if now.timeIntervalSince(episode.madeAt) >= maxAge { return .newerWeek }
        let thoughts = Set(episode.thoughtIds)
        let newer = ownMargins.contains { margin in
            margin.status == "active" && margin.createdAt > episode.madeAt
                && !thoughts.contains(ListenBackItem.marginKey(margin)) && !ListenBackItem.isThought(marginId: margin.id)
        }
        return newer ? .newerWeek : .fresh
    }

    /// The fingerprints an episode is made with: its own Margins', and a key for every friend's reply or answered Margin
    /// it plays, so hiding that sender remakes it.
    public static func fingerprints(plan: ListenBackPlan, ownMargins: [Interjection]) -> [String: String] {
        var result: [String: String] = [:]
        let byId = Dictionary(ownMargins.map { (ListenBackItem.marginKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        for stop in plan.stops {
            if let margin = byId[stop.candidate.marginId] { result[stop.candidate.marginId] = fingerprint(margin) }
            for reply in stop.candidate.replies { result["reply:\(reply.marginId)"] = "reply" }
            if case .friendMargin(_, let id, _) = stop.candidate.leadIn { result["reply:\(id)"] = "reply" }
        }
        return result
    }

    private static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}

/// A thought added while hearing the week (#5630): an ordinary Margin on the source, at the Margin being heard.
public enum ListenBackThought {
    /// The Margin a press at `playheadMs` answers: the one whose chapter the playhead is in (a chapter runs from its
    /// source line through the lead-in, the Margin and any replies). From the opening line, the first; at the closing
    /// line, the last.
    public static func answeredMarginId(chapters: [MediaTimelineChapter], playheadMs: Int) -> String? {
        let margins = chapters
            .compactMap { chapter in ListenBackItem.marginId(fromChapterId: chapter.id).map { (id: $0, start: chapter.startMs) } }
            .sorted { $0.start < $1.start }
        guard let first = margins.first else { return nil }
        return margins.last { $0.start <= playheadMs }?.id ?? first.id
    }

    /// The thought as a Margin on the answered Margin's item, session and place. `captureId` must be new for each thought
    /// (a UUID): the week's draft ids repeat, and a repeated id would replace an earlier thought in the same session. It copies the place (anchor, target,
    /// percent), never the answered Margin's words, audio, stars or shares, and it sorts right after it in the notebook
    /// (same place, later `createdAt`). The answered Margin is not changed.
    public static func make(
        answering answered: Interjection, captureId: String, kind: InterjectionCaptureKind, audioPath: String?, text: String?,
        now: Date
    ) -> Interjection {
        let written = kind == .written
        return Interjection(
            id: ListenBackItem.thoughtIdPrefix + captureId,
            itemId: answered.itemId,
            sessionId: answered.sessionId,
            targetType: answered.targetType,
            targetId: answered.targetId,
            createdAt: max(now, answered.createdAt.addingTimeInterval(0.001)),
            roughPercent: answered.roughPercent,
            anchor: answered.anchor,
            audioPath: written ? nil : audioPath,
            audioStatus: written ? "discarded" : "saved",
            transcriptionStatus: written ? "transcribed" : "pending",
            transcript: written ? text : nil,
            cleanedTranscript: nil,
            displayText: written ? text : nil,
            status: "active",
            anchorContextStatus: answered.anchorContextStatus,
            captureKind: kind
        )
    }
}
