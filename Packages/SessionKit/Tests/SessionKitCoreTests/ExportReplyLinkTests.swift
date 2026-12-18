import Foundation
import XCTest
@testable import SessionKit

/// #6346: a Margin that answers another Margin stored the link, but the export dropped it, so a note or an assistant
/// could not tie an answer to its question. The link goes out as ids only; a Margin that answers nothing exports as before.
final class ExportReplyLinkTests: XCTestCase {
    private let item = Item(
        id: "item-reply", title: "Reply Item", mediaType: TargetType.itemTextTTS.rawValue, text: "One two three four five.",
        externalReference: nil, status: "ready"
    )
    private let link = MarginReplyLink(
        conversationId: "conv-1", parentPackageDigest: "digest-parent", parentPackageScopedId: "parent-margin-7"
    )

    func testAReplyExportsItsParentAsIdsInJSONAndInBothMarkdownForms() throws {
        let export = try makeExport()
        let reply = try XCTUnwrap(export.interjections.first { $0.id == "ij-reply" })
        XCTAssertEqual(reply.replyTo, ExportReplyLink(link))

        let json = String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
        XCTAssertTrue(json.contains("\"replyTo\""))
        XCTAssertTrue(json.contains("parent-margin-7") && json.contains("digest-parent") && json.contains("conv-1"))

        let note = SessionExportMarkdownRenderer.renderMargin(single(export, "ij-reply"), createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(note.contains("\nMargin: ij-reply\nIn reply to: parent-margin-7\n"), note)

        let handoff = SessionExportMarkdownRenderer.render(export)
        XCTAssertTrue(handoff.contains("Listener interjection\n\nIn reply to: parent-margin-7\n\nWritten Margin:\nMy answer"), handoff)
        XCTAssertEqual(handoff.components(separatedBy: "In reply to:").count, 2, "only the reply says it")
    }

    /// A linked (vault) note writes its own body, so it needs the line too.
    func testALinkedNoteSaysWhatAReplyAnswers() throws {
        let export = try makeExport()
        func linked(_ id: String) throws -> String {
            try XCTUnwrap(LinkedMarginNote.margin(
                export: single(export, id), createdAt: Date(timeIntervalSince1970: 0), noteID: "s:" + id, sourceStem: "Reply Item",
                person: nil
            )).markdown
        }
        XCTAssertTrue(try linked("ij-reply").contains("\nIn reply to: parent-margin-7\n"))
        XCTAssertFalse(try linked("ij-plain").contains("In reply to"))
    }

    func testAMarginThatAnswersNothingExportsExactlyAsBefore() throws {
        let export = try makeExport()
        let plain = try XCTUnwrap(export.interjections.first { $0.id == "ij-plain" })
        XCTAssertNil(plain.replyTo)
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(json.contains("replyTo"), "the key is left out, not written as null")

        let note = SessionExportMarkdownRenderer.renderMargin(single(export, "ij-plain"), createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(note.contains("In reply to"))
        XCTAssertTrue(note.contains("\nMargin: ij-plain\nPosition: "), note)

        var reply = try XCTUnwrap(export.interjections.first { $0.id == "ij-reply" })
        reply.replyTo = nil
        var stripped = export
        stripped.interjections = [plain, reply]
        let handoff = SessionExportMarkdownRenderer.render(export)
        XCTAssertFalse(SessionExportMarkdownRenderer.render(stripped).contains("In reply to"))
        XCTAssertEqual(
            handoff.replacingOccurrences(of: "In reply to: parent-margin-7\n\n", with: ""),
            SessionExportMarkdownRenderer.render(stripped)
        )
    }

    private func single(_ export: SessionExport, _ id: String) -> SessionExport {
        var one = export
        one.interjections = export.interjections.filter { $0.id == id }
        return one
    }

    private func makeExport() throws -> SessionExport {
        let session = Session(
            id: "session-reply", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item.id,
            position: Position(mediaTimeMs: nil), completionPercent: 50, playbackRate: 1
        )
        func margin(_ id: String, _ text: String, replyTo: MarginReplyLink?) -> Interjection {
            var m = Interjection(
                id: id, itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: 1), roughPercent: 40,
                anchor: Anchor(anchorType: .text, startChar: 4, endChar: 7, anchorBefore: "One", anchorAfter: "three", mediaTimeMs: nil),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: text, cleanedTranscript: nil, displayText: nil, status: "active"
            )
            m.captureKind = .written
            m.replyTo = replyTo
            return m
        }
        let margins = [margin("ij-plain", "My thought", replyTo: nil), margin("ij-reply", "My answer", replyTo: link)]
        let repository = InMemorySessionRepository(
            items: [item.id: item], sessions: [session.id: session],
            interjections: Dictionary(uniqueKeysWithValues: margins.map { ($0.id, $0) })
        )
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone-tablet-online", displayName: "Phone/Tablet Online", capabilities: ["sync": ["canonical_persistence"]]
            ),
            repository: repository
        )
        return try engine.buildExport(options: ExportOptions(
            sessionId: session.id, includeFullText: false, includeReference: true,
            includeListeningMap: false, includeInterjections: true
        ))
    }
}
