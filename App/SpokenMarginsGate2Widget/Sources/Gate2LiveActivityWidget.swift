import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct Gate2LiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: Gate2LiveActivityAttributes.self) { context in
            Gate2LiveActivityContent(state: context.state, isStale: context.isStale)
                .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.12))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.state.tapURL(isStale: context.isStale))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.offersResume(isStale: context.isStale) ? "Paused" : context.state.statusLabel)
                        .font(.caption)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let sender = context.state.sharedMarginSenderLabel {
                        VStack(spacing: 8) {
                            Text("Shared Margin from \(sender)")
                                .font(.caption.weight(.semibold))
                                .adaptiveLineLimit()
                                .privacySensitive()
                            Gate2SharedMarginButtons()
                        }
                    } else {
                        VStack(spacing: 3) {
                            Text(context.state.offersResume(isStale: context.isStale)
                                ? Gate2LiveActivityCopy.pausedPrompt
                                : context.state.chapterTitle)
                                .font(.caption)
                                .adaptiveLineLimit()
                            if let next = context.state.nextChapterTitle {
                                Text("Next: \(next)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .adaptiveLineLimit()
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.sharedMarginSenderLabel != nil
                    ? "text.bubble.fill"
                    : context.state.surfaceSymbol(isStale: context.isStale))
                    .accessibilityLabel(context.state.stateAccessibilityLabel(isStale: context.isStale))
            } compactTrailing: {
                // No playback progress here (#1508): the island shows state and actions, not a second meter.
                if context.state.sharedMarginSenderLabel != nil {
                    Text("NEW")
                        .font(.caption2.monospacedDigit())
                }
            } minimal: {
                Image(systemName: context.state.sharedMarginSenderLabel != nil
                    ? "text.bubble.fill"
                    : context.state.surfaceSymbol(isStale: context.isStale))
                    .accessibilityLabel(context.state.stateAccessibilityLabel(isStale: context.isStale))
            }
            .widgetURL(context.state.tapURL(isStale: context.isStale))
        }
        .supplementalActivityFamilies([.small])
    }
}

enum Gate2LiveActivityCopy {
    static let pausedPrompt = "Paused — tap to resume"
}

extension Gate2LiveActivityAttributes.ContentState {
    /// The card says REC only while the microphone is really taking in sound (#937). The words and the
    /// symbol change with it, not only the colour.
    var recordingWord: String {
        switch microphone {
        case .capturing: "REC"
        case .starting: "MIC…"
        case .stopped: "NOT REC"
        }
    }

    var recordingSymbol: String {
        switch microphone {
        case .capturing: "record.circle.fill"
        case .starting: "mic.badge.plus"
        case .stopped: "exclamationmark.triangle.fill"
        }
    }

    var recordingTint: Color { microphone == .capturing ? .red : .orange }

    /// The state glyph is sky blue, never green: red and green sit side by side on this card when a
    /// Margin records, and the pair cannot be told apart by a red-green colourblind listener (#1924). Sky blue is the
    /// Okabe-Ito colour that stays distinct from both red and orange.
    static let progressTint = Color(red: 0.34, green: 0.71, blue: 0.91)

    /// The status in words. A Margin whose microphone is not capturing never reads "Recording".
    var statusLabel: String {
        guard isRecording else { return isLoadingAudio ? "Loading…" : status.capitalized }
        switch microphone {
        case .capturing: return status.capitalized
        case .starting: return "Starting mic"
        case .stopped: return "Mic stopped"
        }
    }

    func surfaceSymbol(isStale: Bool) -> String {
        if isRecording { return recordingSymbol }
        if offersResume(isStale: isStale) { return "pause.fill" }
        // Accepted but not yet heard: an hourglass, not a waveform that claims sound (#943).
        return isLoadingAudio ? "hourglass" : "waveform"
    }

    /// The one-word state on the card: "LOADING" until audio is confirmed, never "STARTING" or "PLAY".
    var headlineWord: String {
        if isRecording { return recordingWord }
        return isLoadingAudio ? "LOADING" : status.uppercased()
    }
}

private struct Gate2LiveActivityContent: View {
    @Environment(\.activityFamily) private var activityFamily
    let state: Gate2LiveActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        switch activityFamily {
        case .small:
            Gate2LiveActivitySmallView(state: state, isStale: isStale)
        case .medium:
            Gate2LiveActivityView(state: state, isStale: isStale)
        @unknown default:
            Gate2LiveActivityView(state: state, isStale: isStale)
        }
    }
}

private struct Gate2LiveActivitySmallView: View {
    /// The state glyph and its frame follow the text size, never below the default (#1940).
    @ScaledMetric(relativeTo: .caption) private var glyphSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var glyphFrame: CGFloat = 22
    let state: Gate2LiveActivityAttributes.ContentState
    let isStale: Bool

    private var isPlaying: Bool {
        !isStale && state.isAudioRunning
    }

    private var stateText: String {
        if state.isRecording { return state.recordingWord }
        if state.offersResume(isStale: isStale) { return "TAP TO RESUME" }
        if isPlaying { return "PLAY" }
        return state.headlineWord
    }

    private var stateImage: String {
        if state.isRecording { return state.recordingSymbol }
        if state.isLoadingAudio { return "hourglass" }
        return isPlaying ? "waveform" : "pause.fill"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: stateImage)
                    .font(.system(size: glyphSize, weight: .semibold))
                    .foregroundStyle(state.isRecording ? state.recordingTint : Gate2LiveActivityAttributes.ContentState.progressTint)
                    .frame(width: glyphFrame, height: glyphFrame)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .adaptiveLineLimit()
                        .minimumScaleFactor(0.76)
                    Text(state.sharedMarginSenderLabel.map { "Margin from \($0)" } ?? state.chapterTitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.74))
                        .adaptiveLineLimit()
                        .minimumScaleFactor(0.76)
                        .privacySensitive(state.sharedMarginSenderLabel != nil)
                }
            }

            if state.sharedMarginSenderLabel != nil {
                Gate2SharedMarginButtons(compact: true)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: 6) {
                    Text(stateText)
                        .font(.caption2.weight(.bold).monospaced())
                        .foregroundStyle(state.isRecording ? state.recordingTint : .white.opacity(0.84))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(state.stateAccessibilityLabel(isStale: isStale))
                    Spacer(minLength: 4)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

/// The Lock Screen card. Internal, and compiled into the app as well as the widget, so an app-hosted test can lay it
/// out at real text sizes (#1940, LiveActivityLayoutTests).
struct Gate2LiveActivityView: View {
    let state: Gate2LiveActivityAttributes.ContentState
    let isStale: Bool

    /// Titles across the top, then one row: Skim at the leading end, and the bookmark and the Margin control side by
    /// side at the trailing end, both large (#3692). The Margin control is the last thing in that row in every state, so
    /// it does not move when a recording starts or the bookmark goes (#6478).
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if state.sharedMarginSenderLabel == nil {
                if showsControlRow {
                    controlRow
                }
            } else if let sender = state.sharedMarginSenderLabel {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Shared Margin from \(sender)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .privacySensitive()
                    Gate2SharedMarginButtons()
                }
            }

            if state.sharedMarginSenderLabel == nil,
               state.canRun("generateInterjectionSummary") || state.canRun("submitFollowup") {
                HStack(spacing: 10) {
                    if state.canRun("generateInterjectionSummary") {
                        CompactActionIntentButton(
                            command: Gate2CompactApplicationCommand.summarizeInterjections,
                            title: "Summary",
                            systemImage: "sparkles"
                        )
                    }

                    if state.canRun("submitFollowup") {
                        CompactActionIntentButton(
                            command: Gate2CompactApplicationCommand.discussInterjections,
                            title: "Discuss",
                            systemImage: "text.bubble.fill"
                        )
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var offersMargin: Bool {
        state.canRun("beginInterjection") || state.canRun("finishInterjection")
    }

    private var showsControlRow: Bool {
        offersMargin || state.canRun("skimBackward") || state.canRun("skimForward")
    }

    private var offersResume: Bool {
        state.offersResume(isStale: isStale)
    }

    /// The friend's Margin card has no control row under it, so its text keeps following the listener's size.
    private var headerSizes: ClosedRange<DynamicTypeSize> {
        .xSmall ... (state.sharedMarginSenderLabel == nil ? Gate2ControlSize.headerCeiling : .accessibility5)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .adaptiveLineLimit()
                    .minimumScaleFactor(0.82)
                // The paused prompt takes the chapter line, as it does in the Dynamic Island, so a paused card is no
                // taller than a playing one (#3692).
                Text(offersResume ? Gate2LiveActivityCopy.pausedPrompt : state.chapterTitle)
                    .font(offersResume ? .caption.weight(.semibold) : .caption)
                    .foregroundStyle(.white.opacity(offersResume ? 1 : 0.78))
                    .adaptiveLineLimit()
                    .minimumScaleFactor(0.82)
            }
            Spacer()
            // The next-chapter action sits above the state word, in the header's free corner, so it adds no height to
            // the card and no tappable area over the titles (#1940), and stays well clear of the record circle below:
            // a tap just under the chip must not start a recording.
            VStack(alignment: .trailing, spacing: 0) {
                if state.sharedMarginSenderLabel == nil {
                    nextNavigation
                }
                Text(state.markWord ?? state.headlineWord)
                    .font(.caption.weight(.bold).monospaced())
                    .foregroundStyle(state.isRecording ? state.recordingTint : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        // The mark's words take the header's own frame, so no control below moves (#6854, #6478).
        .opacity(state.picksMarkStance ? 0 : 1)
        .accessibilityHidden(state.picksMarkStance)
        .overlay {
            if state.picksMarkStance {
                markChoices
            }
        }
        // Its text stops growing below the accessibility sizes: the controls sit under it, and the Lock Screen cuts
        // off a card taller than 160 pt (#3857).
        .dynamicTypeSize(headerSizes)
        // Empty space under the header, where the progress bar used to sit (#1508): the next-chapter chip's
        // tap area grows 16 pt down into it, so it never reaches the control row below.
        .padding(.bottom, 10)
    }

    /// Skim is small and at the far end from the two large circles, so a thumb does not mistake one for the other.
    private var controlRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: Gate2ControlSize.rowSpacing) {
                skimCircles
            }
            .buttonStyle(.plain)
            Spacer(minLength: Gate2ControlSize.groupGap)
            if offersMargin {
                HStack(spacing: Gate2ControlSize.captureGap) {
                    if state.offersMark && !state.isRecording {
                        markButton
                    }
                    recordButton
                }
            }
        }
        // The same height with or without the two circles: a Skim summary removes and returns them by itself, and the
        // Skims must not move when it does (#6478).
        .frame(height: Gate2ControlSize.capture)
    }

    @ViewBuilder
    private var skimCircles: some View {
        if state.canRun("skimBackward") {
            CompactRoundIntentButton(
                command: "skimBackward",
                systemImage: "backward.end.alt.fill",
                size: Gate2ControlSize.skim,
                accessibilityLabel: SkimDestinationLabel.accessibilityLabel(
                    destinationMs: state.skimBackwardDestinationMs, backward: true
                ),
                caption: state.skimBackwardDestinationMs.map(SkimDestinationLabel.time)
            )
        }
        if state.canRun("skimForward") {
            CompactRoundIntentButton(
                command: "skimForward",
                systemImage: "forward.end.alt.fill",
                size: Gate2ControlSize.skim,
                accessibilityLabel: SkimDestinationLabel.accessibilityLabel(
                    destinationMs: state.skimForwardDestinationMs, backward: false
                ),
                caption: state.skimForwardDestinationMs.map(SkimDestinationLabel.time)
            )
        }
    }

    /// Skips to the next chapter or Shared Margin: a small "Next" chip in the header's trailing corner, above the state
    /// word. The listener hears the next title through its VoiceOver label. The chip is 24 pt tall and its tap area
    /// grows to 44 pt down over the state word and the empty space, and never over the titles or the control row.
    @ViewBuilder
    private var nextNavigation: some View {
        if let nextChapterTitle = state.nextChapterTitle,
           let nextChapterId = state.nextChapterId {
            nextNavigationButton(title: nextChapterTitle, targetID: nextChapterId)
        }
    }

    private var markButton: some View {
        Button(intent: Gate2MarkIntent(command: Gate2CompactApplicationCommand.markPlace)) {
            Image(systemName: "bookmark")
                .font(.title.weight(.semibold))
                .dynamicTypeSize(...Gate2ControlSize.glyphCeiling)
                .foregroundStyle(.white)
                .frame(width: Gate2ControlSize.capture, height: Gate2ControlSize.capture)
                .background(Color.white.opacity(0.16))
                .clipShape(Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mark this place")
    }

    /// Agree, Disagree, Question and Close. Shapes tell them apart, never colour alone.
    private var markChoices: some View {
        HStack(spacing: Gate2ControlSize.rowSpacing) {
            markChoice("agree", glyph: "hand.thumbsup", name: "Agree")
            markChoice("disagree", glyph: "hand.thumbsdown", name: "Disagree")
            markChoice("question", glyph: "questionmark", name: "Question")
            Button(intent: Gate2MarkIntent(command: Gate2CompactApplicationCommand.closeMarkChoices)) {
                Image(systemName: "xmark")
                    .frame(width: Gate2ControlSize.skim)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel("Close")
        }
    }

    private func markChoice(_ stance: String, glyph: String, name: String) -> some View {
        Button(intent: Gate2MarkIntent(command: Gate2CompactApplicationCommand.markStancePrefix + stance)) {
            ViewThatFits {
                VStack(spacing: 2) {
                    Image(systemName: glyph)
                    Text(name).font(.caption2.weight(.semibold)).fixedSize()
                }
                Image(systemName: glyph).font(.title3)
            }
            .dynamicTypeSize(...Gate2ControlSize.captionedGlyphCeiling)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(0.16))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .expandedHitArea(top: 0, bottom: 16) // into the empty gap under the header, as the next-chapter chip's does
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    @ViewBuilder
    private var recordButton: some View {
        #if SM_LOCKED_MARGIN_SPIKE
        if state.marginStartOpensApp && !state.isRecording {
            // Mixed over another app's audio, a start from the Lock Screen can't take the session (#6454): open the
            // app, which starts the Margin there.
            Link(destination: Gate2CompactCommandURL.url(command: "beginInterjection")) {
                Gate2MarginControl(finishes: false)
            }
            .accessibilityLabel("Add a Margin")
        } else {
            // Phone builds only: record in place, without opening the app (#3086).
            Button(intent: Gate2RecordMarginIntent(finish: state.isRecording)) {
                Gate2MarginControl(finishes: state.isRecording)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.isRecording ? "Finish Margin" : "Add a Margin")
        }
        #else
        Link(destination: Gate2CompactCommandURL.url(command: state.isRecording ? "finishInterjection" : "beginInterjection")) {
            Gate2MarginControl(finishes: state.isRecording)
        }
        .accessibilityLabel(state.isRecording ? "Finish Margin" : "Add a Margin")
        #endif
    }

    @ViewBuilder
    private func nextNavigationButton(title: String, targetID: String) -> some View {
        if state.nextNavigationKind == .sharedMargin {
            Button(intent: Gate2NextSharedMarginIntent(interjectionID: targetID)) {
                nextNavigationLabel(label: "Next Margin")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip to next Shared Margin")
        } else {
            Button(intent: Gate2NextChapterIntent(chapterId: targetID)) {
                nextNavigationLabel(label: "Next")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip to next chapter, \(title)")
        }
    }

    private func nextNavigationLabel(label: String) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
            Image(systemName: state.nextNavigationKind == .sharedMargin ? "text.bubble.fill" : "chevron.forward")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(.white.opacity(0.86))
        .padding(.horizontal, 8)
        .frame(minHeight: Gate2ControlSize.nextChipHeight)
        .background(Color.white.opacity(0.12))
        .clipShape(Capsule())
        .expandedHitArea(top: 4, bottom: 16)
    }
}

/// The Margin control: a large circle with only the glyph (#4764, #3692). Start and finish differ by glyph and fill,
/// never by colour alone: a ringed soft disc with the microphone, then a solid white disc with the checkmark. VoiceOver
/// names the action where the control is wrapped.
struct Gate2MarginControl: View {
    let finishes: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(finishes ? Color.white : Color.white.opacity(0.16))
            if !finishes {
                Circle()
                    .strokeBorder(Color.white.opacity(0.86), lineWidth: 2)
            }
            Image(systemName: finishes ? "checkmark" : "mic.fill")
                .font(.title.weight(.semibold))
                .dynamicTypeSize(...Gate2ControlSize.glyphCeiling)
                .foregroundStyle(finishes ? Color.black : Color.white)
        }
        .frame(width: Gate2ControlSize.capture, height: Gate2ControlSize.capture)
        .contentShape(Rectangle())
    }
}

private struct Gate2SharedMarginButtons: View {
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Button(intent: Gate2SharedMarginActionIntent(command: Gate2CompactApplicationCommand.listenToSharedMargin)) {
                Label(compact ? "Play" : "Listen", systemImage: "play.fill")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: compact ? 30 : 38)
                    .foregroundStyle(.white)
                    .background(Color.green.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .expandedHitArea(vertical: compact ? 7 : 3)
            }
            .accessibilityLabel(compact
                ? Gate2LiveActivityAccessibility.playSharedMargin
                : Gate2LiveActivityAccessibility.listenToSharedMargin)
            Button(intent: Gate2SharedMarginActionIntent(command: Gate2CompactApplicationCommand.dismissSharedMargin)) {
                Label(compact ? "Skip" : "Dismiss", systemImage: "xmark")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: compact ? 30 : 38)
                    .foregroundStyle(.white)
                    .background(Color.white.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .expandedHitArea(vertical: compact ? 7 : 3)
            }
            .accessibilityLabel(compact
                ? Gate2LiveActivityAccessibility.skipSharedMargin
                : Gate2LiveActivityAccessibility.dismissSharedMargin)
        }
        .buttonStyle(.plain)
    }
}

private extension Gate2LiveActivityAttributes.ContentState {
    func canRun(_ command: String) -> Bool {
        availableCommands.contains(command)
    }
}

private struct CompactRoundIntentButton: View {
    let command: String
    let systemImage: String
    let size: CGFloat
    var accessibilityLabel: String? = nil
    /// Skim's destination time, drawn under the icon inside the circle so the row keeps its height (#115).
    var caption: String? = nil

    var body: some View {
        Button(intent: Gate2CompactPlaybackIntent(command: command)) {
            Group {
                if let caption {
                    VStack(spacing: 1) {
                        glyph(width: 22, height: 14)
                        Text(caption)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.horizontal, 4)
                    }
                } else {
                    glyph(width: 26, height: 18)
                }
            }
            .dynamicTypeSize(...(caption == nil ? Gate2ControlSize.glyphCeiling : Gate2ControlSize.captionedGlyphCeiling))
            .frame(width: size, height: size)
            .foregroundStyle(.white)
            .background(Color.white.opacity(0.16))
            .clipShape(Circle())
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .accessibilityLabel(accessibilityLabel ?? Gate2LiveActivityAccessibility.label(forCommand: command))
    }

    /// Sized by its frame, not by the text size: the circle never grows, so its arrows must not either.
    private func glyph(width: CGFloat, height: CGFloat) -> some View {
        Image(systemName: systemImage)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: width, height: height)
    }
}

private struct CompactActionIntentButton: View {
    let command: String
    let title: String
    let systemImage: String

    var body: some View {
        Button(intent: Gate2CompactPlaybackIntent(command: command)) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.bold))
                .adaptiveLineLimit()
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(.white)
                .background(Color.white.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .expandedHitArea(vertical: 3)
        }
        .buttonStyle(.plain)
    }
}

/// Sizes of the card's controls (#1940, #3692). They are fixed-size controls, every circle at least the 44 pt touch
/// target. The row is at most two Skims (92 pt), a 16 pt gap and the two 68 pt circles with 14 pt between them
/// (150 pt): 258 pt, inside the 311 pt of content on a 375 pt-wide phone. Text inside a control follows the text size
/// up to a ceiling, because the control does not grow.
enum Gate2ControlSize {
    static let skim: CGFloat = 44
    /// The bookmark and the Margin control. With the header at its tallest the card stays under 160 pt.
    static let capture: CGFloat = 68
    static let captureGap: CGFloat = 14
    static let groupGap: CGFloat = 16
    static let rowSpacing: CGFloat = 4
    static var rowWidth: CGFloat { 2 * skim + rowSpacing + groupGap + 2 * capture + captureGap }
    /// 24 pt, not 28: with the state word (about 16 pt) under it, it keeps the header's trailing column no taller than the titles
    /// (22 + 2 + 16 pt) (LiveActivityLayoutTests).
    static let nextChipHeight: CGFloat = 24
    /// The titles and state word stop growing here, so the controls under them stay on the card (#3857).
    static let headerCeiling: DynamicTypeSize = .xxxLarge
    /// A glyph inside a circle stops growing at this size.
    static let glyphCeiling: DynamicTypeSize = .accessibility1
    /// A skim circle also holds its destination time under the icon, so its contents stop sooner.
    static let captionedGlyphCeiling: DynamicTypeSize = .xLarge
}

private struct AdaptiveLineLimit: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
    }
}

private extension View {
    /// One line at ordinary text sizes, two at accessibility sizes, so a long title wraps instead of shrinking to
    /// nothing (#1940).
    func adaptiveLineLimit() -> some View {
        modifier(AdaptiveLineLimit())
    }

    /// Grows the hit area by different amounts above and below, for a control with something tappable or readable on
    /// one side only (#1940).
    func expandedHitArea(top: CGFloat, bottom: CGFloat) -> some View {
        padding(.top, top).padding(.bottom, bottom)
            .contentShape(Rectangle())
            .padding(.top, -top).padding(.bottom, -bottom)
    }

    /// Grows the hit area to 44 pt without moving anything: the layout keeps its size (#1929).
    func expandedHitArea(vertical: CGFloat) -> some View {
        padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.vertical, -vertical)
    }
}
