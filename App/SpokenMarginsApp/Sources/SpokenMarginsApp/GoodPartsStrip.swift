import SessionKit
import SwiftUI

/// The article drawn to scale on the "Find the good parts" sheet (#5475, Design "Strip"): its chapters as segments in
/// proportion to their length, hatched from the first appendix, with the stops as plum numbered dots above it. In Ask the
/// dots are a moving picture of what will happen (they rise, hold and fade, every 4.8 s; still under Reduce Motion); in
/// Paste they are dashed empty circles; in Preview and Manage they sit at the real places and rise in once. VoiceOver reads
/// it as one element.
struct GoodPartsStrip: View {
    enum Dots: Equatable {
        /// Five example stops, animated.
        case demo
        /// Five empty dashed circles: the AI hasn't answered yet.
        case waiting
        /// The real stops, as shares of the article, in order.
        case placed([Double])
    }

    let strip: GoodPartsStripModel
    let dots: Dots

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    static let demoPlaces: [Double] = [0.12, 0.31, 0.55, 0.71, 0.90]
    private static let dotSize: CGFloat = 24
    private static let stem: CGFloat = 2
    private static let barHeight: CGFloat = 10
    private static let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .bottomLeading) {
                    segments(width: width)
                    dotLayer(width: width)
                }
            }
            .frame(height: Self.dotSize + Self.stem + 14 + Self.barHeight)
            labels
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(GoodPartsSheetWords.stripAccessibilityLabel)
        .task(id: dots) { await rise() } // cancelled when the dots change or the strip goes
    }

    // MARK: Segments

    private func segments(width: CGFloat) -> some View {
        let usable = max(0, width - Self.gap * CGFloat(max(0, strip.segments.count - 1)))
        return HStack(spacing: Self.gap) {
            ForEach(Array(strip.segments.enumerated()), id: \.offset) { _, segment in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(AppColors.border)
                    .overlay { if segment.hatched { Hatching().stroke(AppColors.secondaryText.opacity(0.45), lineWidth: 1) } }
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                    .frame(width: max(1, usable * segment.width), height: Self.barHeight)
            }
        }
    }

    @ViewBuilder
    private var labels: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Text("Start")
                if let start = strip.appendixStart {
                    Text("Appendices")
                        .offset(x: min(proxy.size.width * start, max(0, proxy.size.width - 80)))
                }
            }
            .font(.caption2)
            .foregroundStyle(AppColors.secondaryText)
        }
        .frame(height: 14)
    }

    // MARK: Dots

    @ViewBuilder
    private func dotLayer(width: CGFloat) -> some View {
        switch dots {
        case .demo:
            ForEach(Array(Self.demoPlaces.enumerated()), id: \.offset) { index, place in
                dot(number: index + 1, filled: true)
                    .offset(x: x(place, width), y: risenOffset)
                    .opacity(reduceMotion || risen ? 1 : 0)
                    .motionAnimation(demoAnimation(index), value: risen)
            }
        case .waiting:
            ForEach(Array(Self.demoPlaces.enumerated()), id: \.offset) { _, place in
                dot(number: nil, filled: false)
                    .offset(x: x(place, width), y: -(Self.barHeight + 8))
            }
        case .placed(let places):
            ForEach(Array(places.enumerated()), id: \.offset) { index, place in
                dot(number: index + 1, filled: true)
                    .offset(x: x(place, width), y: risenOffset)
                    .opacity(reduceMotion || risen ? 1 : 0)
                    .motionAnimation(.easeOut(duration: 0.3).delay(Double(index) * 0.08), value: risen)
            }
        }
    }

    private var risenOffset: CGFloat {
        reduceMotion || risen ? -(Self.barHeight + 8) : -Self.barHeight
    }

    private func x(_ place: Double, _ width: CGFloat) -> CGFloat {
        min(max(0, width * place - Self.dotSize / 2), max(0, width - Self.dotSize))
    }

    private func dot(number: Int?, filled: Bool) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if filled {
                    Circle().fill(AppColors.plum)
                } else {
                    Circle().strokeBorder(AppColors.plum, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                }
                if let number {
                    Text("\(number)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                }
            }
            .frame(width: Self.dotSize, height: Self.dotSize)
            Rectangle().fill(filled ? AppColors.plum : .clear).frame(width: Self.stem, height: 8)
        }
    }

    /// Ask's loop: each dot rises 0.25 s after the one before, holds, fades, and the picture repeats every 4.8 s.
    private func demoAnimation(_ index: Int) -> Animation {
        .easeOut(duration: 0.35).delay(Double(index) * 0.25)
    }

    private func rise() async {
        guard !reduceMotion else { return }
        risen = false
        try? await Task.sleep(for: .milliseconds(50))
        risen = true
        guard case .demo = dots else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3.6))
            guard !Task.isCancelled else { return }
            risen = false
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            risen = true
        }
    }
}

/// Diagonal lines for the appendix segments.
private struct Hatching: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 4
        }
        return path
    }
}
