#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import SessionKit

/// What "Find the good parts" does with a reply that carries stops (#5475, Design "How a reply finds its item and its
/// places"). Every entry point (the sheet's Paste, Paste & go, the Library card, Your AI's Paste row, Choose a File, the
/// Quick Folder, Shortcuts, the Conversation paste) comes here: which item the stops are for, where each one lands in
/// that item's text, what the sheet's Preview and Manage show, and how the set is stored.
///
/// A set of stops is one `ImportedCommentaryLayer` per item and contributor, marked by its digest prefix
/// (`ImportedCommentaryLayer.isStopLayer`), holding one silent written Margin per stop. No new table, column or packet
/// field. Placement runs the packet import's quote resolver (`PortableArticleAnchorResolver`) over the item's text, so
/// call `preview` and `placePending` off the main actor.
public enum StopLayerPlan {
    // MARK: - Inputs

    /// A Library item a reply may be for: its id, title and the links it was added from.
    public struct Candidate: Equatable, Sendable {
        public var id: String
        public var title: String
        public var urls: [String]

        public init(id: String, title: String, urls: [String]) {
            self.id = id
            self.title = title
            self.urls = urls
        }

        /// Whether `url` is one of this item's links, compared in the form packets use.
        public func matches(url: String) -> Bool {
            guard let wanted = SharedItemIdentityBuilder.normalizedSharingURL(url) else { return false }
            return urls.contains { SharedItemIdentityBuilder.normalizedSharingURL($0) == wanted }
        }
    }

    /// The item the stops land on, with its text.
    public struct ItemText: Sendable {
        public var id: String
        public var title: String
        public var text: String
        public var chapters: [Chapter]
        /// Set for a podcast or other audio item (#5872): stops land at a time, never at a character.
        public var audio: Audio?

        public init(id: String, title: String, text: String, chapters: [Chapter], audio: Audio? = nil) {
            self.id = id
            self.title = title
            self.text = text
            self.chapters = chapters
            self.audio = audio
        }

        /// What an audio item offers for placing a stop: its transcript's timed segments (character ranges of `text`, the
        /// transcript joined as it is stored), its chapters' start times, and its length.
        public struct Audio: Equatable, Sendable {
            public struct Segment: Equatable, Sendable {
                public var startChar: Int
                public var endChar: Int
                public var startMs: Int
                public var endMs: Int

                public init(startChar: Int, endChar: Int, startMs: Int, endMs: Int) {
                    self.startChar = startChar
                    self.endChar = endChar
                    self.startMs = startMs
                    self.endMs = endMs
                }
            }

            public struct ChapterStart: Equatable, Sendable {
                public var title: String
                public var startMs: Int

                public init(title: String, startMs: Int) {
                    self.title = title
                    self.startMs = startMs
                }
            }

            public var segments: [Segment]
            public var chapters: [ChapterStart]
            public var durationMs: Int?

            public init(segments: [Segment], chapters: [ChapterStart], durationMs: Int?) {
                self.segments = segments
                self.chapters = chapters
                self.durationMs = durationMs
            }

            /// Whether the transcript can turn a character into a time: more than one segment, each with its characters.
            /// A plain-text transcript is stored as one segment spanning the whole episode, which can't (Default 2).
            public var isTimed: Bool { segments.count > 1 }

            /// The time of character `offset`, interpolated inside its segment. Nil when no segment holds it.
            public func mediaTimeMs(atChar offset: Int) -> Int? {
                guard isTimed, let segment = segments.last(where: { $0.startChar <= offset }), offset <= segment.endChar
                else { return nil }
                let span = max(1, segment.endChar - segment.startChar)
                let fraction = Double(offset - segment.startChar) / Double(span)
                return segment.startMs + Int((Double(max(0, segment.endMs - segment.startMs)) * fraction).rounded())
            }

            /// The start of the chapter titled `title` (case, accents and spacing ignored), when exactly one has it.
            public func chapterStartMs(_ title: String) -> Int? {
                let key = StopLayerReply.titleKey(title)
                guard !key.isEmpty else { return nil }
                let found = chapters.filter { StopLayerReply.titleKey($0.title) == key }
                return found.count == 1 ? found[0].startMs : nil
            }

            /// The transcript's words, each timed at its first character (interpolated inside its segment), in time
            /// order: what `QuoteHeardMatch` reads, as it reads the words the phone hears.
            public func heardWords(of text: String) -> [QuoteHeardMatch.Word] {
                guard isTimed else { return [] }
                let characters = Array(text)
                var words: [QuoteHeardMatch.Word] = []
                for segment in segments.sorted(by: { $0.startMs < $1.startMs }) {
                    let lower = max(0, min(segment.startChar, characters.count))
                    let upper = max(lower, min(segment.endChar, characters.count))
                    var index = lower
                    while index < upper {
                        guard !characters[index].isWhitespace else {
                            index += 1
                            continue
                        }
                        let start = index
                        while index < upper, !characters[index].isWhitespace { index += 1 }
                        let span = max(1, segment.endChar - segment.startChar)
                        let fraction = Double(start - segment.startChar) / Double(span)
                        let ms = segment.startMs + Int((Double(max(0, segment.endMs - segment.startMs)) * fraction).rounded())
                        words.append(QuoteHeardMatch.Word(String(characters[start..<index]), startMs: ms))
                    }
                }
                return words
            }

            /// `heardWords(of:)` split into the matcher's tokens: build once per item and pass to each stop's placing.
            public func heardTokens(of text: String) -> QuoteHeardMatch.HeardTokens {
                QuoteHeardMatch.HeardTokens(heardWords(of: text))
            }

            func clamped(_ ms: Int) -> Int {
                guard let durationMs, durationMs > 0 else { return max(0, ms) }
                return min(max(0, ms), durationMs)
            }
        }
    }

    // MARK: - Which item

    public enum SheetPaste: Equatable, Sendable {
        /// The stops for the sheet's item.
        case stops(StopLayerReply, StopLayerReply.Entry)
        /// Nothing to preview; the words go in the sheet's ochre box.
        case refused(String)
    }

    public static let nothingCopiedMessage = "Nothing was copied. Copy your AI's reply, then tap Paste again."
    public static let noStopsMessage = "That copy has no stops in it. In the chat, copy the code block your AI wrote, then tap Paste again."
    public static let severalArticlesMessage = "That reply has stops for more than one article. Use Paste & go on the Library's + to add them."
    public static let unknownItemMessage = "Couldn't tell which article those stops are for."

    public static func otherItemMessage(title: String) -> String {
        "Those stops are for \u{201C}\(title)\u{201D}, not this article. Use Paste & go on the Library's + to add them there."
    }

    /// What the sheet's Paste makes of the copied text, for `item`. `library` is every Library item, so stops for another
    /// one are named. Reads JSON: call it off the main actor for a long reply.
    public static func readSheetPaste(_ text: String?, item: Candidate, library: [Candidate]) -> SheetPaste {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .refused(nothingCopiedMessage) }
        if AssistantSetupPrompt.isPrompt(text) { return .refused(LinkListArrivalPlan.assistantPromptMessage) }
        switch LinkListText.readPaste(text) {
        case .rejected(let message): return .refused(message)
        case .notALinkList: return .refused(noStopsMessage)
        case .linkList(let list):
            guard let reply = list.stopReply, reply.entries.contains(where: { !$0.stops.isEmpty || !$0.dropped.isEmpty }) else {
                return .refused(noStopsMessage)
            }
            return sheetEntry(reply, item: item, library: library)
        }
    }

    /// The entry of `reply` that is for the sheet's `item`: the entry whose link is the item's wins; otherwise a single
    /// entry with stops is taken as the item's, unless its link or title names another Library item. A link-less entry
    /// with the item's own title is the item's even when another copy has that title too.
    public static func sheetEntry(_ reply: StopLayerReply, item: Candidate, library: [Candidate]) -> SheetPaste {
        if let own = reply.entries.first(where: { entry in entry.url.map(item.matches) ?? false }) {
            return .stops(reply, own)
        }
        let withStops = reply.entries.filter { !$0.stops.isEmpty || !$0.dropped.isEmpty }
        guard withStops.count == 1, let only = withStops.first else {
            return .refused(severalArticlesMessage)
        }
        if only.url == nil, let title = only.title {
            let key = StopLayerReply.titleKey(title)
            if !key.isEmpty, titleKeys(item.title).contains(key) { return .stops(reply, only) }
        }
        if let other = matchItem(only, in: library.filter { $0.id != item.id }) {
            return .refused(otherItemMessage(title: other.title))
        }
        return .stops(reply, only)
    }

    /// An item's title as a reply may say it: as saved, or as the prompt wrote it (`AIBriefLink.name`).
    private static func titleKeys(_ title: String) -> [String] {
        [StopLayerReply.titleKey(title), StopLayerReply.titleKey(AIBriefLink.name(title))]
    }

    /// The Library item an entry's stops are for, away from the sheet: by link (the form packets use), else, for an entry
    /// with no link, by title (`StopLayerReply.titleKey`) when exactly one item has it, or, when none has it, when exactly
    /// one item's title is the entry's before a subtitle (the AI added one) or, for an entry with no subtitle, is the
    /// entry's title followed by one (the AI dropped it).
    public static func matchItem(_ entry: StopLayerReply.Entry, in library: [Candidate]) -> Candidate? {
        if let url = entry.url {
            return library.first { $0.matches(url: url) }
        }
        guard let title = entry.title else { return nil }
        let key = StopLayerReply.titleKey(title)
        guard !key.isEmpty else { return nil }
        let keyed = library.map { (candidate: $0, key: StopLayerReply.titleKey($0.title)) }
        let found = keyed.filter { $0.key == key || titleKeys($0.candidate.title).contains(key) }
        if !found.isEmpty { return found.count == 1 ? found[0].candidate : nil }
        if let main = StopLayerReply.mainTitleKey(key) {
            let byWhole = keyed.filter { $0.key == main }
            return byWhole.count == 1 ? byWhole[0].candidate : nil
        }
        let byMain = keyed.filter { StopLayerReply.mainTitleKey($0.key) == key }
        return byMain.count == 1 ? byMain[0].candidate : nil
    }

    // MARK: - Where each stop lands

    public enum Placement: Equatable, Sendable {
        /// At this character, the start of the passage.
        case placed(Int)
        /// In an audio item, at this time: always "About here" (#5872, Default 1), because neither a publisher's
        /// transcript nor the AI's guess was checked against the listener's own copy.
        case placedAt(ms: Int)
        case ambiguous
        case notFound
        /// The item's text isn't on the phone yet (the brief path).
        case pending

        public var isPlaced: Bool {
            switch self {
            case .placed, .placedAt: true
            case .ambiguous, .notFound, .pending: false
            }
        }
    }

    public static let ambiguousReason = "Not added. It matches more than one place."
    public static let notFoundReason = "Not added. Its words aren't in this article."
    /// An audio stop with no timed transcript holding its words, no time and no chapter to go by.
    public static let notPlaceableInAudioReason = "Not added. Its words aren't in a transcript, and it came with no time."
    public static let pendingReason = "Waiting for the article's text"

    /// Places each quote in `text` with the packet import's resolver. One letter index serves every quote.
    public static func place(_ stops: [StopLayerReply.Stop], in text: String) -> [ImportedAnchorResolution] {
        stops.map { resolve($0.quote, in: text) }
    }

    /// Places each stop in `item`: by quote in its text, or, for an audio item, at a time (`resolveInAudio`).
    public static func place(_ stops: [StopLayerReply.Stop], in item: ItemText) -> [ImportedAnchorResolution] {
        guard let audio = item.audio else { return place(stops, in: item.text) }
        let heard = audio.heardTokens(of: item.text) // once per item, not once per stop
        return stops.map {
            resolveInAudio(quote: $0.quote, atMs: $0.atMs, chapter: $0.chapter, text: item.text, audio: audio, heard: heard)
        }
    }

    /// Where a stop lands in an audio item (#5872, Design "Podcasts"; #6505), in this order:
    /// 1. its quote, found once in a timed transcript by `QuoteHeardMatch`, the matcher a quote link uses on the words
    ///    the phone hears (#6376): the time those words start. A quote said twice is not placed by the transcript (it
    ///    falls to the guess, as a quote link's "About here" does); a quote too short for the matcher (under
    ///    `QuoteHeardMatch.minQuoteTokens` words) is placed only when its exact words appear once;
    /// 2. the AI's `at` guess;
    /// 3. the start of the chapter it names.
    /// Every one is approximate (`mapInterpolated` for the transcript, `timestampFallback` for a guess), so the card says
    /// "About here": a publisher's transcript times another edition, and a transcript alone was confidently wrong on
    /// 123 of 226 anchors in the 2026-11-07 benchmark (`docs/podcast-anchor-plan.md`).
    public static func resolveInAudio(
        quote: String, atMs: Int?, chapter: String?, text: String, audio: ItemText.Audio,
        heard: QuoteHeardMatch.HeardTokens? = nil
    ) -> ImportedAnchorResolution {
        if audio.isTimed, !text.isEmpty {
            switch QuoteHeardMatch.find(quote: quote, in: heard ?? audio.heardTokens(of: text)) {
            case .found(let startMs, _):
                return ImportedAnchorResolution(
                    evidenceClass: .mapInterpolated, localStartChar: nil, localMediaTimeMs: audio.clamped(startMs))
            case .tooShort:
                let found = resolve(quote, in: text)
                if case .placed(let char) = placement(found), let ms = audio.mediaTimeMs(atChar: char) {
                    return ImportedAnchorResolution(
                        evidenceClass: .mapInterpolated, localStartChar: nil, localMediaTimeMs: audio.clamped(ms))
                }
            case .ambiguous, .notHeard:
                break
            }
        }
        if let atMs {
            return ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: audio.clamped(atMs))
        }
        if let chapter, let start = audio.chapterStartMs(chapter) {
            return ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: audio.clamped(start))
        }
        return ImportedAnchorResolution(evidenceClass: .unresolved)
    }

    static func resolve(_ quote: String, in text: String) -> ImportedAnchorResolution {
        PortableArticleAnchorResolver.resolve(
            anchor: evidence(quote: quote, chapterTitle: nil), in: text, expectedExactEditionSHA256: nil,
            compactIndex: CompactLetterIndex(text), quoteStandsAlone: true)
    }

    public static func placement(_ resolution: ImportedAnchorResolution) -> Placement {
        if resolution.isAmbiguous || resolution.evidenceClass == .ambiguous { return .ambiguous }
        if resolution.localStartChar == nil, let ms = resolution.localMediaTimeMs, ms >= 0,
           resolution.evidenceClass == .mapInterpolated || resolution.evidenceClass == .timestampFallback {
            return .placedAt(ms: ms)
        }
        guard SharedMarginPlacementStatus.isPlaced(resolution), let start = resolution.localStartChar else { return .notFound }
        return .placed(start)
    }

    static func evidence(quote: String, chapterTitle: String?) -> PortableAnchorEvidence {
        PortableAnchorEvidence(anchorType: .text, exactText: quote, chapterTitle: chapterTitle)
    }

    // MARK: - Preview and Manage

    /// One placed stop as the sheet lists it.
    public struct Row: Equatable, Sendable, Identifiable {
        /// 1-based, in article order.
        public var number: Int
        public var note: String
        public var quote: String
        /// Character offset of the passage's start.
        public var offset: Int
        public var chapterTitle: String?
        /// Where it sits, 0...1, for the strip.
        public var fraction: Double
        /// In an audio item, the stop's time; `offset` is then 0. Such a stop is "About here" (#5872).
        public var mediaTimeMs: Int?
        /// The AI says the listener has heard this before (#5872).
        public var heard: Bool = false
        /// The AI says the source's useful part ends here (#6468).
        public var end: Bool = false
        /// The question this stop asks, when it is one of an assistant's decisions (#6345).
        public var decision: StopDecision? = nil
        public var id: Int { number }

        /// Minutes in at 1×: the time, or the offset ÷ `ListeningTimeEstimator.defaultCharactersPerSecond`.
        public var minutesIn: Int {
            if let mediaTimeMs { return max(0, mediaTimeMs) / 60_000 }
            return StopLayerPlan.minutesIn(offset: offset)
        }

        /// "5 min in · Summary", "About 12 min in" for an audio stop, "Good part ends here · 31 min in" for an end mark.
        public var footnote: String {
            let time = mediaTimeMs == nil ? "\(minutesIn) min in" : "About \(minutesIn) min in"
            let line = (chapterTitle?.isEmpty ?? true) ? time : "\(time) · \(chapterTitle ?? "")"
            return end ? "\(CollectionStopTrail.endTag) · \(line)" : line
        }

        /// "Stop 1, 5 minutes in, Summary. The one-paragraph claim the whole review defends."
        public var accessibilityLabel: String {
            let minutes = (mediaTimeMs == nil ? "" : "about ") + (minutesIn == 1 ? "1 minute in" : "\(minutesIn) minutes in")
            let chapter = chapterTitle.map { ", \($0)" } ?? ""
            let tag = end ? ". \(CollectionStopTrail.endTag)" : ""
            return "Stop \(number), \(minutes)\(chapter)\(tag). \(note)"
        }
    }

    /// A stop that isn't placed, and why.
    public struct Unplaced: Equatable, Sendable, Identifiable {
        public var number: Int
        public var note: String?
        public var reason: String
        public var id: Int { number }
    }

    public enum Variant: Equatable, Sendable {
        case new
        /// A live set from the same contributor is on the item; Add replaces it.
        case replacing(count: Int, layerId: String)
        /// The same set is live and on.
        case alreadyThere(layerId: String)
        /// The same set was removed or switched off; Add brings it back.
        case restore(layerId: String)
    }

    public struct Preview: Equatable, Sendable {
        public var itemId: String
        public var reply: StopLayerReply
        public var entry: StopLayerReply.Entry
        public var digest: String
        public var rows: [Row]
        public var unplaced: [Unplaced]
        public var variant: Variant
        /// The resolution for each kept stop, in the entry's order.
        public var resolutions: [ImportedAnchorResolution]
        public var editionSHA256: String

        public var contributorName: String { reply.contributorName }
        public var nothingFound: Bool { rows.isEmpty }

        /// "5 stops from Claude", "Already added", "None of the passages were found".
        public var title: String {
            if nothingFound { return "None of the passages were found" }
            if case .alreadyThere = variant { return "Already added" }
            return StopLayerPlan.setTitle(count: rows.count, contributor: contributorName, decisions: rows.filter { $0.decision != nil }.count)
        }

        /// "Add 5 stops": the count leaves out the ones not found.
        public var addTitle: String { rows.count == 1 ? "Add 1 stop" : "Add \(rows.count) stops" }

        /// "Replaces the 4 stops from Claude.", or nil.
        public var replacingLine: String? {
            guard case .replacing(let count, _) = variant else { return nil }
            return "Replaces the \(count == 1 ? "stop" : "\(count) stops") from \(contributorName)."
        }

        /// What the listener told their AI about reading the stops (#6476), above Add: "Claude's notes are read aloud
        /// when you reach them." or "Claude's notes show with a tone when you reach them.". Nil when the reply doesn't say
        /// (the set follows the item's Autoplay), or when there is nothing to add.
        public var readingLine: String? {
            guard hasStopsToAdd, let readAloud = reply.readAloud else { return nil }
            return StopLayerPlan.readingLine(readAloud: readAloud, contributor: contributorName)
        }

        /// "5 stops added. Skim forward goes to the next one."
        public var addedAnnouncement: String {
            "\(rows.count == 1 ? "1 stop" : "\(rows.count) stops") added. Skim forward goes to the next one."
        }

        /// False when Add would store nothing new: no passage was found, or the same set is already on (#6373).
        public var hasStopsToAdd: Bool {
            if nothingFound { return false }
            if case .alreadyThere = variant { return false }
            return true
        }

        /// Your AI's result line and Last list (#6373) once a pasted reply opened this preview for `itemTitle`, before Add:
        /// "3 stops from Claude for “Title”, ready to add.", or what the preview itself says when there is nothing to add.
        /// Never "Nothing was added from that list.": the list was read and its preview is up.
        public func reviewSummary(itemTitle: String) -> String {
            let title = StopLayerPlan.quotedTitle(itemTitle)
            if nothingFound { return "None of the passages were found in \(title)." }
            if !hasStopsToAdd { return "These stops are already on \(title)." }
            return "\(StopLayerPlan.setTitle(count: rows.count, contributor: contributorName)) for \(title), ready to add."
        }

        /// Your AI's Last list when the listener closed this preview with Not now (#6373):
        /// "Not added: 3 stops from Claude for “Title”."
        public func declinedSummary(itemTitle: String) -> String {
            "Not added: \(StopLayerPlan.setTitle(count: rows.count, contributor: contributorName)) for \(StopLayerPlan.quotedTitle(itemTitle))."
        }

        /// Your AI's result line and Last list once Add stored this preview's stops on `itemTitle` (#6373):
        /// "3 stops added to “Title”."
        public func addedSummary(itemTitle: String) -> String {
            "\(rows.count == 1 ? "1 stop" : "\(rows.count) stops") added to \(StopLayerPlan.quotedTitle(itemTitle))."
        }
    }

    /// "Claude's notes are read aloud when you reach them.", "Your AI's notes show with a tone when you reach them."
    public static func readingLine(readAloud: Bool, contributor: String) -> String {
        let owner = contributor == "your AI" ? "Your AI's" : contributor == "a friend" ? "Your friend's" : "\(contributor)'s"
        return readAloud ? "\(owner) notes are read aloud when you reach them." : "\(owner) notes show with a tone when you reach them."
    }

    public static func setTitle(count: Int, contributor: String, decisions: Int = 0) -> String {
        let questions = min(max(0, decisions), count)
        let plain = count - questions
        let decisionWords = questions == 1 ? "1 decision" : "\(questions) decisions"
        let stopWords = plain == 1 ? "1 stop" : "\(plain) stops"
        if questions == 0 { return "\(stopWords) from \(contributor)" }
        if plain == 0 { return "\(decisionWords) from \(contributor)" }
        return "\(stopWords), \(decisionWords) from \(contributor)"
    }

    /// A stored set's title, on its item-screen card and in Manage: the stops placed in the item's text, or every stop
    /// while the set waits for that text (a brief's stops for an article not fetched yet), which is not "0 stops".
    public static func setTitle(layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection]) -> String {
        let counted = layer.sourceResolutionStatus == .pending ? records : records.filter { placement($0.resolution).isPlaced }
        return setTitle(count: counted.count, contributor: layer.stopContributorName, decisions: counted.filter { $0.decision != nil }.count)
    }

    public static func minutesIn(offset: Int) -> Int {
        Int((Double(max(0, offset)) / ListeningTimeEstimator.defaultCharactersPerSecond / 60).rounded(.down))
    }

    /// The digest that names one set: the prefix for its maker, then the SHA-256 of the item, `by` and the sorted
    /// (quote, note) pairs. The same set pasted twice is the same layer.
    public static func digest(itemId: String, reply: StopLayerReply, entry: StopLayerReply.Entry) -> String {
        // A decision's id, choices and default are part of the set (#6345): the same questions asked with new choices are
        // a new set. An end mark (#6468) is part of what the set says too. A plain stop adds nothing, so a set stored
        // before either keeps its digest.
        let pairs = entry.stops.map { stop -> String in
            let question = stop.decision.map {
                "\u{1F}\($0.id)\u{1F}\($0.options.joined(separator: "\u{1D}"))\u{1F}\($0.defaultOption ?? "")"
            } ?? ""
            return "\(stop.quote)\u{1F}\(stop.note)" + (stop.end ? "\u{1F}end" : "") + question
        }.sorted()
        let text = ([itemId, reply.by ?? ""] + pairs).joined(separator: "\u{1E}")
        let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return ImportedCommentaryLayer.stopLayerDigestPrefix(reply.madeBy) + hash
    }

    /// What the sheet shows for `entry` on `item`. `existing` is the item's stop layers with their stops (other layers are
    /// ignored). Resolves every quote: call it off the main actor.
    public static func preview(
        reply: StopLayerReply,
        entry: StopLayerReply.Entry,
        item: ItemText,
        existing: [(layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection])]
    ) -> Preview {
        let resolutions = place(entry.stops, in: item)
        let (rows, unplaced) = listed(
            stops: zip(entry.stops, resolutions).map { ($0.quote, $0.note, placement($1), $0.heard, $0.end, $0.decision) },
            dropped: entry.dropped, item: item)
        let digest = digest(itemId: item.id, reply: reply, entry: entry)
        let stopLayers = existing.filter { $0.layer.isStopLayer && $0.layer.itemId == item.id }
        let variant: Variant
        if let same = stopLayers.first(where: { $0.layer.packageDigest == digest }) {
            variant = same.layer.isLiveStopLayer ? .alreadyThere(layerId: same.layer.id) : .restore(layerId: same.layer.id)
        } else if let old = stopLayers.first(where: { $0.layer.isLiveStopLayer && sameContributor($0.layer, reply) }) {
            variant = .replacing(count: old.records.filter { placement($0.resolution).isPlaced }.count, layerId: old.layer.id)
        } else {
            variant = .new
        }
        return Preview(
            itemId: item.id, reply: reply, entry: entry, digest: digest, rows: rows, unplaced: unplaced, variant: variant,
            resolutions: resolutions, editionSHA256: PortableArticleAnchorResolver.exactEditionSHA256(item.text))
    }

    /// Manage: the stored set, read-only. `item` is nil when the item's text isn't on the phone.
    public struct Managed: Equatable, Sendable {
        public var layerId: String
        public var title: String
        public var rows: [Row]
        public var unplaced: [Unplaced]
        /// Whether any stop of the set asks something (#6345), placed or not. Known when the sheet opens, so the sheet lays
        /// out Send answers and Remove from the first frame, never when the answers finish loading (audit 1 on b687538).
        public var hasDecisions: Bool = false
        /// Whom the answers go back to: "Send answers to Claude" (`DecisionAnswers.askerName`).
        public var asker: String = ""
    }

    public static func managed(layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection], item: ItemText?) -> Managed {
        let ordered = records.sorted { stopNumber($0) < stopNumber($1) }
        let pending = layer.sourceResolutionStatus == .pending
        let stops = ordered.map { record -> (String, String, Placement, Bool, Bool, StopDecision?) in
            let unplacedYet = record.resolution.localStartChar == nil && record.resolution.localMediaTimeMs == nil
            let state = pending && unplacedYet ? .pending : placement(record.resolution)
            return (record.anchorEvidence.exactText ?? "", record.approvedTranscript, state, record.isHeardStop, record.isEndStop,
                    record.decision)
        }
        let (rows, unplaced) = listed(
            stops: stops, dropped: [],
            item: item ?? ItemText(id: layer.itemId ?? "", title: "", text: "", chapters: []))
        return Managed(
            layerId: layer.id, title: setTitle(layer: layer, records: records), rows: rows, unplaced: unplaced,
            hasDecisions: records.contains { $0.decision != nil }, asker: DecisionAnswers.askerName(layer))
    }

    private static func listed(
        stops: [(quote: String, note: String, placement: Placement, heard: Bool, end: Bool, decision: StopDecision?)],
        dropped: [StopLayerReply.DroppedStop], item: ItemText
    ) -> ([Row], [Unplaced]) {
        let length = max(1, item.text.count)
        let duration = max(1, item.audio?.durationMs ?? 0)
        var placed: [(offset: Int, ms: Int?, quote: String, note: String, heard: Bool, end: Bool, decision: StopDecision?)] = []
        var unplaced: [Unplaced] = []
        for stop in stops {
            switch stop.placement {
            case .placed(let offset): placed.append((offset, nil, stop.quote, stop.note, stop.heard, stop.end, stop.decision))
            case .placedAt(let ms): placed.append((0, ms, stop.quote, stop.note, stop.heard, stop.end, stop.decision))
            case .ambiguous: unplaced.append(Unplaced(number: unplaced.count + 1, note: stop.note, reason: ambiguousReason))
            case .notFound:
                unplaced.append(Unplaced(
                    number: unplaced.count + 1, note: stop.note,
                    reason: item.audio == nil ? notFoundReason : notPlaceableInAudioReason))
            case .pending: unplaced.append(Unplaced(number: unplaced.count + 1, note: stop.note, reason: pendingReason))
            }
        }
        for drop in dropped {
            unplaced.append(Unplaced(number: unplaced.count + 1, note: drop.note, reason: drop.reason))
        }
        let rows = placed.sorted { ($0.ms ?? $0.offset, $0.offset) < ($1.ms ?? $1.offset, $1.offset) }.enumerated().map { index, stop in
            if let ms = stop.ms {
                return Row(number: index + 1, note: stop.note, quote: stop.quote, offset: 0,
                           chapterTitle: item.audio?.chapters.last { $0.startMs <= ms }?.title,
                           fraction: min(1, Double(ms) / Double(duration)), mediaTimeMs: ms,
                           heard: stop.heard, end: stop.end, decision: stop.decision)
            }
            return Row(number: index + 1, note: stop.note, quote: stop.quote, offset: stop.offset,
                       chapterTitle: chapter(containing: stop.offset, in: item.chapters)?.title,
                       fraction: min(1, Double(stop.offset) / Double(length)), heard: stop.heard, end: stop.end, decision: stop.decision)
        }
        return (rows, unplaced)
    }

    /// The chapter that holds `offset`: the last one starting at or before it.
    public static func chapter(containing offset: Int, in chapters: [Chapter]) -> Chapter? {
        chapters.sorted { $0.startChar < $1.startChar }.last { $0.startChar <= offset }
    }

    /// Whether `layer` is the stop set `reply`'s contributor already has on the item. A quote link's kept notes
    /// (`QuoteLinkStops.isTimePlaced`, #6376) are their own set: they share the AI's maker and `by`, but a list's stops
    /// must neither be skipped because of them nor replace them.
    private static func sameContributor(_ layer: ImportedCommentaryLayer, _ reply: StopLayerReply) -> Bool {
        // A podcast taster's set (#6491) is the app's own: a pasted list "by Spoken Margins" never replaces it.
        !PodcastTasterStops.isTimePlaced(layer) && !QuoteLinkStops.isTimePlaced(layer)
            && layer.stopMaker == reply.madeBy && (layer.displayLabel ?? "") == (reply.by ?? "")
    }

    static func stopNumber(_ record: ImportedCommentaryInterjection) -> Int {
        Int(record.packageScopedId.split(separator: "-").last ?? "") ?? .max
    }

    // MARK: - Storing

    /// The layer and stops a preview stores, as a new layer with id `layerId`.
    public static func records(
        for preview: Preview, layerId: String, identity: SharedItemIdentity, now: Date
    ) -> (layer: ImportedCommentaryLayer, stops: [ImportedCommentaryInterjection]) {
        let layer = ImportedCommentaryLayer(
            id: layerId, itemId: preview.itemId, packageDigest: preview.digest, packageId: preview.digest,
            itemIdentity: identity, displayLabel: preview.reply.by, importedAt: now,
            integrityStatus: .integrityCheckedUnsigned,
            sourceResolutionStatus: preview.nothingFound ? .unavailable : .resolved,
            isEnabled: true, revealMode: preview.reply.revealMode, resolvedRecipientEditionSHA256: preview.editionSHA256)
        let stops = zip(preview.entry.stops, preview.resolutions).enumerated().map { index, pair in
            stopRecord(layerId: layerId, number: index + 1, stop: pair.0, resolution: pair.1, now: now)
        }
        return (layer, stops)
    }

    static func stopRecord(
        layerId: String, number: Int, stop: StopLayerReply.Stop, resolution: ImportedAnchorResolution, now: Date
    ) -> ImportedCommentaryInterjection {
        let mark = stop.end ? ImportedCommentaryInterjection.endStopPrefix : (stop.heard ? ImportedCommentaryInterjection.heardStopPrefix : "")
        let scoped = mark + "stop-\(number)"
        // The AI's time and chapter ride on the stored anchor, so a later placement (a transcript that came in) has them.
        let anchor = PortableAnchorEvidence(
            anchorType: .text, exactText: stop.quote, mediaTimeMs: stop.atMs, chapterTitle: stop.chapter)
        var record = ImportedCommentaryInterjection(
            id: "\(layerId):\(scoped)", layerId: layerId, packageScopedId: scoped, createdAt: now,
            anchorEvidence: anchor, approvedTranscript: stop.note,
            audioPath: nil, resolution: resolution,
            // Never "new" anywhere: the listener asked for these.
            firstHeardAt: now,
            // Silent: `readAloudChoice` and `SharedMarginAudio.canOffer` are false, so Skim goes to it and plays on.
            senderReadAloud: false)
        record.decision = stop.decision
        return record
    }

    public enum AddResult: Equatable, Sendable {
        case added(layerId: String)
        case restored(layerId: String)
        case alreadyThere(layerId: String)
    }

    /// Stores a preview's set (Add). A set from the same contributor that is live on the item is removed (it is replaced);
    /// the same set removed earlier comes back; the same set twice is one layer.
    @discardableResult
    public static func add(
        _ preview: Preview, identity: SharedItemIdentity, store: ListeningSessionRepository, now: Date,
        newLayerId: String = "stops-" + UUID().uuidString.lowercased()
    ) throws -> AddResult {
        if var same = try store.loadImportedCommentaryLayer(packageDigest: preview.digest) {
            if same.isLiveStopLayer { return .alreadyThere(layerId: same.id) }
            same.deletedAt = nil
            same.isEnabled = true
            // The listener's latest word to their AI on reading wins; a reply that says nothing keeps the set's own.
            if let mode = preview.reply.revealMode { same.revealMode = mode }
            try store.saveImportedCommentaryLayer(same)
            try removeOthers(of: preview, keeping: same.id, store: store, now: now)
            return .restored(layerId: same.id)
        }
        let made = records(for: preview, layerId: newLayerId, identity: identity, now: now)
        switch try store.importCommentaryLayer(made.layer, interjections: made.stops) {
        case .duplicate(let existing): return .alreadyThere(layerId: existing)
        case .imported(let layerId, _):
            try removeOthers(of: preview, keeping: layerId, store: store, now: now)
            return .added(layerId: layerId)
        }
    }

    private static func removeOthers(of preview: Preview, keeping layerId: String, store: ListeningSessionRepository, now: Date) throws {
        for var layer in try store.loadImportedCommentaryLayers(itemId: preview.itemId)
        where layer.id != layerId && layer.isLiveStopLayer && sameContributor(layer, preview.reply) {
            layer.deletedAt = now
            try store.saveImportedCommentaryLayer(layer)
        }
    }

    /// Manage's Remove: the set leaves Skim, the ticks and the lists. Undo is `restore`.
    public static func remove(layerId: String, store: ListeningSessionRepository, now: Date) throws {
        guard var layer = try store.loadImportedCommentaryLayer(id: layerId), layer.isStopLayer else { return }
        layer.deletedAt = now
        try store.saveImportedCommentaryLayer(layer)
    }

    public static func restore(layerId: String, store: ListeningSessionRepository) throws {
        guard var layer = try store.loadImportedCommentaryLayer(id: layerId), layer.isStopLayer else { return }
        layer.deletedAt = nil
        layer.isEnabled = true
        try store.saveImportedCommentaryLayer(layer)
    }

    // MARK: - The brief path: stops that wait for their text

    /// Stores `entry`'s stops on `itemId` as a set waiting for the text (Design "Waiting for text"). A contributor who
    /// already has a live set on the item keeps it: the new one is skipped, never silently replaced, unless the new one holds
    /// decisions (#6345): a new round of questions replaces the last set, which is removed (restorable) once the new one is in.
    /// False when skipped.
    @discardableResult
    public static func attachPending(
        reply: StopLayerReply, entry: StopLayerReply.Entry, itemId: String, identity: SharedItemIdentity,
        store: ListeningSessionRepository, now: Date, newLayerId: String = "stops-" + UUID().uuidString.lowercased()
    ) throws -> Bool {
        guard !entry.stops.isEmpty else { return false }
        let digest = digest(itemId: itemId, reply: reply, entry: entry)
        if try store.loadImportedCommentaryLayer(packageDigest: digest) != nil { return false }
        let existing = try store.loadImportedCommentaryLayers(itemId: itemId)
        let earlier = existing.filter { $0.isLiveStopLayer && sameContributor($0, reply) }
        // An assistant's next round of decisions replaces its last set on the item (#6345, Design "Format"): answers
        // carry over by the decision's id. Plain stops keep today's rule: the set already there stays.
        let asksSomething = entry.stops.contains { $0.decision != nil }
        guard earlier.isEmpty || asksSomething else { return false }
        let layer = ImportedCommentaryLayer(
            id: newLayerId, itemId: itemId, packageDigest: digest, packageId: digest, itemIdentity: identity,
            displayLabel: reply.by, importedAt: now, integrityStatus: .integrityCheckedUnsigned,
            sourceResolutionStatus: .pending, isEnabled: true, revealMode: reply.revealMode)
        let stops = entry.stops.enumerated().map { index, stop in
            stopRecord(layerId: newLayerId, number: index + 1, stop: stop, resolution: ImportedAnchorResolution(evidenceClass: .unresolved), now: now)
        }
        guard case .imported = try store.importCommentaryLayer(layer, interjections: stops) else { return false }
        for var old in earlier {
            old.deletedAt = now
            try store.saveImportedCommentaryLayer(old)
        }
        return true
    }

    /// Whether a stored set needs placing against `textEditionSHA256` (the item's text now): it is waiting for its text,
    /// or it was placed on another edition of the text.
    public static func needsPlacement(_ layer: ImportedCommentaryLayer, textEditionSHA256: String?) -> Bool {
        // A podcast taster's stop (#6491) and a quote link's kept notes (#6376) are placed by time in the audio: a
        // transcript that later becomes the item's text must not re-place them by characters, which would drop their time.
        guard layer.isStopLayer, layer.deletedAt == nil, !PodcastTasterStops.isTimePlaced(layer), !QuoteLinkStops.isTimePlaced(layer),
              let textEditionSHA256 else { return false }
        if layer.sourceResolutionStatus == .pending { return true }
        return layer.resolvedRecipientEditionSHA256 != textEditionSHA256
    }

    /// Places (or re-places) a stored set's stops in `item`'s text. Every stop still unplaced afterwards is "not found".
    /// Returns the layer and stops to save. Call it off the main actor.
    public static func placePending(
        layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection], item: ItemText
    ) -> (layer: ImportedCommentaryLayer, stops: [ImportedCommentaryInterjection]) {
        var placedAny = false
        let heard = item.audio.map { $0.heardTokens(of: item.text) } // once per item, not once per stop
        let stops = records.map { record -> ImportedCommentaryInterjection in
            var copy = record
            let quote = record.anchorEvidence.exactText ?? ""
            if StopHearing.isHeard(copy.resolution) {
                // Heard in the listener's own copy (#6505): a transcript or a guess doesn't move it.
            } else if let audio = item.audio {
                copy.resolution = resolveInAudio(
                    quote: quote, atMs: record.anchorEvidence.mediaTimeMs, chapter: record.anchorEvidence.chapterTitle,
                    text: item.text, audio: audio, heard: heard)
            } else {
                copy.resolution = resolve(quote, in: item.text)
            }
            if placement(copy.resolution).isPlaced { placedAny = true }
            return copy
        }
        var updated = layer
        updated.sourceResolutionStatus = placedAny ? .resolved : .unavailable
        updated.resolvedRecipientEditionSHA256 = PortableArticleAnchorResolver.exactEditionSHA256(item.text)
        return (updated, stops)
    }

    /// Places every waiting or stale set of `itemId` in `item`'s text and saves it. Returns how many sets changed.
    @discardableResult
    public static func placePending(itemId: String, item: ItemText, store: ListeningSessionRepository) throws -> Int {
        let edition = PortableArticleAnchorResolver.exactEditionSHA256(item.text)
        var changed = 0
        for layer in try store.loadImportedCommentaryLayers(itemId: itemId) where needsPlacement(layer, textEditionSHA256: edition) {
            let placed = placePending(layer: layer, records: try store.loadImportedCommentaryInterjections(layerId: layer.id), item: item)
            // An episode with no timed transcript where no stop had a time or a known chapter: the set keeps waiting for a
            // transcript (Design "Device conditions", #5872) instead of being saved as not found. A transcript changes the
            // text, so the next pass places it.
            if let audio = item.audio, !audio.isTimed, placed.layer.sourceResolutionStatus != .resolved { continue }
            // A stop heard while this pass ran (#6505) keeps its heard time.
            let heardMeanwhile = Set(try store.loadImportedCommentaryInterjections(layerId: layer.id)
                .filter { StopHearing.isHeard($0.resolution) }.map(\.id))
            for stop in placed.stops where !heardMeanwhile.contains(stop.id) {
                try store.saveImportedCommentaryInterjection(stop)
            }
            // Only the placement fields: a Remove or Undo saved while this ran keeps its deletedAt and switch.
            guard var fresh = try store.loadImportedCommentaryLayer(id: layer.id) else { continue }
            fresh.sourceResolutionStatus = placed.layer.sourceResolutionStatus
            fresh.resolvedRecipientEditionSHA256 = placed.layer.resolvedRecipientEditionSHA256
            try store.saveImportedCommentaryLayer(fresh)
            changed += 1
        }
        return changed
    }

    // MARK: - Arrivals and launch

    /// The candidates a reply's entries are matched against: each live Library item, by its links.
    public static func candidates(from summaries: [LibraryItemSummary]) -> [Candidate] {
        summaries.filter { $0.deletedAt == nil }.map {
            Candidate(id: $0.id, title: $0.title, urls: [$0.externalReference, $0.sourceURL].compactMap { $0 })
        }
    }

    /// The candidates when the caller has already found the item the reply is for (a taster, #6919): that item alone,
    /// known by the reply's own links too, so an address saved another way (`http`, "www.", tracking) still gets its
    /// stop, and a second item with the same address never takes it. With no `onItem`, every candidate.
    public static func candidates(from summaries: [LibraryItemSummary], reply: StopLayerReply, onItem: String?) -> [Candidate] {
        let all = candidates(from: summaries)
        guard let onItem else { return all }
        return all.filter { $0.id == onItem }.map {
            Candidate(id: $0.id, title: $0.title, urls: $0.urls + reply.entries.compactMap(\.url))
        }
    }

    /// The stops a link list's arrival attached, per item: each entry's stops go on the Library item its link (or, with
    /// no link, its title) names, waiting for the text, and are placed at once when the text is already on the phone.
    /// An entry whose item isn't found is left out. Runs the resolver: call it off the main actor.
    /// - Parameters:
    ///   - identity: the item's local identity, nil when it can't be read.
    ///   - text: the item's text, nil while it isn't on the phone.
    public static func attachArrival(
        reply: StopLayerReply, library: [Candidate], identity: (String) -> SharedItemIdentity?, text: (String) -> ItemText?,
        store: ListeningSessionRepository, now: Date
    ) throws -> [(title: String, count: Int)] {
        var attached: [(title: String, count: Int)] = []
        for entry in reply.entries where !entry.stops.isEmpty {
            guard let item = matchItem(entry, in: library), let itemIdentity = identity(item.id) else { continue }
            guard try attachPending(reply: reply, entry: entry, itemId: item.id, identity: itemIdentity, store: store, now: now) else { continue }
            if let itemText = text(item.id), !itemText.text.isEmpty || itemText.audio != nil {
                try placePending(itemId: item.id, item: itemText, store: store)
            }
            attached.append((item.title, entry.stops.count))
        }
        return attached
    }

    /// At launch: every stop layer still waiting for its text, or placed on an older edition, is placed in its item's
    /// text now. Returns the ids of the items whose stops changed. Call it off the main actor.
    @discardableResult
    public static func placeAllPending(
        layers: [ImportedCommentaryLayer], text: (String) -> ItemText?, store: ListeningSessionRepository
    ) throws -> [String] {
        let itemIds = Set(layers.filter { $0.isStopLayer && $0.deletedAt == nil }.compactMap(\.itemId))
        var changed: [String] = []
        for itemId in itemIds.sorted() {
            guard let item = text(itemId), !item.text.isEmpty || item.audio != nil else { continue }
            if try placePending(itemId: itemId, item: item, store: store) > 0 { changed.append(itemId) }
        }
        return changed
    }

    // MARK: - Reading the store

    /// The item's text and chapters as the plan reads them, nil when its text isn't on the phone. Off the main actor.
    public static func itemText<Store: ItemRepository & MediaRepository>(id: String, store: Store) -> ItemText? {
        guard let item = try? store.loadItem(id: id) else { return nil }
        let chapters = (try? store.loadListeningMap(itemId: id))?.chapters ?? []
        if isAudio(item) {
            let timeline = (try? store.loadTranscriptTimeline(itemId: id))?.timeline
            return ItemText(
                id: id, title: item.title, text: item.text ?? "", chapters: chapters,
                audio: audio(timeline: timeline, durationMs: item.media?.durationMs))
        }
        guard let text = item.text, !text.isEmpty else { return nil }
        return ItemText(id: id, title: item.title, text: text, chapters: chapters)
    }

    /// A podcast episode or other audio file: a stop lands at a time in it (#5872).
    public static func isAudio(_ item: Item) -> Bool {
        switch item.media?.sourceType {
        case .remoteStream, .nativeMediaFile, .browserOwnedMedia: true
        case .generatedTTSRealtime, .generatedTTSPrerendered, nil: false
        }
    }

    /// An audio item's placing aids from its stored transcript timeline (segments with their characters, chapters).
    public static func audio(timeline: TranscriptTimeline?, durationMs: Int?) -> ItemText.Audio {
        let segments = (timeline?.segments ?? []).compactMap { segment -> ItemText.Audio.Segment? in
            guard let start = segment.startChar, let end = segment.endChar else { return nil }
            return ItemText.Audio.Segment(startChar: start, endChar: end, startMs: segment.startMs, endMs: segment.endMs)
        }
        let chapters = (timeline?.chapters ?? []).map { ItemText.Audio.ChapterStart(title: $0.title, startMs: $0.startMs) }
        return ItemText.Audio(segments: segments, chapters: chapters, durationMs: durationMs ?? timeline?.durationMs)
    }

    /// The item's identity as a stop layer records it (`SharedItemIdentityBuilder.localIdentity`), nil when the item
    /// can't be read.
    public static func identity<Store: ItemRepository>(id: String, store: Store) -> SharedItemIdentity? {
        (try? store.loadItem(id: id)).map { SharedItemIdentityBuilder.localIdentity(for: $0) }
    }

    /// The item's stop layers, deleted ones included, each with its stops: what `preview` compares a reply against.
    public static func existingSets<Store: ListeningSessionRepository>(
        itemId: String, store: Store
    ) throws -> [(layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection])] {
        try store.loadImportedCommentaryLayers(itemId: itemId).filter(\.isStopLayer).map {
            ($0, try store.loadImportedCommentaryInterjections(layerId: $0.id))
        }
    }

    /// The item's live stop set (the newest), for Manage, nil when it has none.
    public static func liveSet<Store: ListeningSessionRepository>(
        itemId: String, store: Store
    ) throws -> (layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection])? {
        try existingSets(itemId: itemId, store: store).filter { $0.layer.isLiveStopLayer }
            .max { $0.layer.importedAt < $1.layer.importedAt }
    }

    // MARK: - The arrival line

    /// An item's title in curly quotes for a one-line summary, cut to 40 characters.
    public static func quotedTitle(_ title: String) -> String {
        let short = title.count > 40 ? String(title.prefix(39)) + "…" : title
        return "\u{201C}\(short)\u{201D}"
    }

    /// " With 5 stops from Claude for “How Close Is…”." or " With stops from Claude for 2 articles.", appended to a list's
    /// arrival line; nil when the list attached no stops. "With", not "marked": placement may come later.
    public static func arrivalSuffix(reply: StopLayerReply, attached: [(title: String, count: Int)]) -> String? {
        guard !attached.isEmpty else { return nil }
        if attached.count == 1, let only = attached.first {
            return " With \(setTitle(count: only.count, contributor: reply.contributorName)) for \(quotedTitle(only.title))."
        }
        return " With stops from \(reply.contributorName) for \(attached.count) articles."
    }
}
