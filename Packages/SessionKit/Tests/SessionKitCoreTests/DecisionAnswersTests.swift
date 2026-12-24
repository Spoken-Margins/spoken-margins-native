import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

// #6345: an assistant's decisions on its stops, the listener's answers tied to them, and the text that takes the answers
// back. Design: https://github.com/Spoken-Margins/spoken-margins-native/issues/6345#issuecomment-7854190328

private func list(_ stops: String, madeBy: String? = nil, by: String? = "Claude") throws -> StopLayerReply {
    let maker = madeBy.map { ", \"madeBy\": \"\($0)\"" } ?? ""
    let byField = by.map { ", \"by\": \"\($0)\"" } ?? ""
    let json = """
        { "schemaVersion": "spoken-margins.link-list.v1"\(byField)\(maker),
          "entries": [ { "url": "https://example.org/plan", "title": "Launch plan", "stops": [\(stops)] } ] }
        """
    guard case .linkList(let file) = LinkListFile.recognize(Data(json.utf8)), let reply = file.stopReply else {
        throw XCTSkip("not read")
    }
    return reply
}

private let quote1 = "We can ship Friday with the old screenshots, or hold a week"
private let quote2 = "The invite list has grown to sixty people since the last review"
private let quote3 = "Rollout order is still open between the two regions we serve"

private func stop(_ quote: String, _ note: String, decision: String?) -> String {
    let question = decision.map { ", \"decision\": \($0)" } ?? ""
    return "{ \"quote\": \"\(quote)\", \"note\": \"\(note)\"\(question) }"
}

final class StopDecisionFormatTests: XCTestCase {
    /// An end mark (#6468) is no place to go to, so it asks nothing: `end` wins over `decision`, as it does over `heard`.
    /// Its number is not taken as a question's id, and a later question keeps its own. Found merging main into #6500.
    func testAnEndMarkAsksNothing() throws {
        let endStop = "{ \"quote\": \"\(quote1)\", \"note\": \"The rest repeats\", \"end\": true, \"decision\": { \"id\": \"q\", \"options\": [\"A\", \"B\"] } }"
        let reply = try list([endStop, stop(quote2, "Which one?", decision: #"{ "options": ["A", "B"] }"#)].joined(separator: ","))
        let stops = try XCTUnwrap(reply.entries.first?.stops)
        XCTAssertEqual(stops.count, 2)
        XCTAssertTrue(stops[0].end)
        XCTAssertNil(stops[0].decision, "an end mark asks nothing")
        XCTAssertEqual(stops[1].decision?.id, "2", "the question's fallback id is its own stop number")
        XCTAssertNil(StopLayerReply.Stop(quote: quote1, note: "x", end: true, decision: StopDecision(id: "q", options: [], defaultOption: nil)).decision)
    }

    /// The neighbouring inputs of the format: what is kept, what falls back, what is dropped.
    func testTheDecisionTable() throws {
        struct Row { let name: String; let decision: String; let id: String; let options: [String]; let fallback: String? }
        let rows: [Row] = [
            Row(name: "whole", decision: #"{ "id": "ship-date", "options": ["Ship Friday", "Wait a week"], "default": "Ship Friday" }"#,
                id: "ship-date", options: ["Ship Friday", "Wait a week"], fallback: "Ship Friday"),
            Row(name: "no id", decision: #"{ "options": ["A", "B"] }"#, id: "1", options: ["A", "B"], fallback: nil),
            Row(name: "id with a space", decision: #"{ "id": "ship date", "options": ["A", "B"] }"#, id: "1", options: ["A", "B"], fallback: nil),
            Row(name: "number id", decision: #"{ "id": 7, "options": ["A", "B"] }"#, id: "7", options: ["A", "B"], fallback: nil),
            Row(name: "41-character id", decision: "{ \"id\": \"\(String(repeating: "a", count: 41))\" }", id: "1", options: [], fallback: nil),
            Row(name: "one option is none", decision: #"{ "id": "q", "options": ["Only"] }"#, id: "q", options: [], fallback: nil),
            Row(name: "five options keep four", decision: #"{ "id": "q", "options": ["A","B","C","D","E"] }"#, id: "q", options: ["A", "B", "C", "D"], fallback: nil),
            Row(name: "repeated option", decision: #"{ "id": "q", "options": ["Yes", " yes ", "No"] }"#, id: "q", options: ["Yes", "No"], fallback: nil),
            Row(name: "default in another case", decision: #"{ "id": "q", "options": ["Ship Friday", "Wait"], "default": "ship friday." }"#,
                id: "q", options: ["Ship Friday", "Wait"], fallback: "Ship Friday"),
            Row(name: "default not a choice", decision: #"{ "id": "q", "options": ["A", "B"], "default": "C" }"#, id: "q", options: ["A", "B"], fallback: nil),
            Row(name: "default with no choices", decision: #"{ "id": "q", "default": "I'll pick the EU" }"#, id: "q", options: [], fallback: nil),
            Row(name: "default is the only choice", decision: #"{ "id": "q", "options": ["Yes"], "default": "Yes" }"#, id: "q", options: [], fallback: nil),
            Row(name: "default is a long choice left out", decision: #"{ "id": "q", "options": ["Ship Friday", "Wait a week for the new App Store screenshots"], "default": "Wait a week for the new App Store screenshots" }"#,
                id: "q", options: [], fallback: nil),
            Row(name: "empty default", decision: #"{ "id": "q", "options": ["A", "B"], "default": "" }"#, id: "q", options: ["A", "B"], fallback: nil),
            Row(name: "long option left out", decision: #"{ "id": "q", "options": ["Hold the launch until every screenshot shows the new tab bar", "Ship", "Wait"] }"#,
                id: "q", options: ["Ship", "Wait"], fallback: nil),
            Row(name: "exactly 40 characters is kept", decision: "{ \"id\": \"q\", \"options\": [\"\(String(repeating: "a", count: 40))\", \"No\"] }",
                id: "q", options: [String(repeating: "a", count: 40), "No"], fallback: nil),
            Row(name: "unknown keys", decision: #"{ "id": "q", "options": ["A", "B"], "why": "x", "weight": 3 }"#, id: "q", options: ["A", "B"], fallback: nil),
        ]
        for row in rows {
            let reply = try list(stop(quote1, "Question?", decision: row.decision))
            let decision = try XCTUnwrap(reply.entries.first?.stops.first?.decision, row.name)
            XCTAssertEqual(decision.id, row.id, row.name)
            XCTAssertEqual(decision.options, row.options, row.name)
            XCTAssertEqual(decision.defaultOption, row.fallback, row.name)
        }
    }

    func testNotAnObjectIsAPlainStopAndARepeatedIdFallsBackToTheStopNumber() throws {
        let reply = try list([
            stop(quote1, "One?", decision: "\"yes\""),
            stop(quote2, "Two?", decision: #"{ "id": "q" }"#),
            stop(quote3, "Three?", decision: #"{ "id": "q" }"#),
        ].joined(separator: ","))
        let stops = try XCTUnwrap(reply.entries.first?.stops)
        XCTAssertNil(stops[0].decision)
        XCTAssertEqual(stops.compactMap(\.decision?.id), ["q", "3"])
        XCTAssertEqual(reply.decisionCount, 2)
    }

    /// A fallback id is never one an earlier stop already uses, and ids that differ only in case are one id (audit 3 on
    /// 73adc31): stop 1 named "2" and stop 2 had none, so both were "2" and one answer counted for two questions.
    func testAFallbackIdNeverTakesAnIdAlreadyUsed() throws {
        let reply = try list([
            stop(quote1, "One?", decision: #"{ "id": "2" }"#),
            stop(quote2, "Two?", decision: #"{ "options": ["A", "B"] }"#),
            stop(quote3, "Three?", decision: #"{ "id": "Q" }"#),
            stop("The press note goes out the morning after the launch", "Four?", decision: #"{ "id": "q" }"#),
            stop("Support hours stay the same through the first launch week", "Five?", decision: #"{ "id": "2-2" }"#),
        ].joined(separator: ","))
        let ids = try XCTUnwrap(reply.entries.first?.stops).compactMap(\.decision?.id)
        XCTAssertEqual(ids, ["2", "2-2", "Q", "4", "5"])
        XCTAssertEqual(Set(ids.map { $0.lowercased() }).count, ids.count, "every id is one question's")
    }

    #if canImport(ObjectiveC)
    /// A JSON `true` is no id (it bridges to 1 through NSNumber on Darwin; Linux's reader can't tell it from 1).
    func testABooleanIdFallsBack() throws {
        let reply = try list([stop(quote1, "Plain", decision: nil), stop(quote2, "Two?", decision: #"{ "id": true }"#)].joined(separator: ","))
        XCTAssertEqual(reply.entries.first?.stops.last?.decision?.id, "2", "the stop's number, not true read as 1")
        let seven = try list(stop(quote1, "One?", decision: #"{ "id": 7 }"#))
        XCTAssertEqual(seven.entries.first?.stops.first?.decision?.id, "7")
    }
    #endif

    func testAPersonsSetNeverAsks() throws {
        let reply = try list(stop(quote1, "One?", decision: #"{ "id": "q", "options": ["A", "B"] }"#), madeBy: "person")
        XCTAssertEqual(reply.entries.first?.stops.count, 1)
        XCTAssertNil(reply.entries.first?.stops.first?.decision)
    }

    /// An older build reads the list key by key, so a decision is a plain stop to it: the same quote and note.
    func testADecisionStopIsStillAStopWithItsQuoteAndNote() throws {
        let reply = try list(stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "q", "options": ["A", "B"] }"#))
        let kept = try XCTUnwrap(reply.entries.first?.stops.first)
        XCTAssertEqual(kept.quote, quote1)
        XCTAssertEqual(kept.note, "Ship Friday, or wait a week?")
    }
}

final class DecisionSetStorageTests: XCTestCase {
    private let item = StopLayerPlan.ItemText(
        id: "plan", title: "Launch plan",
        text: "Intro words come first. \(quote2). Then more words. \(quote1). Some more. \(quote3). The end.", chapters: [])
    private let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/plan", title: "Launch plan")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func threeDecisions(default1: String = "Ship Friday") throws -> StopLayerReply {
        try list([
            stop(quote1, "Ship Friday, or wait a week?", decision: "{ \"id\": \"ship-date\", \"options\": [\"Ship Friday\", \"Wait a week\"], \"default\": \"\(default1)\" }"),
            stop(quote2, "Cut the invite list to 40?", decision: #"{ "id": "invites", "options": ["Yes", "No"], "default": "No" }"#),
            stop(quote3, "Which region first?", decision: #"{ "id": "region", "options": ["EU", "US East"] }"#),
        ].joined(separator: ","))
    }

    func testTheRecordsKeepTheirDecisionsAndTheTitleCountsThem() throws {
        let store = InMemorySessionRepository()
        let reply = try threeDecisions()
        let entry = try XCTUnwrap(reply.entries.first)
        let preview = StopLayerPlan.preview(reply: reply, entry: entry, item: item, existing: [])
        XCTAssertEqual(preview.title, "3 decisions from Claude")
        XCTAssertEqual(preview.rows.compactMap(\.decision?.id), ["invites", "ship-date", "region"], "reading order")
        guard case .added(let layerId) = try StopLayerPlan.add(preview, identity: identity, store: store, now: now) else {
            return XCTFail("not added")
        }
        let records = try store.loadImportedCommentaryInterjections(layerId: layerId)
        XCTAssertEqual(Set(records.compactMap(\.decision?.id)), ["ship-date", "invites", "region"])
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: layerId))
        XCTAssertEqual(StopLayerPlan.setTitle(layer: layer, records: records), "3 decisions from Claude")
        XCTAssertEqual(StopLayerPlan.setTitle(count: 5, contributor: "Claude", decisions: 2), "3 stops, 2 decisions from Claude")
        XCTAssertEqual(StopLayerPlan.setTitle(count: 1, contributor: "Claude"), "1 stop from Claude")
    }

    func testNewChoicesMakeANewSetAndAPlainSetKeepsItsDigest() throws {
        let entryA = try XCTUnwrap(try threeDecisions().entries.first)
        let entryB = try XCTUnwrap(try threeDecisions(default1: "Wait a week").entries.first)
        let reply = try threeDecisions()
        XCTAssertNotEqual(StopLayerPlan.digest(itemId: "plan", reply: reply, entry: entryA),
                          StopLayerPlan.digest(itemId: "plan", reply: reply, entry: entryB))
        // A set stored before decisions existed: its digest is the (quote, note) pairs alone, as before.
        let plain = StopLayerReply.Entry(url: nil, title: nil, stops: [.init(quote: quote1, note: "n")])
        let sameWithNoDecision = StopLayerReply.Entry(url: nil, title: nil, stops: [.init(quote: quote1, note: "n", decision: nil)])
        XCTAssertEqual(StopLayerPlan.digest(itemId: "plan", reply: reply, entry: plain),
                       StopLayerPlan.digest(itemId: "plan", reply: reply, entry: sameWithNoDecision))
    }

    /// A link list's arrival (not the sheet's Add): a second round of decisions from the same assistant replaces its
    /// first set; a second plain set is still skipped, as before.
    func testANewRoundOfDecisionsReplacesTheLastSetOnArrival() throws {
        let store = InMemorySessionRepository()
        let library = [StopLayerPlan.Candidate(id: item.id, title: item.title, urls: ["https://example.org/plan"])]
        _ = try StopLayerPlan.attachArrival(reply: try threeDecisions(), library: library, identity: { _ in self.identity },
                                            text: { _ in self.item }, store: store, now: now)
        let first = try store.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer)
        XCTAssertEqual(first.count, 1)
        _ = try StopLayerPlan.attachArrival(reply: try threeDecisions(default1: "Wait a week"), library: library,
                                            identity: { _ in self.identity }, text: { _ in self.item }, store: store, now: now)
        let live = try store.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer)
        XCTAssertEqual(live.count, 1)
        XCTAssertNotEqual(live.first?.id, first.first?.id, "the new round replaced the first")

        let plainStore = InMemorySessionRepository()
        let plainA = try list(stop(quote1, "Worth hearing", decision: nil))
        let plainB = try list(stop(quote2, "Also worth hearing", decision: nil))
        _ = try StopLayerPlan.attachArrival(reply: plainA, library: library, identity: { _ in self.identity }, text: { _ in self.item }, store: plainStore, now: now)
        _ = try StopLayerPlan.attachArrival(reply: plainB, library: library, identity: { _ in self.identity }, text: { _ in self.item }, store: plainStore, now: now)
        let plainLive = try plainStore.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer)
        XCTAssertEqual(plainLive.count, 1)
        XCTAssertEqual(try plainStore.loadImportedCommentaryInterjections(layerId: plainLive[0].id).map(\.approvedTranscript), ["Worth hearing"])
    }
}

final class DecisionAnswersTests: XCTestCase {
    private let digest = "ai-stops:" + String(repeating: "a", count: 64)
    private let oldDigest = "ai-stops:" + String(repeating: "b", count: 64)
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func record(_ number: Int, at offset: Int, _ question: String, _ decision: StopDecision?, layer: String = "set") -> ImportedCommentaryInterjection {
        var record = ImportedCommentaryInterjection(
            id: "\(layer):stop-\(number)", layerId: layer, packageScopedId: "stop-\(number)", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: question,
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: offset, localEndChar: offset + 10),
            senderReadAloud: false)
        record.decision = decision
        return record
    }

    /// Sharing with a friend starts with the listener's own Margins, not what they told an AI (#6345, Test Desk on #6850).
    /// A star picks an answer, as it picks any Margin.
    func testAnswersStartUnpickedInShareMargins() throws {
        let own = answer("own", to: String(repeating: "a", count: 64), stop: 1, words: "Mine", written: true)
        var told = answer("told", to: "ai-stops:" + String(repeating: "b", count: 64), stop: 1, words: "Yes", written: true)
        XCTAssertNotNil(told.answersStop)
        XCTAssertEqual(SharedMarginTextRequirement.initiallyIncluded([own, told]).map(\.id), [own.id])
        XCTAssertEqual(SharedMarginTextRequirement.initiallyIncluded([told]).map(\.id), [], "only answers: nothing is picked")
        told.isStarredForSharing = true
        XCTAssertEqual(SharedMarginTextRequirement.initiallyIncluded([own, told]).map(\.id), ["told"])
    }

    private func answer(_ id: String, to digest: String, stop: Int, words: String?, written: Bool = false,
                        at seconds: TimeInterval = 0, status: String = "active") -> Interjection {
        var margin = Interjection(
            id: id, itemId: "plan", sessionId: "s1", targetType: .item, targetId: "plan",
            createdAt: now.addingTimeInterval(seconds), roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: written ? nil : "a.m4a", audioStatus: written ? "none" : "recorded",
            transcriptionStatus: words == nil ? "pending" : "transcribed", transcript: words, cleanedTranscript: nil,
            displayText: nil, status: status, captureKind: written ? .written : .audio)
        margin.replyTo = MarginReplyLink(conversationId: "c-\(id)", parentPackageDigest: digest, parentPackageScopedId: "stop-\(stop)")
        return margin
    }

    private var set: [ImportedCommentaryInterjection] {
        [
            record(1, at: 500, "Ship Friday, or wait a week?",
                   StopDecision(id: "ship-date", options: ["Ship Friday", "Wait a week"], defaultOption: "Ship Friday", reachedAt: now)),
            record(2, at: 100, "Cut the invite list to 40?", StopDecision(id: "invites", options: ["Yes", "No"], defaultOption: "No")),
            record(3, at: 900, "Which region first?", StopDecision(id: "region", options: ["EU", "US East"], reachedAt: now)),
            record(4, at: 950, "Who signs off?", StopDecision(id: "press")),
            record(5, at: 300, "A plain stop", nil),
        ]
    }

    func testEveryStateFromTheSameSet() throws {
        let margins = [
            answer("m1", to: digest, stop: 2, words: "Yes, but keep the two teachers."),
            answer("m2", to: digest, stop: 2, words: "Actually no", written: true, at: 60),
            answer("deleted", to: digest, stop: 4, words: "Me", status: "deleted"),
            answer("friend-reply", to: "f" + String(repeating: "0", count: 63), stop: 4, words: "Not a decision"),
        ]
        let rows = DecisionAnswers.rows(records: set, related: [digest: set], margins: margins)
        XCTAssertEqual(rows.map(\.decision.id), ["invites", "ship-date", "region", "press"], "reading order, plain stop left out")
        XCTAssertEqual(rows.map(\.state), [.answered, .defaultTaken, .open, .notReached])
        XCTAssertEqual(rows[0].answers.map(\.words), ["Yes, but keep the two teachers.", "Actually no"], "oldest first")
        XCTAssertEqual(rows[0].statusLine, "\u{2713} \u{201C}Actually no\u{201D}", "the newest answer, as the Design words it")
        XCTAssertEqual(rows[1].statusLine, "Default \u{00B7} Ship Friday")
        XCTAssertEqual(rows[2].statusLine, "Open \u{00B7} no default")
        XCTAssertEqual(rows[3].statusLine, "Not reached")
        XCTAssertEqual(DecisionAnswers.countsLine(rows), "1 answered \u{00B7} 1 open")
    }

    func testAChoiceTapAndAVoiceAnswerStillBeingWrittenOut() throws {
        let rows = DecisionAnswers.rows(records: set, related: [digest: set], margins: [
            answer("tap", to: digest, stop: 1, words: "Wait a week", written: true),
            answer("voice", to: digest, stop: 3, words: nil),
        ])
        let ship = try XCTUnwrap(rows.first { $0.decision.id == "ship-date" })
        XCTAssertEqual(ship.answers.map(\.kind), [.choice])
        let region = try XCTUnwrap(rows.first { $0.decision.id == "region" })
        XCTAssertEqual(region.state, .answered)
        XCTAssertTrue(region.answers[0].wordsPending)
        XCTAssertEqual(region.statusLine, "\u{2713} Answered by voice")
    }

    /// The assistant sent a new round: the answers to questions that kept their id follow them into the new set.
    func testAnswersFollowTheIdIntoARecentSet() throws {
        let old = [record(1, at: 100, "Ship?", StopDecision(id: "ship-date", options: ["A", "B"]), layer: "old"),
                   record(2, at: 200, "Gone?", StopDecision(id: "gone"), layer: "old")]
        let rows = DecisionAnswers.rows(records: set, related: [digest: set, oldDigest: old], margins: [
            answer("m1", to: oldDigest, stop: 1, words: "B"),
            answer("m2", to: oldDigest, stop: 2, words: "Orphan"),
        ])
        XCTAssertEqual(rows.first { $0.decision.id == "ship-date" }?.answers.map(\.words), ["B"])
        XCTAssertFalse(rows.contains { $0.decision.id == "gone" })
    }

    /// Reached is each stop's own (audit 2 on 73adc31): a new round that kept an id the listener passed in the last round
    /// is not reached yet, so Send answers never reports a default the listener never heard.
    func testANewRoundIsNotReachedBecauseTheLastRoundWas() throws {
        let old = [record(1, at: 100, "Cut the list?", StopDecision(id: "invites", options: ["Yes", "No"], defaultOption: "Yes", reachedAt: now), layer: "old")]
        let rows = DecisionAnswers.rows(records: set, related: [digest: set, oldDigest: old], margins: [])
        XCTAssertEqual(rows.first { $0.decision.id == "invites" }?.state, .notReached)
        XCTAssertFalse(DecisionAnswers.json(title: "Plan", url: nil, by: "Claude", rows: rows).contains("\"default\" : \"No\""))
    }

    /// Done when 4: an answer is tied to its question by what it names, not by where it was recorded. One saved after
    /// the reader moved on (here, at the end of the item, long after the next decision) still answers its own question.
    func testAnAnswerSavedAfterTheReaderMovedOnKeepsItsQuestion() throws {
        var late = answer("late", to: digest, stop: 2, words: "Yes", at: 600)
        late.roughPercent = 99
        late.anchor = Anchor(anchorType: .text, startChar: 990, endChar: 990, anchorBefore: "", anchorAfter: "", mediaTimeMs: nil)
        let rows = DecisionAnswers.rows(records: set, related: [digest: set], margins: [late])
        XCTAssertEqual(rows.first { $0.decision.id == "invites" }?.state, .answered)
        XCTAssertEqual(rows.first { $0.decision.id == "press" }?.state, .notReached, "the decision nearest the place is not answered")
    }

    func testTheMessageCarriesEveryDecisionAndValidJSON() throws {
        let rows = DecisionAnswers.rows(records: set, related: [digest: set], margins: [
            answer("m1", to: digest, stop: 2, words: "Yes"),
            answer("voice", to: digest, stop: 3, words: nil),
        ])
        let text = DecisionAnswers.message(title: "Launch plan", url: "https://example.org/plan", by: "Claude", rows: rows)
        XCTAssertTrue(text.contains("1. Cut the invite list to 40? [invites]\n   Answered: \u{201C}Yes\u{201D}"))
        XCTAssertTrue(text.contains("Not answered, so your default stands: Ship Friday."))
        XCTAssertTrue(text.contains("[press]\n   Not reached yet."))
        let block = try XCTUnwrap(text.components(separatedBy: "```json\n").last?.components(separatedBy: "\n```").first)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? String, "spoken-margins.decision-answers.v1")
        let decisions = try XCTUnwrap(object["decisions"] as? [[String: Any]])
        XCTAssertEqual(decisions.compactMap { $0["id"] as? String }, ["invites", "ship-date", "region", "press"])
        XCTAssertEqual(decisions.compactMap { $0["state"] as? String }, ["answered", "default_taken", "answered", "not_reached"])
        XCTAssertEqual(decisions[1]["default"] as? String, "Ship Friday")
        let pending = try XCTUnwrap((decisions[2]["answers"] as? [[String: Any]])?.first)
        XCTAssertTrue(pending["words"] is NSNull, "written as null, not left out")
        XCTAssertEqual(pending["wordsPending"] as? Bool, true)
        XCTAssertFalse(text.contains("2026"), "no times leave the phone")
    }

    func testSpokenWords() {
        XCTAssertEqual(
            DecisionAnswers.spokenWords(by: "Claude", question: "Ship Friday, or wait a week?",
                                        decision: StopDecision(id: "q", options: ["Ship Friday", "Wait a week"], defaultOption: "Ship Friday")),
            "Claude asks: Ship Friday, or wait a week? Ship Friday, or Wait a week. If you say nothing, Claude will go with Ship Friday.")
        XCTAssertEqual(
            DecisionAnswers.spokenWords(by: "Claude", question: "Who signs off?", decision: StopDecision(id: "q")),
            "Claude asks: Who signs off? There is no default, so it stays open until you answer.")
    }
}

/// The answer's link is stored under its own key, so a build that predates decisions never reads a stop's digest as a
/// friend reply and never puts it in a packet (a recipient refuses the whole packet for one).
final class DecisionAnswerStorageTests: XCTestCase {
    private let stopLink = MarginReplyLink(conversationId: "c1", parentPackageDigest: "ai-stops:" + String(repeating: "a", count: 64), parentPackageScopedId: "stop-2")
    private let friendLink = MarginReplyLink(conversationId: "c2", parentPackageDigest: String(repeating: "f", count: 64), parentPackageScopedId: "m1")

    private func margin() -> Interjection {
        Interjection(
            id: "m", itemId: "plan", sessionId: "s1", targetType: .item, targetId: "plan", createdAt: Date(timeIntervalSince1970: 1_790_000_000),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "Yes", cleanedTranscript: nil,
            displayText: nil, status: "active", captureKind: .written)
    }

    func testAStopAnswerIsStoredApartAndReadBackAsTheSameReply() throws {
        var answer = margin()
        answer.replyTo = stopLink
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(answer)) as? [String: Any])
        XCTAssertNil(object["replyTo"], "an older build reads replyTo; it must never hold a stop's digest")
        XCTAssertNotNil(object["stopAnswer"])
        let back = try JSONDecoder().decode(Interjection.self, from: JSONEncoder().encode(answer))
        XCTAssertEqual(back.replyTo, stopLink)
        XCTAssertEqual(back.answersStop, stopLink)

        var reply = margin()
        reply.replyTo = friendLink
        let friendObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        XCTAssertNotNil(friendObject["replyTo"], "a friend reply keeps the key older builds read")
        XCTAssertNil(friendObject["stopAnswer"])
        XCTAssertNil(reply.answersStop)

        // Switching a saved answer to independent clears both.
        answer.replyTo = nil
        XCTAssertNil(answer.answersStop)
        XCTAssertNil(answer.replyTo)
    }

    func testTheStoreKeepsTheAnswerApartToo() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("decisions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        var answer = margin()
        answer.replyTo = stopLink
        try store.saveInterjection(answer)
        XCTAssertEqual(try store.loadInterjection(id: "m", sessionId: "s1")?.answersStop, stopLink)
        XCTAssertTrue(try store.updateReply(ofInterjection: "m", sessionId: "s1", to: nil))
        XCTAssertNil(try store.loadInterjection(id: "m", sessionId: "s1")?.replyTo)
    }
}

/// The card, the reading and the answer link for one stored decision set (#6345, Design "Screens").
final class DecisionCardTests: XCTestCase {
    private let item = StopLayerPlan.ItemText(
        id: "plan", title: "Launch plan",
        text: "Intro words come first. \(quote2). Then more words. \(quote1). Some more. \(quote3). The end.", chapters: [])
    private let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/plan", title: "Launch plan")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func stored(_ stops: String, by: String? = "Claude") throws -> (ImportedCommentaryLayer, [ImportedCommentaryInterjection]) {
        let store = InMemorySessionRepository()
        let reply = try list(stops, by: by)
        let entry = try XCTUnwrap(reply.entries.first)
        let preview = StopLayerPlan.preview(reply: reply, entry: entry, item: item, existing: [])
        guard case .added(let layerId) = try StopLayerPlan.add(preview, identity: identity, store: store, now: now) else {
            throw XCTSkip("not added")
        }
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: layerId))
        return (layer, try store.loadImportedCommentaryInterjections(layerId: layerId))
    }

    private func decisionSet() throws -> (ImportedCommentaryLayer, ImportedCommentaryInterjection, ImportedCommentaryInterjection) {
        let (layer, records) = try stored([
            stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "ship-date", "options": ["Ship Friday", "Wait a week"], "default": "Wait a week" }"#),
            stop(quote2, "A plain note", decision: nil),
        ].joined(separator: ","))
        let ship = try XCTUnwrap(records.first { $0.decision != nil })
        let plain = try XCTUnwrap(records.first { $0.decision == nil })
        return (layer, ship, plain)
    }

    private func written(_ words: String, answering link: MarginReplyLink, at seconds: TimeInterval) -> Interjection {
        Interjection(
            id: "w\(seconds)", itemId: "plan", sessionId: "s1", targetType: .item, targetId: "plan",
            createdAt: now.addingTimeInterval(seconds), roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: words, cleanedTranscript: nil,
            displayText: nil, status: "active", captureKind: .written, replyTo: link)
    }

    func testTheCardAsksWithTheDefaultFirstAndAPlainStopKeepsItsCard() throws {
        let (layer, ship, _) = try decisionSet()
        let decision = try XCTUnwrap(DecisionAnswers.cardDecision(for: ship, in: layer, margins: []))
        let card = PinnedMarginCard(
            subject: SilentMarginLanding.subject(for: layer), stage: .waitingForTap, position: "1 of 2", noun: .article, decision: decision)
        XCTAssertEqual(card.headline, "Claude asks", "the set's one question: no count, though it is stop 1 of 2")
        XCTAssertEqual(card.detail, "Ship Friday, or wait a week?")
        XCTAssertNil(card.decisionStatus, "a question with a default, not answered yet: no line under it")
        let open = PinnedMarginCard.Decision(question: "Which region first?", options: [], defaultOption: nil)
        XCTAssertEqual(open.status, "No default: stays open until you answer.", "its own line, never appended to the question")
        XCTAssertEqual(card.actions.map(\.title), ["Wait a week", "Ship Friday", "Dismiss"], "the default leads")
        XCTAssertEqual(card.actions.map(\.prominence), [.primary, .secondary, .quiet])
        XCTAssertEqual(card.actions.first?.job, .answer("Wait a week"))
        let plain = PinnedMarginCard(subject: SilentMarginLanding.subject(for: layer), stage: .waitingForTap, noun: .article)
        XCTAssertFalse(plain.actions.contains { if case .answer = $0.job { return true } else { return false } })
    }

    func testAnAnswerTakesTheChoicesAwayAndTheNewestWins() throws {
        let (layer, ship, plain) = try decisionSet()
        let link = ship.replyLink(in: layer)
        let margins = [written("Ship Friday", answering: link, at: 1), written("wait a week", answering: link, at: 5)]
        let decision = try XCTUnwrap(DecisionAnswers.cardDecision(for: ship, in: layer, margins: margins))
        XCTAssertEqual(decision.answeredWith, "Wait a week", "the newest answer, read as the choice it names")
        let card = PinnedMarginCard(subject: SilentMarginLanding.subject(for: layer), stage: .silentHere(words: nil, isApproximate: false),
                                    noun: .article, decision: decision)
        XCTAssertEqual(card.actions.map(\.title), ["Dismiss"])
        XCTAssertEqual(card.detail, "Ship Friday, or wait a week?", "the question alone, never cut for the answer")
        XCTAssertEqual(card.decisionStatus, "\u{2713} Answered: Wait a week")
        XCTAssertNil(DecisionAnswers.cardDecision(for: plain, in: layer, margins: margins))
    }

    /// A tap on a choice keeps the card (audit 1 on 73adc31): whatever card asked (waiting, being read), the choices give
    /// way to "✓ Answered: …" and Undo for 5 s, then the way out. Design: "Choice tapped".
    func testATappedChoiceKeepsTheCardWithUndo() throws {
        let (layer, ship, _) = try decisionSet()
        let decision = try XCTUnwrap(DecisionAnswers.cardDecision(for: ship, in: layer, margins: []))
        for stage: PinnedMarginCard.Stage in [.waitingForTap, .reading, .silentHere(words: nil, isApproximate: false)] {
            let asking = PinnedMarginCard(subject: SilentMarginLanding.subject(for: layer), stage: stage, position: "1 of 2", noun: .article,
                                          decision: decision)
            let answered = try XCTUnwrap(asking.answered(with: "Ship Friday", marginId: "ij-written-1"), "\(stage)")
            XCTAssertEqual(answered.headline, "Claude asks", "\(stage)")
            XCTAssertEqual(answered.detail, "Ship Friday, or wait a week?", "\(stage)")
            XCTAssertEqual(answered.decisionStatus, "\u{2713} Answered: Ship Friday", "\(stage)")
            XCTAssertEqual(answered.actions.map(\.job), [.undoAnswer, .dismissSilentMargin], "\(stage)")
            XCTAssertEqual(answered.actions.first?.title, "Undo")
            XCTAssertEqual(answered.decision?.undoMarginId, "ij-written-1")
        }
        let plain = PinnedMarginCard(subject: SilentMarginLanding.subject(for: layer), stage: .waitingForTap, noun: .article)
        XCTAssertNil(plain.answered(with: "x", marginId: "m"), "only a decision's card is kept")
        XCTAssertEqual(PinnedMarginCard.answerUndoSeconds, 5)
    }

    func testAMarginStartedOverADecisionAnswersItAndOverAPlainStopAnswersNothing() throws {
        let (layer, ship, plain) = try decisionSet()
        let draft = try XCTUnwrap(MarginReplyDraft(parent: ship, in: layer))
        XCTAssertTrue(draft.answersDecision)
        XCTAssertTrue(draft.link.namesAStop)
        XCTAssertEqual(draft.caption, "\u{2726} Answering Claude", "one decision in the set: no \"1 of 1\"")
        XCTAssertNil(MarginReplyDraft(parent: plain, in: layer), "no reply to a plain stop (#5475)")
        // The saved Margin keeps the link apart from friend replies.
        let answer = written("Ship Friday", answering: draft.link, at: 1)
        XCTAssertEqual(answer.answersStop, draft.link)
    }

    /// The recording and writing screens name an answer as the Design does (audit 6 on 73adc31): "✦ Answering Claude ·
    /// 2 of 2" over the question, and a switch "Answer this question" whose words stay when it is off.
    func testTheAnswerScreenWordsAndSwitch() throws {
        let (layer, records) = try stored([
            stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "ship", "options": ["Ship Friday", "Wait a week"] }"#),
            stop(quote2, "A plain note", decision: nil),
            stop(quote3, "Which region first?", decision: #"{ "id": "region" }"#),
        ].joined(separator: ","))
        let region = try XCTUnwrap(records.first { $0.decision?.id == "region" })
        let draft = try XCTUnwrap(MarginReplyDraft(parent: region, in: layer, siblings: records))
        XCTAssertEqual(draft.caption, "\u{2726} Answering Claude \u{00B7} 2 of 2")
        var choice = MarginReplyChoice(suggested: draft)
        XCTAssertTrue(choice.answersDecision)
        XCTAssertEqual(choice.decisionQuestion, "Which region first?")
        XCTAssertEqual(choice.switchTitle, "Answer this question")
        choice.toggle()
        XCTAssertNil(choice.effective, "off: an ordinary Margin")
        XCTAssertEqual(choice.caption, "\u{2726} Answering Claude \u{00B7} 2 of 2", "the switch says off; the words stay")
        XCTAssertEqual(choice.switchTitle, "Answer this question")
        XCTAssertFalse(MarginReplyChoice(suggested: nil).answersDecision)
    }

    /// The card numbers a question among its set's decisions, as the answer screens do, never among all the stops
    /// (audit 2 on b687538): stop 3 of 3 that is decision 2 of 2 reads "2 of 2" on both.
    func testTheCardAndTheAnswerScreenNumberAQuestionAlike() throws {
        let (layer, records) = try stored([
            stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "ship", "options": ["Ship Friday", "Wait a week"] }"#),
            stop(quote2, "A plain note", decision: nil),
            stop(quote3, "Which region first?", decision: #"{ "id": "region" }"#),
        ].joined(separator: ","))
        let region = try XCTUnwrap(records.first { $0.decision?.id == "region" })
        let decision = try XCTUnwrap(DecisionAnswers.cardDecision(
            for: region, in: layer, margins: [], related: [layer.packageDigest: records]))
        var card = PinnedMarginCard(
            subject: SilentMarginLanding.subject(for: layer), stage: .waitingForTap, position: "3 of 3", noun: .article)
        XCTAssertEqual(card.position, "3 of 3", "a plain stop's card keeps the stop count")
        XCTAssertEqual(card.trailingPosition, "3 of 3")
        card.decision = decision
        XCTAssertEqual(card.position, "2 of 2")
        XCTAssertEqual(card.headline, "Claude asks \u{00B7} 2 of 2")
        let draft = try XCTUnwrap(MarginReplyDraft(parent: region, in: layer, siblings: records))
        XCTAssertEqual(draft.caption, "\u{2726} Answering Claude \u{00B7} 2 of 2")
        XCTAssertEqual(card.answered(with: "North", marginId: "m")?.position, "2 of 2", "the answered card keeps the count")
        let only = try XCTUnwrap(DecisionAnswers.cardDecision(for: region, in: layer, margins: [], related: [layer.packageDigest: [region]]))
        card.decision = only
        XCTAssertNil(card.position, "a set's only question: no \"1 of 1\"")
    }

    /// The Manage sheet knows a set asks, and whom, from the set itself when it opens (audit 1 on b687538): its bar is laid
    /// out then, and the answers loading later only enable Send answers.
    func testManageKnowsASetAsksBeforeItsAnswersLoad() throws {
        let (layer, records) = try stored([
            stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "ship", "options": ["Ship Friday", "Wait a week"] }"#),
            stop(quote2, "A plain note", decision: nil),
        ].joined(separator: ","))
        let managed = StopLayerPlan.managed(layer: layer, records: records, item: item)
        XCTAssertTrue(managed.hasDecisions)
        XCTAssertEqual(managed.asker, "Claude")
        let plainOnly = StopLayerPlan.managed(layer: layer, records: records.filter { $0.decision == nil }, item: item)
        XCTAssertFalse(plainOnly.hasDecisions)
        let (unnamed, unnamedRecords) = try stored(stop(quote1, "Ship?", decision: #"{ "id": "ship" }"#), by: nil)
        XCTAssertEqual(StopLayerPlan.managed(layer: unnamed, records: unnamedRecords, item: item).asker, "your AI")
    }

    /// An assistant with no `by` is "your AI" on the answer screens, as on its card, never "a friend" (audit 3 on b687538).
    func testAnUnnamedAssistantsQuestionIsAnsweredAsYourAINotAFriend() throws {
        let (layer, records) = try stored([
            stop(quote1, "Ship Friday, or wait a week?", decision: #"{ "id": "ship", "options": ["Ship Friday", "Wait a week"] }"#),
            stop(quote3, "Which region first?", decision: #"{ "id": "region" }"#),
        ].joined(separator: ","), by: nil)
        let region = try XCTUnwrap(records.first { $0.decision?.id == "region" })
        let draft = try XCTUnwrap(MarginReplyDraft(parent: region, in: layer, siblings: records))
        XCTAssertEqual(draft.caption, "\u{2726} Answering your AI \u{00B7} 2 of 2")
        XCTAssertEqual(MarginReplyChoice(suggested: draft).caption, draft.caption)
    }

    /// The Margins tab sheet names a decision as the Design does (audit 7 on 73adc31): "✦ Claude asks · 9 min in" over
    /// the question, and its choices, the default first and marked by shape and words.
    func testTheMarginsTabSheetAsks() throws {
        XCTAssertEqual(DecisionAnswers.askingEyebrow(by: "Claude", minutesIn: 9), "\u{2726} Claude asks \u{00B7} 9 min in")
        XCTAssertEqual(DecisionAnswers.askingEyebrow(by: "Claude", minutesIn: 0), "\u{2726} Claude asks \u{00B7} at the start")
        XCTAssertEqual(DecisionAnswers.askingEyebrow(by: "Claude", minutesIn: nil), "\u{2726} Claude asks")
        let decision = StopDecision(id: "q", options: ["Ship Friday", "Wait a week"], defaultOption: "Wait a week")
        XCTAssertEqual(DecisionAnswers.choices(decision).map(\.title), ["Wait a week", "Ship Friday"])
        XCTAssertEqual(DecisionAnswers.choices(decision).map(\.isDefault), [true, false])
        XCTAssertEqual(DecisionAnswers.choices(decision).first?.accessibilityLabel, "Wait a week, default")
    }

    func testTheReadingSaysWhoAsksTheChoicesAndTheDefault() throws {
        let (layer, ship, plain) = try decisionSet()
        let reading = try XCTUnwrap(WrittenMarginReading.of(ship, in: layer))
        XCTAssertTrue(reading.intro.hasPrefix("Claude asks"), reading.intro)
        XCTAssertTrue(reading.text.contains("Ship Friday, or wait a week?"))
        XCTAssertTrue(reading.text.contains("Wait a week"))
        XCTAssertEqual(WrittenMarginReading.of(plain, in: layer)?.text, "A plain note")
    }

    func testAnAnswerToTheLastRoundStillShowsOnTheCard() throws {
        let (layer, ship, _) = try decisionSet()
        var older = ship
        older.decision?.reachedAt = nil
        let oldDigest = "ai-stops:" + String(repeating: "c", count: 64)
        let oldLink = MarginReplyLink(conversationId: "c", parentPackageDigest: oldDigest, parentPackageScopedId: older.packageScopedId)
        let margins = [written("Ship Friday", answering: oldLink, at: 1)]
        XCTAssertNil(DecisionAnswers.cardDecision(for: ship, in: layer, margins: margins)?.answeredWith)
        XCTAssertEqual(DecisionAnswers.cardDecision(for: ship, in: layer, margins: margins, related: [oldDigest: [older]])?.answeredWith,
                       "Ship Friday", "the question kept its id when the assistant re-sent the set")
    }

    /// The set's card on the item screen counts its decisions (audit 4 on 73adc31; Design "Item screen": "1 answered · 1 open"
    /// under the title). Nothing to count, no line; a set of plain stops never has one.
    func testTheItemCardCountsAnsweredAndOpen() throws {
        let (layer, ship, plain) = try decisionSet()
        var reached = ship
        reached.decision?.reachedAt = now
        reached.decision?.defaultOption = nil
        let records = [layer.id: [reached, plain]]
        XCTAssertEqual(DecisionAnswers.countsLine(layer: layer, layers: [layer], records: records, margins: []), "1 open")
        let link = ship.replyLink(in: layer)
        XCTAssertEqual(DecisionAnswers.countsLine(layer: layer, layers: [layer], records: records,
                                                  margins: [written("Ship Friday", answering: link, at: 1)]), "1 answered")
        XCTAssertNil(DecisionAnswers.countsLine(layer: layer, layers: [layer], records: [layer.id: [ship, plain]], margins: []),
                     "not reached yet: nothing to count")
        XCTAssertNil(DecisionAnswers.countsLine(layer: layer, layers: [layer], records: [layer.id: [plain]], margins: []))
    }

    /// The Manage sheet's badge: its shape carries the state, never colour alone (Design "Sheet"), and Remove names
    /// decisions (audit 5 on 73adc31).
    func testTheSheetBadgeAndRemoveWords() {
        XCTAssertEqual(DecisionAnswers.State.answered.badge, .filledCheck)
        XCTAssertEqual(DecisionAnswers.State.defaultTaken.badge, .ring)
        XCTAssertEqual(DecisionAnswers.State.notReached.badge, .dashedRing)
        XCTAssertEqual(DecisionAnswers.State.open.badge, .heavyRing)
        XCTAssertEqual(Set([DecisionAnswers.State.answered, .defaultTaken, .open, .notReached].map(\.badge)).count, 4, "four shapes")
        XCTAssertEqual(GoodPartsSheetWords.removeTitle(hasDecisions: true), "Remove these decisions")
        XCTAssertEqual(GoodPartsSheetWords.removeTitle(hasDecisions: false), "Remove these stops")
    }

    /// A placement pass holding a copy read before the listener reached the question must not unmark it.
    func testAStaleSaveKeepsTheReachedMark() throws {
        let (layer, ship, _) = try decisionSet()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reached-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sqlite = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        let memory = InMemorySessionRepository()
        for store in [sqlite, memory] as [ListeningSessionRepository] {
            try store.saveImportedCommentaryLayer(layer)
            try store.saveImportedCommentaryInterjection(ship)
            var reached = ship
            reached.decision?.reachedAt = now
            try store.saveImportedCommentaryInterjection(reached)
            try store.saveImportedCommentaryInterjection(ship) // the stale copy
            let stored = try store.loadImportedCommentaryInterjections(layerId: layer.id).first { $0.id == ship.id }
            XCTAssertEqual(stored?.decision?.reachedAt, now, "\(type(of: store))")
        }
    }

    func testAnAnswerIsNeverOfferedBackToAFriend() throws {
        let (layer, ship, _) = try decisionSet()
        let friend = ImportedCommentaryLayer(
            id: "friend", itemId: "plan", packageDigest: "sha256:friend", packageId: "friend",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Launch plan"), displayLabel: "Ana",
            importedAt: now.addingTimeInterval(-60), isEnabled: true)
        let answer = written("Ship Friday", answering: ship.replyLink(in: layer), at: 60)
        XCTAssertNil(ReplyBackOffer.make(localMargins: [answer], layers: [friend, layer]))
    }
}
