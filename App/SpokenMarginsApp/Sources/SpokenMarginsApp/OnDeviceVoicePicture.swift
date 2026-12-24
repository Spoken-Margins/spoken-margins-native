import SwiftUI

/// The picture on "Before you listen" (#5597): what the On-Device Voice does, shown instead of told, so it reads the
/// same in any language. Inside a phone outline, a page becomes a voice and the voice becomes sound, one step lit at a
/// time. Outside the outline, past a dashed edge, Wi-Fi is struck through: reading needs no internet and sends nothing
/// away. That holds in code: James, Lily and Jasper render on the device (`SessionKitSupertonic`). Voices other than
/// Jasper arrive by a one-time download the listener starts in Settings › Voices, so the picture says "works offline",
/// never "never touched the internet".
///
/// Only speaking is drawn. Transcribing a spoken Margin is a different permission (Apple's Speech Recognition prompt)
/// and gets its own picture there; drawing it here would suggest Agree turns it on.
///
/// With Reduce Motion on, every step is lit and nothing moves. VoiceOver reads one label instead of the symbols.
struct OnDeviceVoicePicture: View {
    static let accessibilityLabel = "The voice reads to you inside your phone. Once it is on your phone it works without the internet, and nothing it reads is sent away."

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Step: CaseIterable { case page, voice, sound }

    /// Ease to the next step, then hold it long enough to see.
    static let stepAnimation = Animation.easeInOut(duration: 0.45).delay(0.75)
    static let stepDuration = Duration.milliseconds(1200)

    var body: some View {
        Group {
            if reduceMotion {
                scene(lit: nil)
            } else {
                // Not PhaseAnimator: it animated the sheet's own first layout into the picture's position, so the
                // picture sat on the paragraph for a second (#5991). Only each step's brightness and size animate.
                LoopingPhases(Step.allCases, duration: { _ in Self.stepDuration }) { step in
                    scene(lit: step)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("terms.onDeviceVoice.picture")
    }

    /// `lit` nil lights every step (Reduce Motion).
    private func scene(lit: Step?) -> some View {
        ZStack(alignment: .topTrailing) {
            phone(lit: lit)
                .padding(12)
                .background(
                    // secondaryText, not the faint hairline token: this edge carries "nothing leaves", so it needs
                    // non-text contrast against the sheet.
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(AppColors.secondaryText, style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
                )
                .padding(.top, 16)
                .padding(.trailing, 34)
            Image(systemName: "wifi.slash")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(AppColors.secondaryText)
        }
        .fixedSize()
    }

    private func phone(lit: Step?) -> some View {
        HStack(spacing: 10) {
            step(.page, lit: lit) {
                Image(systemName: "doc.text")
            }
            arrow(towards: .voice, lit: lit)
            step(.voice, lit: lit) {
                // The voice itself, as a chip: the one thing on this screen the listener is agreeing to.
                Image(systemName: "waveform")
                    .foregroundStyle(AppColors.onEvergreen)
                    .frame(width: 40, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppColors.evergreen))
            }
            arrow(towards: .sound, lit: lit)
            step(.sound, lit: lit) {
                Image(systemName: "speaker.wave.2.fill")
            }
        }
        .font(.system(size: 22, weight: .medium))
        .foregroundStyle(AppColors.evergreen)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .padding(.horizontal, 18)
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

    /// Brightness and size, not a colour change, say which step is working: it reads the same to every eye.
    private func step<Symbol: View>(_ step: Step, lit: Step?, @ViewBuilder symbol: () -> Symbol) -> some View {
        let isLit = lit == nil || lit == step
        return symbol()
            .frame(minWidth: 30)
            .phaseStep(Self.stepAnimation) { lighting in
                lighting
                    .scaleEffect(isLit && lit != nil ? 1.14 : 1)
                    .opacity(isLit ? 1 : 0.4)
            }
    }

    private func arrow(towards step: Step, lit: Step?) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .bold))
            .phaseStep(Self.stepAnimation) { $0.opacity(lit == nil || lit == step ? 1 : 0.4) }
    }
}
