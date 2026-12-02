import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// The four drawings of the pick screen's tiles (#5602), copied from the Design's mockup symbols `#i-pod`, `#i-art`,
/// `#i-pdf` and `#i-how` (viewBox 160×104). One visual size, 1.5 pt `border` strokes and one accent each: cream and
/// `ochre` only where a Margin is drawn, `plum` only for the tour's person. Three of them move a little (the podcast's
/// arcs, the tour's playhead and waveform); under Reduce Motion they rest. Hidden from VoiceOver: the tile says it.
struct FirstRunTileArt: View {
    let tile: FirstRunGuide.Tile
    /// The podcast and article tiles dim while offline.
    var dimmed = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moves: Bool { !reduceMotion && (tile == .podcast || tile == .howItWorks) }

    var body: some View {
        TimelineView(AnimationTimelineSchedule(paused: !moves)) { context in
            let time = moves ? context.date.timeIntervalSinceReferenceDate : nil
            Canvas { canvas, size in
                canvas.scaleBy(x: size.width / 160, y: size.height / 104)
                switch tile {
                case .podcast: Self.drawPodcast(in: &canvas, time: time)
                case .article: Self.drawArticle(in: &canvas)
                case .document: Self.drawDocument(in: &canvas)
                case .howItWorks: Self.drawTour(in: &canvas, time: time)
                }
            }
        }
        .aspectRatio(160 / 104, contentMode: .fit)
        .opacity(dimmed ? 0.45 : 1)
        .accessibilityHidden(true)
    }

    // MARK: Colours the mockup draws with

    private enum Ink {
        static let micGround = Color(red: 0x17 / 255, green: 0x39 / 255, blue: 0x2F / 255)
        static let micLime = Color(red: 0xDB / 255, green: 0xED / 255, blue: 0x8D / 255)
        static let cream = Color(red: 0xFF / 255, green: 0xF0 / 255, blue: 0xBE / 255)
        static let ink = Color(red: 0x14 / 255, green: 0x1A / 255, blue: 0x14 / 255)
        /// The Margin mark's stroke: a shape on the tile, never text.
        static let marginMark = AppColors.ochre
        static let ochreDeep = Color(red: 0x8C / 255, green: 0x54 / 255, blue: 0x00 / 255)
    }

    private static let stroke = StrokeStyle(lineWidth: 1.5)

    private static func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> Path {
        Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
    }

    private static func rotated(_ path: Path, degrees: Double, around center: CGPoint) -> Path {
        path.applying(CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: -center.x, y: -center.y))
    }

    private static func card(_ canvas: inout GraphicsContext, _ path: Path, fill: Color, stroke strokeColor: Color = AppColors.border) {
        canvas.fill(path, with: .color(fill))
        canvas.stroke(path, with: .color(strokeColor), style: stroke)
    }

    private static func line(_ canvas: inout GraphicsContext, _ rect: CGRect, _ color: Color, opacity: Double = 1) {
        canvas.fill(roundedRect(rect, rect.height / 2), with: .color(color.opacity(opacity)))
    }

    /// A 0…1 phase of a loop `period` seconds long.
    private static func phase(_ time: TimeInterval?, period: Double, delay: Double = 0) -> Double? {
        guard let time else { return nil }
        let value = (time - delay).truncatingRemainder(dividingBy: period) / period
        return value < 0 ? value + 1 : value
    }

    /// 0 → 1 → 0 across one loop.
    private static func triangle(_ x: Double) -> Double { 1 - abs(1 - 2 * x) }
    /// A pulse that fades fast, then eases back.
    private static func fade(_ x: Double) -> Double { 1 - 0.8 * (1 - pow(1 - x, 2)) }
    private static func easeInOut(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }

    // MARK: Drawings

    private static func drawPodcast(in canvas: inout GraphicsContext, time: TimeInterval?) {
        card(&canvas, rotated(roundedRect(CGRect(x: 28, y: 24, width: 56, height: 56), 10), degrees: -12, around: CGPoint(x: 56, y: 52)), fill: AppColors.panel)
        card(&canvas, rotated(roundedRect(CGRect(x: 76, y: 24, width: 56, height: 56), 10), degrees: 11, around: CGPoint(x: 104, y: 52)), fill: AppColors.panel)
        card(&canvas, roundedRect(CGRect(x: 47, y: 16, width: 66, height: 66), 13), fill: Ink.micGround)
        canvas.fill(roundedRect(CGRect(x: 74, y: 30, width: 12, height: 22), 6), with: .color(Ink.micLime))
        var stand = Path()
        stand.move(to: CGPoint(x: 68, y: 45))
        stand.addCurve(to: CGPoint(x: 80, y: 57), control1: CGPoint(x: 68, y: 51.63), control2: CGPoint(x: 73.37, y: 57))
        stand.addCurve(to: CGPoint(x: 92, y: 45), control1: CGPoint(x: 86.63, y: 57), control2: CGPoint(x: 92, y: 51.63))
        stand.move(to: CGPoint(x: 80, y: 57)); stand.addLine(to: CGPoint(x: 80, y: 64))
        stand.move(to: CGPoint(x: 74, y: 65)); stand.addLine(to: CGPoint(x: 86, y: 65))
        let round = StrokeStyle(lineWidth: 3, lineCap: .round)
        canvas.stroke(stand, with: .color(Ink.micLime), style: round)
        var arcs = Path()
        // Two r16 arcs over a 22 pt chord, bulging out from the mic.
        arcs.move(to: CGPoint(x: 62, y: 34)); arcs.addQuadCurve(to: CGPoint(x: 62, y: 56), control: CGPoint(x: 53.2, y: 45))
        arcs.move(to: CGPoint(x: 98, y: 34)); arcs.addQuadCurve(to: CGPoint(x: 98, y: 56), control: CGPoint(x: 106.8, y: 45))
        // The mockup's 2.4 s ease-out fade loop.
        let opacity: Double = phase(time, period: 2.4).map(fade) ?? 1
        canvas.stroke(arcs, with: .color(Ink.micLime.opacity(opacity)), style: round)
    }

    private static func drawArticle(in canvas: inout GraphicsContext) {
        card(&canvas, roundedRect(CGRect(x: 40, y: 10, width: 76, height: 86), 9), fill: AppColors.panel)
        line(&canvas, CGRect(x: 51, y: 21, width: 46, height: 7), AppColors.text)
        line(&canvas, CGRect(x: 51, y: 34, width: 34, height: 5), AppColors.secondaryText, opacity: 0.5)
        let image = roundedRect(CGRect(x: 51, y: 45, width: 54, height: 20), 5)
        canvas.fill(image, with: .color(AppColors.softGreen))
        canvas.stroke(image, with: .color(AppColors.border), style: StrokeStyle(lineWidth: 1))
        line(&canvas, CGRect(x: 51, y: 71, width: 54, height: 4), AppColors.secondaryText, opacity: 0.35)
        line(&canvas, CGRect(x: 51, y: 80, width: 40, height: 4), AppColors.secondaryText, opacity: 0.35)
        canvas.fill(Path(ellipseIn: CGRect(x: 99, y: 63, width: 34, height: 34)), with: .color(AppColors.evergreen))
        // The link glyph on the evergreen disc.
        var glyph = canvas.resolve(Image(systemName: "link"))
        glyph.shading = .color(AppColors.onEvergreen)
        canvas.draw(glyph, in: CGRect(x: 105, y: 69, width: 22, height: 22))
    }

    private static func drawDocument(in canvas: inout GraphicsContext) {
        var behind = canvas
        behind.opacity = 0.8
        card(&behind, rotated(roundedRect(CGRect(x: 58, y: 12, width: 66, height: 82), 8), degrees: 7, around: CGPoint(x: 91, y: 53)), fill: AppColors.panel)
        var page = Path()
        page.move(to: CGPoint(x: 46, y: 12)); page.addLine(to: CGPoint(x: 90, y: 12)); page.addLine(to: CGPoint(x: 106, y: 28))
        page.addLine(to: CGPoint(x: 106, y: 90))
        page.addQuadCurve(to: CGPoint(x: 100, y: 96), control: CGPoint(x: 106, y: 96))
        page.addLine(to: CGPoint(x: 46, y: 96))
        page.addQuadCurve(to: CGPoint(x: 40, y: 90), control: CGPoint(x: 40, y: 96))
        page.addLine(to: CGPoint(x: 40, y: 18))
        page.addQuadCurve(to: CGPoint(x: 46, y: 12), control: CGPoint(x: 40, y: 12))
        page.closeSubpath()
        card(&canvas, page, fill: AppColors.panel)
        var fold = Path()
        fold.move(to: CGPoint(x: 90, y: 12)); fold.addLine(to: CGPoint(x: 90, y: 24))
        fold.addQuadCurve(to: CGPoint(x: 94, y: 28), control: CGPoint(x: 90, y: 28))
        fold.addLine(to: CGPoint(x: 106, y: 28))
        card(&canvas, fold, fill: AppColors.softGreen)
        line(&canvas, CGRect(x: 50, y: 34, width: 44, height: 4), AppColors.secondaryText, opacity: 0.4)
        canvas.fill(roundedRect(CGRect(x: 47, y: 45, width: 54, height: 13), 3), with: .color(Ink.cream))
        line(&canvas, CGRect(x: 51, y: 49.5, width: 44, height: 4), Ink.ink, opacity: 0.55)
        line(&canvas, CGRect(x: 50, y: 65, width: 46, height: 4), AppColors.secondaryText, opacity: 0.4)
        line(&canvas, CGRect(x: 50, y: 74, width: 36, height: 4), AppColors.secondaryText, opacity: 0.4)
        canvas.fill(roundedRect(CGRect(x: 31, y: 42, width: 4.5, height: 19), 2.2), with: .color(AppColors.ochre))
        card(&canvas, roundedRect(CGRect(x: 104, y: 40, width: 44, height: 26), 13), fill: Ink.cream, stroke: Ink.marginMark)
        let bars: [(x: Double, y: Double, height: Double)] = [(113, 49, 8), (119, 46, 14), (125, 50, 6), (131, 47, 12), (137, 50, 6)]
        for (x, y, height) in bars {
            canvas.fill(roundedRect(CGRect(x: x, y: y, width: 3, height: height), 1.5), with: .color(Ink.ochreDeep))
        }
    }

    private static func drawTour(in canvas: inout GraphicsContext, time: TimeInterval?) {
        // The playhead slides 50 pt to the Margin and the played line grows with it; under Reduce Motion it rests there.
        let slide: Double = phase(time, period: 2.6).map(triangle).map(easeInOut) ?? 1
        let headX = 32 + 50 * slide
        var track = Path(); track.move(to: CGPoint(x: 22, y: 80)); track.addLine(to: CGPoint(x: 138, y: 80))
        canvas.stroke(track, with: .color(AppColors.border), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        var played = Path(); played.move(to: CGPoint(x: 22, y: 80)); played.addLine(to: CGPoint(x: headX, y: 80))
        canvas.stroke(played, with: .color(AppColors.evergreen), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        let head = Path(ellipseIn: CGRect(x: headX - 8, y: 72, width: 16, height: 16))
        canvas.fill(head, with: .color(AppColors.evergreen))
        canvas.stroke(head, with: .color(AppColors.softGreen), style: StrokeStyle(lineWidth: 3))
        var tick = Path(); tick.move(to: CGPoint(x: 82, y: 58)); tick.addLine(to: CGPoint(x: 82, y: 68))
        canvas.stroke(tick, with: .color(AppColors.ochre), style: StrokeStyle(lineWidth: 2.5))
        card(&canvas, roundedRect(CGRect(x: 44, y: 14, width: 96, height: 46), 13), fill: Ink.cream, stroke: Ink.marginMark)
        canvas.fill(Path(ellipseIn: CGRect(x: 54, y: 28, width: 20, height: 20)), with: .color(AppColors.plum))
        canvas.fill(Path(ellipseIn: CGRect(x: 60.4, y: 31.4, width: 7.2, height: 7.2)), with: .color(.white))
        var shoulders = Path()
        shoulders.move(to: CGPoint(x: 57.5, y: 44.5))
        shoulders.addCurve(to: CGPoint(x: 64, y: 38.5), control1: CGPoint(x: 57.5, y: 41.2), control2: CGPoint(x: 60.4, y: 38.5))
        shoulders.addCurve(to: CGPoint(x: 70.5, y: 44.5), control1: CGPoint(x: 67.6, y: 38.5), control2: CGPoint(x: 70.5, y: 41.2))
        shoulders.closeSubpath()
        canvas.fill(shoulders, with: .color(.white))
        // The Margin's waveform pulses, bars 0.15 s apart (1.1 s loop).
        let bars: [(x: Double, height: Double)] = [(81, 10), (88, 20), (95, 14), (102, 24), (109, 12), (116, 18), (123, 8)]
        for (index, bar) in bars.enumerated() {
            // Separate steps keep the type checker fast (an inline closure here timed out the build).
            let delay = Double(index) * 0.15
            let rise: Double = phase(time, period: 1.1, delay: delay).map(triangle) ?? 1
            let scale: Double = 0.55 + 0.45 * rise
            let height = bar.1 * scale
            canvas.fill(roundedRect(CGRect(x: bar.0, y: 38 - height / 2, width: 3.4, height: height), 1.7), with: .color(Ink.ink))
        }
    }
}
