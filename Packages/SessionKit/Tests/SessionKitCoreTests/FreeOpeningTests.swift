import Foundation
import XCTest
@testable import SessionKit

/// #7148: a web page that gave only its free opening is marked, said so, and said aloud at its end, without changing
/// the article's text, its plan identity or where the listener is.
final class FreeOpeningTests: XCTestCase {
    private let address = "https://coastwise.com/p/harbor"

    private func engine() -> (InMemorySessionRepository, SessionEngine) {
        let store = InMemorySessionRepository()
        return (store, SessionEngine(
            profile: .init(id: "import", displayName: "Import", capabilities: ["sync": ["canonical_persistence"]]),
            repository: store))
    }

    private func page(_ sentences: Int, cut: Bool?, url: String? = nil) -> BrowserTextHandoff {
        BrowserTextHandoff(
            captureMode: .readablePage,
            source: BrowserTextSource(url: url ?? address, title: "Why the harbor towns came back"),
            text: (0..<sentences).map { "Sentence \($0) says something about the harbor." }.joined(separator: " "),
            openingOnly: cut)
    }

    private func items(_ store: InMemorySessionRepository) throws -> [Item] {
        try store.listItems(includeDeleted: false)
    }

    func testTheMarkIsStoredAndAnOldRecordDecodesWithoutIt() throws {
        let (_, engine) = engine()
        let item = try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: true)).item
        XCTAssertEqual(item.openingOnly, true)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        record["openingOnly"] = nil
        let old = try JSONDecoder().decode(Item.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertNil(old.openingOnly)
    }

    func testAddingACutPageAgainNeverMakesASecondOpening() throws {
        for (name, first, second, expected) in [
            ("same words", page(4, cut: true), page(4, cut: true), [true] as [Bool?]),
            ("slightly different words", page(4, cut: true), page(5, cut: true), [true]),
            ("an unchecked item of about the same length is this opening", page(4, cut: nil), page(4, cut: true), [true]),
            ("an unchecked item much longer is left alone", page(12, cut: nil), page(4, cut: true), [nil]),
            ("the whole article is here", page(12, cut: false), page(4, cut: true), [false]),
            ("the same page at another spelling of its address", page(4, cut: true),
             page(5, cut: true, url: "http://www.coastwise.com/p/harbor/?utm_source=x"), [true])
        ] {
            let (store, engine) = engine()
            _ = try engine.importBrowserTextInBackgroundWithOutcome(first)
            _ = try engine.importBrowserTextInBackgroundWithOutcome(second)
            XCTAssertEqual(try items(store).map(\.openingOnly), expected, name)
        }
    }

    func testAnItemWithARecordedFileLetsGoOfItWhenItIsMarkedCut() throws {
        for (name, first) in [("never checked", nil), ("checked before", false)] as [(String, Bool?)] {
            let (store, engine) = engine()
            var item = try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: first)).item
            item.media = ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///tmp/narration.m4a")
            try store.saveItem(item)
            let again = try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: true)).item
            XCTAssertEqual(again.id, item.id, name)
            XCTAssertEqual(again.openingOnly, true, name)
            XCTAssertNil(again.media, name)
            XCTAssertTrue(ItemPlaybackText.text(item: again, map: nil, listenable: nil).hasSuffix(FreeOpening.spokenEnding), name)
        }
    }

    func testTheWholeArticleIsItsOwnItemAndFound() throws {
        let (store, engine) = engine()
        let opening = try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: true)).item
        let whole = try engine.importBrowserTextInBackgroundWithOutcome(page(12, cut: false)).item
        XCTAssertNotEqual(opening.id, whole.id)
        func copy(_ item: Item) -> FreeOpening.Copy {
            .init(id: item.id, openingOnly: item.openingOnly, characterCount: item.textCharacterCount,
                  addresses: .init(reference: item.externalReference, sourceURL: item.sourceURL))
        }
        let copies = try items(store).map(copy)
        XCTAssertEqual(FreeOpening.wholeArticle(for: copy(opening), in: copies)?.id, whole.id)
        XCTAssertNil(FreeOpening.wholeArticle(for: copy(whole), in: copies))
        XCTAssertEqual(FreeOpening.opening(completedBy: copy(whole), in: copies)?.id, opening.id)
    }

    func testAWholeArticleWithARecordingStillCounts() throws {
        let opening = Item(id: "o", title: "T", mediaType: "text", text: String(repeating: "a", count: 100),
                           externalReference: address, status: "ready")
        var row = LibraryItemRow(id: "o", title: "T", status: "ready", canDelete: true, sourceReference: address)
        row.openingMark = true
        var whole = LibraryItemRow(id: "w", title: "T", status: "ready", canDelete: true, sourceReference: address)
        whole.openingMark = false
        row.openingLength = opening.textCharacterCount
        whole.openingLength = 1_000
        // A row with its own recording carries no text count for the Library, only the opening's length.
        XCTAssertNil(whole.textCharacterCount)
        XCTAssertEqual(FreeOpening.wholeArticle(for: .init(row), in: [.init(whole)])?.id, "w")
    }

    func testACutArticleMakesNoRecordedFile() {
        let profile = RuntimeCapabilityProfile(
            id: "p", displayName: "P", capabilities: ["playback": ["prerendered_audio"]])
        var item = Item(id: "i", title: "T", mediaType: "text", text: "One.", externalReference: nil, status: "ready")
        XCTAssertTrue(SessionEngine.shouldPrepareGeneratedTextAudio(for: item, profile: profile))
        item.openingOnly = true
        XCTAssertFalse(SessionEngine.shouldPrepareGeneratedTextAudio(for: item, profile: profile))
    }

    func testTheMarkChangesOnlyOnEvidence() throws {
        for (second, expected) in [(nil, true), (false, false)] as [(Bool?, Bool)] {
            let (_, engine) = engine()
            _ = try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: true)).item
            XCTAssertEqual(try engine.importBrowserTextInBackgroundWithOutcome(page(4, cut: second)).item.openingOnly, expected)
        }
    }

    func testAFeedBodyIsMarkedFromItsReadMoreLink() {
        let post = "https://x.substack.com/p/a"
        XCTAssertEqual(FreeOpening.feedBodyWithoutReadMore("One. Two. [Read more](\(post))", postAddress: post), "One. Two.")
        XCTAssertNil(FreeOpening.feedBodyWithoutReadMore("One. [Read more](https://x.substack.com/p/b)", postAddress: post))
        XCTAssertNil(FreeOpening.feedBodyWithoutReadMore("[Read more](\(post)) Two.", postAddress: post))
        XCTAssertNil(FreeOpening.feedBodyWithoutReadMore("One. Two.", postAddress: post))
    }

    func testTheSheetOpensThePageInSafariNotTheSitesApp() {
        XCTAssertEqual(FreeOpening.safariAddress("https://www.noahpinion.blog/p/a")?.absoluteString,
                       "https://www.noahpinion.blog/p/a#skip_deep_link")
        XCTAssertEqual(FreeOpening.safariAddress("https://www.404media.co/story/")?.absoluteString, "https://www.404media.co/story/")
        XCTAssertNil(FreeOpening.safariAddress("note://x"))
        XCTAssertEqual(FreeOpening.siteName(of: "https://www.404media.co/story/"), "404media.co")
    }

    func testTheBannerWords() {
        let added = AddedToLibraryConfirmation(title: "A", nowPlayingIsEmpty: false, opening: .added)
        XCTAssertEqual(added.message, FreeOpening.addedMessage)
        XCTAssertEqual(added.nextStep, .getTheRest)
        XCTAssertEqual(AddedToLibraryConfirmation(title: "A", nowPlayingIsEmpty: true, opening: .wholeArrived).nextStep, .playNow)
    }

    func testTheClosingPartIsSpokenOnceAndPlannedOutsideTheArticle() throws {
        let article = "One sentence here. Another sentence follows it.\n\nA last one."
        var item = Item(id: "i", title: "T", mediaType: "text", text: article, externalReference: nil, status: "ready")
        XCTAssertEqual(ItemPlaybackText.text(item: item, map: nil, listenable: nil), article)
        item.openingOnly = true
        let spoken = ItemPlaybackText.text(item: item, map: nil, listenable: nil)
        let projected = SpeechTextNormalizer.normalize(spoken)
        let plain = NarrationChunkPlanner.spokenPlan(
            spokenText: SpeechTextNormalizer.normalize(article), articleText: article, articleSpokenStart: 0)
        let plan = NarrationChunkPlanner.spokenPlan(spokenText: projected, articleText: article, articleSpokenStart: 0)
        XCTAssertNotNil(plain.articleIdentity)
        XCTAssertEqual(plan.articleIdentity, plain.articleIdentity)
        XCTAssertEqual(plan.chunks.dropLast().map(\.text), plain.chunks.map(\.text))
        XCTAssertEqual(plan.chunks.last?.text, FreeOpening.spokenEnding)
        XCTAssertNil(plan.chunks.last?.articleIndex)
        XCTAssertEqual(plan.chunks.filter { $0.text.contains("free opening") }.count, 1)
    }

    func testThePlaceStaysOnTheLastSentenceWhileTheClosingPartIsSaid() throws {
        let article = "One sentence here. Another sentence follows it. A last one."
        let (engine, audio) = try playingEngine(article: article, cut: true)
        audio.currentOffset = article.count + 20
        _ = try engine.pause()
        let session = try XCTUnwrap(engine.currentSession)
        XCTAssertLessThan(session.position.charOffset, article.count)
        XCTAssertGreaterThanOrEqual(session.position.charOffset, article.count - "A last one.".count)
        XCTAssertLessThan(session.completionPercent, 100)
    }

    private func playingEngine(article: String, cut: Bool) throws -> (SessionEngine, PlacedSpeechClient) {
        var item = Item(id: "item-cut", title: "Cut", mediaType: "text", text: article, externalReference: nil, status: "ready")
        item.openingOnly = cut
        let audio = PlacedSpeechClient()
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone-tablet-online", displayName: "Phone/Tablet Online",
                capabilities: ["sync": ["canonical_persistence"], "playback": ["realtime_tts"], "timeline": ["chapter_timing"]]),
            repository: InMemorySessionRepository(items: [item.id: item]),
            audio: audio)
        _ = try engine.startSession(itemId: item.id)
        return (engine, audio)
    }
}

private final class PlacedSpeechClient: AudioPlaybackClient {
    var currentOffset: Int?

    func prepareSpeechText(_ text: String) throws -> String { text }
    func play(targetId: String) throws { currentOffset = 0 }
    func play(targetId: String, from charOffset: Int) throws { currentOffset = charOffset }
    func pause() throws {}

    func currentPlaybackPosition() -> PlaybackPosition? {
        currentOffset.map { PlaybackPosition(targetId: "target", textStart: $0, textEnd: $0 + 1, anchorConfidence: .textRange) }
    }
}
