import SwiftUI

/// What the record button is called, to the eye and to Voice Control (#3849). VoiceOver reads `spoken`. Voice Control
/// matches what a listener says against the button's input labels, and "Tap Add a Margin" has to find it, so the
/// words drawn on the button, at either text size, are among them.
enum MarginRecordNames {
    static let spoken = "Record a Margin"

    static func visible(accessibilitySize: Bool) -> String { accessibilitySize ? "Record" : "Add a Margin" }

    /// The first label is the one Voice Control shows when it numbers or names controls.
    static let inputLabels = [visible(accessibilitySize: false), spoken, visible(accessibilitySize: true)]
}

/// Add a Margin (spoken) with the pencil (written) beside it. The playback screen and the live session draw
/// the same row; each passes its own actions and identifiers.
struct MarginAddButtons: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// In the landscape split's column the row is 44 pt tall, not 52 (#5490).
    @Environment(\.playerSplitColumn) private var inSplitColumn
    /// In the split's column the pencil scales with the label's text, so a large "Record" never sits beside a small
    /// glyph (#5490 Design), up to the size that keeps the pencil and the bookmark 44 pt like their neighbours (#6854
    /// Design): grown further, the two squares left "Record" too little of the column to draw whole (#6928). Elsewhere
    /// it keeps its two fixed sizes.
    @ScaledMetric(relativeTo: .headline) private var scaledPencil: CGFloat = 22
    let record: () -> Void
    let write: () -> Void
    let recordIdentifier: String
    let writeIdentifier: String
    var isDisabled = false
    /// The first-Margin prompt's ring on the record button (#5602).
    var ringsRecord = false
    /// The silent mark beside the pencil (#6854). The live session has its own Mark and passes nothing.
    var mark: (() -> Void)? = nil
    var markDisabled = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: record) {
                Label(MarginRecordNames.visible(accessibilitySize: dynamicTypeSize.isAccessibilitySize), systemImage: "mic.fill")
                    // One word on one line, shrunk before it wraps: beside the pencil and the bookmark, "Record" at
                    // accessibility5 has too little width on an iPhone SE, and a second line made the dock so tall the
                    // list above it lost its room (#6928). In the landscape split's column it broke as "Recor / d" (#5803).
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(InterjectButtonStyle())
            .accessibilityLabel(MarginRecordNames.spoken)
            .accessibilityInputLabels(MarginRecordNames.inputLabels)
            .accessibilityIdentifier(recordIdentifier)
            .modifier(FirstMarginRing(isOn: ringsRecord))
            Button(action: write) {
                Image(systemName: "square.and.pencil")
                    .resizable()
                    .scaledToFit()
                    .frame(width: pencilSide, height: pencilSide)
                    .frame(width: max(rowHeight, pencilSide + 12), height: max(rowHeight, pencilSide + 12))
            }
            .buttonStyle(InterjectButtonStyle())
            .accessibilityLabel("Write a Margin")
            .accessibilityIdentifier(writeIdentifier)
            if let mark {
                // Always the outline: a filled one reads as a switch a second tap undoes, and a second tap marks again.
                Button(action: mark) {
                    Image(systemName: "bookmark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: pencilSide, height: pencilSide)
                        .frame(width: max(rowHeight, pencilSide + 12), height: max(rowHeight, pencilSide + 12))
                }
                .buttonStyle(InterjectButtonStyle())
                .accessibilityLabel("Mark this place")
                .accessibilityHint("Saves this moment and keeps playing.")
                .accessibilityIdentifier("playback.mark.button")
                .disabled(markDisabled)
            }
        }
        .disabled(isDisabled)
    }

    private var rowHeight: CGFloat { inSplitColumn ? PlayerSplitControlSize.marginRowHeight : 52 }

    private var pencilSide: CGFloat {
        if inSplitColumn { return min(scaledPencil, 32) }
        return dynamicTypeSize.isAccessibilitySize ? 32 : 24
    }
}

struct InterjectButtonStyle: ButtonStyle {
    /// 44 pt tall in the landscape split's column, 52 elsewhere (#5490).
    @Environment(\.playerSplitColumn) private var inSplitColumn

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(minHeight: inSplitColumn ? PlayerSplitControlSize.marginRowHeight : 52)
            .foregroundStyle(AppColors.interjectText)
            .background(AppColors.captureBackground.opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
