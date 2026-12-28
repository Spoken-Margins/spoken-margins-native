import Foundation

/// Listening for a link-list stop on a podcast (#6505, "the same listening plan" as a quote link). A stop placed by a
/// transcript or the AI's guess is often minutes off. When the listener goes to it, the phone listens for its quote in
/// their own copy, and the stop keeps where it was heard for next time. Nothing moves in the player, and the stop stays
/// "About here": a podcast stop is never made exact (`docs/link-list-format.md`, "Stops", rule 9).
///
/// Never at import or in the background: only the listener's own go-to fetches audio.
public enum StopHearing {
    private static let prefix = "stop.heard."

    /// Records which copy the stop was heard in. `copy` names a downloaded file (its size), nil is a stream. A stop
    /// heard in another copy is listened for again: a new download or the next stream may carry other ads.
    public static func version(copy: String?) -> String {
        copy.map { "\(prefix)file.v1/\($0)" } ?? "\(prefix)stream.v1"
    }

    public struct Request: Equatable, Sendable {
        public let quote: String
        public let estimateMs: Int

        public init(quote: String, estimateMs: Int) {
            self.quote = quote
            self.estimateMs = estimateMs
        }
    }

    public static func isHeard(_ resolution: ImportedAnchorResolution) -> Bool {
        resolution.algorithmVersion.hasPrefix(prefix)
    }

    /// What to listen for after the listener goes to `stop`, or nil. `copy` as in `version(copy:)`.
    public static func request(
        for stop: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, copy: String?
    ) -> Request? {
        // A taster's stop and a quote link's kept note are listened for by their own doors.
        guard layer.isLiveStopLayer, !PodcastTasterStops.isTimePlaced(layer), !QuoteLinkStops.isTimePlaced(layer),
              wants(stop.resolution, copy: copy), let estimateMs = stop.resolution.localMediaTimeMs,
              let quote = stop.anchorEvidence.exactText, !quote.isEmpty else { return nil }
        return Request(quote: quote, estimateMs: estimateMs)
    }

    public static func resolution(startMs: Int, copy: String?) -> ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .timestampFallback, localMediaTimeMs: max(0, startMs), algorithmVersion: version(copy: copy))
    }

    /// Stores where the stop was heard. False when the listener removed or turned off its set while the phone was
    /// listening, or the new time would put it before or after another of the item's stops than it was: Next Stop and
    /// "3 of 5" count stops in time order, and moving one past another would skip it.
    public static func moveToHeard(
        startMs: Int, copy: String?, stopId: String, layerId: String, store: ListeningSessionRepository
    ) throws -> Bool {
        guard let layer = try store.loadImportedCommentaryLayer(id: layerId), layer.isLiveStopLayer,
              var stop = try store.loadImportedCommentaryInterjections(layerId: layerId).first(where: { $0.id == stopId }),
              wants(stop.resolution, copy: copy),
              let oldMs = stop.resolution.localMediaTimeMs else { return false }
        for other in try store.loadImportedCommentaryLayers(itemId: layer.itemId ?? "") where other.isLiveStopLayer {
            for neighbour in try store.loadImportedCommentaryInterjections(layerId: other.id) where neighbour.id != stopId {
                guard let ms = neighbour.resolution.localMediaTimeMs else { continue }
                if (ms < oldMs) != (ms < startMs) { return false }
            }
        }
        stop.resolution = resolution(startMs: startMs, copy: copy)
        try store.saveImportedCommentaryInterjection(stop)
        return true
    }

    /// An audio place (a time, no character) that is a guess, not heard in this very copy.
    private static func wants(_ resolution: ImportedAnchorResolution, copy: String?) -> Bool {
        resolution.localStartChar == nil && resolution.localMediaTimeMs != nil && resolution.isApproximatePlacement
            && resolution.algorithmVersion != version(copy: copy)
    }
}
