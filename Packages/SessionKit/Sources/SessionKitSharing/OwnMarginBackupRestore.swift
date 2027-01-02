import Foundation
import SessionKit

/// Puts one packet of the listener's own Margins backup back as their own Margins (#7233), as Android's restore does
/// (#7010). A backup's packets for the listener's own Margins carry no sender's name, as the web writes them (#4226); a
/// named packet in the same `.zip` is a friend's and goes through the ordinary import.
///
/// Only the backup route comes here, and only after the listener has said the Margins are theirs: a file with no name on
/// it proves nothing about who made it. A friend's file opened by itself never does.
///
/// A restore only adds. It writes ordinary `Interjection` rows and recordings, which every shipped build reads, and it
/// never replaces or deletes an own Margin or a recording.
public enum OwnMarginBackupRestore {
    public struct Restored: Equatable, Sendable {
        /// Margins put back, and those already in the Library.
        public let added: Int
        public let kept: Int
    }

    /// Where recordings sit under Application Support, beside the ones the phone makes.
    static let folder = "SpokenMargins/interjections"

    /// Whether the packet can be the listener's own: it names no sender and it holds Margins, not a Listening Map.
    public static func mayBeOwn(_ contents: VerifiedSpokenMarginsPackage) -> Bool {
        SharedPacketArrival.senderName(contents.manifest.senderDisplayLabel) == nil
            && !ListeningMapPacket.isMapPacket(contents.manifest)
            && !(contents.commentaryLayers.first?.interjections.isEmpty ?? true)
    }

    /// Adds the packet's Margins to `itemId` as the listener's own, leaving out those the item already holds.
    ///
    /// The layer an earlier build made of this very packet, as a friend with no name, is removed in the same
    /// transaction (Recently Deleted keeps it), unless it now holds more Margins than the packet does. No other layer is
    /// touched: the app can't tell whether an unnamed layer
    /// came from a backup or from a friend.
    public static func restore(
        _ contents: VerifiedSpokenMarginsPackage,
        itemId: String,
        localItem: SharedItemIdentity?,
        repository: SessionRepository & StructuredDocumentRepository,
        supportDirectory: URL,
        now: Date = Date()
    ) throws -> Restored {
        guard mayBeOwn(contents), let digest = contents.manifest.contentDigest,
              let commentary = contents.commentaryLayers.first else {
            throw SessionKitError.persistenceFailed("margins_backup_packet_is_not_own")
        }
        let item = try repository.loadItem(id: itemId)
        let places = localItem.map {
            ImportedItemResolver.resolve(
                item: contents.manifest.item, interjections: commentary.interjections, against: $0, itemText: item.text)
        }
        let replies = contents.conversations.first?.linksByPackageScopedId ?? [:]
        var copies: [URL] = []
        do {
            return try ImportedLayerChange.underWriteLock(on: repository) {
                let sessions = try repository.loadSessions(itemId: itemId)
                let own = try sessions.flatMap { try repository.loadInterjections(sessionId: $0.id) }
                    .filter { $0.status == "active" }
                var session = StoredSessionMargin.targetSession(in: sessions) ?? sessions.first
                var added = 0, kept = 0
                for record in commentary.interjections {
                    guard let representation = record.defaultRepresentation else { continue }
                    let voice = representation.assetId.flatMap { contents.extractedAssetURLs[$0] }
                    if own.contains(where: { isSame($0, record, representation, voice: voice, support: supportDirectory) }) {
                        kept += 1
                        continue
                    }
                    // Where its words are in this copy; the place it was made at when they can't be found.
                    let start = places?.anchorsByPackageScopedId[record.packageScopedId]?.localStartChar
                        ?? record.anchor.startChar ?? 0
                    if session == nil {
                        let made = newSession(for: item, createdAt: record.createdAt)
                        try repository.saveSession(made)
                        session = made
                    }
                    guard let session else { continue }
                    let words = SharedMarginPlaceholderWords.matches(representation.approvedTranscript)
                        ? nil : representation.approvedTranscript
                    var audioPath: String?
                    if let voice {
                        let path = "\(folder)/restored-\(UUID().uuidString.lowercased()).\(voice.pathExtension)"
                        let copy = supportDirectory.appending(path: path)
                        try FileManager.default.createDirectory(
                            at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                        copies.append(copy)
                        try FileManager.default.copyItem(at: voice, to: copy)
                        audioPath = path
                    }
                    let length = record.anchor.startChar.flatMap { from in record.anchor.endChar.map { max(0, $0 - from) } } ?? 0
                    let anchor = Anchor(
                        anchorType: record.anchor.anchorType,
                        startChar: start,
                        endChar: start + length,
                        anchorBefore: record.anchor.prefix ?? "",
                        anchorAfter: record.anchor.suffix ?? record.anchor.exactText ?? "",
                        mediaTimeMs: record.anchor.mediaTimeMs,
                        transcriptSegmentId: record.anchor.transcriptSegmentId
                    )
                    try repository.saveInterjection(Interjection(
                        id: "ij-restored-\(UUID().uuidString.lowercased())",
                        itemId: item.id,
                        sessionId: session.id,
                        targetType: .item,
                        targetId: item.id,
                        createdAt: record.createdAt,
                        roughPercent: percent(of: record, in: item, manifest: contents.manifest, start: start),
                        anchor: anchor,
                        audioPath: audioPath,
                        audioStatus: audioPath == nil ? "discarded" : "saved",
                        // With no words in the backup, the Margin offers Retry, as one whose words never came does.
                        transcriptionStatus: words == nil ? "failed" : "transcribed",
                        transcript: words,
                        cleanedTranscript: nil,
                        displayText: words,
                        status: "active",
                        anchorContextStatus: anchor.anchorBefore.isEmpty && anchor.anchorAfter.isEmpty ? .unavailable : .ready,
                        captureKind: audioPath == nil ? .written : nil,
                        replyTo: replies[record.packageScopedId]?.first
                    ))
                    added += 1
                }
                if let earlier = try repository.loadImportedCommentaryLayer(packageDigest: digest),
                   earlier.deletedAt == nil, SharedPacketArrival.senderName(earlier.displayLabel) == nil,
                   try repository.loadImportedCommentaryInterjections(layerId: earlier.id).count
                       <= commentary.interjections.count {
                    try ImportedLayerChange.apply(toLayerWithId: earlier.id, on: repository) { $0.deletedAt = now }
                }
                return Restored(added: added, kept: kept)
            }
        } catch {
            // The rows were rolled back, so no Margin names these.
            for copy in copies { try? FileManager.default.removeItem(at: copy) }
            throw error
        }
    }

    /// How far into the item the Margin sits, worked out here: on audio, from its time and this copy's length, as a
    /// recorded Margin's is. A packet need not carry a percent, and nothing repairs one on a restored Margin's own session.
    private static func percent(
        of record: SharedInterjectionPackageRecord, in item: Item, manifest: SpokenMarginsPackageManifest, start: Int
    ) -> Int {
        if let time = record.anchor.mediaTimeMs, let length = item.media?.durationMs ?? manifest.item.durationMs, length > 0 {
            return max(0, min(100, Int(Double(max(0, time)) / Double(length) * 100)))
        }
        if let rough = record.anchor.roughPercent { return rough }
        let text = item.text ?? ""
        return text.isEmpty ? 0 : min(100, start * 100 / text.count)
    }

    /// The same Margin, still here or restored before: the one the packet was made from, or the same moment with the
    /// same recording or words. The time alone isn't enough, since a packet's times are whole seconds.
    private static func isSame(
        _ own: Interjection, _ record: SharedInterjectionPackageRecord, _ representation: SharedInterjectionRepresentation,
        voice: URL?, support: URL
    ) -> Bool {
        if let origin = MarginShareProvenance.token(representationID: representation.id),
           origin == MarginShareProvenance.token(sessionId: own.sessionId, interjectionId: own.id) { return true }
        guard abs(own.createdAt.timeIntervalSince(record.createdAt)) <= 1 else { return false }
        if let voice {
            guard let path = own.audioPath else { return false }
            let stored = path.hasPrefix("/") ? URL(fileURLWithPath: path) : support.appending(path: path)
            return FileManager.default.contentsEqual(atPath: stored.path, andPath: voice.path)
        }
        // As it reads now, or as it was before the listener fixed its words: the backup still holds the first words.
        let words = representation.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        return [own.displayText, own.transcript].contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines) == words }
    }

    /// An item the listener has never played has no session to hold a Margin. This one only holds them: it is set aside
    /// (`abandoned`), so neither Continue nor the next launch picks it over what the listener was listening to, and
    /// playing the item starts as it would have.
    private static func newSession(for item: Item, createdAt: Date) -> Session {
        var session = SessionEngine.pausedMediaSession(for: item, atMediaTimeMs: 0, now: createdAt) ?? Session(
            id: "session-\(item.id)-\(UUID().uuidString)", itemId: item.id, createdAt: createdAt, updatedAt: createdAt,
            completedAt: nil, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: item.id, position: Position(charOffset: 0, mediaTimeMs: nil, chapterId: nil),
            completionPercent: 0, playbackRate: 1
        )
        session.phase = .abandoned
        session.updatedAt = createdAt
        return session
    }
}
