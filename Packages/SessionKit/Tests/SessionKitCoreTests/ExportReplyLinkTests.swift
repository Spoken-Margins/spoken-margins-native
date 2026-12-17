import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// A Margin that answers another Margin says which one in every export (#6346): the JSON gives the reply link by id, and
/// the Markdown note and the AI Handoff timeline each say it in one line. Nothing of the answered Margin's words goes
/// with it, and a Margin that answers nothing exports as before.
final class ExportReplyLinkTests: XCTestCase {
    private let item = Item(
        id: "item-reply", title: "Reply source", mediaType: "text",
        text: "One two three four five six seven eight nine ten.", externalReference: nil, status: "ready"
    )
    private let session = Session(
        id: "session-reply", itemId: "item-reply", status: "in_progress", phase: .itemPlayback,
        currentTargetType: .itemTextTTS, currentTargetId: "item-reply",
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

    /// The listener's own shared Margin, their answer to it, their answer to a friend's Margin, and a plain Margin.
    private func engine() -> SessionEngine {
        let margins = [
            margin("parent", percent: 10, text: "Parent words stay out of replies.", sharedAs: [shared]),
            margin("answer-mine", percent: 40, text: "Answering myself.", replyTo: .replying(to: shared, parentConversationId: nil)),
            margin("answer-friend", percent: 60, text: "Answering a friend.", replyTo: .replying(to: friends, parentConversationId: "conv-f")),
            margin("plain", percent: 80, text: "Just a thought."),
        ]
        let repository = InMemorySessionRepository(
            items: [item.id: item],
            sessions: [session.id: session],
            interjections: Dictionary(uniqueKeysWithValues: margins.map { ($0.id, $0) })
        )
        return SessionEngine(
            profile: RuntimeCapabilityProfile(id: "reply-export", displayName: "Reply export", capabilities: ["sync": ["canonical_persistence"]]),
            repository: repository
        )
    }

    private func export(_ ids: [String]? = nil) throws -> SessionExport {
        try engine().buildExport(options: ExportOptions(
            sessionId: session.id, includeFullText: false, includeReference: false,
            includeListeningMap: false, includeInterjections: true,
            scope: ids == nil ? "full_session" : "selected_interjections", interjectionIds: ids
        ))
    }

    func testJSONGivesEachReplyItsParentByIdAndLeavesOtherMarginsAlone() throws {
        let export = try export()
        let byId = Dictionary(uniqueKeysWithValues: export.interjections.map { ($0.id, $0) })
        XCTAssertEqual(byId["answer-mine"]?.replyTo, ExportMarginReply(
            conversationId: MarginReplyLink.replying(to: shared, parentConversationId: nil).conversationId,
            parentPackageDigest: "digest-mine", parentPackageScopedId: "m-1", parentInterjectionId: "parent"
        ))
        XCTAssertEqual(byId["answer-friend"]?.replyTo, ExportMarginReply(
            conversationId: "conv-f", parentPackageDigest: "digest-friend", parentPackageScopedId: "f-7", parentInterjectionId: nil
        ))
        XCTAssertNil(byId["parent"]?.replyTo)
        XCTAssertNil(byId["plain"]?.replyTo)

        // A Margin that answers nothing writes no new key; the reply's record holds ids, never the parent's words.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for id in ["parent", "plain"] {
            let json = try XCTUnwrap(String(data: encoder.encode(byId[id]), encoding: .utf8))
            XCTAssertFalse(json.contains("replyTo"), id)
        }
        let reply = try XCTUnwrap(String(data: encoder.encode(byId["answer-mine"]?.replyTo), encoding: .utf8))
        XCTAssertFalse(reply.contains("Parent words"))
        let decoded = try JSONDecoder().decode(SessionExport.self, from: encoder.encode(export))
        XCTAssertEqual(decoded.interjections, export.interjections)
    }

    func testAReplyExportedWithoutItsParentStillNamesIt() throws {
        let export = try export(["answer-mine"])
        XCTAssertEqual(export.interjections.map(\.id), ["answer-mine"])
        XCTAssertEqual(export.interjections.first?.replyTo?.parentInterjectionId, "parent")
    }

    func testHandoffTimelineSaysWhichMarginEachReplyAnswersInOneLine() throws {
        let markdown = SessionExportMarkdownRenderer.render(try export())
        XCTAssertTrue(markdown.contains("Answering myself."))
        XCTAssertTrue(markdown.contains("#### 40% — Listener interjection\n\nAnswers: your Margin at 10%\n\nWritten Margin:\nAnswering myself."), markdown)
        XCTAssertTrue(markdown.contains("#### 60% — Listener interjection\n\nAnswers: a shared Margin, f-7 in packet digest-friend\n\n"), markdown)
        XCTAssertEqual(markdown.components(separatedBy: "Answers: ").count - 1, 2)
    }

    func testHandoffNamesAParentThatIsNotInTheExportByItsLink() throws {
        let markdown = SessionExportMarkdownRenderer.render(try export(["answer-mine"]))
        let link = MarginDeepLink(sessionId: session.id, marginId: "parent").url.absoluteString
        XCTAssertTrue(markdown.contains("Answers: [your Margin](\(link))"), markdown)
        XCTAssertFalse(markdown.contains("Parent words"))
    }

    func testMarginNoteSaysWhichMarginItAnswersAndPlainNotesAreUnchanged() throws {
        let created = Date(timeIntervalSince1970: 0)
        let note = SessionExportMarkdownRenderer.renderMargin(try export(["answer-mine"]), createdAt: created)
        let link = MarginDeepLink(sessionId: session.id, marginId: "parent").url.absoluteString
        XCTAssertTrue(note.contains("Margin: answer-mine\nAnswers: [your Margin](\(link))\n"), note)
        XCTAssertFalse(note.contains("Parent words"))

        let friendNote = SessionExportMarkdownRenderer.renderMargin(try export(["answer-friend"]), createdAt: created)
        XCTAssertTrue(friendNote.contains("Margin: answer-friend\nAnswers: a shared Margin, f-7 in packet digest-friend\n"), friendNote)

        var plainExport = try export(["plain"])
        let plain = SessionExportMarkdownRenderer.renderMargin(plainExport, createdAt: created)
        XCTAssertFalse(plain.contains("Answers"))
        // The same Margin with the field cleared renders the same note: the line is the only change.
        plainExport.interjections[0].replyTo = nil
        XCTAssertEqual(SessionExportMarkdownRenderer.renderMargin(plainExport, createdAt: created), plain)
    }

    func testLinkedNotesSayWhichMarginAReplyAnswers() throws {
        let rendered = try XCTUnwrap(LinkedMarginNote.margin(
            export: try export(["answer-friend"]), createdAt: Date(timeIntervalSince1970: 0),
            noteID: "note-1", sourceStem: "Reply source", person: nil
        ))
        XCTAssertTrue(rendered.markdown.contains("\nAnswers: a shared Margin, f-7 in packet digest-friend\n"), rendered.markdown)

        let all = try export()
        let source = LinkedMarginNote.source(
            itemID: item.id, title: item.title, externalReference: nil, author: nil, noteID: "src", stem: "Reply source",
            publisherStem: nil, margins: all.interjections.map { ($0, nil) }, completedAt: Date(timeIntervalSince1970: 0)
        )
        XCTAssertTrue(source.contains("\nAnswers: your Margin at 10%\n"), source)
        XCTAssertFalse(source.contains("Answers: [your Margin]"))
    }

    func testALinkToAStopIsNotExported() {
        let stop = MarginPacketIdentity(packageDigest: ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + "x", packageScopedId: "s-1")
        let answer = margin("answer-stop", percent: 50, text: "On a stop.", replyTo: .replying(to: stop, parentConversationId: nil))
        XCTAssertNil(ExportMarginReply.of(answer, among: [answer]))
    }

    func testFixtureWithAReplyDecodesAndRenders() throws {
        let fixture = try TestInputs.url(.contracts, "fixtures/exports/reply-session-export.json")
        let export = try JSONDecoder().decode(SessionExport.self, from: Data(contentsOf: fixture))
        let reply = try XCTUnwrap(export.interjections.first { $0.replyTo != nil })
        XCTAssertEqual(reply.replyTo?.parentInterjectionId, "margin-question")
        XCTAssertNil(export.interjections.first { $0.id == "margin-question" }?.replyTo)
        XCTAssertTrue(SessionExportMarkdownRenderer.render(export).contains("Answers: your Margin at 0:12"))
    }
}
