import SessionKit
import SwiftUI

/// One Margin on the Margins tab or the arrival preview (owner's prototype v3, part of #3216): the sender, the time, a
/// one-line lead-in, two lines of the words with "See more" only when they're cut, and the start control. A friend's
/// unheard Margin has a blue bar and dot, never bold or bigger; a heard one is greyed and a little smaller; your own is
/// neither and carries the star. Blue and the words "Unheard" and "Heard" carry the state, never red or green.
///
/// The star and the start control sit at the end of the row's first line, as on every Margin row of the playback screen
/// (`MarginControlsInHeader`, owner 2026-12-01, #5643); the words take the full width under it.
struct MarginsTabRowView: View {
    enum Mode { case arrival, playback }

    let entry: MarginsTabList.Entry
    let mode: Mode
    let isPlaying: Bool
    let canJump: Bool
    /// Where the jump goes from the playhead; ignored on arrival, where the icon is play.
    let direction: MarginsTabList.JumpDirection
    let identifier: String
    let showDetails: () -> Void
    /// The sharing star on your own Margin (#4173), or nil for a friend's Margin or one Share can't send.
    let star: PlaybackMarginRowView.Star?
    /// The start control goes to the Margin's place with nothing read aloud (Silent Margins, #4934).
    var goesTo = false
    var sourceNoun: SourceNoun = .episode
    /// One of your own Margins with no place (#4233): the line says so instead of a time.
    var hasNoPlace = false
    /// The place in words when there is no time to show (an article or PDF): `MarginsTabSource.placeText`.
    var placeText: String? = nil
    /// Why your own voice Margin has no words yet, in place of "No transcript yet." (#268).
    var attention: String? = nil
    /// A live session's photo beside the words (#4180), on your own rows.
    var thumbnail: AnyView? = nil
    let jump: () -> Void
    /// The link note a tap asked for (#7101): all its words, washed for a moment, and where VoiceOver goes.
    var isAsked = false
    var isWashed = false
    var focusRequest = 0

    @State private var isExpanded = false
    @State private var isTruncated = false

    /// Okabe-Ito sky blue, as in the prototype: unheard, always with the dot, the bar and the spoken "Unheard".
    static let unheardBlue = AppColors.unheard

    private var row: MarginsControlCenter.Row { entry.row }
    /// A stop is stored as heard from the moment it is added (#5475), so its row never says "Heard": it would claim the
    /// listener reached a stop they haven't (owner, 2026-12-18).
    private var isHeard: Bool { row.hearing == .heard && !isPlaying && !row.isStop }
    /// "Not read aloud" is a friend's silent Margin. A stop is read aloud when the listener reaches it with Autoplay on.
    private var saysNotReadAloud: Bool { goesTo && !row.isStop }
    private var isUnheard: Bool { row.hearing == .unheard && !isPlaying }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            MarginControlsInHeader { inset in
                detailsButton(headerInset: inset).modifier(LinkNoteFocus(request: focusRequest, isAsked: isAsked))
            } controls: {
                if let star {
                    MarginShareStarButton(
                        isStarred: star.isStarred, title: spokenWords, identifier: "\(identifier).star", action: star.action)
                }
                startButton
            }
            .buttonStyle(.plain)
            if case .text = row.words, isTruncated {
                Button(isExpanded ? "See less" : "See more") { isExpanded.toggle() }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(AppColors.watchSecondary)
                    .frame(minHeight: 40)
                    // Not under "margins.row.": J3 and J12 count a row's buttons by that prefix.
                    .accessibilityIdentifier("margins.more.\(identifier)")
            }
            // Its project (#6061), on your own Margins in the player; never on a friend's, a stop or Listen Back's week.
            if mode == .playback, row.isYours, !row.isStop, case .local(let marginID) = row.reference {
                MarginChipRow(marginID: marginID, surface: .listening)
                    .padding(.top, 2)
            }
        }
        .padding(.leading, 14)
        .padding(.vertical, 8)
        .padding(.trailing, isPlaying ? 8 : 0)
        .background(alignment: .leading) {
            if isUnheard || isPlaying {
                RoundedRectangle(cornerRadius: 2)
                    .fill(isPlaying ? AppColors.listeningAccent : Self.unheardBlue)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .accessibilityHidden(true)
            }
        }
        .background {
            if isPlaying {
                RoundedRectangle(cornerRadius: 10)
                    .fill(AppColors.listeningAccent.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AppColors.listeningAccent))
            }
        }
        .background {
            if isWashed, !isPlaying {
                RoundedRectangle(cornerRadius: 10).fill(LinkNoteVisit.washColor)
                    .padding(.horizontal, -8)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        // Open while asked for, and closed again once the ask is forgotten.
        .onChange(of: isAsked, initial: true) { wasAsked, asked in
            if asked { isExpanded = true } else if wasAsked { isExpanded = false }
        }
    }

    private func detailsButton(headerInset: CGFloat) -> some View {
        Button(action: showDetails) {
            HStack(alignment: .top, spacing: 10) {
                if let thumbnail { thumbnail }
                VStack(alignment: .leading, spacing: 4) {
                    header.marginHeaderLine(trailingInset: headerInset)
                    if !entry.isReply, let leadIn = row.leadIn { leadInLine(leadIn) }
                    words
                    if let quote = row.linkNoteQuote { linkNoteQuoteLine(quote) }
                    if row.wordsWrittenHere, case .text = row.words { writtenHereLine }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens this Margin")
        .modifier(OptionalAccessibilityValue(value: thumbnail == nil ? nil : LiveSessionPhotoMargin.rowAccessibilityValue))
        .accessibilityIdentifier(identifier)
    }

    /// The header wraps at large text rather than cut the name or the time (#5643: the line never truncates). It is one
    /// `Text`, so it wraps only between words: as an `HStack` of separate texts squeezed beside the star and Jump it split
    /// words into letters at accessibility5 ("yo / u", "1:4 / 9", #5623, #5775). The row's label is on its button. Its
    /// size stops at xxxLarge (set by `marginHeaderLine`), so a long name can't take three lines (#5775).
    private var header: some View {
        HStack(spacing: 6) {
            if isUnheard {
                Circle().fill(Self.unheardBlue).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            headerText
                .font(.footnote)
                .foregroundStyle(AppColors.watchSecondary)
        }
    }

    private var headerText: Text {
        var parts: [Text] = []
        if row.isLinkNote {
            // A quote link's kept note (#6505): the hollow evergreen diamond of the bar, and "Link note", never a name.
            parts.append(Text(Image(systemName: "diamond")).foregroundStyle(AppColors.listeningEvergreen))
        } else if row.isStop {
            parts.append(Text(Image(systemName: "sparkles"))) // a stop from a stop set (#5475)
        }
        parts.append(Text(row.isLinkNote ? QuoteLinkNotes.name : row.shownName)
            .font(isHeard ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(isHeard ? AppColors.watchSecondary : .white))
        if let replyTo = entry.replyTo { parts.append(Text("to \(replyTo)")) }
        if let ms = row.timeMs { parts.append(Text(MarginReplyWords.clock(milliseconds: ms))) }
        if hasNoPlace { parts.append(Text(MarginRowWording.noPlace)) }
        if let placeText { parts.append(Text(placeText)) }
        if saysNotReadAloud { parts.append(Text(SilentMarginWords.notReadAloudSuffix.trimmingCharacters(in: CharacterSet(charactersIn: " ·")))) }
        if isPlaying {
            parts.append(Text("\(Image(systemName: "waveform")) Playing").foregroundStyle(AppColors.listeningAccent).fontWeight(.semibold))
        } else if isHeard {
            parts.append(Text("\(Image(systemName: "checkmark")) Heard"))
        }
        return parts.dropFirst().reduce(parts[0]) { Text("\($0) \($1)") }
    }

    /// A link note's quote, its first words, in italic Footnote under the note (#6376 Design "After Keep").
    private func linkNoteQuoteLine(_ quote: String) -> some View {
        Text(verbatim: quote)
            .font(.footnote.italic())
            .foregroundStyle(AppColors.watchSecondary)
            .lineLimit(2)
    }

    private func leadInLine(_ leadIn: String) -> some View {
        Text("After \(Text("“\(leadIn)”").italic())")
            .font(.footnote)
            .foregroundStyle(AppColors.watchSecondary)
            .lineLimit(1)
    }

    @ViewBuilder
    private var words: some View {
        switch row.words {
        case .text(let text):
            Text(text)
                .font(wordsFont)
                .foregroundStyle(isHeard ? AppColors.watchSecondary : .white)
                .lineLimit(isExpanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    // The same words with no limit, measured unseen: "See more" only when the two lines cut them.
                    Text(text)
                        .font(wordsFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .overlay {
                            GeometryReader { full in
                                Color.clear.preference(key: FullHeightKey.self, value: full.size.height)
                            }
                        }
                }
                .background {
                    // And with two lines, unseen too: an open row is taller than that, and still shows "See less".
                    Text(text)
                        .font(wordsFont)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .overlay {
                            GeometryReader { two in
                                Color.clear.preference(key: TwoLineHeightKey.self, value: two.size.height)
                            }
                        }
                }
                .onPreferenceChange(FullHeightKey.self) { fullHeight = $0 }
                .onPreferenceChange(TwoLineHeightKey.self) { twoLineHeight = $0 }
                .onChange(of: fullHeight) { updateTruncation() }
                .onChange(of: twoLineHeight) { updateTruncation() }
        case .coming:
            // Honest about words that aren't here: never the placeholder as if the friend had said it (#3025).
            Text(attention ?? "No transcript yet.")
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AppColors.watchSecondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .padding(.top, 2)
                .accessibilityIdentifier("\(identifier).noTranscript")
        }
    }

    /// The words' font: serif for a Margin, SF Body for a quote link's note (#6376 Design "After Keep").
    private var wordsFont: Font {
        row.isLinkNote ? Font.body : Font.system(isHeard ? .subheadline : .body, design: .serif)
    }

    /// Under words this phone wrote out from a friend's voice (#6155), so they aren't taken for words the friend typed.
    private var writtenHereLine: some View {
        Text(MarginsControlCenter.wordsWrittenHereLine)
            .font(.footnote)
            .foregroundStyle(AppColors.watchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("\(identifier).writtenHere")
    }

    @State private var fullHeight: CGFloat = 0
    @State private var twoLineHeight: CGFloat = 0
    private func updateTruncation() {
        isTruncated = fullHeight > twoLineHeight + 1
    }

    /// The words VoiceOver reads after "Star for sharing:".
    private var spokenWords: String {
        if case .text(let text) = row.words { return text }
        return row.shownName
    }

    /// "Jump to this Margin" (or "Start with this Margin" on arrival) as its icon on the first line, with the words for
    /// VoiceOver. Hidden while this Margin plays: the row says "Playing" instead.
    @ViewBuilder
    private var startButton: some View {
        if !isPlaying {
            Button(action: jump) {
                Image(systemName: startSymbol)
                    .foregroundStyle(AppColors.listeningAccent)
                    .minimumTapTarget()
            }
            .disabled(!canJump)
            .accessibilityLabel("\(goesTo ? SilentMarginWords.goToLabel : startLabel): \(spokenWords)")
            .accessibilityHint(
                !canJump ? "This Margin has no place in the \(sourceNoun.inSentence) to go to"
                    : goesTo ? SilentMarginWords.hint(noun: sourceNoun) : "Plays the lead-in, then this Margin")
            .accessibilityIdentifier("\(identifier).play")
        }
    }

    private var startLabel: String {
        (mode == .arrival ? MarginsControlCenter.RowStartContext.arrival : .playback).label
    }

    private var startSymbol: String {
        if goesTo { return "arrow.turn.down.right" } // never looks like Play when nothing is read (#4934)
        if mode == .arrival { return "play.fill" }
        return direction == .forward ? "forward.fill" : "backward.fill"
    }

    private var accessibilityLabel: String {
        // Your own row's name is "you", which read aloud as "you's Margin" (Test Desk, #5773).
        var parts = [row.isYours ? "Your Margin" : row.isLinkNote ? QuoteLinkNotes.name : "\(row.shownName)'s Margin"]
        if let replyTo = entry.replyTo { parts.append("to \(replyTo)") }
        if let ms = row.timeMs { parts.append("at \(MarginReplyWords.clock(milliseconds: ms))") }
        if hasNoPlace { parts.append(MarginRowWording.noPlace) }
        if let placeText { parts.append(placeText) }
        switch row.hearing {
        case .unheard: parts.append("Unheard")
        case .heard: if !row.isStop { parts.append("Heard") }
        case .yours: if row.isStarred { parts.append("Starred") }
        }
        if saysNotReadAloud { parts.append("Not read aloud") }
        if isPlaying { parts.append("Playing") }
        switch row.words {
        case .text(let text):
            parts.append(text)
            if row.wordsWrittenHere { parts.append(MarginsControlCenter.wordsWrittenHereLine) }
            if let quote = row.linkNoteQuote { parts.append("Quote: \(quote)") }
        case .coming: parts.append(attention ?? "No transcript yet")
        }
        return parts.joined(separator: ", ")
    }
}

private struct FullHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TwoLineHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension AppColors {
    /// The unheard bar and dot (#3216), an audited token (`AppSemanticColorRGB.unheard`).
    static let unheard = dynamicColor(AppSemanticColorRGB.unheard)
}
