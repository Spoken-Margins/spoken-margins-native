import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// Puts one packet of the listener's own backup back as their own Margins (#7010). A backup's packets carry no sender's
/// name, as the web's don't (#4226); a named one in the same `.zip` is a friend's and goes through `sharing.accept`.
///
/// A friend's file opened by itself never comes here: only "Restore from a backup" and "Open as a Margins backup" do.
enum BackupRestore {
    struct Restored: Encodable {
        let itemId: String
        /// Margins put back, and those already in the Library.
        let added: Int
        let kept: Int
    }

    static let table: [String: CoreHandler] = [
        "sharing.restoreOwn": method { (input: PacketHandlers.Accept) in try await restore(input) },
    ]

    private static func restore(_ input: PacketHandlers.Accept) async throws -> Restored {
        let context = try CoreContext.current()
        let store = context.store
        let folder = context.cache.appendingPathComponent("restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = try PacketHandlers.readPacket(input.path, into: folder)
        guard SharedPacketArrival.senderName(contents.manifest.senderDisplayLabel) == nil else {
            throw CoreFailure("not_yours", "This file holds a friend's Margins.")
        }
        guard let digest = contents.manifest.contentDigest, let commentary = contents.commentaryLayers.first else {
            throw CoreFailure("fileDamaged", "This file couldn't be opened.")
        }
        let (item, local) = try await PacketHandlers.destination(for: contents, chosen: input.itemId, store: store)
        let places = ImportedItemResolver.resolve(
            item: contents.manifest.item, interjections: commentary.interjections, against: local, itemText: item.text)
        let replies = contents.conversations.first?.linksByPackageScopedId ?? [:]
        let units = UTF16Offsets(item.text ?? "")
        let here = try store.loadInterjections(itemId: item.id).filter { $0.status == "active" }

        var added = 0, kept = 0
        for record in commentary.interjections {
            guard let representation = record.defaultRepresentation else { continue }
            let voice = representation.assetId.flatMap { contents.extractedAssetURLs[$0] }
            if here.contains(where: { isSame($0, record, representation, voice: voice, files: context.files) }) {
                kept += 1
                continue
            }
            // Where its words are in this copy; the sender's own place when they can't be found, never the beginning.
            let start = places.anchorsByPackageScopedId[record.packageScopedId]?.localStartChar ?? record.anchor.startChar
            let place = MarginHandlers.Place(mediaTimeMs: record.anchor.mediaTimeMs, charStart: start.map(units.offset))
            let words = SharedMarginPlaceholderWords.matches(representation.approvedTranscript) ? nil : representation.approvedTranscript
            let saved: String
            if let voice {
                let stored = try keep(voice, files: context.files)
                do {
                    saved = try MarginHandlers.add(itemId: item.id, place: place, replyToId: nil) { engine, capture in
                        try engine.saveSpokenInterjection(captureId: capture.id, audioRef: stored)
                        return engine.lastSavedSpokenInterjection
                    }
                } catch {
                    try? FileManager.default.removeItem(at: MarginHandlers.resolve(stored, files: context.files))
                    throw error
                }
            } else {
                saved = try MarginHandlers.add(itemId: item.id, place: place, replyToId: nil) { engine, capture in
                    try engine.saveWrittenInterjection(captureId: capture.id, text: representation.approvedTranscript)
                    return engine.lastSavedWrittenInterjection
                }
            }
            let key = try MarginHandlers.ownKey(saved)
            _ = try store.updateInterjection(id: key.margin, sessionId: key.session) { margin in
                margin.createdAt = record.createdAt
                margin.replyTo = replies[record.packageScopedId]?.first
                guard voice != nil else { return }
                margin.transcript = words
                margin.displayText = words
                // With no words in the backup, the Margin offers Retry, as one whose words never came does.
                margin.transcriptionStatus = words == nil ? "failed" : "transcribed"
            }
            added += 1
        }
        try clearVersion1Copies(of: contents, digest: digest, itemId: item.id, context: context)
        return Restored(itemId: item.id, added: added, kept: kept)
    }

    /// Version 1 restored a backup as a friend's Margins, and the listener has these as their own now. A second backup
    /// restored on version 1 added only the Margins it didn't share with the first, so this packet's Margins can sit in
    /// an earlier backup's layer. Only an unnamed layer with this backup's own sender id is touched, never a friend's.
    private static func clearVersion1Copies(
        of contents: VerifiedSpokenMarginsPackage, digest: String, itemId: String, context: CoreContext
    ) throws {
        let store = context.store
        let sender = SenderID.valid(contents.senderIdentities.first?.senderId)
        let tokens = Set((contents.commentaryLayers.first?.interjections ?? []).compactMap {
            $0.defaultRepresentation.flatMap { MarginShareProvenance.token(representationID: $0.id) }
        })
        var keeper = HiddenSendersKeeper(directory: context.files.appendingPathComponent("SpokenMargins/Senders"))
        for layer in try store.loadImportedCommentaryLayers(itemId: itemId) where layer.deletedAt == nil {
            let held = try store.loadImportedCommentaryInterjections(layerId: layer.id)
            var copies = held
            if layer.packageDigest != digest {
                guard let sender, SenderID.valid(layer.senderId) == sender,
                      SharedPacketArrival.senderName(layer.displayLabel) == nil else { continue }
                copies = held.filter { $0.shareProvenance.map(tokens.contains) ?? false }
                if copies.isEmpty { continue }
            }
            if copies.count == held.count {
                try ImportedLayerChange.apply(toLayerWithId: layer.id, on: store) { $0.deletedAt = Date() }
            } else {
                // The rest of that backup isn't in this one, so it stays until its own backup is restored.
                for copy in copies { _ = keeper.hideMargin(copy.id, senderLabel: layer.displayLabel, text: copy.approvedTranscript) }
            }
        }
    }

    /// The same Margin, still here or restored before: the one the packet was made from, or the same moment with the
    /// same recording or words. The time alone isn't enough, since a packet's times are whole seconds.
    private static func isSame(
        _ own: Interjection, _ record: SharedInterjectionPackageRecord, _ representation: SharedInterjectionRepresentation,
        voice: URL?, files: URL
    ) -> Bool {
        if let origin = MarginShareProvenance.token(representationID: representation.id),
           origin == MarginShareProvenance.token(sessionId: own.sessionId, interjectionId: own.id) { return true }
        guard abs(own.createdAt.timeIntervalSince(record.createdAt)) <= 1 else { return false }
        if let voice {
            return own.audioPath.map { FileManager.default.contentsEqual(
                atPath: MarginHandlers.resolve($0, files: files).path, andPath: voice.path) } ?? false
        }
        return own.displayText?.trimmingCharacters(in: .whitespacesAndNewlines) == representation.approvedTranscript
    }

    /// Beside the recordings the phone makes, under a name of its own.
    private static func keep(_ voice: URL, files: URL) throws -> String {
        let folder = files.appendingPathComponent("SpokenMargins/interjections")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("restored-\(UUID().uuidString.lowercased()).\(voice.pathExtension)")
        try FileManager.default.copyItem(at: voice, to: copy)
        return try MarginHandlers.storedPath(copy.path)
    }
}
