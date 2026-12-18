#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// A quote link's notes, kept (#6376, Design "After Keep"): one stop layer on the episode, the same kind a link list's
/// stops make (`ImportedCommentaryLayer+StopLayer.swift`), so the Margins tab, the silent-stop card and Skim take them
/// as they take any stop, and no packet, export or share link ever carries them (`isStopLayer`). One silent written
/// Margin per stop with a note, placed by its time in the listener's copy (`localMediaTimeMs`): the first stop where
/// the phone heard its quote, else its estimate; the others at their `at`.
///
/// Nothing is stored until the listener taps Keep. The same link kept twice is one layer (the digest).
public enum QuoteLinkStops {
    /// Where one stop sits in the listener's copy.
    public struct Place: Equatable, Sendable {
        public var mediaTimeMs: Int
        /// True when the phone heard the quote there; false for a guess (`at`, an estimate).
        public var heard: Bool

        public init(mediaTimeMs: Int, heard: Bool) {
            self.mediaTimeMs = mediaTimeMs
            self.heard = heard
        }
    }

    /// The digest that names the kept notes of `link` on `itemId`: the AI stop-layer prefix, then the SHA-256 of a
    /// marker, the item, `by` and every stop's number, quote and note. The same link on the same item is one layer.
    public static func digest(itemId: String, link: QuoteLink) -> String {
        let stops = link.stops.map { "\($0.number)\u{1F}\($0.quote ?? "")\u{1F}\($0.note ?? "")" }
        let text = (["quote-link", itemId, link.by ?? ""] + stops).joined(separator: "\u{1E}")
        let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + hash
    }

    /// Marks a kept quote link's layer in its `packageId`: its stops are placed by time, so the text placement pass
    /// (`StopLayerPlan.needsPlacement`) leaves it alone and never re-places them by text.
    public static let packageIdPrefix = "quote-link:"

    /// Whether `layer` holds a quote link's kept notes, placed by time.
    public static func isTimePlaced(_ layer: ImportedCommentaryLayer) -> Bool { layer.packageId.hasPrefix(packageIdPrefix) }

    /// The stops Keep stores: those with a note.
    public static func keptStops(of link: QuoteLink) -> [QuoteLink.Stop] { link.stops.filter { $0.note != nil } }

    /// Where each stop sits: stop 1 at `first` (heard, or the estimate), the others at their `at`. A stop with no place
    /// is stored unplaced.
    public static func places(link: QuoteLink, first: Place) -> [Int: Place] {
        var places: [Int: Place] = [:]
        for stop in link.stops {
            if stop.number == link.stops.first?.number {
                places[stop.number] = first
            } else if let atMs = stop.atMs {
                places[stop.number] = Place(mediaTimeMs: atMs, heard: false)
            }
        }
        return places
    }

    /// The layer and its stops, as new records with id `layerId`.
    public static func records(
        link: QuoteLink, itemId: String, identity: SharedItemIdentity, first: Place, layerId: String, now: Date
    ) -> (layer: ImportedCommentaryLayer, stops: [ImportedCommentaryInterjection]) {
        let digest = digest(itemId: itemId, link: link)
        let places = places(link: link, first: first)
        let layer = ImportedCommentaryLayer(
            id: layerId, itemId: itemId, packageDigest: digest, packageId: packageIdPrefix + digest, itemIdentity: identity,
            displayLabel: link.by, importedAt: now, integrityStatus: .integrityCheckedUnsigned,
            sourceResolutionStatus: places.isEmpty ? .unavailable : .resolved, isEnabled: true)
        let stops = keptStops(of: link).map { stop in
            ImportedCommentaryInterjection(
                id: "\(layerId):stop-\(stop.number)", layerId: layerId, packageScopedId: "stop-\(stop.number)", createdAt: now,
                anchorEvidence: PortableAnchorEvidence(
                    anchorType: .media, exactText: stop.quote, mediaTimeMs: places[stop.number]?.mediaTimeMs),
                approvedTranscript: stop.note ?? "",
                resolution: resolution(places[stop.number]),
                // Never "new": the listener asked for these.
                firstHeardAt: now,
                // Silent: never read in a voice, never a friend's.
                senderReadAloud: false)
        }
        return (layer, stops)
    }

    static func resolution(_ place: Place?) -> ImportedAnchorResolution {
        guard let place else { return ImportedAnchorResolution(evidenceClass: .unresolved) }
        return ImportedAnchorResolution(
            evidenceClass: place.heard ? .transcriptVerified : .timestampFallback,
            localMediaTimeMs: place.mediaTimeMs,
            confidence: place.heard ? 1 : nil)
    }

    public enum KeepResult: Equatable, Sendable {
        case added(layerId: String, count: Int)
        case restored(layerId: String, count: Int)
        case alreadyThere(layerId: String)
    }

    /// Keep: stores the notes, or brings back the same notes removed earlier. Off the main actor.
    @discardableResult
    public static func keep(
        link: QuoteLink, itemId: String, identity: SharedItemIdentity, first: Place, store: ListeningSessionRepository,
        now: Date, newLayerId: String = "link-notes-" + UUID().uuidString.lowercased()
    ) throws -> KeepResult {
        let count = keptStops(of: link).count
        if var same = try store.loadImportedCommentaryLayer(packageDigest: digest(itemId: itemId, link: link)) {
            if same.isLiveStopLayer { return .alreadyThere(layerId: same.id) }
            same.deletedAt = nil
            same.isEnabled = true
            try store.saveImportedCommentaryLayer(same)
            return .restored(layerId: same.id, count: count)
        }
        let made = records(link: link, itemId: itemId, identity: identity, first: first, layerId: newLayerId, now: now)
        switch try store.importCommentaryLayer(made.layer, interjections: made.stops) {
        case .duplicate(let existing): return .alreadyThere(layerId: existing)
        case .imported(let layerId, _): return .added(layerId: layerId, count: count)
        }
    }

    /// Whether this link's notes are already kept (live) on the item: the card then shows "Kept".
    public static func isKept(link: QuoteLink, itemId: String, store: ListeningSessionRepository) throws -> Bool {
        try store.loadImportedCommentaryLayer(packageDigest: digest(itemId: itemId, link: link))?.isLiveStopLayer == true
    }

    /// Undo: the layer leaves, the episode stays.
    public static func remove(layerId: String, store: ListeningSessionRepository, now: Date) throws {
        guard var layer = try store.loadImportedCommentaryLayer(id: layerId), layer.isStopLayer else { return }
        layer.deletedAt = now
        try store.saveImportedCommentaryLayer(layer)
    }
}
