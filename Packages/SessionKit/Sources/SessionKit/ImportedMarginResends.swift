import Foundation

/// A friend who shares again after adding Margins sends the earlier ones too, in a packet with a new
/// digest (#858). Each packet used to become its own layer, so the listener kept a second copy of every
/// Margin the friend had already sent.
///
/// Cross-packet matching requires stable capture provenance. Display labels, matching words and
/// locations cannot establish that two people are the same sender. Legacy packets without that
/// provenance are imported whole. New exports use a Build-29-compatible representation ID.
/// Held Margins retain their layer, heard state and replies; later packet names become aliases.
public enum ImportedMarginResends {
    /// What identifies a Margin across one sender's packets.
    struct Fingerprint: Hashable {
        let transcript: String
        let anchor: String
        let audioDurationMs: Int?
        let shareProvenance: String?
        let replyLinks: Set<MarginReplyLink>

        /// `withPlace: false` leaves out the offsets and the quote, for `isSamePointMargin` and `CopyKey`.
        init(_ margin: ImportedCommentaryInterjection, withPlace: Bool = true) {
            transcript = margin.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            // The ids of the sender's acoustic signatures are named per export; the place isn't.
            let place = PortableAnchorEvidence(
                anchorType: margin.anchorEvidence.anchorType,
                startChar: withPlace ? margin.anchorEvidence.startChar : nil,
                endChar: withPlace ? margin.anchorEvidence.endChar : nil,
                exactText: withPlace ? margin.anchorEvidence.exactText?.precomposedStringWithCanonicalMapping : nil,
                prefix: margin.anchorEvidence.prefix?.precomposedStringWithCanonicalMapping,
                suffix: margin.anchorEvidence.suffix?.precomposedStringWithCanonicalMapping,
                mediaTimeMs: margin.anchorEvidence.mediaTimeMs,
                roughPercent: margin.anchorEvidence.roughPercent,
                transcriptSegmentId: margin.anchorEvidence.transcriptSegmentId?.precomposedStringWithCanonicalMapping,
                chapterTitle: margin.anchorEvidence.chapterTitle?.precomposedStringWithCanonicalMapping
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            anchor = (try? encoder.encode(place)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            audioDurationMs = margin.audioDurationMs
            shareProvenance = margin.shareProvenance
            replyLinks = Set(margin.replyLinks ?? [])
        }
    }

    /// One equivalence rule for both the importer and coop-packet check. Ineligible Margins are
    /// unique to their packet; a checker must not call ambiguous legacy Margins duplicate copies.
    /// Two keys are equal when `plan` would match their Margins: the same fingerprint, or a bare point and the
    /// sentence a later build sends for it (`isSamePointMargin`, #5580). The hash leaves the place out, so such a
    /// pair lands in one bucket.
    public struct CopyKey: Hashable {
        let sender: String
        let fingerprint: Fingerprint
        let placeless: Fingerprint
        let shape: PlaceShape
        let packetIdentity: MarginPacketIdentity?

        public static func == (lhs: CopyKey, rhs: CopyKey) -> Bool {
            guard lhs.sender == rhs.sender, lhs.packetIdentity == rhs.packetIdentity, lhs.placeless == rhs.placeless else {
                return false
            }
            return lhs.fingerprint == rhs.fingerprint
                || (lhs.packetIdentity == nil && PlaceShape.isPointAndSentence(lhs.shape, rhs.shape))
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(sender)
            hasher.combine(placeless)
            hasher.combine(packetIdentity)
        }
    }

    /// How a Margin's text place travelled: a bare point (start == end, no quote), as older builds sent a Margin made at
    /// a point, or a range with its quote, as builds from #5558 send it.
    enum PlaceShape: Hashable {
        case point
        case sentence
        case other

        init(_ anchor: PortableAnchorEvidence) {
            let hasQuote = !(anchor.exactText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if let start = anchor.startChar, anchor.endChar == start, !hasQuote {
                self = .point
            } else if let start = anchor.startChar, let end = anchor.endChar, end > start, hasQuote {
                self = .sentence
            } else {
                self = .other
            }
        }

        static func isPointAndSentence(_ lhs: PlaceShape, _ rhs: PlaceShape) -> Bool {
            (lhs == .point && rhs == .sentence) || (lhs == .sentence && rhs == .point)
        }
    }

    /// `sender` is the packet's display label. A packet whose sender set no name is still from one phone when it
    /// carries that phone's random sender id (#2846), so the id stands in for the missing name (#5337).
    public static func copyKey(
        packageDigest: String, sender: String?, senderId: String? = nil, margin: ImportedCommentaryInterjection
    ) -> CopyKey {
        let label = sender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sender = label.isEmpty ? SenderID.valid(senderId).map { "sender-id:" + $0 } ?? "" : label
        let eligible = !sender.isEmpty && margin.shareProvenance.map(MarginShareProvenance.isValidToken) == true
        return CopyKey(
            sender: sender, fingerprint: Fingerprint(margin), placeless: Fingerprint(margin, withPlace: false),
            shape: PlaceShape(margin.anchorEvidence),
            packetIdentity: eligible ? nil : MarginPacketIdentity(packageDigest: packageDigest, packageScopedId: margin.packageScopedId))
    }

    public struct Plan: Equatable, Sendable {
        /// The packet's Margins the listener doesn't hold yet, in packet order.
        public var newMargins: [ImportedCommentaryInterjection]
        /// Held Margins the packet carries again, with the identities that packet gives them.
        public var identitiesByHeldMargin: [String: [MarginPacketIdentity]]
        /// The packet's copy of each held Margin it carries again, so the held one can follow the sender's newest
        /// read-aloud choice (#3452).
        public var incomingByHeldMargin: [String: ImportedCommentaryInterjection] = [:]
        /// The layer holding the first Margin the packet carries again, if any.
        public var firstHeldLayerId: String?
    }

    /// Splits a packet's Margins into new ones and ones already held. `held` is every Margin of the
    /// same sender on the same item, oldest first; each held Margin answers for at most one of the
    /// packet's Margins, so a sender who really did say the same thing twice at the same place keeps both.
    public static func plan(
        packageDigest: String,
        incoming: [ImportedCommentaryInterjection],
        held: [(layerId: String, margin: ImportedCommentaryInterjection)]
    ) -> Plan {
        var heldByFingerprint: [Fingerprint: [(layerId: String, margin: ImportedCommentaryInterjection)]] = [:]
        for entry in held where entry.margin.shareProvenance.map(MarginShareProvenance.isValidToken) == true {
            heldByFingerprint[Fingerprint(entry.margin), default: []].append(entry)
        }
        var plan = Plan(newMargins: [], identitiesByHeldMargin: [:], incomingByHeldMargin: [:], firstHeldLayerId: nil)
        var matchedHeldIds: Set<String> = []
        for margin in incoming {
            let fingerprint = Fingerprint(margin)
            let match: (layerId: String, margin: ImportedCommentaryInterjection)
            guard margin.shareProvenance.map(MarginShareProvenance.isValidToken) == true else {
                plan.newMargins.append(margin)
                continue
            }
            if var candidates = heldByFingerprint[fingerprint]?.filter({ !matchedHeldIds.contains($0.margin.id) }),
               !candidates.isEmpty {
                match = candidates.removeFirst()
                heldByFingerprint[fingerprint] = candidates
            } else if let widened = held.first(where: {
                !matchedHeldIds.contains($0.margin.id) && isSamePointMargin($0.margin, margin)
            }) {
                match = widened
            } else {
                plan.newMargins.append(margin)
                continue
            }
            matchedHeldIds.insert(match.margin.id)
            plan.identitiesByHeldMargin[match.margin.id, default: []].append(
                MarginPacketIdentity(packageDigest: packageDigest, packageScopedId: margin.packageScopedId)
            )
            plan.incomingByHeldMargin[match.margin.id] = margin
            if plan.firstHeldLayerId == nil { plan.firstHeldLayerId = match.layerId }
        }
        return plan
    }

    /// A sender's build from before #5558 sent a Margin made at a point (read to the end, or during a narration aside or
    /// overview) as a zero-width anchor with no quote; from #5558 on it sends the same Margin as a sentence with its quote
    /// and wider offsets. Re-shared after the update, it must still land on the copy the friend holds (audit on
    /// 0706e54), not arrive as a second one, and a held copy nothing placed takes the place the resend found
    /// (`takePlacement`, audit on 79478df). Everything else must be the same: the share token (one per Margin of one
    /// sender's session, so a different Margin never has it), the words, the recording's length, the reply links, the
    /// anchor type and the context around the point. Only the offsets and the quote may differ, and only from a held
    /// point with no quote to a non-empty range with one, in either packet. The offsets are not compared: the sentence sent
    /// starts at the point's first non-blank character, or at the very end ends before trailing blanks, so the point can
    /// sit a few blanks outside the range.
    ///
    /// The relation is symmetric (`isSamePointMargin`): a friend may open the newer packet first and the older one after
    /// (audit on 79478df), and either order must keep one copy.
    /// The co-op packet check compares the same pairs through `CopyKey` (#5580).
    static func isSamePointMargin(_ lhs: ImportedCommentaryInterjection, _ rhs: ImportedCommentaryInterjection) -> Bool {
        guard let token = lhs.shareProvenance, MarginShareProvenance.isValidToken(token), rhs.shareProvenance == token,
              PlaceShape.isPointAndSentence(PlaceShape(lhs.anchorEvidence), PlaceShape(rhs.anchorEvidence)) else { return false }
        return Fingerprint(lhs, withPlace: false) == Fingerprint(rhs, withPlace: false)
    }

    /// A packet already held arrives again through a share link (the same file opened from a link, or a link opened
    /// after the file): the held layer keeps the link, so Report this link shows on it (#2846). A layer that has a
    /// link keeps its first one, a deleted layer is left alone, and a value that is not a link id changes nothing.
    /// Call it after any other change to the layer, which would otherwise save an older copy over this one.
    public static func rememberShareLink(
        _ linkId: String?, onLayerWithDigest packageDigest: String, repository: ListeningSessionRepository
    ) throws {
        guard let linkId = linkId.flatMap(ShareLinkReport.validLinkId) else { return }
        // The read and the write are one transaction: the layer is read again under the write lock, so a Margin saved
        // or a repair finished between them is not overwritten with an older copy of the layer (#3409).
        let remember = {
            guard var held = try repository.loadImportedCommentaryLayer(packageDigest: packageDigest),
                  held.deletedAt == nil, held.shareLinkId == nil else { return }
            held.shareLinkId = linkId
            try repository.saveImportedCommentaryLayer(held)
        }
        try ImportedLayerChange.underWriteLock(on: repository, remember)
    }

    /// Artifact-only layers still need the app's podcast placement pass after commentary deduplication.
    public static func hasLayerArtifacts(_ layer: ImportedCommentaryLayer) -> Bool {
        !(layer.listeningMapProposals ?? []).isEmpty
            || !(layer.editionFingerprintSpines ?? []).isEmpty
            || !(layer.transcriptPhraseSketches ?? []).isEmpty
            || !(layer.episodeMapEvidencePaths ?? [:]).isEmpty
    }

    /// Which held layers a packet may change (#1799, Design "Imports"). New Margins always go into the packet's own
    /// layer, and a Margin the listener already holds in any of the sender's layers (sent directly, or posted to any
    /// club) is never added again: it keeps whichever layer came first and counts once, there (Design, "Friend rows").
    /// The scope limits what the packet writes onto the held layers it repeats: a club post never gives its per-club
    /// sender id to a direct layer or another club's, so hiding a sender in one club, or the club id itself, never
    /// reaches past that club.
    public enum MergeScope: Equatable, Sendable {
        /// A file or a share link: any of the sender's layers except those a club owns.
        case direct(clubOwnedLayerIds: Set<String>)
        /// A club post: only the layers this club owns.
        case club(ownedLayerIds: Set<String>)

        public static let anyDirect = MergeScope.direct(clubOwnedLayerIds: [])

        func admits(_ layerId: String) -> Bool {
            switch self {
            case .direct(let clubOwned): !clubOwned.contains(layerId)
            case .club(let owned): owned.contains(layerId)
            }
        }
    }

    /// Imports a packet's layer, leaving out the Margins this sender already gave the listener on this item.
    /// Call it where the layer would otherwise go to `importCommentaryLayer`.
    public static func importLayer(
        _ layer: ImportedCommentaryLayer,
        interjections: [ImportedCommentaryInterjection],
        repository: ListeningSessionRepository,
        scope: MergeScope = .anyDirect
    ) throws -> ImportedCommentaryImportDisposition {
        // One transaction from the first read: the held layers and Margins below are read after the write lock is taken,
        // so a switch or repair that commits meanwhile is not saved over with an older copy (#3601). It also means a
        // failure partway leaves no back-filled id behind.
        try ImportedLayerChange.underWriteLock(on: repository) {
            try importLayerUnderWriteLock(layer, interjections: interjections, repository: repository, scope: scope)
        }
    }

    private static func importLayerUnderWriteLock(
        _ layer: ImportedCommentaryLayer,
        interjections: [ImportedCommentaryInterjection],
        repository: ListeningSessionRepository,
        scope: MergeScope
    ) throws -> ImportedCommentaryImportDisposition {
        let sender = layer.displayLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingSenderId = SenderID.valid(layer.senderId)
        // Without a sender, or without the item they landed on, there is nobody to compare against. A sender is a
        // display label or the phone's random sender id (#2846): a friend who never set a name sends no label, and
        // without the id every replies packet they sent again added all their earlier replies a second time (#5337).
        guard !sender.isEmpty || incomingSenderId != nil, let itemId = layer.itemId,
              try repository.loadImportedCommentaryLayer(packageDigest: layer.packageDigest) == nil else {
            return try repository.importCommentaryLayer(layer, interjections: interjections)
        }
        // A layer the listener deleted doesn't absorb a re-share, and neither does one whose source
        // didn't match: its Margins never play. The rest are this sender's when the label or the sender id is the
        // same. Neither alone merges a Margin: `plan` still needs the same share token, words and place. Every scope
        // compares against all of them, so a Margin that came both directly and through a club is held once (#1799).
        let layers = try repository.loadImportedCommentaryLayers(itemId: itemId).filter {
            guard $0.deletedAt == nil, $0.sourceResolutionStatus != .wrongSource else { return false }
            let sameLabel = !sender.isEmpty && $0.displayLabel?.trimmingCharacters(in: .whitespacesAndNewlines) == sender
            let sameSenderId = incomingSenderId != nil && SenderID.valid($0.senderId) == incomingSenderId
            return sameLabel || sameSenderId
        }
        var held: [(layerId: String, margin: ImportedCommentaryInterjection)] = []
        for heldLayer in layers {
            for margin in try repository.loadImportedCommentaryInterjections(layerId: heldLayer.id) {
                held.append((heldLayer.id, margin))
            }
        }
        let plan = plan(packageDigest: layer.packageDigest, incoming: interjections, held: held)
        guard let heldLayerId = plan.firstHeldLayerId else {
            return try repository.importCommentaryLayer(layer, interjections: interjections)
        }
        // A sender whose earlier packet carried no id (an older build) now has one. Give it to the layers holding
        // the Margins this packet repeats, so hiding that sender hides those too, and still works when the packet
        // brings nothing new (#2846). A Margin is "repeated" only when its share token matches too (`Fingerprint`
        // holds it, and a Margin without a valid token never matches), so a label and words alone never tie an id to
        // a layer (owner's call 2026-11-09). Keep it that way: take the layers from `plan`, never from the label or the sender id alone (#5337). The same goes for the share link this packet came through: a layer first
        // imported from a file, or through an older link, gets a Report this link action too (#2846). One loop and
        // one save per layer, so neither back-fill saves a stale copy over the other. Only layers the scope admits: a
        // club's sender id never lands on a direct layer or another club's (#1799).
        let matchedLayerIds = Set(held.filter { plan.identitiesByHeldMargin[$0.margin.id] != nil }.map(\.layerId))
            .filter(scope.admits)
        let senderId = SenderID.valid(layer.senderId)
        let linkId = layer.shareLinkId.flatMap(ShareLinkReport.validLinkId)
        for var heldLayer in layers where matchedLayerIds.contains(heldLayer.id) {
            var changed = false
            if let senderId, heldLayer.senderId == nil {
                heldLayer.senderId = senderId
                changed = true
            }
            if let linkId, heldLayer.shareLinkId == nil {
                heldLayer.shareLinkId = linkId
                changed = true
            }
            if changed { try repository.saveImportedCommentaryLayer(heldLayer) }
        }
        // Record the identities first. If the import below then fails, the held Margins merely know a
        // packet name they would have been given anyway; the other order could leave a reply orphaned.
        for entry in held {
            guard let identities = plan.identitiesByHeldMargin[entry.margin.id] else { continue }
            var margin = entry.margin
            if let incoming = plan.incomingByHeldMargin[entry.margin.id] {
                margin.followSenderReadAloud(of: incoming, arrivedAt: layer.importedAt)
                margin.followSenderLeadIn(of: incoming, arrivedAt: layer.importedAt)
                margin.takePlacement(of: incoming)
                // A held copy from an older packet has no landmark clips; a re-send that carries them lets a streamed
                // copy place it (#6017). Clips already held are kept: they were cut at the same point.
                if margin.landmarkClips == nil, let clips = incoming.landmarkClips { margin.landmarkClips = clips }
            }
            margin.alsoSharedAs = (margin.alsoSharedAs ?? []) + identities.filter { !(margin.alsoSharedAs ?? []).contains($0) }
            try repository.saveImportedCommentaryInterjection(margin)
        }
        // Even with no new commentary, save a layer that carries map/placement artifacts. The app
        // resolves maps from these layer fields, independently of its list of Margins.
        guard !plan.newMargins.isEmpty || hasLayerArtifacts(layer) else { return .duplicate(existingLayerId: heldLayerId) }
        return try repository.importCommentaryLayer(layer, interjections: plan.newMargins)
    }
}

extension ImportedCommentaryInterjection {
    /// A held copy the friend's build couldn't place takes the place a re-sent copy of it found (#5558, audit on 79478df):
    /// an older packet sent a Margin made at a point as a bare point that nothing placed, and the sender's newer build
    /// sends the sentence at that point, which does place. A held copy that is placed keeps its place, so a re-share
    /// never moves a Margin the friend already hears in the right spot.
    mutating func takePlacement(of incoming: ImportedCommentaryInterjection) {
        guard !SharedMarginPlacementStatus.isPlaced(resolution), SharedMarginPlacementStatus.isPlaced(incoming.resolution) else { return }
        resolution = incoming.resolution
    }

    /// A re-sent Margin can change the sender's read-aloud choice (#3452, #3472): the held copy follows an explicit choice in
    /// the newest packet, "off" or "on". A packet with no choice changes nothing, because the sender's app writes no key
    /// for the default, so a re-share that merely repeats an earlier Margin must not cancel the earlier choice (audit on
    /// 084da4b). The sender's app now remembers each Margin's last-sent choice and writes an explicit "on" only when that
    /// was "off", so an explicit "on" really is the sender turning it back on. The listener's own choice always wins and is
    /// left alone, and a Margin with a recording has no choice to change. The words, place and share provenance, not the
    /// choice, say it is the same Margin (`Fingerprint`), so a flip never makes a second copy.
    mutating func followSenderReadAloud(of incoming: ImportedCommentaryInterjection, arrivedAt: Date) {
        guard listenerReadAloud == nil, isWritten, let choice = incoming.senderReadAloud,
              choice != (senderReadAloud ?? true) else { return }
        senderReadAloud = incoming.senderReadAloud
        senderReadAloudAt = arrivedAt
    }

    /// A re-sent Margin can change how much of the episode the sender asks the friend to hear first (#4171): the held
    /// copy follows the length in the newest packet. A packet with no length changes nothing, because the sender's app
    /// writes no key for the default, so a re-share that merely repeats an earlier Margin must not cancel an earlier
    /// length. An explicit 20 000 really is the sender taking a length back, so it resets the copy to the default. No
    /// `isWritten` guard: spoken Margins have a run-up too. The length is not part of `Fingerprint`, so a change never
    /// makes a second copy.
    mutating func followSenderLeadIn(of incoming: ImportedCommentaryInterjection, arrivedAt: Date) {
        guard let length = incoming.senderLeadInMs, length != senderLeadInMs else { return }
        senderLeadInMs = length
        senderLeadInAt = arrivedAt
    }
}
