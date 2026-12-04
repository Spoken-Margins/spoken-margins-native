import Foundation
import XCTest
@testable import SessionKit

/// #5548: misheard set phrases and names put right before the model, and the guard that keeps "I think" from becoming
/// "We think". On Apple's model the tidy fixed misheard words 0 of 6 times (the Test Desk's tidy-eval, 2026-12-01).
final class MarginTidyRespellingTests: XCTestCase {
    private let passage = "Hendricks and colleagues have argued that laboratory word-pair tasks overstate the role of sleep. "
        + "We think the pattern here is hard to explain by motivation alone."
    private let after = "Future work should measure sleep directly. Dr. Okafor's group is currently running a replication."

    // MARK: Set phrases

    func testMisheardSetPhrasesArePutRight() {
        let rows: [(String, String)] = [
            ("the authors say it doesn't take too tango but you're study needs both nights",
             "the authors say it doesn't take two to tango but you're study needs both nights"),
            ("Doesn't take too tango here.", "Doesn't take two to tango here."),
            ("For all intensive purposes it's done", "For all intents and purposes it's done"),
            ("they should of been tested twice", "they should have been tested twice"),
            ("it's a mute point now", "it's a moot point now"),
            ("that peaked my interest, honestly", "that piqued my interest, honestly"),
            ("we were on tender hooks.", "we were on tenterhooks."),
        ]
        for (said, meant) in rows {
            XCTAssertEqual(MarginTidyRespelling.apply(said), meant, said)
        }
    }

    func testOrdinarySpeechIsLeftAlone() {
        let rows = [
            "it would of course depend on the sample",
            "they had to tango, too, at the wedding",
            "the case and the point of it are different",
            "I want to get her a copy of the study",
            "doesn't take, too, tango lessons",
            "she said \"take too tango\" on purpose",
            "the doctor told me it was fine",
            "",
        ]
        for said in rows {
            XCTAssertEqual(MarginTidyRespelling.apply(said, before: passage, after: after), said, said)
        }
    }

    // MARK: Names

    func testAMisheardNameTakesThePassagesSpelling() {
        XCTAssertEqual(
            MarginTidyRespelling.apply("um I think Hendrix is right about the payment thing, uh, honestly", before: passage, after: after),
            "um I think Hendricks is right about the payment thing, uh, honestly")
        XCTAssertEqual(MarginTidyRespelling.apply("so I agree with Hendrix's point", before: passage), "so I agree with Hendricks's point")
        // A name said after a title, heard as ordinary words, a paragraph past the model's 500 characters.
        let far = String(repeating: "Sleep was measured by a watch on the wrist. ", count: 20) + after
        XCTAssertEqual(
            MarginTidyRespelling.apply("so doctor oak for's replication, uh, that's the one to watch", before: passage, after: far),
            "so doctor Okafor's replication, uh, that's the one to watch")
    }

    func testANameIsNeverBroughtInOrSwapped() {
        let names = "Hendricks and Colonel Varga met Sarah, Sara and Tim in Boston. Grant and Professor Halvorsen disagreed."
        let rows = [
            // Nothing said sounds like a passage name.
            "um I think he was wrong about this",
            "the colonel said it was fine",
            // A name the passage holds stays as said, even when another passage name is one letter off.
            "my friend Sarah agrees",
            // Two people do not become one: Hendricks was said too.
            "Hendricks said yes but Hendrix disagreed",
            // Short names are never respelled.
            "we heard it from Tom today",
            // One ordinary word, or a title before ordinary words that run into nothing, stays.
            "that was a grand total of it",
            "the professor said it was fine",
            // At the start of a sentence a capital is not a name.
            "Hendrix is right. Sure.",
            // Inside a quotation.
            "he wrote \"ask Hendrix\" in the margin",
        ]
        for said in rows {
            XCTAssertEqual(MarginTidyRespelling.apply(said, before: names), said, said)
        }
        // Found by review: real words one letter from a passage name are not names misheard, and a title before
        // ordinary words is not a name. Each was rewritten before the fix.
        let lookalikes = "Marsh, Mondale, Bostock, Augustin, Carter, Wilson and Dr. Okafor wrote it."
        for said in [
            "I read it in March", "I read it Monday", "I live in Boston now", "I met them in August",
            "in New Hope and Carters", "the doctor will soon call", "the doctor oak for the meeting",
        ] {
            XCTAssertEqual(MarginTidyRespelling.apply(said, before: lookalikes), said, said)
        }
        // Set phrases that can be meant as said.
        for said in [
            "we take two tango classes", "she takes to tango naturally", "put one in the same folder",
            "a piece of mind control", "they tow the line to shore",
        ] {
            XCTAssertEqual(MarginTidyRespelling.apply(said), said, said)
        }
        // Two passage names fit equally: neither is chosen.
        XCTAssertEqual(MarginTidyRespelling.apply("I asked Marta about it", before: "Marty and Marti were there."), "I asked Marta about it")
    }

    /// Every invented Margin in the eval: the asr ones get their fixes, and no other one changes.
    func testOnTheEvalCasesOnlyTheMisheardOnesChange() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/margin-tidy/eval-cases.json")
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let cases = try XCTUnwrap(file?["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 30)
        let expected = [
            "asr-name": "Hendricks",
            "asr-doctor": "Okafor's",
            "asr-phrase": "two to tango",
        ]
        for item in cases {
            let id = try XCTUnwrap(item["id"] as? String)
            let transcript = try XCTUnwrap(item["transcript"] as? String)
            let result = MarginTidyRespelling.apply(transcript, before: item["before"] as? String ?? "", after: item["after"] as? String ?? "")
            if let fix = expected[id] {
                XCTAssertTrue(result.contains(fix), "\(id): \(result)")
            } else {
                XCTAssertEqual(result, transcript, id)
            }
        }
    }

    // MARK: The guard: person

    func testAChangeOfPersonIsRejected() {
        let rows: [(String, String, MarginTidyGuard.Rejection)] = [
            // Apple's model on the eval's asr-name Margin, 2026-12-01; the guard let it through.
            ("um I think Hendricks is right about the payment thing, uh, honestly",
             "We think Hendricks is right about the payment thing, honestly.", .personChanged("We")),
            ("the authors are wrong here", "I think the authors are wrong here.", .personChanged("I")),
            ("the method looks weak", "Your method looks weak.", .personChanged("Your")),
        ]
        for (original, proposal, expected) in rows {
            XCTAssertEqual(MarginTidyGuard.rejection(original: original, proposal: proposal), expected, proposal)
        }
    }

    func testSpokenSpellingTable() {
        let rows: [(String, String, Bool)] = [
            ("Hendrix", "Hendricks", true), ("Jonsson", "Johnson", true), ("Sara", "Sarah", true), ("Philips", "Filips", true),
            ("March", "Marsh", false), ("Boston", "Bostock", false), ("Monday", "Mondale", false), ("Carters", "Carter", false),
            ("Tom", "Tim", false), ("Hendricks", "Hendricks", false),
        ]
        for (a, b, expected) in rows {
            XCTAssertEqual(MarginTidyRespelling.sameSpokenSpelling(a, b), expected, "\(a) / \(b)")
        }
    }

    func testTheGuardNeverTakesAMonthForAMisheardName() {
        XCTAssertEqual(MarginTidyGuard.rejection(original: "I read it in March", proposal: "I read it in Marsh.", passage: "Marsh wrote it."),
                       .nameMissing("March"))
    }

    func testTheSamePersonOrOneThatGoesAwayPasses() {
        XCTAssertNil(MarginTidyGuard.rejection(original: "im not sure about this", proposal: "I'm not sure about this."))
        XCTAssertNil(MarginTidyGuard.rejection(original: "ya know it's wrong", proposal: "You know, it's wrong."))
        XCTAssertNil(MarginTidyGuard.rejection(original: "let's see the table", proposal: "Let us see the table."))
        XCTAssertNil(MarginTidyGuard.rejection(original: "if you're rivals don't want it", proposal: "If your rivals don't want it."))
        XCTAssertNil(MarginTidyGuard.rejection(original: "um this is wrong, you know", proposal: "This is wrong."))
        XCTAssertNil(MarginTidyGuard.rejection(original: "I I think we we agree", proposal: "I think we agree."))
        // "US" in capitals is the country.
        XCTAssertNil(MarginTidyGuard.rejection(original: "the data from the US is old", proposal: "The data from the US is old."))
        XCTAssertEqual(MarginTidyGuard.rejection(original: "the data is old", proposal: "The data from us is old."), .personChanged("us"))
    }

    // MARK: Through the proposer

    func testTheModelIsAskedToTidyTheRespelledWordsAndTheProposalKeepsThem() async {
        let asked = Asked()
        let proposer = MarginTidyProposer(model: { transcript, _, _ in
            asked.add(transcript)
            return "I think Hendricks is right about the payment thing, honestly."
        })
        let proposal = await proposer.proposal(
            marginId: "m1", transcript: "um I think Hendrix is right about the payment thing, uh, honestly", before: passage, after: after)
        XCTAssertEqual(asked.values, ["um I think Hendricks is right about the payment thing, uh, honestly"])
        XCTAssertEqual(proposal, MarginTidyProposal(text: "I think Hendricks is right about the payment thing, honestly.", source: .onDeviceAI))
    }

    func testAModelReplyThatChangesThePersonFallsBackButKeepsTheRespelling() async {
        let proposer = MarginTidyProposer(model: { _, _, _ in "We think Hendricks is right about the payment thing, honestly." })
        let proposal = await proposer.proposal(
            marginId: "m1", transcript: "um I think Hendrix is right about the payment thing, uh, honestly", before: passage, after: after)
        // The piece keeps its filler-only tidy of the respelled words.
        XCTAssertEqual(proposal, MarginTidyProposal(text: "I think Hendricks is right about the payment thing honestly", source: .onDeviceAI))
    }

    func testARespellingAloneNeedsTheModelToHaveAnswered() async {
        let said = "I think Hendrix is right"
        let unchanged = MarginTidyProposer(model: { transcript, _, _ in transcript })
        let answered = await unchanged.proposal(marginId: "m1", transcript: said, before: passage)
        XCTAssertEqual(answered, MarginTidyProposal(text: "I think Hendricks is right", source: .onDeviceAI))

        struct Failure: Error {}
        let failing = MarginTidyProposer(model: { _, _, _ in throw Failure() })
        let none = await failing.proposal(marginId: "m1", transcript: said, before: passage)
        XCTAssertNil(none, "with no model answer and no fillers there is nothing to offer")
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var values: [String] { lock.withLock { list } }
        func add(_ value: String) { lock.withLock { list.append(value) } }
    }
}
