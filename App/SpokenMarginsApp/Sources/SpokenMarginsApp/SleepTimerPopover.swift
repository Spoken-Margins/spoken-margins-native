import SessionKit
import SwiftUI

/// The moon's popover in Listening options (#5736 Design): End of {Noun} first, then End of Chapter where it applies,
/// then four minute chips. Reopened while a timer runs, it leads with the time left, where it stops, and a strip of the
/// queue with the moon at the stop. Every choice arms the timer and closes the popover, as before.
struct SleepTimerPopover: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// End of Chapter's row follows the playhead (#2074): the popover redraws on the clock's ticks.
    @State private var playbackTick = 0
    /// The item playing's time left at the listener's speed, as the player works it out; nil when it isn't known.
    let itemRemaining: SleepTimerPolicy.ItemTimeLeft?
    /// The player's window width, once measured: at accessibility sizes the popover grows to it less 16 pt each side.
    var windowWidth: CGFloat?
    let close: () -> Void

    private static let minuteChoices = [15, 30, 45, 60]
    private static let minuteModes: [Int: SleepTimerMode] = [15: .minutes15, 30: .minutes30, 45: .minutes45, 60: .minutes60]

    var body: some View {
        let _ = playbackTick
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Sleep Timer")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                if model.sleepTimerIsActive {
                    setState
                    Divider().padding(.vertical, 2)
                }
                choices
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        .frame(
            minWidth: dynamicTypeSize.isAccessibilitySize ? nil : 300,
            idealWidth: SleepTimerStopPreview.popoverWidth(
                windowWidth: windowWidth.map(Double.init), accessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
        )
    }

    // MARK: Set

    @ViewBuilder
    private var setState: some View {
        let now = Date()
        let queued = model.sleepTimerQueuedItems
        let currentSeconds = itemRemaining?.seconds
        let chapterSeconds = model.sleepTimerChapterTimeLeft?.seconds
        Text(model.sleepTimerDescription(itemRemaining: itemRemaining))
            .font(.system(size: 40, weight: .semibold).monospacedDigit())
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("playback.sleepTimer.readout")
        if let line = SleepTimerStopPreview.line(
            state: model.sleepTimerState, now: now, noun: model.sleepTimerNoun, currentRemainingSeconds: currentSeconds, queued: queued) {
            // One line, the title cut at its tail (#5736 Design, Screens 5); at accessibility sizes nothing truncates
            // (Screens 13), so it wraps there.
            Text(line)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("playback.sleepTimer.stopLine")
        }
        if let strip = SleepTimerStopPreview.strip(
            state: model.sleepTimerState, now: now, currentRemainingSeconds: currentSeconds, queued: queued,
            chapterRemainingSeconds: chapterSeconds) {
            SleepTimerStripView(strip: strip)
                .padding(.top, 26)
                .accessibilityHidden(true) // the stop line says the same
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { extendButton; offButton }
            VStack(spacing: 8) { extendButton; offButton }
        }
        .padding(.top, 6)
    }

    private var extendButton: some View {
        Button {
            model.extendSleepTimerBy15Minutes()
        } label: {
            Text("+15 min").frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityLabel("Add 15 minutes")
        .accessibilityIdentifier("playback.sleepTimer.extend")
    }

    private var offButton: some View {
        Button {
            model.cancelSleepTimer()
        } label: {
            Text("Turn Off").frame(maxWidth: .infinity)
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityIdentifier("playback.sleepTimer.off")
    }

    // MARK: Choosing

    @ViewBuilder
    private var choices: some View {
        VStack(spacing: 0) {
            if model.canUseEndOfItemSleepTimer {
                choiceRow(
                    title: SleepTimerPolicy.endOfItemTitle(noun: model.sleepTimerNoun),
                    value: itemRemaining?.text, spokenValue: itemRemaining?.spokenText,
                    id: "playback.sleepTimer.endOfItem"
                ) { choose(.endOfItem) }
            }
            if model.canUseEndOfChapterSleepTimer {
                if model.canUseEndOfItemSleepTimer { Divider() }
                let chapterLeft = model.sleepTimerChapterTimeLeft
                choiceRow(
                    title: "End of Chapter", value: chapterLeft?.text, spokenValue: chapterLeft?.spokenText,
                    id: "playback.sleepTimer.endOfChapter"
                ) {
                    choose(.endOfChapter)
                }
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { minuteChips }
            VStack(spacing: 8) { minuteChips }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var minuteChips: some View {
        ForEach(Self.minuteChoices, id: \.self) { minutes in
            Button {
                if let mode = Self.minuteModes[minutes] { choose(mode) }
            } label: {
                Text("\(minutes) min")
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(SleepTimerChipStyle())
            .accessibilityLabel("\(minutes) minutes")
            .accessibilityIdentifier("playback.sleepTimer.minutes\(minutes)")
        }
    }

    private func choiceRow(title: String, value: String?, spokenValue: String?, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title)
                    Spacer(minLength: 8)
                    if let value { Text(value).font(.subheadline).foregroundStyle(AppColors.secondaryText) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let value { Text(value).font(.subheadline).foregroundStyle(AppColors.secondaryText) }
                }
            }
            .foregroundStyle(AppColors.text)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }

    private func choose(_ mode: SleepTimerMode) {
        model.armSleepTimer(mode)
        close()
    }
}

/// A minute chip: a capsule in the listening panel's fill (#5736 Design: "fills are the listening panel"), never lime,
/// which is kept for Play.
private struct SleepTimerChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white) // the audited "listening body" pair: white on the fixed listening background
            .padding(.horizontal, 10)
            .background(AppColors.listeningBackground, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The strip under the stop line (#5736 Design, Screens 8): what will still play is an outline, what comes after the
/// stop is solid and faint, and the moon sits over the stop. Outline against solid tells them apart without colour.
private struct SleepTimerStripView: View {
    let strip: SleepTimerStopPreview.Strip
    private let gap = 4.0
    private let minimum = 16.0

    var body: some View {
        GeometryReader { proxy in
            let total = Double(proxy.size.width)
            let widths = strip.widths(totalWidth: total, gap: gap, minimum: minimum)
            ZStack(alignment: .topLeading) {
                HStack(spacing: gap) {
                    ForEach(Array(strip.segments.enumerated()), id: \.offset) { index, segment in
                        segmentView(segment, width: widths.indices.contains(index) ? widths[index] : minimum)
                    }
                }
                .frame(height: 10)
                Image(systemName: "moon.zzz")
                    .font(.system(size: 20))
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(width: 26, height: 22)
                    .offset(x: max(0, min(total - 26, strip.stopX(totalWidth: total, gap: gap, minimum: minimum) - 13)), y: -24)
            }
        }
        .frame(height: 10)
    }

    private func segmentView(_ segment: SleepTimerStopPreview.Strip.Segment, width: Double) -> some View {
        let plays = max(0, min(1, segment.playsFraction)) * width
        return HStack(spacing: 0) {
            if plays > 0 {
                Capsule().strokeBorder(AppColors.listeningAccent, lineWidth: 1.5).frame(width: plays)
            }
            if width - plays > 0 {
                Capsule().fill(AppColors.text.opacity(0.16)).frame(width: width - plays)
            }
        }
        .frame(width: width, height: 10)
    }
}
