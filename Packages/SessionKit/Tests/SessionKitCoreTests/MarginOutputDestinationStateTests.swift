import XCTest
import SessionKit

/// #5553: Notes & Files' folder row and the folder's page read one state, and the row's line names the Obsidian state
/// so an Obsidian user finds the way to the switches. Before, the row read "Inbox · All Margins · Delivering", a status
/// line with nothing about Obsidian on it.
final class MarginOutputDestinationStateTests: XCTestCase {
    func testStatePrecedenceTable() {
        // (needsAccess, isFailure, isEnabled) → state. Access wins, then a failure, then a pause.
        let rows: [(Bool, Bool, Bool, MarginOutputDestinationState)] = [
            (false, false, true, .delivering),
            (false, false, false, .paused),
            (false, true, true, .needsAttention),
            (false, true, false, .needsAttention),
            (true, false, true, .needsAccess),
            (true, false, false, .needsAccess),
            (true, true, true, .needsAccess),
            (true, true, false, .needsAccess),
        ]
        for (access, failure, enabled, expected) in rows {
            XCTAssertEqual(
                MarginOutputDestinationState(needsAccess: access, isFailure: failure, isEnabled: enabled), expected,
                "access \(access), failure \(failure), enabled \(enabled)")
        }
    }

    func testTitles() {
        XCTAssertEqual(MarginOutputDestinationState.allCases.map(\.title), ["Delivering", "Paused", "Needs attention", "Needs folder access"])
        XCTAssertEqual(MarginOutputDestinationState.allCases.filter(\.isProblem), [.paused, .needsAttention, .needsAccess])
    }

    func testStatusButtonsTable() {
        let rows: [(MarginOutputDestinationState, Bool, [MarginOutputDestinationAction])] = [
            (.delivering, true, [.sendTestNote, .pause]),
            (.paused, false, [.startDelivery, .sendTestNote]),
            (.needsAttention, true, [.tryAgain, .pause]),
            // A failed test note on a paused folder: it can still be started (review of the first push).
            (.needsAttention, false, [.tryAgain, .startDelivery]),
            (.needsAccess, true, [.reselectFolder, .pause]),
            (.needsAccess, false, [.reselectFolder]),
        ]
        for (state, enabled, expected) in rows {
            XCTAssertEqual(state.actions(isEnabled: enabled), expected, "\(state) enabled \(enabled)")
            XCTAssertEqual(state.actions(isEnabled: enabled).first?.isFilled, state != .delivering, "\(state)")
        }
        XCTAssertEqual(
            [MarginOutputDestinationAction.sendTestNote, .pause, .startDelivery, .tryAgain, .reselectFolder].map(\.title),
            ["Send Test Note", "Pause", "Start Delivery", "Try Again", "Reselect Folder"])
    }

    func testRowWordsTable() {
        // (state, scope, links) → line, VoiceOver value.
        let rows: [(MarginOutputDestinationState, MarginOutputDestination.Scope, Bool, String, String)] = [
            (.delivering, .all, false, "Obsidian links off", "Obsidian links off"),
            (.delivering, .all, true, "Obsidian links on", "Obsidian links on"),
            (.delivering, .starred, false, "Starred only · Obsidian links off", "Starred only, Obsidian links off"),
            (.delivering, .starred, true, "Starred only · Obsidian links on", "Starred only, Obsidian links on"),
            (.paused, .all, false, "Paused · Obsidian links off", "Paused, Obsidian links off"),
            (.paused, .all, true, "Paused · Obsidian links on", "Paused, Obsidian links on"),
            (.paused, .starred, false, "Paused · Starred only · Obsidian links off", "Paused, Starred only, Obsidian links off"),
            (.paused, .starred, true, "Paused · Starred only · Obsidian links on", "Paused, Starred only, Obsidian links on"),
            (.needsAccess, .all, true, "Needs folder access", "Needs folder access"),
            (.needsAccess, .starred, false, "Needs folder access", "Needs folder access"),
        ]
        for (state, scope, links, line, value) in rows {
            let words = MarginOutputDestinationRowWords(name: "Reading Vault", state: state, scope: scope, linksNotes: links)
            XCTAssertEqual(words.line, line, "\(state) \(scope) \(links)")
            XCTAssertEqual(words.value, value, "\(state) \(scope) \(links)")
            XCTAssertEqual(words.label, "Reading Vault")
            XCTAssertEqual(words.stateWord == nil, state == .delivering, "only a delivering row has no state word")
            XCTAssertFalse(words.line.contains("Reading Vault"), "the row doesn't repeat the folder's name")
            XCTAssertFalse(words.line.contains("All Margins"), "the normal case isn't said")
            XCTAssertFalse(words.line.contains("Delivering"), "the normal case isn't said")
        }
        XCTAssertEqual(MarginOutputDestinationRowWords.hint, "Opens delivery, Obsidian links and what each note holds.")
    }

    func testAFailingRowShowsItsReasonInsteadOfTheParts() {
        let reason = "Couldn't write notes: there isn't enough space on this iPhone."
        for scope in MarginOutputDestination.Scope.allCases {
            for links in [false, true] {
                let words = MarginOutputDestinationRowWords(
                    name: "Inbox", state: .needsAttention, failureMessage: reason, scope: scope, linksNotes: links)
                XCTAssertEqual(words.line, reason)
                XCTAssertEqual(words.value, reason)
                XCTAssertEqual(words.stateWord, reason)
                XCTAssertEqual(words.rest, [])
            }
        }
        // No reason to show: the state's own title.
        for message in [nil, "", "  \n"] as [String?] {
            let words = MarginOutputDestinationRowWords(name: "Inbox", state: .needsAttention, failureMessage: message, scope: .all, linksNotes: true)
            XCTAssertEqual(words.line, "Needs attention", String(describing: message))
        }
    }

    /// #6356: a grown folder's row in the same words, leading with its notes folder and shape.
    func testGrownRowWordsTable() {
        // (needsAccess, failure, missing, enabled, shape, links) → line.
        let reason = "Couldn't write notes: the disk is full."
        let rows: [(Bool, String?, Bool, Bool, String?, Bool, MarginOutputDestinationState, String)] = [
            (false, nil, false, true, "A note per source", true, .delivering, "Spoken Margins · A note per source · Obsidian links on"),
            (false, nil, false, true, "A note per Margin", false, .delivering, "Spoken Margins · A note per Margin · Obsidian links off"),
            (false, nil, false, true, nil, true, .delivering, "Spoken Margins · Obsidian links on"),
            (false, nil, false, true, nil, false, .delivering, "Spoken Margins · Obsidian links off"),
            (false, nil, false, false, "A note per source", true, .paused, "Paused · Spoken Margins · A note per source · Obsidian links on"),
            (false, nil, false, false, nil, false, .paused, "Paused · Spoken Margins · Obsidian links off"),
            (true, nil, false, true, "A note per source", true, .needsAccess, "Needs folder access"),
            (true, nil, true, false, nil, false, .needsAccess, "Needs folder access"),
            (false, nil, true, true, "A note per source", true, .needsAttention, "Can't find Spoken Margins"),
            (false, reason, true, false, nil, false, .needsAttention, "Can't find Spoken Margins"),
            (false, reason, false, true, "A note per source", true, .needsAttention, reason),
        ]
        for (access, failure, missing, enabled, shape, links, expectedState, line) in rows {
            let state = MarginOutputDestinationState(needsAccess: access, isFailure: failure != nil, folderMissing: missing, isEnabled: enabled)
            XCTAssertEqual(state, expectedState, line)
            let words = MarginOutputDestinationRowWords(
                grownName: "Harbor Vault", state: state, failureMessage: failure ?? "Folder set to Harbor Vault.",
                notesFolder: "Spoken Margins", shape: shape, linksNotes: links, folderMissing: missing)
            XCTAssertEqual(words.line, line)
            XCTAssertEqual(words.value, line.replacingOccurrences(of: " · ", with: ", "))
            XCTAssertEqual(words.label, "Harbor Vault")
            XCTAssertFalse(words.line.contains("Delivering"), "the normal case isn't said")
        }
    }

    /// Older rows read exactly as before the grown parts were added.
    func testOlderRowsIgnoreTheGrownParts() {
        for state in MarginOutputDestinationState.allCases {
            for scope in MarginOutputDestination.Scope.allCases {
                for links in [false, true] {
                    let plain = MarginOutputDestinationRowWords(name: "Inbox", state: state, scope: scope, linksNotes: links)
                    let empty = MarginOutputDestinationRowWords(name: "Inbox", state: state, scope: scope, linksNotes: links, notesFolder: " ", shape: "")
                    XCTAssertEqual(plain, empty)
                    XCTAssertFalse(plain.line.contains("note per"))
                }
            }
        }
    }
}
