import SwiftUI
import UIKit
#if !SM_SHARE_EXTENSION
import SessionKit // the share extension compiles `GoogleDocStepsPalette` into itself (project.yml)
#endif

/// "Send a copy from Google Docs" (#2998): the four taps that bring a private Google Doc in, as a picture.
///
/// Shown where the listener gets stuck: in place of the Add sheet's content, as a sheet from the later banner's Show how,
/// and inside the share extension's card. The share extension compiles this file by path (`project.yml`), so it uses
/// nothing of the app's: its colours are `GoogleDocStepsPalette` (kept equal to the app's tokens by a host test), and the
/// app passes its own Open button in as `bottomAccessory` (an extension can't open another app).
///
/// Motion is a 10 s loop: a ring walks tiles 1 to 4, 2 s each, with a ripple on each tile's outlined control, then the
/// ghost row rises. Reduce Motion turns all of it off; the outlines and numbers still carry the order.
struct GoogleDocCopyStepsView<Accessory: View>: View {
    /// The share card reads "Open it, tap ⋯" for the first step, since it has no Open button.
    private let firstStepLabel: String
    /// The Add sheet's pinned Open button. Nil in the share card.
    private let bottomAccessory: Accessory?

    init(firstStepLabel: String = GoogleDocCopyStep.more.label, bottomAccessory: Accessory?) {
        self.firstStepLabel = firstStepLabel
        self.bottomAccessory = bottomAccessory
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var startedAt = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Send a copy from Google Docs")
                    .font(.system(.largeTitle, design: .serif).bold())
                    .foregroundStyle(GoogleDocStepsColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("This Doc opens only with your Google sign-in.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleDocStepsColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                if reduceMotion {
                    steps(active: nil)
                } else {
                    TimelineView(.periodic(from: startedAt, by: 2)) { context in
                        let phase = Int(max(0, context.date.timeIntervalSince(startedAt)) / 2) % 5
                        steps(active: phase)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(GoogleDocStepsColor.bone)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let bottomAccessory {
                bottomAccessory
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(GoogleDocStepsColor.bone)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("googleDoc.steps.page")
    }

    /// `active` is the loop's phase: 0 to 3 ring a tile, 4 raises the ghost row. Nil under Reduce Motion.
    @ViewBuilder
    private func steps(active: Int?) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(GoogleDocCopyStep.allCases, id: \.self) { step in
                tile(step, isActive: active == step.rawValue - 1)
            }
        }
        .padding(.top, 18)
        Text("Then, in your Library")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(GoogleDocStepsColor.secondaryText)
            .padding(.top, 22)
        ghostRow(raised: active == 4)
            .padding(.top, 8)
    }

    private func tile(_ step: GoogleDocCopyStep, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            GoogleDocStepDrawing(step: step, isActive: isActive && !reduceMotion)
                .frame(height: 124)
                .frame(maxWidth: .infinity)
                .background(GoogleDocStepsColor.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(GoogleDocStepsColor.border, lineWidth: 0.75)
                }
                .overlay {
                    if isActive && !reduceMotion {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(GoogleDocStepsColor.evergreen, lineWidth: 2.5)
                            .padding(-3)
                            .accessibilityHidden(true)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isActive)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("\(step.rawValue)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(GoogleDocStepsColor.onEvergreen)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(GoogleDocStepsColor.evergreen, in: Circle())
                Text(step == .more ? firstStepLabel : step.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GoogleDocStepsColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.spokenLabel)
        .accessibilityIdentifier("googleDoc.steps.tile.\(step.rawValue)")
    }

    private func ghostRow(raised: Bool) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(GoogleDocStepsColor.border.opacity(0.6))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your Doc")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(GoogleDocStepsColor.text)
                Text("Ready to play")
                    .font(.footnote)
                    .foregroundStyle(GoogleDocStepsColor.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(GoogleDocStepsColor.secondaryText, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .offset(y: raised && !reduceMotion ? -8 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.45), value: raised)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Then your Doc is in your Library.")
    }
}

extension GoogleDocCopyStepsView where Accessory == EmptyView {
    /// The share card's form: no Open button.
    init(firstStepLabel: String) {
        self.init(firstStepLabel: firstStepLabel, bottomAccessory: nil)
    }
}

/// The four taps in Google Docs. The menu words are Google's own, so the listener can match them on screen (from general
/// knowledge, not checked: the real-use proof checks them, and a fix is a string change).
enum GoogleDocCopyStep: Int, CaseIterable {
    case more = 1
    case shareAndExport
    case sendACopy
    case spokenMargins

    var label: String {
        switch self {
        case .more: "\u{22EF} at the top"
        case .shareAndExport: "Share & export"
        case .sendACopy: "Send a copy \u{203A} Word"
        case .spokenMargins: "Spoken Margins"
        }
    }

    var spokenLabel: String {
        switch self {
        case .more: "Step 1 of 4: tap More, the three dots at the top."
        case .shareAndExport: "Step 2 of 4: Share and export."
        case .sendACopy: "Step 3 of 4: Send a copy, choose Word, then OK."
        case .spokenMargins: "Step 4 of 4: pick Spoken Margins."
        }
    }
}

/// A flat drawing of the Docs screen for one step, in the app's palette and with no Google marks. The control to tap has a
/// 2 pt evergreen outline, still or moving; a ripple blooms on it while its tile is the ring's.
private struct GoogleDocStepDrawing: View {
    let step: GoogleDocCopyStep
    let isActive: Bool

    var body: some View {
        ZStack {
            switch step {
            case .more: docPage
            case .shareAndExport: menu
            case .sendACopy: sendACopy
            case .spokenMargins: shareSheet
            }
        }
        .padding(12)
        .accessibilityHidden(true)
    }

    private func target<Content: View>(_ content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(GoogleDocStepsColor.evergreen, lineWidth: 2)
            }
            .overlay {
                if isActive {
                    Circle()
                        .fill(GoogleDocStepsColor.evergreen.opacity(0.22))
                        .frame(width: 30, height: 30)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
    }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(GoogleDocStepsColor.border).frame(width: width, height: 5)
    }

    private var docPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                line(40)
                Spacer()
                target(Text("\u{22EF}").font(.headline).foregroundStyle(GoogleDocStepsColor.text))
            }
            line(70)
            line(56)
            line(64)
            Spacer(minLength: 0)
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Find and replace").foregroundStyle(GoogleDocStepsColor.secondaryText)
            target(Text("Share & export").foregroundStyle(GoogleDocStepsColor.text))
            Text("Details").foregroundStyle(GoogleDocStepsColor.secondaryText)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sendACopy: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Send a copy").font(.caption.weight(.semibold)).foregroundStyle(GoogleDocStepsColor.text)
            radio("PDF", chosen: false)
            target(radio("Word (.docx)", chosen: true))
            HStack {
                Spacer()
                Text("OK").font(.caption.weight(.semibold)).foregroundStyle(GoogleDocStepsColor.evergreen)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func radio(_ title: String, chosen: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(chosen ? GoogleDocStepsColor.evergreen : GoogleDocStepsColor.secondaryText)
            Text(title).foregroundStyle(GoogleDocStepsColor.text)
        }
        .font(.caption2)
    }

    private var shareSheet: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                blankApp
                blankApp
                target(VStack(spacing: 3) {
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(GoogleDocStepsColor.onEvergreen)
                        .frame(width: 30, height: 30)
                        .background(GoogleDocStepsColor.evergreen, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text("Spoken Margins")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(GoogleDocStepsColor.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.8)
                })
            }
            Spacer(minLength: 0)
        }
    }

    private var blankApp: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(GoogleDocStepsColor.border.opacity(0.7))
            .frame(width: 30, height: 30)
    }
}

/// `GoogleDocStepsPalette` as SwiftUI colours that follow light and dark.
enum GoogleDocStepsColor {
    static let bone = color(GoogleDocStepsPalette.bone)
    static let panel = color(GoogleDocStepsPalette.panel)
    static let text = color(GoogleDocStepsPalette.text)
    static let secondaryText = color(GoogleDocStepsPalette.secondaryText)
    static let evergreen = color(GoogleDocStepsPalette.evergreen)
    static let onEvergreen = color(GoogleDocStepsPalette.onEvergreen)
    static let border = color(GoogleDocStepsPalette.border)

    static func uiColor(_ pair: GoogleDocStepsPalette.Pair) -> UIColor {
        UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? pair.dark : pair.light
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        }
    }

    private static func color(_ pair: GoogleDocStepsPalette.Pair) -> Color { Color(uiColor: uiColor(pair)) }
}
