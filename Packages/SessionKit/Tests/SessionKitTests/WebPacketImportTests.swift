import AVFoundation
import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SessionKitTestInputs
import ShippedPacketReader
import XCTest

/// The web app writes `.spokenmargins` packets in TypeScript (`Web/src/packet/write.ts`, #2984). These are its three
/// fixtures, made by `node Web/src/packet/fixtures.ts`; each must import through this build's reader and importer and
/// through Build 29's frozen one, with the Margins at the sender's times and the voice audio readable at its length.
/// With `SM_SHIPPED_PACKETS_DIR` set, Builds 32 and 34 open them too (`keepForLaterShippedBuilds`).
final class WebPacketImportTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WebPacketImportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func importFixture(_ name: String) throws -> (VerifiedSpokenMarginsPackage, [ImportedCommentaryInterjection]) {
        let (contents, _, margins) = try importFixtureWithLayer(name)
        return (contents, margins)
    }

    private func importFixtureWithLayer(
        _ name: String
    ) throws -> (VerifiedSpokenMarginsPackage, ImportedCommentaryLayer, [ImportedCommentaryInterjection]) {
        let url = try TestInputs.url(.contracts, "fixtures/web-packets/\(name)")
        let contents = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent(name))
        let repository = InMemorySessionRepository()
        let disposition = try SpokenMarginsPackageImporter.importPackage(contents, repository: repository)
        guard case .imported = disposition else { throw XCTSkip("unreachable: \(disposition)") }
        let layer = try XCTUnwrap(repository.loadImportedCommentaryLayer(packageDigest: XCTUnwrap(contents.manifest.contentDigest)))
        let margins = try repository.loadImportedCommentaryInterjections(layerId: layer.id)
            .sorted { $0.packageScopedId < $1.packageScopedId }

        let shippedIDs = try ShippedPacketReader.importPacket(at: url)
        XCTAssertEqual(shippedIDs.sorted(), margins.map(\.packageScopedId), "Build 29's reader reads every Margin")
        try keepForLaterShippedBuilds(url, sent: margins.map(\.packageScopedId))
        return (contents, layer, margins)
    }

    /// #6969: a friend answered, in the browser, a written Margin on the built-in welcome, which has no web address.
    /// The browser writes every answer as a podcast item with only a title, so neither the ordinary match nor the
    /// reply-parent match found a row, and the reply box dropped the answer as `item_missing`. The answered Margin is
    /// on one row, and the packet names no other work, so that row takes it, and its Margins are not "wrong source".
    func testABrowserAnswerOnAnItemWithNoAddressLandsOnTheItemHoldingTheMarginItAnswers() throws {
        let url = try TestInputs.url(.contracts, "fixtures/web-packets/web-answer-no-address.spokenmargins")
        let contents = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent("no-address"))
        let packetItem = contents.manifest.item
        XCTAssertEqual(packetItem.itemType, .podcast, "what the browser writes, whatever the item was")
        XCTAssertEqual(packetItem.title, "Welcome to Spoken Margins")
        XCTAssertTrue(ImportedItemResolver.namesNoWork(packetItem))

        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let welcome = Item(id: "welcome", title: "Welcome to Spoken Margins", mediaType: "text",
                           text: "Spoken Margins lets you talk back to what you read.", externalReference: nil, status: "ready")
        let other = Item(id: "other", title: "Another text", mediaType: "text", text: "Other words.", externalReference: nil, status: "ready")
        for item in [welcome, other] {
            try store.saveItem(item)
            try store.saveSession(Session(
                id: "session-\(item.id)", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1), status: "in_progress", phase: .itemPlayback,
                currentTargetType: .itemTextTTS, currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1))
        }
        let answered = MarginPacketIdentity(packageDigest: String(repeating: "6969", count: 16), packageScopedId: "a-1")
        try store.saveInterjection(Interjection(
            id: "mine", itemId: "welcome", sessionId: "session-welcome", targetType: .item, targetId: "welcome",
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 13, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Mine", cleanedTranscript: nil,
            displayText: "Mine", status: "active", sharedAs: [answered]))

        let parents = ReplyParentItemMatch.parents(in: contents.conversations)
        XCTAssertEqual(parents, [answered])
        let items = [welcome, other]
        XCTAssertNil(SharedPacketItemMatcher.matchingItemId(for: packetItem, among: items),
                     "a title alone never picks a row")
        let holding = try store.itemIdsHoldingOwnMargins(sharedAs: parents)
        XCTAssertEqual(ReplyParentItemMatch.itemId(for: packetItem, holdingParents: holding, among: items), "welcome")

        let disposition = try SpokenMarginsPackageImporter.importPackage(
            contents, itemId: "welcome", localItem: SharedPacketItemMatcher.localIdentity(for: welcome, ownedAudiobookDigest: nil),
            itemText: welcome.text, repository: store)
        guard case .imported(let layerId, let ids) = disposition else { return XCTFail("\(disposition)") }
        XCTAssertEqual(ids.count, 1)
        let layer = try XCTUnwrap(store.loadImportedCommentaryLayer(id: layerId))
        XCTAssertEqual(layer.itemId, "welcome")
        XCTAssertNotEqual(layer.sourceResolutionStatus, .wrongSource)
        // Opened again (the browser's share sheet after the reply box took it), it is already in, not a repair (audit).
        XCTAssertTrue(SharedPacketItemMatcher.layerHasValidItemAssociation(layer, item: welcome, ownedAudiobookDigest: nil))
        XCTAssertEqual(PackageImportPolicy.duplicateCheck(
            existing: layer, loadItem: { try? store.loadItem(id: $0) },
            hasValidItemAssociation: { SharedPacketItemMatcher.layerHasValidItemAssociation($0, item: $1, ownedAudiobookDigest: nil) }),
            .alreadyImported(itemId: "welcome"))

        // A packet that names a work still has to be that work: the same answer naming a page stays off the welcome.
        let naming = SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/elsewhere", title: packetItem.title)
        XCTAssertFalse(ImportedItemResolver.namesNoWork(naming))
        XCTAssertNil(ReplyParentItemMatch.itemId(for: naming, holdingParents: holding, among: items))
    }

    /// #6969 audit on 8a33f04: the reply box's decision, as `stageQuietly` makes it, for real browser-made answers that
    /// name no work. The first is filed on the welcome; fetched again it reads as already in, so nothing is filed twice;
    /// a second, different answer to the same Margin is still filed beside it.
    func testTheReplyBoxFilesABrowserAnswerOnceAndStillFilesADifferentOneToTheSameMargin() throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("box.sqlite").path)
        let welcome = Item(id: "welcome", title: "Welcome to Spoken Margins", mediaType: "text",
                           text: "Spoken Margins lets you talk back to what you read.", externalReference: nil, status: "ready")
        try store.saveItem(welcome)
        try store.saveSession(Session(
            id: "session-welcome", itemId: "welcome", createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1), status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "welcome", position: Position(), completionPercent: 0, playbackRate: 1))
        let answered = MarginPacketIdentity(packageDigest: String(repeating: "6969", count: 16), packageScopedId: "a-1")
        try store.saveInterjection(Interjection(
            id: "mine", itemId: "welcome", sessionId: "session-welcome", targetType: .item, targetId: "welcome",
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 13, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Mine", cleanedTranscript: nil,
            displayText: "Mine", status: "active", sharedAs: [answered]))
        let record = ReplyBoxRecord(
            box: ReplyBox.random(), linkId: String(repeating: "a", count: 32), itemId: "welcome",
            sharedPackageDigest: answered.packageDigest, createdAt: Date(timeIntervalSince1970: 1),
            expiresAt: Date(timeIntervalSince1970: 30 * 86_400))

        /// What `stageQuietly` decides for one fetched answer, and the import when it decides to file it.
        func fetch(_ name: String) throws -> ReplyBoxQuietImport.Decision {
            let url = try TestInputs.url(.contracts, "fixtures/web-packets/\(name)")
            let contents = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent(UUID().uuidString))
            let digest = try XCTUnwrap(contents.manifest.contentDigest)
            let existing = try store.loadImportedCommentaryLayer(packageDigest: digest)
            var earlier: ReplyBoxQuietImport.EarlierImport?
            if case .alreadyImported(let itemId) = PackageImportPolicy.duplicateCheck(
                existing: existing, loadItem: { try? store.loadItem(id: $0) },
                hasValidItemAssociation: { SharedPacketItemMatcher.layerHasValidItemAssociation($0, item: $1, ownedAudiobookDigest: nil) }
            ), let existing {
                earlier = .init(layerId: existing.id, itemId: itemId)
            }
            var matching: String?
            if earlier == nil {
                let parents = ReplyParentItemMatch.parents(in: contents.conversations)
                matching = ReplyParentItemMatch.itemId(
                    for: contents.manifest.item, holdingParents: try store.itemIdsHoldingOwnMargins(sharedAs: parents), among: [welcome])
            }
            let decision = ReplyBoxQuietImport.decide(
                record: record, earlier: earlier, matchingItemId: matching, isListeningMap: false, requiresRecipientItem: false,
                parentPackageDigests: contents.conversations.flatMap { $0.replies.map(\.parentPackageDigest) })
            if case .importOnto(let itemId) = decision {
                let disposition = try SpokenMarginsPackageImporter.importPackage(
                    contents, itemId: itemId, localItem: SharedPacketItemMatcher.localIdentity(for: welcome, ownedAudiobookDigest: nil),
                    itemText: welcome.text, repository: store)
                guard case .imported = disposition else { XCTFail("\(name): \(disposition)"); return decision }
            }
            return decision
        }

        let filed = try fetch("web-answer-no-address.spokenmargins")
        XCTAssertEqual(filed, .importOnto(itemId: "welcome"))
        let first = try XCTUnwrap(store.loadImportedCommentaryLayers(itemId: "welcome").first)
        let again = try fetch("web-answer-no-address.spokenmargins")
        XCTAssertEqual(again, .alreadyIn(layerId: first.id), "fetched again, it is already in")
        let second = try fetch("web-answer-no-address-second.spokenmargins")
        XCTAssertEqual(second, .importOnto(itemId: "welcome"), "a different answer to the same Margin is still filed")
        let layers = try store.loadImportedCommentaryLayers(itemId: "welcome")
        XCTAssertEqual(layers.count, 2)
        let margins = try layers.flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
        XCTAssertEqual(Set(margins.map(\.approvedTranscript)), [
            "An answer from the browser to a Margin on text with no address.",
            "A second answer from the browser to the same Margin.",
        ])
        XCTAssertEqual(margins.count, 2, "nothing filed twice")
    }

    /// #6969, Done when 2: the same answer on a web article in the Library. The browser writes it as a podcast item
    /// whose page is the article's address, so it names a work, and it lands on the article only because that address
    /// matches: on the article holding the answered Margin, not as "wrong source", and never on a text at another page.
    func testABrowserAnswerOnAWebArticleLandsOnThatArticleByItsAddress() throws {
        let url = try TestInputs.url(.contracts, "fixtures/web-packets/web-answer-article.spokenmargins")
        let contents = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent("article"))
        let packetItem = contents.manifest.item
        XCTAssertEqual(packetItem.itemType, .podcast, "what the browser writes, whatever the item was")
        XCTAssertEqual(packetItem.canonicalURL, "https://example.com/essays/why-the-river-moved")
        XCTAssertFalse(ImportedItemResolver.namesNoWork(packetItem))

        let store = try SQLiteSessionStore(path: root.appendingPathComponent("article.sqlite").path)
        let article = Item(id: "article", title: "Why the river moved", mediaType: "text", text: "The river moved east.",
                           externalReference: "https://example.com/essays/why-the-river-moved", status: "ready",
                           externalReferenceType: "url")
        let elsewhere = Item(id: "elsewhere", title: "Why the river moved", mediaType: "text", text: "Another page.",
                             externalReference: "https://example.com/essays/another", status: "ready", externalReferenceType: "url")
        for item in [article, elsewhere] {
            try store.saveItem(item)
            try store.saveSession(Session(
                id: "session-\(item.id)", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: Date(timeIntervalSince1970: 1), status: "in_progress", phase: .itemPlayback,
                currentTargetType: .itemTextTTS, currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1))
        }
        let answered = MarginPacketIdentity(packageDigest: String(repeating: "6970", count: 16), packageScopedId: "a-1")
        func ownMargin(on itemId: String) -> Interjection {
            Interjection(
                id: "mine-\(itemId)", itemId: itemId, sessionId: "session-\(itemId)", targetType: .item, targetId: itemId,
                createdAt: Date(timeIntervalSince1970: 1), roughPercent: 0,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 9, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Mine", cleanedTranscript: nil,
                displayText: "Mine", status: "active", sharedAs: [answered])
        }
        try store.saveInterjection(ownMargin(on: "article"))

        let parents = ReplyParentItemMatch.parents(in: contents.conversations)
        XCTAssertEqual(parents, [answered])
        let items = [article, elsewhere]
        XCTAssertEqual(SharedPacketItemMatcher.matchingItemId(for: packetItem, among: items), "article", "the address picks the article")
        let holding = try store.itemIdsHoldingOwnMargins(sharedAs: parents)
        XCTAssertEqual(ReplyParentItemMatch.itemId(for: packetItem, holdingParents: holding, among: items), "article")

        let disposition = try SpokenMarginsPackageImporter.importPackage(
            contents, itemId: "article", localItem: SharedPacketItemMatcher.localIdentity(for: article, ownedAudiobookDigest: nil),
            itemText: article.text, repository: store)
        guard case .imported(let layerId, let ids) = disposition else { return XCTFail("\(disposition)") }
        XCTAssertEqual(ids.count, 1)
        let layer = try XCTUnwrap(store.loadImportedCommentaryLayer(id: layerId))
        XCTAssertEqual(layer.itemId, "article")
        XCTAssertNotEqual(layer.sourceResolutionStatus, .wrongSource)

        // The answered Margin on the text at another page: the packet names this article, so it doesn't land there.
        XCTAssertNil(ReplyParentItemMatch.itemId(for: packetItem, holdingParents: ["elsewhere"], among: items))
        XCTAssertFalse(ImportedItemResolver.canRepresentSameWork(
            packetItem, SharedPacketItemMatcher.localIdentity(for: elsewhere, ownedAudiobookDigest: nil)))
    }

    func testWrittenMarginsImportAtTheSendersTimes() throws {
        let (contents, margins) = try importFixture("web-written.spokenmargins")
        XCTAssertEqual(contents.manifest.item.itemType, .podcast)
        XCTAssertEqual(contents.manifest.item.episodeGUID, "example-episode-guid-1")
        XCTAssertEqual(contents.manifest.item.enclosureURL, "https://example.com/podcast/episode-1.mp3")
        XCTAssertEqual(contents.manifest.senderDisplayLabel, "Web fixture")
        XCTAssertEqual(margins.map(\.approvedTranscript), ["A written Margin from the web, 1:05 in.", "Another at ten minutes."])
        XCTAssertEqual(margins.map(\.anchorEvidence.mediaTimeMs), [65_000, 600_400])
        XCTAssertEqual(margins.map(\.anchorEvidence.anchorType), [.media, .media])
        XCTAssertTrue(margins.allSatisfy { $0.audioPath == nil })
    }

    /// #4689: a reply from a web friend who does not follow the show, as the web writes it now (the show Ana's packet
    /// named) and as earlier web builds wrote it ("Shared by Ana"). Both open in this build and in Build 29's reader.
    func testRepliesFromAWebFriendWhoDoesNotFollowTheShowImport() throws {
        for (name, showTitle) in [("web-reply-from-shared.spokenmargins", "Example Show"), ("web-reply-holder-titled.spokenmargins", "Shared by Ana")] {
            let (contents, margins) = try importFixture(name)
            XCTAssertEqual(contents.manifest.item.showTitle, showTitle, name)
            XCTAssertEqual(contents.manifest.item.episodeGUID, "example-episode-guid-1", name)
            XCTAssertEqual(margins.map(\.approvedTranscript), ["A reply from a friend who does not follow the show."], name)
        }
    }

    func testVoiceMarginImportsWithReadableAudioOfItsLength() throws {
        let (contents, margins) = try importFixture("web-voice.spokenmargins")
        XCTAssertEqual(margins.map(\.anchorEvidence.mediaTimeMs), [30_000, 125_250])
        XCTAssertNil(margins[0].audioPath)
        let voice = margins[1]
        XCTAssertEqual(voice.approvedTranscript, "This is a web Margin, recorded for the packet test.")
        let declared = try XCTUnwrap(voice.audioDurationMs)
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: XCTUnwrap(voice.audioPath)))
        XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatMPEG4AAC)
        let decodedMs = Int((Double(file.length) / file.processingFormat.sampleRate * 1000).rounded())
        // The web writer counts whole AAC frames; AVFoundation drops the encoder's priming, about two frames.
        XCTAssertGreaterThan(decodedMs, 2_500)
        XCTAssertLessThanOrEqual(abs(decodedMs - declared), 150, "declared \(declared) ms, decoded \(decodedMs) ms")
        XCTAssertEqual(contents.manifest.assets.map(\.mimeType), ["audio/mp4"])
    }

    /// The owner's report on Build 35 (#3041): a web packet imported fine and its Margin played when tapped, but never
    /// during playback. A web packet's Margins carry only the sender's clock time, and the placement pass left them
    /// unplaced. Run this fixture through the pass's own steps (the acoustic resolver on a stand-in file, fusion,
    /// apply) and check that every Margin plays during playback, at the sender's time, marked approximate.
    func testWebMarginsArePlacedAtTheSendersTimesAndPlayDuringPlayback() async throws {
        let (_, importedLayer, records) = try importFixtureWithLayer("web-voice.spokenmargins")
        var layer = importedLayer
        XCTAssertTrue(records.allSatisfy { !$0.sentPositionEvidence(in: layer) }, "a web packet sends only clock times")

        let listenersCopy = root.appendingPathComponent("episode.mp3")
        try Data("not the sender's file".utf8).write(to: listenersCopy)
        let queries = records.map {
            PodcastPortableAnchorQuery(packageScopedId: $0.packageScopedId, senderMediaTimeMs: $0.anchorEvidence.mediaTimeMs,
                                       evidence: [], evidenceWasDeclared: !$0.anchorEvidence.machineEvidenceAssetIds.isEmpty)
        }
        let acoustic = try await PodcastAcousticAnchorResolver.resolve(
            queries: queries, recipientAudioURL: listenersCopy, senderExactEditionSHA256: layer.itemIdentity.exactEditionSHA256,
            senderDurationMs: layer.itemIdentity.durationMs, strongSourceIdentity: true)
        let fused = ImportedPodcastPlacement.fuse(
            queries: queries, records: records, acoustic: acoustic, recipientTranscript: nil)
        let placed = ImportedPodcastPlacement.apply(
            fused, to: records, layer: &layer, recipientDigest: String(repeating: "c", count: 64),
            recipientDurationMs: 3_600_000)

        XCTAssertEqual(placed.map(\.resolution.evidenceClass), [.timestampFallback, .timestampFallback])
        XCTAssertEqual(placed.map(\.resolution.localMediaTimeMs), [30_000, 125_250])
        let prompts = SharedMarginPrompts.prompts(
            layers: [layer], recordsByLayerID: [layer.id: placed], announcedIDs: [], includeAnnounced: false)
        XCTAssertEqual(prompts.map(\.interjection.packageScopedId), placed.map(\.packageScopedId), "both play during playback")
        let review = SharedMarginReview.entries(layers: [layer], records: [layer.id: placed])
        XCTAssertEqual(review.map(\.mediaTimeMs), [30_000, 125_250], "both are offered, at the sender's times (#3365)")
        XCTAssertEqual(review.map(\.anchor.isReadAloud), [true, false], "the written one is read aloud, the other is the voice")
        XCTAssertTrue(review.allSatisfy(\.isApproximate), "a clock placement is never shown as a verified one")
    }

    /// A voice Margin the web listener left without words travels with placeholder words in its transcript (#3025),
    /// so every reader back to Build 29, which rejects an empty transcript, imports it with its voice.
    func testWordlessVoiceMarginImportsWithPlaceholderWordsAndItsVoice() throws {
        let (_, margins) = try importFixture("web-voice-placeholder.spokenmargins")
        XCTAssertEqual(margins.count, 1)
        let voice = try XCTUnwrap(margins.first)
        XCTAssertEqual(voice.approvedTranscript, "Voice Margin at 0:45 in “Episode 1 (example episode)”, recorded 30 Oct 2026")
        XCTAssertEqual(voice.anchorEvidence.mediaTimeMs, 45_000)
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: XCTUnwrap(voice.audioPath)))
        XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatMPEG4AAC)
    }
}
