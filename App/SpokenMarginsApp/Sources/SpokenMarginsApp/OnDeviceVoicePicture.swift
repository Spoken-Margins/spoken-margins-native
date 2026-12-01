import SwiftUI

/// The picture on "Before you listen" (#5597): what the On-Device Voice is, shown instead of told, so it reads the
/// same in any language. A phone outline holds two lanes that take turns: a page becoming sound (the voice reads) and
/// a voice becoming a page (a spoken Margin is written down). Outside the outline, past a dashed edge, Wi-Fi is struck
/// through: nothing in either lane leaves the phone. Both claims hold in code: James, Lily and Jasper render on the
/// device, and Margins are transcribed by Apple's on-device `SpeechTranscriber` (`SpeechLiveInputSession`).
///
/// With Reduce Motion on, both lanes show at once and nothing moves. VoiceOver reads one label instead of six
/// symbols.
struct OnDeviceVoicePicture: View {
    static let accessibilityLabel = "The voice works inside your phone. It reads text aloud and writes down what you say. Neither goes to the internet."

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Lane: CaseIterable { case speak, transcribe }

    var body: some View {
        Group {
            if reduceMotion {
                scene(active: nil)
            } else {
                PhaseAnimator(Lane.allCases) { lane in
                    scene(active: lane)
                } animation: { _ in
                    // Ease over to the other lane, then hold it long enough to read the symbols.
                    .easeInOut(duration: 0.7).delay(1.6)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("terms.onDeviceVoice.picture")
    }

    /// `active` nil shows both lanes lit (Reduce Motion).
    private func scene(active: Lane?) -> some View {
        ZStack(alignment: .topTrailing) {
            phone(active: active)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        // The hairline token: faint by design, darker under Increase Contrast.
                        .strokeBorder(AppColors.border, style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
                )
                .padding(.top, 14)
                .padding(.trailing, 26)
            Image(systemName: "wifi.slash")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(AppColors.secondaryText)
        }
        .fixedSize()
    }

    private func phone(active: Lane?) -> some View {
        VStack(spacing: 12) {
            lane(from: "doc.text", to: "speaker.wave.2.fill", isLit: active == nil || active == .speak)
            lane(from: "mic.fill", to: "doc.text", isLit: active == nil || active == .transcribe)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 22)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(AppColors.softGreen)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(AppColors.evergreen, lineWidth: 2)
        )
        .overlay(alignment: .top) {
            // The phone's speaker slot, so the outline reads as a phone and not a card.
            Capsule()
                .fill(AppColors.evergreen)
                .frame(width: 24, height: 4)
                .padding(.top, 6)
        }
    }

    private func lane(from source: String, to result: String, isLit: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: source)
                .frame(width: 30)
            Image(systemName: "arrow.right")
                .font(.system(size: 13, weight: .bold))
                .offset(x: isLit && !reduceMotion ? 3 : 0)
            Image(systemName: result)
                .frame(width: 30)
                .scaleEffect(isLit && !reduceMotion ? 1.12 : 1)
        }
        .font(.system(size: 22, weight: .medium))
        .foregroundStyle(AppColors.evergreen)
        // Dimming, not a colour change, tells which lane is working: it reads the same to every eye.
        .opacity(isLit ? 1 : 0.35)
    }
}
