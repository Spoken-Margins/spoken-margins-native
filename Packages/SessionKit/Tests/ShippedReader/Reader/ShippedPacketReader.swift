import Foundation
internal import ShippedSessionKit
internal import ShippedSessionKitSharing

/// The last shipped build's packet reader, for tests (#317).
///
/// Packets exported by a new build must import into the last shipped build (AGENTS.md), and that build's
/// reader rejects manifest keys it doesn't know. The frozen sources next to this file are that build's
/// SessionKit and SessionKitSharing (scripts/freeze-shipped-reader.sh). This API uses Foundation types
/// only, so the frozen modules' types never meet the current SessionKit's in a test.
public enum ShippedPacketReader {
    public static let build = "Build 29 (testflight/0.1-build-29, fcc4974)"

    public struct Rejected: Error, CustomStringConvertible {
        public let description: String
    }

    /// Reads a packet and imports it into an empty in-memory Library, as the shipped build does.
    /// Returns the package-scoped IDs (sorted) of the Margins the shipped build saved, read back from that Library's
    /// repository rather than from the parsed archive, so a Margin the importer drops on the way in is missing here.
    @discardableResult
    public static func importPacket(at packetURL: URL) throws -> [String] {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "shipped-reader-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let contents = try SpokenMarginsPackageArchive.read(from: packetURL, extractingAssetsTo: scratch)
            let repository = InMemorySessionRepository()
            let disposition = try SpokenMarginsPackageImporter.importPackage(contents, repository: repository)
            guard case .imported(let layerId, _) = disposition else {
                throw Rejected(description: "not imported: \(disposition)")
            }
            // Sorted: the repository orders ties on createdAt by a random local id, so its own order says nothing.
            return try repository.loadImportedCommentaryInterjections(layerId: layerId).map(\.packageScopedId).sorted()
        } catch {
            throw Rejected(description: "\(build) could not import \(packetURL.lastPathComponent): \(error)")
        }
    }

    /// Writes a text-only packet with the shipped build's exporter, from its manifest and artifact files as
    /// JSON. Tests use it for a packet a Build 29 sender could make that the current exporter refuses (#480).
    public static func writePacket(manifestJSON: Data, artifacts: [String: Data], to packetURL: URL) throws {
        let manifest = try SpokenMarginsPackageArchive.decodeManifest(manifestJSON)
        _ = try SpokenMarginsPackageArchive.write(
            PreparedSpokenMarginsPackage(manifest: manifest, artifactData: artifacts, assetFiles: [:]),
            to: packetURL
        )
    }

    /// A Margin as the shipped build saved it on import.
    public struct ImportedMargin: Equatable, Sendable {
        public let packageScopedId: String
        public let approvedTranscript: String
        /// Encoded with the shipped types after repository readback; no current types cross this boundary.
        public let anchorEvidenceJSON: Data?

        public init(packageScopedId: String, approvedTranscript: String, anchorEvidenceJSON: Data? = nil) {
            self.packageScopedId = packageScopedId
            self.approvedTranscript = approvedTranscript
            self.anchorEvidenceJSON = anchorEvidenceJSON
        }
    }

    /// Imports a packet as `importPacket(at:)` does, then reads back the Margins the shipped build saved.
    /// Anchor readback is opt-in to preserve the existing transcript-only comparisons.
    public static func importedMargins(at packetURL: URL, includingAnchorEvidence: Bool = false) throws -> [ImportedMargin] {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "shipped-reader-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let contents = try SpokenMarginsPackageArchive.read(from: packetURL, extractingAssetsTo: scratch)
            let repository = InMemorySessionRepository()
            guard case .imported(let layerId, _) = try SpokenMarginsPackageImporter.importPackage(
                contents, repository: repository) else {
                throw Rejected(description: "not imported")
            }
            return try repository.loadImportedCommentaryInterjections(layerId: layerId).map {
                ImportedMargin(
                    packageScopedId: $0.packageScopedId, approvedTranscript: $0.approvedTranscript,
                    anchorEvidenceJSON: includingAnchorEvidence ? try JSONEncoder().encode($0.anchorEvidence) : nil
                )
            }
        } catch {
            throw Rejected(description: "\(build) could not import \(packetURL.lastPathComponent): \(error)")
        }
    }

    /// Places a text anchor, as `importedMargins(at:includingAnchorEvidence:)` returns it, in `text` with the shipped
    /// build's own resolver; `senderText` is the sender's copy, whose exact-edition digest the packet carries. Returns
    /// the placed character range, or nil when that build leaves the Margin unplaced ("Couldn't place this one", #5558).
    public static func placeTextAnchor(anchorEvidenceJSON: Data, in text: String, senderText: String?) throws -> Range<Int>? {
        let anchor = try JSONDecoder().decode(PortableAnchorEvidence.self, from: anchorEvidenceJSON)
        let resolution = PortableArticleAnchorResolver.resolve(
            anchor: anchor, in: text,
            expectedExactEditionSHA256: senderText.map(PortableArticleAnchorResolver.exactEditionSHA256)
        )
        guard resolution.evidenceClass == .articleTextVerified,
              let start = resolution.localStartChar, let end = resolution.localEndChar, end > start else { return nil }
        return start..<end
    }

    /// Decodes a saved record payload with the shipped build's types and date format, as its
    /// SQLite store does on load. `kind` is the store's record kind. Returns the record's id.
    @discardableResult
    public static func decodeStoredRecord(kind: String, payload: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            switch kind {
            case "item": return try decoder.decode(Item.self, from: payload).id
            case "interjection": return try decoder.decode(Interjection.self, from: payload).id
            case "feed_entry": return try decoder.decode(FeedEntry.self, from: payload).id
            case "imported_commentary_layer": return try decoder.decode(ImportedCommentaryLayer.self, from: payload).id
            case "imported_commentary_interjection":
                return try decoder.decode(ImportedCommentaryInterjection.self, from: payload).id
            default: throw Rejected(description: "no shipped type for record kind \(kind)")
            }
        } catch let error as Rejected {
            throw error
        } catch {
            throw Rejected(description: "\(build) could not decode a saved \(kind): \(error)")
        }
    }

    /// One written Margin for `writeTextPacket`.
    public struct TextMargin: Sendable {
        public let packageScopedId: String
        public let transcript: String
        public let exactText: String

        public init(packageScopedId: String, transcript: String, exactText: String) {
            self.packageScopedId = packageScopedId
            self.transcript = transcript
            self.exactText = exactText
        }
    }

    /// Writes a text-only packet about a public article with the shipped build's own builder and
    /// archive writer, so a test can compare the current build's output with it byte for byte.
    public static func writeTextPacket(
        to url: URL,
        packageId: String,
        createdAt: Date,
        title: String,
        canonicalURL: String,
        senderDisplayLabel: String?,
        margins: [TextMargin]
    ) throws {
        let selections = margins.map { margin in
            ReviewedInterjectionSelection(
                packageScopedId: margin.packageScopedId,
                revision: InterjectionShareRevision(
                    id: "revision-\(margin.packageScopedId)", interjectionId: margin.packageScopedId,
                    itemId: "item", sessionId: "session", createdAt: createdAt,
                    approvedTranscript: margin.transcript, anchorBefore: "", anchorAfter: "",
                    status: .senderApproved
                ),
                anchor: PortableAnchorEvidence(anchorType: .text, exactText: margin.exactText),
                representation: .textOnly
            )
        }
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: packageId, createdAt: createdAt,
            item: SharedItemIdentity(itemType: .text, canonicalURL: canonicalURL, title: title),
            itemTransportSelection: .reference, selections: selections,
            senderDisplayLabel: senderDisplayLabel, suggestedRevealMode: .companion
        )
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
    }
}
