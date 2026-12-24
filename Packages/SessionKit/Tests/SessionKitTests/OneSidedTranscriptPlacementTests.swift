import Foundation
@testable import SessionKit
@testable import SessionKitAudio
import XCTest

/// #6398: a friend's podcast Margin whose words on one side match the listener's copy, and whose other side's words are
/// missing from it (a different ad, a re-edit). Before, the transcript step called it ambiguous, fusion threw away audio
/// that agreed, and a later pass that found nothing wiped a placement an earlier pass saved. The Design (issue comment
/// 7948079656) decided: place it at the matched words, marked a guess unless the audio agrees, and keep a saved place
/// unless a later pass finds evidence against it.
final class OneSidedTranscriptPlacementTests: XCTestCase {
    private let prefix = "the durable prefix has exactly enough unique words here"
    private let mattressAd = "sponsored by a mattress company use code listen today"
    private let backToShow = "and now back to the conversation about rivers"
    private let oneSide = PodcastTranscriptAnchorResolver.oneSidedAlgorithmVersion
    private let repeatVersion = PodcastTranscriptAnchorResolver.repeatAlgorithmVersion

    /// The listener's copy: the words before at 10-11 s, a different ad, then the show again at 40 s; a much later part
    /// at 300 s.
    private var timeline: TranscriptTimeline {
        TranscriptTimeline(segments: [
            .init(id: "pre", startMs: 10_000, endMs: 11_000, text: prefix),
            .init(id: "ad", startMs: 11_000, endMs: 40_000,
                  text: "this episode brought to you by a different advertiser entirely"),
            .init(id: "show", startMs: 40_000, endMs: 45_000, text: backToShow),
            .init(id: "late", startMs: 300_000, endMs: 305_000,
                  text: "much later we discussed glaciers melting across the northern hemisphere"),
        ], chapters: [])
    }

    private func resolve(prefix: String?, suffix: String?, in timeline: TranscriptTimeline? = nil) -> ImportedAnchorResolution {
        PodcastTranscriptAnchorResolver.resolve(
            anchor: PortableAnchorEvidence(anchorType: .transcript, prefix: prefix, suffix: suffix, mediaTimeMs: 11_000),
            recipientTimeline: timeline ?? self.timeline)
    }

    func testThePersistedStringsDoNotChange() {
        XCTAssertEqual(oneSide, "podcast-transcript-anchor.one-side.v1")
        XCTAssertEqual(repeatVersion, "podcast-transcript-anchor.repeat.v1")
        XCTAssertEqual(PodcastAnchorFusionResolver.fusionConflictAlgorithmVersion, "podcast-anchor-fusion.conflict.v1")
        XCTAssertEqual(PodcastAnchorFusionResolver.fusionRepeatAlgorithmVersion, "podcast-anchor-fusion.repeat.v1")
        XCTAssertEqual(PodcastAnchorFusionResolver.orderConflictAlgorithmVersion, "podcast-anchor-order.conflict.v1")
    }

    // MARK: 1. The transcript step, both sides with 6 or more words

    /// Each row of the Design's first table, plus neighbours.
    func testTranscriptStepTable() {
        struct Row {
            let name: String
            let prefix: String?
            let suffix: String?
            let timeMs: Int?
            let evidence: AnchorResolutionEvidenceClass
            let version: String
        }
        let rows = [
            Row(name: "words before once, words after nowhere (the issue's case)", prefix: prefix, suffix: mattressAd,
                timeMs: 11_000, evidence: .transcriptVerified, version: oneSide),
            Row(name: "words after once, words before nowhere", prefix: "completely unrelated sentence nobody ever said aloud here",
                suffix: "this episode brought to you by a different", timeMs: 11_000, evidence: .transcriptVerified, version: oneSide),
            Row(name: "words after 29 s after the words before, an ad's words between", prefix: prefix, suffix: backToShow,
                timeMs: 11_000, evidence: .transcriptVerified, version: oneSide),
            Row(name: "words after before the words before (wrong order)", prefix: backToShow, suffix: prefix,
                timeMs: nil, evidence: .ambiguous, version: "podcast-transcript-anchor.v2"),
            Row(name: "words after more than 180 s later", prefix: prefix,
                suffix: "much later we discussed glaciers melting across the northern", timeMs: nil, evidence: .ambiguous,
                version: "podcast-transcript-anchor.v2"),
            Row(name: "a before-and-after pair within 10 s", prefix: prefix, suffix: "this episode brought to you by a different",
                timeMs: 11_000, evidence: .transcriptVerified, version: "podcast-transcript-anchor.v2"),
            Row(name: "five words after: the short path, unchanged", prefix: prefix, suffix: "sponsored by a mattress company",
                timeMs: 11_000, evidence: .transcriptVerified, version: "podcast-transcript-anchor.v2"),
            Row(name: "neither side", prefix: mattressAd, suffix: "completely unrelated sentence nobody ever said aloud here",
                timeMs: nil, evidence: .unresolved, version: "podcast-transcript-anchor.v2"),
        ]
        for row in rows {
            let result = resolve(prefix: row.prefix, suffix: row.suffix)
            XCTAssertEqual(result.evidenceClass, row.evidence, row.name)
            XCTAssertEqual(result.algorithmVersion, row.version, row.name)
            if let timeMs = row.timeMs {
                XCTAssertEqual(Double(result.localMediaTimeMs ?? -1), Double(timeMs), accuracy: 150, row.name)
            } else {
                XCTAssertNil(result.localMediaTimeMs, row.name)
            }
            XCTAssertEqual(result.isApproximatePlacement, row.version == oneSide, row.name)
        }
    }

    /// The Design's inserted-material row asks only for the gap (more than 10 s, at most 180 s), not for words in it: an
    /// untranscribed or music-only ad leaves none. A pause on this copy (Hacker Public Radio 4737's intro music bed,
    /// 12.7 s) reads the same way, so it stays a guess, and audio that places the Margin elsewhere wins over it.
    func testAGapWithNoWordsBetweenTheTwoSidesPlacesAboutHereAtTheWordsBefore() {
        let paused = TranscriptTimeline(segments: [
            .init(id: "pre", startMs: 10_000, endMs: 11_000, text: prefix),
            .init(id: "show", startMs: 23_700, endMs: 28_000, text: backToShow),
        ], chapters: [])
        let result = resolve(prefix: prefix, suffix: backToShow, in: paused)
        XCTAssertEqual(result.evidenceClass, .transcriptVerified)
        XCTAssertEqual(result.localMediaTimeMs, 11_000)
        XCTAssertEqual(result.algorithmVersion, oneSide)
        XCTAssertTrue(result.isApproximatePlacement)

        let audio = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 23_700, confidence: 0.92)
        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: result, acoustic: audio), audio)
    }

    func testAOneSidedPlacementHasLowerConfidenceThanAPair() throws {
        let one = try XCTUnwrap(resolve(prefix: prefix, suffix: mattressAd).confidence)
        let pair = try XCTUnwrap(resolve(prefix: prefix, suffix: "this episode brought to you by a different").confidence)
        XCTAssertLessThan(one, pair)
    }

    func testWordsBeforeTwiceWithTheWordsAfterMissingStayUnplacedAsARepeat() {
        let repeated = TranscriptTimeline(segments: [
            .init(id: "pre-1", startMs: 10_000, endMs: 11_000, text: prefix),
            .init(id: "ad", startMs: 11_000, endMs: 40_000, text: "this episode brought to you by a different advertiser entirely"),
            .init(id: "pre-2", startMs: 200_000, endMs: 201_000, text: prefix),
        ], chapters: [])
        let result = resolve(prefix: prefix, suffix: mattressAd, in: repeated)
        XCTAssertEqual(result.evidenceClass, .ambiguous)
        XCTAssertTrue(result.isAmbiguous)
        XCTAssertNil(result.localMediaTimeMs)
        XCTAssertEqual(result.algorithmVersion, repeatVersion)
    }

    func testARepeatedSideStillPlacesWhenOneOfItsCopiesPairsWithTheOtherSide() {
        let repeated = TranscriptTimeline(segments: [
            .init(id: "pre-1", startMs: 10_000, endMs: 11_000, text: prefix),
            .init(id: "show", startMs: 11_000, endMs: 16_000, text: backToShow),
            .init(id: "pre-2", startMs: 200_000, endMs: 201_000, text: prefix),
        ], chapters: [])
        let result = resolve(prefix: prefix, suffix: backToShow, in: repeated)
        XCTAssertEqual(result.evidenceClass, .transcriptVerified)
        XCTAssertEqual(result.algorithmVersion, "podcast-transcript-anchor.v2", "pairs are tried first")
        XCTAssertEqual(result.localMediaTimeMs, 11_000)
    }

    // MARK: 2. Fusion

    func testFusionTable() {
        let guess = resolve(prefix: prefix, suffix: mattressAd)
        XCTAssertEqual(guess.algorithmVersion, oneSide)
        let pair = ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 11_000, confidence: 0.92,
            algorithmVersion: "podcast-transcript-anchor.v2")
        let repeated = ImportedAnchorResolution(evidenceClass: .ambiguous, isAmbiguous: true, algorithmVersion: repeatVersion)
        let plainAmbiguous = ImportedAnchorResolution(
            evidenceClass: .ambiguous, isAmbiguous: true, algorithmVersion: "podcast-transcript-anchor.v2")
        let near = ImportedAnchorResolution(
            evidenceClass: .acousticVerified, localMediaTimeMs: 11_200, confidence: 0.92,
            algorithmVersion: "podcast-anchor-partial-flank-neighbor-corroborated.v3")
        let far = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 40_000, confidence: 0.92)
        let audioAmbiguous = ImportedAnchorResolution(evidenceClass: .ambiguous, isAmbiguous: true)
        let nothing = ImportedAnchorResolution(evidenceClass: .unresolved)
        let exact = ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 11_100, confidence: 1)

        // The issue's second case: agreeing audio is no longer thrown away, and the result is not a guess.
        let agreed = PodcastAnchorFusionResolver.fuse(transcript: guess, acoustic: near)
        XCTAssertEqual(agreed.evidenceClass, .fused)
        XCTAssertEqual(agreed.localMediaTimeMs, 11_200)
        XCTAssertFalse(agreed.isApproximatePlacement)

        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: guess, acoustic: nothing), guess,
                       "a guess with no audio keeps its own version, so it still reads 'about here'")
        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: guess, acoustic: audioAmbiguous).evidenceClass, .ambiguous)
        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: guess, acoustic: far), far, "a guess never outweighs the audio")

        let conflict = PodcastAnchorFusionResolver.fuse(transcript: pair, acoustic: far)
        XCTAssertEqual(conflict.evidenceClass, .ambiguous)
        XCTAssertNil(conflict.localMediaTimeMs)
        XCTAssertEqual(conflict.algorithmVersion, PodcastAnchorFusionResolver.fusionConflictAlgorithmVersion)

        for audio in [near, nothing, audioAmbiguous] {
            let result = PodcastAnchorFusionResolver.fuse(transcript: repeated, acoustic: audio)
            XCTAssertEqual(result.evidenceClass, .ambiguous)
            XCTAssertNil(result.localMediaTimeMs)
            XCTAssertEqual(result.algorithmVersion, PodcastAnchorFusionResolver.fusionRepeatAlgorithmVersion)
        }
        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: repeated, acoustic: exact), exact, "the exact file still wins")
        XCTAssertEqual(PodcastAnchorFusionResolver.fuse(transcript: guess, acoustic: exact), exact)

        let unchanged = PodcastAnchorFusionResolver.fuse(transcript: plainAmbiguous, acoustic: near)
        XCTAssertEqual(unchanged.evidenceClass, .ambiguous)
        XCTAssertEqual(unchanged.algorithmVersion, "podcast-anchor-fusion.v1")
        let pairAlone = PodcastAnchorFusionResolver.fuse(transcript: pair, acoustic: nothing)
        XCTAssertEqual(pairAlone.algorithmVersion, "podcast-anchor-fusion.v1", "a pair alone is fused as before")
        XCTAssertFalse(pairAlone.isApproximatePlacement)
    }

    // MARK: Order and interpolation

    func testAReversedPairWithAGuessWithdrawsOnlyTheGuess() {
        let queries = [query("guess", senderMs: 10_000), query("audio", senderMs: 20_000)]
        let guess = ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 50_000, confidence: 0.8, algorithmVersion: oneSide)
        let audio = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 20_000, confidence: 0.9)
        let result = PodcastAnchorFusionResolver.enforcingMonotonicOrder(
            queries: queries, resolutions: ["guess": guess, "audio": audio])
        XCTAssertEqual(result["audio"], audio)
        XCTAssertEqual(result["guess"]?.evidenceClass, .ambiguous)
        XCTAssertNotEqual(result["guess"]?.algorithmVersion, PodcastAnchorFusionResolver.orderConflictAlgorithmVersion,
                          "an order conflict would replace a saved place")

        // Two Margins placed by other evidence both go, as before.
        let twoAudio = PodcastAnchorFusionResolver.enforcingMonotonicOrder(
            queries: queries,
            resolutions: ["guess": .init(evidenceClass: .acousticVerified, localMediaTimeMs: 50_000), "audio": audio])
        XCTAssertNil(twoAudio["guess"]?.localMediaTimeMs)
        XCTAssertNil(twoAudio["audio"]?.localMediaTimeMs)
    }

    func testAGuessIsNeverAnInterpolationAnchor() {
        let queries = [query("a", senderMs: 10_000), query("between", senderMs: 25_000), query("guess", senderMs: 40_000)]
        let guess = ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 40_000, confidence: 0.8, algorithmVersion: oneSide)
        let resolutions: [String: ImportedAnchorResolution] = [
            "a": .init(evidenceClass: .acousticVerified, localMediaTimeMs: 10_000, confidence: 0.9),
            "between": .init(evidenceClass: .unresolved),
            "guess": guess,
        ]
        let result = PodcastAnchorFusionResolver.interpolatingBetweenVerifiedAnchors(queries: queries, resolutions: resolutions)
        XCTAssertEqual(result["between"]?.evidenceClass, .unresolved)
        // The same with a two-sided placement there does interpolate: the test can tell the difference.
        var verified = resolutions
        verified["guess"] = .init(evidenceClass: .transcriptVerified, localMediaTimeMs: 40_000, confidence: 0.9,
                                  algorithmVersion: "podcast-transcript-anchor.v2")
        XCTAssertEqual(PodcastAnchorFusionResolver.interpolatingBetweenVerifiedAnchors(
            queries: queries, resolutions: verified)["between"]?.evidenceClass, .mapInterpolated)
    }

    // MARK: 4. Keeping a saved placement

    func testPreservationTable() {
        let editionRejection = PodcastAcousticAnchorResolver.editionRejection
        let proposals: [(String, ImportedAnchorResolution)] = [
            ("unresolved", .init(evidenceClass: .unresolved)),
            ("absent", .init(evidenceClass: .absentFromRecipientEdition)),
            ("ambiguous", .init(evidenceClass: .ambiguous, isAmbiguous: true, algorithmVersion: "podcast-anchor-fusion.v1")),
            ("fusion conflict", .init(evidenceClass: .ambiguous, isAmbiguous: true,
                                      algorithmVersion: PodcastAnchorFusionResolver.fusionConflictAlgorithmVersion)),
            ("order conflict", .init(evidenceClass: .ambiguous, isAmbiguous: true,
                                     algorithmVersion: PodcastAnchorFusionResolver.orderConflictAlgorithmVersion)),
            ("repeat", .init(evidenceClass: .ambiguous, isAmbiguous: true,
                             algorithmVersion: PodcastAnchorFusionResolver.fusionRepeatAlgorithmVersion)),
            ("edition rejection", editionRejection),
            ("one-sided guess", .init(evidenceClass: .transcriptVerified, localMediaTimeMs: 30_000, confidence: 0.8,
                                      algorithmVersion: oneSide)),
        ]
        let saved: [(AnchorResolutionEvidenceClass, String)] = [
            (.exactEdition, "exact-edition.v1"), (.transcriptVerified, "podcast-transcript-anchor.v2"),
            (.transcriptVerified, oneSide), (.acousticVerified, "podcast-anchor.v1"), (.fused, "podcast-anchor-fusion.v1"),
            (.recipientConfirmed, "recipient.v1"), (.timestampFallback, ImportedPodcastPlacement.clockOnlyAlgorithmVersion),
            (.mapInterpolated, "podcast-anchor-piecewise-offset.v2"),
        ]
        for (savedClass, savedVersion) in saved {
            let previous = ImportedAnchorResolution(
                evidenceClass: savedClass, localMediaTimeMs: 11_200, confidence: 0.9, algorithmVersion: savedVersion)
            for (name, proposed) in proposals {
                let label = "\(savedClass) \(savedVersion) <- \(name)"
                let expectKept: Bool
                switch (savedClass, name) {
                case (.timestampFallback, _), (.mapInterpolated, _):
                    expectKept = false
                case (.recipientConfirmed, _):
                    expectKept = true
                case (_, "edition rejection"), (_, "fusion conflict"), (_, "order conflict"):
                    expectKept = false
                case (.transcriptVerified, "repeat"):
                    expectKept = false
                case (.transcriptVerified, "one-sided guess"):
                    expectKept = savedVersion != oneSide // a newer guess replaces an older guess
                default:
                    expectKept = true
                }
                let sameFile = PodcastAnchorFusionResolver.preservingVerifiedPlacement(
                    previous: previous, proposed: proposed, previousEdition: "same", currentEdition: "same")
                XCTAssertEqual(sameFile, expectKept ? previous : proposed, label)
                let otherFile = PodcastAnchorFusionResolver.preservingVerifiedPlacement(
                    previous: previous, proposed: proposed, previousEdition: "old", currentEdition: "new")
                XCTAssertEqual(otherFile, proposed, "another file starts afresh: \(label)")
            }
            // A proposal that places the Margin replaces the saved place, as before.
            let moved = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 65_000, confidence: 0.9)
            XCTAssertEqual(PodcastAnchorFusionResolver.preservingVerifiedPlacement(
                previous: previous, proposed: moved, previousEdition: "same", currentEdition: "same"), moved)
        }
    }

    /// The issue's third case, in a whole pass: a placement saved from the audio survives a later pass whose
    /// transcript is ambiguous and whose audio step found nothing, with the transcript present.
    func testALaterPassThatFindsNothingKeepsTheSavedPlacementWithATranscript() {
        let earlier = ImportedAnchorResolution(
            evidenceClass: .acousticVerified, localMediaTimeMs: 11_200, confidence: 0.92,
            algorithmVersion: "podcast-anchor-partial-flank-neighbor-corroborated.v3")
        let wrongOrder = PortableAnchorEvidence(anchorType: .media, prefix: backToShow, suffix: prefix, mediaTimeMs: 11_000)
        var layer = self.layer(resolvedRecipientEditionSHA256: "same")
        let stored = pass([record("m", anchor: wrongOrder, resolution: earlier)], layer: &layer, transcript: timeline)
        XCTAssertEqual(stored[0].resolution, earlier)
        XCTAssertEqual(layer.sourceResolutionStatus, .resolved)
    }

    /// The Design's starting state: an earlier pass placed the Margin from the audio; a later pass's audio step finds
    /// nothing and its transcript matches only the words before. The audio placement stays.
    func testALaterGuessKeepsTheSavedAudioPlacement() {
        let earlier = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 11_400, confidence: 0.92)
        let anchor = PortableAnchorEvidence(anchorType: .media, prefix: prefix, suffix: mattressAd, mediaTimeMs: 11_000)
        var layer = self.layer(resolvedRecipientEditionSHA256: "same")
        let stored = pass([record("m", anchor: anchor, resolution: earlier)], layer: &layer, transcript: timeline)
        XCTAssertEqual(stored[0].resolution, earlier)
    }

    /// A guess the order check throws out says nothing against the place saved earlier, which is still in order.
    func testAGuessOutOfOrderDoesNotWipeTheSavedAudioPlacement() {
        let earlier = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 11_400, confidence: 0.92)
        let anchor = PortableAnchorEvidence(anchorType: .media, prefix: backToShow, suffix: mattressAd, mediaTimeMs: 10_000)
        let neighbour = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 21_000, confidence: 0.9)
        var layer = self.layer(resolvedRecipientEditionSHA256: "same")
        let stored = pass([record("a", anchor: anchor, resolution: earlier), record("b", senderMs: 20_000)],
                          layer: &layer, acoustic: ["b": neighbour], transcript: timeline)
        XCTAssertEqual(stored[0].resolution, earlier)
        XCTAssertEqual(stored[1].resolution, neighbour)
    }

    // MARK: A whole pass

    func testAWholePassPlacesTheIssuesMarginAboutHere() {
        let anchor = PortableAnchorEvidence(anchorType: .media, prefix: prefix, suffix: mattressAd, mediaTimeMs: 11_000)
        var layer = self.layer()
        let stored = pass([record("m", anchor: anchor)], layer: &layer, transcript: timeline)
        let resolution = stored[0].resolution
        XCTAssertEqual(resolution.evidenceClass, .transcriptVerified)
        XCTAssertEqual(resolution.algorithmVersion, oneSide)
        XCTAssertEqual(resolution.localMediaTimeMs, 11_000)
        XCTAssertTrue(PodcastAnchorFusionResolver.isInlinePlacement(resolution))
        XCTAssertEqual(SharedMarginPlaybackPosition(stored[0])?.isApproximate, true)
        XCTAssertEqual(SharedMarginPlacementWording.line(for: resolution), SharedMarginPlacementWording.approximate)
        XCTAssertEqual(layer.sourceResolutionStatus, .resolved)
    }

    /// A placement kept from an earlier pass counts in the sender's order against this pass's new ones: the new
    /// placement that contradicts it is withdrawn, and a kept guess goes before a new placement by the audio.
    func testAKeptPlacementWinsAnOrderConflictAgainstANewOne() {
        let saved = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 50_000, confidence: 0.9)
        let records = [record("kept", senderMs: 30_000, resolution: saved), record("new", senderMs: 10_000)]
        var layer = self.layer(resolvedRecipientEditionSHA256: "same")
        let stored = pass(records, layer: &layer, acoustic: [
            "new": .init(evidenceClass: .acousticVerified, localMediaTimeMs: 60_000, confidence: 0.9)])
        XCTAssertEqual(stored[0].resolution, saved)
        XCTAssertNil(stored[1].resolution.localMediaTimeMs)
        XCTAssertEqual(stored[1].resolution.algorithmVersion, PodcastAnchorFusionResolver.orderConflictAlgorithmVersion)

        let keptGuess = ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 50_000, confidence: 0.8, algorithmVersion: oneSide)
        var second = self.layer(resolvedRecipientEditionSHA256: "same")
        let guessed = pass([record("kept", senderMs: 30_000, resolution: keptGuess), record("new", senderMs: 10_000)],
                           layer: &second, acoustic: [
                               "new": .init(evidenceClass: .acousticVerified, localMediaTimeMs: 60_000, confidence: 0.9)])
        XCTAssertNil(guessed[0].resolution.localMediaTimeMs, "the guess goes first")
        XCTAssertEqual(guessed[1].resolution.localMediaTimeMs, 60_000)
    }

    // MARK: Helpers

    private func pass(
        _ records: [ImportedCommentaryInterjection], layer: inout ImportedCommentaryLayer,
        acoustic: [String: ImportedAnchorResolution] = [:], transcript: TranscriptTimeline? = nil
    ) -> [ImportedCommentaryInterjection] {
        let queries = records.map { query($0.packageScopedId, senderMs: $0.anchorEvidence.mediaTimeMs) }
        let fused = ImportedPodcastPlacement.fuse(
            queries: queries, records: records, acoustic: acoustic, recipientTranscript: transcript)
        return ImportedPodcastPlacement.apply(fused, to: records, layer: &layer, recipientDigest: "same")
    }

    private func query(_ id: String, senderMs: Int?) -> PodcastPortableAnchorQuery {
        PodcastPortableAnchorQuery(packageScopedId: id, senderMediaTimeMs: senderMs, evidence: [], evidenceWasDeclared: false)
    }

    private func layer(resolvedRecipientEditionSHA256: String? = nil) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: "digest", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
            importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            resolvedRecipientEditionSHA256: resolvedRecipientEditionSHA256)
    }

    private func record(
        _ id: String, senderMs: Int = 11_000, anchor: PortableAnchorEvidence? = nil,
        resolution: ImportedAnchorResolution = .init(evidenceClass: .unresolved)
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: "record-\(id)", layerId: "layer", packageScopedId: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            anchorEvidence: anchor ?? PortableAnchorEvidence(anchorType: .media, mediaTimeMs: senderMs),
            approvedTranscript: "Note \(id)", resolution: resolution)
    }
}
