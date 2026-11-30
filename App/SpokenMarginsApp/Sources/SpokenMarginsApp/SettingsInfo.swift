import SessionKit
import SwiftUI

/// The ⓘ at a Settings row's trailing edge (#5339). It shows or hides that row's explanation and does nothing else:
/// it is its own borderless 44 pt button, so a tap on it never reaches the row's control. The symbol's shape carries
/// the state (outline hidden, filled shown), never colour alone.
struct SettingsInfoButton: View {
    let topic: SettingsInfoTopic
    @Binding var info: SettingsInfoDisclosure

    var body: some View {
        let isShown = info.isShown(topic)
        Button {
            withMotion { info.toggle(topic) }
        } label: {
            Image(systemName: isShown ? "info.circle.fill" : "info.circle")
                .font(.body)
                .foregroundStyle(AppColors.evergreen)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("More about \(topic.rowName)")
        .accessibilityValue(isShown ? "Shown" : "Hidden")
        .accessibilityHint("Shows or hides an explanation.")
        .accessibilityIdentifier("settings.info.\(topic.rawValue)")
    }
}

/// A Settings row whose explanation sits behind ⓘ (#5339): the control and ⓘ on one line, the row's short privacy
/// line (when it has one) always in view under them, and the full explanation under that only while it is shown.
/// The words are the row's own, unchanged; nothing is stored, so a relaunch hides them again.
struct SettingsExplained<Control: View>: View {
    let topic: SettingsInfoTopic
    @Binding var info: SettingsInfoDisclosure
    let explanation: String
    let control: Control

    init(
        topic: SettingsInfoTopic,
        info: Binding<SettingsInfoDisclosure>,
        explanation: String,
        @ViewBuilder control: () -> Control
    ) {
        self.topic = topic
        self._info = info
        self.explanation = explanation
        self.control = control()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                control
                    .frame(maxWidth: .infinity, alignment: .leading)
                SettingsInfoButton(topic: topic, info: $info)
            }
            // The short line comes from SessionKit, so the four rows that keep one in view are pinned by a host test.
            if let privacyLine = topic.privacyLine {
                Text(privacyLine)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if info.isShown(topic) {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.info.\(topic.rawValue).text")
            }
        }
    }
}
