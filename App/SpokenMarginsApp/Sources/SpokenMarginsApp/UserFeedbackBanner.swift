import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

struct UserFeedbackEvent: Identifiable, Equatable {
    typealias Kind = FeedbackBannerPolicy.Kind

    let id = UUID()
    let kind: Kind
    let message: String
    /// Repeats the failed action. Only an error offers it, and the banner then shows Retry. The key names
    /// the action, so trying it again another way can withdraw a stale offer.
    struct Retry {
        let key: String
        let action: @MainActor () -> Void
    }

    var retry: Retry? = nil

    /// One button on a confirmation, such as Play now after an add (#784).
    struct Action {
        let title: String
        let accessibilityLabel: String
        let identifier: String
        let perform: @MainActor () -> Void
        /// Whether the button is already done or offered on screen (Play now once something plays, Follow once followed).
        /// The banner leaves as soon as it is, and an event that is done when reported never shows (#6208).
        var isDone: (@MainActor () -> Bool)? = nil
    }

    var action: Action? = nil

    /// The listen a summary or transcription failure is about. While that listen's playback screen shows,
    /// the event is a one-line tag at its top instead of this banner (#430).
    var origin: FeedbackOrigin? = nil

    /// The news that a Margin was saved. It may cover a Retry about a voice Margin's transcript, so a
    /// saved Margin is never left looking like the failed one (#3793).
    var savesMargin = false

    /// The outcome of a Retry the listener just tapped (its start, its result or why it couldn't run). It may cover
    /// any Retry, so the answer to their tap is what they see (#5418).
    var answersRetryTap = false

    /// The banner's own SF Symbol in place of the kind's, for an import that was a new draft, the same text or a question
    /// (#5523). Nil for every other banner.
    var symbol: String? = nil

    /// Each event is new, so its id decides equality; the retry action can't be compared.
    static func == (lhs: UserFeedbackEvent, rhs: UserFeedbackEvent) -> Bool {
        lhs.id == rhs.id
    }

    func mayBeReplaced(by newer: UserFeedbackEvent) -> Bool {
        FeedbackBannerPolicy.mayReplace(
            currentKind: kind,
            currentOffersRetry: retry != nil,
            with: newer.kind,
            currentIsMarginTranscription: origin?.work == .marginTranscription,
            newSavesMargin: newer.savesMargin,
            newAnswersRetryTap: newer.answersRetryTap
        )
    }
}

extension Gate1AppModel {
    /// URLError's default description is a raw domain/code string, which is not useful to a listener.
    nonisolated static func userFacingMessage(for urlError: URLError) -> String {
        switch urlError.code {
        case .timedOut:
            return "The request timed out. Please try again."
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return "You appear to be offline. Check your connection and try again."
        case .badServerResponse, .fileDoesNotExist, .resourceUnavailable, .zeroByteResource:
            return "The server couldn’t provide anything at that address. Check the link and try again."
        case .badURL, .unsupportedURL, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
            return "That address couldn’t be reached. Check the link and try again."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return "A secure connection to that site couldn’t be made."
        default:
            return "The network request failed. Please try again."
        }
    }
}

/// The app's top banner. Confirmations and warnings dismiss themselves and let taps through. An error
/// stays until the listener closes it or retries (#310), so it takes taps, as does a confirmation
/// with an action (#784).
///
/// #6208 (Cole, 2026-12-12: "not possible to dismiss", "covering something like the paste option"): every banner that takes
/// taps shows its × and closes on a swipe up; it moves down below a control marked `feedbackBannerKeepClear()` (a Paste);
/// and an ordinary-size success or warning is two lines at most.
struct UserFeedbackBanner: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.feedbackDeliveryEffects) private var effects
    @Environment(\.feedbackBannerHold) private var hold
    @Environment(\.feedbackKeepClear) private var keepClear
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var focusedPart: Part?
    @State private var dragOffset: CGFloat = 0
    /// Where the banner sits before any move, in screen points, measured before the keep-clear offset is applied.
    @State private var restingBand: FeedbackBannerSurroundings.Band?
    /// The bottom of the space the floating banner may use, in screen points.
    @State private var spaceBottom: Double = .infinity
    let feedback: UserFeedbackEvent
    /// False for the sticky error above the content, which pushes the content down and never moves (`StickyTopBanners`).
    var floats = true

    private enum Part: Hashable { case message, action }

    /// Only the listener dismisses it, or a newer banner replaces it. An error always has been so; with
    /// VoiceOver or Switch Control a banner that offers an action is too (#1927).
    private var staysUntilDismissed: Bool {
        FeedbackBannerPolicy.autoDismissSeconds(
            for: feedback.kind,
            offersAction: feedback.action != nil,
            assistiveTechnologyRunning: effects.assistiveTechnologyRunning()
        ) == nil
    }

    /// At accessibility sizes the message gets the full width and the buttons move to their own row (#1935).
    private var largeText: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Whether the banner takes taps; one that does can always be closed (#6208).
    private var takesTaps: Bool {
        FeedbackBannerSurroundings.takesTaps(
            kind: feedback.kind, offersAction: feedback.action != nil, staysUntilDismissed: staysUntilDismissed)
    }

    /// How far the banner moves down to keep clear of a Paste or other marked control (#6208).
    private var keepClearShift: CGFloat {
        guard floats, let restingBand, let keepClear, !keepClear.bands.isEmpty else { return 0 }
        return CGFloat(FeedbackBannerSurroundings.downwardShift(
            banner: restingBand, keepClear: Array(keepClear.bands.values), limit: spaceBottom))
    }

    var body: some View {
        if floats {
            // The frame fills the overlay only to learn how far down the banner may move; empty space takes no taps.
            card
                .frame(maxHeight: .infinity, alignment: .top)
                .onGeometryChange(for: Double.self) { Double($0.frame(in: .global).maxY.rounded()) } action: { bottom in
                    if spaceBottom != bottom { spaceBottom = bottom }
                }
        } else {
            card
        }
    }

    private var card: some View {
        bannerLayout
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .foregroundStyle(AppColors.text)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.border))
            .padding(.top, 44)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                // The card itself is below the 44 pt top padding.
                let band = FeedbackBannerSurroundings.Band(top: (frame.minY + 44).rounded(), bottom: frame.maxY.rounded())
                if restingBand != band { restingBand = band }
            }
            .offset(y: keepClearShift + min(0, dragOffset))
            .motionAnimation(.easeOut(duration: 0.2), value: keepClearShift)
            .allowsHitTesting(takesTaps)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in hold?.setTouched(true) }
                    .onEnded { _ in hold?.setTouched(false) }
            )
            // A swipe up closes it; the card follows the finger up, never down (#6208).
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in dragOffset = value.translation.height }
                    .onEnded { value in
                        if FeedbackBannerSurroundings.swipeCloses(
                            translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height) {
                            model.dismissFeedback(id: feedback.id)
                        }
                        withMotion(.easeOut(duration: 0.2)) { dragOffset = 0 }
                    }
            )
            .onChange(of: focusedPart) { _, part in hold?.setFocused(part != nil) }
            .onDisappear { hold?.reset() }
    }

    @ViewBuilder
    private var bannerLayout: some View {
        if largeText {
            VStack(alignment: .leading, spacing: 8) {
                messageRow
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(alignment: .leading, spacing: 4) { buttons }
                }
            }
        } else {
            HStack(spacing: 10) {
                messageRow
                buttons
            }
        }
    }

    private var messageRow: some View {
        HStack(spacing: 10) {
            Image(systemName: feedback.symbol ?? iconName)
                .foregroundStyle(feedback.symbol == nil ? iconColor : AppColors.evergreen)
                .modifier(DraftBannerIconRise(active: feedback.symbol == "doc.on.doc", id: feedback.id))
            Text(feedback.message)
                .font(.subheadline.weight(.semibold))
                .lineLimit(FeedbackBannerSurroundings.messageLineLimit(kind: feedback.kind, accessibilitySize: largeText))
                .truncationMode(.middle) // "Added Losing The Human… Arts to Library." keeps what happened at both ends
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(.escape) { if takesTaps { model.dismissFeedback(id: feedback.id) } } // two-finger scrub (#6208)
        .accessibilityFocused($focusedPart, equals: .message)
        .accessibilityIdentifier("app.feedback.banner")
    }

    @ViewBuilder
    private var buttons: some View {
        if let action = feedback.action {
            Button {
                model.dismissFeedback(id: feedback.id)
                action.perform()
            } label: {
                Text(action.title).frame(minHeight: 44).contentShape(Rectangle())
            }
            .filledActionButton()
            .accessibilityLabel(action.accessibilityLabel)
            .accessibilityFocused($focusedPart, equals: .action)
            .accessibilityIdentifier(action.identifier)
        }
        if feedback.kind == .error, let retry = feedback.retry {
            Button("Retry") {
                model.dismissFeedback(id: feedback.id)
                retry.action()
            }
            .buttonStyle(.bordered)
            .tint(AppColors.evergreen)
            .frame(minHeight: largeText ? 44 : nil)
            .accessibilityIdentifier("app.feedback.retry")
        }
        if takesTaps {
            Button {
                model.dismissFeedback(id: feedback.id)
            } label: {
                TapTargetIcon(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("app.feedback.dismiss")
        }
    }

    private var iconName: String {
        switch feedback.kind {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private var iconColor: Color {
        switch feedback.kind {
        case .success: AppColors.green
        case .warning: AppColors.warningText
        case .error: AppColors.dangerText // octagon, not triangle: must differ from warnings by shape (#308)
        }
    }
}

/// The banner again, on a sheet. The model's line goes to the root's banner, which a sheet covers, so a control on the
/// sheet that reports one looks like it did nothing (#3402). A sheet whose controls can report one uses this. It only
/// mirrors: the root still announces the line and times it out, and when the model drops the event this copy goes too.
///
/// It reads the model's event as it is drawn, with no copy of its own. It once kept a copy that filled only on a later
/// change, so a sheet opened while an error was already up showed nothing, and the error never times out (#3858).
struct SheetFeedbackPresentation: ViewModifier {
    @EnvironmentObject private var model: Gate1AppModel
    /// The sheet's own keep-clear controls; the root's, under the sheet, can't move this copy (#6208).
    @State private var keepClear = FeedbackKeepClearRegistry()

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let feedback = model.feedbackEvent { UserFeedbackBanner(feedback: feedback).padding(.horizontal, 16) }
            }
            .environment(\.feedbackKeepClear, keepClear)
    }
}

/// The last failure on an item, readable after its banner has gone (#310).
struct ItemLastFailureCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    let itemId: String

    var body: some View {
        if let failure = model.itemFailures.lastFailure(itemId: itemId) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(AppColors.dangerText)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last problem, \(failure.occurredAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                    Text(failure.message)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                Button {
                    model.clearLastFailure(itemId: itemId)
                } label: {
                    TapTargetIcon(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear last problem")
                .accessibilityIdentifier("item.lastFailure.clear")
            }
            .padding(12)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.border))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("item.lastFailure")
        }
    }
}

/// A new draft's banner icon (#5523): its front page rises 8 pt and fades in once, over 0.45 s. Still under Reduce Motion.
private struct DraftBannerIconRise: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool
    let id: UUID
    @State private var risen = false

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content
                .offset(y: risen ? 0 : 8)
                .opacity(risen ? 1 : 0)
                .onAppear { withMotion(.easeOut(duration: 0.45)) { risen = true } }
                .onChange(of: id) { _, _ in
                    risen = false
                    withMotion(.easeOut(duration: 0.45)) { risen = true }
                }
        } else {
            content
        }
    }
}
