import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// What the Library knows about a copied link (#1379). It looks at the clipboard only through the change
/// count and iOS's pattern check for a web link, neither of which reads the copied text or shows the
/// "Allow Paste" alert, so the app never appears to read the clipboard. The link itself is read when the
/// listener taps a system Paste button on the card.
@MainActor
final class ClipboardLinkOfferModel: ObservableObject {
    private static let handledKey = "library.clipboardLinkOffer.handledChangeCount"

    @Published private(set) var offer: ClipboardLinkOffer
    /// The listener tapped a Paste button on the card, and the import hasn't succeeded yet.
    @Published private(set) var isAdding = false
    /// The app expects a reply from the listener's AI (#5472, Design 2c): read from `UserDefaults` at each check, because
    /// the Your AI screen starts it and any arrival ends it.
    @Published private(set) var replyExpectation: AIReplyExpectation?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.handledKey) as? Int
        offer = ClipboardLinkOffer(handledChangeCount: stored)
    }

    /// The card's Paste took a reply from the listener's AI and its list is still being read (#5472). Opening the Add
    /// sheet settles the copy but leaves this, so the card is still there to say how the list went.
    @Published private(set) var isReadingList = false

    /// The card shows while a copied link is on offer, while this card's own import is running or failed, and while its
    /// list is read.
    var showsCard: Bool { offer.isOffered || isAdding || isReadingList }

    func refresh() async {
        let check = await Self.checkClipboard()
        // Checks can overlap (appearing, returning to the app, a copy). A stale answer is dropped; the copy that outdated it triggers its own check.
        #if canImport(UIKit)
        guard UIPasteboard.general.changeCount == check.changeCount else { return }
        #endif
        offer.observe(changeCount: check.changeCount, signals: check.signals)
        replyExpectation = AIReplyExpectation.load(from: defaults)
    }

    /// The card reads "Your AI's reply" and keeps no timer: a reply is expected and this copy isn't the app's own prompt.
    /// It shows on exactly the conditions it always did (iOS's link check, #1379); only its label and timer change.
    var labelsReply: Bool { replyExpectation?.labelsCard(offer, at: Date()) ?? false }

    /// The listener closed the card while it read "Your AI's reply": the app stops expecting one.
    func endReplyExpectation() {
        AIReplyExpectation.end(defaults: defaults)
        replyExpectation = nil
    }

    /// Reads the change count and asks iOS content-free questions about the clipboard. None reads the copied text.
    private nonisolated static func checkClipboard() async -> (changeCount: Int, signals: ClipboardLinkOffer.Signals) {
        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let changeCount = pasteboard.changeCount
        let probableLink: PartialKeyPath<UIPasteboard.DetectedValues> = \.probableWebURL
        let found = (try? await pasteboard.detectedPatterns(for: [probableLink])) ?? []
        let signals = ClipboardLinkOffer.Signals(
            probableWebURL: found.contains(probableLink), hasURLs: pasteboard.hasURLs,
            hasStrings: pasteboard.hasStrings, itemCount: pasteboard.numberOfItems,
            types: pasteboard.types)
        return (changeCount, signals)
        #else
        return (0, .init(probableWebURL: false, hasURLs: false, hasStrings: false, itemCount: 0))
        #endif
    }

    func beganAdding() { isAdding = true }

    func beganReadingList() { isReadingList = true }

    /// The card's list read ended, or the listener closed the card while it ran.
    func endedReadingList() { isReadingList = false }

    /// Dismissed, added, or the Add sheet opened: this copy isn't offered again.
    func markHandled() {
        isAdding = false
        offer.markHandled()
        if let handled = offer.handledChangeCount { defaults.set(handled, forKey: Self.handledKey) }
    }
}

/// The Library's offer to add a copied link, on one compact line (#2835). iOS reads the clipboard without
/// the "Allow Paste" alert only for the system Paste button, so there is one of them: "Link detected" with
/// Paste. That tap is the permission to read the clipboard, so a link is added to the Library at once, with no
/// second step (owner, 2026-10-29, #2944); the listener deletes the item if they didn't want it. Every tap shows
/// something: a reading spinner, the import's progress, the new item in the Library or a message. Text that is
/// not a link is never added from here. A reply from the listener's own AI (a link list) goes to the arrival, and while
/// one is expected the card reads "Your AI's reply" and keeps no timer (#5472, Design 2c).
struct ClipboardLinkOfferCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var clipboard: ClipboardLinkOfferModel
    @State private var stage = Stage.offered
    @State private var message: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var hold = FeedbackBannerHold()
    @AccessibilityFocusState private var focusedPart: Part?

    /// The parts VoiceOver or Switch Control can focus; the timer waits while one has focus (#3720).
    private enum Part: Hashable { case title, paste, dismiss }

    private enum Stage: Equatable {
        case offered
        /// The Paste tap landed and the clipboard is being read.
        case reading
        /// The paste held a reply from the listener's AI and the arrival is reading it (#5472).
        case readingList
    }

    var body: some View {
        ExperienceSurface(tint: AppColors.evergreen.opacity(0.5), padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                line
                if let message {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("library.clipboardLink.message")
                } else if clipboard.isAdding {
                    // The card announces "Adding <site> to the Library" itself; the status view adds only the long-wait line.
                    SourceLinkImportStatusView(announcesStart: false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.clipboardLink.card")
        .onCompatibleChange(of: clipboard.offer.changeCount) { _ in
            message = nil
            stage = .offered
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in hold.setTouched(true) }
                .onEnded { _ in hold.setTouched(false) }
        )
        .onChange(of: focusedPart) { _, part in hold.setFocused(part != nil) }
        .onDisappear { hold.reset() }
        .background {
            // Only this card's own list read moves the card; Paste & go and Your AI share the arrival (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .card) { phase in
                clipboard.endedReadingList()
                // A newer copy replaced the offer while the list was read: its result is stale here (Your AI's Last list keeps it).
                guard stage == .readingList else { return }
                switch phase {
                case .added:
                    stage = .offered
                    clipboard.markHandled()
                    // A collection from the listener's AI opens its preview at once (#5474, Design 2d).
                    if let key = model.linkListArrival.read?.aiListKey { model.reviewAIFollowList(key) }
                case .refused(let note):
                    stage = .offered
                    message = note
                    // Paste was tapped and nothing landed: the card keeps the note even if the Add sheet settled the copy.
                    clipboard.beganAdding()
                    announce(note)
                case .idle:
                    // A single link turned up after all; its import shows its own progress on the card.
                    stage = .offered
                    if model.isResolvingSourceLink { clipboard.beganAdding() }
                case .reading:
                    break
                }
            }
        }
        .task(id: AutoDismissKey(
            changeCount: clipboard.offer.changeCount, stage: stage, busy: isBusy, voiceOverOn: voiceOverEnabled,
            labelsReply: clipboard.labelsReply)
        ) {
            guard !isBusy else { return }
            // A reply the listener came back for stays until Paste, X or a new copy (#5472, Design Default taken 6).
            guard !clipboard.labelsReply else { return }
            // With VoiceOver or Switch Control running the card stays until the listener answers it (#3720).
            guard let delay = ClipboardLinkOffer.autoDismissDelay(assistiveTechnologyRunning: AssistiveTechnology.isRunning)
            else { return }
            hold.setTouched(false) // a touch on the card before can't carry over; focus stays where it is
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            // A listener still touching the card, or with focus on it, keeps it.
            try? await hold.waitWhileHeld()
            guard !Task.isCancelled, !isBusy else { return }
            clipboard.markHandled()
        }
    }

    private struct AutoDismissKey: Equatable {
        let changeCount: Int?
        let stage: Stage
        let busy: Bool
        /// VoiceOver turning on or off re-reads the timer; Switch Control has no environment value, so it is read at the start.
        let voiceOverOn: Bool
        let labelsReply: Bool
    }

    /// The listener has started something (a paste is being read or was read, an import runs) or an error shows,
    /// so the card must stay until they finish or tap the X (#2696).
    private var isBusy: Bool {
        !ClipboardLinkOffer.mayAutoDismiss(
            isAdding: clipboard.isAdding || stage != .offered,
            isResolvingSourceLink: model.isResolvingSourceLink, showsError: message != nil)
    }

    @ViewBuilder
    private var line: some View {
        if model.isResolvingSourceLink {
            HStack(spacing: 10) {
                ProgressView()
                Text("Adding the link…")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                Spacer(minLength: 8)
                dismissButton
            }
            .frame(minHeight: TapTarget.minimum)
        } else {
            switch stage {
            case .offered:
                // At accessibility sizes the Paste button drops under its name; beside it the name is crushed (#1934).
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 10))
                HStack(alignment: .center, spacing: 4) {
                    layout {
                        Label(clipboard.labelsReply ? YourAIWords.cardReplyTitle : "Link detected",
                              systemImage: clipboard.labelsReply ? YourAIWords.cardReplySymbol : "link")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityFocused($focusedPart, equals: .title)
                            .accessibilityIdentifier(clipboard.labelsReply ? "library.clipboardLink.aiReply" : "library.clipboardLink.title")
                        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        pasteButton
                    }
                    dismissButton
                }
            case .reading, .readingList:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(stage == .readingList ? YourAIWords.readingList : "Reading the copied link…")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                    Spacer(minLength: 8)
                    dismissButton
                }
                .frame(minHeight: TapTarget.minimum)
            }
        }
    }

    /// The only system Paste button on the card: its tap is the permission to read the clipboard.
    private var pasteButton: some View {
        PasteButton(supportedContentTypes: PastedClipboardContent.supportedTypes) { providers in
            // The closure runs on the tap, on the main thread: show something at once, before the clipboard
            // has been read, so the auto-dismiss wait can't end while the paste is in flight.
            let changeCount = clipboard.offer.changeCount
            stage = .reading
            message = nil
            announce("Reading the copied link")
            Task { @MainActor in
                let content = await PastedClipboardContent.text(from: providers)
                // A newer copy replaced the offer while this was read: its result is stale.
                guard clipboard.offer.changeCount == changeCount else { return }
                // The add runs on the main actor; the label lets the hang probe name it, as for Paste & go.
                model.hangTelemetry.labels.scoped("clipboardLinkPaste") { pasted(content) }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .tint(AppColors.evergreen)
        .accessibilityFocused($focusedPart, equals: .paste)
        .accessibilityLabel(clipboard.labelsReply ? YourAIWords.cardReplyAccessibilityLabel : "Paste the copied link")
        .accessibilityIdentifier("library.clipboardLink.paste")
    }

    private var dismissButton: some View {
        Button {
            if clipboard.labelsReply { clipboard.endReplyExpectation() }
            // A list being read still arrives; the listener asked for the card to go.
            clipboard.endedReadingList()
            clipboard.markHandled()
        } label: {
            Image(systemName: "xmark")
                .frame(width: TapTarget.minimum, height: TapTarget.minimum)
        }
        .buttonStyle(.plain)
        .accessibilityFocused($focusedPart, equals: .dismiss)
        .accessibilityLabel("Dismiss copied link")
        .accessibilityIdentifier("library.clipboardLink.dismiss")
    }

    /// A link is added from this card at once and without starting playback; a reply from the listener's AI goes to the
    /// arrival (#5472, Design 2c); text is never added from here. Every case decides through
    /// `ClipboardLinkOffer.pasteResult(for:surface:)`, the one function Your AI's Paste row uses too.
    private func pasted(_ content: String?) {
        switch model.pasteAIReply(content, surface: .card) {
        case .readingLinkList:
            stage = .readingList
            message = nil
            // The card stays up for the result even if the Add sheet opens over it.
            clipboard.beganReadingList()
            announce(YourAIWords.readingListSpoken)
        case .resolvingLink:
            // Back to the Paste line: the import's progress or error shows above it, and a failed add is retried with another Paste.
            stage = .offered
            message = nil
            clipboard.beganAdding()
            if let url = URL(string: model.sourceLinkURL) {
                announce("Adding \(ClipboardLinkOffer.displayHost(of: url)) to the Library")
            }
        case .addedText:
            stage = .offered
            clipboard.markHandled()
        case .openingShareLink:
            // The link's own import review (or its failure sheet) takes over; the card is done, as after any paste.
            stage = .offered
            message = nil
            clipboard.markHandled()
            announce("Opening your friend's Margins")
        case .notAdded(let reason):
            // The card stays with this note until the X or a new copy.
            stage = .offered
            message = reason
            announce(reason)
        }
    }

    /// Moves between the card's stages replace the focused control, so VoiceOver is told what happened.
    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// Hands a paste surface the outcome of its own read, and nothing of another surface's (#5472): Paste & go, the card and
/// Your AI share one arrival. Each read has its own number, so a second read that ends as the first did is still seen.
/// A view of its own because `LinkListArrivalState` is a separate object the surfaces don't observe.
struct LinkListPhaseWatcher: View {
    @ObservedObject var arrival: LinkListArrivalState
    let surface: LinkListPasteRead.Surface
    let onOutcome: (LinkListArrivalState.Phase) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: arrival.read) { _, read in
                if let outcome = read?.outcome(for: surface) { onOutcome(outcome) }
            }
    }
}
