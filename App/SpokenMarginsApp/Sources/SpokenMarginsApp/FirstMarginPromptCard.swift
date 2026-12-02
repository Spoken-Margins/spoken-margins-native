import SwiftUI

/// #2852: the one prompt a new listener sees, since #5602 at the first natural pause in what they picked rather than as
/// audio starts. Tapping it is Add a Margin; the microphone explanation and the written fallback belong to that flow. It
/// never comes back after a tap, a dismiss, or a first Margin. Listening glass, not cream: cream means a Margin.
struct FirstMarginPromptCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.firstRunGuide) private var firstRunGuide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: model.addFirstMargin) {
                HStack(spacing: 12) {
                    Image(systemName: "mic.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppColors.listeningBackground)
                        .frame(width: 38, height: 38)
                        .background(AppColors.listeningAccent, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Say what you're thinking").font(.headline).foregroundStyle(.white)
                        Text("It stays pinned to this moment.")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.watchSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // VoiceOver listeners double-tap, so the hint says what happens (#5036).
            .accessibilityHint("Opens recording.")
            .accessibilityIdentifier("playback.firstMargin.prompt")
            Button {
                model.dismissFirstMarginPrompt()
                firstRunGuide?.promptDismissed()
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("playback.firstMargin.dismiss")
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12))
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppColors.listeningAccent.opacity(0.35), lineWidth: 0.75)
        }
        .opacity(risen ? 1 : 0)
        .offset(y: risen || reduceMotion ? 0 : 10)
        .onAppear { withMotion(.easeOut(duration: 0.45)) { risen = true } }
    }
}

/// The ring on Add a Margin while the prompt shows (#5602): 3 pt `ochre` with a 3 pt `listeningBackground` gap,
/// pulsing every 1.6 s; still under Reduce Motion.
struct FirstMarginRing: ViewModifier {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    func body(content: Content) -> some View {
        content.overlay {
            if isOn {
                RoundedRectangle(cornerRadius: 11)
                    .stroke(AppColors.ochre, lineWidth: 3)
                    .padding(-6)
                    .background {
                        RoundedRectangle(cornerRadius: 9).stroke(AppColors.listeningBackground, lineWidth: 3).padding(-3)
                    }
                    .opacity(reduceMotion ? 1 : (pulse ? 0.35 : 1))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear {
                        guard !reduceMotion else { return }
                        withMotion(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
                    }
                    .onDisappear { pulse = false }
            }
        }
    }
}
