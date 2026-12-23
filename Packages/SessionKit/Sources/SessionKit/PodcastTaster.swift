import Foundation

/// Where a podcast taster's passage is in the episode (#6491), found by its quote in the episode's own published
/// transcript, never by a stored time. Pure functions of values.
public enum PodcastTasterPlacement {
    /// How many of the quote's first words are looked for, and the fewest a quote may have.
    public static let searchTokenCount = 12
    public static let minimumTokenCount = 6
    /// Two matches further apart than this are two places: the quote names neither.
    public static let sameplaceSpreadMs = 10_000

    /// The time the quote starts in `timeline`: its first words (up to `searchTokenCount`), compared word by word after
    /// folding case, accents and punctuation, with one word allowed to differ (a transcript's "Vossa" for "Vasa"). Nil
    /// when the quote is too short, isn't there, or is there twice.
    public static func startMs(of quote: String, in timeline: TranscriptTimeline) -> Int? {
        let needle = Array(tokens(quote).prefix(searchTokenCount))
        guard needle.count >= minimumTokenCount else { return nil }
        let words = timedWords(timeline)
        guard words.count >= needle.count else { return nil }
        var starts: [Int] = []
        for start in 0...(words.count - needle.count) {
            var misses = 0
            for offset in needle.indices where words[start + offset].text != needle[offset] {
                misses += 1
                if misses > 1 { break }
            }
            if misses <= 1 { starts.append(words[start].startMs) }
        }
        guard let first = starts.first, let last = starts.last, last - first <= sameplaceSpreadMs else { return nil }
        return first
    }

    /// The stop's place for a taster: exact where the transcript placed it and the host serves everyone the same file;
    /// "about here" (`timestampFallback`) where ads can move it (they only ever push the passage later, so starting at
    /// the transcript's time starts just before it); and, with no place in the transcript, "about here" at the catalog's
    /// percent of the episode. Unresolved when there is nothing to go on.
    public static func resolution(
        transcriptMs: Int?, adsShiftTimes: Bool, durationMs: Int?, startPercent: Int
    ) -> ImportedAnchorResolution {
        if let transcriptMs {
            return ImportedAnchorResolution(
                evidenceClass: adsShiftTimes ? .timestampFallback : .transcriptVerified,
                localMediaTimeMs: max(0, transcriptMs), confidence: adsShiftTimes ? nil : 1,
                algorithmVersion: algorithmVersion)
        }
        if let durationMs, durationMs > 0 {
            let percent = min(max(startPercent, 0), 100)
            return ImportedAnchorResolution(
                evidenceClass: .timestampFallback, localMediaTimeMs: durationMs * percent / 100, algorithmVersion: algorithmVersion)
        }
        return ImportedAnchorResolution(evidenceClass: .unresolved, algorithmVersion: algorithmVersion)
    }

    public static let algorithmVersion = "podcast-taster.v1"

    /// The place the phone heard the quote in the listener's own copy (#6608): exact.
    public static func heardResolution(startMs: Int) -> ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: max(0, startMs), confidence: 1,
            algorithmVersion: heardAlgorithmVersion)
    }

    public static let heardAlgorithmVersion = "podcast-taster.heard.v1"

    /// Whether `new` places the stop better than the stored `old`: exact beats "about here", and any time beats none.
    /// A taster tapped again replaces its stop only then, so a transcript that failed once is mended by a later tap
    /// and a transcript that fails later never takes a good place away.
    public static func improves(_ new: ImportedAnchorResolution, on old: ImportedAnchorResolution) -> Bool {
        rank(new) > rank(old)
    }

    private static func rank(_ resolution: ImportedAnchorResolution) -> Int {
        guard resolution.localMediaTimeMs != nil else { return 0 }
        return resolution.evidenceClass == .transcriptVerified ? 2 : 1
    }

    struct TimedWord: Equatable {
        let text: String
        let startMs: Int
    }

    /// Each segment's words, timed by spreading the segment's span evenly over them.
    static func timedWords(_ timeline: TranscriptTimeline) -> [TimedWord] {
        timeline.segments.sorted { $0.startMs < $1.startMs }.flatMap { segment -> [TimedWord] in
            let words = tokens(segment.text)
            guard !words.isEmpty else { return [] }
            let span = max(0, segment.endMs - segment.startMs)
            return words.enumerated().map { index, word in
                TimedWord(text: word, startMs: segment.startMs + span * index / words.count)
            }
        }
    }

    /// Apostrophes that join a word: ASCII, the right and left single quotes and the modifier letter apostrophe.
    static let joiningApostrophes: Set<Unicode.Scalar> = ["'", "\u{2019}", "\u{2018}", "\u{02BC}"]

    /// Letters and digits, folded; an apostrophe inside a word joins it ("Vasa's", "Vasa’s" and "vasas" match).
    static func tokens(_ text: String) -> [String] {
        let folded = text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var words: [String] = []
        var current = ""
        for scalar in folded.unicodeScalars {
            // Before the letter test: U+02BC is itself a letter (Lm) and would otherwise stay inside the word.
            if Self.joiningApostrophes.contains(scalar) {
                continue
            } else if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}

/// A podcast taster's one silent AI stop (#6491), as a stop layer the player's Skim and pinned card already know. The
/// stop is placed by time, so the text placement pass (`StopLayerPlan.needsPlacement`) never re-places it, even after
/// the episode's transcript becomes its text.
public enum PodcastTasterStops {
    public static let packageIdPrefix = "podcast-taster:"
    public static let by = "Spoken Margins"

    /// Whether `layer` is a taster's time-placed stop set.
    public static func isTimePlaced(_ layer: ImportedCommentaryLayer) -> Bool {
        layer.packageId.hasPrefix(packageIdPrefix)
    }

    /// The digest that names one taster's set on one item: the same taster tapped twice is one layer.
    public static func digest(itemId: String, taster: SourceCatalogTaster) -> String {
        ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + packageId(itemId: itemId, taster: taster)
    }

    /// `podcast-taster:<hash of the item, episode, quote and note>`.
    public static func packageId(itemId: String, taster: SourceCatalogTaster) -> String {
        let text = [itemId, taster.episode?.guid ?? taster.url, taster.quote, taster.note].joined(separator: "\u{1E}")
        let hash = text.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return packageIdPrefix + String(hash, radix: 16)
    }

    /// Whether a stored taster is still worth listening for (#6608): its stop is live and still "about here".
    public static func awaitsHearing(itemId: String, taster: SourceCatalogTaster, store: ListeningSessionRepository) throws -> Bool {
        guard let layer = try store.loadImportedCommentaryLayer(packageDigest: digest(itemId: itemId, taster: taster)),
              layer.isLiveStopLayer,
              let stop = try store.loadImportedCommentaryInterjections(layerId: layer.id).first
        else { return false }
        return stop.resolution.evidenceClass == .timestampFallback
    }

    /// Moves a stored taster's stop to where its quote was heard. A layer the listener removed while the phone was
    /// listening stays removed. True when the stop moved.
    public static func moveToHeard(
        startMs: Int, itemId: String, taster: SourceCatalogTaster, store: ListeningSessionRepository
    ) throws -> Bool {
        guard let layer = try store.loadImportedCommentaryLayer(packageDigest: digest(itemId: itemId, taster: taster)),
              layer.isLiveStopLayer,
              var stop = try store.loadImportedCommentaryInterjections(layerId: layer.id).first
        else { return false }
        let heard = PodcastTasterPlacement.heardResolution(startMs: startMs)
        guard PodcastTasterPlacement.improves(heard, on: stop.resolution) else { return false }
        stop.resolution = heard
        try store.saveImportedCommentaryInterjection(stop)
        return true
    }

    /// The layer and its one stop for `taster` on `itemId`, placed at `resolution`.
    public static func records(
        itemId: String, identity: SharedItemIdentity, taster: SourceCatalogTaster, resolution: ImportedAnchorResolution,
        layerId: String, now: Date
    ) -> (layer: ImportedCommentaryLayer, stops: [ImportedCommentaryInterjection]) {
        let layer = ImportedCommentaryLayer(
            id: layerId, itemId: itemId, packageDigest: digest(itemId: itemId, taster: taster),
            packageId: packageId(itemId: itemId, taster: taster),
            itemIdentity: identity, displayLabel: by, importedAt: now,
            integrityStatus: .integrityCheckedUnsigned,
            sourceResolutionStatus: resolution.localMediaTimeMs == nil ? .unavailable : .resolved,
            isEnabled: true, resolvedRecipientEditionSHA256: nil)
        let stop = ImportedCommentaryInterjection(
            id: "\(layerId):stop-1", layerId: layerId, packageScopedId: "stop-1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(
                anchorType: .media, exactText: taster.quote.precomposedStringWithCanonicalMapping,
                mediaTimeMs: resolution.localMediaTimeMs, roughPercent: taster.startPercent),
            approvedTranscript: taster.note, audioPath: nil, resolution: resolution,
            // Never "new": the listener asked for it.
            firstHeardAt: now,
            // Silent: Skim goes to it and plays on, as an article taster's stop.
            senderReadAloud: false)
        return (layer, [stop])
    }
}
