import Foundation
import SessionKit
import SessionKitPersistence
import XCTest

/// A friend who shares again sends the Margins they already sent (#858). Each row is a neighbouring
/// input of the matching rule, run through a real SQLite Library. The same flow with real packets
/// is in CoopResendTests, in Packages/SessionKitTools (#1873).
final class ImportedMarginResendsTests: XCTestCase {
    private var folder: URL!
    private var store: SQLiteSessionStore!
    private let item = SharedItemIdentity(itemType: .podcast, canonicalURL: "https://podcasts.example.com/episodes/harbour-lights", title: "Harbour Lights")
    private var captureOrigins: [String: String] = [:]
    private var clock = Date(timeIntervalSince1970: 1_777_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("resends-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: The rows

    func testTheSamePacketTwiceIsOneLayer() throws {
        let first = packet("O", from: "Ada", [("hello", 60_000), ("again", 120_000)])
        XCTAssertTrue(try send(first).isImported)
        XCTAssertFalse(try send(first).isImported)
        XCTAssertEqual(try visible(), ["Ada|60000|hello", "Ada|120000|again"].sorted())
    }

    func testTheUpdateAfterTheOriginalAddsOnlyTheNewMargin() throws {
        let original = packet("O", from: "Ada", [("one", 60_000), ("two", 120_000)])
        let update = packet("U", from: "Ada", [("one", 60_000), ("two", 120_000), ("three", 180_000)])
        XCTAssertTrue(try send(original).isImported)
        guard case .imported(_, let ids) = try send(update) else { return XCTFail("the update brings a new Margin") }
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(try visible(), ["Ada|60000|one", "Ada|120000|two", "Ada|180000|three"].sorted())
        // The update's names for the Margins already held are kept on them.
        XCTAssertEqual(try identities(of: "one"), [id("O", "O-1"), id("U", "U-1")].sorted(by: Self.order))
    }

    func testTheUpdateBeforeTheOriginalLeavesTheOriginalOut() throws {
        let original = packet("O", from: "Ada", [("one", 60_000), ("two", 120_000)])
        let update = packet("U", from: "Ada", [("one", 60_000), ("two", 120_000), ("three", 180_000)])
        XCTAssertTrue(try send(update).isImported)
        XCTAssertFalse(try send(original).isImported, "everything in it is already held")
        XCTAssertEqual(try visible(), ["Ada|60000|one", "Ada|120000|two", "Ada|180000|three"].sorted())
        XCTAssertEqual(try identities(of: "one"), [id("O", "O-1"), id("U", "U-1")].sorted(by: Self.order))
        // Opening the original again changes nothing.
        XCTAssertFalse(try send(original).isImported)
        XCTAssertEqual(try identities(of: "one").count, 2)
    }

    func testEveryOrderOfThreeShareGivesTheSameMargins() throws {
        let packets = [
            packet("O", from: "Ada", [("one", 60_000)]),
            packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]),
            packet("V", from: "Ada", [("one", 60_000), ("two", 120_000), ("three", 180_000)]),
        ]
        var outcomes: Set<[String]> = []
        var names: Set<[String]> = []
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            try setUpWithError()
            for index in order { _ = try send(packets[index]) }
            outcomes.insert(try visible())
            names.insert(try ["one", "two", "three"].map { try identities(of: $0).map { "\($0.packageDigest)/\($0.packageScopedId)" }.joined(separator: ",") })
            XCTAssertEqual(try visible().count, 3, "order \(order)")
        }
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(names.count, 1, "each Margin is known by every packet name in any order")
    }

    func testAMarginTheFriendDeletedBetweenSharesStaysHeld() throws {
        // The update no longer has "one"; the listener may have heard it or replied to it.
        let original = packet("O", from: "Ada", [("one", 60_000), ("two", 120_000)])
        let update = packet("U", from: "Ada", [("two", 120_000), ("three", 180_000)])
        for order in [[original, update], [update, original]] {
            try setUpWithError()
            for packet in order { _ = try send(packet) }
            XCTAssertEqual(try visible(), ["Ada|60000|one", "Ada|120000|two", "Ada|180000|three"].sorted())
        }
    }

    func testEditedWordsAreAnotherMargin() throws {
        // Without a stable id in the packet an edit can't be told from a new Margin at the same place.
        _ = try send(packet("O", from: "Ada", [("teh point", 60_000)]))
        _ = try send(packet("U", from: "Ada", [("the point", 60_000)]))
        XCTAssertEqual(try visible(), ["Ada|60000|teh point", "Ada|60000|the point"].sorted())
    }

    func testTheSameWordsAtAnotherPlaceAreAnotherMargin() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)]))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000), ("love this", 600_000)]))
        XCTAssertEqual(try visible(), ["Ada|60000|love this", "Ada|600000|love this"].sorted())
    }

    func testTheSameWordsAtTheSamePlaceFromAnotherPersonAreNotMerged() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)]))
        _ = try send(packet("U", from: "Ben", [("love this", 60_000)]))
        XCTAssertEqual(try visible(), ["Ada|60000|love this", "Ben|60000|love this"].sorted())
    }

    func testTwoPeopleWithOneLabelNeedTheSameWordsPlaceAndVoice() throws {
        _ = try send(packet("O", from: "Sam", [("love this", 60_000)]))
        _ = try send(packet("U", from: "Sam", [("love this", 61_000), ("love this!", 60_000)]))
        XCTAssertEqual(try visible().count, 3)
    }

    func testAVoiceMarginAndATextMarginAreNotTheSame() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)]))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000))
        XCTAssertEqual(try visible().count, 2)
        _ = try send(packet("V", from: "Ada", [("love this", 60_000)], voiceMs: 4_000))
        XCTAssertEqual(try visible().count, 2, "the same voice Margin again is the one already held")
    }

    func testAcousticEvidenceIdsDoNotMakeAMarginNew() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], evidence: ["signature-a"]))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000)], evidence: ["signature-b"]))
        XCTAssertEqual(try visible().count, 1)
    }

    func testSpacesAroundTheWordsDoNotMakeAMarginNew() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)]))
        _ = try send(packet("U", from: "Ada", [("  love this\n", 60_000)]))
        XCTAssertEqual(try visible().count, 1)
    }

    func testTheSameMarginsOnAnotherItemAreKept() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], itemId: "item-1"))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000)], itemId: "item-2"))
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "item-1").count, 1)
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "item-2").count, 1)
    }

    func testASenderWithNoLabelIsNeverMerged() throws {
        _ = try send(packet("O", from: nil, [("love this", 60_000)]))
        _ = try send(packet("U", from: nil, [("love this", 60_000)]))
        XCTAssertEqual(try visible().count, 2)
    }

    func testAPacketWithoutAnItemYetIsImportedWhole() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], itemId: nil))
        XCTAssertTrue(try send(packet("U", from: "Ada", [("love this", 60_000)], itemId: nil)).isImported)
    }

    func testTwoIdenticalMarginsInOnePacketKeepBothAndAreNotCountedAgain() throws {
        // Said twice at the same place: both stay. The update that carries both adds neither.
        _ = try send(packet("O", from: "Ada", [("mm", 60_000), ("mm", 60_000)]))
        XCTAssertFalse(try send(packet("U", from: "Ada", [("mm", 60_000), ("mm", 60_000)])).isImported)
        XCTAssertEqual(try visible().count, 2)
        // A third one is new.
        XCTAssertTrue(try send(packet("V", from: "Ada", [("mm", 60_000), ("mm", 60_000), ("mm", 60_000)])).isImported)
        XCTAssertEqual(try visible().count, 3)
    }

    func testALayerTheListenerDeletedIsBroughtBackByTheUpdate() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var layer = try XCTUnwrap(store.loadImportedCommentaryLayers(itemId: "item-1").first)
        layer.deletedAt = clock
        try store.saveImportedCommentaryLayer(layer)
        _ = try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]))
        let live = try store.loadImportedCommentaryLayers(itemId: "item-1").filter { $0.deletedAt == nil }
        XCTAssertEqual(try live.flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }.count, 2)
    }

    func testALayerForTheWrongSourceDoesNotAbsorbTheUpdate() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var layer = try XCTUnwrap(store.loadImportedCommentaryLayers(itemId: "item-1").first)
        layer.sourceResolutionStatus = .wrongSource
        try store.saveImportedCommentaryLayer(layer)
        XCTAssertTrue(try send(packet("U", from: "Ada", [("one", 60_000)])).isImported)
    }

    func testAMarginTheListenerHeardIsNotNewAgain() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        let held = try XCTUnwrap(try margins().first)
        let heardAt = clock
        _ = try store.markImportedCommentaryInterjectionHeard(id: held.id, at: heardAt)
        _ = try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]))
        let all = try margins()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.approvedTranscript == "one" }?.firstHeardAt, heardAt)
        XCTAssertNil(all.first { $0.approvedTranscript == "two" }?.firstHeardAt)
    }

    // MARK: Replies

    func testARepliesParentIsFoundByEitherPacketsName() throws {
        let replyToOriginal = reply("R1", parent: id("O", "O-1"))
        let replyToUpdate = reply("R2", parent: id("U", "U-2"))
        for order in [["O", "U"], ["U", "O"]] {
            try setUpWithError()
            let packets = ["O": packet("O", from: "Ada", [("one", 60_000), ("two", 120_000)]),
                           "U": packet("U", from: "Ada", [("one", 60_000), ("two", 120_000), ("three", 180_000)])]
            for name in order { _ = try send(packets[name]!) }
            _ = try send(replyToOriginal)
            _ = try send(replyToUpdate)
            let graph = try graph()
            let parentOfOne = try XCTUnwrap(margins().first { $0.approvedTranscript == "one" })
            let parentOfTwo = try XCTUnwrap(margins().first { $0.approvedTranscript == "two" })
            for (text, parent) in [("reply to O-1", parentOfOne), ("reply to U-2", parentOfTwo)] {
                let reply = try XCTUnwrap(margins().first { $0.approvedTranscript == text })
                guard case .linked(let link)? = graph.states[.imported(reply.id)] else { return XCTFail("\(text) lost its parent in order \(order)") }
                XCTAssertEqual(link.parent, .imported(parent.id), "\(text) in order \(order)")
            }
        }
    }

    func testAReplySharedAgainKeepsOneCopyAndOneThread() throws {
        let original = packet("O", from: "Ada", [("one", 60_000)])
        let ben1 = reply("B1", parent: id("O", "O-1"), from: "Ben")
        _ = try send(original)
        _ = try send(ben1)
        // Ben shares again; his reply is in the update too.
        let ben2 = packet("B2", from: "Ben", [("reply to O-1", 60_000), ("and another", 90_000)], links: [MarginReplyLink.replying(to: id("O", "O-1"), parentConversationId: nil)])
        _ = try send(ben2)
        let bens = try margins().filter { $0.approvedTranscript.hasPrefix("reply") }
        XCTAssertEqual(bens.count, 1)
        // Ben's first reply is known by both packets (2 edges); the new one by one.
        XCTAssertEqual(try graph().threads.values.map(\.count), [3])
    }

    // MARK: A friend with no name (#5337)
    // A friend who never set a name sends no label, only their phone's random sender id. Each replies packet carries
    // every reply so far; without the id as the sender, each one added all the earlier replies again, and catch-up
    // replayed them.

    private let otherPhone = "99887766554433221100ffeeddccbbaa"

    func testANamelessFriendsCumulativeRepliesAddOnlyTheNewReply() throws {
        let link = MarginReplyLink.replying(to: id("O", "O-1"), parentConversationId: nil)
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        _ = try send(packet("R1", from: nil, [("reply one", 60_000)], links: [link], person: "Ben"), senderId: sender)
        let first = try XCTUnwrap(margins().first { $0.approvedTranscript == "reply one" })
        let heardAt = clock
        _ = try store.markImportedCommentaryInterjectionHeard(id: first.id, at: heardAt)

        let round2 = packet("R2", from: nil, [("reply one", 60_000), ("reply two", 90_000)], links: [link], person: "Ben")
        guard case .imported(_, let ids) = try send(round2, senderId: sender) else { return XCTFail("reply two is new") }
        XCTAssertEqual(ids.count, 1, "only reply two arrives")
        let round3 = packet("R3", from: nil, [("reply one", 60_000), ("reply two", 90_000), ("reply three", 120_000)], links: [link], person: "Ben")
        _ = try send(round3, senderId: sender)

        let replies = try margins().filter { $0.approvedTranscript.hasPrefix("reply") }
        XCTAssertEqual(replies.map(\.approvedTranscript).sorted(), ["reply one", "reply three", "reply two"], "each reply held once")
        XCTAssertEqual(replies.first { $0.approvedTranscript == "reply one" }?.firstHeardAt, heardAt, "the heard reply stays heard")
        XCTAssertEqual(replies.filter(\.isNewToListener).map(\.approvedTranscript).sorted(), ["reply three", "reply two"])
        // Reply one is known by all three packets.
        XCTAssertEqual(try identities(of: "reply one").map(\.packageDigest), ["R1", "R2", "R3"])
        // The same packet opened again adds nothing.
        XCTAssertFalse(try send(round3, senderId: sender).isImported)
    }

    func testAFriendWhoClearsTheirNameIsStillTheSameSender() throws {
        _ = try send(packet("O", from: "Ben", [("one", 60_000)]), senderId: sender)
        XCTAssertTrue(try send(packet("U", from: nil, [("one", 60_000), ("two", 90_000)], person: "Ben"), senderId: sender).isImported)
        XCTAssertEqual(try margins().map(\.approvedTranscript).sorted(), ["one", "two"])
    }

    func testANamelessPacketWithoutASenderIdIsStillImportedWhole() throws {
        _ = try send(packet("O", from: nil, [("one", 60_000)], person: "Ben"), senderId: sender)
        _ = try send(packet("U", from: nil, [("one", 60_000)], person: "Ben"))
        XCTAssertEqual(try margins().count, 2, "nothing ties a packet with no label and no id to anyone")
    }

    func testAnotherPhonesSenderIdDoesNotMergeANamelessFriendsMargins() throws {
        _ = try send(packet("O", from: nil, [("one", 60_000)], person: "Ben"), senderId: sender)
        // The same words and place from someone else's capture: another token, so another Margin.
        _ = try send(packet("U", from: nil, [("one", 60_000)], person: "Mallory"), senderId: otherPhone)
        XCTAssertEqual(try margins().count, 2)
        // Even under Ben's id, Mallory's capture is not Ben's Margin: the token decides, never the id alone.
        _ = try send(packet("V", from: nil, [("one", 60_000)], person: "Mallory"), senderId: sender)
        XCTAssertEqual(try margins().count, 3)
    }

    // MARK: Storage

    func testAMarginThatArrivedOnceHasNoPacketAliases() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(try XCTUnwrap(margins().first)), as: UTF8.self)
        XCTAssertFalse(json.contains("alsoSharedAs"), json)
    }

    func testARecordFromBeforeThisChangeStillDecodes() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let margin = ImportedCommentaryInterjection(
            id: "m", layerId: "l", packageScopedId: "s", createdAt: clock,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1), approvedTranscript: "words"
        )
        let decoded = try JSONDecoder().decode(ImportedCommentaryInterjection.self, from: try encoder.encode(margin))
        XCTAssertNil(decoded.alsoSharedAs)
        XCTAssertNil(decoded.shareProvenance)
        var marked = margin
        marked.alsoSharedAs = [id("U", "U-1")]
        XCTAssertEqual(try JSONDecoder().decode(ImportedCommentaryInterjection.self, from: try encoder.encode(marked)), marked)
    }

    // Audit regressions: these run through the existing importer and real SQLite.
    func testAuditAmbiguousSameLabelKeepsIdenticalMargins() throws {
        _ = try send(packet("O", from: "Sam", [("Agreed", 60_000)]))
        _ = try send(packet("U", from: "Sam", [("Agreed", 60_000)], person: "other Sam"))
        XCTAssertEqual(try visible().count, 2)
    }

    func testAuditAmbiguousSenderNeighboursKeepBoth() throws {
        let labels: [(String?, String?)] = [
            ("Sam", "Sam"), ("Sam", "sam"), ("Sam", "  Sam\n"),
            ("José", "Jose\u{301}"), ("Sam", "Sam!"), (nil, nil), ("", " \n"),
            (String(repeating: "S", count: 120), String(repeating: "S", count: 120)),
            ("Sam", "Sаm") // Cyrillic a is a lookalike, not Latin a.
        ]
        for (first, second) in labels {
            try setUpWithError()
            _ = try send(packet("O", from: first, [("Agreed", 60_000)], provenance: false))
            _ = try send(packet("U", from: second, [("Agreed", 60_000)], provenance: false))
            XCTAssertEqual(try margins().count, 2, "\(String(describing: first)) / \(String(describing: second))")
        }
    }

    func testAuditDifferentReplyRelationshipsKeepBothInEveryOrder() throws {
        let a = MarginReplyLink.replying(to: id("Ada", "a"), parentConversationId: nil)
        let c = MarginReplyLink.replying(to: id("Chris", "c"), parentConversationId: nil)
        let alternatives: [[MarginReplyLink]] = [[], [c], [a, c], [
            MarginReplyLink(conversationId: "another-thread", parentPackageDigest: "Ada", parentPackageScopedId: "a")
        ]]
        for links in alternatives {
            let packets = [packet("O", from: "Ben", [("Agreed", 60_000)], links: [a]),
                           packet("U", from: "Ben", [("Agreed", 60_000)], links: links)]
            for order in [packets, packets.reversed()] {
                try setUpWithError()
                for packet in order { _ = try send(packet) }
                XCTAssertEqual(try margins().count, 2, "links \(links)")
                XCTAssertEqual(Set(try margins().flatMap { $0.replyLinks ?? [] }), Set([a] + links))
            }
        }
    }

    func testAuditStaleResolutionCannotEraseAliases() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var stale = try XCTUnwrap(margins().first)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)]))
        stale.resolution = ImportedAnchorResolution(evidenceClass: .unresolved)
        // A stale pass may itself have a different alias; both must survive.
        stale.alsoSharedAs = [id("V", "V-1")]
        try store.saveImportedCommentaryInterjection(stale)
        XCTAssertEqual(Set(try XCTUnwrap(margins().first).alsoSharedAs ?? []), Set([id("U", "U-1"), id("V", "V-1")]))
        stale.alsoSharedAs = nil
        try store.saveImportedCommentaryInterjection(stale)
        XCTAssertEqual(try XCTUnwrap(margins().first).alsoSharedAs?.count, 2)
    }

    func testAuditAllDeduplicatedMarginsStillSaveLayerArtifacts() throws {
        let proposal = PortableListeningMapProposalArtifact(id: "map", createdAt: clock, generator: "test", scenes: [
            PortableListeningMapScene(
                id: "scene", order: 0, summaryText: "The speaker introduces the question.",
                summaryProvenance: .senderAuthored, eligibility: .eligible,
                startAnchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 0),
                endAnchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 120_000)
            )
        ])
        XCTAssertTrue(PortableListeningMapContract.violations(in: proposal, itemText: nil).isEmpty)
        let spine = EditionFingerprintSpineArtifact(id: "spine", itemId: "item-1", createdAt: clock, landmarks: [])
        let sketch = TranscriptPhraseSketchArtifact(id: "sketch", itemId: "item-1", saltBase64: "salt", createdAt: clock, windows: [])
        for reverse in [false, true] {
            try setUpWithError()
            let original = packet("O", from: "Ada", [("one", 60_000)])
            let update = packet("U", from: "Ada", [("one", 60_000)])
            let layer = ImportedCommentaryLayer(
                id: "layer-U", itemId: "item-1", packageDigest: "U", packageId: "package-U",
                itemIdentity: item, displayLabel: "Ada", importedAt: clock, isEnabled: true,
                listeningMapProposals: [proposal], editionFingerprintSpines: [spine],
                transcriptPhraseSketches: [sketch], episodeMapEvidencePaths: ["signature": "/local/signature"]
            )
            if !reverse { _ = try send(original) }
            _ = try ImportedMarginResends.importLayer(layer, interjections: update.margins, repository: store)
            if reverse { _ = try send(original) }
            let saved = try XCTUnwrap(store.loadImportedCommentaryLayer(packageDigest: "U"))
            XCTAssertTrue(ImportedMarginResends.hasLayerArtifacts(saved), "the app must schedule artifact-only layers")
            if !reverse { XCTAssertTrue(try store.loadImportedCommentaryInterjections(layerId: saved.id).isEmpty) }
            XCTAssertEqual(saved.listeningMapProposals, [proposal])
            XCTAssertEqual(saved.editionFingerprintSpines, [spine])
            XCTAssertEqual(saved.transcriptPhraseSketches, [sketch])
            XCTAssertEqual(saved.episodeMapEvidencePaths, ["signature": "/local/signature"])
            XCTAssertEqual(try margins().count, 1)
        }
    }

    func testAuditProvenanceBearingSenderNeighbours() throws {
        let labels: [(String?, String?, Int)] = [
            ("Sam", "Sam", 1), ("Sam", "sam", 2), ("Sam", "  Sam\n", 1),
            ("José", "Jose\u{301}", 1), ("Sam", "Sam!", 2), (nil, nil, 2), ("", " \n", 2),
            (String(repeating: "S", count: 120), String(repeating: "S", count: 120), 1),
            ("Sam", "Sаm", 2)
        ]
        for (first, second, count) in labels {
            try setUpWithError()
            _ = try send(packet("O", from: first, [("Agreed", 60_000)], person: "one person"))
            _ = try send(packet("U", from: second, [("Agreed", 60_000)], person: "one person"))
            XCTAssertEqual(try margins().count, count, "\(String(describing: first)) / \(String(describing: second))")
        }
    }

    func testAuditProvenanceBearingWordNeighbours() throws {
        let words: [(String, String, Int)] = [
            ("Agreed", "agreed", 2), ("Agreed", " \nAgreed\t", 1), ("Café", "Cafe\u{301}", 1),
            ("Agreed", "Agreed!", 2), ("", " \n", 1),
            (String(repeating: "x", count: 50_000), String(repeating: "x", count: 50_000), 1),
            ("Agreed", "Аgreed", 2)
        ]
        for (first, second, count) in words {
            try setUpWithError()
            _ = try send(packet("O", from: "Ada", [(first, 60_000)]))
            _ = try send(packet("U", from: "Ada", [(second, 60_000)]))
            XCTAssertEqual(try margins().count, count)
        }
    }

    func testAuditReplyLinkOrderIsIrrelevant() throws {
        let a = MarginReplyLink.replying(to: id("Ada", "a"), parentConversationId: nil)
        let c = MarginReplyLink.replying(to: id("Chris", "c"), parentConversationId: nil)
        _ = try send(packet("O", from: "Ben", [("Agreed", 60_000)], links: [a, c]))
        _ = try send(packet("U", from: "Ben", [("Agreed", 60_000)], links: [c, a]))
        XCTAssertEqual(try margins().count, 1)
        XCTAssertEqual(try identities(of: "Agreed").count, 2)
    }

    func testAuditLegacyAndDistinctRecordingsNeverMerge() throws {
        for legacy in [false, true] {
            try setUpWithError()
            _ = try send(packet("O", from: "Sam", [("Agreed", 60_000)], voiceMs: 4_000, provenance: !legacy))
            _ = try send(packet("U", from: "Sam", [("Agreed", 60_000)], voiceMs: 4_000, provenance: !legacy, person: "another Sam"))
            XCTAssertEqual(try margins().count, 2)
        }
    }

    // MARK: Read aloud on a re-sent Margin (#3452)

    func testASenderWhoFlipsReadAloudOffChangesTheHeldMargin() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        XCTAssertNil(try XCTUnwrap(margins().first).senderReadAloud)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: false))
        let held = try margins()
        XCTAssertEqual(held.count, 1, "A flip must not make a second copy")
        XCTAssertEqual(held.first?.senderReadAloud, false)
        XCTAssertEqual(held.first?.readsAloud, false)
        XCTAssertEqual(held.first?.alsoSharedAs, [id("U", "U-1")], "The alias is added in the same pass")
    }

    /// The sender's app sends no key for "read aloud" and starts every draft at the default, so a re-share that only
    /// repeats an earlier Margin must not cancel the earlier "don't read aloud" (audit on 084da4b).
    func testAResendWithNoChoiceKeepsTheEarlierDontReadAloud() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], readAloud: false))
        _ = try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]))
        let held = try margins().first { $0.approvedTranscript == "one" }
        XCTAssertEqual(held?.senderReadAloud, false)
        XCTAssertEqual(held?.readsAloud, false)
        XCTAssertNil(held?.senderReadAloudAt, "Nothing changed, so nothing is stamped")
        XCTAssertEqual(held?.alsoSharedAs, [id("U", "U-1")], "The alias still arrives")
        XCTAssertEqual(try margins().count, 2)
        // An explicit false again, then no choice again: it stays off.
        _ = try send(packet("V", from: "Ada", [("one", 60_000)], readAloud: false))
        _ = try send(packet("W", from: "Ada", [("one", 60_000)]))
        XCTAssertEqual(try margins().first { $0.approvedTranscript == "one" }?.readsAloud, false)
    }

    /// #3472: the sender's app now writes an explicit "on" when the Margin's last share said "off", so the held copy
    /// can follow the sender back.
    func testASenderWhoTurnsReadAloudBackOnChangesTheHeldMarginBack() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], readAloud: false))
        XCTAssertEqual(try XCTUnwrap(margins().first).readsAloud, false)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: true))
        let held = try margins()
        XCTAssertEqual(held.count, 1, "A flip must not make a second copy")
        XCTAssertEqual(held.first?.senderReadAloud, true)
        XCTAssertEqual(held.first?.readsAloud, true)
        XCTAssertNotNil(held.first?.senderReadAloudAt, "A change is stamped")
        XCTAssertEqual(held.first?.alsoSharedAs, [id("U", "U-1")], "The alias is added in the same pass")
        // And off again, then a packet with no choice: still off.
        _ = try send(packet("V", from: "Ada", [("one", 60_000)], readAloud: false))
        _ = try send(packet("W", from: "Ada", [("one", 60_000)]))
        XCTAssertEqual(try XCTUnwrap(margins().first).readsAloud, false)
    }

    func testAnExplicitOnWhenNothingWasTurnedOffChangesNothing() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: true))
        let held = try XCTUnwrap(margins().first)
        XCTAssertNil(held.senderReadAloud, "The held copy is left as it was")
        XCTAssertNil(held.senderReadAloudAt, "Nothing changed, so nothing is stamped")
        XCTAssertTrue(held.readsAloud)
    }

    func testAListenersOwnChoiceBeatsTheSendersTurningItBackOn() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], readAloud: false))
        var mine = try XCTUnwrap(margins().first)
        mine.listenerReadAloud = false
        try store.saveImportedCommentaryInterjection(mine)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: true))
        let held = try XCTUnwrap(margins().first)
        XCTAssertEqual(held.senderReadAloud, false, "The held copy is left as it is")
        XCTAssertEqual(held.listenerReadAloud, false)
        XCTAssertFalse(held.readsAloud)
    }

    func testARecordingHasNoChoiceToTurnBackOn() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], voiceMs: 4_000, recording: true))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], voiceMs: 4_000, readAloud: true, recording: true))
        XCTAssertNil(try XCTUnwrap(margins().first).senderReadAloud)
    }

    func testTheSameChoiceAgainChangesNothing() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], readAloud: false))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: false))
        let held = try XCTUnwrap(margins().first)
        XCTAssertEqual(held.senderReadAloud, false)
        XCTAssertNil(held.senderReadAloudAt, "Only a change is stamped")
    }

    func testAListenersOwnChoiceBeatsAResentFlip() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var mine = try XCTUnwrap(margins().first)
        mine.listenerReadAloud = false
        try store.saveImportedCommentaryInterjection(mine)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: false))
        _ = try send(packet("V", from: "Ada", [("one", 60_000)], readAloud: true))
        let held = try XCTUnwrap(margins().first)
        XCTAssertEqual(held.listenerReadAloud, false)
        XCTAssertNil(held.senderReadAloud, "The held copy is left as it is")
        XCTAssertEqual(held.readsAloud, false)
        XCTAssertEqual(held.alsoSharedAs?.count, 2, "The aliases still arrive")
    }

    func testAMarginWithARecordingHasNoChoiceToChange() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], voiceMs: 4_000, recording: true))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], voiceMs: 4_000, readAloud: false, recording: true))
        let held = try XCTUnwrap(margins().first)
        XCTAssertNil(held.senderReadAloud)
        XCTAssertEqual(held.readsAloud, false)
        XCTAssertEqual(held.alsoSharedAs?.count, 1)
    }

    // MARK: The sender's run-up length on a re-sent Margin (#4171)

    func testAResentMarginTakesTheSendersNewLeadIn() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        XCTAssertNil(try XCTUnwrap(margins().first).senderLeadInMs)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], leadInMs: 60_000))
        let held = try margins()
        XCTAssertEqual(held.count, 1, "A change of length must not make a second copy")
        XCTAssertEqual(held.first?.senderLeadInMs, 60_000)
        XCTAssertNotNil(held.first?.senderLeadInAt, "A change is stamped")
        XCTAssertEqual(held.first?.alsoSharedAs, [id("U", "U-1")], "The alias is added in the same pass")
        XCTAssertNil(held.first?.senderReadAloud, "The read-aloud choice is a separate thing")
    }

    /// The sender's app writes no key for the 20 s default, so a re-share that only repeats an earlier Margin must not
    /// cancel an earlier length.
    func testAResendWithNoLeadInKeepsTheEarlierLength() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], leadInMs: 120_000))
        _ = try send(packet("U", from: "Ada", [("one", 60_000), ("two", 90_000)]))
        let held = try margins().first { $0.approvedTranscript == "one" }
        XCTAssertEqual(held?.senderLeadInMs, 120_000)
        XCTAssertNil(held?.senderLeadInAt, "Nothing changed, so nothing is stamped")
        XCTAssertEqual(try margins().count, 2)
    }

    /// Re-shared at 20 sec after a minute: the sender's app writes 20 000 out loud, and the copy comes back to 20 s.
    func testASenderTakingTheLengthBackToTwentySecondsResetsTheHeldCopy() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], leadInMs: 60_000))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], leadInMs: SenderLeadIn.defaultMs))
        XCTAssertEqual(try XCTUnwrap(margins().first).senderLeadInMs, SenderLeadIn.defaultMs)
        XCTAssertEqual(try margins().count, 1)
    }

    func testTheSameLeadInAgainChangesNothing() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], leadInMs: 45_000))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], leadInMs: 45_000))
        let held = try XCTUnwrap(margins().first)
        XCTAssertEqual(held.senderLeadInMs, 45_000)
        XCTAssertNil(held.senderLeadInAt, "Only a change is stamped")
    }

    /// Unlike the read-aloud choice, a spoken Margin has a run-up too, and the listener has no choice of their own
    /// that beats the sender's.
    func testARecordedMarginFollowsTheSendersLeadInToo() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], voiceMs: 4_000, recording: true))
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], voiceMs: 4_000, recording: true, leadInMs: 30_000))
        XCTAssertEqual(try XCTUnwrap(margins().first).senderLeadInMs, 30_000)
    }

    func testACopyLoadedBeforeTheLeadInResendCannotUndoIt() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var stale = try XCTUnwrap(margins().first)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], leadInMs: 60_000))
        stale.firstHeardAt = clock // the app saves a stale copy after the resend, as a hearing would
        try store.saveImportedCommentaryInterjection(stale)
        let held = try XCTUnwrap(margins().first)
        XCTAssertEqual(held.senderLeadInMs, 60_000, "A stale save mustn't undo the newer length")
        XCTAssertNotNil(held.firstHeardAt)
    }

    func testALeadInChangeNeverMergesTwoSendersOrMakesACopy() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)], leadInMs: 60_000))
        _ = try send(packet("U", from: "Bea", [("one", 60_000)], person: "Bea", leadInMs: 10_000))
        XCTAssertEqual(try margins().count, 2, "Another person's identical words are another Margin")
        XCTAssertEqual(Set(try margins().map(\.senderLeadInMs)), [60_000, 10_000])
    }

    func testACopyLoadedBeforeTheResendCannotUndoTheFlip() throws {
        _ = try send(packet("O", from: "Ada", [("one", 60_000)]))
        var stale = try XCTUnwrap(margins().first)
        _ = try send(packet("U", from: "Ada", [("one", 60_000)], readAloud: false))
        stale.resolution = ImportedAnchorResolution(evidenceClass: .unresolved)
        try store.saveImportedCommentaryInterjection(stale)
        XCTAssertEqual(try XCTUnwrap(margins().first).senderReadAloud, false)
    }

    func testTheFlipSurvivesInMemoryToo() throws {
        let memory = InMemorySessionRepository()
        let layer = ImportedCommentaryLayer(
            id: "layer-O", itemId: "item-1", packageDigest: "O", packageId: "package-O",
            itemIdentity: item, displayLabel: "Ada", importedAt: clock, isEnabled: true
        )
        let first = packet("O", from: "Ada", [("one", 60_000)])
        _ = try ImportedMarginResends.importLayer(layer, interjections: first.margins, repository: memory)
        var stale = try XCTUnwrap(memory.loadImportedCommentaryInterjections(layerId: "layer-O").first)
        let again = packet("U", from: "Ada", [("one", 60_000)], readAloud: false)
        let layerU = ImportedCommentaryLayer(
            id: "layer-U", itemId: "item-1", packageDigest: "U", packageId: "package-U",
            itemIdentity: item, displayLabel: "Ada", importedAt: clock.addingTimeInterval(1), isEnabled: true
        )
        _ = try ImportedMarginResends.importLayer(layerU, interjections: again.margins, repository: memory)
        try memory.saveImportedCommentaryInterjection(stale)
        stale = try XCTUnwrap(memory.loadImportedCommentaryInterjections(layerId: "layer-O").first)
        XCTAssertEqual(stale.senderReadAloud, false)
    }

    func testARecordFromBeforeThisChangeDecodesWithoutAStamp() throws {
        let margin = ImportedCommentaryInterjection(
            id: "m", layerId: "l", packageScopedId: "s", createdAt: clock,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1), approvedTranscript: "words", senderReadAloud: false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(margin), as: UTF8.self)
        XCTAssertFalse(json.contains("senderReadAloudAt"), json)
        XCTAssertNil(try JSONDecoder().decode(ImportedCommentaryInterjection.self, from: Data(json.utf8)).senderReadAloudAt)
    }

    // MARK: Report this link on a Margin held before the link (#2846)

    private let linkA = "0123456789abcdef0123456789abcdef"
    private let linkB = "fedcba9876543210fedcba9876543210"
    private let sender = "00112233445566778899aabbccddeeff"

    // MARK: Book clubs (#1799)

    private func words(inLayer digest: String) throws -> [String] {
        try store.loadImportedCommentaryInterjections(layerId: "layer-\(digest)").map(\.approvedTranscript).sorted()
    }

    /// Design, "Friend rows": a Margin Ana sent directly and also posted to a club keeps whichever layer came first and
    /// counts once, there, in either order (audit on dc9d695, finding 2). Each packet's new Margins go into its own layer.
    func testAMarginSharedDirectlyAndPostedToAClubIsHeldOnce() throws {
        try send(packet("A", from: "Ana", [("salt tax", 10_000)]))
        try send(packet("B", from: "Ana", [("salt tax", 10_000), ("trade route", 20_000)]), scope: .club(ownedLayerIds: []))
        XCTAssertEqual(try words(inLayer: "A"), ["salt tax"])
        XCTAssertEqual(try words(inLayer: "B"), ["trade route"], "the club post leaves the direct Margin where it is")

        try send(
            packet("C", from: "Ana", [("salt tax", 10_000), ("trade route", 20_000), ("ports", 30_000)]),
            scope: .direct(clubOwnedLayerIds: ["layer-B"])
        )
        XCTAssertEqual(try words(inLayer: "C"), ["ports"], "a direct packet doesn't add the club's Margin again")

        try send(
            packet("D", from: "Ana", [("salt tax", 10_000), ("trade route", 20_000), ("ports", 30_000), ("silt", 40_000)]),
            scope: .club(ownedLayerIds: ["layer-B"])
        )
        XCTAssertEqual(try words(inLayer: "D"), ["silt"])
        XCTAssertEqual(try visible().sorted(), ["Ana|10000|salt tax", "Ana|20000|trade route", "Ana|30000|ports", "Ana|40000|silt"].sorted())

        // A club post that only repeats a direct Margin names the direct layer and adds nothing.
        let repeated = try send(packet("E", from: "Ana", [("salt tax", 10_000)]), scope: .club(ownedLayerIds: ["layer-B", "layer-D"]))
        XCTAssertEqual(repeated, .duplicate(existingLayerId: "layer-A"))
    }

    /// The same Margin posted to two clubs is held once, in the first.
    func testAClubPostDoesNotAddAMarginAnotherClubHolds() throws {
        try send(packet("A", from: "Ana", [("salt tax", 10_000)]), scope: .club(ownedLayerIds: []))
        try send(packet("B", from: "Ana", [("salt tax", 10_000), ("silt", 20_000)]), scope: .club(ownedLayerIds: []))
        XCTAssertEqual(try words(inLayer: "A"), ["salt tax"])
        XCTAssertEqual(try words(inLayer: "B"), ["silt"])
    }

    /// A club post that repeats a Margin held in a direct layer from an older build (no sender id) never gives that
    /// layer its per-club sender id, so hiding Ana in the club doesn't hide what she sent directly.
    func testAClubPostNeverGivesItsSenderIdToADirectLayer() throws {
        try send(packet("A", from: "Ana", [("salt tax", 10_000)]))
        try send(packet("B", from: "Ana", [("salt tax", 10_000)]), senderId: sender, scope: .club(ownedLayerIds: []))
        XCTAssertNil(try store.loadImportedCommentaryLayer(id: "layer-A")?.senderId)
        try send(packet("C", from: "Ana", [("salt tax", 10_000)]), senderId: sender)
        XCTAssertEqual(try store.loadImportedCommentaryLayer(id: "layer-A")?.senderId, sender, "a direct repeat still back-fills it")
    }

    private func linkIds() throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try layers().map { ($0.packageDigest, $0.shareLinkId ?? "-") })
    }

    func testAReShareThroughALinkGivesTheEarlierFileTheLink() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]), linkId: linkA)
        XCTAssertEqual(try linkIds(), ["O": linkA, "U": linkA])
    }

    func testAReShareWithNothingNewStillGivesTheHeldLayerTheLink() throws {
        try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]))
        XCTAssertFalse(try send(packet("O", from: "Ada", [("one", 60_000)]), linkId: linkA).isImported)
        XCTAssertEqual(try linkIds(), ["U": linkA])
    }

    func testAHeldLinkIsKeptWhenAnotherLinkBringsTheSameMargins() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]), linkId: linkA)
        try send(packet("U", from: "Ada", [("one", 60_000), ("two", 120_000)]), linkId: linkB)
        XCTAssertEqual(try linkIds(), ["O": linkA, "U": linkB])
    }

    func testALinkThatIsNotALinkIdIsNotKept() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        for bad in ["", "../x", "0123456789ABCDEF0123456789ABCDEF", String(linkA.dropLast()), linkA + "0", "https://example.com/l/" + linkA] {
            try send(packet("U", from: "Ada", [("one", 60_000)]), linkId: bad)
        }
        XCTAssertEqual(try linkIds(), ["O": "-"])
    }

    func testALinkOnlyReachesTheLayersHoldingTheRepeatedMargins() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("B", from: "Ada", [("other", 180_000)]))
        try send(packet("C", from: "Ben", [("one", 60_000)], person: "Ben"))
        try send(packet("U", from: "Ada", [("one", 60_000)]), linkId: linkA)
        XCTAssertEqual(try linkIds(), ["O": linkA, "B": "-", "C": "-"])
    }

    func testTheSenderIdAndTheLinkBothSurviveOneReShare() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("U", from: "Ada", [("one", 60_000)]), linkId: linkA, senderId: sender)
        let held = try XCTUnwrap(layers().first { $0.packageDigest == "O" })
        XCTAssertEqual(held.shareLinkId, linkA)
        XCTAssertEqual(held.senderId, sender, "the link back-fill must not save an older copy over the sender id")
    }

    // MARK: Sender id back-fill needs the share token (#2846, owner's call 2026-11-09)
    // An older layer learns a sender id from a later packet only when that packet repeats one of its Margins with the
    // same share token. A label and words alone are not enough: a packet made under a friend's label by someone else
    // must not tie its id to the friend's older layer, or hiding that id would hide the friend's Margins.

    private let stranger = "ffeeddccbbaa99887766554433221100"

    private func senderIdOfOlderLayer() throws -> String? {
        try XCTUnwrap(layers().first { $0.packageDigest == "O" }).senderId
    }

    func testTheSameShareTokenBackFillsTheSenderId() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("U", from: "Ada", [("one", 60_000)]), senderId: sender)
        XCTAssertEqual(try senderIdOfOlderLayer(), sender)
    }

    func testAnotherShareTokenOnTheSameLabelAndWordsDoesNotBackFillTheSenderId() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        // Same label, words and place; a different person's capture, so a different token.
        try send(packet("U", from: "Ada", [("one", 60_000)], person: "Mallory"), senderId: stranger)
        XCTAssertNil(try senderIdOfOlderLayer())
        XCTAssertEqual(try visible(), ["Ada|60000|one", "Ada|60000|one"], "the lookalike is its own Margin")
    }

    func testAPacketWithoutShareTokensDoesNotBackFillTheSenderId() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("U", from: "Ada", [("one", 60_000)], provenance: false), senderId: stranger)
        XCTAssertNil(try senderIdOfOlderLayer())
        XCTAssertEqual(try layers().count, 2, "an older packet without tokens still imports, whole")
    }

    func testAnOlderLayerWithoutShareTokensIsNeverBackFilled() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)], provenance: false))
        try send(packet("U", from: "Ada", [("one", 60_000)], provenance: false), senderId: sender)
        try send(packet("V", from: "Ada", [("one", 60_000)]), senderId: sender)
        XCTAssertNil(try senderIdOfOlderLayer(), "nothing ties a token-less layer to anyone")
        XCTAssertEqual(try layers().count, 3)
    }

    func testOneMatchingTokenDoesNotLinkTheLayersItDoesNotHold() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try send(packet("B", from: "Ada", [("other", 180_000)]))
        try send(packet("U", from: "Ada", [("one", 60_000), ("other", 180_000)], person: "Mallory"), senderId: stranger)
        XCTAssertNil(try senderIdOfOlderLayer())
        XCTAssertNil(try XCTUnwrap(layers().first { $0.packageDigest == "B" }).senderId)
    }

    func testALayerThatAlreadyHasASenderIdKeepsIt() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]), senderId: sender)
        try send(packet("U", from: "Ada", [("one", 60_000)]), senderId: stranger)
        XCTAssertEqual(try senderIdOfOlderLayer(), sender)
    }

    func testRememberingALinkOnAHeldPacket() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        try ImportedMarginResends.rememberShareLink(linkA, onLayerWithDigest: "O", repository: store)
        XCTAssertEqual(try linkIds(), ["O": linkA])
        try ImportedMarginResends.rememberShareLink(linkB, onLayerWithDigest: "O", repository: store)
        XCTAssertEqual(try linkIds(), ["O": linkA], "the first link stays")
    }

    func testRememberingALinkIgnoresBadValuesMissingPacketsAndDeletedLayers() throws {
        try send(packet("O", from: "Ada", [("one", 60_000)]))
        for bad in [nil, "", "nope", "../" + linkA] {
            try ImportedMarginResends.rememberShareLink(bad, onLayerWithDigest: "O", repository: store)
        }
        try ImportedMarginResends.rememberShareLink(linkA, onLayerWithDigest: "no-such-packet", repository: store)
        var layer = try XCTUnwrap(layers().first)
        layer.deletedAt = clock
        try store.saveImportedCommentaryLayer(layer)
        try ImportedMarginResends.rememberShareLink(linkA, onLayerWithDigest: "O", repository: store)
        XCTAssertEqual(try linkIds(), ["O": "-"])
    }

    func testTheLinkBackFillSurvivesInMemoryToo() throws {
        let memory = InMemorySessionRepository()
        let first = packet("O", from: "Ada", [("one", 60_000)])
        let layerO = ImportedCommentaryLayer(
            id: "layer-O", itemId: "item-1", packageDigest: "O", packageId: "package-O", itemIdentity: item,
            displayLabel: "Ada", importedAt: clock, isEnabled: true)
        _ = try ImportedMarginResends.importLayer(layerO, interjections: first.margins, repository: memory)
        try ImportedMarginResends.rememberShareLink(linkA, onLayerWithDigest: "O", repository: memory)
        XCTAssertEqual(try memory.loadImportedCommentaryLayer(packageDigest: "O")?.shareLinkId, linkA)
    }

    // MARK: Text places (#3708)
    // The rows above place Margins by media time only. A Margin on a page or a transcript is placed by
    // these fields, so each one gets its own neighbouring row: the same words from the same friend,
    // one field apart, are two Margins; none apart is one. (A Unicode re-spelling needs no row: Swift compares canonically equivalent
    // strings as equal, so the fingerprint cannot tell them apart whether or not it normalizes.)

    private var baseTextPlace: PortableAnchorEvidence {
        PortableAnchorEvidence(
            anchorType: .text, startChar: 120, endChar: 160, exactText: "the harbour light", prefix: "past ", suffix: " again",
            roughPercent: 40, transcriptSegmentId: "seg-4", chapterTitle: "Harbour")
    }

    private func textPlace(
        type: AnchorType? = nil, startChar: Int? = nil, endChar: Int? = nil, exactText: String? = nil,
        prefix: String? = nil, suffix: String? = nil, roughPercent: Int? = nil, transcriptSegmentId: String? = nil,
        chapterTitle: String? = nil
    ) -> PortableAnchorEvidence {
        let base = baseTextPlace
        return PortableAnchorEvidence(
            anchorType: type ?? base.anchorType, startChar: startChar ?? base.startChar, endChar: endChar ?? base.endChar,
            exactText: exactText ?? base.exactText, prefix: prefix ?? base.prefix, suffix: suffix ?? base.suffix,
            roughPercent: roughPercent ?? base.roughPercent, transcriptSegmentId: transcriptSegmentId ?? base.transcriptSegmentId,
            chapterTitle: chapterTitle ?? base.chapterTitle)
    }

    private func held(whenResentWith changed: PortableAnchorEvidence) throws -> Int {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], place: baseTextPlace))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000)], place: changed))
        return try margins().count
    }

    func testTheSameTextPlaceAgainIsTheMarginAlreadyHeld() throws {
        XCTAssertEqual(try held(whenResentWith: baseTextPlace), 1)
    }

    func testAnotherStartCharIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(startChar: 121)), 2)
    }

    func testAnotherEndCharIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(endChar: 161)), 2)
    }

    func testAnotherExactTextIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(exactText: "the harbour lights")), 2)
    }

    func testAnotherPrefixIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(prefix: "by ")), 2)
    }

    func testAnotherSuffixIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(suffix: " once more")), 2)
    }

    func testAnotherRoughPercentIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(roughPercent: 41)), 2)
    }

    func testAnotherTranscriptSegmentIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(transcriptSegmentId: "seg-5")), 2)
    }

    func testAnotherChapterTitleIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(chapterTitle: "Lighthouse")), 2)
    }

    func testAnotherAnchorTypeIsAnotherMargin() throws {
        XCTAssertEqual(try held(whenResentWith: textPlace(type: .transcript)), 2)
    }

    // MARK: A point widened to a sentence (#5558, audit on 0706e54)
    // A Margin made at a point travelled from older builds as a zero-width anchor with no quote; from #5558 the sender's
    // build sends it as a sentence with its quote. The same Margin re-shared after the update is the one already held.

    private var point: PortableAnchorEvidence {
        PortableAnchorEvidence(anchorType: .text, startChar: 120, endChar: 120, prefix: "past ", suffix: " again", roughPercent: 40)
    }

    private func widened(prefix: String = "past ", type: AnchorType = .text) -> PortableAnchorEvidence {
        PortableAnchorEvidence(
            anchorType: type, startChar: 120, endChar: 160, exactText: "The harbour light turns.", prefix: prefix, suffix: " again",
            roughPercent: 40)
    }

    func testAPointResentAsASentenceIsTheMarginAlreadyHeld() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point))
        XCTAssertFalse(try send(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened())).isImported)
        XCTAssertEqual(try margins().count, 1)
        XCTAssertEqual(try identities(of: "love this"), [id("O", "O-1"), id("U", "U-1")].sorted(by: Self.order))
    }

    func testAPointResentAsASentenceWithAnythingElseChangedIsAnotherMargin() throws {
        let rows: [(String, Packet)] = [
            ("other words", packet("U", from: "Ada", [("love that", 60_000)], voiceMs: 4_000, place: widened())),
            ("other recording length", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 5_000, place: widened())),
            ("other context", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened(prefix: "by "))),
            ("other anchor type", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened(type: .transcript))),
            ("another Margin's share token", packet("U", from: "Ada", [("love this", 61_000)], voiceMs: 4_000, place: widened())),
            ("no share token", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, provenance: false, place: widened())),
        ]
        for (label, update) in rows {
            try setUpWithError()
            _ = try send(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point))
            _ = try send(update)
            XCTAssertEqual(try margins().count, 2, label)
        }
    }

    func testTwoPointsResentAsSentencesEachFindTheirOwnHeldMargin() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000), ("love this", 60_000)], voiceMs: 4_000, place: point))
        _ = try send(packet("U", from: "Ada", [("love this", 60_000), ("love this", 60_000)], voiceMs: 4_000, place: widened()))
        XCTAssertEqual(try margins().count, 2, "each held Margin answers for one")
    }

    // Audit on 79478df: the match holds in either order, and a held copy nothing placed takes the place the resend found.

    func testASentenceOpenedBeforeTheOlderPointIsStillOneMargin() throws {
        _ = try send(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened()))
        XCTAssertFalse(try send(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point)).isImported)
        XCTAssertEqual(try margins().count, 1)
        XCTAssertEqual(try identities(of: "love this"), [id("O", "O-1"), id("U", "U-1")].sorted(by: Self.order))
    }

    private let placedOnTheSentence = ImportedAnchorResolution(
        evidenceClass: .articleTextVerified, localStartChar: 120, localEndChar: 160, confidence: 1)

    private func withResolution(_ packet: Packet, _ resolution: ImportedAnchorResolution) -> Packet {
        Packet(digest: packet.digest, label: packet.label, itemId: packet.itemId, margins: packet.margins.map {
            var margin = $0
            margin.resolution = resolution
            return margin
        }, links: packet.links)
    }

    func testAnUnplacedHeldPointTakesThePlaceItsResentSentenceFound() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point))
        XCTAssertFalse(SharedMarginPlacementStatus.isPlaced(try XCTUnwrap(margins().first).resolution), "the older packet placed nothing")
        _ = try send(withResolution(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened()), placedOnTheSentence))
        XCTAssertEqual(try margins().map(\.resolution), [placedOnTheSentence])
    }

    func testAPlacedHeldMarginKeepsItsPlaceWhenResent() throws {
        let heldPlace = ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 118, localEndChar: 160, confidence: 0.84)
        _ = try send(withResolution(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point), heldPlace))
        _ = try send(withResolution(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened()), placedOnTheSentence))
        XCTAssertEqual(try margins().map(\.resolution), [heldPlace])
    }

    func testAnUnplacedResendNeverUnplacesAHeldMargin() throws {
        _ = try send(withResolution(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened()), placedOnTheSentence))
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point))
        XCTAssertEqual(try margins().map(\.resolution), [placedOnTheSentence])
    }

    private func withClips(_ packet: Packet, _ clips: LandmarkClipPair) -> Packet {
        Packet(digest: packet.digest, label: packet.label, itemId: packet.itemId, margins: packet.margins.map {
            var margin = $0
            margin.landmarkClips = clips
            return margin
        }, links: packet.links)
    }

    private let clips = LandmarkClipPair(
        clip: LandmarkClip(clipStartMs: 52_000, clipEndMs: 60_000, hashes: "AAAAAAA="), after: nil)

    /// A friend's older build sent the Margin with no landmark clips; their newer build sends it again with them, so a
    /// streamed copy can place the Margin the listener already holds (#6017, audit on 1706775).
    func testAHeldMarginWithoutClipsTakesTheClipsOfItsResend() throws {
        _ = try send(packet("O", from: "Ada", [("love this", 60_000)]))
        XCTAssertNil(try XCTUnwrap(margins().first).landmarkClips)
        _ = try send(withClips(packet("U", from: "Ada", [("love this", 60_000)]), clips))
        XCTAssertEqual(try margins().map(\.landmarkClips), [clips])
    }

    // The co-op packet check keys copies with `CopyKey`; it must pair the same Margins `plan` does (#5580).

    private func copyKey(_ packet: Packet) throws -> ImportedMarginResends.CopyKey {
        ImportedMarginResends.copyKey(packageDigest: packet.digest, sender: packet.label, margin: try XCTUnwrap(packet.margins.first))
    }

    func testACopyKeyPairsAPointWithItsSentenceAsThePlanDoes() throws {
        let older = try copyKey(packet("O", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: point))
        let newer = try copyKey(packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened()))
        XCTAssertEqual(older, newer)
        XCTAssertEqual(newer, older)
        XCTAssertEqual([older: 1][newer], 1, "one bucket, whichever copy the check holds")
        let rows: [(String, Packet)] = [
            ("other context", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, place: widened(prefix: "by "))),
            ("another Margin's share token", packet("U", from: "Ada", [("love this", 61_000)], voiceMs: 4_000, place: widened())),
            ("no share token", packet("U", from: "Ada", [("love this", 60_000)], voiceMs: 4_000, provenance: false, place: widened())),
            ("another sender", packet("U", from: "Ben", [("love this", 60_000)], voiceMs: 4_000, person: "Ada", place: widened())),
        ]
        for (label, other) in rows { XCTAssertNotEqual(older, try copyKey(other), label) }
    }

    func testACopyKeyStillTellsTwoSentencesOneFieldApart() throws {
        let base = try copyKey(packet("O", from: "Ada", [("love this", 60_000)], place: baseTextPlace))
        XCTAssertEqual(base, try copyKey(packet("U", from: "Ada", [("love this", 60_000)], place: baseTextPlace)))
        XCTAssertNotEqual(base, try copyKey(packet("U", from: "Ada", [("love this", 60_000)], place: textPlace(startChar: 121))))
        XCTAssertNotEqual(base, try copyKey(packet("U", from: "Ada", [("love this", 60_000)], place: textPlace(exactText: "the harbour lights"))))
    }

    // MARK: Helpers

    private struct Packet {
        let digest: String
        let label: String?
        let itemId: String?
        let margins: [ImportedCommentaryInterjection]
        let links: [MarginReplyLink]
    }

    private func id(_ digest: String, _ scoped: String) -> MarginPacketIdentity {
        MarginPacketIdentity(packageDigest: digest, packageScopedId: scoped)
    }

    private static func order(_ lhs: MarginPacketIdentity, _ rhs: MarginPacketIdentity) -> Bool {
        (lhs.packageDigest, lhs.packageScopedId) < (rhs.packageDigest, rhs.packageScopedId)
    }

    /// A packet's Margins as the importer builds them: new local ids, the packet's own scoped ids.
    private func packet(
        _ digest: String, from label: String?, _ margins: [(String, Int)],
        voiceMs: Int? = nil, evidence: [String] = [], itemId: String? = "item-1", links: [MarginReplyLink] = [], provenance: Bool = true, person: String? = nil, readAloud: Bool? = nil, recording: Bool = false,
        leadInMs: Int? = nil, place: PortableAnchorEvidence? = nil
    ) -> Packet {
        var occurrences: [Int: Int] = [:]
        return Packet(
            digest: digest, label: label, itemId: itemId,
            margins: margins.enumerated().map { index, margin in
                let occurrence = occurrences[margin.1, default: 0]
                occurrences[margin.1] = occurrence + 1
                let capture = "\(person ?? label ?? "")|\(margin.1)|\(occurrence)"
                if captureOrigins[capture] == nil {
                    captureOrigins[capture] = MarginShareProvenance.token(sessionId: UUID().uuidString, interjectionId: capture)
                }
                return ImportedCommentaryInterjection(
                    id: "local-\(digest)-\(index + 1)", layerId: "layer-\(digest)", packageScopedId: "\(digest)-\(index + 1)",
                    // The time the packet was made, as the app stamps it: never the same twice.
                    createdAt: clock.addingTimeInterval(Double(digest.unicodeScalars.first!.value)),
                    anchorEvidence: place ?? PortableAnchorEvidence(anchorType: .media, mediaTimeMs: margin.1, machineEvidenceAssetIds: evidence),
                    approvedTranscript: margin.0,
                    audioPath: recording ? "/tmp/\(digest)-\(index + 1).m4a" : nil,
                    audioDurationMs: voiceMs,
                    replyLinks: links.isEmpty ? nil : links,
                    shareProvenance: provenance ? captureOrigins[capture] : nil,
                    senderReadAloud: readAloud,
                    senderLeadInMs: leadInMs
                )
            },
            links: links
        )
    }

    private func reply(_ digest: String, parent: MarginPacketIdentity, from label: String = "Ben") -> Packet {
        let link = MarginReplyLink.replying(to: parent, parentConversationId: nil)
        return packet(digest, from: label, [("reply to \(parent.packageScopedId)", 60_000)], links: [link])
    }

    @discardableResult
    private func send(
        _ packet: Packet, linkId: String? = nil, senderId: String? = nil, scope: ImportedMarginResends.MergeScope = .anyDirect
    ) throws -> ImportedCommentaryImportDisposition {
        let layer = ImportedCommentaryLayer(
            id: "layer-\(packet.digest)", itemId: packet.itemId, packageDigest: packet.digest, packageId: "package-\(packet.digest)",
            itemIdentity: item, displayLabel: packet.label, importedAt: clock, isEnabled: true,
            shareLinkId: linkId, senderId: senderId
        )
        clock = clock.addingTimeInterval(1)
        // The app asks the store first; a packet with a layer is a duplicate there.
        return try ImportedMarginResends.importLayer(layer, interjections: packet.margins, repository: store, scope: scope)
    }

    private func layers() throws -> [ImportedCommentaryLayer] {
        try ["item-1", "item-2"].flatMap { try store.loadImportedCommentaryLayers(itemId: $0) }
    }

    private func margins() throws -> [ImportedCommentaryInterjection] {
        try layers().flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
    }

    /// What the listener has, by sender, place and words. Layers don't count: which packet holds a Margin
    /// depends on the order they arrived in.
    private func visible() throws -> [String] {
        let labels = Dictionary(uniqueKeysWithValues: try layers().map { ($0.id, $0.displayLabel ?? "?") })
        return try margins().map {
            "\(labels[$0.layerId] ?? "?")|\($0.anchorEvidence.mediaTimeMs ?? -1)|\($0.approvedTranscript)"
        }.sorted()
    }

    private func identities(of words: String) throws -> [MarginPacketIdentity] {
        let layers = try layers()
        let margin = try XCTUnwrap(margins().first { $0.approvedTranscript == words })
        let digest = try XCTUnwrap(layers.first { $0.id == margin.layerId }).packageDigest
        return ([id(digest, margin.packageScopedId)] + (margin.alsoSharedAs ?? [])).sorted(by: Self.order)
    }

    private func graph() throws -> MarginReplyGraph {
        MarginReplyGraph.build(localMargins: [], layers: try layers(), importedMargins: try margins())
    }
}

private extension ImportedCommentaryImportDisposition {
    var isImported: Bool {
        if case .imported = self { return true }
        return false
    }
}
