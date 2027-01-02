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
    /// The card's Paste started an import and it has no result yet: the offer's busy state (#4777, #5876). While it is on,
    /// the card stays through a clipboard change, the timer and the Add sheet opening, and hides Paste and X.
    var isAdding: Bool { offer.isBusy }
    /// The card's last Paste was refused or its import failed: the card keeps the note and its X, even after the copy
    /// was settled or replaced, until the listener closes it, pastes again or a new copy comes.
    @Published private(set) var showsFailure = false
    /// The app expects a reply from the listener's AI (#5472, Design 2c): read from `UserDefaults` at each check, because
    /// the Your AI screen starts it and any arrival ends it.
    @Published private(set) var replyExpectation: AIReplyExpectation?
    private let defaults: UserDefaults

    typealias Check = (changeCount: Int, signals: ClipboardLinkOffer.Signals)
    private let check: @Sendable () async -> Check

    /// `check` is the look at the clipboard; a test passes its own.
    init(defaults: UserDefaults = .standard,
         check: @escaping @Sendable () async -> Check = { await ClipboardLinkOfferModel.checkClipboard() }) {
        self.defaults = defaults
        self.check = check
        let stored = defaults.object(forKey: Self.handledKey) as? Int
        offer = ClipboardLinkOffer(handledChangeCount: stored)
    }

    /// The card's Paste took a reply from the listener's AI and its list is still being read (#5472). The card reads
    /// "Reading your AI's list…" while this is on.
    @Published private(set) var isReadingList = false

    /// The card shows while a copied link is on offer (the offer counts its own import as on offer), and while its last
    /// Paste's note shows.
    var showsCard: Bool { offer.isOffered || showsFailure || isReadingList }

    /// A check is running, and whether something asked for another since it started.
    private var isChecking = false
    private var checksAgain = false

    /// One check at a time: each holds a thread of Swift's small pool while iOS answers, and three overlapping ones on a
    /// hosted Mac left no thread for anything else in the app (#7112). One asked for meanwhile runs once this ends, in a
    /// task of the model's own, so it isn't cancelled with the view that asked first.
    func refresh() async {
        guard !isChecking else {
            checksAgain = true
            return
        }
        isChecking = true
        await Task {
            repeat {
                checksAgain = false
                await checkOnce()
            } while checksAgain
            isChecking = false
        }.value
    }

    private func checkOnce() async {
        let check = await self.check()
        // A stale answer is dropped; the copy that outdated it asks for its own check.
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
    nonisolated static func checkClipboard() async -> Check {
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

    /// The card's Paste was tapped: busy until the paste and its import have a result.
    func beganAdding() {
        showsFailure = false
        offer.beginBusy()
    }

    func beganReadingList() { isReadingList = true }

    /// The card's list read ended.
    func endedReadingList() { isReadingList = false }

    /// The card's paste or import has a result. Added, opened or sent to review: the card leaves and this copy is
    /// settled. Refused or failed: the card stays with its note and X.
    func finishedAdding(added: Bool) {
        offer.endBusy()
        if added { markHandled() } else { showsFailure = true }
    }

    /// A new copy replaced the one whose note shows.
    func clearFailure() { showsFailure = false }

    /// The card's X. While busy it ends the busy state too, so a result the Library never saw (its row scrolled away, or
    /// another tab showing) can't leave the card stuck on "Adding the link…" (#5876). The import itself goes on, and its
    /// banner still shows.
    func dismiss() {
        offer.endBusy()
        isReadingList = false
        markHandled()
    }

    /// Dismissed, added, or the Add sheet opened: this copy isn't offered again. Nothing is settled while the card's
    /// own import runs (`ClipboardLinkOffer.markHandled`).
    func markHandled() {
        guard !offer.isBusy else { return }
        showsFailure = false
        offer.markHandled()
        if let handled = offer.handledChangeCount { defaults.set(handled, forKey: Self.handledKey) }
    }
}

/// The Library's offer to add a copied link, on one compact line (#2835, #5876). iOS reads the clipboard without
/// the "Allow Paste" alert only for the system Paste button, so there is one of them: "Add copied link" with
/// Paste. That tap is the permission to read the clipboard, so a link is added to the Library at once, with no
/// second step (owner, 2026-10-29, #2944); the listener deletes the item if they didn't want it. Every tap shows
/// something: "Adding the link…" until the import has a result, then the new item and the Added banner with its next
/// step, or a note. Text that is not a link is never added from here. The card and the Add sheet's bar decide through
/// one table (`ClipboardLinkOffer.pasteResult`). A reply from the listener's own AI (a link list) goes to the arrival,
/// and while one is expected the card reads "Your AI's reply" and keeps no timer (#5472, Design 2c).
///
/// #4777: the card used to vanish after Paste with nothing added. From the tap until the import began it had no busy
/// state of its own: a clipboard change in that window dropped the paste (the stale-copy guard) and reset the card, which
/// hid it when the new copy wasn't link-shaped, and the Add sheet opening or the timer settled the copy. Now the tap
/// starts the offer's busy state, which none of those can end; only the import's result does.
struct ClipboardLinkOfferCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var clipboard: ClipboardLinkOfferModel
    @State private var message: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var hold = FeedbackBannerHold()
    @AccessibilityFocusState private var focusedPart: Part?

    /// The parts VoiceOver or Switch Control can focus; the timer waits while one has focus (#3720).
    private enum Part: Hashable { case title, paste, dismiss }

    var body: some View {
        ExperienceSurface(tint: AppColors.evergreen.opacity(0.5), padding: 10) {
            // The note goes above the row, so Paste and the X stay where they are: the card grows upward (#7112).
            VStack(alignment: .leading, spacing: 6) {
                if let message {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("library.clipboardLink.message")
                } else if (clipboard.isAdding && model.isResolvingSourceLink)
                            || (clipboard.showsFailure && model.sourceLinkImportState == "failure") {
                    // The card announces "Adding <site> to the Library" itself; the status view adds the long-wait line, or
                    // the import's failure with Open in Safari.
                    SourceLinkImportStatusView(announcesStart: false)
                }
                line
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.clipboardLink.card")
        .onCompatibleChange(of: clipboard.offer.changeCount) { _ in
            // A new copy replaces the last one's note, but never an import in progress.
            guard !clipboard.isAdding else { return }
            message = nil
            clipboard.clearFailure()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in hold.setTouched(true) }
                .onEnded { _ in hold.setTouched(false) }
        )
        .onChange(of: focusedPart) { _, part in hold.setFocused(part != nil) }
        .onDisappear { hold.reset() }
        .background {
            // Only this card's own list read moves the card; the Add sheet's bar and Your AI share the arrival (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .card) { phase in
                guard clipboard.isReadingList else { return }
                switch phase {
                case .added:
                    clipboard.endedReadingList()
                    clipboard.finishedAdding(added: true)
                    // A collection from the listener's AI opens its preview at once (#5474, Design 2d).
                    if let key = model.linkListArrival.read?.aiListKey { model.reviewAIFollowList(key) }
                case .refused(let note):
                    clipboard.endedReadingList()
                    message = note
                    // Paste was tapped and nothing landed: the card keeps the note even if the Add sheet settled the copy.
                    clipboard.finishedAdding(added: false)
                    announce(note)
                case .idle:
                    // A single link turned up after all; its import shows its progress on the card, and its result
                    // (`sourceLinkImportState`, watched by the Library) ends the busy state.
                    clipboard.endedReadingList()
                case .reading:
                    break
                }
            }
        }
        .task(id: AutoDismissKey(
            changeCount: clipboard.offer.changeCount, busy: isBusy, voiceOverOn: voiceOverEnabled,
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
        let busy: Bool
        /// VoiceOver turning on or off re-reads the timer; Switch Control has no environment value, so it is read at the start.
        let voiceOverOn: Bool
        let labelsReply: Bool
    }

    /// The listener has started something (a paste is being read, an import runs) or a note shows, so the card must stay
    /// until they finish or tap the X (#2696).
    private var isBusy: Bool {
        !ClipboardLinkOffer.mayAutoDismiss(
            isAdding: clipboard.isAdding || clipboard.isReadingList,
            isResolvingSourceLink: model.isResolvingSourceLink, showsError: message != nil || clipboard.showsFailure)
    }

    @ViewBuilder
    private var line: some View {
        if clipboard.isAdding || clipboard.isReadingList {
            // Busy: Paste is hidden until the import has a result (#5876). X stays, so the card can always be closed.
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(clipboard.isReadingList ? YourAIWords.readingList : "Adding the link…")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("library.clipboardLink.busy")
                Spacer(minLength: 0)
                dismissButton
            }
            .frame(minHeight: TapTarget.minimum)
        } else if dynamicTypeSize.isAccessibilitySize {
            // At accessibility sizes the icon, title and X share the top row and the title wraps; Paste goes full width
            // below them, so nothing is crushed (#1934, #5876).
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    title
                    Spacer(minLength: 4)
                    dismissButton
                }
                pasteButton
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                title
                Spacer(minLength: 8)
                pasteButton
                dismissButton
            }
        }
    }

    private var title: some View {
        HStack(spacing: 10) {
            Image(systemName: clipboard.labelsReply ? YourAIWords.cardReplySymbol : "link")
                .font(.body)
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 40, height: 40)
                .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            Text(clipboard.labelsReply ? YourAIWords.cardReplyTitle : "Add copied link")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($focusedPart, equals: .title)
                .accessibilityIdentifier(clipboard.labelsReply ? "library.clipboardLink.aiReply" : "library.clipboardLink.title")
        }
    }

    /// The only system Paste button on the card: its tap is the permission to read the clipboard.
    private var pasteButton: some View {
        PasteButton(supportedContentTypes: PastedClipboardContent.supportedTypes) { providers in
            // The closure runs on the tap, on the main thread: the card turns busy at once, before the clipboard has been
            // read, so no clipboard change, timer or Add sheet can settle the copy while the paste is in flight (#4777).
            guard !clipboard.isAdding else { return }
            message = nil
            withMotion { clipboard.beganAdding() }
            announce("Adding the link")
            Task { @MainActor in
                // What the tap pasted is the listener's choice, even if the clipboard changes while it is read.
                let content = await PastedClipboardContent.text(from: providers)
                // The add runs on the main actor; the label lets the hang probe name it, as for the Add sheet's bar.
                model.hangTelemetry.labels.scoped("clipboardLinkPaste") { pasted(content) }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .tint(AppColors.evergreen)
        .disabled(clipboard.isAdding)
        .accessibilityFocused($focusedPart, equals: .paste)
        .accessibilityLabel(clipboard.labelsReply ? YourAIWords.cardReplyAccessibilityLabel : "Paste the copied link")
        .accessibilityIdentifier("library.clipboardLink.paste")
    }

    private var dismissButton: some View {
        Button {
            if clipboard.labelsReply { clipboard.endReplyExpectation() }
            message = nil
            clipboard.dismiss()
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
    /// arrival (#5472, Design 2c); a club invite opens Join; text is never added from here. Every case decides through
    /// `ClipboardLinkOffer.pasteResult(for:surface:)`, the one table the Add sheet's bar and Your AI use too.
    private func pasted(_ content: String?) {
        switch model.pasteAIReply(content, surface: .card) {
        case .readingLinkList:
            clipboard.beganReadingList()
            announce(YourAIWords.readingListSpoken)
        case .resolvingLink:
            // Busy until the import's result, which the Library watches in `sourceLinkImportState`.
            if let url = URL(string: model.sourceLinkURL) {
                announce("Adding \(ClipboardLinkOffer.displayHost(of: url)) to the Library")
            }
        case .addedText:
            withMotion { clipboard.finishedAdding(added: true) }
        case .openingShareLink:
            // The link's own import review (or its failure sheet) takes over; the card is done, as after any paste.
            withMotion { clipboard.finishedAdding(added: true) }
            announce("Opening your friend's Margins")
        case .openingClubInvite, .openingQuoteLink:
            withMotion { clipboard.finishedAdding(added: true) }
        case .notAdded(let reason):
            // The card stays with this note until the X, another Paste or a new copy.
            message = reason
            clipboard.finishedAdding(added: false)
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
