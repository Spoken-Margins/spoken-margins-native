import Foundation
import SessionKit
import SessionKitSharing
import AVFoundation
import SwiftUI

enum Build23SenderPresentation {
    static func filteredMargins(in snapshot: Build23SharingSnapshot) -> [Build23SharingMarginSnapshot] {
        switch snapshot.filter {
        case .all:
            snapshot.margins
        case .starred:
            snapshot.margins.filter(\.isStarred)
        }
    }

    static func expandedMargins(
        in snapshot: Build23SharingSnapshot,
        among candidates: [Build23SharingMarginSnapshot]? = nil
    ) -> [Build23SharingMarginSnapshot] {
        guard let selectedMarginID = snapshot.selectedMarginID,
              let selected = (candidates ?? snapshot.margins).first(where: { $0.id == selectedMarginID }) else {
            return []
        }
        return [selected]
    }

    static func reviewExpandedMargins(in snapshot: Build23SharingSnapshot) -> [Build23SharingMarginSnapshot] {
        let included = snapshot.margins.filter(\.isIncluded)
        if let selectedMarginID = snapshot.selectedMarginID,
           let selected = included.first(where: { $0.id == selectedMarginID }) {
            return [selected]
        }
        // The reply review is a receipt: no editor until a row is tapped, instead of the first Margin's (#3792).
        if snapshot.isReplyBack { return [] }
        return included.first.map { [$0] } ?? []
    }

    /// #536: a failed share used to just sit there. When episode matching data (the fingerprint
    /// spine, its landmarks or their signatures) is what failed, the Margins can travel without it,
    /// so the sheet offers that. Other failures don't: turning matching off wouldn't fix them.
    static func offersShareWithoutMatching(previewState: Build23SharingPreviewState, includesAcousticEvidence: Bool) -> Bool {
        guard includesAcousticEvidence, case .failed(let message) = previewState else { return false }
        let lowered = message.lowercased()
        return ["fingerprint", "landmark", "assets/evidence/"].contains { lowered.contains($0) }
    }

    /// The identifier of the top "Back to selection" button for this step, or nil when none is drawn there (#3896).
    /// On the preview step it is drawn only once the preview is ready and verified, as the old button inside
    /// `Build23VerifiedShareActions` was. While the preview builds, "back" would leave the build task running and a
    /// failed build would then pull the listener off the selection screen; the other preview states already carry
    /// their own "Back to selection" in the unavailable-preview notice.
    /// On the Share Margins list (#4647) the review step is the list itself, so it has no back.
    static func topBackToSelectionIdentifier(
        stage: Build23SharingStage, previewState: Build23SharingPreviewState, hasVerifiedPreview: Bool,
        showsList: Bool = false
    ) -> String? {
        switch stage {
        case .review:
            showsList ? nil : "build23.sender.review.back"
        case .recipientPreview:
            previewState == .ready && hasVerifiedPreview ? "build23.sender.preview.edit" : nil
        case .select, .share:
            nil
        }
    }

    static func stageOwnsDetailedEditor(_ stage: Build23SharingStage) -> Bool {
        stage == .review
    }

    static func stageOwnsBatchPreparation(_ stage: Build23SharingStage) -> Bool {
        stage == .select
    }

    static func showsLinklessRightsControl(for transport: Build23RecipientTransport) -> Bool {
        transport == .embeddedText || transport == .recipientSupplied
    }

    static func requiresPayloadRightsAssertion(for transport: Build23RecipientTransport) -> Bool {
        transport == .embeddedText
    }

    static func representationTitle(_ representation: ShareMarginRepresentationChoice) -> String {
        switch representation {
        case .original:
            ShareCleanupWords.asRecorded
        case .cleaned:
            ShareCleanupWords.withoutUms
        case .textOnly:
            ShareCleanupWords.wordsOnly
        }
    }

    static func transportTitle(_ transport: Build23RecipientTransport) -> String {
        switch transport {
        case .reference:
            "Reference"
        case .embeddedText:
            "Embedded text"
        case .recipientSupplied:
            "Recipient-supplied source"
        }
    }

    static func transportConsequence(_ transport: Build23RecipientTransport) -> String {
        switch transport {
        case .reference:
            "The file points back to the source. The recipient may need source access, and no embedding-rights assertion is required."
        case .embeddedText:
            "Reviewed source text travels inside the file. Declining embedding rights still allows Margin export with recipient-supplied transport."
        case .recipientSupplied:
            "Margins still export without embedded source material. The recipient supplies the source before imported Margins are positioned."
        }
    }

    static func tokenTitle(_ token: Build23SharingReviewTokenSnapshot) -> String {
        guard token.kind == .pause else { return token.text }
        let trimmed = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return trimmed
        }
        return "[\(trimmed.isEmpty ? "pause" : trimmed)]"
    }
}

/// Marks words that are only a stand-in for a voice Margin that has none (#3027): an icon and a word, not colour alone.
struct Build23PlaceholderTag: View {
    var body: some View {
        Label("Placeholder words", systemImage: "text.badge.plus")
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityHidden(true)
    }
}

/// The words a word-less voice Margin is sent with (#3027). The box starts empty with the placeholder as its prompt,
/// so typing replaces it whole; clearing the box brings the placeholder back.
struct Build23PlaceholderWordsEditor: View {
    let margin: Build23SharingMarginSnapshot
    let placeholder: String
    let send: (Build23SenderAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Words to send")
                    .font(.headline)
                Spacer()
                if margin.isShowingPlaceholder {
                    Build23PlaceholderTag()
                }
            }
            AppTextField(
                placeholder,
                text: Binding(
                    get: { margin.isShowingPlaceholder ? "" : margin.reviewedText },
                    set: { send(.setReviewedWords(id: margin.id, text: $0)) }
                ),
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Words to send with this voice Margin")
            .accessibilityValue(margin.isShowingPlaceholder ? "Placeholder words: \(placeholder)" : margin.reviewedText)
            .accessibilityIdentifier("build23.sender.placeholder.words.\(margin.id)")
            Text(margin.isShowingPlaceholder
                 ? "This voice Margin has no transcript, so it goes with these placeholder words. Type to replace them with your own."
                 : "Clear the box to send the placeholder words instead.")
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Build23StatusLabel: View {
    let icon: String
    let title: String
    var tint: Color = AppColors.secondaryText

    var body: some View {
        Label(title, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Build23TransportConsequenceCard: View {
    let transport: Build23RecipientTransport
    let rightsConfirmed: Bool

    var body: some View {
        ExperienceSurface(tint: transport == .embeddedText && rightsConfirmed ? AppColors.softGreen : nil) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recipient transport")
                    .font(.headline)
                    .foregroundStyle(AppColors.text)

                Build23StatusLabel(
                    icon: "shippingbox",
                    title: Build23SenderPresentation.transportTitle(transport),
                    tint: AppColors.evergreen
                )
                Text(Build23SenderPresentation.transportConsequence(transport))
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)

                Divider()

                switch transport {
                case .reference:
                    Build23StatusLabel(
                        icon: "link.circle.fill",
                        title: "Referenced transport does not use an embedding-rights assertion.",
                        tint: AppColors.evergreen
                    )
                case .embeddedText:
                    Build23StatusLabel(
                        icon: rightsConfirmed ? "checkmark.shield.fill" : "arrow.triangle.branch",
                        title: rightsConfirmed
                            ? "Private embedding rights confirmed."
                            : "Without embedding rights, Margin export can use recipient-supplied transport.",
                        tint: rightsConfirmed ? AppColors.evergreen : AppColors.secondaryText
                    )
                case .recipientSupplied:
                    Build23StatusLabel(
                        icon: "person.crop.circle.badge.checkmark",
                        title: "The recipient supplies the source; Margin export remains available.",
                        tint: AppColors.evergreen
                    )
                }
            }
        }
        .accessibilityIdentifier("build23.sender.transport.consequence")
    }
}

/// The recipient preview's share action for a build without share links: "Share your Margins" alone on its line.
/// With links on, the pinned bar holds "Share link" and "Send as a file" instead (#3896), so this draws nothing.
/// One view, so a test can render the real button in each state.
struct Build23VerifiedShareActions: View {
    let isFileShareEnabled: Bool
    var fileIsSecondChoice = false
    let onShareFile: () -> Void

    var body: some View {
        if !fileIsSecondChoice {
            Button("Share your Margins", systemImage: "square.and.arrow.up", action: onShareFile)
                .filledActionButton()
                .disabled(!isFileShareEnabled)
                .accessibilityHint("Opens the system share sheet with your Margins")
                .accessibilityIdentifier("build23.sender.share.present")
        }
    }
}

/// "Back to selection" on the review and preview steps (#3896): a plain text button with a leading chevron, on its
/// own line under the header. The identifier is the caller's, so each step keeps its own.
struct Build23BackToSelectionButton: View {
    let identifier: String
    /// "Back to your Margins" on the preview of a sheet that isn't a reply, whose back returns to the list (#4647).
    var title = "Back to selection"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // At the accessibility sizes the title takes two lines. A `minHeight` frame takes whatever height it is
            // offered, so in a squeezed sheet it offered one line and the label read "Back to" (#5334); the frame
            // itself keeps its ideal height.
            Label(title, systemImage: "chevron.left")
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(AppColors.evergreen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(identifier)
    }
}

/// "Send as a file" in the pinned bar, under the filled "Share link" (#3896): a plain full-width text button, so the
/// bar still holds one main action. In the compact bars (#5335) its text is smaller and capped with the bar, with the
/// Large Content Viewer for a long press, and the same name, icon and identifier; sideways the bar sizes it to its label.
///
/// `prominent` makes it the bar's filled main action, for a sender whose links are paused or ended (#1728 Design): the
/// same name, icon, hint and identifier. `isPreparing` shows "Getting ready…" while the preview builds, as the links-off
/// Share button does, and on the plain button while a tapped file send waits for "Check the feed again" (audit on #6681).
/// The label keeps its full-width slot, so nothing around it moves (#6478).
struct Build23SendFileButton: View {
    let isEnabled: Bool
    let identifier: String
    var compact = false
    var prominent = false
    var isPreparing = false
    let action: () -> Void

    var body: some View {
        if prominent {
            Button(action: action) {
                Label(isPreparing ? "Getting ready…" : "Send as a file", systemImage: isPreparing ? "hourglass" : "doc")
            }
            .filledActionButton()
            .disabled(!isEnabled || isPreparing)
            .accessibilityHint("Opens the share sheet with your Margins as a file")
            .accessibilityIdentifier(identifier)
        } else {
            Button(action: action) {
                if compact {
                    label.font(.subheadline.weight(.semibold))
                } else {
                    label
                }
            }
            .buttonStyle(.borderless)
            .tint(AppColors.evergreen)
            .disabled(!isEnabled || isPreparing)
            .modifier(CompactBarLargeContentViewer(isOn: compact))
            .accessibilityHint("Opens the share sheet with your Margins as a file")
            .accessibilityIdentifier(identifier)
        }
    }

    private var label: some View {
        Label(isPreparing ? "Getting ready…" : "Send as a file", systemImage: isPreparing ? "hourglass" : "doc")
            .lineLimit(nil)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
    }
}

/// The Share Margins sheet's pinned send bar (#147), in the layout `ShareSheetBarLayout` picks for the listener's text
/// size and orientation (#5335). The sheet passes its own step line, link status lines and buttons, so the link code
/// stays where it is. Every control stays pinned in every mode:
/// - `.standard`: step, count, status, the main action, Send as a file and the caption, as before #5335.
/// - `.tallAccessibility`: the same rows without the status lines and the caption, the text capped at AX1.
/// - `.compactHeight`: no status lines or caption, the text capped at xxxLarge; the count, Send as a file and the main action on one row, or on two
///   when one doesn't fit.
///
/// In the capped modes the buttons carry the Large Content Viewer. Upright at standard sizes the slots are drawn exactly
/// as before. The reply sheet uses the same bar. While a tapped share waits for voices, the wait row replaces the buttons (#4647).
struct Build23SenderSendBar<Step: View, Status: View, Primary: View, Secondary: View, Caption: View>: View {
    let mode: ShareSheetBarLayout.Mode
    /// "5 of 5 selected" on the list, or nil where the bar shows no count.
    let countText: String?
    /// Margins a tapped share waits for, or nil when no share waits.
    let waitCount: Int?
    let onStopWait: () -> Void
    @ViewBuilder let step: () -> Step
    /// Drawn only in `.standard`; the other modes put the link's status lines near the top of the scrolling content (#5411).
    @ViewBuilder let status: () -> Status
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    /// Drawn only in `.standard`; the other modes put the caption at the end of the scrolling content.
    @ViewBuilder let caption: () -> Caption

    var body: some View {
        rows
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(AppColors.bone)
            .dynamicTypeSize(...mode.barTypeSizeCap)
    }

    @ViewBuilder
    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The step the sender can act on sits directly above the button that ends the task (#3839).
            step()
            if !mode.actionsShareOneRow, countText != nil {
                count
            }
            if mode.linkStatusInBar {
                status()
            }
            if let waitCount {
                if mode.actionsShareOneRow, countText != nil {
                    count
                }
                Build23SendWaitRow(count: waitCount, onStop: onStopWait)
            } else if mode.actionsShareOneRow {
                oneRowActions
            } else {
                primary()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .modifier(CompactBarLargeContentViewer(isOn: mode != .standard))
                secondary()
            }
            if mode.fileCaptionInBar {
                caption()
            }
        }
    }

    /// The top card scrolls away; the count stays in reach (#4647).
    @ViewBuilder
    private var count: some View {
        if let countText {
            Text(countText)
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("build23.sender.bar.count")
        }
    }

    /// Sideways: the count leading, Send as a file, then the main action trailing. When they don't fit the width, the
    /// count and Send as a file share a row and the main action takes the full width below.
    private var oneRowActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                count.fixedSize()
                Spacer(minLength: 8)
                secondary().fixedSize()
                primary().controlSize(.large).fixedSize().accessibilityShowsLargeContentViewer()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    count
                    Spacer(minLength: 8)
                    secondary().fixedSize()
                }
                primary()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .accessibilityShowsLargeContentViewer()
            }
        }
    }
}

/// The Share Margins sheet's pinned top bar (#5314): the heading, Export (#5306) and Cancel. With #4647 every card shows
/// all its words, so the list can be long, and inside the scroll view the heading and Cancel scrolled away with it. The
/// bar sits in the sheet's top inset, like a navigation bar, and stays while the list scrolls under it.
///
/// Its text stops growing at xxxLarge upright and at the default Large sideways, the iOS bar standard, so it stays at most
/// two text lines (≤ 100 pt upright, ≤ 52 pt sideways) and leaves the list at least half the sheet beside #5335's send
/// bar. Export and Cancel carry the Large Content Viewer, and the heading is the sheet's VoiceOver heading.
/// - Upright with Export: one row while it fits, otherwise the heading above the Export and Cancel row.
/// - Upright without Export (the reply sheet): the heading on up to two lines, Cancel trailing.
/// - Sideways: one row, the heading truncated to one line.
struct Build23SenderHeaderBar: View {
    let heading: String
    let offersExport: Bool
    let exportEnabled: Bool
    /// The vertical size class is compact (an iPhone turned sideways).
    let compactHeight: Bool
    let onExport: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            rows
                .frame(maxWidth: 960, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            Divider()
        }
        .background(AppColors.bone)
        // Outside the `AdaptiveStack`, so the stack sees the capped size and keeps its fitting row.
        .dynamicTypeSize(...Self.typeSizeCap(compactHeight: compactHeight))
    }

    /// The largest text size the bar's text grows to.
    static func typeSizeCap(compactHeight: Bool) -> DynamicTypeSize {
        compactHeight ? .large : .xxxLarge
    }

    @ViewBuilder
    private var rows: some View {
        if compactHeight {
            HStack(spacing: 16) {
                headingText.lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                buttons
            }
        } else if offersExport {
            AdaptiveStack(spacing: 8) {
                headingText.lineLimit(1)
                AdaptiveSpacer()
                buttons
            }
        } else {
            HStack(alignment: .center) {
                headingText.lineLimit(2)
                Spacer()
                cancel
            }
        }
    }

    private var headingText: some View {
        Text(heading)
            .font(.headline)
            .foregroundStyle(AppColors.text)
            .accessibilityAddTraits(.isHeader)
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("build23.sender.heading")
    }

    private var buttons: some View {
        HStack(spacing: 16) {
            if offersExport {
                Button(ShareExportSwitch.exportButtonTitle, systemImage: "doc.text", action: onExport)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .disabled(!exportEnabled)
                    .accessibilityShowsLargeContentViewer()
                    .accessibilityHint(ShareExportSwitch.exportButtonHint)
                    .accessibilityIdentifier("build23.sender.export")
            }
            cancel
        }
    }

    private var cancel: some View {
        Button("Cancel", role: .cancel, action: onCancel)
            .fixedSize()
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("build23.sender.cancel")
    }
}

extension ShareSheetBarLayout.Mode {
    /// The largest text size the pinned bars' text grows to in each mode: the send bar's and, in Debug builds, the
    /// recipient test tool's under it (#5411).
    var barTypeSizeCap: DynamicTypeSize {
        switch self {
        case .standard: .accessibility5
        case .tallAccessibility: .accessibility1
        case .compactHeight: .xxxLarge
        }
    }
}

/// The Large Content Viewer on a button whose text the send bar caps (#5335). Off, the button is drawn as it was.
struct CompactBarLargeContentViewer: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.accessibilityShowsLargeContentViewer()
        } else {
            content
        }
    }
}

/// The filled "Share link" button. While the link is made it ignores taps but is not disabled: a disabled button is
/// drawn pale, and the spinner and "Making link…" were barely visible on a slow connection (#6905). Blocked for any
/// other reason, it is disabled and looks it.
struct ShareLinkButton: View {
    let isWorking: Bool
    /// It can't be tapped: nothing to send, the packet isn't ready, or a link was refused.
    let isBlocked: Bool
    let action: () -> Void

    var body: some View {
        Button {
            guard !isWorking else { return }
            action()
        } label: {
            ShareLinkButtonLabel(isWorking: isWorking)
        }
        .filledActionButton()
        .disabled(isBlocked && !isWorking)
    }
}

/// "Share link", or a spinner and "Making link…" while the link is made. Both are always laid out, one of them
/// invisible, so the button has one size and doesn't grow under the finger (#6905). The spinner is the regular size:
/// the bar's large control size would make it taller than the words and the button with it.
struct ShareLinkButtonLabel: View {
    let isWorking: Bool

    var body: some View {
        ZStack {
            Label("Share link", systemImage: "link")
                .opacity(isWorking ? 0 : 1)
                .accessibilityHidden(isWorking)
            HStack(spacing: 8) {
                FilledButtonSpinner()
                    .controlSize(.regular)
                Text("Making link…")
            }
            .opacity(isWorking ? 1 : 0)
            .accessibilityHidden(!isWorking)
        }
    }
}

/// The caption under the button that sends the file (#3800): a friend needs the app to open a file. One view, so a
/// test can render the real line for each build.
struct Build23FileNeedsAppCaption: View {
    let linksOffered: Bool

    var body: some View {
        Text(ShareFileMessage.caption(linksOffered: linksOffered, repliesOffered: LinkReplies.offered))
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("build23.sender.file-caption")
    }
}

/// "Preview what your friend gets": one full-width bordered row at the end of the review step's content (#3896),
/// the last thing before the pinned send buttons. On a wide iPad it stops at a readable width.
struct Build23PreviewRow: View {
    @Environment(\.isEnabled) private var isEnabled
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                Text("Preview what your friend gets")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 4)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(AppColors.border, lineWidth: 1)
                    .opacity(isEnabled ? 1 : 0.4)
            )
        }
        .buttonStyle(.borderless)
        .tint(AppColors.evergreen)
        .frame(maxWidth: 480, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHint("Optionally shows what your friend will get")
        .accessibilityIdentifier("build23.sender.preview.build")
    }
}

/// The pinned bar while a tapped share waits for voices (#4647): the tapped button becomes a disabled row that counts
/// down, and "Stop sharing" under it ends the wait. The cleanup keeps running.
struct Build23SendWaitRow: View {
    let count: Int
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                Text(ShareReviewCardWords.waiting(count: count))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 4)
            .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("build23.sender.sendWait.row")

            Button(role: .cancel, action: onStop) {
                Text(ShareReviewCardWords.stopSharing)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(AppColors.evergreen)
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("build23.sender.sendWait.stop")
        }
    }
}

struct Build23MarginSelectionRow: View {
    let margin: Build23SharingMarginSnapshot
    let isEnabled: Bool
    let onSetIncluded: (Bool) -> Void

    var body: some View {
        ExperienceSurface(tint: margin.isIncluded ? AppColors.softGreen : nil) {
            AdaptiveStack(alignment: .top, spacing: 12, wrapsText: true) {
                Button {
                    onSetIncluded(!margin.isIncluded)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            if margin.isStarred {
                                Label("Starred", systemImage: "star.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppColors.ochreText)
                            } else {
                                Text("Margin")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppColors.secondaryText)
                            }

                            Text(Build23SenderPresentation.representationTitle(margin.representation))
                                .font(.caption)
                                .foregroundStyle(AppColors.secondaryText)
                        }

                        Text(margin.reviewedText.isEmpty ? "No reviewed text" : margin.reviewedText)
                            .font(.body)
                            .italic(margin.isShowingPlaceholder)
                            .foregroundStyle(margin.isShowingPlaceholder ? AppColors.secondaryText : AppColors.text)
                            .multilineTextAlignment(.leading)

                        if margin.isShowingPlaceholder {
                            Build23PlaceholderTag()
                        }

                        Text(!margin.hasPlace ? ShareableMargins.noPlaceLine
                            : (margin.isLeftOutForMissingText ? "Left out: no transcript yet" : (margin.isIncluded ? "Included" : "Tap to include")))
                            .font(.caption)
                            .foregroundStyle(margin.isIncluded && !margin.isLeftOutForMissingText ? AppColors.evergreen : AppColors.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isEnabled || !margin.hasPlace)
                .accessibilityLabel("\(margin.isStarred ? "Starred " : "")Margin, \(margin.spokenWordsDescription), \(margin.shareStatusDescription)")
                .accessibilityIdentifier("build23.sender.margin.row.\(margin.id)")

                Toggle(
                    margin.isIncluded ? "Included" : "Include",
                    isOn: Binding(
                        get: { margin.isIncluded },
                        set: { newValue in onSetIncluded(newValue) }
                    )
                )
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                // The row's own button above already says "included" or "not included" and toggles on a double tap, so
                // the switch beside it would be a second, identical control to swipe past (#3730).
                .accessibilityHidden(true)
                .accessibilityIdentifier("build23.sender.margin.include.\(margin.id)")
                .disabled(!isEnabled || !margin.hasPlace)
            }
            // Dimmed, and the line above says why: the words carry the meaning, not the dimming (#4233).
            .opacity(margin.hasPlace ? 1 : 0.6)
        }
    }
}

struct Build23ReviewSelectionRow: View {
    let margin: Build23SharingMarginSnapshot
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            ExperienceSurface(tint: isSelected ? AppColors.softGreen : nil) {
                VStack(alignment: .leading, spacing: 6) {
                    // The words carry the open or closed state, not an icon: the row's one checkmark means "Included" and
                    // nothing else (#3792).
                    HStack(spacing: 6) {
                        Text(isSelected ? "Editor open" : "Open editor")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text(Build23SenderPresentation.representationTitle(margin.representation))
                            .font(.caption)
                    }
                    .foregroundStyle(isSelected ? AppColors.evergreen : AppColors.secondaryText)

                    Text(margin.reviewedText.isEmpty ? "No reviewed text" : margin.reviewedText)
                        .font(.subheadline)
                        .italic(margin.isShowingPlaceholder)
                        .foregroundStyle(margin.isShowingPlaceholder ? AppColors.secondaryText : AppColors.text)
                        .multilineTextAlignment(.leading)

                    if margin.isShowingPlaceholder {
                        Build23PlaceholderTag()
                    }

                    if margin.isLeftOutForMissingText {
                        Label("Left out: no transcript yet", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    } else {
                        Label("Included", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(AppColors.evergreen)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(margin.isLeftOutForMissingText ? "Left out Margin, no transcript yet" : "Included Margin, \(margin.spokenWordsDescription)"), \(isSelected ? "editor open" : "open editor")")
        .accessibilityIdentifier("build23.sender.review.selector.\(margin.id)")
    }
}

/// A wait the sender may act on: a clock or a speech bubble and one plain sentence, in the ordinary label colour so
/// colour carries no meaning (#3839).
struct Build23ReviewStepRow: View {
    let step: ShareReviewSteps.Step
    var identifier: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(step.icon))
                .foregroundStyle(AppColors.text)
                .accessibilityHidden(true)
            Text(step.text)
                .font(.subheadline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    static func symbol(_ icon: ShareReviewSteps.Icon) -> String {
        switch icon {
        case .clock: "clock"
        case .words: "text.bubble"
        }
    }
}

/// The step above "Share link" in the pinned bar. From the first accessibility size it is limited to two lines with a
/// "More" button that opens the full text, so the bar never covers more than half the screen (#3839); the full step also
/// stays on the Margin's card.
///
/// In the compact send bars (#5335) the bar passes its mode's `lineLimit`, which applies at every size; at one line,
/// "More" trails on the same row. The bar caps its text size, so it also passes the listener's own size for the More
/// sheet.
struct Build23PinnedStepLine: View {
    let step: ShareReviewSteps.Step
    /// The listener's text size before the bar's cap, for the More sheet. Nil: the sheet takes the size in place.
    var fullTypeSize: DynamicTypeSize?
    /// A limit at every size. Nil keeps the rule above: the whole step, then two lines from AX1.
    var lineLimit: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsFullText = false

    private var isLimited: Bool { lineLimit != nil || typeSize >= .accessibility1 }
    private var limit: Int { lineLimit ?? 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: Build23ReviewStepRow.symbol(step.icon))
                        .foregroundStyle(AppColors.text)
                        .accessibilityHidden(true)
                    Text(step.text)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.text)
                        .lineLimit(isLimited ? limit : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("build23.sender.review.placementStep")

                if isLimited, limit == 1 {
                    moreButton
                }
            }

            if isLimited, limit > 1 {
                moreButton
            }
        }
        .trackedSheet(isPresented: $showsFullText) {
            fullTextSheet
                .environment(\.dynamicTypeSize, fullTypeSize ?? typeSize)
        }
    }

    private var moreButton: some View {
        Button(ShareReviewCardWords.more) { showsFullText = true }
            .font(.subheadline.weight(.semibold))
            .accessibilityHint("Shows the whole message")
            .accessibilityIdentifier("build23.sender.review.placementStep.more")
    }

    private var fullTextSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ShareReviewCardWords.pinnedStepSheetTitle)
                .font(.headline)
            Text(step.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Button("Done") { showsFullText = false }
                .filledActionButton()
            Spacer(minLength: 0)
        }
        .padding(24)
        .presentationDetents([.medium, .large])
    }
}

@MainActor
struct Build23MarginEditor: View {
    let margin: Build23SharingMarginSnapshot
    let send: (Build23SenderAction) -> Void
    @State private var showsPositionContext = false

    /// The one badge a card can wear: it explains why the Margin is waiting or won't go. Every Margin on this step is otherwise included.
    private var badge: String? {
        if let waiting = margin.waitingBadge { return waiting }
        if margin.isLeftOutForMissingText { return "Left out: no transcript yet" }
        return margin.isIncluded ? nil : "Not included"
    }

    var body: some View {
        ExperienceSurface(tint: AppColors.softGreen) {
            VStack(alignment: .leading, spacing: 18) {
                // No card title and no "Included" badge: the page heading and the navigator say which Margin this is,
                // and every Margin on this step is included (#3839).
                if let badge {
                    Text(badge)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("build23.sender.margin.badge.\(margin.id)")
                }

                ForEach(Array(margin.steps.enumerated()), id: \.offset) { index, step in
                    Build23ReviewStepRow(step: step, identifier: "build23.sender.margin.step.\(margin.id).\(index)")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(ShareReviewCardWords.friendGets)
                        .font(.headline)

                    Picker(
                        ShareReviewCardWords.friendGets,
                        selection: Binding(
                            get: { margin.representation },
                            set: { send(.setRepresentation(id: margin.id, choice: $0)) }
                        )
                    ) {
                        if margin.hasOriginalVoice {
                            Text(ShareCleanupWords.asRecorded).tag(ShareMarginRepresentationChoice.original)
                        }
                        if margin.hasCleanedVoice {
                            Text(ShareCleanupWords.withoutUms).tag(ShareMarginRepresentationChoice.cleaned)
                        }
                        Text(ShareCleanupWords.wordsOnly).tag(ShareMarginRepresentationChoice.textOnly)
                    }
                    .segmentedUnlessLargeText()
                    .accessibilityIdentifier("build23.sender.representation.\(margin.id)")

                    Build23VersionCaption(representation: margin.representation, marginID: margin.id)

                    if margin.representation == .textOnly {
                        Build23ReadAloudControl(margin: margin, send: send)
                    }
                }

                Build23AudioPreviewControls(
                    representation: margin.representation,
                    originalURL: margin.originalVoiceURL,
                    cleanedURL: margin.cleanedVoiceURL
                )

                // Directly under the Listen control, only for a placed Margin on an episode or audio file (#4171).
                if let leadIn = margin.leadIn {
                    Build23LeadInRow(marginID: margin.id, leadIn: leadIn, send: send)
                }

                if margin.isPreparing {
                    Build23StatusLabel(icon: "hourglass", title: ShareCleanupWords.cleaning, tint: AppColors.evergreen)
                } else if margin.canPrepareCleanup {
                    Button(ShareCleanupWords.cleanButton, systemImage: "wand.and.stars") {
                        send(.prepareCleanup(id: margin.id))
                    }
                    .filledActionButton()
                    .accessibilityHint(ShareCleanupWords.cleanButtonHint)
                    .accessibilityIdentifier("build23.sender.editor.prepare.\(margin.id)")
                } else if margin.automaticCleanupEnabled {
                    Build23StatusLabel(
                        icon: "checkmark.circle.fill",
                        title: ShareCleanupWords.cleaned,
                        tint: AppColors.evergreen
                    )
                }
                // A Margin with no word-level timing shows nothing here: the sender can do nothing about it (#3853, #3839).

                if !margin.reviewTokens.isEmpty {
                    Build23InlineTranscriptEditor(tokens: margin.reviewTokens) { token in
                        if let action = Build23TokenToggle.action(for: token, marginID: margin.id) { send(action) }
                    }
                } else if let placeholder = margin.placeholderText {
                    Build23PlaceholderWordsEditor(margin: margin, placeholder: placeholder, send: send)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(ShareReviewCardWords.yourWords)
                            .font(.headline)
                        Build23ExpandableTranscript(text: margin.reviewedText)
                    }
                }

                DisclosureGroup(ShareReviewCardWords.whereItLands, isExpanded: $showsPositionContext) {
                    Build23WhereItLandsFields(margin: margin, send: send)
                        .padding(.top, 8)
                }
                .font(.headline)

                Build23EditHistoryButtons(margin: margin, send: send)

                Build23PlacementNote(margin: margin)

                Build23PrivateNoteView(margin: margin)

                Build23MarginFailureLines(margin: margin)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("build23.sender.margin.editor.\(margin.id)")
        }
    }
}

struct Build23ReviewTokenButton: View {
    let token: Build23SharingReviewTokenSnapshot
    let action: () -> Void

    private var hasCanonicalTarget: Bool {
        switch token.kind {
        case .word:
            token.segmentID != nil
        case .pause:
            token.decisionID != nil
        }
    }

    var body: some View {
        Button(action: action) {
            Text(Build23SenderPresentation.tokenTitle(token))
                .font(.body)
                .italic(token.kind == .pause)
                .strikethrough(token.isRemoved)
                .foregroundStyle(
                    token.isRemoved
                        ? AppColors.secondaryText
                        : (token.kind == .pause ? AppColors.evergreen : AppColors.text)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: true)
        .disabled(!hasCanonicalTarget)
        .accessibilityLabel(
            "\(token.kind == .pause ? "Pause" : "Word") \(Build23SenderPresentation.tokenTitle(token)), \(token.isRemoved ? "removed" : "included")"
        )
        .accessibilityHint(hasCanonicalTarget ? "Double tap to \(token.isRemoved ? "include" : "remove")" : "This token cannot be edited")
        .accessibilityIdentifier("build23.sender.review.token.\(token.id)")
    }
}

struct Build23VerifiedRecipientPreviewPanel: View {
    let preview: Build23VerifiedRecipientPreview
    /// Scenes whose model-written title and summary the packet left out (#4635); the map line says so when above zero.
    var withheldMapSceneCount: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ExperienceSurface(tint: AppColors.softGreen) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("This is what your friend gets", systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(AppColors.evergreen)
                    Text(preview.itemTitle)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(AppColors.text)
                    Text(FriendArrivalWords.fromLine(senderLabel: preview.senderLabel))
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                    Build23StatusLabel(
                        icon: "shippingbox.fill",
                        title: Build23SenderPresentation.transportTitle(preview.transport),
                        tint: AppColors.evergreen
                    )
                    Text(Build23SenderPresentation.transportConsequence(preview.transport))
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }

            ForEach(preview.margins) { margin in
                ExperienceSurface {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(SharePreviewWords.version(margin.representation))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppColors.evergreen)
                            Spacer()
                            Label(
                                margin.includesVoice ? "Voice included" : "Text only",
                                systemImage: margin.includesVoice ? "waveform.circle.fill" : "text.alignleft"
                            )
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                        }
                        Text(margin.reviewedText)
                            .font(.body)
                            .foregroundStyle(AppColors.text)
                            .lineLimit(10)
                        Text(margin.positionDescription)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                .accessibilityIdentifier("build23.sender.recipient.margin.\(margin.id)")
            }

            ExperienceSurface {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What is included")
                        .font(.headline)
                    Build23StatusLabel(icon: "waveform", title: "\(preview.voiceAssetCount) voice recordings")
                    Build23StatusLabel(icon: "waveform.path.ecg", title: "\(preview.acousticEvidenceCount) podcast matching signatures")
                    Build23StatusLabel(
                        icon: "map",
                        title: preview.listeningMapProposalCount > 0
                            ? MapTextDisclosure.withheldMapLine(sceneCount: withheldMapSceneCount) ?? "Listening Map included"
                            : "Listening Map still preparing or unavailable; share remains usable"
                    )
                    Build23StatusLabel(
                        icon: "doc.zipper",
                        title: "\(preview.fileURL.lastPathComponent) · \(ByteCountFormatter.string(fromByteCount: Int64(preview.fileByteCount), countStyle: .file))"
                    )                    .accessibilityIdentifier("build23.sender.preview.packetSize")
                }
            }

            if !preview.disclosures.isEmpty {
                ExperienceSurface(tint: AppColors.ochre.opacity(0.12)) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recipient disclosures")
                            .font(.headline)
                        ForEach(Array(preview.disclosures.enumerated()), id: \.offset) { _, disclosure in
                            Label(disclosure, systemImage: "info.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("build23.sender.recipient.verified-preview")
    }
}

struct Build23InlineTranscriptEditor: View {
    let tokens: [Build23SharingReviewTokenSnapshot]
    /// The list card's editor shows every token, with no collapse (#4647); the reply sheet's keeps the collapse.
    var showsAllTokens = false
    /// The pauses its summary may say were shortened: the list card passes its own rule's count (#5312); `nil`, the
    /// reply sheet, counts the struck pause tokens.
    var pausesShortened: Int? = nil
    let onToggle: (Build23SharingReviewTokenSnapshot) -> Void

    @ScaledMetric(relativeTo: .body) private var tokenLineHeight: CGFloat = 36
    @State private var isExpanded = false
    @State private var collapsedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var collapsedMaximumHeight: CGFloat {
        tokenLineHeight * 10
    }

    private var needsExpansion: Bool {
        fullHeight > collapsedHeight + 0.5
    }

    private var removedWordCount: Int {
        tokens.filter { $0.kind == .word && $0.isRemoved }.count
    }

    private var shortenedPauseCount: Int {
        pausesShortened ?? tokens.filter { $0.kind == .pause && $0.isRemoved }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ShareReviewCardWords.yourWords)
                .font(.headline)
                .accessibilityIdentifier("build23.sender.inline-transcript-editor")
            Text(ShareReviewCardWords.wordsEditorCaption)
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)

            if removedWordCount > 0 || shortenedPauseCount > 0 {
                Text(cleanupSummary)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityIdentifier("build23.sender.cleanup.summary")
            }

            if isExpanded || showsAllTokens {
                tokenLayout()
            } else {
                tokenLayout(maximumRows: 10)
                    .frame(maxHeight: collapsedMaximumHeight, alignment: .top)
                    .clipped()
            }

            if !showsAllTokens {
                measuringLayouts
            }

            if needsExpansion, !showsAllTokens {
                Button(isExpanded ? "Collapse words and pauses" : "Show all words and pauses") {
                    isExpanded.toggle()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier("build23.sender.tokens.expansion")
            }
        }
        .onPreferenceChange(Build23TranscriptHeightPreferenceKey.self) { heights in
            collapsedHeight = heights["tokens-collapsed"] ?? collapsedHeight
            fullHeight = heights["tokens-full"] ?? fullHeight
        }
    }

    /// Two hidden copies that measure the full and the collapsed height, so the collapse shows only when it hides words.
    @ViewBuilder
    private var measuringLayouts: some View {
        tokenLayout()
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: Build23TranscriptHeightPreferenceKey.self,
                        value: ["tokens-full": proxy.size.height]
                    )
                }
            }
            .hidden()
            .accessibilityHidden(true)
            .frame(height: 0)
            .clipped()

        tokenLayout(maximumRows: 10)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: Build23TranscriptHeightPreferenceKey.self,
                        value: ["tokens-collapsed": proxy.size.height]
                    )
                }
            }
            .hidden()
            .accessibilityHidden(true)
            .frame(height: 0)
            .clipped()
    }

    private func tokenLayout(maximumRows: Int? = nil) -> some View {
        Build23WrappingLayout(spacing: 7, maximumRows: maximumRows) {
            ForEach(tokens) { token in
                Build23ReviewTokenButton(token: token) {
                    onToggle(token)
                }
            }
        }
    }

    private var cleanupSummary: String {
        ShareCleanupWords.changeSummary(wordsRemoved: removedWordCount, pausesShortened: shortenedPauseCount) ?? ""
    }
}

/// "Before your Margin" (#4171, PR 4b of the Design): how much of the episode the friend hears first, and a preview
/// that plays it the way the friend will. The words and the rules are `SenderLeadInPreview`'s.
@MainActor
struct Build23LeadInRow: View {
    let marginID: String
    let leadIn: Build23LeadInSnapshot
    let send: (Build23SenderAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SenderLeadInPreview.rowLabel)
                .font(.headline)

            Picker(
                SenderLeadInPreview.rowLabel,
                selection: Binding(
                    get: { leadIn.ms },
                    set: { send(.setLeadIn(id: marginID, ms: $0)) }
                )
            ) {
                ForEach(leadIn.choicesMs, id: \.self) { ms in
                    Text(SenderLeadInPreview.choiceLabel(ms)).tag(ms)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("build23.sender.leadIn.\(marginID)")

            Text(SenderLeadInPreview.caption)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)

            Button(
                leadIn.isPlaying ? SenderLeadInPreview.stopButton : SenderLeadInPreview.previewButton,
                systemImage: leadIn.isPlaying ? "stop.fill" : "play.circle"
            ) {
                send(.toggleLeadInPreview(id: marginID))
            }
            .buttonStyle(.bordered)
            .tint(AppColors.evergreen)
            .disabled(!leadIn.previewIsAvailable && !leadIn.isPlaying)
            .accessibilityIdentifier("build23.sender.leadIn.preview.\(marginID)")

            if !leadIn.previewIsAvailable {
                Text(SenderLeadInPreview.momentPendingCaption)
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            } else if leadIn.previewFailed {
                FailureMessageLabel(SenderLeadInPreview.failureCaption)
                    .font(.subheadline)
            } else if let after = leadIn.afterRunUpCaption {
                Text(after)
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
        .onDisappear { send(.stopLeadInPreview(id: marginID)) }
    }
}

/// One button that plays the version the sender has selected (#3839). Switching the picker is how they compare; there
/// is no button with Words only.
@MainActor
struct Build23AudioPreviewControls: View {
    let representation: ShareMarginRepresentationChoice
    let originalURL: URL?
    let cleanedURL: URL?
    /// The version without ums is shown while its voice is still being made (#4647): its Listen waits, with a line that
    /// says so. It is one of only two controls on the list that wait for a voice.
    var isVoicePending = false
    /// Goes up when the list card holding these controls leaves the screen, which stops what plays (#5600). The Review
    /// editor leaves it at 0 and stops only on disappearing, as before.
    var stopCount = 0

    @StateObject private var player = Build23AudioPreviewPlayer()

    private var playable: (title: String, url: URL, id: String)? {
        switch representation {
        case .original:
            originalURL.map { (title: ShareReviewCardWords.listenAsRecorded, url: $0, id: "original") }
        case .cleaned:
            cleanedURL.map { (title: ShareReviewCardWords.listenWithoutUms, url: $0, id: "cleaned") }
        case .textOnly:
            nil
        }
    }

    var body: some View {
        if isVoicePending, representation == .cleaned {
            VStack(alignment: .leading, spacing: 8) {
                Button(ShareReviewCardWords.listenWithoutUms, systemImage: "play.fill") {}
                    .buttonStyle(.bordered)
                    .tint(AppColors.evergreen)
                    .disabled(true)
                    .accessibilityIdentifier("build23.sender.voice-preview.cleaned")
                Text(ShareReviewCardWords.voicePending)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("build23.sender.voice-preview.pending")
            }
            .onAppear { player.stop() }
        } else if let playable {
            VStack(alignment: .leading, spacing: 10) {
                let isActive = player.activeURL == playable.url && player.isPlaying
                Button(isActive ? ShareReviewCardWords.stopListening : playable.title, systemImage: isActive ? "stop.fill" : "play.fill") {
                    player.toggle(url: playable.url)
                }
                .buttonStyle(.bordered)
                .tint(AppColors.evergreen)
                .accessibilityLabel(isActive ? ShareReviewCardWords.stopListening : playable.title)
                .accessibilityIdentifier("build23.sender.voice-preview.\(playable.id)")

                if let errorMessage = player.errorMessage {
                    FailureMessageLabel(errorMessage)
                        .font(.subheadline)
                }
            }
            // Switching version stops whatever was playing, so "Stop" never sits on a button for the other version.
            .onCompatibleChange(of: representation) { _ in player.stop() }
            .onDisappear { player.stop() }
            // The list card counts each time it is scrolled wholly out of view (#5600).
            .onCompatibleChange(of: stopCount) { _ in player.stop() }
        }
    }
}

@MainActor
private final class Build23AudioPreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var activeURL: URL?
    @Published private(set) var isPlaying = false
    @Published private(set) var errorMessage: String?

    private var audioPlayer: AVAudioPlayer?
    nonisolated(unsafe) private var previewToken: NSObjectProtocol?

    override init() {
        super.init()
        // "Hear it as your friend will" starting stops this, and the reverse (#4171).
        previewToken = NotificationCenter.default.addObserver(
            forName: .shareReviewPreviewDidStart, object: nil, queue: .main
        ) { [weak self] note in
            let starter = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, starter != ObjectIdentifier(self) else { return }
                self.stop()
            }
        }
    }

    deinit {
        if let previewToken { NotificationCenter.default.removeObserver(previewToken) }
    }

    func toggle(url: URL) {
        if activeURL == url, isPlaying {
            stop()
            return
        }

        do {
            audioPlayer?.stop()
            // The same session setup as "Hear it as your friend will": a cold launch would otherwise play this muted
            // on Silent (audit on #5108).
            try LeadInPreviewPlayer.activatePlaybackSession()
            let nextPlayer = try AVAudioPlayer(contentsOf: url)
            nextPlayer.delegate = self
            nextPlayer.prepareToPlay()
            guard nextPlayer.play() else {
                throw Build23AudioPreviewError.playbackDidNotStart
            }
            audioPlayer = nextPlayer
            activeURL = url
            isPlaying = true
            errorMessage = nil
            NotificationCenter.default.post(name: .shareReviewPreviewDidStart, object: self)
        } catch {
            audioPlayer = nil
            activeURL = nil
            isPlaying = false
            errorMessage = ShareReviewCardWords.listenError
        }
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        activeURL = nil
        isPlaying = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.audioPlayer = nil
            self?.activeURL = nil
            self?.isPlaying = false
        }
    }
}

private enum Build23AudioPreviewError: Error {
    case playbackDidNotStart
}

struct Build23ExpandableTranscript: View {
    let text: String
    /// How many lines show before "Show all your words": 10 in the editor, 3 on a left-out list card (#4647).
    var collapsedLines = 10
    var identifier = "build23.sender.transcript.expansion"

    @State private var isExpanded = false
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var needsExpansion: Bool {
        fullHeight > limitedHeight + 0.5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.body)
                .foregroundStyle(AppColors.text)
                .lineLimit(isExpanded ? nil : collapsedLines)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            measurementText(lineLimit: collapsedLines, key: "limited")
            measurementText(lineLimit: nil, key: "full")

            if needsExpansion {
                Button(isExpanded ? ShareReviewCardWords.showLess : ShareReviewCardWords.showAllWords) {
                    isExpanded.toggle()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier(identifier)
            }
        }
        .onPreferenceChange(Build23TranscriptHeightPreferenceKey.self) { heights in
            limitedHeight = heights["limited"] ?? limitedHeight
            fullHeight = heights["full"] ?? fullHeight
        }
    }

    private func measurementText(lineLimit: Int?, key: String) -> some View {
        Text(text)
            .font(.body)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: Build23TranscriptHeightPreferenceKey.self,
                        value: [key: proxy.size.height]
                    )
                }
            }
            .hidden()
            .accessibilityHidden(true)
            .frame(height: 0)
    }
}

private struct Build23TranscriptHeightPreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Lays its subviews out left to right and starts a new row when the next one doesn't fit. A subview wider than a whole
/// row (a button label at the largest text size, #5412) is offered the row's width and takes the height it needs
/// there, so its label wraps inside it instead of running past the edge and being cut. Every other subview keeps its
/// one-line size.
struct Build23WrappingLayout: Layout {
    var spacing: CGFloat = 8
    var maximumRows: Int? = nil

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let sizes = Self.sizes(of: subviews, rowWidth: proposal.width)
        let idealWidth = sizes.reduce(0) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * spacing
        let availableWidth = max(1, proposal.width ?? idealWidth)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        var row = 1

        for size in sizes {
            if x > 0, x + size.width > availableWidth {
                if let maximumRows, row >= maximumRows {
                    break
                }
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
                row += 1
            }
            usedWidth = max(usedWidth, min(availableWidth, x + size.width))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        var row = 1
        var reachedRowLimit = false
        let sizes = Self.sizes(of: subviews, rowWidth: bounds.width)

        for (subview, size) in zip(subviews, sizes) {
            if x > bounds.minX, x + size.width > bounds.maxX {
                if let maximumRows, row >= maximumRows {
                    reachedRowLimit = true
                } else {
                    x = bounds.minX
                    y += rowHeight + spacing
                    rowHeight = 0
                    row += 1
                }
            }
            if reachedRowLimit {
                subview.place(
                    at: CGPoint(x: bounds.maxX + 1, y: bounds.maxY + 1),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
                continue
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }

    /// Each subview's one-line size, or, for one wider than the row, the size it takes when offered the row's width. A
    /// zero width is a parent asking for the smallest size, not a row, so it keeps the one-line sizes.
    private static func sizes(of subviews: Subviews, rowWidth: CGFloat?) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let rowWidth, rowWidth > 0, ideal.width > rowWidth else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: rowWidth, height: nil))
        }
    }
}

/// The select step's "Select all shown" and "Select none shown". At the largest text size each label is wider than
/// the card, so the wrapping layout wraps it inside its button (#5412).
struct Build23SelectShownButtons: View {
    static let selectAllTitle = "Select all shown"
    static let selectNoneTitle = "Select none shown"

    let selectAll: () -> Void
    let selectNone: () -> Void

    var body: some View {
        Build23WrappingLayout(spacing: 8) {
            Button(Self.selectAllTitle, action: selectAll)
            Button(Self.selectNoneTitle, action: selectNone)
        }
        .buttonStyle(.bordered)
    }
}
