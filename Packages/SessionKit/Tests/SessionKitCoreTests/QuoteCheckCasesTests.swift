import Foundation
import SessionKit
import SessionKitSharing
import SessionKitTestInputs
import XCTest

/// The app's side of the stop quote table (#6472). `Contracts/fixtures/quote-check/cases.json` is also run against
/// `Contracts/tools/quote_check.py`, the script an AI can run before sending stops (`scripts/tests/test_quote_check.py`).
/// This reads each quote as a pasted stop reply and places it with `StopLayerPlan`, as the app does, so a change to the resolver that
/// moves a row fails here, and the script is brought along with it.
final class QuoteCheckCasesTests: XCTestCase {
    private struct Table: Decodable {
        struct Case: Decodable {
            var name: String
            var text: String
            var quote: String
            var expect: String
        }
        var cases: [Case]
    }

    func testEveryCaseInTheSharedTablePlacesAsTheScriptSays() throws {
        let data = try Data(contentsOf: TestInputs.url(.contracts, "fixtures/quote-check/cases.json"))
        let table = try JSONDecoder().decode(Table.self, from: data)
        XCTAssertGreaterThanOrEqual(table.cases.count, 15)
        for row in table.cases {
            XCTAssertEqual(try Self.outcome(of: row.quote, in: row.text), row.expect, row.name)
        }
    }

    /// The quote as a pasted stop reply carries it: read by `LinkListFile` (which trims, cuts and drops short quotes),
    /// then placed by `StopLayerPlan`, as the Find the good parts sheet does.
    private static func outcome(of quote: String, in text: String) throws -> String {
        let reply: [String: Any] = [
            "schemaVersion": LinkListFile.schemaVersion,
            "by": "Claude",
            "entries": [["title": "The article", "stops": [["quote": quote, "note": "Why"]]]],
        ]
        let json = try JSONSerialization.data(withJSONObject: reply)
        guard case .linkList(let list) = LinkListFile.recognize(json),
              let entry = list.stopReply?.entries.first else {
            XCTFail("the reply must read as a stop reply")
            return "unread"
        }
        if let stop = entry.stops.first {
            return word(for: StopLayerPlan.placement(StopLayerPlan.place([stop], in: text)[0]))
        }
        return entry.dropped.first?.reason == StopLayerReply.shortWordsReason ? "too short" : "not found"
    }

    /// Every prompt that asks for stops carries the checker's line, once (a crash course always does); a prompt with no
    /// stops never does. The line names the file the table above is run against, at the address it has on `main`.
    func testThePromptsThatAskForStopsNameTheChecker() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let english = Locale(identifier: "en_US")
        let jobs: [AssistantSetupPrompt.Job] = [
            .dailyBrief(notes: nil, quickFolderName: nil),
            .crashCourse(topic: "Soil", level: .newToIt, pace: .allAtOnce, quickFolderName: nil),
            .friend(name: "Sam", interests: "birds", time: .commute),
        ]
        for job in jobs {
            let on = AssistantSetupPrompt.make(job: job, date: date, locale: english, timeZone: utc, offersStops: true)
            let off = AssistantSetupPrompt.make(job: job, date: date, locale: english, timeZone: utc, offersStops: false)
            XCTAssertEqual(on.components(separatedBy: GoodPartsPrompt.quoteCheckLine).count, 2, "\(job) with stops")
            // A crash course asks for stops with the switch off too (#5872, Design Default 7), so it keeps the line.
            if case .crashCourse = job {
                XCTAssertEqual(off.components(separatedBy: GoodPartsPrompt.quoteCheckLine).count, 2, "\(job) always has stops")
            } else {
                XCTAssertFalse(off.contains(GoodPartsPrompt.quoteCheckerURL), "\(job) without stops")
            }
            guard case .linkList = LinkListText.find(in: on) else { XCTFail("\(job): the example block stays readable"); continue }
            let line = try XCTUnwrap(on.range(of: GoodPartsPrompt.quoteCheckLine), "\(job)")
            let fenceEnd = try XCTUnwrap(on.range(of: "```", options: .backwards), "\(job)")
            XCTAssertGreaterThan(line.lowerBound, fenceEnd.upperBound, "\(job): the line sits after the example block")
        }
        let goodParts = GoodPartsPrompt.make(title: "A long review", source: .link("https://example.org/review"))
        XCTAssertEqual(goodParts.components(separatedBy: GoodPartsPrompt.quoteCheckLine).count, 2)

        let prefix = "https://raw.githubusercontent.com/Spoken-Margins/spoken-margins-native/main/"
        XCTAssertTrue(GoodPartsPrompt.quoteCheckerURL.hasPrefix(prefix))
        let relative = String(GoodPartsPrompt.quoteCheckerURL.dropFirst(prefix.count))
        XCTAssertEqual(relative, "Contracts/tools/quote_check.py")
        let checker = try TestInputs.url(.contracts, "tools/quote_check.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: checker.path), relative)
    }

    private static func word(for placement: StopLayerPlan.Placement) -> String {
        switch placement {
        case .placed: "found"
        // Only an audio item is placed by time, and every row here is text: name it so a row that lands here fails
        // with a readable mismatch instead of passing as "found".
        case .placedAt: "placed by time"
        case .ambiguous: "ambiguous"
        case .notFound, .pending: "not found"
        }
    }
}
