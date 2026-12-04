import SessionKit
import SwiftUI

/// The picture that leads Live session's setup (#4678 Design, section 2): a meeting's clock with a written and a spoken
/// Margin landing on it as the playhead passes. Drawn shapes only, never made-up words or times on the pins. It plays a
/// 6-second cycle twice and rests on the last frame; under Reduce Motion only the last frame shows.
struct LiveSessionSetupPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var startedAt: Date?
    /// Set once both cycles have played, so the timeline stops drawing frames.
    @State private var played = false

    private static let cycle: TimeInterval = 6
    private static let cycles: Double = 2
    /// The playhead's run across the line, as a fraction of its width.
    private static let playheadFrom = 0.04
    private static let playheadTo = 0.72
    private static let writtenAt = 0.30
    private static let spokenAt = 0.64
    /// When in the cycle each chip rises, and how long it takes.
    private static let writtenRisesAt = 0.30
    private static let spokenRisesAt = 0.66
    private static let rise: TimeInterval = 0.45

    private var height: CGFloat { dynamicTypeSize.isAccessibilitySize ? 140 : 150 }

    var body: some View {
        Group {
            // A still frame once it has played, or under Reduce Motion: no timeline left drawing frames.
            if reduceMotion || played {
                frame(phase: Self.cycle)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { context in
                    frame(phase: phase(at: context.date))
                }
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your Margins land on the meeting's clock as you take them.")
        .accessibilityAddTraits(.isImage)
        .task {
            guard startedAt == nil else { return }
            startedAt = Date()
            try? await Task.sleep(for: .seconds(Self.cycle * Self.cycles))
            played = true
        }
    }

    /// Seconds into the current cycle; the last frame once the cycles are played or under Reduce Motion.
    private func phase(at date: Date) -> TimeInterval {
        guard !reduceMotion, !played else { return Self.cycle }
        guard let startedAt else { return 0 }
        let elapsed = date.timeIntervalSince(startedAt)
        guard elapsed < Self.cycle * Self.cycles else { return Self.cycle }
        return elapsed.truncatingRemainder(dividingBy: Self.cycle)
    }

    /// 0 before a chip rises, 1 once it has, eased between.
    private func risen(_ phase: TimeInterval, at fraction: Double) -> Double {
        let begins = Self.cycle * fraction
        let progress = min(1, max(0, (phase - begins) / Self.rise))
        return progress * progress * (3 - 2 * progress)
    }

    private func frame(phase: TimeInterval) -> some View {
        GeometryReader { proxy in
            let inset: CGFloat = 18
            let lineWidth = max(0, proxy.size.width - inset * 2)
            let lineY: CGFloat = height == 150 ? 104 : 100
            let playhead = Self.playheadFrom + (Self.playheadTo - Self.playheadFrom) * min(1, phase / Self.cycle)
            let x = { (fraction: Double) in inset + lineWidth * fraction }
            ZStack(alignment: .topLeading) {
                // The meeting's clock: the line, the part already played, and the playhead.
                Rectangle().fill(AppColors.border)
                    .frame(width: lineWidth, height: 2)
                    .position(x: inset + lineWidth / 2, y: lineY)
                Rectangle().fill(AppColors.evergreen)
                    .frame(width: lineWidth * playhead, height: 2)
                    .position(x: inset + lineWidth * playhead / 2, y: lineY)
                pin(spoken: false, stem: 12, shown: risen(phase, at: Self.writtenRisesAt))
                    .position(x: x(Self.writtenAt), y: pinCentre(lineY: lineY, stem: 12))
                pin(spoken: true, stem: 46, shown: risen(phase, at: Self.spokenRisesAt))
                    .position(x: x(Self.spokenAt), y: pinCentre(lineY: lineY, stem: 46))
                Circle().fill(AppColors.evergreen)
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(AppColors.softGreen, lineWidth: 4))
                    .position(x: x(playhead), y: lineY)
                if !dynamicTypeSize.isAccessibilitySize {
                    ForEach(Array(["0:00", "15:00", "30:00", "45:00"].enumerated()), id: \.offset) { index, label in
                        Text(label)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppColors.secondaryText)
                            .position(x: x(Double(index) / 3), y: lineY + 18)
                    }
                }
            }
        }
    }

    /// The pin's centre, so its dot sits on the line: a 26 pt chip, the stem, then half of the 8 pt dot below the stem.
    private func pinCentre(lineY: CGFloat, stem: CGFloat) -> CGFloat {
        let height = 26 + stem + 4
        return lineY + 4 - height / 2
    }

    /// A Margin pinned to the clock: the chip on a stem that ends in a dot on the line. Its stem and dot stay; the chip
    /// rises 8 pt and fades in.
    private func pin(spoken: Bool, stem: CGFloat, shown: Double) -> some View {
        VStack(spacing: 0) {
            MarginPinChip(isSpoken: spoken)
                .frame(height: 26)
                .opacity(shown)
                .offset(y: (1 - shown) * 8)
            Rectangle().fill(AppColors.ochre).frame(width: 2, height: stem)
            Circle().fill(AppColors.ochre).frame(width: 8, height: 8).padding(.top, -4)
        }
    }
}

/// A Margin drawn as a chip, the way the setup and ended pictures show one (#4678): the capture colour with an ochre bar
/// down its left side, holding a waveform for a spoken Margin or a pencil for a written one, then the listener's own
/// words when there are some. The chip is always the light capture colour, so it is drawn in the light appearance.
struct MarginPinChip: View {
    let isSpoken: Bool
    var text: String?

    var body: some View {
        HStack(spacing: 6) {
            if isSpoken {
                HStack(alignment: .center, spacing: 2) {
                    ForEach(Array([6.0, 12, 9, 14, 7, 10].enumerated()), id: \.offset) { _, height in
                        Capsule().fill(AppColors.ochreText).frame(width: 2.5, height: height)
                    }
                }
            } else {
                Image(systemName: "pencil")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppColors.ochreText)
            }
            if let text {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(AppColors.interjectText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if !isSpoken {
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(AppColors.interjectText.opacity(0.35)).frame(width: 22, height: 3)
                    Capsule().fill(AppColors.interjectText.opacity(0.35)).frame(width: 14, height: 3)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(minHeight: 26)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10, style: .continuous)
                .fill(AppColors.ochre)
                .frame(width: 3)
        }
        .environment(\.colorScheme, .light)
        .accessibilityHidden(true)
    }
}
