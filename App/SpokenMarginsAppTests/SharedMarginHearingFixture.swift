import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
@testable import SpokenMarginsApp

/// A native-media item with one shared podcast Margin whose voice is a real WAV file (#469). Shared by `MediaPlaybackInterruptionTests` and `CatchUpRunAppTests`.
@MainActor
struct SharedMarginHearingFixture {
    let model: Gate1AppModel
    let store: SQLiteSessionStore
    let layer: ImportedCommentaryLayer
    let record: ImportedCommentaryInterjection
    /// A second Margin from the same friend ("note2"), when `secondMarginAtMs` is given (#474).
    let secondRecord: ImportedCommentaryInterjection?
    /// The friend's Margins that wait for the end of the episode, when `endMargins` is given (#4356): "end-1", "end-2", ...
    /// With them, `record` is the first and the fixture has no placed Margin.
    let endRecords: [ImportedCommentaryInterjection]
    /// Where this fixture's model keeps the place a review owes the listener (#474), so a test never touches the app's own.
    let reviewPlaceDefaults: UserDefaults
    private let reviewPlaceSuite: String
    private let root: URL
    private let files: [URL]

    var databaseURL: URL { root.appending(path: "library.sqlite") }

    /// A friend's Margin that waits for the end of the episode (#4356).
    enum EndMargin {
        /// A two-second recording on this phone.
        case playable
        /// Its recording is gone from this phone: it can't play, and the listener is told so.
        case recordingGone
    }

    init(
        itemID: String,
        makeWAV: (TimeInterval) throws -> URL,
        recordingClient: RecordingClient? = nil,
        microphonePermissionStatus: (() -> PermissionPromptStatus)? = nil,
        layerIsMuted: Bool = true,
        secondMarginAtMs: Int? = nil,
        seedsItem: Bool? = nil,
        endMargins: [EndMargin] = [],
        senderID: String? = nil,
        marginAtMs: Int = 1_000,
        replyTo: MarginReplyLink? = nil
    ) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "margin-heard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sourceURL = try makeWAV(30)
        let voiceURL = try makeWAV(2)
        let secondVoiceURL = try secondMarginAtMs.map { _ in try makeWAV(2) }
        // Margins with no usable time play after the others, when the episode ends (#4347): no time of the sender's, no
        // placement. Each has a two-second voice, or none on this phone at all (`recordingGone`).
        var endVoiceFiles: [URL] = []
        var builtEndRecords: [ImportedCommentaryInterjection] = []
        for (offset, kind) in endMargins.enumerated() {
            let id = "end-\(offset + 1)"
            let audioPath: String
            switch kind {
            case .playable:
                let url = try makeWAV(2)
                endVoiceFiles.append(url)
                audioPath = url.path
            case .recordingGone:
                audioPath = root.appending(path: "\(id)-gone.wav").path // never written
            }
            builtEndRecords.append(ImportedCommentaryInterjection(
                id: id, layerId: "received", packageScopedId: id, createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "Words \(id)", audioPath: audioPath, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .unresolved)))
        }
        endRecords = builtEndRecords
        files = [sourceURL, voiceURL] + [secondVoiceURL].compactMap { $0 } + endVoiceFiles
        let db = root.appending(path: "library.sqlite")
        let routed = RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: AVPlayerStreamPlaybackClient())
        model = Gate1AppModel(
            audioPlaybackClient: routed, recordingClient: recordingClient,
            microphonePermissionStatus: microphonePermissionStatus, databaseURLOverride: db
        )
        let placeSuite = "review-places-\(UUID().uuidString)"
        reviewPlaceSuite = placeSuite
        reviewPlaceDefaults = UserDefaults(suiteName: placeSuite)!
        model.reviewPlaces = ReviewReturnPlaces(defaults: reviewPlaceDefaults)
        model.resetAndSeed()
        store = try SQLiteSessionStore(path: db.path)
        if seedsItem ?? (itemID == "real-source") {
            try store.seed(item: Item(id: itemID, title: "Real source", mediaType: "audiobook", text: nil,
                externalReference: sourceURL.absoluteString, status: "ready", externalReferenceType: "audiobook",
                media: ItemMedia(sourceType: .nativeMediaFile, url: sourceURL.absoluteString, durationMs: 30_000, nativeMediaId: "source-audio")))
        }
        layer = ImportedCommentaryLayer(id: "received", itemId: itemID, packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Source"),
            displayLabel: "Reviewer", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: layerIsMuted, revealMode: .companion, senderId: senderID)
        let placedRecord = ImportedCommentaryInterjection(id: "note", layerId: layer.id, packageScopedId: "note", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media),
            approvedTranscript: "Reviewed words", audioPath: voiceURL.path, audioDurationMs: 2_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: marginAtMs, confidence: 1),
            replyLinks: replyTo.map { [$0] })
        record = builtEndRecords.first ?? placedRecord
        secondRecord = builtEndRecords.count > 1 ? builtEndRecords[1] : (secondMarginAtMs.map { atMs in
            ImportedCommentaryInterjection(id: "note2", layerId: "received", packageScopedId: "note2", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "More reviewed words", audioPath: secondVoiceURL?.path, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: atMs, confidence: 1))
        })
        let records: [ImportedCommentaryInterjection] = builtEndRecords.isEmpty ? ([record] + [secondRecord].compactMap { $0 }) : builtEndRecords
        _ = try store.importCommentaryLayer(layer, interjections: records)
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
    }

    /// One of your own spoken Margins on the item, at 1 s, with the shared Margin's two-second voice.
    func addOwnMargin(sessionID: String) throws -> Interjection {
        let own = Interjection(
            id: "own-margin", itemId: "real-source", sessionId: sessionID,
            targetType: .item, targetId: "real-source", createdAt: Date(), roughPercent: 3,
            anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_000),
            audioPath: record.audioPath, audioStatus: "recorded", transcriptionStatus: "complete",
            transcript: nil, cleanedTranscript: nil, displayText: "My Margin", status: "active"
        )
        try store.saveInterjection(own)
        return own
    }

    func storedRecord(_ id: String? = nil) throws -> ImportedCommentaryInterjection? {
        try store.loadImportedCommentaryInterjections(layerId: layer.id).first { $0.id == (id ?? record.id) }
    }

    /// What a timed-out wait for a stored heard mark reports, so a lane failure says whether the write failed or never
    /// ran (#3195).
    func heardWriteNote(_ id: String? = nil) -> String {
        let id = id ?? record.id
        let shown = model.sharedMarginRows.first { $0.interjection.id == id }.map { $0.isNew ? "shown new" : "shown heard" } ?? "no row"
        return "\(shown), write: \(model.diagnostics["sharedMarginHeard:\(id)"] ?? "no failure recorded")"
    }

    func cleanUp() {
        model.stopInterjectionAudioPlayback()
        reviewPlaceDefaults.removePersistentDomain(forName: reviewPlaceSuite)
        for url in files + [root] { try? FileManager.default.removeItem(at: url) }
    }
}
