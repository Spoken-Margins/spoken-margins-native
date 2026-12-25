import SwiftUI
import SessionKit
import SessionKitFeeds

/// The Add sheet's paste-or-type bar (#145, #5876): one field at the bottom, in thumb reach, with the system Paste inside
/// it. Paste adds a copied link or copied text at once; a typed link is added with Add or the keyboard's Go. Both go
/// through the one table the Library's copied-link card uses (`ClipboardLinkOffer.pasteResult`), and neither plays or
/// follows by itself: the Added banner offers the next step. `PasteButton` reads the clipboard without the iOS "Allow
/// Paste" prompt because the tap is the permission.
///
/// One row at every text size: the bar is capped at accessibility2, as the playback dock is (#5512), and at accessibility
/// sizes it drops the link icon and says "Link", so the field and Paste keep their room (#5754).
struct PasteAndGoBar: View {
    @EnvironmentObject private var model: Gate1AppModel
    let onAdded: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var notAddedMessage: String?
    /// True from a Paste that holds a link list until the list has arrived or been refused (#4683).
    @State private var isReadingLinkList = false
    /// How the link being added reached the field, for the line above it.
    @State private var origin = ClipboardLinkOffer.PasteOrigin.pasted
    /// Never focused on open: the keyboard would cover the tiles (#5876).
    @FocusState private var fieldFocused: Bool

    private var fieldIsEmpty: Bool { model.sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isWorking: Bool { model.isResolvingSourceLink || isReadingLinkList }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            status
            field
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background {
            // The sheet's bone, fading upward over the tiles that scroll under it.
            LinearGradient(stops: [.init(color: AppColors.bone.opacity(0), location: 0),
                                   .init(color: AppColors.bone, location: 0.3)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .background {
            // Only a list this bar's own Paste started moves it: the Library card and Your AI share the arrival, and the
            // card's list once closed this sheet when the sheet was opened over it (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .pasteAndGo) { phase in
                guard isReadingLinkList else { return }
                switch phase {
                case .added:
                    isReadingLinkList = false
                    notAddedMessage = nil
                    // A collection from the listener's AI opens its preview once this sheet has closed (#5474, Design 2d).
                    if let key = model.linkListArrival.read?.aiListKey {
                        model.aiFollowListsModel.pendingAIListReview = key
                    }
                    onAdded()
                case .refused(let message):
                    isReadingLinkList = false
                    notAddedMessage = message
                case .idle:
                    // The text held no list and went on as a link (whose import shows its own progress) or text.
                    isReadingLinkList = false
                case .reading:
                    break
                }
            }
        }
    }

    // MARK: Above the field

    /// The line that rises in above the field while something is read or added, or the card that says why not.
    @ViewBuilder
    private var status: some View {
        if let notAddedMessage {
            statusCard {
                Label(notAddedMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("addSource.pasteAndGo.message")
            }
        } else if isReadingLinkList {
            progressLine(YourAIWords.readingList)
        } else if model.sourceLinkImportState == "resolving" {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(origin == .typed ? "Adding the link…" : "Reading the copied link…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    // What the import is doing, and the long-wait line (#5049).
                    SourceLinkImportStatusView()
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        } else if model.sourceLinkImportState == "failure" {
            statusCard { SourceLinkImportStatusView() }
        }
    }

    private func progressLine(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func statusCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
    }

    // MARK: The field

    private var field: some View {
        HStack(spacing: 8) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "link")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            AppTextField(dynamicTypeSize.isAccessibilitySize ? "Link" : "Paste text or a link", text: $model.sourceLinkURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($fieldFocused)
                .onSubmit(addTyped)
                .lineLimit(1)
                .accessibilityLabel("Link to add")
                .accessibilityIdentifier("sourceLink.url.field")
            if !model.sourceLinkURL.isEmpty {
                Button {
                    model.sourceLinkURL = ""
                    notAddedMessage = nil
                    model.resetSourceLinkImportState()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppColors.secondaryText)
                        .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
                .accessibilityIdentifier("sourceLink.url.clear")
            }
            trailingAction
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(minHeight: 52)
        .background(AppColors.panel, in: Capsule())
        .overlay {
            Capsule().stroke(fieldFocused ? AppColors.evergreen : AppColors.border, lineWidth: fieldFocused ? 1.5 : 0.75)
        }
    }

    /// The system Paste while the field is empty; Add once it holds text.
    @ViewBuilder
    private var trailingAction: some View {
        if fieldIsEmpty {
            PasteButton(supportedContentTypes: PastedClipboardContent.supportedTypes) { providers in
                Task { @MainActor in
                    let content = await PastedClipboardContent.content(from: providers)
                    // The add itself runs on the main actor; the label lets the hang probe name it.
                    model.hangTelemetry.labels.scoped("pasteAndGo") { paste(content.text, html: content.html) }
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(AppColors.evergreen)
            .disabled(isWorking)
            .accessibilityLabel("Paste and add from clipboard")
            .accessibilityIdentifier("addSource.pasteAndGo.button")
        } else {
            Button(action: addTyped) {
                Text("Add")
                    .font(.headline)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 28)
            }
            .filledActionButton()
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .disabled(isWorking)
            .opacity(isWorking ? 0.5 : 1)
            .accessibilityLabel("Add to Library")
            .accessibilityIdentifier("sourceLink.import.button")
        }
    }

    // MARK: Actions

    private func paste(_ content: String?, html: String?) {
        origin = .pasted
        handle(model.pasteAndGo(content, html: html))
    }

    private func addTyped() {
        guard !fieldIsEmpty, !isWorking else { return }
        fieldFocused = false
        origin = .typed
        handle(model.addTypedSourceLink())
    }

    private func handle(_ outcome: Gate1AppModel.PasteAndGoOutcome) {
        switch outcome {
        case .resolvingLink:
            // The sheet closes itself when the link import reports success; a failure shows above the field.
            notAddedMessage = nil
        case .readingLinkList:
            // The sheet closes when the list has arrived (`LinkListPhaseWatcher`); a refusal shows above the field.
            notAddedMessage = nil
            isReadingLinkList = true
        case .addedText, .openingShareLink, .openingQuoteLink, .openingClubInvite:
            // A friend's link opens its own import review and a club invite its Join, as a tapped link does; the sheet
            // is done.
            notAddedMessage = nil
            onAdded()
        case .notAdded(let message):
            notAddedMessage = message
        }
    }
}

/// The link import's progress or failure, with Open in Safari when the app couldn't read the page itself.
/// While a link resolves it says what the app is doing, and moves to a second line on a long wait, and VoiceOver reads
/// both (#5049): an arXiv abstract page once sat behind a bare spinner for about 41 seconds.
struct SourceLinkImportStatusView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.openURL) private var openURL
    /// False where the surface announces its own start (the Library's copied-link card), so VoiceOver hears one line.
    var announcesStart = true
    /// Set once this resolve has run `SourceLinkProgressMessage.stillLookingAfter` seconds; reset by each new resolve.
    @State private var waitedLong = false

    private var isResolving: Bool { model.sourceLinkImportState == "resolving" }

    /// The model's message, except while resolving, when the line follows the wait.
    private var shownMessage: String? {
        guard isResolving, SourceLinkProgressMessage.isProgress(model.sourceLinkImportMessage) else {
            return model.sourceLinkImportMessage
        }
        return waitedLong ? SourceLinkProgressMessage.stillLooking : SourceLinkProgressMessage.looking
    }

    var body: some View {
        content
            // Keyed on the state, so a result, a failure or a new paste cancels the wait and the next resolve starts fresh.
            .task(id: model.sourceLinkImportState) {
                waitedLong = false
                guard isResolving else { return }
                if announcesStart { announce(SourceLinkProgressMessage.looking) }
                try? await Task.sleep(nanoseconds: UInt64(SourceLinkProgressMessage.stillLookingAfter * 1_000_000_000))
                guard !Task.isCancelled, isResolving else { return }
                waitedLong = true
                announce(SourceLinkProgressMessage.stillLooking)
            }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = shownMessage {
                Group {
                    if model.sourceLinkImportState == "failure" {
                        FailureMessageLabel(message)
                    } else {
                        Text(message)
                            .foregroundStyle(AppColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.subheadline)
                .accessibilityIdentifier("sourceLink.import.status")
            }
            if model.sourceLinkImportState == "failure", let offer = model.sourceLinkSafariOffer {
                Button {
                    openURL(offer.url)
                } label: {
                    Label("Open in Safari", systemImage: "safari")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppColors.evergreen)
                .accessibilityIdentifier("sourceLink.openInSafari.button")
                Text(OpenInSafariOffer.shareBackHint)
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
    }
}
