import Foundation
import XCTest
@testable import SessionKit

/// A quote link's notes on the player (#6376 Design "Screens", #6505 item 5): the diamonds, the "Link note" rows, the band
/// while finding, and the silent card when the playhead reaches one, before and after Keep. The kept notes are the real
/// records Keep stores (`QuoteLinkStops.records`).
final class QuoteLinkNotesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let identity = SharedItemIdentity(itemType: .podcast, canonicalURL: "https://a.example/ep.mp3", title: "Episode")
    private let quote = "We started out with a very small team and a much bigger idea than any of us could hold"

    private func link(_ fragment: String) throws -> QuoteLink {
        switch QuoteLink.parse(fragment: fragment) {
        case .success(let link): return link
        case .failure(let refusal): throw refusal
        }
    }

    /// Three stops: the quote with a note at 23:10, a note at 31:05, a note with no place.
    private func threeStops() throws -> QuoteLink {
        let encoded = quote.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&by=Claude&at=23:10&quote=\(encoded)&note=Why%20it%20matters"
            + "&at2=31:05&note2=The%20counterpoint&note3=Unplaced")
    }

    private func kept(_ link: QuoteLink, first: QuoteLinkStops.Place) -> (ImportedCommentaryLayer, [ImportedCommentaryInterjection]) {
        let made = QuoteLinkStops.records(link: link, itemId: "item-1", identity: identity, first: first, layerId: "Q", now: now)
        return (made.layer, made.stops)
    }

    // MARK: Before Keep

    func testBeforeKeepTheCueFollowsTheCardAndTheOthersSitAtTheirAt() throws {
        let link = try threeStops()
        XCTAssertEqual(link.stops.count, 3, "the fixture parses as three stops")
        let finding = QuoteLinkNotes.arriving(link: link, finding: .finding, estimateMs: 1_390_000)
        XCTAssertEqual(finding.map(\.timeMs), [1_390_000, 1_865_000, nil])
        XCTAssertEqual(finding.map(\.isCue), [true, false, false])
        XCTAssertEqual(finding.map(\.heard), [false, false, false])
        XCTAssertEqual(finding.map(\.id), ["quote-link-note-1", "quote-link-note-2", "quote-link-note-3"])

        let found = QuoteLinkNotes.arriving(link: link, finding: .found(startMs: 1_492_000), estimateMs: 1_390_000)
        XCTAssertEqual(found[0].timeMs, 1_492_000, "the cue moves to the heard start")
        XCTAssertTrue(found[0].heard)

        let about = QuoteLinkNotes.arriving(link: link, finding: .aboutHere(atMs: 1_390_000), estimateMs: 1_390_000)
        XCTAssertEqual(about[0].timeMs, 1_390_000)
        XCTAssertFalse(about[0].heard)
    }

    func testAKeptLinksCardKeepsOnlyItsCueSoNothingIsListedTwice() throws {
        let notes = QuoteLinkNotes.arriving(link: try threeStops(), finding: .finding, estimateMs: 0, isKept: true)
        XCTAssertEqual(notes.map(\.number), [1])
        XCTAssertFalse(notes[0].isListed)
    }

    /// Right after Keep the card still shows its cue and the kept layer holds stop 1 too: one diamond, and play-through
    /// never raises a card for the note the card already shows. Another link's stop 1 elsewhere stays.
    func testTheKeptCueIsNotDrawnTwiceBesideTheCard() {
        typealias Note = QuoteLinkNotes.Note
        let cue = Note(id: QuoteLinkNotes.arrivingId(1), number: 1, note: "Why", quote: nil, timeMs: 100_000, heard: true,
                       isCue: true, isListed: false)
        let keptCue = Note(id: "k1", number: 1, note: "Why", quote: nil, timeMs: 100_400, heard: true)
        let keptTwo = Note(id: "k2", number: 2, note: "Then", quote: nil, timeMs: 300_000, heard: false)
        let otherLinksFirst = Note(id: "o1", number: 1, note: "Else", quote: nil, timeMs: 900_000, heard: false)
        let combined = QuoteLinkNotes.combined(arriving: [cue], kept: [otherLinksFirst, keptTwo, keptCue])
        XCTAssertEqual(combined.map(\.id), [cue.id, "k2", "o1"])
        XCTAssertEqual(QuoteLinkNotes.combined(arriving: [], kept: [keptTwo, keptCue]).map(\.id), ["k1", "k2"])
    }

    func testACueWithNoNoteIsDrawnButNotListed() throws {
        let encoded = quote.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let link = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&quote=\(encoded)&at2=31:05&note2=Later")
        let notes = QuoteLinkNotes.arriving(link: link, finding: .finding, estimateMs: 60_000)
        XCTAssertEqual(notes.map(\.isListed), [false, true])
        XCTAssertEqual(QuoteLinkNotes.barMarks(notes).count, 2)
    }

    // MARK: After Keep

    func testKeptNotesReadBackFromTheStoredStops() throws {
        let (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        XCTAssertTrue(QuoteLinkNotes.isLinkNoteLayer(layer))
        let notes = QuoteLinkNotes.partition(layers: [layer], records: ["Q": stops]).linkNotes
        XCTAssertEqual(notes.map(\.number), [1, 2, 3])
        XCTAssertEqual(notes.map(\.timeMs), [1_492_000, 1_865_000, nil])
        XCTAssertEqual(notes.map(\.heard), [true, false, false])
        XCTAssertEqual(notes.map(\.note), ["Why it matters", "The counterpoint", "Unplaced"])
        XCTAssertEqual(notes[0].quote, quote)
        XCTAssertFalse(notes.contains(where: \.isCue), "after Keep the card has gone: no diamond rides above the thumb")
    }

    /// The bug this guards: the bar drew every imported layer's Margins as shared diamonds, a quote link's kept notes too.
    func testTheBarDrawsKeptNotesAsLinkNotesNeverAsSharedMargins() throws {
        let (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        let friend = ImportedCommentaryLayer(
            id: "F", itemId: "item-1", packageDigest: "friend-digest", packageId: "pkg", itemIdentity: identity,
            displayLabel: "Ada", importedAt: now, integrityStatus: .integrityCheckedUnsigned, sourceResolutionStatus: .resolved,
            isEnabled: true)
        let friendMargin = ImportedCommentaryInterjection(
            id: "F:1", layerId: "F", packageScopedId: "m1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 600_000), approvedTranscript: "Hi",
            resolution: ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 600_000))
        let split = QuoteLinkNotes.partition(layers: [layer, friend], records: ["Q": stops, "F": [friendMargin]])
        XCTAssertEqual(split.margins.map(\.id), ["F:1"])
        let content = try XCTUnwrap(PlaybackBarContent.media(
            durationMs: 3_600_000, chapterStartsMs: [], own: [], shared: split.margins, linkNotes: split.linkNotes))
        XCTAssertEqual(content.marks.map(\.id), ["F:1"], "no kept note is a Margin's diamond")
        XCTAssertEqual(content.linkNotes.map(\.position), [1_492, 1_865], "the unplaced note has no diamond")
        XCTAssertEqual(content.linkNotes.map(\.isEstimate), [false, true])
        XCTAssertEqual(content.linkNotes[1].accessibilityLabel, "Link note, about 31 minutes")
    }

    func testARemovedOrSwitchedOffKeptLayerDrawsNothing() throws {
        var (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_000, heard: false))
        layer.deletedAt = now
        XCTAssertTrue(QuoteLinkNotes.partition(layers: [layer], records: ["Q": stops]).linkNotes.isEmpty)
        layer.deletedAt = nil
        layer.isEnabled = false
        let split = QuoteLinkNotes.partition(layers: [layer], records: ["Q": stops])
        XCTAssertTrue(split.linkNotes.isEmpty)
        XCTAssertTrue(split.margins.isEmpty, "a switched-off link-note layer is never drawn as Margins either")
    }

    // MARK: Words

    func testEyebrowAndVoiceOverWords() {
        XCTAssertEqual(QuoteLinkNotes.eyebrow(timeMs: 1_865_000, heard: false), "Link note · about 31:05")
        XCTAssertEqual(QuoteLinkNotes.eyebrow(timeMs: 1_865_000, heard: true), "Link note · 31:05")
        XCTAssertEqual(QuoteLinkNotes.eyebrow(timeMs: nil, heard: false), "Link note")
        // The large-text card's place line (#6917), an hour-long time included.
        XCTAssertEqual(QuoteLinkNotes.placeLine(timeMs: 1_865_000, heard: false), "About 31:05")
        XCTAssertEqual(QuoteLinkNotes.placeLine(timeMs: 1_865_000, heard: true), "At 31:05")
        XCTAssertEqual(QuoteLinkNotes.placeLine(timeMs: 3_725_000, heard: false), "About \(QuoteLinkCardState.clock(3_725_000))")
        XCTAssertNil(QuoteLinkNotes.placeLine(timeMs: nil, heard: true))
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: 1_865_000), "Link note, about 31 minutes")
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: 60_000), "Link note, about 1 minute")
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: 3_720_000), "Link note, about 1 hour 2 minutes")
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: 7_200_000), "Link note, about 2 hours")
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: 10_000), "Link note, near the start")
        XCTAssertEqual(QuoteLinkNotes.accessibilityLabel(timeMs: nil), "Link note")
    }

    /// The quote's first words under a row: neighbouring inputs.
    func testTheQuotesOpeningTable() {
        let rows: [(String?, String?)] = [
            (nil, nil),
            ("", nil),
            ("   ", nil),
            ("\"\"", nil),
            ("One two three", "“One two three”"),
            ("“One two three”", "“One two three”"),
            ("  'One  two\nthree'  ", "“One two three”"),
            ("one two three four five six seven eight", "“one two three four five six seven eight”"),
            ("one two three four five six seven eight nine", "“one two three four five six seven eight…”"),
            ("Café naïve résumé", "“Café naïve résumé”"),
            ("«Bonjour le monde»", "“Bonjour le monde”"),
        ]
        for (input, expected) in rows {
            XCTAssertEqual(QuoteLinkNotes.opening(of: input), expected, "input: \(String(describing: input))")
        }
        let long = Array(repeating: "word", count: 500).joined(separator: " ")
        XCTAssertEqual(QuoteLinkNotes.opening(of: long)?.split(separator: " ").count, QuoteLinkNotes.openingWords)
    }

    // MARK: The band

    func testTheBandCoversTheWindowBeingHeardInsideTheEpisode() {
        let window = QuoteSearchPlan.Window(startMs: 1_380_000, lengthMs: 30_000)
        XCTAssertEqual(QuoteLinkNotes.band(window: window, durationMs: 3_600_000), .init(start: 1_380, end: 1_410))
        XCTAssertEqual(QuoteLinkNotes.band(window: window, durationMs: 1_400_000), .init(start: 1_380, end: 1_400), "cut at the end")
        XCTAssertNil(QuoteLinkNotes.band(window: nil, durationMs: 3_600_000))
        XCTAssertNil(QuoteLinkNotes.band(window: window, durationMs: 1_000_000), "past the end: nothing on the bar")
        let band = PlaybackBarContent.Band(start: 1_380, end: 1_410)
        let fractions = band.fractions(of: 3_600)
        XCTAssertEqual(fractions?.start ?? 0, 1_380.0 / 3_600, accuracy: 1e-9)
        XCTAssertEqual(fractions?.end ?? 0, 1_410.0 / 3_600, accuracy: 1e-9)
        XCTAssertNil(band.fractions(of: 0))
        let content = PlaybackBarContent.media(durationMs: 3_600_000, chapterStartsMs: [], own: [], shared: [], hearing: window)
        XCTAssertEqual(content?.band, .init(start: 1_380, end: 1_410))
    }

    // MARK: Reached in play

    func testTheNoteReachedInATickNeverTheCue() throws {
        let notes = QuoteLinkNotes.arriving(link: try threeStops(), finding: .finding, estimateMs: 1_390_000)
        XCTAssertNil(QuoteLinkNotes.crossed(notes, previousMs: 1_389_500, currentMs: 1_390_500), "the cue's card is already up")
        XCTAssertEqual(QuoteLinkNotes.crossed(notes, previousMs: 1_864_600, currentMs: 1_865_000)?.number, 2)
        XCTAssertNil(QuoteLinkNotes.crossed(notes, previousMs: 1_865_000, currentMs: 1_865_400), "already past")
        XCTAssertNil(QuoteLinkNotes.crossed(notes, previousMs: 1_866_000, currentMs: 1_864_000), "backwards is no crossing")
        XCTAssertNil(QuoteLinkNotes.crossed(notes, previousMs: nil, currentMs: 1_865_000))
    }

    func testAKeptNotesFirstStopIsReachedLikeTheOthers() throws {
        let (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        let notes = QuoteLinkNotes.partition(layers: [layer], records: ["Q": stops]).linkNotes
        XCTAssertEqual(QuoteLinkNotes.crossed(notes, previousMs: 1_491_600, currentMs: 1_492_100)?.number, 1)
    }

    /// Screen 9: the silent-stop card, "Link note · about 31:05" over the note, 30 s, nothing read aloud.
    func testTheReachedNotesCard() throws {
        let notes = QuoteLinkNotes.arriving(link: try threeStops(), finding: .finding, estimateMs: 1_390_000)
        let landing = try XCTUnwrap(QuoteLinkNotes.landing(notes[1], itemId: "item-1"))
        XCTAssertEqual(landing.showsUntil, 1_865_000 + SilentMarginLanding.showingMs)
        let card = landing.card(noun: .episode)
        XCTAssertEqual(card.headline, "Link note · about 31:05")
        XCTAssertEqual(card.stage, .silentHere(words: "The counterpoint", isApproximate: true))
        XCTAssertEqual(card.detail, "The counterpoint")
        XCTAssertFalse(card.subject.isStop)
        XCTAssertNil(card.subject.name, "a link note names no one")
        XCTAssertNil(QuoteLinkNotes.landing(notes[2], itemId: "item-1"), "a note with no place raises no card")
    }

    /// Notes 15 s apart each raise their card (#6653 audit): a link note's card, up or dismissed, gives way to the next
    /// note's. Before, the dismissed card for note 2 still "showed" until 31:35 and note 3 at 31:20 raised nothing, ever.
    func testTheNextNotesCardReplacesALinkNotesCardUpOrDismissed() throws {
        let two = try XCTUnwrap(QuoteLinkNotes.landing(
            .init(id: QuoteLinkNotes.arrivingId(2), number: 2, note: "Two", quote: nil, timeMs: 1_865_000, heard: true), itemId: "item-1"))
        XCTAssertTrue(QuoteLinkNotes.mayRaise(over: nil, playheadMs: 1_880_000), "a free slot")
        XCTAssertTrue(QuoteLinkNotes.mayRaise(over: two, playheadMs: 1_880_000), "another link note's card still up")
        XCTAssertTrue(QuoteLinkNotes.mayRaise(over: two.dismissed(), playheadMs: 1_880_000), "a dismissed card")
        XCTAssertTrue(QuoteLinkNotes.mayRaise(over: two, playheadMs: 1_900_000), "its 30 s are over")
    }

    /// A friend's or an AI stop's card still up keeps the slot; dismissed or over, it gives way.
    func testAFriendsOrAStopsCardStillUpKeepsTheSlot() throws {
        for subject: PinnedMarginCard.Subject in [.friend("Ben"), .stop("Claude", .ai)] {
            let friend = SilentMarginLanding(
                itemId: "item-1", marginId: "m", subject: subject, words: "Hi", isApproximate: false, position: 1_860_000,
                unit: .milliseconds)
            XCTAssertFalse(QuoteLinkNotes.mayRaise(over: friend, playheadMs: 1_865_000), "\(subject) up")
            XCTAssertTrue(QuoteLinkNotes.mayRaise(over: friend.dismissed(), playheadMs: 1_865_000), "\(subject) dismissed")
            XCTAssertTrue(QuoteLinkNotes.mayRaise(over: friend, playheadMs: 1_900_000), "\(subject) over")
            XCTAssertFalse(subject.floatsOverPane, "\(subject) holds the pinned slot")
        }
        XCTAssertTrue(PinnedMarginCard.Subject.linkNote(atMs: 1_865_000).floatsOverPane, "a link note's card floats over Now")
    }

    /// #7083: Next Margin starts a moment that runs until its Margin plays, so a note reached after a rewind showed no
    /// sign. Only a Margin's voice hides a note, in a moment and in a review of new Margins alike.
    func testOnlyASoundingMarginHidesALinkNoteWhileAMomentRuns() throws {
        let ada = MarginMomentAnchor(marginId: "ada", mediaTimeMs: 270_000, label: "Ada")
        let ben = MarginMomentAnchor(marginId: "ben", mediaTimeMs: 420_000, label: "Ben")
        XCTAssertTrue(QuoteLinkNotes.mayShow(during: nil), "no moment")

        var moment = MarginMomentSequence(itemId: "item-1", target: ada, otherMargins: [ben])
        XCTAssertNil(moment.progressed(from: 179_800, to: 180_300), "rewound to before the note, the moment still runs")
        XCTAssertEqual(moment.phase, .leadIn)
        XCTAssertTrue(QuoteLinkNotes.mayShow(during: moment), "counting down to a Margin")
        XCTAssertEqual(moment.progressed(from: 269_800, to: 270_300), ada)
        XCTAssertFalse(QuoteLinkNotes.mayShow(during: moment), "a Margin's voice has the floor")
        moment.marginFinished()
        XCTAssertEqual(moment.phase, .listening)
        XCTAssertTrue(QuoteLinkNotes.mayShow(during: moment), "listening on for later Margins")

        var review = try XCTUnwrap(MarginMomentSequence(itemId: "item-1", reviewing: [ada, ben]))
        XCTAssertTrue(QuoteLinkNotes.mayShow(during: review), "a review before its first Margin")
        XCTAssertEqual(review.progressed(from: 269_800, to: 270_300), ada)
        XCTAssertFalse(QuoteLinkNotes.mayShow(during: review), "a review's Margin sounding")
        review.marginFinished(sourceAtMediaTimeMs: 270_300)
        XCTAssertTrue(QuoteLinkNotes.mayShow(during: review), "a review between Margins")
    }

    /// Going to a kept note from its row lands on the same card, not on "Stop from Claude".
    func testGoingToAKeptNoteNamesItALinkNote() throws {
        let (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        let landing = try XCTUnwrap(SilentMarginLanding(
            going: stops[1], in: layer, itemId: "item-1", textUnit: .characters(perSecond: 15)))
        XCTAssertEqual(landing.subject, .linkNote(atMs: 1_865_000))
    }

    // MARK: Never read aloud

    /// The bug this guards: a kept quote link layer is an AI stop layer, so the crossing path read its notes aloud
    /// (`StopCues.audible`) with a tone. A link note is never read in a voice.
    func testKeptNotesAreNeverAStopPromptAndNeverFollowAutoplay() throws {
        var (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        layer.revealMode = .guided
        XCTAssertTrue(layer.isStopLayer, "the case this guards: Keep stores an AI stop layer")
        XCTAssertTrue(StopCues.crossingPrompts(layers: [layer], recordsByLayerID: ["Q": stops], durationMs: 3_600_000).isEmpty)
        XCTAssertFalse(StopCues.followsAutoplay(layer, records: stops))
        XCTAssertFalse(StopCues.autoplayIsOn(layers: [layer], recordsByLayerID: ["Q": stops]))
    }

    // MARK: Margins tab rows

    func testKeptNotesAreLinkNoteRowsWithTheQuotesOpening() throws {
        let (layer, stops) = kept(try threeStops(), first: .init(mediaTimeMs: 1_492_000, heard: true))
        let rows = MarginsControlCenter.rows(itemId: "item-1", localMargins: [], layers: [layer], importedMargins: stops)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy(\.isLinkNote))
        XCTAssertTrue(rows.allSatisfy(\.isStop), "still a stop: no reply, never in a packet")
        let first = try XCTUnwrap(rows.first { $0.timeMs == 1_492_000 })
        XCTAssertEqual(first.linkNoteQuote, "“We started out with a very small team…”")
        XCTAssertNil(first.leadIn)
        XCTAssertEqual(first.words, .text("Why it matters"))
    }
}
