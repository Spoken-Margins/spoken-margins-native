import Foundation
import XCTest
import SessionKit

/// #4050: reading the rules block out of a reply from the listener's AI, as a table of neighbouring replies, and the
/// paste routes that send such a reply to the Rules screen.
final class AIRulesReplyTests: XCTestCase {
    private let block = """
    {"format": "spokenmargins.rules", "version": 1,
     "rules": [
      {"action": "skip", "words": ["crypto", "bitcoin*"], "show": "sub-1", "why": "You never finish these"},
      {"action": "more", "words": ["interview"], "collection": "Commute"}
     ],
     "worthSending": [{"link": "spokenmargins://margin?session=s1&margin=m1", "why": "Funny"}]}
    """

    private func rules(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> AIRulesReply.Content? {
        guard case .rules(let content) = AIRulesReply.read(text) else {
            XCTFail("expected rules, got \(AIRulesReply.read(text))", file: file, line: line)
            return nil
        }
        return content
    }

    private func refusal(_ text: String) -> String? {
        if case .refused(let message) = AIRulesReply.read(text) { return message }
        return nil
    }

    func testFencedBareAndProseWrappedBlocksAllRead() throws {
        for text in [
            "```json\n\(block)\n```",
            block,
            "Here are your rules:\n\n```\n\(block)\n```\n\nTap Copy on the block above, then Paste reply in Spoken Margins.",
            "Sure! \(block) Enjoy.",
            block.replacingOccurrences(of: "\n", with: "\r\n"),
        ] {
            let content = try XCTUnwrap(rules(text))
            XCTAssertEqual(content.rules.count, 2)
            XCTAssertEqual(content.rules[0], AIRuleDraft(action: "skip", words: ["crypto", "bitcoin*"], show: "sub-1", why: "You never finish these"))
            XCTAssertEqual(content.rules[1].collection, "Commute")
            XCTAssertEqual(content.worthSending, [AIWorthSendingPick(sessionId: "s1", marginId: "m1", why: "Funny")])
        }
    }

    func testTwoBlocksTakesTheFirstRulesBlock() throws {
        let other = #"{"format": "spokenmargins.rules", "version": 1, "rules": [{"action": "skip", "words": ["golf"]}]}"#
        let content = try XCTUnwrap(rules("```json\n\(other)\n```\nand\n```json\n\(block)\n```"))
        XCTAssertEqual(content.rules.map(\.words), [["golf"]])
    }

    func testEchoedTemplateIsSkippedForTheRealBlock() throws {
        let template = """
        {"format": "spokenmargins.rules", "version": 1, "rules": [{"action": "skip", "words": ["crypto"], "show": "SHOW ID FROM THIS FILE"}]}
        """
        let content = try XCTUnwrap(rules("You asked for this shape:\n```\n\(template)\n```\nHere's yours:\n```\n\(block)\n```"))
        XCTAssertEqual(content.rules.count, 2)
        XCTAssertEqual(refusal("```\n\(template)\n```"), AIRulesWords.noRules)
    }

    func testCurlyQuotesAroundTheJSONAreStraightened() throws {
        let curly = "“format”: “spokenmargins.rules”, “version”: 1, “rules”: [{“action”: “skip”, “words”: [“golf”]}]"
        let content = try XCTUnwrap(rules("{\(curly)}"))
        XCTAssertEqual(content.rules.first?.words, ["golf"])
    }

    func testAWhyHoldingCurlyQuotesSurvives() throws {
        let text = #"{"format": "spokenmargins.rules", "version": 1, "rules": [{"action": "skip", "words": ["golf"], "why": "You said “never golf”"}]}"#
        XCTAssertEqual(try XCTUnwrap(rules(text)).rules.first?.why, "You said “never golf”")
    }

    /// The audit on 661554f (suspected): a block whose keys came back curly and whose `why` quotes something in curly
    /// quotes too. Straightening every curly quote broke the `why`, and the block read as cut off.
    func testCurlyKeysAndACurlyQuoteInsideAWhyBothSurvive() throws {
        let curly = "{“format”: “spokenmargins.rules”, “version”: 1, “rules”: [{“action”: “skip”, “words”: [“golf”], “why”: “You said “never golf” twice”}]}"
        let content = try XCTUnwrap(rules(curly))
        XCTAssertEqual(content.rules.first?.words, ["golf"])
        XCTAssertEqual(content.rules.first?.why, "You said “never golf” twice")
    }

    func testTrailingCommaIsForgiven() throws {
        let text = #"{"format": "spokenmargins.rules", "version": 1, "rules": [{"action": "skip", "words": ["golf",],},],}"#
        XCTAssertEqual(try XCTUnwrap(rules(text)).rules.first?.words, ["golf"])
    }

    func testRefusals() {
        XCTAssertEqual(refusal(""), AIRulesWords.nothingCopied)
        XCTAssertEqual(refusal("   \n"), AIRulesWords.nothingCopied)
        XCTAssertEqual(refusal("Here's a nice chat with no block."), AIRulesWords.noRules)
        XCTAssertEqual(refusal(#"{"format": "spokenmargins.rules", "version": 2, "rules": [{"action": "skip", "words": ["a"]}]}"#), AIRulesWords.newerVersion)
        XCTAssertEqual(refusal(#"{"format": "spokenmargins.rules", "version": 1, "rules": []}"#), AIRulesWords.noRules)
        // Cut off mid-block: the object never closes.
        XCTAssertEqual(refusal("```json\n{\"format\": \"spokenmargins.rules\", \"version\": 1, \"rules\": [{\"action\": \"skip\", \"wor"), AIRulesWords.cutOff)
        // A block that holds the format but is not JSON even after the clean-up.
        XCTAssertEqual(refusal(#"{"format": "spokenmargins.rules", "version": 1, "rules": [{action: skip}]}"#), AIRulesWords.cutOff)
        let big = String(repeating: "a", count: AIRulesReply.maxBytes + 1)
        XCTAssertEqual(refusal(big), AIRulesWords.tooMuch)
    }

    func testTheReviewFilePastedBackIsNamed() throws {
        let file = ListeningReviewFile.make(ListeningReviewInput(now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(refusal(file.markdown), AIRulesWords.reviewFile)
        // A reply that only mentions the review format in prose is still read.
        let content = try XCTUnwrap(rules("I read your spokenmargins.review file.\n\(block)"))
        XCTAssertEqual(content.rules.count, 2)
    }

    /// The JSON block copied from View ›, without the instructions around it, which never name the rules format.
    func testTheReviewFilesJSONPastedAloneIsNamedOnEveryRoute() throws {
        let file = ListeningReviewFile.make(ListeningReviewInput(now: Date(timeIntervalSince1970: 1_800_000_000)))
        // The last fenced block; the first is the rules template inside the instructions.
        let opening = try XCTUnwrap(file.markdown.range(of: "```json\n", options: .backwards))
        let closing = try XCTUnwrap(file.markdown.range(of: "\n```", range: opening.upperBound..<file.markdown.endIndex))
        let json = String(file.markdown[opening.upperBound..<closing.lowerBound])
        XCTAssertTrue(json.contains(ListeningReviewFile.format))
        XCTAssertFalse(json.contains(AIRulesReply.format))
        XCTAssertEqual(refusal(json), AIRulesWords.reviewFile)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(json), .aiRules)
        for surface in [ClipboardLinkOffer.Surface.rules, .yourAI, .card] {
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: json, surface: surface), .aiRules(json), "\(surface)")
        }
    }

    func testOddRulesAreKeptAsWrittenForTheCheck() throws {
        let text = #"""
        {"format": "spokenmargins.rules", "version": 1, "rules": [
          {"action": "louder", "words": ["golf"]},
          {"action": "skip", "words": []},
          {"action": "skip", "words": "golf, tennis"},
          {"action": "skip", "words": ["golf"], "show": "a", "collection": "B"},
          "not a rule",
          {"action": "skip", "words": ["golf"], "why": "\#(String(repeating: "w", count: 500))"}
        ]}
        """#
        let content = try XCTUnwrap(rules(text))
        XCTAssertEqual(content.rules.count, 5)
        XCTAssertEqual(content.rules[0].action, "louder")
        XCTAssertEqual(content.rules[1].words, [])
        XCTAssertEqual(content.rules[2].words, ["golf", " tennis"])
        XCTAssertEqual(content.rules[3].show, "a")
        XCTAssertEqual(content.rules[3].collection, "B")
        XCTAssertEqual(content.rules[4].why?.count, AIRulesReply.maxWhyCharacters)
    }

    func testWorthSendingKeepsOnlyMarginLinks() throws {
        let text = #"""
        {"format": "spokenmargins.rules", "version": 1, "rules": [], "worthSending": [
          {"link": "https://example.com/x"},
          {"link": "spokenmargins://margin?session=s1&margin=m1"},
          {"link": "spokenmargins://margin?session=s1&margin=m1"},
          {"why": "no link"}
        ]}
        """#
        let content = try XCTUnwrap(rules(text))
        XCTAssertEqual(content.worthSending, [AIWorthSendingPick(sessionId: "s1", marginId: "m1")])
    }

    // MARK: Paste routes

    func testPasteRoutesClassifyARulesReplyBeforeALinkList() {
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("```\n\(block)\n```"), .aiRules)
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: block, surface: .yourAI), .aiRules(block))
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: block, surface: .card), .aiRules(block))
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: block, surface: .rules), .aiRules(block))
        // Prose that names the format without the key is not a rules reply.
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("I like spokenmargins.rules a lot"), .notALinkList)
    }

    func testTheRulesSurfaceTakesRulesOnly() {
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: "", surface: .rules).message(on: .rules), AIRulesWords.nothingCopied)
        // Anything else goes to the rules reader, which says why it holds no rules.
        let list = #"{"schemaVersion": "spoken-margins.link-list.v1", "entries": [{"url": "https://example.com/a"}]}"#
        for text in ["https://example.com/a", "just words", list] {
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: text, surface: .rules), .aiRules(text))
            XCTAssertEqual(refusal(text), AIRulesWords.noRules)
        }
        XCTAssertEqual(ClipboardLinkOffer.readReply("plain", surface: .rules), .refused(AIRulesWords.noRules))
    }

    func testLinkListRoutesAreUnchanged() {
        let list = #"{"schemaVersion": "spoken-margins.link-list.v1", "entries": [{"url": "https://example.com/a"}]}"#
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(list), .mightBeLinkList)
        XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: list, surface: .yourAI), .linkList(list))
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(AssistantSetupPrompt.make(date: Date(), notes: "", quickFolderName: nil)), .assistantPrompt)
    }

    func testChooseAFileReadsARulesReply() {
        guard case .aiRules(let content) = YourAIWords.readFile(Data("Reply:\n```\n\(block)\n```".utf8)) else {
            return XCTFail("expected rules")
        }
        XCTAssertEqual(content.rules.count, 2)
        XCTAssertEqual(YourAIWords.readFile(Data(#"{"format": "spokenmargins.rules", "version": 2, "rules": []}"#.utf8)), .refused(AIRulesWords.newerVersion))
    }
}
