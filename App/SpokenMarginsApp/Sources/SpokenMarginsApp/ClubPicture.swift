import SessionKit
import SwiftUI

/// The picture at the top of the New book club and Join sheets (#1799, Design "New book club sheet" and "Join sheet";
/// the owner's "consents should use graphics and small animations, not text blocks", 2026-12-01). Three spots on a
/// soft green panel: your phone, the locked box, and your friends. A Margin chip leaves one side, the lock pulses, and a
/// chip reaches the other side, on a 3.2 s loop. Join draws it reversed: the chips come from the friends to you.
///
/// Reduce Motion stills it: both chips sit halfway along their paths. The motion is worked out from the clock in a
/// `TimelineView`, so no SwiftUI animation runs. VoiceOver reads it as one image with `ClubWords.pictureAccessibility`.
/// The friends' "?" faces are coloured only to tell them apart; no colour carries meaning.
struct ClubPicture: View {
    /// Join's direction: friends on the leading side, you on the trailing side.
    var reversed: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The Design's loop length.
    static let loopSeconds: Double = 3.2
    static let height: CGFloat = 150

    var body: some View {
        GeometryReader { proxy in
            if reduceMotion {
                scene(size: proxy.size, phase: nil)
            } else {
                // 30 frames a second is smooth for a chip this size and halves the redraws of a ProMotion screen.
                TimelineView(AnimationTimelineSchedule(minimumInterval: 1.0 / 30.0)) { context in
                    let elapsed = context.date.timeIntervalSinceReferenceDate
                    scene(size: proxy.size, phase: elapsed.truncatingRemainder(dividingBy: Self.loopSeconds) / Self.loopSeconds)
                }
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ClubWords.pictureAccessibility)
        .accessibilityAddTraits(.isImage)
    }

    // MARK: Layout

    /// The three spots' centres along the panel, as fractions of its width.
    private static let leadingX: CGFloat = 0.17
    private static let middleX: CGFloat = 0.5
    private static let trailingX: CGFloat = 0.84
    /// The icons' centre line and the labels' line, in points from the top.
    private static let iconY: CGFloat = 62
    private static let labelY: CGFloat = 130

    /// The whole picture at one moment of the loop. `phase` runs 0..<1; nil is the still picture.
    private func scene(size: CGSize, phase: Double?) -> some View {
        let width = size.width
        let leading = width * Self.leadingX
        let middle = width * Self.middleX
        let trailing = width * Self.trailingX
        let first = Self.chip(onFirstLegAt: phase)
        let second = Self.chip(onSecondLegAt: phase)
        return ZStack {
            Group {
                if reversed { friends } else { you }
            }
            .position(x: leading, y: Self.iconY)
            lockedBox
                .scaleEffect(Self.lockScale(at: phase))
                .position(x: middle, y: Self.iconY)
            Group {
                if reversed { you } else { friends }
            }
            .position(x: trailing, y: Self.iconY)

            MarginChip()
                .opacity(first.opacity)
                .position(x: leading + (middle - leading) * first.progress, y: Self.iconY)
            MarginChip()
                .opacity(second.opacity)
                .position(x: middle + (trailing - middle) * second.progress, y: Self.iconY)

            label(reversed ? ClubWords.pictureLabels.friends : ClubWords.pictureLabels.phone)
                .position(x: leading, y: Self.labelY)
            label(ClubWords.pictureLabels.box)
                .position(x: middle, y: Self.labelY)
            label(reversed ? ClubWords.pictureLabels.phone : ClubWords.pictureLabels.friends)
                .position(x: trailing, y: Self.labelY)
        }
    }

    // MARK: Timing

    /// Where a chip is along its leg (0 at the start, 1 at the end) and how visible it is.
    struct ChipState: Equatable {
        var progress: CGFloat
        var opacity: Double
    }

    /// The first leg, phone to box (or friends to box): 0 to 0.4 of the loop. Still: halfway, shown.
    static func chip(onFirstLegAt phase: Double?) -> ChipState {
        leg(phase, from: 0.0, to: 0.4)
    }

    /// The second leg, box to friends (or box to you): 0.55 to 0.95 of the loop, after the lock's pulse.
    static func chip(onSecondLegAt phase: Double?) -> ChipState {
        leg(phase, from: 0.55, to: 0.95)
    }

    /// The lock grows a little and settles while the chip is inside the box: 0.4 to 0.55 of the loop.
    static func lockScale(at phase: Double?) -> CGFloat {
        guard let phase, phase >= 0.4, phase < 0.55 else { return 1 }
        let t = (phase - 0.4) / 0.15
        return 1 + 0.12 * CGFloat(sin(t * .pi))
    }

    private static func leg(_ phase: Double?, from start: Double, to end: Double) -> ChipState {
        guard let phase else { return ChipState(progress: 0.5, opacity: 1) }
        guard phase >= start, phase < end else { return ChipState(progress: 0, opacity: 0) }
        let t = (phase - start) / (end - start)
        let eased = t * t * (3 - 2 * t)
        // Fades in over the first sixth of the leg and out over the last, so a chip never pops in or out.
        let opacity = min(1, min(t, 1 - t) * 6)
        return ChipState(progress: CGFloat(eased), opacity: opacity)
    }

    // MARK: Pieces

    private var you: some View {
        Text(ClubWords.you)
            .font(.headline.weight(.bold))
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .foregroundStyle(AppColors.onEvergreen)
            .frame(width: 52, height: 52)
            .background(Circle().fill(AppColors.evergreen))
    }

    private var lockedBox: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(AppColors.evergreen)
            .frame(width: 64, height: 64)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 1)
            }
    }

    /// Three "?" seats for the friends you haven't invited yet; Join shows the two already there.
    private var friends: some View {
        let colors = reversed ? [AppColors.plum, AppColors.ochre] : [AppColors.plum, AppColors.ochre, AppColors.secondaryText]
        let offsets: [CGSize] = reversed
            ? [CGSize(width: 0, height: -24), CGSize(width: 0, height: 24)]
            : [CGSize(width: 10, height: -38), CGSize(width: -14, height: 0), CGSize(width: 10, height: 38)]
        return ZStack {
            ForEach(colors.indices, id: \.self) { index in
                UnknownFace(color: colors[index])
                    .offset(offsets[index])
            }
        }
        .frame(width: 60, height: 100)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize()
    }
}

/// A friend not yet known: a small coloured circle with a "?".
private struct UnknownFace: View {
    let color: Color

    var body: some View {
        Image(systemName: "questionmark")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(AppColors.onEvergreen)
            .frame(width: 28, height: 28)
            .background(Circle().fill(color))
            .overlay { Circle().stroke(AppColors.panel, lineWidth: 2) }
    }
}

/// The travelling Margin: a little card with the ochre edge Margins carry elsewhere.
private struct MarginChip: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(AppColors.ochre.opacity(0.3))
            .overlay(alignment: .leading) {
                UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, style: .continuous)
                    .fill(AppColors.ochre)
                    .frame(width: 5)
            }
            .frame(width: 34, height: 22)
    }
}
