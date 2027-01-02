import SwiftUI
import SessionKit

/// A detail target and separate, full-size star and play targets. Both stay available to VoiceOver.
///
/// One line above the words carries everything but the words (owner, 2026-12-01): an icon for whose Margin it is, the
/// place and day, and the star and Play at its trailing end. The words take the full width under it (#5301). Before,
/// "My Margin", the place and the controls each took a mostly empty line of their own. VoiceOver still reads the
/// row, then the star, then Play.
struct PlaybackMarginRowView: View {
    let title: String
    let detail: String
    var countdown: String? = nil
    /// Now's rows pass the widest countdown they could show: the first line keeps that room, counting or not (#7114).
    var reservedCountdown: String? = nil
    let isShared: Bool
    let identifier: String
    var canPlay = true
    var playLabel = "Play this moment"
    var playHint: String? = nil
    /// The button goes to the Margin's place and plays on, with nothing read aloud (#4934): a friend's Margin that is never
    /// spoken, or the listener's own written one. It must not look like Play, which promises sound.
    var goesTo = false
    /// What the open source is called, for the Go-to button's hint ("Moves the episode here…").
    var sourceNoun: SourceNoun = .episode
    /// A live session's photo beside the words (#2708); its Margin's row also reads "with a photo".
    var thumbnail: AnyView? = nil
    /// Keeps room for three lines of words that are not written out yet, so their arrival moves no row below (#7114).
    var reservesWords = false
    /// The sharing star (#4173). Only the listener's own rows pass it; a friend's row and a live session's row pass nil
    /// and show Play alone on the controls line.
    var star: Star? = nil
    let showDetails: () -> Void
    let play: () -> Void

    struct Star {
        let isStarred: Bool
        let action: () -> Void
    }

    var body: some View {
        MarginControlsInHeader { inset in detailsButton(headerInset: inset) } controls: {
            starButton
            playButton
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.16)).frame(height: 1) }
    }

    /// What VoiceOver calls the row; the screen shows its icon only.
    private var label: String {
        if isShared { return "Shared Margin" }
        return star?.isStarred == true ? "My Margin · Starred" : "My Margin"
    }

    @ViewBuilder
    private var starButton: some View {
        if let star {
            MarginShareStarButton(isStarred: star.isStarred, title: title, identifier: "\(identifier).star", action: star.action)
        }
    }

    private func detailsButton(headerInset: CGFloat) -> some View {
        Button(action: showDetails) {
            HStack(alignment: .top, spacing: 10) {
                if let thumbnail { thumbnail }
                VStack(alignment: .leading, spacing: 6) {
                    // One line above the words: whose Margin (by its icon), where it is and the day it was made, with the
                    // star and Play at its end (owner, 2026-12-01). The icon stands for "My Margin" or "Shared Margin";
                    // VoiceOver still says the words, below.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: isShared ? "person.2" : "quote.bubble")
                            .font(.caption.weight(.semibold))
                        CountdownHeader(words: detail, countdown: countdown, reserved: reservedCountdown)
                            .font(.caption)
                    }
                    .foregroundStyle(AppColors.watchSecondary)
                    .marginHeaderLine(trailingInset: headerInset)
                    Text(title)
                        .font(.system(.body, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(3, reservesSpace: reservesWords)
                        // Always its own height, up to three lines: when the place line re-wraps once the controls are
                        // measured, the list must grow the row, not squeeze the words to one line (Test Desk, AX5, #5622).
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        // Read as before the label left the screen: whose Margin (and Starred), the words, the place, the countdown.
        .accessibilityLabel([label, title, detail, countdown].compactMap { $0 }.joined(separator: ", "))
        .modifier(OptionalAccessibilityValue(value: thumbnail == nil ? nil : LiveSessionPhotoMargin.rowAccessibilityValue))
        .accessibilityIdentifier(identifier)
    }

    private var playButton: some View {
        Button(action: play) {
            Image(systemName: goesTo ? "arrow.turn.down.right" : "play.fill")
                .minimumTapTarget()
        }
        .disabled(!canPlay)
        .accessibilityLabel("\(goesTo ? SilentMarginWords.goToLabel : playLabel): \(title)")
        .accessibilityHint(goesTo ? SilentMarginWords.hint(noun: sourceNoun)
            : playHint ?? (canPlay ? "Plays the source lead-in and this Margin" : "Open details to review this Margin’s audio and position"))
        .accessibilityIdentifier("\(identifier).play")
    }
}

/// A Margin row's first line: its words, then the countdown to it (#7114). One `Text` made of two parts, so it wraps
/// between words. With `reserved`, a hidden copy holding the widest countdown keeps the line as tall as it can get.
struct CountdownHeader: View {
    let words: String
    let countdown: String?
    let reserved: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let reserved {
                line(Text(verbatim: reserved)).hidden().accessibilityHidden(true)
            }
            line(countdown.map { Text(verbatim: " · \($0)") })
                .numericTextTransition()
        }
    }

    private func line(_ suffix: Text?) -> some View {
        let styled = suffix?.fontWeight(.semibold).monospacedDigit().foregroundStyle(AppColors.listeningAccent)
        return (styled.map { Text("\(Text(verbatim: words))\($0)") } ?? Text(verbatim: words))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The one layout for a Margin row with controls on the playback screen: the words take the full width, and the
/// controls (the sharing star, Play or Go-to) sit at the trailing end of the row's first line, its place and day
/// (owner, 2026-12-01; #5301 had them on a line of their own under the words). The Margins tab, Now's nearby
/// list, a live session's list and Now's recent Margins under a text item all use it.
///
/// The words mark their first line with `marginHeaderLine(trailingInset:)`, passing the inset this view hands them, so
/// that line wraps before it reaches the controls instead of running under them. The controls keep 44 pt targets: the
/// line is at least `marginHeaderLineMinHeight` tall, and the targets reach the rest of the way into the row's top padding
/// and the space under the line. The row grows by that line's few extra points, not by a 44 pt line of controls.
struct MarginControlsInHeader<Words: View, Controls: View>: View {
    @ViewBuilder let words: (_ headerTrailingInset: CGFloat) -> Words
    @ViewBuilder let controls: () -> Controls

    /// Two 44 pt targets until the controls have been measured.
    @State private var controlsWidth: CGFloat = TapTarget.minimum * 2

    var body: some View {
        words(controlsWidth)
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .marginHeaderLine)) {
                // The controls stop growing where the first line does (`marginHeaderLine`): uncapped at accessibility5
                // they were 62 pt tall around a capped line and reached above the row (branch-t3 on 542aba3, #5775).
                HStack(spacing: 0) { controls() }
                    .dynamicTypeSize(...NextMarginPillFrame.textCap)
                    .alignmentGuide(.marginHeaderLine) { $0[VerticalAlignment.center] }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { controlsWidth = $0 }
            }
    }
}

/// The least height of a Margin row's first line when controls share it: 24 pt, so a 44 pt target reaches 10 pt above
/// and below it, into the row's top padding and the space before the words.
let marginHeaderLineMinHeight: CGFloat = 24

extension VerticalAlignment {
    /// The middle of a Margin row's first line, where its controls are centred. Without a marked line it falls back to
    /// the middle of a `marginHeaderLineMinHeight` line at the top of the words.
    private enum MarginHeaderLine: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[.top] + marginHeaderLineMinHeight / 2 }
    }

    static let marginHeaderLine = VerticalAlignment(MarginHeaderLine.self)
}

extension View {
    /// Marks the first line of a Margin row's words for `MarginControlsInHeader`. With an inset it keeps clear of the
    /// controls (the line wraps, it never truncates) and stands at least `marginHeaderLineMinHeight` tall.
    ///
    /// Its words stop growing at `NextMarginPillFrame.textCap` (xxxLarge), the cap the Margins filter, its count and the Next Margin pill
    /// already use. Uncapped at accessibility5, a friend's real label ("Ben (synthetic test)") wrapped this line to three
    /// lines beside the star and Play, so on an iPhone 17 upright the first Margin's words fell under the pill's lane and
    /// no Margin was whole (Test Desk, 2d259c93c, #5775). The Margin's own words below it are not capped, and VoiceOver
    /// reads the whole line from the row's label. The cap is set outside the mark, so its scaled half line matches the
    /// capped words.
    func marginHeaderLine(trailingInset: CGFloat) -> some View {
        modifier(MarginHeaderLineMark(trailingInset: trailingInset))
            .dynamicTypeSize(...NextMarginPillFrame.textCap)
    }
}

/// Centres the controls on the first line of the place line, also when large text wraps it onto several lines.
private struct MarginHeaderLineMark: ViewModifier {
    let trailingInset: CGFloat
    /// Half a caption line, growing with the listener's text size.
    @ScaledMetric(relativeTo: .caption) private var halfLine: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .padding(.trailing, trailingInset)
            .frame(minHeight: trailingInset > 0 ? marginHeaderLineMinHeight : nil, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.marginHeaderLine) { d in
                // One line sits centred in its frame; a wrapped one starts at the top, so take the middle of its first line.
                d.height <= max(marginHeaderLineMinHeight, halfLine * 2) + 1 ? d[VerticalAlignment.center] : d[.top] + halfLine
            }
    }
}

/// Adds an accessibility value only when there is one, so a row without a photo is read exactly as before.
struct OptionalAccessibilityValue: ViewModifier {
    let value: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let value { content.accessibilityValue(value) } else { content }
    }
}

/// Whether the Play button on a friend's Margin row is enabled (#3425). Asked of `SharedMarginAudio`, so a written
/// Margin (no recording, a reading) is offered as a voice Margin is; the views and the app tests share these.
extension SharedMarginRow {
    /// The Now tab's "Nearby Margins" row.
    var canPlayFromNearbyList: Bool { SharedMarginAudio.canOffer(interjection) }
    /// A friend's Margin that is never read aloud but has a place: the row's button goes there and plays on (#4934).
    var goesToFromList: Bool { SilentMarginWords.friendGoesTo(interjection, in: layer) }
    /// The Margins tab's row also needs a place to jump to: a time in the episode, or a matched passage of the text
    /// in a layer that is on (`SharedMarginListPlay`, #4447).
    var canPlayFromMarginsList: Bool { SharedMarginListPlay.canPlay(interjection, in: layer) }
}
