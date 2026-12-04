import SessionKit
import SwiftUI

/// What lining up does, shown when a meeting (or the door's practice) ends (#4678 Design, section 5): three transcript
/// lines drawn as bars, and the listener's own earliest Margin settling onto the middle one. Drawn straight on the ended
/// card. The speakers are letters and the lines are bars, never made-up names or words. It plays a 4-second cycle twice
/// and rests landed; under Reduce Motion only the landed frame shows.
struct LiveSessionLineUpPicture: View {
    let chip: LiveSessionLineUpPreview.Chip
    /// A practice's times are a few seconds in, a meeting's are its clock.
    let isPractice: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt: Date?
    @State private var played = false

    private static let cycle: TimeInterval = 4
    private static let cycles: Double = 2
    /// When in the cycle the chip appears above, and when it has landed.
    private static let appears = 0.15
    private static let lands = 0.55

    private struct Line {
        let time: String
        let speaker: String
        let width: CGFloat
    }

    private var lines: [Line] {
        let times = isPractice ? ["0:08", "0:12", "0:19"] : ["12:38", "12:40", "12:44"]
        return [
            Line(time: times[0], speaker: "A", width: 150),
            Line(time: times[1], speaker: "B", width: 118),
            Line(time: times[2], speaker: "A", width: 170),
        ]
    }

    var body: some View {
        Group {
            // A still frame once it has played, or under Reduce Motion: no timeline left drawing frames.
            if reduceMotion || played {
                frame(landed: 1)
            } else {
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { context in
                    frame(landed: landed(at: context.date))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your Margins move onto the line of the transcript where they were said.")
        .accessibilityAddTraits(.isImage)
        .task {
            guard startedAt == nil else { return }
            startedAt = Date()
            try? await Task.sleep(for: .seconds(Self.cycle * Self.cycles))
            played = true
        }
    }

    /// How far the chip has come: 0 not yet shown, 0 to 0.3 fading in above, 0.3 to 1 sliding into place.
    private func landed(at date: Date) -> Double {
        guard !reduceMotion, !played else { return 1 }
        guard let startedAt else { return 0 }
        let phase = date.timeIntervalSince(startedAt).truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
        let progress = min(1, max(0, (phase - Self.appears) / (Self.lands - Self.appears)))
        return progress * progress * (3 - 2 * progress)
    }

    private func frame(landed: Double) -> some View {
        let fade = min(1, landed / 0.3)
        let slide = max(0, (landed - 0.3) / 0.7)
        return VStack(alignment: .leading, spacing: 0) {
            row(lines[0], tint: 0)
            row(lines[1], tint: slide, landed: true)
            HStack(alignment: .top, spacing: 4) {
                ElbowShape()
                    .stroke(AppColors.ochre, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 10, height: 14)
                MarginPinChip(isSpoken: chip.isSpoken, text: chip.text)
            }
            .padding(.leading, 48)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .opacity(fade)
            .offset(y: -34 * (1 - slide))
            row(lines[2], tint: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `landed` is the line the Margin settles on: its time is white, because the secondary colour of the other lines
    /// measures 4.1:1 on its tint (`tintedFillPairs`, "line-up picture landed line").
    private func row(_ line: Line, tint: Double, landed: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(line.time)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(landed ? Color.white : AppColors.watchSecondary)
                .frame(minWidth: 40, alignment: .leading)
            Text(line.speaker)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.16), in: Circle())
            Capsule()
                .fill(AppColors.watchSecondary.opacity(0.28))
                .frame(maxWidth: line.width, maxHeight: 6)
            Spacer(minLength: 0)
        }
        .frame(height: 30)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppColors.listeningAccent.opacity(0.14))
                .opacity(tint))
    }
}

/// The ochre elbow from the transcript line down to the Margin that landed on it.
private struct ElbowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 1))
        return path
    }
}
