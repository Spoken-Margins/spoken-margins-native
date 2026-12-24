import SwiftUI
import SessionKit

// "Grow your notes" (#6004): the two pictures on "And the next ones?" and on a grown folder's page in Settings, and the
// pictured choice that holds them. Drawn here in SwiftUI from the Design's `#one` and `#many` symbols (the ink journeys'
// line, card and paper), not exported as PNGs: one drawing serves light, dark and every size (Default taken on #6004).

/// One of the two pictures. Three frames (1, 2, then 3 cards; a note per Margin adds a page with each card), played once,
/// 0.5 s a frame, like a flipbook, then held. Under Reduce Motion only the last frame shows.
struct GrowNotesPicture: View {
    let shape: GrownNotesShape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = 1

    static let frameCount = 3
    static let frameDuration: Duration = .milliseconds(500)
    /// The Design's view box.
    static let box = CGSize(width: 160, height: 190)

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.box.width, size.height / Self.box.height)
            context.translateBy(x: (size.width - Self.box.width * scale) / 2, y: (size.height - Self.box.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let shown = reduceMotion ? Self.frameCount : frame
            switch shape {
            case .item: GrowNotesInk.drawPerItem(in: &context, cards: shown)
            case .margin: GrowNotesInk.drawPerMargin(in: &context, pages: shown)
            }
        }
        .aspectRatio(Self.box.width / Self.box.height, contentMode: .fit)
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion, frame < Self.frameCount else { return }
            while frame < Self.frameCount {
                do { try await Task.sleep(for: Self.frameDuration) } catch { return }
                frame += 1
            }
        }
    }
}

/// The ink journeys' pieces, in the Design's 160 × 190 coordinates.
enum GrowNotesInk {
    /// The card's fill: the Design's `--cd`, a pale ochre (light) or a deep one (dark). No text sits on it.
    static let cardFill = AppColors.dynamicColor(AppDynamicRGB(
        light: .init(red: 1.0, green: 0.94, blue: 0.75),
        dark: .init(red: 0.35, green: 0.28, blue: 0.13)
    ))
    static var ink: Color { AppColors.text }
    static var paper: Color { AppColors.panel }
    static var ochre: Color { AppColors.ochre }

    private static func stroke(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private static func polygon(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    /// A page with its top-right corner folded.
    private static func page(in context: inout GraphicsContext, _ rect: CGRect, fold: CGFloat, width: CGFloat) {
        let outline = polygon([
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX - fold, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY + fold), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ])
        context.fill(outline, with: .color(paper))
        context.stroke(outline, with: .color(ink), style: stroke(width))
        var corner = Path()
        corner.move(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        corner.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY + fold))
        corner.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        context.stroke(corner, with: .color(ink), style: stroke(width * 0.8))
    }

    /// A Margin: the bulb card, centred on `center`.
    private static func card(in context: inout GraphicsContext, at center: CGPoint, scale: CGFloat = 1) {
        var card = context
        card.translateBy(x: center.x, y: center.y)
        card.scaleBy(x: scale, y: scale)
        let body = Path(roundedRect: CGRect(x: -35, y: -15, width: 70, height: 30), cornerRadius: 6)
        card.fill(body, with: .color(cardFill))
        card.stroke(body, with: .color(ink), style: stroke(3))
        let bulb = Path(ellipseIn: CGRect(x: -25.5, y: -9.5, width: 13, height: 13))
        card.fill(bulb, with: .color(ochre))
        card.stroke(bulb, with: .color(ink), style: stroke(2))
        var base = Path()
        base.move(to: CGPoint(x: -21.5, y: 7))
        base.addLine(to: CGPoint(x: -16.5, y: 7))
        card.stroke(base, with: .color(ink), style: stroke(2.5))
        var wave = Path()
        for (x, half) in [(-4.0, 4.0), (3, 8), (10, 5), (17, 8), (24, 3)] {
            wave.move(to: CGPoint(x: x, y: -half))
            wave.addLine(to: CGPoint(x: x, y: half))
        }
        card.stroke(wave, with: .color(ochre), style: stroke(3))
    }

    /// An arc over the top of the chord from `start` to `end`, the larger way round (SVG's `A r r 0 1 1`).
    private static func arcOverTop(from start: CGPoint, to end: CGPoint, radius: CGFloat) -> Path {
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let half = abs(end.x - start.x) / 2
        let center = CGPoint(x: mid.x, y: mid.y - (radius * radius - half * half).squareRoot())
        let from = atan2(start.y - center.y, start.x - center.x)
        var to = atan2(end.y - center.y, end.x - center.x)
        while to < from { to += 2 * .pi }
        var path = Path()
        let steps = 24
        for step in 0...steps {
            let angle = from + (to - from) * CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// The podcast mark, centred on `center`.
    private static func pod(in context: inout GraphicsContext, at center: CGPoint, scale: CGFloat = 1) {
        var pod = context
        pod.translateBy(x: center.x, y: center.y)
        pod.scaleBy(x: scale, y: scale)
        pod.fill(Path(ellipseIn: CGRect(x: -5, y: -10, width: 10, height: 10)), with: .color(ink))
        pod.fill(polygon([CGPoint(x: -4, y: 3), CGPoint(x: 4, y: 3), CGPoint(x: 2, y: 16), CGPoint(x: -2, y: 16)]), with: .color(ink))
        pod.stroke(arcOverTop(from: CGPoint(x: -8, y: 4), to: CGPoint(x: 8, y: 4), radius: 12), with: .color(ochre), style: stroke(3))
        pod.stroke(arcOverTop(from: CGPoint(x: -13, y: 10), to: CGPoint(x: 13, y: 10), radius: 20), with: .color(ink), style: stroke(3))
    }

    /// "A note per source": one paper, the cards going into it.
    static func drawPerItem(in context: inout GraphicsContext, cards: Int) {
        page(in: &context, CGRect(x: 28, y: 12, width: 104, height: 168), fold: 22, width: 4)
        pod(in: &context, at: CGPoint(x: 60, y: 42))
        for (index, y) in [84.0, 119, 154].enumerated() where index < cards {
            card(in: &context, at: CGPoint(x: 80, y: y))
        }
    }

    /// "A note per Margin": the item's note at the top, and each card on its own page linked to it.
    static func drawPerMargin(in context: inout GraphicsContext, pages: Int) {
        let offsets: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 86, y: 0), CGPoint(x: 43, y: 58)]
        let ends: [CGPoint] = [CGPoint(x: 40, y: 98), CGPoint(x: 120, y: 98), CGPoint(x: 80, y: 142)]
        var links = Path()
        for end in ends.prefix(pages) {
            links.move(to: CGPoint(x: 80, y: 50))
            links.addLine(to: end)
        }
        context.stroke(links, with: .color(ink), style: stroke(3))
        page(in: &context, CGRect(x: 58, y: 6, width: 44, height: 58), fold: 12, width: 3.5)
        pod(in: &context, at: CGPoint(x: 80, y: 38.4), scale: 0.8)
        for offset in offsets.prefix(pages) {
            page(in: &context, CGRect(x: 9 + offset.x, y: 74 + offset.y, width: 56, height: 52), fold: 10, width: 3.5)
            card(in: &context, at: CGPoint(x: 37 + offset.x, y: 104 + offset.y), scale: 0.64)
        }
    }
}

/// The two pictured buttons: side by side, stacked at accessibility sizes. Ticked: a 2.5 pt evergreen outline, a check
/// badge and a semibold label, so colour never carries it alone. With `selected` nil neither is ticked (an older folder).
struct GrowNotesShapeChoice: View {
    let selected: GrownNotesShape?
    /// An older folder's page (#5551): the file name each choice gives the example Margin, under its label. Nil elsewhere.
    var names: [GrownNotesShape: String]? = nil
    /// An older folder's page draws the pictures smaller (#5551); nil keeps the first-run size.
    var drawingHeight: CGFloat? = nil
    /// Added to each picture's VoiceOver hint, on an older folder's page (#5551).
    var extraHint: String? = nil
    let choose: (GrownNotesShape) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            ForEach([GrownNotesShape.item, .margin], id: \.self) { shape in
                GrowNotesShapeButton(
                    shape: shape, isSelected: selected == shape, name: names?[shape], drawingHeight: drawingHeight,
                    extraHint: extraHint
                ) { choose(shape) }
            }
        }
    }
}

struct GrowNotesShapeButton: View {
    let shape: GrownNotesShape
    let isSelected: Bool
    var name: String? = nil
    var drawingHeight: CGFloat? = nil
    var extraHint: String? = nil
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func title(_ shape: GrownNotesShape) -> String {
        switch shape {
        case .item: "A note per source"
        case .margin: "A note per Margin"
        }
    }

    static func detail(_ shape: GrownNotesShape) -> String {
        switch shape {
        case .item: "All your Margins on one episode or article share a note."
        case .margin: "Each gets its own note, linked to its episode or article."
        }
    }

    /// An older folder's page at the accessibility sizes draws a full-width row with no picture (#5551).
    private var isRow: Bool { drawingHeight != nil && dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        Button(action: action) {
            Group {
                if isRow {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        mark
                        VStack(alignment: .leading, spacing: 4) {
                            label
                            nameLine
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(14)
                } else {
                    VStack(spacing: 8) {
                        GrowNotesPicture(shape: shape)
                            .frame(height: drawingHeight ?? (dynamicTypeSize.isAccessibilitySize ? 104 : 236))
                        label
                        nameLine
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 14)
                }
            }
            .frame(maxWidth: .infinity)
            .background(AppColors.bone, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(isSelected ? AppColors.evergreen : AppColors.border, lineWidth: isSelected ? 2.5 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if !isRow { mark.padding(9) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title(shape))
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("growNotes.shape.\(shape.rawValue)")
    }

    private var accessibilityHint: String {
        [Self.detail(shape), extraHint, name].compactMap { $0 }.joined(separator: " ")
    }

    private var label: some View {
        Text(Self.title(shape))
            .font(.callout.weight(isSelected ? .semibold : .medium))
            .foregroundStyle(AppColors.text)
            .multilineTextAlignment(isRow ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The file name this choice gives the example Margin; it rises in when it arrives.
    @ViewBuilder
    private var nameLine: some View {
        if let name {
            Text(name)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(isRow ? .leading : .center)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
        }
    }

    /// The tick on the chosen picture; an empty ring on one not chosen, so a pair with nothing ticked reads as a
    /// choice (#5551).
    @ViewBuilder
    private var mark: some View {
        if isSelected {
            Image(systemName: "checkmark")
                .accessibilityHidden(true)
                .font(.system(size: 12, weight: .bold)) // fixed, to stay inside the circle at large sizes (#6886)
                .foregroundStyle(AppColors.onEvergreen)
                .frame(width: 26, height: 26)
                .background(AppColors.evergreen, in: Circle())
        } else {
            Circle()
                .strokeBorder(AppColors.secondaryText, lineWidth: 2)
                .frame(width: 24, height: 24)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
        }
    }
}
