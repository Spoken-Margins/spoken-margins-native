import Foundation

/// How replies show under the Margin they answer (#473): the rows for the Margins list and the
/// Timeline detail, and what to play before a reply so a thread is heard as a conversation.
///
/// Built from `MarginReplyGraph` each time it's asked, so it follows whatever order packets
/// arrived in. A reply whose parent isn't in this Library is shown on its own and says so.
public enum MarginThreadPresentation {
    public static let missingParentNote = "Reply to a Margin that isn't on this phone"

    public struct Row: Equatable, Sendable, Identifiable {
        public let reference: MarginReference
        /// 0 for a Margin that starts a thread (or a reply whose parent is missing), 1 for a reply to it, and so on.
        public let depth: Int
        public let senderLabel: String
        public let text: String
        public let createdAt: Date
        /// Source time in the listener's copy; nil when the Margin is not placed.
        public let timeMs: Int?
        /// Set on a reply whose parent isn't in this Library.
        public let note: String?
        /// The reply names more than one parent. It shows under the first one that is here.
        public let isFork: Bool
        /// Where the Margin starts in the listener's text, timed or not (`MarginsControlCenter.Row.textPlace`, #6775).
        public var textPlace: Int? = nil

        public var id: String {
            switch reference {
            case .local(let id): return "local-\(id)"
            case .imported(let id): return "imported-\(id)"
            }
        }
    }

    /// The Margin a reply answers, for naming it before the reply plays.
    public struct ParentContext: Equatable, Sendable {
        public let parent: MarginReference
        public let senderLabel: String
        public let text: String
        /// Where the parent sits in the listener's copy, so two passes' Margins with the same words read apart (#5453).
        /// nil for a Margin with no place (#4233), a friend's Margin placed by its text only, or one not placed at all.
        public let place: Place?

        public typealias Place = MarginRowWording.Place

        public init(parent: MarginReference, senderLabel: String, text: String, place: Place? = nil) {
            self.parent = parent
            self.senderLabel = senderLabel
            self.text = text
            self.place = place
        }
    }

    /// Every active Margin of the item in thread order: threads by the time of their first Margin
    /// (unplaced last), then, among Margins with no time, those on the listener's text by their passage there (#6752),
    /// then creation time; replies directly under their parent, oldest first.
    public static func rows(
        itemId: String,
        localMargins: [Interjection],
        layers: [ImportedCommentaryLayer],
        importedMargins: [ImportedCommentaryInterjection],
        sharedClock: SharedMarginClock? = nil
    ) -> [Row] {
        let graph = MarginReplyGraph.build(localMargins: localMargins, layers: layers, importedMargins: importedMargins)
        let nodes = self.nodes(
            itemId: itemId, localMargins: localMargins, layers: layers, importedMargins: importedMargins, sharedClock: sharedClock)

        var children: [MarginReference: [MarginReference]] = [:]
        var roots: [MarginReference] = []
        // Replies whose parent isn't here. A cycle's head has its parent here, so it isn't one.
        var orphans = Set<MarginReference>()
        for node in nodes.values {
            switch graph.states[node.reference] {
            case .linked(let parent):
                if let target = parent.parent, nodes[target] != nil {
                    children[target, default: []].append(node.reference)
                } else {
                    roots.append(node.reference)
                    orphans.insert(node.reference)
                }
            case .fork(let parents):
                if let target = parents.compactMap(\.parent).first(where: { nodes[$0] != nil }) {
                    children[target, default: []].append(node.reference)
                } else {
                    roots.append(node.reference)
                    orphans.insert(node.reference)
                }
            case .parentMissing:
                roots.append(node.reference)
                orphans.insert(node.reference)
            case nil:
                roots.append(node.reference)
            }
        }

        func before(_ a: MarginReference, _ b: MarginReference) -> Bool {
            guard let x = nodes[a], let y = nodes[b] else { return false }
            switch (x.timeMs, y.timeMs) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
            // No clock times a Margin on an article's text with no narration yet: it sits at its passage, so untimed
            // Margins follow the text, ahead of any with no passage (#6752). Without this, Margins
            // sharing a `createdAt` (a sender's packet, or the sharing kit's) fell to the random `imported-<UUID>` key.
            switch (x.textOffset, y.textOffset) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
            if x.createdAt != y.createdAt { return x.createdAt < y.createdAt }
            return x.sortKey < y.sortKey
        }
        func byCreation(_ a: MarginReference, _ b: MarginReference) -> Bool {
            guard let x = nodes[a], let y = nodes[b] else { return false }
            if x.createdAt != y.createdAt { return x.createdAt < y.createdAt }
            return x.sortKey < y.sortKey
        }

        // A friend's Margins at one place list in the order they play, their packet's (#7242).
        func inPacketOrder(_ sorted: [MarginReference]) -> [MarginReference] {
            SharedMarginPacketOrder.settling(
                sorted, tied: { nodes[$0]?.timeMs == nodes[$1]?.timeMs && nodes[$0]?.textOffset == nodes[$1]?.textOffset },
                record: { nodes[$0]?.record })
        }

        var rows: [Row] = []
        var visited = Set<MarginReference>()
        func walk(_ reference: MarginReference, depth: Int) {
            guard visited.insert(reference).inserted, let node = nodes[reference] else { return }
            let state = graph.states[reference]
            var isFork = false
            if case .fork = state { isFork = true }
            let note = orphans.contains(reference) ? missingParentNote : nil
            rows.append(Row(
                reference: reference, depth: depth, senderLabel: node.senderLabel, text: node.text,
                createdAt: node.createdAt, timeMs: node.timeMs, note: note, isFork: isFork, textPlace: node.textPlace
            ))
            for child in inPacketOrder((children[reference] ?? []).sorted(by: byCreation)) { walk(child, depth: depth + 1) }
        }
        for root in inPacketOrder(roots.sorted(by: before)) { walk(root, depth: 0) }
        // A cycle (two packets each naming the other as parent) has no root; show those on their own.
        for reference in nodes.keys.sorted(by: before) where !visited.contains(reference) { walk(reference, depth: 0) }
        return rows
    }

    /// The Margin to name or play first when `reference` is a reply whose parent is in this Library.
    /// - `localPlaces`: the Margins tab's place of each of the listener's own Margins, keyed by `sessionScopedId`, so a
    ///   parent on a text or a meeting transcript is named by the paragraph or meeting clock its row shows.
    public static func parentContext(
        of reference: MarginReference,
        itemId: String,
        localMargins: [Interjection],
        layers: [ImportedCommentaryLayer],
        importedMargins: [ImportedCommentaryInterjection],
        localPlaces: [String: MarginPlaces.Place] = [:]
    ) -> ParentContext? {
        let graph = MarginReplyGraph.build(localMargins: localMargins, layers: layers, importedMargins: importedMargins)
        let nodes = self.nodes(
            itemId: itemId, localMargins: localMargins, layers: layers, importedMargins: importedMargins, localPlaces: localPlaces
        )
        let parent: MarginReference?
        switch graph.states[reference] {
        case .linked(let linked): parent = linked.parent
        case .fork(let parents): parent = parents.compactMap(\.parent).first(where: { nodes[$0] != nil })
        case .parentMissing, nil: parent = nil
        }
        guard let parent, let node = nodes[parent] else { return nil }
        return ParentContext(parent: parent, senderLabel: node.senderLabel, text: node.text, place: node.place)
    }

    /// The threads (a row at depth 0 and every row under it) that hold at least one row `matching` accepts.
    /// A list filtered by search or scope uses this to keep a conversation whole.
    public static func threads(in rows: [Row], containing matching: (Row) -> Bool) -> [Row] {
        var kept: [Row] = []
        var thread: [Row] = []
        func flush() {
            if thread.contains(where: matching) { kept.append(contentsOf: thread) }
            thread = []
        }
        for row in rows {
            if row.depth == 0 { flush() }
            thread.append(row)
        }
        flush()
        return kept
    }

    private struct Node {
        let reference: MarginReference
        let senderLabel: String
        let text: String
        let createdAt: Date
        let timeMs: Int?
        let place: ParentContext.Place?
        /// Where an untimed Margin starts in the listener's text, in characters: a friend's matched there, or your own
        /// on the text. Nil for a timed Margin, so it only orders Margins with no time (#6752).
        var textOffset: Int? = nil
        /// Where the Margin starts in the listener's text, timed or not, for the Margin clock on text read aloud (#6775).
        /// Not the sort key above, which is set for untimed Margins only.
        var textPlace: Int? = nil
        /// A friend's record, for its place in its packet (#7242); nil for your own Margin.
        var record: ImportedCommentaryInterjection? = nil
        var sortKey: String {
            switch reference {
            case .local(let id): return "local-\(id)"
            case .imported(let id): return "imported-\(id)"
            }
        }
    }

    private static func nodes(
        itemId: String,
        localMargins: [Interjection],
        layers: [ImportedCommentaryLayer],
        importedMargins: [ImportedCommentaryInterjection],
        localPlaces: [String: MarginPlaces.Place] = [:],
        sharedClock: SharedMarginClock? = nil
    ) -> [MarginReference: Node] {
        let liveLayers = Dictionary(
            layers.filter { $0.itemId == itemId && $0.deletedAt == nil }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result: [MarginReference: Node] = [:]
        for margin in localMargins where margin.itemId == itemId && margin.status == "active" {
            let reference = MarginReference.local(MarginsControlCenter.localReferenceId(margin))
            // A Margin with no place (#4233) stores a 0 that is not a time: it follows the timed ones, by creation.
            let timeMs = margin.hasPlace ? margin.anchor.mediaTimeMs.flatMap { $0 >= 0 ? $0 : nil } : nil
            let textPlace = margin.hasPlace && margin.anchor.anchorType == .text && margin.anchor.startChar >= 0
                ? margin.anchor.startChar : nil
            result[reference] = Node(
                reference: reference,
                senderLabel: MarginLayerSynthesis.ownSenderLabel,
                text: margin.displayText ?? margin.cleanedTranscript ?? margin.transcript ?? "",
                createdAt: margin.createdAt,
                timeMs: timeMs,
                place: localPlace(of: margin, row: localPlaces[margin.sessionScopedId]),
                // Your own Margin on the text, untimed, sits at its passage among a friend's (#6752).
                textOffset: timeMs == nil ? textPlace : nil,
                textPlace: textPlace
            )
        }
        for margin in importedMargins {
            guard let layer = liveLayers[margin.layerId] else { continue }
            let reference = MarginReference.imported(margin.id)
            let timeMs = playsAtMs(margin, in: layer, clock: sharedClock)
            let textPlace = SharedMarginSessionPlace(margin, clock: .text)?.position
            result[reference] = Node(
                reference: reference,
                senderLabel: MarginLayerSynthesis.label(layer.displayLabel),
                text: margin.shownTranscript, // a friend's words, or this phone's when they sent none (#6155)
                createdAt: margin.createdAt,
                timeMs: timeMs,
                place: importedPlace(of: margin),
                textOffset: timeMs == nil ? SharedMarginSessionPlace.localText(margin)?.offset : nil,
                textPlace: textPlace,
                record: margin
            )
        }
        return result
    }

    /// The position the Margins tab row shows, without its chapter or day. A response or summary isn't a place in the
    /// source, and a Margin with no place (#4233) stores zeros that aren't one.
    private static func localPlace(of margin: Interjection, row: MarginPlaces.Place?) -> ParentContext.Place? {
        guard margin.targetType == .item, margin.hasPlace else { return nil }
        return MarginRowWording.placeWords(
            mediaTimeMs: margin.anchor.mediaTimeMs, meetingClockMs: row?.meetingClockMs,
            paragraph: row?.paragraph, roughPercent: margin.roughPercent
        )
    }

    /// Where a friend's Margin plays in the listener's copy. A best guess (the classes shown as "Approximate position")
    /// reads "about"; a Margin placed by its text only has no clock, so no place.
    private static func importedPlace(of margin: ImportedCommentaryInterjection) -> ParentContext.Place? {
        guard let time = MarginLayerSynthesis.placedTime(margin.resolution) else { return nil }
        let approximate = margin.resolution.isApproximatePlacement
        return .clock(ms: time, approximate: approximate)
    }

    /// Where a friend's Margin sits in the thread order: where it plays. A placed Margin keeps its placed time. A podcast
    /// Margin the placement pass couldn't place still plays at the sender's own time, "Placed roughly here"
    /// (`SharedMarginPrompts.plan`), so it takes that time here too. Without it the row had no time, sorted after every
    /// timed Margin, and "Start with unheard Margins" and Next Margin passed over a Margin the playhead would cross
    /// first (#5705). A Margin that plays after the others, or isn't offered, still has no time and goes last.
    ///
    /// On an article's narration (`clock`, #6459) a Margin matched in the listener's text plays at its passage on that
    /// narration, so it takes that time: it threads among the listener's own Margins by where it is heard, instead of
    /// after every timed one.
    private static func playsAtMs(
        _ margin: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, clock: SharedMarginClock? = nil
    ) -> Int? {
        if let clock, case .narration = clock { return SharedMarginSessionPlace(margin, clock: clock)?.position }
        if let placed = MarginLayerSynthesis.placedTime(margin.resolution) { return placed }
        guard !SharedMarginPlacementStatus.isPlaced(margin.resolution),
              case .roughly(let senderMs?) = SharedMarginPrompts.plan(margin, in: layer, durationMs: nil),
              senderMs >= 0 else { return nil }
        return senderMs
    }
}

extension Interjection {
    /// This Margin as a reply to a Margin shared in `layer`'s packet. Only the link is set; the
    /// position and audio are whatever the normal recorder saved.
    public func answering(_ parent: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer) -> Interjection {
        var copy = self
        copy.replyTo = parent.replyLink(in: layer)
        return copy
    }
}

/// What the listener is answering while a reply is being recorded or written (#473): the link the saved
/// Margin carries, and the words to show them so they know which Margin they are answering.
public struct MarginReplyDraft: Equatable, Sendable {
    public let link: MarginReplyLink
    public let parentSenderLabel: String
    public let parentText: String
    /// Where the sender was in their source when they left the Margin, for naming one that has no words (#3890).
    public let parentTimeMs: Int?

    /// Whether the parent is one of an assistant's decisions (#6345): the answer goes back to the assistant, never in a packet.
    public let answersDecision: Bool
    /// The decision's place among its set's decisions, in reading order ("2 of 3"); nil for a reply, or a set of one.
    public let decisionPlace: DecisionAnswers.Place?
    /// Who asks the decision, as its card names them: the set's `by`, or "your AI" (`stopContributorName`). Nil for a reply.
    public let decisionAsker: String?

    /// Nil for a plain stop (#5475): it came from no one's packet, so nothing answers it, from any route (the reply button,
    /// a moment's or the shared player's 20 s window, a reopened draft). A decision is the one stop that takes an answer
    /// (#6345); its link names the stop and is stored apart from friend replies (`Interjection.answersStop`). `siblings`
    /// are the stops of the parent's set, for the decision's "2 of 3".
    public init?(parent: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, siblings: [ImportedCommentaryInterjection] = []) {
        guard !layer.isStopLayer || parent.decision != nil else { return nil }
        answersDecision = layer.isStopLayer
        decisionPlace = layer.isStopLayer ? DecisionAnswers.place(of: parent, among: siblings) : nil
        decisionAsker = layer.isStopLayer ? layer.stopContributorName : nil
        link = parent.replyLink(in: layer)
        parentSenderLabel = MarginLayerSynthesis.label(layer.displayLabel)
        parentText = parent.approvedTranscript
        parentTimeMs = parent.anchorEvidence.mediaTimeMs.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// One line for the recording and writing screens (`MarginReplyWords.replyingCaption`); for a decision, the Design's
    /// caption "✦ Answering Claude · 2 of 3", with the question on a line of its own.
    public var caption: String {
        if answersDecision, let decisionAsker { return MarginReplyWords.answeringCaption(asker: decisionAsker, place: decisionPlace) }
        return MarginReplyWords.replyingCaption(senderLabel: parentSenderLabel, parentText: parentText, parentTimeMs: parentTimeMs)
    }
}
