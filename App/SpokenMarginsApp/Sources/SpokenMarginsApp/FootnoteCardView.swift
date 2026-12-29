import SwiftUI
import SessionKit

/// The Footnote card in the Now screen's pinned slot while a note is read where it is cited (#3777, Design PR 5). It
/// shows only for that note and is gone when the narrator goes on with the text. A friend's pinned Margin card wins:
/// `Gate1AppModel.footnoteCard` is nil while one is up.
///
/// The player's current chunk is not published, and the playhead holds at the citing sentence while a note is read, so
/// no playback tick moves this view: it asks the player twice a second, and only while a note could be playing.
struct FootnoteCardPinnedView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var closing = FootnoteCardClosing.shared

    var body: some View {
        Group {
            if model.footnoteCardMayShow {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    if let card = model.footnoteCard {
                        let button = model.footnoteCardButton
                        FootnoteCardBody(
                            card: card, reading: model.footnoteCardIsReading, button: button,
                            onButton: { if let button { model.footnoteCardButtonPressed(button) } },
                            onClose: { FootnoteCardClosing.shared.close(card) })
                            .guardedOnArrival()
                    }
                }
            }
        }
    }
}

/// The note whose card the listener closed (#7112): that card stays away until the note is over; the next note's comes up.
@MainActor
final class FootnoteCardClosing: ObservableObject {
    static let shared = FootnoteCardClosing()
    /// Not published: `shown` clears it while a view is being drawn, which changes nothing on screen.
    private var closed: FootnoteCard?

    func close(_ card: FootnoteCard) {
        objectWillChange.send()
        closed = card
    }

    /// `card`, the note due now, unless the listener closed it. Another note, or none, ends the closing.
    func shown(_ card: FootnoteCard?) -> FootnoteCard? {
        guard let closed else { return card }
        if card == closed { return nil }
        self.closed = nil
        return card
    }
}

/// The button on the card in "Chime where cited" (Design, Screens): Hear note while a note is offered, Stop note while
/// it reads.
enum FootnoteCardButton: Equatable {
    case hearNote
    case stopNote

    var title: String {
        switch self {
        case .hearNote: "Hear note"
        case .stopNote: "Stop note"
        }
    }

    var symbol: String {
        switch self {
        case .hearNote: "speaker.wave.2"
        case .stopNote: "stop.fill"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .hearNote: "footnoteCard.hearNote"
        case .stopNote: "footnoteCard.stopNote"
        }
    }
}

/// The card's drawing, with everything it needs handed in, so a layout test can draw it at each text size without a
/// `Gate1AppModel` (as `PinnedMarginCardBody`).
struct FootnoteCardBody: View {
    let card: FootnoteCard
    let reading: Bool
    var button: FootnoteCardButton?
    var onButton: () -> Void = {}
    var onClose: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The card always shows this many lines of the note and scrolls past them, so the close button and the card's own button
    /// stay where they are from one note to the next (#7112).
    static let bodyLines = 3

    private var bodyLine: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(dynamicTypeSize, .xxxLarge)))
        return UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight
    }

    private var isLargeText: Bool { dynamicTypeSize >= .xLarge }

    var body: some View {
        // Laid out like the friend's Margin card above the same passage, but with its own symbol and no name, so the two
        // can't be mistaken for each other: a Margin card always names a person, this one never does. The same white at
        // 85% (the words) and 10% (the fill) as that card, on the same always-dark `listeningBackground`; the two uses are
        // listed in `AppColorUsageGuardTests.systemColorBaseline`. `AppColors.watch*` is not an option: only `Playback*`
        // files may use it, and a new tint needs its own audited pair.
        VStack(alignment: .leading, spacing: 8) {
            // One element that reads "Footnote 3. <the whole note>". It posts no announcement: narration is already reading
            // it. The button, when there is one, is its own element after it: "Hear note, button".
            HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "text.append")
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                    Text(card.header(reading: reading))
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(isLargeText ? nil : 1)
                        .minimumScaleFactor(isLargeText ? 1 : 0.8)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("footnoteCard.headline")
                    Spacer(minLength: 0)
                }
                LinkNoteScroll(line: bodyLine) {
                    Text(card.body)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("footnoteCard.body")
                }
                // Room for the chevron under the last line.
                .frame(height: (bodyLine * CGFloat(Self.bodyLines)).rounded(.up) + 8, alignment: .top)
                .id(card.label)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.voiceOverLabel)
            .accessibilityIdentifier("footnoteCard")
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close note card")
                .accessibilityIdentifier("footnoteCard.close")
                // The 44 pt target reaches into the card's padding, so the cross sits by the header.
                .padding(.top, -12)
                .padding(.trailing, -12)
            }
            if let button {
                Button(action: onButton) {
                    Label(button.title, systemImage: button.symbol)
                        .lineLimit(isLargeText ? nil : 1)
                        .minimumScaleFactor(isLargeText ? 1 : 0.8)
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier(button.accessibilityIdentifier)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .cardOverPage()
    }
}
