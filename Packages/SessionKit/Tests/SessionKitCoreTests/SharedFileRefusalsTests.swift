import Foundation
import XCTest
@testable import SessionKit

/// #6477: a text file the share can't read is kept by the share's walk like a PDF over 50 MB (#6446). The walk goes on,
/// so a link or a readable attachment elsewhere in the share still wins, and the file's own sentence is said only when
/// nothing else was usable, never the generic "could not read this share".
final class SharedFileRefusalsTests: XCTestCase {
    private struct OtherFailure: Error {}

    /// The share walk's rule, as the extension applies it to each candidate's failure (`keepingFailure`): a kept refusal
    /// becomes "nothing here" and the walk goes on; any other failure ends the share. Returns what the share says or sends.
    private func walk(_ outcomes: [Result<String?, Error>]) -> String {
        let refusals = ShareFailureLog()
        for outcome in outcomes {
            switch outcome {
            case .success(let found?): return found
            case .success(nil): continue
            case .failure(let error):
                if refusals.carriesOn(after: error) { continue }
                return "ended: \(error)"
            }
        }
        return refusals.refusal?.localizedDescription ?? "generic"
    }

    /// A UTF-16 CJK file without a BOM, the real input the issue names: the decoder refuses it rather than garble it.
    private func unreadableTextRefusal(named name: String) throws -> PlainTextFileRefusal {
        var data = Data()
        for unit in "日本語のテキストファイルです。".utf16 {
            data.append(UInt8(unit & 0xFF))
            data.append(UInt8(unit >> 8))
        }
        XCTAssertNil(PlainTextFileDecoding.decode(data))
        return PlainTextFileRefusal(.unreadable, fileName: name)
    }

    func testAnUnreadableTextFileAloneSaysItsOwnSentence() throws {
        let refusal = try unreadableTextRefusal(named: "notes.txt")
        let said = walk([.failure(refusal), .success(nil)])
        XCTAssertEqual(said, refusal.errorDescription)
        XCTAssertTrue(said.contains("UTF-8"), said)
        XCTAssertFalse(said.contains("could not read this share"), said)
    }

    func testALinkOrReadableAttachmentElsewhereInTheShareStillWins() throws {
        let refusal = try unreadableTextRefusal(named: "notes.txt")
        XCTAssertEqual(walk([.failure(refusal), .success("https://example.com/notes")]), "https://example.com/notes")
        XCTAssertEqual(walk([.success(nil), .failure(refusal), .success("readable.md")]), "readable.md")
    }

    func testATextFileOverTheShareLimitIsKeptToo() {
        let refusal = PlainTextFileRefusal(.tooLargeToShare(megabytes: 10), fileName: "big.txt")
        XCTAssertEqual(walk([.failure(refusal)]), refusal.errorDescription)
        XCTAssertEqual(walk([.failure(refusal), .success("page")]), "page")
    }

    func testTheFirstRefusalMetIsTheOneSaid() throws {
        let text = try unreadableTextRefusal(named: "notes.txt")
        let pdf = SharedPDFTooLarge(fileName: "Thesis.pdf")
        XCTAssertEqual(walk([.failure(text), .failure(pdf)]), text.errorDescription)
        XCTAssertEqual(walk([.failure(pdf), .failure(text)]), pdf.errorDescription)
    }

    func testAPDFOverTheLimitIsStillKept() {
        let pdf = SharedPDFTooLarge(fileName: "Thesis.pdf")
        XCTAssertEqual(walk([.failure(pdf), .success("https://example.com/thesis.pdf")]), "https://example.com/thesis.pdf")
        XCTAssertEqual(walk([.failure(pdf)]), pdf.errorDescription)
    }

    func testAnyOtherFailureStillEndsTheShareAndIsNotKept() {
        XCTAssertFalse(ShareFailureLog.isKept(OtherFailure()))
        XCTAssertTrue(walk([.failure(OtherFailure()), .success("link")]).hasPrefix("ended:"))
        XCTAssertEqual(walk([.success(nil)]), "generic")
    }
}
