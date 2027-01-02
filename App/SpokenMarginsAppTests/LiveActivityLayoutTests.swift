import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #1940: the Lock Screen card's control row came to about 420 pt, wider than the Lock Screen, and the fit of the
/// fix was arithmetic. These tests lay the real card out at the narrowest Lock Screen width, at the default text
/// size and at the largest one, and attach each rendering so a run's result bundle holds the screenshots.
@MainActor
final class LiveActivityLayoutTests: XCTestCase {
    /// The Live Activity's width on a 375 pt-wide phone, the narrowest iOS 26 runs on (16 pt of it is the card's own
    /// padding on each side).
    private static let narrowestCardWidth: CGFloat = 343
    /// The system may cut off a Lock Screen Live Activity taller than this.
    private static let lockScreenHeightLimit: CGFloat = 160

    /// The card's own padding around its content.
    private static let horizontalPadding: CGFloat = 16
    private static let verticalPadding: CGFloat = 10
    /// The narrowest Lock Screen's content width.
    private static let narrowestContentWidth: CGFloat = 311

    private static let radius = Gate2ControlSize.capture / 2
    /// The Margin circle sits in the card's bottom trailing corner.
    private static var micCentre: CGFloat { narrowestCardWidth - horizontalPadding - radius }
    private static var bookmarkCentre: CGFloat { micCentre - Gate2ControlSize.capture - Gate2ControlSize.captureGap }

    private static func micMiddle(_ image: UIImage) -> CGFloat { image.size.height - verticalPadding - radius }

    private func state(status: String) -> Gate2LiveActivityAttributes.ContentState {
        Gate2LiveActivityAttributes.ContentState(
            title: "The Long Title of an Episode That Runs Past One Line",
            chapterTitle: "Chapter 4: A Chapter Title Long Enough to Need Shrinking",
            nextChapterTitle: "Chapter 5: What Comes Next",
            nextChapterId: "chapter-5",
            nextNavigationKind: .sourceChapter,
            status: status,
            phase: "itemPlayback",
            progressPercent: 42,
            isRecording: false,
            availableCommands: ["skimBackward", "skimForward", "beginInterjection"],
            skimForwardDestinationMs: 3_725_000,
            skimBackwardDestinationMs: 3_605_000,
            offersMark: true
        )
    }

    func testTheControlRowFitsTheNarrowestLockScreenAtEveryTextSize() throws {
        for card in [state(status: "paused")] + lockScreenCards {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let rendered = try render(card, size: size)
                XCTAssertLessThanOrEqual(
                    rendered.width, Self.narrowestCardWidth + 0.5,
                    "\(describe(card)) at \(size): the card is wider than the Lock Screen, so a control is cut off"
                )
            }
        }
    }

    /// The controls sit under the titles (#3692), so a card over the limit would lose them. The paused prompt shares the
    /// chapter line, and the titles stop growing at xxxLarge, so this holds at every text size (#3857).
    func testEveryCardFitsTheLockScreenHeightAtEveryTextSize() throws {
        for card in [state(status: "paused")] + lockScreenCards {
            for size in [DynamicTypeSize.large, .xLarge, .xxLarge, .xxxLarge, .accessibility5] {
                let rendered = try render(card, size: size)
                XCTAssertLessThanOrEqual(
                    rendered.height, Self.lockScreenHeightLimit, "\(describe(card)) at \(size): the system may cut the card off"
                )
            }
        }
    }

    /// #3692: the Skims and the two large circles share the narrowest Lock Screen's width.
    func testTheControlRowFitsTheNarrowestContentWidth() {
        XCTAssertLessThanOrEqual(Gate2ControlSize.rowWidth, Self.narrowestContentWidth)
        XCTAssertGreaterThanOrEqual(Gate2ControlSize.skim, 44)
        XCTAssertGreaterThanOrEqual(Gate2ControlSize.capture, 64)
    }

    /// #3692: the bookmark and the Margin control are side by side and the same large size, on every card that offers
    /// them, with or without Skims.
    func testTheBookmarkSitsBesideTheMarginCircle() throws {
        for card in [startNoSkims, startWithSkims] {
            let image = try renderImage(card, size: .large)
            let middle = Self.micMiddle(image)
            let name = describe(card)
            for centre in [Self.micCentre, Self.bookmarkCentre] {
                XCTAssertTrue(try isFilled(image, x: centre, y: middle - Self.radius + 8), "\(name): no circle at \(centre)")
                XCTAssertFalse(
                    try isFilled(image, x: centre - Self.radius + 3, y: middle - Self.radius + 3),
                    "\(name): a corner is drawn, not a circle"
                )
            }
            XCTAssertFalse(try isFilled(image, x: Self.micCentre - Self.radius - 3, y: middle), "\(name): the gap is gone")
        }
    }

    /// Start and finish must differ without colour (#3692, #4764): a soft fill with a bright ring against a solid white
    /// disc, and the microphone against the checkmark. Both are read as brightness, so the check holds for a red-green
    /// colourblind listener too. Both are read at the same place: the control does not move when recording starts.
    func testStartAndFinishDifferByFillAndRing() throws {
        let start = try renderImage(startNoSkims, size: .large)
        let finish = try renderImage(recordingOnLockScreen, size: .large)
        let soft = Self.radius - 8
        let ring = Self.radius - 1

        XCTAssertLessThan(try red(start, x: Self.micCentre, y: Self.micMiddle(start) - soft), 0.4, "start should be a soft fill")
        XCTAssertGreaterThan(try red(finish, x: Self.micCentre, y: Self.micMiddle(finish) - soft), 0.9, "finish should be solid white")
        XCTAssertGreaterThan(try red(start, x: Self.micCentre, y: Self.micMiddle(start) - ring), 0.6, "start should have its ring")
    }

    /// #4764: nothing is written under the glyph, which reaches about 16 pt from the centre; the ring starts at 32 pt.
    func testNoCaptionUnderTheMarginGlyph() throws {
        for (card, finishes) in [(startNoSkims, false), (recordingOnLockScreen, true)] {
            let image = try renderImage(card, size: .large)
            let pixels = try PixelBuffer(image)
            let middle = Self.micMiddle(image)
            var marks = 0
            for y in stride(from: middle + 21, through: middle + 28, by: 0.5) {
                for x in stride(from: Self.micCentre - 12, through: Self.micCentre + 12, by: 0.5) {
                    let red = pixels.red(x: x, y: y)
                    if finishes ? red < 0.4 : red > 0.6 { marks += 1 }
                }
            }
            XCTAssertEqual(marks, 0, "\(describe(card)): something is drawn under the glyph")
        }
    }

    /// #4764: at the largest text size the glyph stops growing at AX1, so it stays inside the ring.
    func testTheMarginGlyphStaysInsideTheRingAtTheLargestTextSize() throws {
        let image = try renderImage(startNoSkims, size: .accessibility5)
        let middle = Self.micMiddle(image)
        XCTAssertLessThan(try red(image, x: Self.micCentre - 27, y: middle), 0.4, "the glyph reaches the ring on the left")
        XCTAssertLessThan(try red(image, x: Self.micCentre + 27, y: middle), 0.4, "the glyph reaches the ring on the right")
        XCTAssertGreaterThan(try red(image, x: Self.micCentre, y: middle - Self.radius + 1), 0.6, "the ring is gone")
    }

    /// With no Margin to start, the two circles' space stays empty.
    func testNoCaptureCirclesWhenTheCommandIsUnavailable() throws {
        var card = state(status: "playing")
        card.availableCommands.removeAll { $0 == "beginInterjection" }
        let image = try renderImage(card, size: .large)
        for centre in [Self.micCentre, Self.bookmarkCentre] {
            XCTAssertFalse(try isFilled(image, x: centre, y: Self.micMiddle(image)))
        }
    }

    /// #6478: a Skim summary takes the Margin command away and gives it back with no tap. Nothing else may move.
    func testSkimsDoNotMoveWhenTheCaptureCirclesComeAndGo() throws {
        var without = startWithSkims
        without.availableCommands.removeAll { $0 == "beginInterjection" }
        let present = try renderImage(startWithSkims, size: .large)
        let absent = try renderImage(without, size: .large)
        XCTAssertEqual(present.size.height, absent.size.height, "the card changed height")
        XCTAssertEqual(
            try leadingStrip(present).pngData(), try leadingStrip(absent).pngData(), "the Skims or the titles moved"
        )
    }

    /// The part of the card holding the two Skims and the start of the titles.
    private func leadingStrip(_ image: UIImage) throws -> UIImage {
        let width = Self.horizontalPadding + 2 * Gate2ControlSize.skim + Gate2ControlSize.rowSpacing
        let rect = CGRect(x: 0, y: 0, width: width * image.scale, height: image.size.height * image.scale)
        return UIImage(cgImage: try XCTUnwrap(try XCTUnwrap(image.cgImage).cropping(to: rect)))
    }

    /// The Skim arrows stay inside their circles at every text size. Measured as the drawn arrows' extent, not byte for
    /// byte: a taller header moves the row by a fraction of a point, which changes the antialiasing and nothing else.
    func testTheSkimArrowsDoNotGrowWithTheTextSize() throws {
        var card = startWithSkims
        card.skimForwardDestinationMs = nil
        card.skimBackwardDestinationMs = nil
        let small = try firstSkimArrows(renderImage(card, size: .large))
        let large = try firstSkimArrows(renderImage(card, size: .accessibility5))

        XCTAssertEqual(large.width, small.width, accuracy: 1)
        XCTAssertEqual(large.height, small.height, accuracy: 1)
        for arrows in [small, large] {
            XCTAssertLessThan(
                hypot(arrows.width, arrows.height) / 2, Gate2ControlSize.skim / 2, "the arrows reach past the circle"
            )
        }
    }

    /// The bright pixels' bounding box in the first Skim circle, which is measured from the card's bottom.
    private func firstSkimArrows(_ image: UIImage) throws -> CGSize {
        let pixels = try PixelBuffer(image)
        let radius = Gate2ControlSize.skim / 2
        let centre = CGPoint(x: Self.horizontalPadding + radius, y: Self.micMiddle(image))
        var xs: [CGFloat] = []
        var ys: [CGFloat] = []
        for y in stride(from: centre.y - radius, to: centre.y + radius, by: 0.5) {
            for x in stride(from: centre.x - radius, to: centre.x + radius, by: 0.5) where pixels.red(x: x, y: y) > 0.6 {
                xs.append(x)
                ys.append(y)
            }
        }
        let width = try XCTUnwrap(xs.max()) - (try XCTUnwrap(xs.min()))
        let height = try XCTUnwrap(ys.max()) - (try XCTUnwrap(ys.min()))
        return CGSize(width: width, height: height)
    }

    /// A Shared Margin's buttons take the full width: where the gap beside the column would be, Dismiss is drawn.
    func testASharedMarginTakesTheFullWidth() throws {
        var card = state(status: "playing")
        card.sharedMarginSenderLabel = "Sam"
        let image = try renderImage(card, size: .large)
        XCTAssertTrue(try isFilled(image, x: Self.micCentre - Self.radius - 2, y: image.size.height - Self.verticalPadding - 19))
    }

    /// #1508: the owner saw the card's progress bar out of step with playback and asked for it to go. If any pixel of
    /// the card still follows `progressPercent`, a card at 5% and one at 95% would differ.
    func testTheCardShowsNoPlaybackProgress() throws {
        for status in ["playing", "paused"] {
            var early = state(status: status)
            early.progressPercent = 5
            var late = state(status: status)
            late.progressPercent = 95
            let earlyPNG = try XCTUnwrap(try renderImage(early, size: .large).pngData())
            let latePNG = try XCTUnwrap(try renderImage(late, size: .large).pngData())
            XCTAssertEqual(earlyPNG, latePNG, "\(status): the card still draws playback progress")
        }
    }

    // The cards the Lock Screen really gets. Its policy keeps only start and finish Margin and the two skims, and drops
    // the skims while recording (`Gate2CompactControlController.swift:108-119, 637-647`), so it has no play or skip
    // circles (#4764).
    private var lockScreenCards: [Gate2LiveActivityAttributes.ContentState] {
        [startNoSkims, startWithSkims, recordingOnLockScreen]
    }

    private var startNoSkims: Gate2LiveActivityAttributes.ContentState {
        var card = state(status: "playing")
        card.availableCommands = ["beginInterjection"]
        card.skimForwardDestinationMs = nil
        card.skimBackwardDestinationMs = nil
        return card
    }

    private var startWithSkims: Gate2LiveActivityAttributes.ContentState {
        var card = state(status: "playing")
        card.availableCommands = ["skimBackward", "skimForward", "beginInterjection"]
        return card
    }

    private var recordingOnLockScreen: Gate2LiveActivityAttributes.ContentState {
        var card = state(status: "recording")
        card.isRecording = true
        card.availableCommands = ["finishInterjection"]
        card.skimForwardDestinationMs = nil
        card.skimBackwardDestinationMs = nil
        return card
    }

    private func describe(_ card: Gate2LiveActivityAttributes.ContentState) -> String {
        "\(card.status) [\(card.availableCommands.joined(separator: ", "))]"
    }

    /// The card's background has a red channel of 0.08 and the softest control fill about 0.2.
    private func isFilled(_ image: UIImage, x: CGFloat, y: CGFloat) throws -> Bool {
        try red(image, x: x, y: y) > 0.16
    }

    private func red(_ image: UIImage, x: CGFloat, y: CGFloat) throws -> CGFloat {
        let cgImage = try XCTUnwrap(image.cgImage)
        let origin = CGRect(x: Int(x * image.scale), y: Int(y * image.scale), width: 1, height: 1)
        let pixel = try XCTUnwrap(cgImage.cropping(to: origin))
        var rgba = [UInt8](repeating: 0, count: 4)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGFloat(rgba[0]) / 255
    }

    /// The image's pixels read once, for a scan over many points.
    private struct PixelBuffer {
        let width: Int
        let height: Int
        let scale: CGFloat
        let rgba: [UInt8]

        init(_ image: UIImage) throws {
            let cgImage = try XCTUnwrap(image.cgImage)
            width = cgImage.width
            height = cgImage.height
            scale = image.scale
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            rgba = bytes
        }

        /// Row 0 is the top: a bitmap context drawn this way keeps the image's own row order in memory.
        func red(x: CGFloat, y: CGFloat) -> CGFloat {
            let column = min(max(Int(x * scale), 0), width - 1)
            let row = min(max(Int(y * scale), 0), height - 1)
            return CGFloat(rgba[(row * width + column) * 4]) / 255
        }
    }

    private func render(_ state: Gate2LiveActivityAttributes.ContentState, size: DynamicTypeSize) throws -> CGSize {
        try renderImage(state, size: size).size
    }

    private func renderImage(_ state: Gate2LiveActivityAttributes.ContentState, size: DynamicTypeSize) throws -> UIImage {
        let card = Gate2LiveActivityView(state: state, isStale: false)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        let renderer = ImageRenderer(content: card)
        renderer.proposedSize = ProposedViewSize(width: Self.narrowestCardWidth, height: nil)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage, "the card did not render")
        let attachment = XCTAttachment(image: image)
        attachment.name = "live-activity-\(state.status)-\(size)-\(Int(image.size.width))x\(Int(image.size.height))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return image
    }
}
