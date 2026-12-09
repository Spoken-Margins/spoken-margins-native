import SwiftUI
import WidgetKit

/// The app icon's mark (#5621): a page with its curl, and four voice bars. Drawn from the icon's 32 × 32 unit
/// coordinates and scaled to fit, so no asset catalog is needed. In a tinted face the page takes the face's primary
/// colour and the bars its accent; in full colour the page is bone and the bars coral.
struct RecordMarginMark: View {
    static let bone = Color(red: 0xF7 / 255, green: 0xF2 / 255, blue: 0xE3 / 255)
    static let coral = Color(red: 0xFF / 255, green: 0x91 / 255, blue: 0x7A / 255)

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let fullColor = renderingMode == .fullColor
        ZStack {
            MarkPage()
                .fill(fullColor ? Self.bone : Color.primary)
            MarkBars()
                .fill(fullColor ? Self.coral : Color.primary)
                .widgetAccentable()
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Maps the mark's 32-unit coordinates into a rect, keeping it square and centred.
private struct MarkUnits {
    let origin: CGPoint
    let scale: CGFloat

    init(_ rect: CGRect) {
        let side = min(rect.width, rect.height)
        scale = side / 32
        origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
    }
}

/// The page and its curl: the two page paths of the icon's SVG, as they are.
struct MarkPage: Shape {
    func path(in rect: CGRect) -> Path {
        let u = MarkUnits(rect)
        var path = Path()
        // M3.5 6.2 C9.8 5.4 14.6 7.1 17 10.4 V24.6 C14.2 22.8 9.4 22.2 3.5 23 Z
        path.move(to: u.point(3.5, 6.2))
        path.addCurve(to: u.point(17, 10.4), control1: u.point(9.8, 5.4), control2: u.point(14.6, 7.1))
        path.addLine(to: u.point(17, 24.6))
        path.addCurve(to: u.point(3.5, 23), control1: u.point(14.2, 22.8), control2: u.point(9.4, 22.2))
        path.closeSubpath()
        // M3.5 25.2 C9.4 24.4 14.2 25 17 26.9 V28.8 C14.2 26.9 9.4 26.3 3.5 27.1 Z
        path.move(to: u.point(3.5, 25.2))
        path.addCurve(to: u.point(17, 26.9), control1: u.point(9.4, 24.4), control2: u.point(14.2, 25))
        path.addLine(to: u.point(17, 28.8))
        path.addCurve(to: u.point(3.5, 27.1), control1: u.point(14.2, 26.9), control2: u.point(9.4, 26.3))
        path.closeSubpath()
        return path
    }
}

/// The four voice bars: 2.2 units wide, rounded, at x 18.8, 21.9, 25.0 and 28.1.
struct MarkBars: Shape {
    static let bars: [(x: CGFloat, y: CGFloat, height: CGFloat)] = [(18.8, 13.6, 4.8), (21.9, 10, 12), (25, 6.5, 19), (28.1, 11, 10)]

    func path(in rect: CGRect) -> Path {
        let u = MarkUnits(rect)
        var path = Path()
        for bar in Self.bars {
            let corner = u.point(bar.x, bar.y)
            let frame = CGRect(x: corner.x, y: corner.y, width: 2.2 * u.scale, height: bar.height * u.scale)
            path.addRoundedRect(in: frame, cornerSize: CGSize(width: 1.1 * u.scale, height: 1.1 * u.scale))
        }
        return path
    }
}
