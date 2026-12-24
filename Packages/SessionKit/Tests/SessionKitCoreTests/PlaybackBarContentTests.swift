import Foundation
import XCTest
@testable import SessionKit

/// What the playback bar is given for a podcast or a text source (#428).
final class PlaybackBarContentTests: XCTestCase {
    func testAPodcastBarIsMeasuredInSecondsWithItsChaptersAndBothKindsOfMargin() throws {
        let content = try XCTUnwrap(PlaybackBarContent.media(
            durationMs: 3_600_000,
            chapterStartsMs: [0, 900_000, 2_700_000],
            own: [margin(id: "mine", mediaTimeMs: 562_000)],
            shared: [shared(id: "theirs", .init(evidenceClass: .acousticVerified, localMediaTimeMs: 332_900))]
        ))
        XCTAssertEqual(content.length, 3_600)
        XCTAssertEqual(content.chapterStarts, [0, 900, 2_700])
        XCTAssertEqual(content.marks, [
            .init(id: "mine", position: 562, kind: .own),
            .init(id: "theirs", position: 332.9, kind: .shared),
        ])
    }

    func testATextBarIsMeasuredInCharactersAndLeavesOutMarginsWithNoHonestPlace() throws {
        let content = try XCTUnwrap(PlaybackBarContent.text(
            length: 10_000,
            chapterStartChars: [0, 4_000],
            own: [margin(id: "mine", startChar: 4_200), margin(id: "spoken-on-a-summary", target: .summaryTurn)],
            shared: [
                shared(id: "theirs", .init(evidenceClass: .articleTextVerified), roughPercent: 90),
                shared(id: "unplaced", .init(evidenceClass: .unresolved)),
            ]
        ))
        XCTAssertEqual(content.length, 10_000)
        XCTAssertEqual(content.chapterStarts, [0, 4_000])
        XCTAssertEqual(content.marks.map(\.id), ["mine", "theirs"])
        XCTAssertEqual(content.marks.map(\.position), [4_200, 9_000])
    }

    // #6468: an end mark is where a source's good part ends, not a stop to go to, so the bar draws nothing for it.
    func testAnEndMarkInAStopSetHasNoTickOnTheTextBar() throws {
        let content = try XCTUnwrap(PlaybackBarContent.text(
            length: 1_000, chapterStartChars: [], own: [], shared: [],
            stops: [
                shared(id: "s1", .init(evidenceClass: .articleTextVerified, localStartChar: 100), scopedId: "stop-1"),
                shared(id: "s2", .init(evidenceClass: .articleTextVerified, localStartChar: 700), scopedId: "end-stop-2"),
            ]
        ))
        XCTAssertEqual(content.stopTicks, [100])
        XCTAssertEqual(content.marks, [])
    }

    func testAnEndMarkInAStopSetHasNoMarkOnThePodcastBarButAFriendsEndIdStillDraws() throws {
        let content = try XCTUnwrap(PlaybackBarContent.media(
            durationMs: 3_600_000, chapterStartsMs: [], own: [],
            shared: [
                shared(id: "stop", .init(evidenceClass: .acousticVerified, localMediaTimeMs: 600_000), scopedId: "stop-1", layerId: "stops"),
                shared(id: "end", .init(evidenceClass: .acousticVerified, localMediaTimeMs: 1_200_000), scopedId: "end-stop-2", layerId: "stops"),
                shared(id: "friend", .init(evidenceClass: .acousticVerified, localMediaTimeMs: 1_800_000), scopedId: "end-of-week"),
            ],
            stopLayerIds: ["stops"]
        ))
        XCTAssertEqual(content.marks.map(\.id), ["stop", "friend"])
    }

    func testChaptersComeFromTheMediaChaptersElseTheListeningMapScenes() {
        let publisher = [chapter("ch-2", 900_000), chapter("ch-1", 0)]
        let scenes = [chapter("scene-1", 0), chapter("scene-2", 600_000)]
        XCTAssertEqual(PlaybackBarContent.chapterStartsMs(mediaChapters: publisher, scenes: scenes), [0, 900_000])
        XCTAssertEqual(PlaybackBarContent.chapterStartsMs(mediaChapters: [], scenes: scenes), [0, 600_000],
                       "a podcast with only a generated Listening Map still gets chapter segments")
        let transcriptOnly = [chapter("ch-transcript-1", 0), chapter("item-ch-transcript-2", 300_000)]
        XCTAssertEqual(PlaybackBarContent.chapterStartsMs(mediaChapters: transcriptOnly, scenes: scenes), [0, 600_000],
                       "chapters that only mirror the transcript are not chapters")
        XCTAssertEqual(PlaybackBarContent.chapterStartsMs(mediaChapters: [], scenes: []), [])
    }

    func testASourceWithoutALengthHasNothingToDraw() {
        XCTAssertNil(PlaybackBarContent.media(durationMs: 0, chapterStartsMs: [0, 10], own: [], shared: []))
        XCTAssertNil(PlaybackBarContent.text(length: 0, chapterStartChars: [0, 10], own: [], shared: []))
    }

    func testTheContentFeedsTheLayoutDirectly() throws {
        let content = try XCTUnwrap(PlaybackBarContent.media(
            durationMs: 3_600_000,
            chapterStartsMs: [0, 900_000],
            own: (0..<12).map { margin(id: "m\($0)", mediaTimeMs: 1_800_000 + $0 * 100) },
            shared: []
        ))
        let track = PlaybackBarLayout.track(chapterStarts: content.chapterStarts, length: content.length, position: 1_000)
        XCTAssertEqual(track.segments.count, 2)
        XCTAssertTrue(track.segments[1].isCurrent)
        let stacks = PlaybackBarLayout.stacks(marks: content.marks, length: content.length, width: 300)
        XCTAssertEqual(stacks.count, 1, "twelve Margins within two seconds of each other share one spot")
        XCTAssertEqual(stacks[0].countLabel, "12")
    }

    // MARK: Fixtures

    private func chapter(_ id: String, _ startMs: Int) -> MediaTimelineChapter {
        MediaTimelineChapter(id: id, title: id, startMs: startMs, transcriptSegmentId: "segment")
    }

    private func margin(
        id: String, target: InterjectionTargetType = .item, mediaTimeMs: Int? = nil, startChar: Int = 0
    ) -> Interjection {
        Interjection(
            id: id, itemId: "item", sessionId: "session", targetType: target, targetId: "item",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000), roughPercent: 0,
            anchor: Anchor(anchorType: mediaTimeMs == nil ? .text : .media, startChar: startChar, endChar: startChar,
                           anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaTimeMs),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil,
            cleanedTranscript: nil, displayText: "A Margin", status: "active"
        )
    }

    private func shared(
        id: String, _ resolution: ImportedAnchorResolution, roughPercent: Int? = nil,
        scopedId: String? = nil, layerId: String = "layer-1"
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: layerId, packageScopedId: scopedId ?? "pkg::\(id)",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000),
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, mediaTimeMs: nil, roughPercent: roughPercent),
            approvedTranscript: "Nice job, Joe.", resolution: resolution
        )
    }
}
