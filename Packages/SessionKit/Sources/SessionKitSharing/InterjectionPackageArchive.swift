#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import SessionKit
import ZIPFoundation
#if canImport(AudioToolbox)
import AudioToolbox
#endif
#if canImport(ShazamKit)
import ShazamKit
#endif

public enum SpokenMarginsPackageArchiveError: Error, Equatable, LocalizedError {
    case malformedArchive
    case packageTooLarge
    case invalidEntry(String)
    case duplicateEntry(String)
    case manifestMissing
    case manifestTooLarge
    case unsupportedSchema(String)
    case unsupportedRequiredCapability(String)
    case invalidManifest(String)
    case invalidDigest
    case invalidAsset(String)
    case audioTooLarge(String)
    case audioTooLong(String)
    case excessiveCompression(String)

    public var errorDescription: String? {
        switch self {
        case .malformedArchive: return "This is not a readable Spoken Margins package."
        case .packageTooLarge: return "This Spoken Margins file is larger than 100 MB."
        case .invalidEntry(let path): return "The package contains an unsafe entry: \(path)."
        case .duplicateEntry(let path): return "The package contains a duplicate entry: \(path)."
        case .manifestMissing: return "The package has no manifest."
        case .manifestTooLarge: return "The package manifest is too large."
        case .unsupportedSchema(let schema): return "This package version is not supported: \(schema)."
        case .unsupportedRequiredCapability(let capability): return "This package requires an unsupported capability: \(capability)."
        case .invalidManifest(let reason): return "The package manifest is invalid: \(reason)."
        case .invalidDigest: return "The package changed after it was exported."
        case .invalidAsset(let path): return "A package asset is unreadable: \(path)."
        case .audioTooLarge(let path): return "A voice asset is too large: \(path)."
        case .audioTooLong(let path): return "A voice asset is longer than 10 minutes: \(path)."
        case .excessiveCompression(let path): return "The package has an unsafe compression ratio: \(path)."
        }
    }
}

/// What a listener is told when a `.spokenmargins` file can't be opened (#1968). The technical wording in
/// `errorDescription` ("manifest", "capability", paths) stays for diagnostics and bug reports.
extension SpokenMarginsPackageArchiveError {
    public enum ListenerOutcome: Equatable, Sendable, CaseIterable {
        /// The file is fine but uses something this version doesn't know.
        case needsNewerApp
        /// The file is bigger than the app opens.
        case tooLarge
        /// The file is unreadable, changed in transit, or unsafe.
        case damaged
        /// The file may be fine, but it doesn't line up with what is in the listener's own Library (a missing or
        /// different audio file or edition). `invalidManifest` and `invalidAsset` are thrown for these local
        /// faults as well as for real archive faults, so neither can honestly be called "damaged".
        case doesNotMatchLibrary

        public var message: String {
            switch self {
            // The #3247 words (#3291). The file can't be read, so the sender's name isn't known here.
            case .needsNewerApp: "Your friend made this with a newer Spoken Margins. Update the app to hear it."
            case .tooLarge: "This file is bigger than Spoken Margins can open. Ask your friend to send fewer Margins at a time."
            case .damaged: "This file couldn't be opened. It may have been damaged on the way. Ask your friend to send it again."
            case .doesNotMatchLibrary: "These Margins don't match what is in your Library. Check you have the same copy and edition, then open them again. If it still fails, ask your friend to send them again."
            }
        }
    }

    public var listenerOutcome: ListenerOutcome {
        switch self {
        case .unsupportedSchema, .unsupportedRequiredCapability: .needsNewerApp
        case .packageTooLarge, .audioTooLarge, .audioTooLong: .tooLarge
        case .invalidManifest, .invalidAsset: .doesNotMatchLibrary
        case .malformedArchive, .invalidEntry, .duplicateEntry, .manifestMissing, .manifestTooLarge,
             .invalidDigest, .excessiveCompression: .damaged
        }
    }

    public var listenerMessage: String { listenerOutcome.message }
}

/// A package value that can only be created by a successful archive read.
public struct VerifiedSpokenMarginsPackage: Sendable {
    public let manifest: SpokenMarginsPackageManifest
    public let commentaryLayers: [SharedCommentaryLayerArtifact]
    public let listeningMapProposals: [PortableListeningMapProposalArtifact]
    public let editionFingerprintSpines: [EditionFingerprintSpineArtifact]
    public let transcriptPhraseSketches: [TranscriptPhraseSketchArtifact]
    public let embeddedTextItems: [EmbeddedTextItemArtifact]
    /// Reply links (#472). Empty for a packet without replies.
    public let conversations: [MarginConversationArtifact]
    /// The sender's random id (#2846). Empty for a packet from a build that doesn't write one.
    public let senderIdentities: [SenderIdentityArtifact]
    /// The open fingerprints before each podcast Margin (#6017). Nil for a packet without the optional part, or one
    /// this build can't use.
    public let landmarkFingerprints: LandmarkFingerprintArtifact?
    public let extractedAssetURLs: [String: URL]

    init(
        manifest: SpokenMarginsPackageManifest,
        commentaryLayers: [SharedCommentaryLayerArtifact],
        listeningMapProposals: [PortableListeningMapProposalArtifact],
        editionFingerprintSpines: [EditionFingerprintSpineArtifact],
        transcriptPhraseSketches: [TranscriptPhraseSketchArtifact],
        embeddedTextItems: [EmbeddedTextItemArtifact],
        conversations: [MarginConversationArtifact] = [],
        senderIdentities: [SenderIdentityArtifact] = [],
        landmarkFingerprints: LandmarkFingerprintArtifact? = nil,
        extractedAssetURLs: [String: URL]
    ) {
        self.landmarkFingerprints = landmarkFingerprints
        self.manifest = manifest
        self.commentaryLayers = commentaryLayers
        self.listeningMapProposals = listeningMapProposals
        self.editionFingerprintSpines = editionFingerprintSpines
        self.transcriptPhraseSketches = transcriptPhraseSketches
        self.embeddedTextItems = embeddedTextItems
        self.conversations = conversations
        self.senderIdentities = senderIdentities
        self.extractedAssetURLs = extractedAssetURLs
    }
}

public enum SpokenMarginsPackageArchive {
    public static let fileExtension = "spokenmargins"
    public static let uniformTypeIdentifier = "com.spokenmargins.package"
    public static let mimeType = "application/vnd.spokenmargins.package+zip"
    public static let schemaVersion = "spoken-margins.package.v1"

    /// Also the cap on one packet inside a Margins backup `.zip` (`MarginsBackupArchive`, #4719).
    static let maximumPackageBytes: UInt64 = 100 * 1_024 * 1_024
    private static let maximumManifestBytes: UInt64 = 1 * 1_024 * 1_024
    private static let maximumArtifactBytes: UInt64 = 5 * 1_024 * 1_024
    private static let maximumAudioBytes: UInt64 = 20 * 1_024 * 1_024
    private static let maximumEvidenceBytes: UInt64 = 1 * 1_024 * 1_024
    private static let maximumInterjections = 50
    private static let maximumCompressionRatio: UInt64 = 100
    private static let fixedArchiveDate = Date(timeIntervalSince1970: 315_532_800)
    private static let supportedRequiredCapabilities: Set<String> = [
        SharedCommentaryLayerArtifact.schemaVersion,
        EmbeddedTextItemArtifact.schemaVersion,
        ListeningMapPacket.capability
    ]

    public static func write(
        _ prepared: PreparedSpokenMarginsPackage,
        to destinationURL: URL
    ) throws -> SpokenMarginsPackageManifest {
        var manifest = prepared.manifest
        manifest.contentDigest = nil
        try validateDescriptorInputs(
            manifest: manifest,
            artifactData: prepared.artifactData,
            assetPaths: Set(prepared.assetFiles.keys)
        )
        let assetData = try loadExportAssets(manifest: manifest, assetFiles: prepared.assetFiles)
        for index in manifest.artifacts.indices {
            let path = manifest.artifacts[index].path
            guard let data = prepared.artifactData[path] else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("artifact data is absent: \(path)")
            }
            manifest.artifacts[index].byteCount = data.count
            manifest.artifacts[index].sha256 = sha256(data)
        }
        for index in manifest.assets.indices {
            let path = manifest.assets[index].path
            guard let data = assetData[path] else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("asset data is absent: \(path)")
            }
            manifest.assets[index].byteCount = data.count
            manifest.assets[index].sha256 = sha256(data)
        }
        let decoded = try decodeKnownArtifacts(manifest: manifest, artifactData: prepared.artifactData)
        try validateManifestBoundary(
            manifest,
            commentaryLayers: decoded.commentary,
            proposals: decoded.proposals,
            fingerprintSpines: decoded.fingerprintSpines,
            phraseSketches: decoded.phraseSketches,
            embeddedTextItems: decoded.embeddedTextItems,
            conversations: decoded.conversations,
            senderIdentities: decoded.senderIdentities,
            requireDigest: false
        )
        let previewData = Data(previewMarkdown(
            manifest,
            commentaryLayers: decoded.commentary,
            listeningMapProposals: decoded.proposals,
            editionFingerprintSpines: decoded.fingerprintSpines,
            transcriptPhraseSketches: decoded.phraseSketches,
            embeddedTextItems: decoded.embeddedTextItems
        ).utf8)
        manifest.contentDigest = try digest(
            manifest: manifest,
            previewData: previewData,
            artifactData: prepared.artifactData,
            assetData: assetData
        )
        let manifestData = try encodeManifest(manifest)
        guard manifestData.count <= maximumManifestBytes else {
            throw SpokenMarginsPackageArchiveError.manifestTooLarge
        }

        let parentDirectory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let stagedURL = parentDirectory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).export-\(UUID().uuidString).tmp"
        )
        defer { try? FileManager.default.removeItem(at: stagedURL) }
        let archive = try Archive(url: stagedURL, accessMode: .create)
        try addDeflatedWithinReaderLimit(manifestData, path: "manifest.json", to: archive)
        try addDeflatedWithinReaderLimit(previewData, path: "preview.md", to: archive)
        for path in prepared.artifactData.keys.sorted() {
            try addDeflatedWithinReaderLimit(prepared.artifactData[path]!, path: path, to: archive)
        }
        for path in assetData.keys.sorted() {
            try add(assetData[path]!, path: path, to: archive, compression: .none)
        }
        let fileSize = try stagedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard UInt64(max(0, fileSize)) <= maximumPackageBytes else {
            throw SpokenMarginsPackageArchiveError.packageTooLarge
        }
        try commitStagedItem(stagedURL, to: destinationURL)
        return manifest
    }

    public static func read(
        from packageURL: URL,
        extractingAssetsTo destinationDirectory: URL
    ) throws -> VerifiedSpokenMarginsPackage {
        let fileSize = try packageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard UInt64(max(0, fileSize)) <= maximumPackageBytes else {
            throw SpokenMarginsPackageArchiveError.packageTooLarge
        }
        let archive: Archive
        do {
            archive = try Archive(url: packageURL, accessMode: .read)
        } catch {
            throw SpokenMarginsPackageArchiveError.malformedArchive
        }

        var seen: Set<String> = []
        var entryData: [String: Data] = [:]
        var totalUncompressed: UInt64 = 0
        for entry in archive {
            guard seen.insert(entry.path).inserted else {
                throw SpokenMarginsPackageArchiveError.duplicateEntry(entry.path)
            }
            guard entry.type == .file, isAllowedPackagePath(entry.path) else {
                throw SpokenMarginsPackageArchiveError.invalidEntry(entry.path)
            }
            let (nextTotal, overflowed) = totalUncompressed.addingReportingOverflow(entry.uncompressedSize)
            guard !overflowed, nextTotal <= maximumPackageBytes else {
                throw SpokenMarginsPackageArchiveError.packageTooLarge
            }
            totalUncompressed = nextTotal
            let (cap, tooLarge) = entrySizeLimit(for: entry.path)
            if entry.uncompressedSize > cap {
                throw tooLarge
            }
            if exceedsCompressionRatioLimit(
                uncompressedSize: entry.uncompressedSize, compressedSize: entry.compressedSize
            ) {
                throw SpokenMarginsPackageArchiveError.excessiveCompression(entry.path)
            }
            // The header's size is only a claim: count what the entry really inflates to and stop at it.
            var limit = ArchiveEntryByteLimit(declaredSize: entry.uncompressedSize, cap: cap)
            var overLimit = false
            var data = Data()
            data.reserveCapacity(Int(entry.uncompressedSize))
            do {
                _ = try archive.extract(entry) { chunk in
                    guard limit.admit(chunk.count) else {
                        overLimit = true
                        throw tooLarge
                    }
                    data.append(chunk)
                }
            } catch {
                throw overLimit ? tooLarge : SpokenMarginsPackageArchiveError.malformedArchive
            }
            entryData[entry.path] = data
        }

        guard let manifestData = entryData["manifest.json"] else {
            throw SpokenMarginsPackageArchiveError.manifestMissing
        }
        let manifest: SpokenMarginsPackageManifest
        do {
            try validateManifestJSONShape(manifestData)
            manifest = try decodeManifest(manifestData)
        } catch let error as SpokenMarginsPackageArchiveError {
            throw error
        } catch {
            throw SpokenMarginsPackageArchiveError.invalidManifest(String(describing: error))
        }
        try requireDistinctDescriptors(manifest)
        let expectedPaths = Set(["manifest.json", "preview.md"] + manifest.artifacts.map(\.path) + manifest.assets.map(\.path))
        guard expectedPaths == Set(entryData.keys) else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("declared entries do not match archive")
        }
        let artifactData = Dictionary(uniqueKeysWithValues: manifest.artifacts.compactMap { descriptor in
            entryData[descriptor.path].map { (descriptor.path, $0) }
        })
        let assetData = Dictionary(uniqueKeysWithValues: manifest.assets.compactMap { descriptor in
            entryData[descriptor.path].map { (descriptor.path, $0) }
        })
        try verifyDescriptors(manifest: manifest, artifactData: artifactData, assetData: assetData)
        let decoded = try decodeKnownArtifacts(manifest: manifest, artifactData: artifactData)
        // Export refuses a proposal that breaks the scene rules. Build 29 senders could include one (every
        // scene of theirs carries a summary), so import leaves it out rather than refusing their Margins (#480).
        let proposals = PortableListeningMapContract.forSharing(
            decoded.proposals, itemText: decoded.embeddedTextItems.first?.text)
        try validateManifestBoundary(
            manifest,
            commentaryLayers: decoded.commentary,
            proposals: proposals,
            fingerprintSpines: decoded.fingerprintSpines,
            phraseSketches: decoded.phraseSketches,
            embeddedTextItems: decoded.embeddedTextItems,
            conversations: decoded.conversations,
            senderIdentities: decoded.senderIdentities,
            requireDigest: true
        )
        guard let previewData = entryData["preview.md"] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("preview is absent")
        }
        guard manifest.contentDigest == (try digest(
            manifest: manifest,
            previewData: previewData,
            artifactData: artifactData,
            assetData: assetData
        )) else {
            throw SpokenMarginsPackageArchiveError.invalidDigest
        }
        let expectedPreview = Data(previewMarkdown(
            manifest,
            commentaryLayers: decoded.commentary,
            listeningMapProposals: decoded.proposals,
            editionFingerprintSpines: decoded.fingerprintSpines,
            transcriptPhraseSketches: decoded.phraseSketches,
            embeddedTextItems: decoded.embeddedTextItems
        ).utf8)
        guard previewData == expectedPreview else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("preview does not match package")
        }

        let parentDirectory = destinationDirectory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let stagedDirectory = parentDirectory.appendingPathComponent(
            ".\(destinationDirectory.lastPathComponent).import-\(UUID().uuidString)", isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: stagedDirectory) }
        try FileManager.default.createDirectory(at: stagedDirectory, withIntermediateDirectories: true)
        var stagedURLs: [String: URL] = [:]
        for descriptor in manifest.assets {
            guard let data = assetData[descriptor.path] else { continue }
            let stagedURL = stagedDirectory.appendingPathComponent(stagedFileName(for: descriptor))
            try data.write(to: stagedURL, options: Data.WritingOptions.atomic)
            try validateExtractedAsset(descriptor, at: stagedURL)
            stagedURLs[descriptor.id] = stagedURL
        }
        try commitStagedItem(stagedDirectory, to: destinationDirectory)
        let extractedURLs = Dictionary(uniqueKeysWithValues: stagedURLs.map { id, url in
            (id, destinationDirectory.appendingPathComponent(url.lastPathComponent))
        })
        return VerifiedSpokenMarginsPackage(
            manifest: manifest,
            commentaryLayers: decoded.commentary,
            listeningMapProposals: proposals,
            editionFingerprintSpines: decoded.fingerprintSpines,
            transcriptPhraseSketches: decoded.phraseSketches,
            embeddedTextItems: decoded.embeddedTextItems,
            conversations: decoded.conversations,
            senderIdentities: decoded.senderIdentities,
            landmarkFingerprints: decoded.landmarks,
            extractedAssetURLs: extractedURLs
        )
    }

    public static func encodeManifest(_ manifest: SpokenMarginsPackageManifest) throws -> Data {
        try encoder().encode(manifest)
    }

    public static func decodeManifest(_ data: Data) throws -> SpokenMarginsPackageManifest {
        try decoder().decode(SpokenMarginsPackageManifest.self, from: data)
    }

    public static func encodeArtifact<T: Encodable>(_ value: T) throws -> Data {
        try encoder(usesFractionalDates: false).encode(value)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = iso8601WithFractionalSeconds.date(from: value) ?? iso8601.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 date")
            }
            return date
        }
        return decoder
    }

    private static func encoder(usesFractionalDates: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if usesFractionalDates {
            encoder.dateEncodingStrategy = .custom { date, encoder in
                var container = encoder.singleValueContainer()
                try container.encode(iso8601WithFractionalSeconds.string(from: date))
            }
        } else {
            encoder.dateEncodingStrategy = .iso8601
        }
        return encoder
    }

    private static var iso8601WithFractionalSeconds: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    private static var iso8601: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    private static func validateDescriptorInputs(
        manifest: SpokenMarginsPackageManifest,
        artifactData: [String: Data],
        assetPaths: Set<String>
    ) throws {
        let artifactPaths = manifest.artifacts.map(\.path)
        let declaredAssetPaths = manifest.assets.map(\.path)
        guard Set(artifactPaths) == Set(artifactData.keys),
              Set(declaredAssetPaths) == assetPaths,
              Set(artifactPaths).count == artifactPaths.count,
              Set(declaredAssetPaths).count == declaredAssetPaths.count else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("descriptor paths do not match inputs")
        }
    }

    private static func loadExportAssets(
        manifest: SpokenMarginsPackageManifest,
        assetFiles: [String: URL]
    ) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for descriptor in manifest.assets {
            guard let url = assetFiles[descriptor.path], isAllowedPackagePath(descriptor.path) else {
                throw SpokenMarginsPackageArchiveError.invalidEntry(descriptor.path)
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                throw SpokenMarginsPackageArchiveError.invalidEntry(descriptor.path)
            }
            let maximum = descriptor.path.hasPrefix("assets/audio/") ? maximumAudioBytes : maximumEvidenceBytes
            guard UInt64(max(0, values.fileSize ?? 0)) <= maximum else {
                throw descriptor.path.hasPrefix("assets/audio/")
                    ? SpokenMarginsPackageArchiveError.audioTooLarge(descriptor.path)
                    : SpokenMarginsPackageArchiveError.invalidAsset(descriptor.path)
            }
            try validateExtractedAsset(descriptor, at: url)
            result[descriptor.path] = try Data(contentsOf: url, options: [.mappedIfSafe])
        }
        return result
    }

    private static func verifyDescriptors(
        manifest: SpokenMarginsPackageManifest,
        artifactData: [String: Data],
        assetData: [String: Data]
    ) throws {
        for descriptor in manifest.artifacts {
            guard let data = artifactData[descriptor.path], descriptor.byteCount == data.count, descriptor.sha256 == sha256(data) else {
                throw SpokenMarginsPackageArchiveError.invalidDigest
            }
        }
        for descriptor in manifest.assets {
            guard let data = assetData[descriptor.path], descriptor.byteCount == data.count, descriptor.sha256 == sha256(data) else {
                throw SpokenMarginsPackageArchiveError.invalidDigest
            }
        }
    }

    private static func decodeKnownArtifacts(
        manifest: SpokenMarginsPackageManifest,
        artifactData: [String: Data]
    ) throws -> (
        commentary: [SharedCommentaryLayerArtifact],
        proposals: [PortableListeningMapProposalArtifact],
        fingerprintSpines: [EditionFingerprintSpineArtifact],
        phraseSketches: [TranscriptPhraseSketchArtifact],
        embeddedTextItems: [EmbeddedTextItemArtifact],
        conversations: [MarginConversationArtifact],
        senderIdentities: [SenderIdentityArtifact],
        landmarks: LandmarkFingerprintArtifact?
    ) {
        var landmarks: LandmarkFingerprintArtifact?
        var commentary: [SharedCommentaryLayerArtifact] = []
        var proposals: [PortableListeningMapProposalArtifact] = []
        var fingerprintSpines: [EditionFingerprintSpineArtifact] = []
        var phraseSketches: [TranscriptPhraseSketchArtifact] = []
        var embeddedTextItems: [EmbeddedTextItemArtifact] = []
        var conversations: [MarginConversationArtifact] = []
        var senderIdentities: [SenderIdentityArtifact] = []
        for descriptor in manifest.artifacts {
            guard let data = artifactData[descriptor.path] else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("artifact is absent: \(descriptor.path)")
            }
            switch descriptor.kind {
            case SpokenMarginsArtifactKind.commentaryLayer:
                guard descriptor.schemaVersion == SharedCommentaryLayerArtifact.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion)
                }
                let value = try decoder().decode(SharedCommentaryLayerArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("commentary descriptor does not match artifact")
                }
                commentary.append(value)
            case SpokenMarginsArtifactKind.listeningMapProposal:
                guard descriptor.schemaVersion == PortableListeningMapProposalArtifact.schemaVersion else {
                    if descriptor.required { throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion) }
                    continue
                }
                let value = try decoder().decode(PortableListeningMapProposalArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("map descriptor does not match artifact")
                }
                proposals.append(value)
            case SpokenMarginsArtifactKind.editionFingerprintSpine:
                guard descriptor.schemaVersion == EditionFingerprintSpineArtifact.schemaVersion else {
                    if descriptor.required { throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion) }
                    continue
                }
                try validateFingerprintSpineJSONShape(data)
                let value = try decoder().decode(EditionFingerprintSpineArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("fingerprint spine descriptor does not match artifact")
                }
                fingerprintSpines.append(value)
            case SpokenMarginsArtifactKind.transcriptPhraseSketch:
                guard descriptor.schemaVersion == TranscriptPhraseSketchArtifact.schemaVersion else {
                    if descriptor.required { throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion) }
                    continue
                }
                try validatePhraseSketchJSONShape(data)
                let value = try decoder().decode(TranscriptPhraseSketchArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("phrase sketch descriptor does not match artifact")
                }
                phraseSketches.append(value)
            case SpokenMarginsArtifactKind.embeddedTextItem:
                guard descriptor.schemaVersion == EmbeddedTextItemArtifact.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion)
                }
                let value = try decoder().decode(EmbeddedTextItemArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("embedded item descriptor does not match artifact")
                }
                embeddedTextItems.append(value)
            case SpokenMarginsArtifactKind.conversation:
                guard descriptor.schemaVersion == MarginConversationArtifact.schemaVersion else {
                    if descriptor.required { throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion) }
                    continue
                }
                try validateConversationJSONShape(data)
                let value = try decoder().decode(MarginConversationArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("conversation descriptor does not match artifact")
                }
                conversations.append(value)
            case SpokenMarginsArtifactKind.senderIdentity:
                guard descriptor.schemaVersion == SenderIdentityArtifact.schemaVersion else {
                    if descriptor.required { throw SpokenMarginsPackageArchiveError.unsupportedSchema(descriptor.schemaVersion) }
                    continue
                }
                try validateSenderIdentityJSONShape(data)
                let value = try decoder().decode(SenderIdentityArtifact.self, from: data)
                guard value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("sender descriptor does not match artifact")
                }
                senderIdentities.append(value)
            case SpokenMarginsArtifactKind.landmarkFingerprints where !descriptor.required:
                // Optional help for placing podcast Margins (#6017): a part this build can't read is skipped, never a
                // reason to refuse the friend's Margins. Only the first one counts.
                guard landmarks == nil, descriptor.schemaVersion == LandmarkFingerprintArtifact.schemaVersion,
                      let value = try? decoder().decode(LandmarkFingerprintArtifact.self, from: data),
                      value.id == descriptor.id, value.schemaVersion == descriptor.schemaVersion else { continue }
                landmarks = value
            default:
                if descriptor.required {
                    throw SpokenMarginsPackageArchiveError.unsupportedRequiredCapability(descriptor.kind)
                }
            }
        }
        return (commentary, proposals, fingerprintSpines, phraseSketches, embeddedTextItems, conversations, senderIdentities, landmarks)
    }

    private static func validateManifestBoundary(
        _ manifest: SpokenMarginsPackageManifest,
        commentaryLayers: [SharedCommentaryLayerArtifact],
        proposals: [PortableListeningMapProposalArtifact],
        fingerprintSpines: [EditionFingerprintSpineArtifact],
        phraseSketches: [TranscriptPhraseSketchArtifact],
        embeddedTextItems: [EmbeddedTextItemArtifact],
        conversations: [MarginConversationArtifact],
        senderIdentities: [SenderIdentityArtifact],
        requireDigest: Bool
    ) throws {
        guard manifest.schemaVersion == schemaVersion else {
            throw SpokenMarginsPackageArchiveError.unsupportedSchema(manifest.schemaVersion)
        }
        guard (1...200).contains(manifest.packageId.count), !manifest.artifacts.isEmpty, commentaryLayers.count == 1 else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("required package fields are absent or out of bounds")
        }
        for capability in manifest.requiredCapabilities where !supportedRequiredCapabilities.contains(capability) {
            throw SpokenMarginsPackageArchiveError.unsupportedRequiredCapability(capability)
        }
        if requireDigest, !isSHA256(manifest.contentDigest) {
            throw SpokenMarginsPackageArchiveError.invalidManifest("content digest is absent")
        }
        if let digest = manifest.contentDigest, !isSHA256(digest) {
            throw SpokenMarginsPackageArchiveError.invalidManifest("content digest is invalid")
        }
        guard manifest.senderDisplayLabel.map({ $0.count <= 120 }) ?? true, manifest.redactions.provesPrivateMinimization else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("sender or redaction fields are invalid")
        }
        try validateItem(manifest.item)

        try requireDistinctDescriptors(manifest)
        for descriptor in manifest.artifacts {
            guard validArtifactPath(descriptor.path),
                  (descriptor.byteCount.map { (0...Int(maximumArtifactBytes)).contains($0) } ?? !requireDigest),
                  (descriptor.sha256.map(isSHA256) ?? !requireDigest) else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("artifact descriptor is invalid")
            }
        }
        for descriptor in manifest.assets {
            guard validAssetPath(descriptor.path), !descriptor.role.isEmpty, !descriptor.mimeType.isEmpty,
                  descriptor.provenance.count <= 200,
                  descriptor.durationMs.map({ (0...600_000).contains($0) }) ?? true,
                  descriptor.anchorOffsetMs.map({ (-600_000...600_000).contains($0) }) ?? true,
                  (descriptor.role != SpokenMarginsAssetRole.acousticSignature || descriptor.anchorOffsetMs != nil),
                  (descriptor.byteCount.map { $0 >= 0 } ?? !requireDigest),
                  (descriptor.sha256.map(isSHA256) ?? !requireDigest) else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("asset descriptor is invalid")
            }
        }

        switch manifest.itemTransport.kind {
        case .reference:
            guard manifest.item.canonicalURL.map(validHTTPSURL) == true,
                  manifest.itemTransport.embeddedArtifactId == nil,
                  manifest.itemTransport.rightsBasis == nil,
                  manifest.redactions.fullItemOmitted,
                  embeddedTextItems.isEmpty else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("referenced item transport is inconsistent")
            }
        case .recipientSupplied:
            guard manifest.item.canonicalURL == nil,
                  manifest.itemTransport.embeddedArtifactId == nil,
                  manifest.itemTransport.rightsBasis == nil,
                  manifest.redactions.fullItemOmitted,
                  embeddedTextItems.isEmpty else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("recipient-supplied item transport is inconsistent")
            }
        case .embeddedText:
            guard manifest.item.canonicalURL == nil,
                  manifest.item.itemType != .podcast,
                  let artifactID = manifest.itemTransport.embeddedArtifactId,
                  manifest.itemTransport.rightsBasis != nil,
                  !manifest.redactions.fullItemOmitted,
                  embeddedTextItems.count == 1,
                  let embedded = embeddedTextItems.first,
                  embedded.id == artifactID,
                  !embedded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  embedded.originalMediaType.count <= 100,
                  embedded.originalMediaType == manifest.item.itemType.rawValue,
                  manifest.item.exactEditionSHA256 == PortableArticleAnchorResolver.exactEditionSHA256(embedded.text),
                  manifest.item.normalizedContentSHA256 == PortableArticleAnchorResolver.normalizedContentSHA256(embedded.text) else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("embedded item transport is inconsistent")
            }
        }

        let assetsByID = Dictionary(uniqueKeysWithValues: manifest.assets.map { ($0.id, $0) })
        let layer = commentaryLayers[0]
        guard senderIdentities.count <= 1 else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("more than one sender identity artifact")
        }
        if ListeningMapPacket.isMapPacket(manifest) {
            try validateMapOnlyPacket(
                manifest, layer: layer, proposals: proposals, fingerprintSpines: fingerprintSpines,
                phraseSketches: phraseSketches, embeddedTextItems: embeddedTextItems, conversations: conversations
            )
            for proposal in proposals { try validate(proposal, assetsByID: assetsByID, itemText: nil) }
            return
        }
        guard !layer.interjections.isEmpty, layer.interjections.count <= maximumInterjections else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("commentary layer is empty or too large")
        }
        let scopedIDs = layer.interjections.map(\.packageScopedId)
        guard Set(scopedIDs).count == scopedIDs.count else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("package-scoped Margin IDs are not unique")
        }
        for record in layer.interjections { try validate(record, assetsByID: assetsByID) }
        for proposal in proposals {
            try validate(proposal, assetsByID: assetsByID, itemText: embeddedTextItems.first?.text)
        }
        for spine in fingerprintSpines { try validate(spine, assetsByID: assetsByID, item: manifest.item) }
        for sketch in phraseSketches { try validate(sketch, item: manifest.item) }
        guard conversations.count <= 1 else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("more than one conversation artifact")
        }
        for conversation in conversations { try validate(conversation, packageScopedIds: Set(scopedIDs)) }
        // A sender id that isn't one is left out by the importer rather than refusing the Margins.
    }

    /// A map-only packet (#1471): one map for an article, PDF or EPUB, the empty layer older builds count before they
    /// refuse the capability, and nothing else. Each scene is placed by a short quotation of its first words.
    private static func validateMapOnlyPacket(
        _ manifest: SpokenMarginsPackageManifest,
        layer: SharedCommentaryLayerArtifact,
        proposals: [PortableListeningMapProposalArtifact],
        fingerprintSpines: [EditionFingerprintSpineArtifact],
        phraseSketches: [TranscriptPhraseSketchArtifact],
        embeddedTextItems: [EmbeddedTextItemArtifact],
        conversations: [MarginConversationArtifact]
    ) throws {
        guard layer.interjections.isEmpty, proposals.count == 1, let proposal = proposals.first,
              fingerprintSpines.isEmpty, phraseSketches.isEmpty, embeddedTextItems.isEmpty, conversations.isEmpty,
              manifest.assets.isEmpty,
              manifest.itemTransport.kind != .embeddedText,
              ListeningMapPacket.itemTypes.contains(manifest.item.itemType),
              proposal.scenes.count <= ListeningMapPacket.maximumScenes else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("listening map packet is inconsistent")
        }
        for scene in proposal.scenes {
            guard scene.startAnchor.anchorType == .text,
                  scene.startAnchor.exactText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  scene.summaryAssetId == nil else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("a listening map scene has no text anchor")
            }
        }
        // The packet carries none of the item's text beyond a few words per scene.
        guard PortableListeningMapContract.withoutLongAnchorQuotations(proposal) == proposal else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("a listening map anchor quotes the text at length")
        }
    }

    /// A repeated entry or a reply with two parents (a fork) is allowed; the importer keeps both
    /// parents. Anything that can't name a Margin is not.
    private static func validate(_ conversation: MarginConversationArtifact, packageScopedIds: Set<String>) throws {
        guard !conversation.replies.isEmpty, conversation.replies.count <= maximumInterjections * 4 else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("conversation is empty or too large")
        }
        for reply in conversation.replies {
            guard packageScopedIds.contains(reply.packageScopedId),
                  (1...200).contains(reply.conversationId.count),
                  isSHA256(reply.parentPackageDigest),
                  (1...200).contains(reply.parentPackageScopedId.count) else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("a reply link is invalid")
            }
        }
    }

    private static func validateItem(_ item: SharedItemIdentity) throws {
        guard item.canonicalURL.map(validHTTPSURL) ?? true,
              item.originalURL.map(validHTTPSURL) ?? true,
              item.enclosureURL.map(validHTTPSURL) ?? true,
              (1...500).contains(item.title.count),
              !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              optionalLength(item.author, maximum: 300), optionalLength(item.publisher, maximum: 300),
              optionalLength(item.showTitle, maximum: 500), optionalLength(item.episodeGUID, maximum: 1_000),
              optionalLength(item.publishedAt, maximum: 100), optionalLength(item.languageCode, maximum: 35),
              item.durationMs.map({ $0 >= 0 }) ?? true,
              item.source.map({ validHTTPSURL($0.canonicalURL) }) ?? true,
              optionalLength(item.source?.title, maximum: 500),
              optionalLength(item.source?.publisher, maximum: 300) else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("item fields are absent or out of bounds")
        }
        for digest in [item.normalizedContentSHA256, item.exactEditionSHA256].compactMap({ $0 }) where !isSHA256(digest) {
            throw SpokenMarginsPackageArchiveError.invalidManifest("item digest is invalid")
        }
    }

    private static func validate(
        _ spine: EditionFingerprintSpineArtifact,
        assetsByID: [String: SpokenMarginsAssetDescriptor],
        item: SharedItemIdentity
    ) throws {
        // #536: name the rule that failed, so diagnostics say which one. Rules run in order and stop at
        // the first failure, so a later rule can rely on the earlier ones having held.
        let rules: [(String, () -> Bool)] = [
            ("item_id", { (1...500).contains(spine.itemId.count) }),
            ("landmark_count", { spine.landmarks.count <= 500 }),
            ("generator_version", { spine.generatorVersion.count <= 200 }),
            ("canonical_url", { spine.canonicalURL.map(validHTTPSURL) ?? true }),
            ("episode_guid", { spine.episodeGUID.map({ $0.count <= 1_000 }) ?? true }),
            ("duration", { spine.producingEditionDurationMs.map({ $0 >= 0 }) ?? true }),
            ("edition_sha256", { spine.producingEditionSHA256.map(isSHA256) ?? true }),
            ("landmark_ids", { Set(spine.landmarks.map(\.id)).count == spine.landmarks.count }),
            ("landmark_order", { spine.landmarks.map(\.order) == Array(0..<spine.landmarks.count) }),
        ]
        if let failed = rules.first(where: { !$0.1() })?.0 {
            throw SpokenMarginsPackageArchiveError.invalidManifest("episode fingerprint spine is out of bounds: \(failed)")
        }
        if let expected = item.episodeGUID, let actual = spine.episodeGUID, expected != actual {
            throw SpokenMarginsPackageArchiveError.invalidManifest("episode fingerprint spine identity conflicts with the item")
        }
        for landmark in spine.landmarks {
            // "duration" subtracts, which only can't overflow once "source_range" has held.
            let rules: [(String, () -> Bool)] = [
                ("source_range", { landmark.sourceMediaStartMs >= 0 && landmark.sourceMediaEndMs >= landmark.sourceMediaStartMs }),
                ("duration", { landmark.sourceMediaEndMs - landmark.sourceMediaStartMs <= 30_000 }),
                ("anchor_time", { landmark.anchorMediaTimeMs >= 0 }),
                ("continuity_epoch", { landmark.continuityEpoch >= 0 }),
                ("generator_version", { landmark.generatorVersion.count <= 200 }),
                ("signature_asset", { assetsByID[landmark.signatureAssetId]?.role == SpokenMarginsAssetRole.acousticSignature }),
            ]
            if let failed = rules.first(where: { !$0.1() })?.0 {
                throw SpokenMarginsPackageArchiveError.invalidManifest("episode fingerprint landmark is invalid: \(failed)")
            }
        }
    }

    private static func validate(
        _ sketch: TranscriptPhraseSketchArtifact,
        item: SharedItemIdentity
    ) throws {
        guard (1...500).contains(sketch.itemId.count),
              sketch.normalizationVersion.count <= 200,
              sketch.shingleWidth == TranscriptPhraseSketchBuilder.shingleWidth,
              sketch.maximumHashesPerWindow == TranscriptPhraseSketchBuilder.maximumHashesPerWindow,
              Data(base64Encoded: sketch.saltBase64)?.count == 32,
              sketch.windows.count <= 10_000,
              Set(sketch.windows.map(\.id)).count == sketch.windows.count else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("transcript phrase sketch is out of bounds")
        }
        for window in sketch.windows {
            guard window.sourceStartMs >= 0,
                  window.sourceEndMs >= window.sourceStartMs,
                  window.sourceEndMs - window.sourceStartMs <= TranscriptPhraseSketchBuilder.windowDurationMs,
                  window.hashes.count <= sketch.maximumHashesPerWindow,
                  window.hashes.allSatisfy({ hash in
                      hash.count == 32 && hash.allSatisfy { $0.isHexDigit && !$0.isUppercase }
                  }) else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("transcript phrase sketch window is invalid")
            }
        }
        _ = item
    }

    private static func validate(
        _ record: SharedInterjectionPackageRecord,
        assetsByID: [String: SpokenMarginsAssetDescriptor]
    ) throws {
        let anchor = record.anchor
        guard (1...200).contains(record.packageScopedId.count), !record.representations.isEmpty,
              Set(record.representations.map(\.id)).count == record.representations.count,
              record.defaultRepresentation != nil,
              optionalNonnegative(anchor.startChar), optionalNonnegative(anchor.endChar),
              validCharacterRange(start: anchor.startChar, end: anchor.endChar),
              optionalLength(anchor.exactText, maximum: BoundedAnchorContext.maximumExactTextCharacters),
              optionalLength(anchor.prefix, maximum: BoundedAnchorContext.maximumCharactersPerSide),
              optionalLength(anchor.suffix, maximum: BoundedAnchorContext.maximumCharactersPerSide),
              optionalNonnegative(anchor.mediaTimeMs), anchor.roughPercent.map({ (0...100).contains($0) }) ?? true,
              optionalLength(anchor.transcriptSegmentId, maximum: 300), optionalLength(anchor.chapterTitle, maximum: 500) else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("a Margin field is absent or out of bounds")
        }
        for evidenceID in anchor.machineEvidenceAssetIds {
            guard assetsByID[evidenceID]?.role == SpokenMarginsAssetRole.acousticSignature else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("anchor evidence asset is absent or has the wrong role")
            }
        }
        for representation in record.representations {
            guard (1...200).contains(representation.id.count),
                  !representation.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  representation.approvedTranscript.count <= 50_000 else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("a representation is empty or out of bounds")
            }
            switch representation.kind {
            case .textOnly, .summaryText:
                guard representation.assetId == nil else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("text representation references audio")
                }
            case .originalAudioAndText, .cleanedAudioAndText, .summaryAudioAndText, .ttsAudioAndText:
                guard let assetID = representation.assetId,
                      let asset = assetsByID[assetID], asset.path.hasPrefix("assets/audio/") else {
                    throw SpokenMarginsPackageArchiveError.invalidManifest("audio representation asset is absent")
                }
            }
        }
    }

    private static func validate(
        _ proposal: PortableListeningMapProposalArtifact,
        assetsByID: [String: SpokenMarginsAssetDescriptor],
        itemText: String?
    ) throws {
        guard !proposal.scenes.isEmpty, proposal.generator.count <= 200,
              Set(proposal.scenes.map(\.id)).count == proposal.scenes.count,
              proposal.scenes.map(\.order) == Array(0..<proposal.scenes.count) else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("Listening Map proposal order is invalid")
        }
        for scene in proposal.scenes {
            guard scene.title.map({ $0.count <= 500 }) ?? true,
                  scene.summaryText.map({ $0.count <= 10_000 }) ?? true,
                  scene.eligibilityReason.map({ $0.count <= 500 }) ?? true else {
                throw SpokenMarginsPackageArchiveError.invalidManifest("Listening Map scene is out of bounds")
            }
            if let assetID = scene.summaryAssetId, assetsByID[assetID]?.role != SpokenMarginsAssetRole.summaryVoice {
                throw SpokenMarginsPackageArchiveError.invalidManifest("scene summary asset is absent or has the wrong role")
            }
        }
        if let violation = PortableListeningMapContract.violations(in: proposal, itemText: itemText).first {
            throw SpokenMarginsPackageArchiveError.invalidManifest("Listening Map \(violation)")
        }
    }

    private static func validateManifestJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("manifest root is not an object")
        }
        if let declaredSchema = root["schemaVersion"] as? String, declaredSchema != schemaVersion {
            throw SpokenMarginsPackageArchiveError.unsupportedSchema(declaredSchema)
        }
        try rejectUnknownKeys(
            root,
            allowed: ["schemaVersion", "packageId", "createdAt", "contentDigest", "item", "itemTransport", "senderDisplayLabel", "suggestedRevealMode", "requiredCapabilities", "artifacts", "assets", "redactions"],
            context: "manifest"
        )
        guard let item = root["item"] as? [String: Any],
              let itemTransport = root["itemTransport"] as? [String: Any],
              let artifacts = root["artifacts"] as? [[String: Any]],
              let assets = root["assets"] as? [[String: Any]],
              let redactions = root["redactions"] as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("typed package fields are absent")
        }
        try rejectUnknownKeys(item, allowed: ["itemType", "canonicalURL", "originalURL", "title", "author", "publisher", "showTitle", "episodeGUID", "enclosureURL", "publishedAt", "durationMs", "normalizedContentSHA256", "exactEditionSHA256", "languageCode", "source"], context: "item")
        if let source = item["source"] as? [String: Any] {
            try rejectUnknownKeys(source, allowed: ["sourceType", "canonicalURL", "title", "publisher"], context: "source")
        }
        try rejectUnknownKeys(itemTransport, allowed: ["kind", "embeddedArtifactId", "rightsBasis"], context: "item transport")
        try rejectUnknownKeys(redactions, allowed: ["rawAudioOmitted", "rawTranscriptOmitted", "fullItemOmitted", "itemAudioOmitted", "diagnosticsOmitted", "filesystemPathsOmitted", "unrelatedTurnsOmitted", "privateRepresentationsOmitted"], context: "redactions")
        for artifact in artifacts {
            try rejectUnknownKeys(artifact, allowed: ["id", "kind", "schemaVersion", "path", "required", "byteCount", "sha256"], context: "artifact descriptor")
        }
        for asset in assets {
            try rejectUnknownKeys(asset, allowed: ["id", "role", "path", "mimeType", "durationMs", "anchorOffsetMs", "provenance", "byteCount", "sha256"], context: "asset descriptor")
        }
    }

    private static func validateFingerprintSpineJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("fingerprint spine root is not an object")
        }
        try rejectUnknownKeys(
            root,
            allowed: ["id", "schemaVersion", "itemId", "canonicalURL", "episodeGUID", "producingEditionDurationMs", "producingEditionSHA256", "createdAt", "generatorVersion", "landmarks"],
            context: "fingerprint spine"
        )
        guard let landmarks = root["landmarks"] as? [[String: Any]] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("fingerprint spine landmarks are absent")
        }
        for landmark in landmarks {
            try rejectUnknownKeys(
                landmark,
                allowed: ["id", "order", "sourceMediaStartMs", "sourceMediaEndMs", "anchorMediaTimeMs", "continuityEpoch", "trigger", "provenance", "signatureAssetId", "transcriptSketchWindowId", "generatorVersion"],
                context: "fingerprint landmark"
            )
        }
    }

    private static func validatePhraseSketchJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("phrase sketch root is not an object")
        }
        try rejectUnknownKeys(
            root,
            allowed: ["id", "schemaVersion", "itemId", "languageCode", "saltBase64", "normalizationVersion", "shingleWidth", "maximumHashesPerWindow", "createdAt", "windows"],
            context: "phrase sketch"
        )
        guard let windows = root["windows"] as? [[String: Any]] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("phrase sketch windows are absent")
        }
        for window in windows {
            try rejectUnknownKeys(
                window,
                allowed: ["id", "sourceStartMs", "sourceEndMs", "hashes"],
                context: "phrase sketch window"
            )
        }
    }

    private static func validateConversationJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("conversation root is not an object")
        }
        try rejectUnknownKeys(root, allowed: ["id", "schemaVersion", "replies"], context: "conversation")
        guard let replies = root["replies"] as? [[String: Any]] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("conversation replies are absent")
        }
        for reply in replies {
            try rejectUnknownKeys(
                reply,
                allowed: ["packageScopedId", "conversationId", "parentPackageDigest", "parentPackageScopedId"],
                context: "conversation reply"
            )
        }
    }

    private static func validateSenderIdentityJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("sender identity root is not an object")
        }
        try rejectUnknownKeys(root, allowed: ["id", "schemaVersion", "senderId"], context: "sender identity")
    }

    private static func rejectUnknownKeys(_ object: [String: Any], allowed: Set<String>, context: String) throws {
        let unknown = Set(object.keys).subtracting(allowed)
        guard unknown.isEmpty else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("unknown \(context) fields: \(unknown.sorted().joined(separator: ", "))")
        }
    }

    private static func digest(
        manifest: SpokenMarginsPackageManifest,
        previewData: Data,
        artifactData: [String: Data],
        assetData: [String: Data]
    ) throws -> String {
        var unsigned = manifest
        unsigned.contentDigest = nil
        var hasher = SHA256()
        hasher.update(data: try encodeManifest(unsigned))
        updateDigest(&hasher, path: "preview.md", data: previewData)
        for path in (Array(artifactData.keys) + Array(assetData.keys)).sorted() {
            guard let data = artifactData[path] ?? assetData[path] else { continue }
            updateDigest(&hasher, path: path, data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func updateDigest(_ hasher: inout SHA256, path: String, data: Data) {
        hasher.update(data: Data(path.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(SHA256.hash(data: data)))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(String(data.count).utf8))
        hasher.update(data: Data([0]))
    }

    private static func validateExtractedAsset(_ descriptor: SpokenMarginsAssetDescriptor, at url: URL) throws {
        if descriptor.path.hasPrefix("assets/audio/") {
            try validateAudio(at: url, archivePath: descriptor.path)
            return
        }
        guard descriptor.role == SpokenMarginsAssetRole.acousticSignature,
              descriptor.mimeType == "application/vnd.apple.shazam.signature" else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(descriptor.path)
        }
        #if canImport(ShazamKit)
        do {
            _ = try SHSignature(dataRepresentation: Data(contentsOf: url))
        } catch {
            throw SpokenMarginsPackageArchiveError.invalidAsset(descriptor.path)
        }
        #else
        guard (try? Data(contentsOf: url).isEmpty) == false else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(descriptor.path)
        }
        #endif
    }

    private static func validateAudio(at url: URL, archivePath: String) throws {
        #if canImport(AudioToolbox)
        var audioFile: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile) == noErr, let audioFile else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(archivePath)
        }
        defer { AudioFileClose(audioFile) }
        var fileType: AudioFileTypeID = 0
        var fileTypeSize = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyFileFormat, &fileTypeSize, &fileType) == noErr,
              fileType == kAudioFileM4AType || fileType == kAudioFileMPEG4Type else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(archivePath)
        }
        var duration = 0.0
        var propertySize = UInt32(MemoryLayout<Double>.size)
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyEstimatedDuration, &propertySize, &duration) == noErr,
              duration.isFinite, duration > 0 else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(archivePath)
        }
        guard duration <= 600 else { throw SpokenMarginsPackageArchiveError.audioTooLong(archivePath) }
        #else
        let prefix = try Data(contentsOf: url, options: [.mappedIfSafe]).prefix(12)
        guard prefix.count == 12, String(decoding: prefix.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp" else {
            throw SpokenMarginsPackageArchiveError.invalidAsset(archivePath)
        }
        #endif
    }

    private static func commitStagedItem(_ stagedURL: URL, to destinationURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagedURL, backupItemName: nil, options: [.usingNewMetadataOnly])
        } else {
            try fileManager.moveItem(at: stagedURL, to: destinationURL)
        }
    }

    /// The reader's zip-bomb check, shared with the writer so the two cannot drift apart (#946).
    /// A Margins backup `.zip` holds its packets to the same check (`MarginsBackupArchive`, #4719).
    /// The most bytes an entry at `path` may hold, and the error a larger one is refused with: the per-kind caps, or the
    /// whole packet's cap for any other allowed path.
    private static func entrySizeLimit(for path: String) -> (cap: UInt64, error: SpokenMarginsPackageArchiveError) {
        if path == "manifest.json" { return (maximumManifestBytes, .manifestTooLarge) }
        if path.hasPrefix("artifacts/") { return (maximumArtifactBytes, .invalidAsset(path)) }
        if path.hasPrefix("assets/audio/") { return (maximumAudioBytes, .audioTooLarge(path)) }
        if path.hasPrefix("assets/evidence/") { return (maximumEvidenceBytes, .invalidAsset(path)) }
        return (maximumPackageBytes, .packageTooLarge)
    }

    static func exceedsCompressionRatioLimit(uncompressedSize: UInt64, compressedSize: UInt64) -> Bool {
        compressedSize > 0 && uncompressedSize / max(1, compressedSize) > maximumCompressionRatio
    }

    /// Deflates the entry, unless it squeezes past the ratio our own reader (and Build 29's) refuses.
    /// Highly repetitive text can; such an entry is stored uncompressed, which both readers accept.
    private static func addDeflatedWithinReaderLimit(_ data: Data, path: String, to archive: Archive) throws {
        try add(data, path: path, to: archive, compression: .deflate)
        guard let written = archive[path],
              exceedsCompressionRatioLimit(
                  uncompressedSize: written.uncompressedSize, compressedSize: written.compressedSize
              ) else { return }
        try archive.remove(written)
        try add(data, path: path, to: archive, compression: .none)
    }

    private static func add(_ data: Data, path: String, to archive: Archive, compression: CompressionMethod) throws {
        try archive.addEntry(
            with: path, type: .file, uncompressedSize: Int64(data.count), modificationDate: fixedArchiveDate,
            permissions: 0o644, compressionMethod: compression
        ) { position, size in
            let start = Int(position)
            guard start < data.count else { return Data() }
            return data.subdata(in: start..<min(data.count, start + size))
        }
    }

    private static func isAllowedPackagePath(_ path: String) -> Bool {
        path == "manifest.json" || path == "preview.md" || validArtifactPath(path) || validAssetPath(path)
    }

    private static func validArtifactPath(_ path: String) -> Bool {
        validNestedPath(path, prefix: "artifacts/", allowedExtensions: ["json"])
    }

    private static func validAssetPath(_ path: String) -> Bool {
        validNestedPath(path, prefix: "assets/audio/", allowedExtensions: ["m4a"])
            || validNestedPath(path, prefix: "assets/evidence/", allowedExtensions: ["shazamsignature"])
    }

    private static func validNestedPath(_ path: String, prefix: String, allowedExtensions: Set<String>) -> Bool {
        guard path.hasPrefix(prefix), !path.contains(".."), !path.contains("\\"), !path.contains("//") else { return false }
        let component = String(path.dropFirst(prefix.count))
        guard !component.isEmpty, !component.contains("/"), allowedExtensions.contains(URL(fileURLWithPath: component).pathExtension) else { return false }
        return component.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }
    }

    static func validHTTPSURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value) else { return false }
        return components.scheme?.lowercased() == "https" && !(components.host?.isEmpty ?? true)
            && components.user == nil && components.password == nil
            && value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
            && !value.contains("<") && !value.contains(">")
    }

    private static func optionalLength(_ value: String?, maximum: Int) -> Bool { value.map { $0.count <= maximum } ?? true }
    private static func optionalNonnegative(_ value: Int?) -> Bool { value.map { $0 >= 0 } ?? true }
    private static func validCharacterRange(start: Int?, end: Int?) -> Bool {
        guard let start, let end else { return true }
        return end >= start
    }
    static func isSHA256(_ value: String?) -> Bool {
        guard let value, value.count == 64 else { return false }
        return value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    /// What an asset is called on disk once extracted. Anything outside letters, digits and `._-` in its id becomes `-`.
    private static func stagedFileName(for descriptor: SpokenMarginsAssetDescriptor) -> String {
        let extensionName = URL(fileURLWithPath: descriptor.path).pathExtension
        return safeComponent(descriptor.id) + (extensionName.isEmpty ? "" : ".\(extensionName)")
    }

    /// A manifest must not name one id or path twice, and two assets must not extract to the same file name
    /// (ids `voice/a` and `voice?a` both become `voice-a`, and a case-insensitive disk also merges `A` and `a`).
    /// Runs before anything builds a dictionary from the descriptors, because a repeated key traps (#913).
    private static func requireDistinctDescriptors(_ manifest: SpokenMarginsPackageManifest) throws {
        let artifactIDs = manifest.artifacts.map(\.id)
        let assetIDs = manifest.assets.map(\.id)
        guard Set(artifactIDs).count == artifactIDs.count,
              Set(assetIDs).count == assetIDs.count,
              Set(manifest.artifacts.map(\.path)).count == manifest.artifacts.count,
              Set(manifest.assets.map(\.path)).count == manifest.assets.count else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("descriptor identities are not unique")
        }
        let fileNames = manifest.assets.map { stagedFileName(for: $0).lowercased() }
        guard Set(fileNames).count == fileNames.count else {
            throw SpokenMarginsPackageArchiveError.invalidManifest("asset ids would extract to the same file")
        }
    }

    private static func safeComponent(_ value: String) -> String {
        let mapped = value.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar) { return Character(String(scalar)) }
            return "-"
        }
        let result = String(mapped)
        return result.isEmpty ? UUID().uuidString.lowercased() : result
    }

    public static func previewMarkdown(
        _ manifest: SpokenMarginsPackageManifest,
        commentaryLayers: [SharedCommentaryLayerArtifact],
        listeningMapProposals: [PortableListeningMapProposalArtifact],
        editionFingerprintSpines: [EditionFingerprintSpineArtifact] = [],
        transcriptPhraseSketches: [TranscriptPhraseSketchArtifact] = [],
        embeddedTextItems: [EmbeddedTextItemArtifact] = []
    ) -> String {
        let interjections = commentaryLayers.flatMap(\.interjections)
        let sender = manifest.senderDisplayLabel?.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        if ListeningMapPacket.isMapPacket(manifest) {
            return mapPreviewMarkdown(manifest, sender: sender, proposals: listeningMapProposals)
        }
        var lines = [
            "# Spoken Margins", "",
            "\(markdownEscaped(sender?.isEmpty == false ? sender! : "Someone")) shared \(interjections.count) reviewed Margin\(interjections.count == 1 ? "" : "s") about **\(markdownEscaped(manifest.item.title))**.",
            "",
            manifest.item.canonicalURL.map { "Item reference: <\($0)>" } ?? "Item reference: no public URL",
            "",
            itemTransportPreview(manifest.itemTransport, embeddedTextItems: embeddedTextItems),
            "Item audio is not included.",
            "Voice assets: \(manifest.assets.filter { $0.path.hasPrefix("assets/audio/") }.count).",
            "Acoustic signatures: \(manifest.assets.filter { $0.role == SpokenMarginsAssetRole.acousticSignature }.count). These are opaque matching evidence, not item audio.",
            "Listening Map proposals: \(listeningMapProposals.count). Proposals are not activated automatically.",
            "Episode fingerprint maps: \(editionFingerprintSpines.count). Transcript phrase sketches: \(transcriptPhraseSketches.count). Full episode transcripts and source audio are not included.", ""
        ]
        for (index, interjection) in interjections.enumerated() {
            lines.append("## Margin \(index + 1)")
            lines.append("")
            lines.append(markdownEscaped(interjection.defaultRepresentation?.approvedTranscript ?? "Unavailable representation"))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func mapPreviewMarkdown(
        _ manifest: SpokenMarginsPackageManifest,
        sender: String?,
        proposals: [PortableListeningMapProposalArtifact]
    ) -> String {
        let scenes = proposals.first?.scenes.sorted { $0.order < $1.order } ?? []
        var lines = [
            "# Spoken Margins", "",
            "\(markdownEscaped(sender?.isEmpty == false ? sender! : "Someone")) shared a Listening Map of \(scenes.count) chapter\(scenes.count == 1 ? "" : "s") for **\(markdownEscaped(manifest.item.title))**.",
            "",
            manifest.item.canonicalURL.map { "Item reference: <\($0)>" } ?? "Item reference: no public URL",
            "",
            itemTransportPreview(manifest.itemTransport, embeddedTextItems: []),
            "The map holds chapter titles and summaries, not the text. It carries no Margins.", ""
        ]
        for (index, scene) in scenes.enumerated() {
            lines.append("## Chapter \(index + 1): \(markdownEscaped(scene.title ?? "Untitled"))")
            lines.append("")
            if let summary = scene.summaryText, scene.eligibility == .eligible {
                lines.append(markdownEscaped(summary))
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func itemTransportPreview(
        _ transport: SharedItemTransport,
        embeddedTextItems: [EmbeddedTextItemArtifact]
    ) -> String {
        switch transport.kind {
        case .reference:
            return "Item transport: reference only; the recipient reconstructs the item."
        case .recipientSupplied:
            return "Item transport: not included; the recipient must provide the same item."
        case .embeddedText:
            let characters = embeddedTextItems.first?.text.count ?? 0
            return "Item transport: full listened-to text included (\(characters) characters) after a private-sharing rights confirmation."
        }
    }

    private static func markdownEscaped(_ value: String) -> String {
        let escapable = CharacterSet(charactersIn: #"\`*_{}[]<>()#+-!|>"#)
        return value.unicodeScalars.reduce(into: "") { result, scalar in
            if escapable.contains(scalar) { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
    }
}

@available(*, deprecated, renamed: "SpokenMarginsPackageArchive")
public typealias InterjectionPackageArchive = SpokenMarginsPackageArchive
@available(*, deprecated, renamed: "SpokenMarginsPackageArchiveError")
public typealias InterjectionPackageArchiveError = SpokenMarginsPackageArchiveError
@available(*, deprecated, renamed: "VerifiedSpokenMarginsPackage")
public typealias VerifiedInterjectionPackage = VerifiedSpokenMarginsPackage

/// The words the failure sheet shows for a `.spokenmargins` file that can't be opened (#3801).
extension PacketOpenFailureSheetContent {
    public init(_ outcome: SpokenMarginsPackageArchiveError.ListenerOutcome) {
        switch outcome {
        case .needsNewerApp: self.init(row: .fileNeedsNewerApp)
        case .tooLarge: self.init(row: .fileTooBig)
        case .damaged: self.init(row: .fileDamaged)
        case .doesNotMatchLibrary: self.init(row: .fileDoesNotMatchLibrary)
        }
    }
}
