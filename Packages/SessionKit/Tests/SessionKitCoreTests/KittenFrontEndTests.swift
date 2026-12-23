import Foundation
import XCTest
@testable import SessionKitSpeechFrontEnd
import SessionKitTestInputs

/// The Swift front end for the bundled Kitten voice must say exactly what the Python reference
/// (`research/C2/frontend`) says: same normalized text, same phonemes, same Kitten ids. The vectors
/// are the reference's own output; the lexicon and weights are the files the app bundles.
final class KittenFrontEndTests: XCTestCase {
    /// A file of the bundled voice (`voiceAssets`); the test skips, naming it, when the package is checked out alone.
    private func resource(_ name: String) throws -> URL { try TestInputs.url(.voiceAssets, name) }

    private func frontEnd() throws -> KittenFrontEnd {
        try KittenFrontEnd(
            lexiconURL: resource("lexicon.tsv"),
            g2pWeightsURL: resource("g2p_weights.bin"),
            g2pManifestURL: resource("g2p_weights.json")
        )
    }

    private func json(_ name: String) throws -> [String: Any] {
        let url = try TestInputs.url(.research, "C2/frontend/" + name)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testEverySentenceVectorReproducesNormalizedTextPhonemesAndIds() throws {
        let frontEnd = try frontEnd()
        let vectors = try json("test_vectors.json")
        let sentences = try XCTUnwrap(vectors["sentences"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(sentences.count, 16)
        for vector in sentences {
            let text = try XCTUnwrap(vector["text"] as? String)
            XCTAssertEqual(SpeechNormalizer.normalize(text), vector["normalized"] as? String, "normalize: \(text)")
            XCTAssertEqual(frontEnd.phonemize(text), vector["phonemes"] as? String, "phonemes: \(text)")
            XCTAssertEqual(frontEnd.inputIDs(for: text).map(Int.init), vector["kitten_ids"] as? [Int], "ids: \(text)")
        }
    }

    func testWordVectorsAndFunctionWords() throws {
        let frontEnd = try frontEnd()
        let vectors = try json("test_vectors.json")
        let words = try XCTUnwrap(vectors["words"] as? [String: String])
        XCTAssertFalse(words.isEmpty)
        for (word, phonemes) in words { XCTAssertEqual(frontEnd.word(word), phonemes, word) }
        let function = try XCTUnwrap(vectors["function_words"] as? [String: String])
        XCTAssertEqual(function, FrontEndTables.functionWords)
    }

    /// Words by the path that pronounces them (dictionary, compound, neural net, spelled), and
    /// generated normalizer inputs, all from the reference's output.
    func testSeededWordsAndNormalizerInputsMatchTheReference() throws {
        let frontEnd = try frontEnd()
        let extra = try json("test_extra_vectors.json")
        let words = try XCTUnwrap(extra["words"] as? [String: String])
        XCTAssertGreaterThan(words.count, 400)
        for (word, phonemes) in words { XCTAssertEqual(frontEnd.word(word), phonemes, word) }
        let inputs = try XCTUnwrap(extra["normalized"] as? [String: String])
        XCTAssertGreaterThan(inputs.count, 200)
        for (text, normalized) in inputs { XCTAssertEqual(SpeechNormalizer.normalize(text), normalized, text) }
    }

    /// Money with a decimal or an abbreviated scale, a name and a year in parentheses, and an abbreviation that ends a
    /// sentence: the hand-written table of neighbouring inputs (`normalizer_table.json`), as the reference reads it.
    func testNormalizerTableMatchesTheReference() throws {
        let table = try json("test_normalizer_vectors.json")
        let vectors = try XCTUnwrap(table["normalized"] as? [String: String])
        XCTAssertGreaterThanOrEqual(vectors.count, 60)
        for (text, normalized) in vectors.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(SpeechNormalizer.normalize(text), normalized, text)
        }
    }

    /// Kokoro reads numbers misaki's way, through the same money, parenthesis and full-stop rules.
    func testKokoroNumberReadingKeepsTheMoneyParenthesisAndFullStopRules() {
        let cases = [
            "The deal was worth $1.5bn last year.": "The deal was worth one point five billion dollars last year.",
            "$4.125": "four point one two five dollars",
            "$5-10m": "five to ten million dollars",
            "The plan (Vision 2030) aims high.": "The plan, Vision twenty thirty, aims high.",
            "as shown (Smith et al., 2020).": "as shown.",
            "as shown (Smith 2020; Jones 2021).": "as shown.",
            "We met at 9 a.m. Then we left.": "We met at nine A M. Then we left.",
            "She moved to the U.S. Last year she left.": "She moved to the U S. Last year she left.",
        ]
        for (text, spoken) in cases { XCTAssertEqual(SpeechNormalizer.normalize(text, numbers: .misaki), spoken, text) }
    }

    func testLexiconFindsFirstMiddleLastAndMissingWords() throws {
        let lexiconURL = try resource("lexicon.tsv")
        let lexicon = try PronunciationLexicon(contentsOf: lexiconURL)
        let lines = try String(contentsOf: lexiconURL, encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: "\t", maxSplits: 1).map(String.init) }
        XCTAssertGreaterThan(lines.count, 100_000)
        for index in [0, 1, lines.count / 2, lines.count - 2, lines.count - 1] {
            XCTAssertEqual(lexicon.pronunciation(of: lines[index][0]), lines[index][1], lines[index][0])
        }
        XCTAssertNil(lexicon.pronunciation(of: ""))
        XCTAssertNil(lexicon.pronunciation(of: "zzzzzzzzzzzz"))
        XCTAssertNil(lexicon.pronunciation(of: "\u{0}"))
        XCTAssertNil(lexicon.pronunciation(of: "~~~"))
    }

    /// Identifiers read digit by digit past 18 digits, where a quantity can't be said usefully.
    func testHugeNumbersAreReadDigitByDigit() {
        XCTAssertEqual(SpeechNormalizer.normalize("ID 123456789012345678901."), "ID one two three four five six seven eight nine zero one two three four five six seven eight nine zero one.")
        XCTAssertEqual(SpeechNormalizer.normalize("the 100th"), "the one hundredth")
    }

    func testInputIDsFrameThePhonemesWithPadAndEllipsis() throws {
        let ids = try frontEnd().inputIDs(for: "Hello.")
        XCTAssertEqual(ids.first, 0)
        XCTAssertEqual(Array(ids.suffix(2)), [10, 0])
        XCTAssertGreaterThan(ids.count, 4)
    }

    /// A chunk the chunker cut at a comma or a space reaches Kitten with no closing mark, and the model then speaks
    /// into the tail the renderer cuts, so the last syllable was lost on the owner's phone (#5538). Such a chunk is
    /// closed with a comma; one that already ends on a pause keeps exactly the ids it had.
    func testAChunkEndingOnABareWordIsClosedWithACommaAndOthersAreUnchanged() throws {
        let frontEnd = try frontEnd()
        let comma: [Int64] = [16, 3, 10, 0]
        let closed = [
            "The researchers handed the results back and asked them,",
            "the panel concluded that the problem was technological",
            "The cat sat on the mat",
            "The cat sat on the mat   ",
            "The cat sat on the mat,\n",
            "she called it \"technological\"",
            "Café au lait",
        ]
        for text in closed {
            let ids = frontEnd.inputIDs(for: text)
            let chunk = frontEnd.chunkInputIDs(for: text)
            XCTAssertEqual(chunk, Array(ids.dropLast(2)) + comma, "closed: \(text)")
        }
        let unchanged = [
            "The cat sat on the mat.", "Is it ready?", "Stop!", "First this; then that;", "Note:",
            "He said \"let's just fix it.\"", "And then\u{2014}", "and so on\u{2026}", "PBS aired it at 9:05.", "",
        ]
        for text in unchanged {
            XCTAssertEqual(frontEnd.chunkInputIDs(for: text), frontEnd.inputIDs(for: text), "unchanged: \(text)")
        }
        let vectors = try json("test_vectors.json")
        for vector in try XCTUnwrap(vectors["sentences"] as? [[String: Any]]) {
            let text = try XCTUnwrap(vector["text"] as? String)
            XCTAssertEqual(frontEnd.chunkInputIDs(for: text).map(Int.init), vector["kitten_ids"] as? [Int], "vector: \(text)")
        }
    }
}
