import SessionKit
import SwiftUI

/// What Help hands back to the root once its sheet has gone (#5836).
@MainActor
final class HelpScrollRequest {
    static let shared = HelpScrollRequest()

    /// A root-level presentation Help asked for, run once Help's sheet has gone (a sheet can't present over another).
    var afterHelpDismiss: (() -> Void)?

    func runAfterHelpDismiss() {
        let action = afterHelpDismiss
        afterHelpDismiss = nil
        action?()
    }
}

/// What each Getting started row's button does, shared by the Library and Help so the two never disagree.
@MainActor
enum GettingStartedActions {
    /// `openPauses` presents "hear it without the pauses" over the screen the row is on (#7152).
    /// `openCoachInHelp` presents "Save pages from Safari" over Help, which can't be covered by a root sheet (#5837).
    static func perform(_ row: GettingStarted.Row, model: Gate1AppModel, drawer: CatalogDrawerModel, inHelp: Bool,
                        openPauses: () -> Void, openCoachInHelp: (() -> Void)? = nil) {
        switch row {
        case .margin:
            model.playWelcomeFromStart()
        case .pauses:
            openPauses()
        case .follow:
            // The regular catalog drawer, not the pick's guided one (which plays on Listen).
            if inHelp {
                HelpScrollRequest.shared.afterHelpDismiss = { drawer.present() }
                model.isHelpPresented = false
            } else {
                drawer.present()
            }
        case .safari:
            // The practice on the real share sheet (#5837), not Help's text.
            if inHelp { openCoachInHelp?() } else { ShareSetupWatch.shared.isRootCoachPresented = true }
        }
    }
}

/// #5873, #5836: the Library's Getting started rows for a new install. Up to four rows, each one tap to its action;
/// a row ticks when done, shows ticked through one Library appearance (the one it ticked in, or the next), then leaves. The section goes with its last row,
/// or with the ✕ (Help keeps the open rows). The Library works out the appearance's `rows` and places this only when
/// there is one, so no empty List cell is left behind.
struct GettingStartedSection: View {
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var drawer: CatalogDrawerModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rows: [GettingStarted.Row]
    /// The Library presents it, from outside its List (#5615).
    let openPauses: () -> Void
    @State private var appeared = false

    var body: some View {
        let ticks = model.gettingStartedTicks
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Getting started")
                    .font(.title3.bold())
                    .fontDesign(.serif)
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(GettingStarted.headerAccessibilityLabel(
                        openCount: rows.filter { !ticks.contains($0) }.count))
                Spacer(minLength: 8)
                Button(action: model.dismissGettingStarted) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Getting started")
                .accessibilityIdentifier("library.gettingStarted.dismiss")
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                    if index > 0 { Divider().padding(.leading, 52) }
                    GettingStartedRowView(
                        row: row, isDone: ticks.contains(row),
                        needsInternet: row == .follow && model.connectivity.isOffline
                    ) {
                        GettingStartedActions.perform(row, model: model, drawer: drawer, inHelp: false, openPauses: openPauses)
                    }
                }
            }
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border) }
        }
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.gettingStarted")
        .onAppear { withMotion(.easeOut(duration: 0.3)) { appeared = true } }
    }
}

/// One Getting started row: the tick circle, the label, and the capsule button. Used by the Library and Help.
struct GettingStartedRowView: View {
    let row: GettingStarted.Row
    let isDone: Bool
    var needsInternet = false
    /// Help's List already insets its rows, so it passes 0; the Library's grouped panel uses 12.
    var horizontalPadding: CGFloat = 12
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // AX sizes: the button wraps under its label, indented to it; nothing truncates.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 14) { tick; label }
                    if !isDone { button.padding(.leading, 40) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 14) {
                    tick
                    label
                    Spacer(minLength: 8)
                    if !isDone { button }
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .frame(minHeight: 58)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isDone ? "\(row.title), done" : row.title)
        .accessibilityHint(isDone ? "" : "Button: \(row.buttonTitle)")
        .accessibilityAddTraits(isDone ? [] : .isButton)
        .accessibilityAction { if !isDone { action() } }
        .accessibilityIdentifier(row.accessibilityIdentifier)
    }

    private var tick: some View {
        ZStack {
            Circle()
                .strokeBorder(AppColors.secondaryText.opacity(0.65), lineWidth: 2)
                .opacity(isDone ? 0 : 1)
            Circle()
                .fill(AppColors.evergreen)
                .scaleEffect(isDone ? 1 : 0.2)
                .opacity(isDone ? 1 : 0)
            Image(systemName: "checkmark")
                .accessibilityHidden(true) // the row's label says "done"
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(AppColors.onEvergreen)
                .opacity(isDone ? 1 : 0)
        }
        .frame(width: 26, height: 26)
        .motionAnimation(.easeOut(duration: 0.35), value: isDone)
        .accessibilityHidden(true)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.title)
                .font(.headline)
                .foregroundStyle(isDone ? AppColors.secondaryText : AppColors.text)
                .opacity(needsInternet ? 0.45 : 1)
                .fixedSize(horizontal: false, vertical: true)
            if needsInternet {
                Text("Needs internet")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
        .motionAnimation(.easeOut(duration: 0.3), value: isDone)
    }

    private var button: some View {
        Button(action: action) {
            Text(row.buttonTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(AppColors.softGreen, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("\(row.accessibilityIdentifier).button")
    }
}
