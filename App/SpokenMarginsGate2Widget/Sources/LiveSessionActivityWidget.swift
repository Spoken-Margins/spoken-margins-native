import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The live session's Lock Screen and Dynamic Island (#2481): the session clock, the number of Marks, a Mark button
/// that notes this moment without opening the app, and Write a Margin and Speak a Margin, which open the live
/// session (#2833), and for a paper book or other session a Photo capsule that opens it on the camera (#2708).
/// Tapping anywhere else opens it too.
///
/// After End the same card stays for the Resume window as "Ended 14:05 · Resume" (#2883): the time it stopped, and a
/// Resume button that reopens the session. When the window closes the system marks the card stale and the button goes.
struct LiveSessionActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LiveSessionActivityAttributes.self) { context in
            LiveSessionActivityContent(
                state: context.state, sessionStartedAt: context.attributes.sessionStartedAt, isStale: context.isStale
            )
            .widgetURL(LiveSessionDeepLink.url())
            .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.12))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if context.state.readsEndedAutomatically(isStale: context.isStale) {
                        Image(systemName: "stop.circle")
                            .font(.caption)
                            .accessibilityLabel("Live session, ended automatically")
                    } else if let stopped = context.state.endedAt {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.circle")
                                .accessibilityLabel(context.state.stateAccessibilityLabel)
                            Text(stopped, style: .time)
                        }
                        .font(.caption.monospacedDigit())
                    } else {
                        Text(context.state.clockOrigin ?? context.attributes.sessionStartedAt, style: .timer)
                            .font(.caption.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.hasEnded || context.state.readsEndedAutomatically(isStale: context.isStale)
                        ? "Ended" : context.state.isRecordingNow ? "Recording" : markLabel(context.state.markCount))
                        .font(.caption)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.readsEndedAutomatically(isStale: context.isStale) {
                        Text(LiveSessionActivityWords.endedAutomatically)
                            .font(.headline)
                    } else if context.state.hasEnded {
                        LiveSessionResumeButton(sessionId: context.state.sessionId, isStale: context.isStale)
                    } else if context.state.isRecordingNow {
                        LiveSessionFinishButton()
                    } else {
                        VStack(spacing: 8) {
                            LiveSessionMarkButton()
                            LiveSessionMarginLinks(offersPhoto: context.state.offersPhoto)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.hasEnded || context.state.readsEndedAutomatically(isStale: context.isStale) ? "stop.circle" : context.state.isRecordingNow ? "waveform" : "bookmark")
                    .accessibilityLabel(context.state.stateAccessibilityLabel)
            } compactTrailing: {
                if context.state.hasEnded || context.state.readsEndedAutomatically(isStale: context.isStale) {
                    Text("Ended")
                        .font(.caption)
                } else if context.state.isRecordingNow {
                    Text("Rec")
                        .font(.caption)
                } else {
                    Text("\(context.state.markCount)")
                        .font(.caption.monospacedDigit())
                }
            } minimal: {
                Image(systemName: context.state.hasEnded || context.state.readsEndedAutomatically(isStale: context.isStale) ? "stop.circle" : context.state.isRecordingNow ? "waveform" : "bookmark")
                    .accessibilityLabel(context.state.stateAccessibilityLabel)
            }
            .widgetURL(LiveSessionDeepLink.url())
        }
        // The Watch's own size (#6063). Without it the card reached the Watch only as the system's copy of the
        // Dynamic Island, and a tap there showed "open on iPhone" instead of the Watch app's Record button. The
        // playback card has offered it since #3249; `test_live_activity_watch_family` holds every Live Activity to it.
        .supplementalActivityFamilies([.small])
    }

    private func markLabel(_ count: Int) -> String { liveSessionMarkLabel(count) }
}

private func liveSessionMarkLabel(_ count: Int) -> String {
    count == 1 ? "1 Mark" : "\(count) Marks"
}

/// Picks the card for where the system draws it: the Watch Smart Stack gets the small card, the Lock Screen and the
/// iPhone's StandBy the full one (#6063).
private struct LiveSessionActivityContent: View {
    @Environment(\.activityFamily) private var activityFamily
    let state: LiveSessionActivityAttributes.ContentState
    let sessionStartedAt: Date
    let isStale: Bool

    var body: some View {
        switch activityFamily {
        case .small:
            LiveSessionActivitySmallCard(state: state, sessionStartedAt: sessionStartedAt)
        case .medium:
            LiveSessionActivityCard(state: state, sessionStartedAt: sessionStartedAt, isStale: isStale)
        @unknown default:
            LiveSessionActivityCard(state: state, sessionStartedAt: sessionStartedAt, isStale: isStale)
        }
    }
}

/// The Watch Smart Stack card (#6063): what is running and for how long, and whether a Margin is recording, with no
/// buttons. A tap anywhere opens the Watch app on its Record button (`WKSupportsLiveActivityLaunchAttributeTypes`), so
/// a Margin is one more tap away; Mark, Write, Speak and Photo stay on the phone's card.
private struct LiveSessionActivitySmallCard: View {
    /// The state glyph and its frame follow the text size, never below the default, as on the playback card (#1940).
    @ScaledMetric(relativeTo: .caption) private var glyphSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var glyphFrame: CGFloat = 22
    let state: LiveSessionActivityAttributes.ContentState
    let sessionStartedAt: Date

    private var glyph: String {
        state.hasEnded ? "stop.circle" : state.isRecordingNow ? "waveform" : "bookmark"
    }

    private var statusLine: String {
        return state.isRecordingNow ? "Recording a Margin" : liveSessionMarkLabel(state.markCount)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: glyph)
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: glyphFrame, height: glyphFrame)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.clockTitle ?? "Live session")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                Group {
                    if let stopped = state.endedAt {
                        Text("Ended \(stopped, style: .time)")
                    } else {
                        Text(state.clockOrigin ?? sessionStartedAt, style: .timer)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
                Text(statusLine)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

/// How the Lock Screen card behaves as text grows (#3722). The system may cut off a Live Activity taller than 160 pt, so
/// the card stops growing at `textCeiling` (the largest standard size, so an accessibility size reads the same as
/// that) and drops the Write and Speak links once the clock, the state line and the Mark button no longer leave them
/// room. Tapping the card still opens the live session, where both are one tap away. `LiveSessionCardLayoutTests` lays
/// the card out at every size and holds it to 160 pt.
enum LiveSessionCardLayout {
    static let textCeiling: DynamicTypeSize = .xxxLarge
    static let marginLinksCeiling: DynamicTypeSize = .xLarge

    static func showsMarginLinks(at size: DynamicTypeSize) -> Bool { size <= marginLinksCeiling }
}

/// The Lock Screen card, as its own view so `LiveSessionCardLayoutTests` can render it at real text sizes.
struct LiveSessionActivityCard: View {
    let state: LiveSessionActivityAttributes.ContentState
    let sessionStartedAt: Date
    let isStale: Bool
    /// The size the listener chose, read before the ceiling below clamps it for the card's own content.
    @Environment(\.dynamicTypeSize) private var chosenTextSize

    var body: some View {
        Group {
            if state.readsEndedAutomatically(isStale: isStale) {
                autoEndedCard
            } else if let stopped = state.endedAt {
                endedCard(stopped: stopped)
            } else {
                runningCard
            }
        }
        .dynamicTypeSize(...LiveSessionCardLayout.textCeiling)
        .padding(16)
    }

    private var runningCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.clockTitle ?? "Live session")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                    Text(state.clockOrigin ?? sessionStartedAt, style: .timer)
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if state.isRecordingNow {
                        Label("Recording a Margin", systemImage: "waveform")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text(liveSessionMarkLabel(state.markCount))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if state.isRecordingNow {
                    LiveSessionFinishButton()
                } else {
                    LiveSessionMarkButton()
                }
            }
            if !state.isRecordingNow, LiveSessionCardLayout.showsMarginLinks(at: chosenTextSize) {
                LiveSessionMarginLinks(offersPhoto: state.offersPhoto)
            }
        }
    }

    /// "Ended 14:05 · Resume": when the session stopped, not when End was tapped, and the one button that undoes it.
    /// The Marks and Margin links go while it is ended; the session screen still takes a Margin, and Resume brings
    /// them back.
    private func endedCard(stopped: Date) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.clockTitle ?? "Live session")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Text("Ended \(stopped, style: .time)")
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(liveSessionMarkLabel(state.markCount))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            LiveSessionResumeButton(sessionId: state.sessionId, isStale: isStale)
        }
    }
}

extension LiveSessionActivityCard {
    /// "Ended automatically" (#5628 Design, screen 3): nobody ended the session and it ended itself 8 hours after its
    /// start. No Mark, no Margin links and no Resume; "at 11:48" once the app has worked out where it ended.
    fileprivate var autoEndedCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Live session")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Text(LiveSessionActivityWords.endedAutomatically)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let stopped = state.endedAt {
                    Text("at \(stopped, style: .time)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "stop.circle")
                .font(.title2)
                .foregroundStyle(.white)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live session, ended automatically.")
    }
}

/// Words the live session's card shares with the app.
enum LiveSessionActivityWords {
    static let endedAutomatically = "Ended automatically"
}

/// Resume, for the window after End. Once the card is stale (the window closed) there is nothing to tap.
private struct LiveSessionResumeButton: View {
    let sessionId: String?
    let isStale: Bool

    var body: some View {
        if let sessionId, !isStale {
            Button(intent: LiveSessionResumeIntent(sessionId: sessionId)) {
                Label("Resume", systemImage: "play.fill")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minWidth: 88, minHeight: 44)
            }
            .tint(LiveSessionActivityStyle.buttonTint)
            .accessibilityLabel("Resume the session")
        }
    }
}

private struct LiveSessionMarkButton: View {
    var body: some View {
        Button(intent: LiveSessionMarkIntent()) {
            Label("Mark", systemImage: "bookmark.fill")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: 88, minHeight: 44)
        }
        .tint(LiveSessionActivityStyle.buttonTint)
        .accessibilityLabel("Mark this moment")
    }
}

/// Finish, while a spoken Margin records (#3499): stops and saves it without opening the app.
private struct LiveSessionFinishButton: View {
    var body: some View {
        Button(intent: LiveSessionFinishMarginIntent()) {
            Label("Finish Margin", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: 88, minHeight: 44)
        }
        .tint(LiveSessionActivityStyle.buttonTint)
        .accessibilityLabel("Finish and save the spoken Margin")
    }
}

/// Write a Margin and Speak a Margin: each opens Spoken Margins on the live session, with the written field ready
/// or the spoken Margin already recording (#2833). A session that takes Photo Margins adds Photo, which opens it on the
/// camera, and the three share the row with short labels (`LiveSessionMarginLink`, #2708).
///
/// At the larger text sizes the row is dropped (`LiveSessionCardLayout`). This check is the one the Dynamic Island
/// relies on; the Lock Screen card makes the same check first, so its stack leaves no gap where the row was.
private struct LiveSessionMarginLinks: View {
    let offersPhoto: Bool?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if LiveSessionCardLayout.showsMarginLinks(at: dynamicTypeSize) {
            HStack(spacing: 10) {
                ForEach(LiveSessionMarginLink.links(offersPhoto: offersPhoto), id: \.action.rawValue) { link($0) }
            }
        }
    }

    private func link(_ item: LiveSessionMarginLink) -> some View {
        Link(destination: LiveSessionDeepLink.url(item.action)) {
            Label(item.title, systemImage: item.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.white.opacity(0.16), in: Capsule())
        }
        .accessibilityLabel(item.accessibilityLabel)
    }
}

/// The live session card's button tint. A fixed sky blue, the same literal as the progress mark on the shared-Margin card
/// (`Gate2LiveActivityWidget`), not `.blue`: the widget sets no colour scheme, and the system blue measures 4.46:1 on the
/// plate when it resolves to its light value (#3739). `AppColorContrastAudit.liveActivityPairs` measures this colour.
private enum LiveSessionActivityStyle {
    static let buttonTint = Color(red: 0.34, green: 0.71, blue: 0.91)
}
