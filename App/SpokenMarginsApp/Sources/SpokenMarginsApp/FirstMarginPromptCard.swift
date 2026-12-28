import SwiftUI

/// #2852: the one prompt a new listener sees, since #5602 at the first natural pause in what they picked rather than as
/// audio starts. Tapping it is Add a Margin; the microphone explanation and the written fallback belong to that flow. It
/// never comes back after a tap, a dismiss, or a first Margin. Listening glass, not cream: cream means a Margin.
struct FirstMarginPromptCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.firstRunGuide) private var firstRunGuide
    var compact: Bool?

    var body: some View {
        FirstMarginPromptCardBody(compact: compact, onTap: model.addFirstMargin) {
            model.dismissFirstMarginPrompt()
            firstRunGuide?.promptDismissed()
        }
    }
}

/// The card itself, with its actions passed in, so a layout test can draw it at any text size without a model (#6368).
///
/// At accessibility sizes it is one line to tap: the headline alone, full width, wrapping and never cut off. At
/// accessibility5 the microphone disc and the second line squeezed "Say what you're thinking" into a column too narrow
/// for "thinking", so it was cut off ("Say what you're t…") while the card still took a third of the screen (Test Desk
/// on 2d259c93c). The disc and "It stays pinned to this moment." stay at every other size; VoiceOver hears both lines
/// at every size.
struct FirstMarginPromptCardBody: View {
    /// The one-line form, when the caller has decided it; nil follows the text size the card is drawn at.
    var compact: Bool?
    let onTap: () -> Void
    let onDismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    static let headline = "Say what you're thinking"
    static let detail = "It stays pinned to this moment."

    /// The largest text the card is drawn at when pinned above a text item's page (#6368): the headline then wraps to two
    /// lines on the narrowest iPhone, and the page keeps its room. In the page (audio) it follows the listener's size.
    static let largestPinnedTypeSize: DynamicTypeSize = .accessibility1

    private var isCompact: Bool { compact ?? dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    if !isCompact {
                        Image(systemName: "mic.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(AppColors.interjectText)
                            .frame(width: 38, height: 38)
                            .background(AppColors.listeningAccent, in: Circle())
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.headline)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        if !isCompact {
                            Text(Self.detail)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(Self.headline). \(Self.detail)")
            // VoiceOver listeners double-tap, so the hint says what happens (#5036).
            .accessibilityHint("Opens recording.")
            .accessibilityIdentifier("playback.firstMargin.prompt")
            Button(action: onDismiss) {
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

/// The pinned card at the largest text size whose words fit whole in the height offered (#7080). On its side on an
/// iPhone SE the pane is narrow and short: at `largestPinnedTypeSize` the headline took three lines and the cap hid the
/// third. Only when even the smallest doesn't fit does the card scroll. A listener at an accessibility size keeps the
/// one-line form at every step: a smaller size alone would bring the microphone disc and the second line back.
struct PinnedFirstMarginPromptFit<Card: View>: View {
    @ViewBuilder let card: (_ compact: Bool) -> Card
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ViewThatFits(in: .vertical) {
            sized(FirstMarginPromptCardBody.largestPinnedTypeSize)
            sized(.xxxLarge)
            sized(.xLarge)
            sized(.large)
            ScrollView { sized(.large) }
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func sized(_ largest: DynamicTypeSize) -> some View {
        card(dynamicTypeSize.isAccessibilitySize).dynamicTypeSize(...largest)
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
