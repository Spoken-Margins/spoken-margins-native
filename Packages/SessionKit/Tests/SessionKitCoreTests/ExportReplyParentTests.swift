import Foundation
import XCTest
@testable import SessionKit

/// #6346, the part #6354 left: a Margin's export carries no packet ids, so "In reply to: m-1" could not be matched to a
/// parent in the same export. When the parent is the listener's own Margin, the export names it by its own id, and the
/// notes name it by its place or its link. A reply to someone else's Margin, and a link to a stop, are handled too.
final class ExportReplyParentTests: XCTestCase {
    private let item = Item(
        id: "item-parent", title: "Parent source", mediaType: "text",
        text: "One two three four five six seven eight nine ten.", externalReference: nil, status: "ready"
    )
    private let session = Session(
        id: "session-parent", itemId: "item-parent", status: "in_progress", phase: .itemPlayback,
        currentTargetType: .itemTextTTS, currentTargetId: "item-parent",
        position: Position(), completionPercent: 0, playbackRate: 1
    )
    private let shared = MarginPacketIdentity(packageDigest: "digest-mine", packageScopedId: "m-1")
    private let friends = MarginPacketIdentity(packageDigest: "digest-friend", packageScopedId: "f-7")

    private func margin(
        _ id: String, percent: Int, text: String, replyTo: MarginReplyLink? = nil, sharedAs: [MarginPacketIdentity]? = nil
    ) -> Interjection {
        Interjection(
            id: id, itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
            createdAt: Date(timeIntervalSince1970: TimeInterval(percent)), roughPercent: percent,
            anchor: Anchor(anchorType: .text, startChar: percent / 2, endChar: percent / 2 + 3, anchorBefore: "Before.", anchorAfter: "After."),
            audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: text,
            cleanedTranscript: nil, displayText: text, status: "active", captureKind: .written,
            replyTo: replyTo, sharedAs: sharedAs
        )
    }

    private func export(_ ids: [String]? = nil) throws -> SessionExport {
        let margins = [
            margin("parent", percent: 10, text: "Parent words stay out of replies.", sharedAs: [shared]),
            margin("answer-mine", percent: 40, text: "Answering myself.", replyTo: .replying(to: shared, parentConversationId: nil)),
            margin("answer-friend", percent: 60, text: "Answering a friend.", replyTo: .replying(to: friends, parentConversationId: "conv-f")),
        ]
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "reply-parent", displayName: "Reply parent", capabilities: ["sync": ["canonical_persistence"]]),
            repository: InMemorySessionRepository(
                items: [item.id: item], sessions: [session.id: session],
                interjections: Dictionary(uniqueKeysWithValues: margins.map { ($0.id, $0) })
            )
        )
        return try engine.buildExport(options: ExportOptions(
            sessionId: session.id, includeFullText: false, includeReference: false, includeListeningMap: false,
            includeInterjections: true, scope: ids == nil ? "full_session" : "selected_interjections", interjectionIds: ids
        ))
    }

    func testJSONNamesTheListenersOwnParentByItsIdEvenWhenOnlyTheReplyIsExported() throws {
        let all = Dictionary(uniqueKeysWithValues: try export().interjections.map { ($0.id, $0) })
        XCTAssertEqual(all["answer-mine"]?.replyTo?.parentInterjectionId, "parent")
        XCTAssertEqual(all["answer-mine"]?.replyTo?.parentPackageScopedId, "m-1")
        XCTAssertNil(all["answer-friend"]?.replyTo?.parentInterjectionId)
        XCTAssertEqual(all["answer-friend"]?.replyTo?.parentPackageScopedId, "f-7")

        let alone = try export(["answer-mine"])
        XCTAssertEqual(alone.interjections.map(\.id), ["answer-mine"])
        XCTAssertEqual(alone.interjections.first?.replyTo?.parentInterjectionId, "parent")
        let json = String(decoding: try JSONEncoder().encode(alone), as: UTF8.self)
        XCTAssertFalse(json.contains("Parent words"))
    }

    func testHandoffNamesAShownParentByItsPlaceAndKeepsAFriendsById() throws {
        let markdown = SessionExportMarkdownRenderer.render(try export())
        XCTAssertTrue(markdown.contains("#### 40% — Listener interjection\n\nIn reply to: your Margin at 10%\n\n"), markdown)
        XCTAssertTrue(markdown.contains("#### 60% — Listener interjection\n\nIn reply to: f-7\n\n"), markdown)
    }

    func testANoteNamesTheListenersOwnParentByItsLinkAndNeverItsWords() throws {
        let link = MarginDeepLink(sessionId: session.id, marginId: "parent").url.absoluteString
        let note = SessionExportMarkdownRenderer.renderMargin(try export(["answer-mine"]), createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(note.contains("\nMargin: answer-mine\nIn reply to: [your Margin](\(link))\n"), note)
        XCTAssertFalse(note.contains("Parent words"))
        let linked = try XCTUnwrap(LinkedMarginNote.margin(
            export: try export(["answer-mine"]), createdAt: Date(timeIntervalSince1970: 0), noteID: "n", sourceStem: "Parent source", person: nil
        )).markdown
        XCTAssertTrue(linked.contains("\nIn reply to: [your Margin](\(link))\n"), linked)
    }

    func testALinkToAStopIsNotExported() {
        let stop = MarginPacketIdentity(packageDigest: ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + "x", packageScopedId: "s-1")
        let answer = margin("answer-stop", percent: 50, text: "On a stop.", replyTo: .replying(to: stop, parentConversationId: nil))
        XCTAssertNil(ExportReplyLink.of(answer, among: [answer]))
    }
}
