import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #5957: upright on an iPhone SE at accessibility3 and 5 the player's times broke mid-number ("−5:1" over "9",
/// "1:21:" over "50") because the row squeezed them to give the bar room. Each time must now be placed at its whole
/// one-line size, and the bar must keep at least `PlaybackScrubberFit.minimumBarWidth`. At the default size the row is
/// unchanged: the times sit beside the bar. These render `PlaybackScrubberRow` 331 pt wide (375 pt less the dock's
/// 22 pt sides) in the dock's caption font, with a plain bar standing in for the slider, which `ImageRenderer` can't draw.
@MainActor
final class PlaybackScrubberRowFitTests: XCTestCase {
    private static let width: CGFloat = 331

    /// A 4-hour episode (hours on both sides, the widest case) and a 5-minute one, each near the middle.
    private static let items: [(name: String, elapsed: String, left: String, duration: String)] = [
        ("4-hour episode", "1:21:50", "−2:26:10", "3:48:01"),
        ("5-minute episode", "0:12", "−5:09", "5:21"),
    ]

    func testEachTimeIsWholeOnOneLineAndTheBarKeepsItsWidth() {
        for size in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
            for item in Self.items {
                let record = render(item, size: size)
                let context = "\(item.name) at \(size)"
                for name in ["elapsed", "left"] {
                    guard let placed = record.placements[name] else { return XCTFail("\(name) not placed, \(context)") }
                    XCTAssertGreaterThanOrEqual(placed.frame.width, placed.oneLine.width - 0.5,
                                                "\(name) squeezed narrower than one line, \(context)")
                    XCTAssertLessThanOrEqual(placed.frame.height, placed.oneLine.height + 0.5,
                                             "\(name) broke onto a second line, \(context)")
                }
                guard let bar = record.placements["bar"] else { return XCTFail("bar not placed, \(context)") }
                XCTAssertGreaterThanOrEqual(bar.frame.width, CGFloat(PlaybackScrubberFit.minimumBarWidth) - 0.5,
                                            "bar narrower than the minimum, \(context)")
            }
        }
    }

    func testAtTheDefaultSizeTheTimesStayBesideTheBar() {
        for item in Self.items {
            let record = render(item, size: .large)
            guard let bar = record.placements["bar"], let elapsed = record.placements["elapsed"],
                  let left = record.placements["left"] else { return XCTFail("not placed, \(item.name)") }
            XCTAssertEqual(elapsed.frame.midY, bar.frame.midY, accuracy: 0.5, item.name)
            XCTAssertEqual(left.frame.midY, bar.frame.midY, accuracy: 0.5, item.name)
            XCTAssertLessThan(elapsed.frame.maxX, bar.frame.minX, item.name)
            XCTAssertGreaterThan(left.frame.minX, bar.frame.maxX, item.name)
        }
    }

    /// #5970: the times stop growing at accessibility3, the dock's cap for its small rows. At accessibility5 a 4-hour
    /// episode's times took a line each under the bar on an iPhone SE, and the rows from play/pause down no longer fitted
    /// the dock, so Mark complete sat under the pane switch. Now accessibility5 draws the row as accessibility3 does, and
    /// there the 4-hour episode's two times share one line under the full-width bar. Fails without the cap: at
    /// accessibility5 the times stack.
    func testAtAccessibility5TheTimesStopGrowingAndShareOneLineUnderTheBar() {
        for item in Self.items {
            let largest = render(item, size: .accessibility5)
            let capped = render(item, size: .accessibility3)
            for name in ["elapsed", "bar", "left"] {
                guard let a = largest.placements[name]?.frame, let b = capped.placements[name]?.frame else {
                    return XCTFail("\(name) not placed, \(item.name)")
                }
                XCTAssertEqual(a.integral, b.integral, "\(name) at accessibility5 differs from accessibility3, \(item.name)")
            }
        }
        let record = render(Self.items[0], size: .accessibility5)
        guard let bar = record.placements["bar"], let elapsed = record.placements["elapsed"],
              let left = record.placements["left"] else { return XCTFail("not placed, 4-hour episode") }
        XCTAssertEqual(bar.frame.width, Self.width, accuracy: 0.5, "the bar keeps the whole row")
        XCTAssertGreaterThanOrEqual(elapsed.frame.minY, bar.frame.maxY, "the elapsed time is under the bar")
        XCTAssertEqual(elapsed.frame.minY, left.frame.minY, accuracy: 0.5, "the two times share one line")
        XCTAssertFalse(elapsed.frame.intersects(left.frame), "\(elapsed.frame) overlaps \(left.frame)")
        XCTAssertLessThanOrEqual(left.frame.maxX, Self.width + 0.5)
    }

    /// A narrow iPad window (320 pt less the sides) at accessibility5: even under the bar one line can't hold both
    /// hour-long times, so they take a line each and never overlap.
    func testInANarrowWindowTheTimesNeverOverlap() {
        let record = render(Self.items[0], size: .accessibility5, width: 276)
        guard let elapsed = record.placements["elapsed"], let left = record.placements["left"] else { return XCTFail("not placed") }
        XCTAssertFalse(elapsed.frame.intersects(left.frame), "\(elapsed.frame) overlaps \(left.frame)")
        XCTAssertLessThanOrEqual(left.frame.height, left.oneLine.height + 0.5)
        XCTAssertGreaterThanOrEqual(left.frame.width, left.oneLine.width - 0.5)
    }

    /// Test Desk on 5e883be5b: at accessibility5 a 4-hour episode's times shared one line under the bar at the start
    /// ("0:00", "−3:48:01") and took a line each by the middle, so the pinned header grew a line partway through a
    /// listen. The row's shape now comes from the times at their widest, so it is the same at every position.
    func testTheRowKeepsItsHeightThroughALongListen() {
        let positions = [("0:00", "−3:48:01"), ("1:21:50", "−2:26:10"), ("3:25:13", "−0:22:48")]
        for size in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
            let heights = positions.map { elapsed, left in
                rowHeight((name: "4-hour episode", elapsed: elapsed, left: left, duration: "3:48:01"), size: size)
            }
            XCTAssertEqual(heights.max()! - heights.min()!, 0, accuracy: 0.5, "\(size): \(heights)")
        }
    }

    private func rowHeight(_ item: (name: String, elapsed: String, left: String, duration: String),
                           size: DynamicTypeSize) -> CGFloat {
        let record = render(item, size: size)
        let frames = ["elapsed", "bar", "left"].compactMap { record.placements[$0]?.frame }
        guard let top = frames.map(\.minY).min(), let bottom = frames.map(\.maxY).max() else { return 0 }
        return bottom - top
    }

    private func render(_ item: (name: String, elapsed: String, left: String, duration: String),
                        size: DynamicTypeSize, width: CGFloat = PlaybackScrubberRowFitTests.width) -> ScrubberPlacementRecord {
        let record = ScrubberPlacementRecord()
        // The labels as `PlaybackScreen.playbackPosition` builds them for a podcast.
        let row = PlaybackScrubberRow(labelsUnderBar: false, widestLeading: item.duration, widestTrailing: "−\(item.duration)") {
            ScrubberPlacementProbe(name: "elapsed", record: record) {
                Text(item.elapsed).frame(minWidth: 36, alignment: .trailing)
            }
        } bar: {
            ScrubberPlacementProbe(name: "bar", record: record) {
                Rectangle().frame(height: 44).padding(.vertical, -PlaybackPositionSlider.rowGapOverlap)
            }
        } trailing: {
            ScrubberPlacementProbe(name: "left", record: record) {
                Text(item.left).frame(minWidth: 42, alignment: .leading)
            }
        }
        .font(.caption.monospacedDigit())
        let renderer = ImageRenderer(content: row.environment(\.dynamicTypeSize, size))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = 2
        _ = renderer.uiImage
        return record
    }
}

/// Places its one subview where it is placed and records that frame and the subview's one-line size, so a test can tell
/// a label squeezed onto two lines from a whole one.
private struct ScrubberPlacementProbe: Layout {
    let name: String
    let record: ScrubberPlacementRecord

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        record.placements[name] = ScrubberPlacementRecord.Placement(frame: bounds, oneLine: subview.sizeThatFits(.unspecified))
    }
}

private final class ScrubberPlacementRecord: @unchecked Sendable {
    struct Placement {
        let frame: CGRect
        let oneLine: CGSize
    }

    var placements: [String: Placement] = [:]
}
