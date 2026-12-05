import SessionKit
import SwiftUI

/// The Margin sheet's words and question for missed tries to end a Margin (#5593, Design `after-ask`): the tail is
/// crossed out where it sits, with "Missed tries to end the Margin?" and Remove / Leave in under it, in one List row.
/// After Remove, "Removed." and Undo stay in that row until the sheet closes.
enum MarginEndTailWords {
    /// How the words show the tail: inline, struck at the end of the shown words, or on a line of its own under them
    /// (a tidy text in use whose end doesn't match, or words the listener edited).
    enum Layout: Equatable {
        case inline(kept: String, tail: String)
        case separate(shown: String, tail: String)
    }

    static func layout(shown: String, margin: Interjection, tail: MarginEndAttemptTail) -> Layout {
        if shown == margin.transcript { return .inline(kept: tail.cut.text, tail: tail.text) }
        if let tidy = tail.tidy, shown == margin.cleanedTranscript, !tidy.text.isEmpty {
            return .inline(kept: tidy.kept, tail: tidy.text)
        }
        return .separate(shown: shown, tail: tail.text)
    }

    static func attributed(kept: String, tail: String) -> AttributedString {
        var struck = AttributedString(tail)
        struck.strikethroughStyle = .single
        struck.foregroundColor = AppColors.secondaryText
        return AttributedString(kept + " ") + struck
    }
}

struct MarginEndTailText: View {
    let layout: MarginEndTailWords.Layout

    var body: some View {
        switch layout {
        case let .inline(kept, tail):
            Text(MarginEndTailWords.attributed(kept: kept, tail: tail))
                .font(.system(.title3, design: .serif))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(kept) Crossed out: \(tail)")
        case let .separate(shown, tail):
            VStack(alignment: .leading, spacing: 6) {
                Text(shown)
                    .font(.system(.title3, design: .serif))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(tail)
                    .font(.footnote)
                    .strikethrough()
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Crossed out: \(tail)")
            }
        }
    }
}

struct MarginEndTailQuestion: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let failed: Bool
    let busy: Bool
    let onRemove: () -> Void
    let onLeaveIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failed ? "Couldn't remove. Try again." : "Missed tries to end the Margin?")
                .font(.subheadline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            let remove = Button("Remove", action: onRemove)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)
                .accessibilityHint("Takes these words and their seconds out of your Margin and its recording.")
                .accessibilityIdentifier("marginDetail.endTail.remove.button")
            let leaveIn = Button("Leave in", action: onLeaveIn)
                .buttonStyle(SecondaryButtonStyle())
                .disabled(busy)
                .accessibilityIdentifier("marginDetail.endTail.leaveIn.button")
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    remove.frame(maxWidth: .infinity)
                    leaveIn.frame(maxWidth: .infinity)
                }
            } else {
                HStack(spacing: 8) {
                    remove.frame(maxWidth: .infinity)
                    leaveIn.frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct MarginEndTailRemovedLine: View {
    let onUndo: () -> Void

    var body: some View {
        HStack {
            Text("Removed.")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward", action: onUndo)
                .accessibilityIdentifier("marginDetail.endTail.undo.button")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marginDetail.endTail.removed")
    }
}
