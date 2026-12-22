import SessionKit
import SwiftUI

/// The two panes of the live session screen (#3491). Presentation only: choosing one never changes the session.
enum LiveSessionPane: String, CaseIterable, Hashable {
    case margins = "Margins"
    case session = "Session"

    var symbol: String {
        switch self {
        case .margins: "quote.bubble"
        case .session: "clock"
        }
    }

    var identifier: String {
        switch self {
        case .margins: "liveSession.margins.button"
        case .session: "liveSession.session.button"
        }
    }
}

/// What the dock's clock row says at one moment: the big clock, a small line beside it, and what VoiceOver reads.
struct LiveSessionDockClock: Equatable {
    let main: String
    let caption: String?
    let accessibility: String
    /// How much of a practice has gone, 0 to 1 (#4678): a ring left of the clock fills clockwise. Nil draws no ring.
    var progress: Double?
}

/// The bottom of the live session screen, drawn like the playback screen's dock (#3491): the pane switch, then the
/// session clock with End at the right of the same row, then Add a Margin with the pencil beside it. Nothing in it
/// scrolls (except at accessibility text sizes, where it is capped like playback's). It holds values and closures
/// only; `LiveSessionView` owns the session.
struct LiveSessionDock: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The session clock: 28 pt at the default text size, growing with the listener's setting (#3726).
    @ScaledMetric(relativeTo: .title) private var clockFontSize: CGFloat = 28
    @Binding var pane: LiveSessionPane
    let marginCount: Int
    let isRunning: Bool
    /// When Resume stops being offered for an ended session; nil when it isn't offered.
    let resumeUntil: Date?
    let clock: (Date) -> LiveSessionDockClock
    let end: () -> Void
    let resume: () -> Void
    let record: () -> Void
    let write: () -> Void
    /// Add a Margin with a photo (#2708). Nil where Photo isn't offered (a meeting, an audiobook).
    var photo: (() -> Void)?
    /// A recording or a written Margin is already open elsewhere (the item's, from the mini player).
    var addIsDisabled = false
    /// Photo is off while the camera is open, a photo waits for its words, or a Margin is recording or being filed.
    var photoIsDisabled = false
    /// Paste a copied picture onto a new Margin (#6389). Nil unless the clipboard holds a picture copied during this
    /// session and Paste may act now (`LiveSessionPastedPicture.offers(at: .dock, …)`): the key is not drawn otherwise.
    var paste: (([NSItemProvider]) -> Void)?

    var body: some View {
        VStack(spacing: PaneDockSpacing.row) {
            PaneSwitchControl(
                panes: LiveSessionPane.allCases,
                selection: $pane,
                symbol: { $0.symbol },
                title: { $0.rawValue },
                accessibilityTitle: { pane in
                    pane == .margins && marginCount > 0 ? "Margins, \(marginCount)" : pane.rawValue
                },
                identifier: { $0.identifier },
                badge: { pane in pane == .margins && marginCount > 0 ? "\(marginCount)" : nil },
                groupLabel: "Live session view",
                groupIdentifier: "liveSession.viewSwitch")
            clockRow
            addButtons
                // Paste rises in when a picture is copied, and goes when it can't act (#6389); still under Reduce Motion.
                .motionAnimation(.easeOut(duration: 0.45), value: paste != nil)
        }
        .padding(.horizontal, 22)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(AppColors.listeningBackground)
        .overlay(alignment: .top) { Rectangle().fill(AppColors.watchSecondary.opacity(0.24)).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("liveSession.dock")
        .boundedScrollDock(dynamicTypeSize.isAccessibilitySize)
    }

    /// Add Margin and Write, then Photo and Paste where they are offered. At the accessibility sizes the dock scrolls,
    /// so Photo and Paste take their own row there and stay reachable, as the other two do.
    @ViewBuilder
    private var addButtons: some View {
        let buttons = MarginAddButtons(
            record: record, write: write,
            recordIdentifier: "liveSession.addMargin.button",
            writeIdentifier: "liveSession.write.button",
            isDisabled: !isRunning || addIsDisabled)
        if photo != nil || paste != nil {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) {
                    buttons
                    HStack(spacing: 8) { pictureKeys }
                }
            } else {
                HStack(spacing: 8) {
                    buttons
                    pictureKeys
                }
            }
        } else {
            buttons
        }
    }

    @ViewBuilder
    private var pictureKeys: some View {
        if let photo { photoButton(photo) }
        if let paste {
            LiveSessionPasteKey(
                side: dynamicTypeSize.isAccessibilitySize ? 72 : 52,
                hint: LiveSessionPastedPicture.dockAccessibilityHint,
                identifier: "liveSession.paste.button",
                onPaste: paste)
            .layoutPriority(1)
        }
    }

    private func photoButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(LiveSessionPhotoMargin.buttonTitle, systemImage: "camera.fill")
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                .padding(.horizontal, 6)
        }
        .buttonStyle(InterjectButtonStyle())
        .disabled(!isRunning || addIsDisabled || photoIsDisabled)
        .accessibilityLabel(LiveSessionPhotoMargin.buttonAccessibilityLabel)
        .accessibilityIdentifier("liveSession.photo.button")
        // The row fits Add Margin, Write and Photo at an ordinary width: Add Margin gives way first.
        .layoutPriority(1)
    }

    private var clockRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                let line = clock(context.date)
                HStack(spacing: 10) {
                    if let progress = line.progress { PracticeRing(progress: progress) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(line.main)
                            .font(.system(size: clockFontSize, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        // The caption's line is kept when there is none, so its coming and going with the clock
                        // never moves the pane switch above the row (#6479).
                        Text(line.caption ?? " ")
                            .font(.caption)
                            .foregroundStyle(AppColors.watchSecondary)
                            .lineLimit(1)
                            .opacity(line.caption == nil ? 0 : 1)
                            .accessibilityHidden(line.caption == nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.accessibility)
            }
            endOrResume
        }
        .frame(minHeight: 44)
    }

    /// Resume replaces End once the session has ended, for the 10 minutes after it (#2883), the same as the Watch's
    /// and the Lock Screen card's. It goes when the window closes, without the screen redrawing for another reason, and
    /// leaves its room behind: at the accessibility sizes, where it has a line of its own, the row shrank and the pane
    /// switch above it dropped under the listener's finger (#6479). The listener's own End may change the row.
    @ViewBuilder
    private var endOrResume: some View {
        if isRunning {
            Button(action: end) {
                Label("End", systemImage: "stop.circle").frame(minHeight: 44).padding(.horizontal, 6)
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityLabel("End session")
            .accessibilityIdentifier("liveSession.endSession")
        } else if let until = resumeUntil {
            TimelineView(.explicit([min(Date.now, until), until])) { context in
                if context.date < until {
                    Button(action: resume) {
                        Label("Resume", systemImage: "play.circle").frame(minHeight: 44).padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppColors.evergreen)
                    .foregroundStyle(AppColors.onEvergreen)
                    .accessibilityLabel("Resume session")
                    .accessibilityIdentifier("liveSession.resume")
                } else {
                    Button {} label: {
                        Label("Resume", systemImage: "play.circle").frame(minHeight: 44).padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppColors.evergreen)
                    .foregroundStyle(AppColors.onEvergreen)
                    .disabled(true)
                    .hidden()
                    .accessibilityHidden(true)
                }
            }
        }
    }
}

/// The practice's countdown ring (#4678): lime filling clockwise on a faint white track. Decoration: the clock beside it
/// carries the time, and VoiceOver reads the clock's line.
private struct PracticeRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.14), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(AppColors.listeningAccent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

private enum PaneDockSpacing {
    /// Spacing only is tightened, as on the playback dock, so the dock stays a small part of a short phone.
    static let row: CGFloat = 4
}

/// The screen's running state: a pane that fills the room, an optional mini player pill, and the dock. The dock
/// sits in the bottom safe area, so End stays on screen however many Margins the pane holds (#3491).
struct LiveSessionStage<Pane: View, Pill: View, Dock: View>: View {
    let pane: Pane
    let pill: Pill
    let dock: Dock

    var body: some View {
        pane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    pill
                    dock
                }
            }
    }
}
