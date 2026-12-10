import Foundation
import XCTest
@testable import SessionKit

/// #5605: the Export screen's Margins and Summaries and AI Replies switches stand for the old Contents picker. This pins
/// that what the switches write is what the engine exports, and that what they show for any stored scope (older builds
/// stored three) is what the engine exports from it, so the screen can't say one thing and export another.
final class ExportInclusionMatchesEngineTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online",
        displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts", "native_media"]
        ]
    )

    func testTheSwitchesExportWhatTheyShow() throws {
        let item = Item(
            id: "item-4956", title: "Article", mediaType: "text",
            text: String(repeating: "Source text. ", count: 40), externalReference: nil, status: "ready"
        )
        let session = Session(
            id: "session-4956", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item.id,
            position: Position(charOffset: 30), completionPercent: 6, playbackRate: 1
        )
        let turnText = String(repeating: "A long answer sentence. ", count: 10).trimmingCharacters(in: .whitespaces)
        let turn = ConversationTurn(
            id: "turn-4956", sessionId: session.id, role: "assistant", turnType: "assistant_response",
            status: "complete", summary: nil, text: turnText, rawText: nil, chapters: nil, sourceInterjectionIds: []
        )
        let itemMargin = Interjection(
            id: "ij-item-4956", itemId: item.id, sessionId: session.id, targetType: .item, targetId: item.id,
            createdAt: Date(), roughPercent: 5,
            anchor: Anchor(anchorType: .text, startChar: 20, endChar: 40, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "saved", transcriptionStatus: "transcribed", transcript: "On the item",
            cleanedTranscript: nil, displayText: "On the item", status: "active"
        )
        let turnMargin = Interjection(
            id: "ij-turn-4956", itemId: item.id, sessionId: session.id, targetType: .assistantTurn, targetId: turn.id,
            createdAt: Date(), roughPercent: 50,
            anchor: Anchor(anchorType: .turn, startChar: 0, endChar: 10, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "saved", transcriptionStatus: "transcribed", transcript: "On the turn",
            cleanedTranscript: nil, displayText: "On the turn", status: "active"
        )
        let repository = InMemorySessionRepository(
            items: [item.id: item], sessions: [session.id: session],
            interjections: [itemMargin.id: itemMargin, turnMargin.id: turnMargin], turns: [turn.id: turn]
        )
        let engine = SessionEngine(profile: profile, repository: repository)

        func export(scope: String, margins: Bool, reflections: Bool) throws -> (Set<String>, Bool) {
            let export = try engine.buildExport(options: ExportOptions(
                sessionId: session.id, includeFullText: false, includeReference: false, includeListeningMap: false,
                includeInterjections: margins, includeTurns: reflections, scope: scope
            ))
            return (Set(export.interjections.map(\.id)), export.turns.contains { $0.id == turn.id })
        }

        // What a flip writes exports what the switches say.
        for margins in [false, true] {
            for reflections in [false, true] {
                let stored = ExportInclusion.write(margins: margins, reflections: reflections)
                let (marginIds, hasTurn) = try export(scope: stored.scope, margins: stored.margins, reflections: stored.reflections)
                let label = "write(margins: \(margins), reflections: \(reflections))"
                XCTAssertEqual(marginIds.contains(itemMargin.id), margins, "\(label): a Margin on the item")
                XCTAssertEqual(marginIds.contains(turnMargin.id), margins, "\(label): a Margin on an AI reply")
                XCTAssertEqual(hasTurn, reflections, "\(label): an AI reply from Reflect")
            }
        }

        // What the switches show for every stored scope is what the engine exports from it.
        let scopes = ["original", "source_only", "source_interjections", "original_with_interjections", "full_session", ""]
        for scope in scopes {
            for storedMargins in [false, true] {
                for storedReflections in [false, true] {
                    let shown = ExportInclusion.shown(
                        storedScope: scope, storedMargins: storedMargins, storedReflections: storedReflections
                    )
                    let (marginIds, hasTurn) = try export(scope: scope, margins: storedMargins, reflections: storedReflections)
                    let label = "\(scope.isEmpty ? "(none)" : scope), margins \(storedMargins), AI \(storedReflections)"
                    XCTAssertEqual(marginIds.contains(itemMargin.id), shown.margins, "\(label): a Margin on the item")
                    XCTAssertEqual(hasTurn, shown.reflections, "\(label): an AI reply from Reflect")
                    // Old My Margins leaves out Margins on AI replies even with Margins shown on: the one file the
                    // switches can no longer make (Defaults taken 2 on #5605). It stays until either switch is touched.
                    let myMargins = ExportContents(storedScope: scope) == .myMargins
                    XCTAssertEqual(marginIds.contains(turnMargin.id), myMargins ? false : shown.margins,
                                   "\(label): a Margin on an AI reply")
                }
            }
        }
    }
}
