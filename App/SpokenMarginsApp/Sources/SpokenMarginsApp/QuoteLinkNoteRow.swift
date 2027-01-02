import SessionKit
import SwiftUI

/// One quote link's note as a row (#6376 Design "After Keep", #6505): the hollow evergreen diamond and "Link note · about
/// 31:05", the note in SF Body, the quote's first words in italic Footnote under it. The Now tab's Nearby Margins and the
/// Margins tab list the card's notes this way before Keep; after Keep, Nearby Margins does too (the Margins tab draws a
/// kept note in `MarginsTabRowView`). A link note is never read aloud, so the row offers no Play: `goTo`, when given, moves
/// the episode to it.
struct QuoteLinkNoteRow: View {
    let note: QuoteLinkNotes.Note
    var countdown: String? = nil
    /// Now's rows keep room for the widest countdown, as Margin rows do (#7114). The Margins tab passes none.
    var reservedCountdown: String? = nil
    let identifier: String
    var goTo: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                header
                Text(verbatim: note.rowWords) // plain text: a web address in a note is shown, never a link
                    .font(.body)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if note.note != nil, let opening = note.quoteOpening {
                    Text(verbatim: opening)
                        .font(.footnote.italic())
                        .foregroundStyle(AppColors.watchSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier(identifier)
            if let goTo, note.timeMs != nil {
                Button(action: goTo) {
                    Image(systemName: "arrow.turn.down.right") // never looks like Play: nothing is read (#4934)
                        .foregroundStyle(AppColors.listeningAccent)
                        .minimumTapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Go to this link note")
                .accessibilityIdentifier("\(identifier).goTo")
            }
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.16)).frame(height: 1) }
    }

    /// One `Text`, so it wraps between words at the largest sizes. The diamond is evergreen; the words say what it is.
    @ViewBuilder
    private var header: some View {
        if let reservedCountdown {
            ZStack(alignment: .topLeading) {
                line(Text(verbatim: reservedCountdown).fontWeight(.semibold).monospacedDigit()).hidden()
                line(countdown.map {
                    Text(verbatim: " · \($0)").fontWeight(.semibold).monospacedDigit().foregroundStyle(AppColors.listeningAccent)
                })
            }
        } else {
            line(countdown.map { Text(verbatim: " · \($0)") })
        }
    }

    private func line(_ suffix: Text?) -> some View {
        let diamond = Text(Image(systemName: "diamond")).foregroundStyle(AppColors.listeningEvergreen)
        let words = Text(verbatim: note.eyebrow)
        return (suffix.map { Text("\(diamond) \(words)\($0)") } ?? Text("\(diamond) \(words)"))
            .font(.footnote)
            .foregroundStyle(AppColors.watchSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var accessibilityLabel: String {
        var parts = [note.accessibilityLabel]
        if let countdown { parts.append(countdown) }
        parts.append(note.rowWords)
        if note.note != nil, let quote = note.quoteOpening { parts.append("Quote: \(quote)") }
        return parts.joined(separator: ", ")
    }
}
