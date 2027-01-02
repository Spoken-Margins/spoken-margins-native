import Foundation

/// Play the Stops (#5872, Design "Flow" 5 and 6): a Library collection whose sources carry AI stops, heard stop to stop
/// across its sources. Pure: the app hands in each source's placed stops in place order and whether it is finished, and
/// asks where to start, what comes next and what to say on the card. Nothing here plays, seeks or skips by itself: a
/// stop is a place the listener goes to with Next Stop, Skim forward or the headphones' next-track press, and doing
/// nothing keeps the source playing (Cole, 2026-12-07: "not forcing them to skip it").
public struct CollectionStopTrail: Equatable, Sendable {
    /// One placed AI stop.
    public struct Stop: Equatable, Sendable, Identifiable {
        /// The stop's Margin id (its `ImportedCommentaryInterjection.id`).
        public var id: String
        public var itemID: String
        /// Where it starts in its source: a character for text read aloud, milliseconds for audio.
        public var position: Int
        public var usesTextPositions: Bool
        /// The AI says the listener has heard this explained before: an offer to skip.
        public var heard: Bool
        /// Placed by a transcript or a guess, not checked in this copy: "About here".
        public var isApproximate: Bool
        public var note: String
        /// The AI says the source's useful part ends here (#6468). Not a stop to go to: its card rises when play reaches
        /// it and offers to move on (Skip the Rest), and Next Stop, Skim and Play the Stops never land on it.
        public var isEnd: Bool
        /// Breaks a tie on position: the id, or the stop's place in its set's packet (#7242).
        var order: String

        public static func == (lhs: Stop, rhs: Stop) -> Bool {
            lhs.id == rhs.id && lhs.itemID == rhs.itemID && lhs.position == rhs.position
                && lhs.usesTextPositions == rhs.usesTextPositions && lhs.heard == rhs.heard
                && lhs.isApproximate == rhs.isApproximate && lhs.note == rhs.note && lhs.isEnd == rhs.isEnd
        }

        public init(
            id: String, itemID: String, position: Int, usesTextPositions: Bool, heard: Bool = false,
            isApproximate: Bool = false, note: String, isEnd: Bool = false, order: String? = nil
        ) {
            self.order = order ?? id
            self.id = id
            self.itemID = itemID
            self.position = max(0, position)
            self.usesTextPositions = usesTextPositions
            self.heard = heard && !isEnd
            self.isApproximate = isApproximate
            self.note = note
            self.isEnd = isEnd
        }
    }

    /// One source of the collection, in collection order.
    public struct Source: Equatable, Sendable {
        public var itemID: String
        public var isFinished: Bool
        /// Its placed stops to go to, sorted by position here; the end marks given to `init` are in `ends`.
        public var stops: [Stop]
        /// Where the AI says the source's useful part ends (#6468), sorted by position.
        public var ends: [Stop]
        /// Stops the reply listed that were never placed (not found, or waiting for the text).
        public var unplacedCount: Int
        /// The AI's quotes for the stops counted in `unplacedCount`, in the reply's order (#6471: What next? tells the AI
        /// which quotes weren't found). Empty while the set is waiting; a stop stored with no quote has none here.
        public var unplacedQuotes: [String]
        /// The set still waits for the source's text (it isn't on the phone yet).
        public var isWaiting: Bool

        public init(
            itemID: String, isFinished: Bool, stops: [Stop], unplacedCount: Int = 0, unplacedQuotes: [String] = [],
            isWaiting: Bool = false
        ) {
            self.itemID = itemID
            self.isFinished = isFinished
            let sorted = stops.sorted { ($0.position, $0.order) < ($1.position, $1.order) }
            self.stops = sorted.filter { !$0.isEnd }
            self.ends = sorted.filter(\.isEnd)
            self.unplacedCount = unplacedCount
            self.unplacedQuotes = unplacedQuotes
            self.isWaiting = isWaiting
        }
    }

    /// A stop's seek can land a little before it; a playhead this close still counts as at the stop.
    public static let slackMs = 2_000
    /// The same slack for text, in characters (about 2 s read aloud).
    public static let slackCharacters = 30

    public let collectionID: String
    public let sources: [Source]
    /// Every placed stop to go to, in collection order then place order. End marks are not among them.
    public let stops: [Stop]
    /// Every end mark (#6468), in collection order then place order.
    public let ends: [Stop]

    public init(collectionID: String, sources: [Source]) {
        self.collectionID = collectionID
        self.sources = sources
        self.stops = sources.flatMap(\.stops)
        self.ends = sources.flatMap(\.ends)
    }

    /// The stop or end mark with `id`: what a card that rose for it is about.
    public func stop(id: String) -> Stop? {
        stops.first { $0.id == id } ?? ends.first { $0.id == id }
    }

    /// Whether the collection has a stop to play: the header then offers Play the Stops.
    public var hasStops: Bool { !stops.isEmpty }
    public var count: Int { stops.count }

    /// "5 of 23": the stop's place among every stop of the collection.
    public func number(of stopID: String) -> Int? {
        stops.firstIndex { $0.id == stopID }.map { $0 + 1 }
    }

    public func position(of stopID: String) -> String? {
        number(of: stopID).map { "\($0) of \(count)" }
    }

    public func isLast(_ stopID: String) -> Bool { stops.last?.id == stopID }

    private var finished: Set<String> { Set(sources.filter(\.isFinished).map(\.itemID)) }

    private static func slack(_ stop: Stop) -> Int { stop.usesTextPositions ? slackCharacters : slackMs }

    /// Where Play the Stops begins: the first unfinished source with stops, at its first stop at or after the listener's
    /// saved place in it (`savedPlaces`, same units as the stops), so a part-heard source never moves back. A source
    /// whose saved place is past its last stop is passed over. Nil when no unfinished source has a stop ahead.
    public func start(savedPlaces: [String: Int] = [:]) -> Stop? {
        for source in sources where !source.isFinished {
            let saved = savedPlaces[source.itemID] ?? 0
            if let stop = source.stops.first(where: { $0.position + Self.slack($0) >= saved }) { return stop }
        }
        return nil
    }

    /// The stop after `stopID` on the trail, passing over finished sources. Nil after the last. After an end mark: the
    /// next stop past it in its source, else the next unfinished source's first stop.
    public func next(after stopID: String) -> Stop? {
        if let end = ends.first(where: { $0.id == stopID }) {
            // Any stop past the mark counts, however close: no slack, since the playhead is at the mark, not past a stop.
            let ahead = sources.first { $0.itemID == end.itemID }?.stops.first { $0.position > end.position }
            return ahead ?? firstStop(after: end.itemID)
        }
        guard let index = stops.firstIndex(where: { $0.id == stopID }) else { return nil }
        let done = finished
        return stops[(index + 1)...].first { !done.contains($0.itemID) || $0.itemID == stops[index].itemID }
    }

    /// The next stop from where the listener is: the first stop of `itemID` past `playhead`, else the first stop of the
    /// next unfinished source after it. Nil when there is none ahead.
    public func next(itemID: String, playhead: Int) -> Stop? {
        if let here = sources.first(where: { $0.itemID == itemID }),
           let ahead = here.stops.first(where: { $0.position > playhead + Self.slack($0) }) {
            return ahead
        }
        return firstStop(after: itemID)
    }

    /// The first stop of the first unfinished source after `itemID` in collection order.
    public func firstStop(after itemID: String) -> Stop? {
        guard let index = sources.firstIndex(where: { $0.itemID == itemID }) else { return nil }
        return sources[(index + 1)...].first { !$0.isFinished && !$0.stops.isEmpty }?.stops.first
    }

    /// The first stop of `itemID`, where a source the queue just started opens on the trail.
    public func firstStop(in itemID: String) -> Stop? {
        sources.first { $0.itemID == itemID }?.stops.first
    }

    /// The last stop at or before `playhead` in `itemID`: the stop the listener is in now. Nil before its first stop.
    public func current(itemID: String, playhead: Int) -> Stop? {
        sources.first { $0.itemID == itemID }?.stops.last { $0.position <= playhead + Self.slack($0) }
    }

    /// What the queue holds after `startItemID`: the unfinished sources with stops after it, in collection order.
    public func queuedItemIDs(after startItemID: String) -> [String] {
        guard let index = sources.firstIndex(where: { $0.itemID == startItemID }) else { return [] }
        return sources[(index + 1)...].filter { !$0.isFinished && !$0.stops.isEmpty }.map(\.itemID)
    }

    // MARK: - Words

    /// The header's detail line: "23 stops from Claude".
    public static func stopsLine(count: Int, by: String) -> String {
        "\(count == 1 ? "1 stop" : "\(count) stops") from \(by)"
    }

    /// A row's stop line: "4 stops · 1 heard before", "2 stops · 1 not found", "Stops waiting". Nil for a source with
    /// no stop set.
    public static func rowLine(_ source: Source?) -> String? {
        guard let source else { return nil }
        if source.stops.isEmpty { return source.isWaiting ? "Stops waiting" : (source.unplacedCount > 0 ? "Stops not found" : nil) }
        var parts = [source.stops.count == 1 ? "1 stop" : "\(source.stops.count) stops"]
        let heard = source.stops.filter(\.heard).count
        if heard > 0 { parts.append("\(heard) heard before") }
        if source.unplacedCount > 0 { parts.append("\(source.unplacedCount) not found") }
        return parts.joined(separator: " \u{B7} ")
    }

    /// VoiceOver: "4 stops, 1 you've heard before".
    public static func rowAccessibility(_ source: Source?) -> String? {
        guard let source, !source.stops.isEmpty else { return rowLine(source) }
        let heard = source.stops.filter(\.heard).count
        let count = source.stops.count == 1 ? "1 stop" : "\(source.stops.count) stops"
        let notFound = source.unplacedCount > 0 ? ", \(source.unplacedCount) not found" : ""
        return heard > 0 ? "\(count), \(heard) you've heard before\(notFound)" : count + notFound
    }

    /// The most dots a row draws; the rest are "+N".
    public static let maxDots = 8

    /// The card's caption: "STOP 5 OF 23", "STOP 5 OF 23 · ABOUT HERE", "STOP 23 OF 23 · LAST STOP", and for an end
    /// mark "GOOD PART ENDS HERE" (· "ABOUT HERE").
    public func caption(for stop: Stop) -> String? {
        if stop.isEnd {
            guard ends.contains(where: { $0.id == stop.id }) else { return nil }
            return (stop.isApproximate ? "\(Self.endTag) \u{B7} About here" : Self.endTag).uppercased()
        }
        guard let number = number(of: stop.id) else { return nil }
        var parts = ["Stop \(number) of \(count)"]
        if stop.isApproximate { parts.append("About here") }
        if isLast(stop.id) { parts.append("Last stop") }
        return parts.joined(separator: " \u{B7} ").uppercased()
    }

    /// The card's button: "Next Stop", "Skip to Next Stop" on a heard-before stop, nil on the last stop. On an end mark:
    /// "Skip the Rest" when what follows is another source, "Skip to Next Stop" when a later stop of this source is next,
    /// nil when nothing is ahead (the source plays on).
    public func nextTitle(for stop: Stop) -> String? {
        guard let next = next(after: stop.id) else { return nil }
        if stop.isEnd { return next.itemID == stop.itemID ? Self.skipToNextTitle : Self.skipRestTitle }
        return stop.heard ? Self.skipToNextTitle : "Next Stop"
    }

    /// The card's count, where a stop set's "3 of 5" goes: "Stop 5 of 23", "Stop 5 of 23 · Heard before",
    /// "Stop 23 of 23 · Last stop". "About here" is in the card's headline already.
    /// An end mark's count is "Good part ends here": it is not one of the stops counted.
    public func cardPosition(for stop: Stop) -> String? {
        if stop.isEnd { return ends.contains(where: { $0.id == stop.id }) ? Self.endTag : nil }
        guard let number = number(of: stop.id) else { return nil }
        var parts = ["Stop \(number) of \(count)"]
        if stop.heard { parts.append(Self.heardTag) }
        if isLast(stop.id) { parts.append("Last stop") }
        return parts.joined(separator: " \u{B7} ")
    }

    /// Now's line under the title on the trail: "Chip export controls · source 2 of 9" (#5872 Design, mockup 5). Nil
    /// for an item that isn't one of the trail's sources.
    public func sourceLine(collectionName: String, itemID: String) -> String? {
        guard let index = sources.firstIndex(where: { $0.itemID == itemID }) else { return nil }
        return "\(collectionName) \u{B7} source \(index + 1) of \(sources.count)"
    }

    /// The mini-player's line on the trail: "Stop 5 of 23".
    public func miniPlayerLine(for stop: Stop) -> String? {
        number(of: stop.id).map { "Stop \($0) of \(count)" }
    }

    public static let heardTag = "Heard before"
    /// What an end mark's card and the Find the good parts row say (#6468).
    public static let endTag = "Good part ends here"
    public static let skipRestTitle = "Skip the Rest"
    public static let skipToNextTitle = "Skip to Next Stop"
    public static let playTitle = "Play the Stops"
    public static let continueTitle = "Continue the Stops"
}

/// The trail the listener is on, kept between launches (#5872, Design "Around it": J2).
public struct CollectionStopTrailPlace: Codable, Equatable, Sendable {
    public var collectionID: String
    /// The stop the listener last went to.
    public var stopID: String?

    public init(collectionID: String, stopID: String?) {
        self.collectionID = collectionID
        self.stopID = stopID
    }

    public static let defaultsKey = "collectionStopTrailV1"

    public var stored: String {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    public init?(stored: String?) {
        guard let stored, let data = stored.data(using: .utf8),
              let place = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = place
    }
}

// MARK: - From the Library's rows

extension CollectionStopTrail {
    /// One source of the collection as the Library lists it, in collection order.
    public struct Entry: Equatable, Sendable {
        public var itemID: String
        public var isFinished: Bool

        public init(itemID: String, isFinished: Bool) {
            self.itemID = itemID
            self.isFinished = isFinished
        }
    }

    /// The trail for a collection from the Library's friend-and-stop rows (`Gate1AppModel.sharedMarginRows`): each
    /// source's live AI or person stop layers, the stops Skim can go to (`SharedMarginListPlay.isSilentSkimStop`), at the
    /// place Skim gives them. A stop with a character place is a text stop; else its time, approximate unless verified
    /// in this copy (`SharedMarginPlaybackPosition`). The rest of a set are counted as not found, or as waiting while the
    /// set waits for its source's text. A friend's Margins are never stops here.
    public static func make(collectionID: String, entries: [Entry], rows: [SharedMarginRow]) -> CollectionStopTrail {
        let ids = Set(entries.map(\.itemID))
        var byItem: [String: [SharedMarginRow]] = [:]
        for row in rows where row.layer.isLiveStopLayer {
            guard let itemID = row.layer.itemId, ids.contains(itemID) else { continue }
            byItem[itemID, default: []].append(row)
        }
        var seen = Set<String>()
        let sources: [Source] = entries.compactMap { entry in
            guard seen.insert(entry.itemID).inserted else { return nil }
            let rows = byItem[entry.itemID] ?? []
            var stops: [Stop] = []
            var unplaced: [SharedMarginRow] = []
            for row in rows {
                if let stop = stop(row, itemID: entry.itemID) { stops.append(stop) } else { unplaced.append(row) }
            }
            // A set never placed yet (its text or transcript isn't on the phone) is waiting, not missing.
            let waiting = stops.isEmpty && rows.contains { $0.layer.resolvedRecipientEditionSHA256 == nil }
            let quotes = waiting ? [] : unplaced.compactMap { row -> String? in
                let quote = (row.interjection.anchorEvidence.exactText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return quote.isEmpty ? nil : quote
            }
            return Source(itemID: entry.itemID, isFinished: entry.isFinished, stops: stops,
                          unplacedCount: waiting ? 0 : unplaced.count, unplacedQuotes: quotes, isWaiting: waiting)
        }
        return CollectionStopTrail(collectionID: collectionID, sources: sources)
    }

    /// Who chose the collection's stops, for "23 stops from Claude": the name on most of its stop sets.
    public static func contributor(collectionItemIDs: [String], rows: [SharedMarginRow]) -> String? {
        let ids = Set(collectionItemIDs)
        var counts: [String: Int] = [:]
        var layers = Set<String>()
        for row in rows where row.layer.itemId.map(ids.contains) == true && row.layer.isLiveStopLayer && layers.insert(row.layer.id).inserted {
            counts[row.layer.stopContributorName, default: 0] += 1
        }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    private static func stop(_ row: SharedMarginRow, itemID: String) -> Stop? {
        let margin = row.interjection
        guard SharedMarginListPlay.isSilentSkimStop(margin, in: row.layer) else { return nil }
        let note = margin.approvedTranscript
        let resolution = margin.resolution
        if !resolution.isAmbiguous, let char = resolution.localStartChar, char >= 0 {
            return Stop(id: margin.id, itemID: itemID, position: char, usesTextPositions: true,
                        heard: margin.isHeardStop, isApproximate: false, note: note, isEnd: margin.isEndStop,
                        order: SharedMarginPacketOrder.tieKey(margin))
        }
        guard let place = SharedMarginPlaybackPosition(margin) else { return nil }
        return Stop(id: margin.id, itemID: itemID, position: place.mediaTimeMs, usesTextPositions: false,
                    heard: margin.isHeardStop, isApproximate: place.isApproximate, note: note, isEnd: margin.isEndStop,
                    order: SharedMarginPacketOrder.tieKey(margin))
    }
}
