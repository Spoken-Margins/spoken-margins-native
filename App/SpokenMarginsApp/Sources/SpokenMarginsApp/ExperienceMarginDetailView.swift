import SessionKit
import SessionKitAudio
import SwiftUI
import UIKit

struct ExperienceMarginDetailView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pendingNavigation: NavigationIntent?
    @State private var showsManagement = false
    /// Manage deleted this Margin, so this screen closes once Manage has (#6882). `current` falls back to `row`, which
    /// would otherwise keep it up; a row missing from `marginRows` is no sign, as it can be one not read yet.
    @State private var deletedInManagement = false
    @State private var exportShare: MarginExportShare?
    /// Held while the listener reads that the recording couldn't be read, so the share sheet does not open under the alert.
    @State private var exportAfterNotice: MarginExportShare?
    @State private var showsExportQuestion = false
    @State private var showsRecordingLeftOut = false
    /// Where this Margin is in another item's text now (#5523), read when the details open (`marginPlacement(of:)`).
    @State private var loadedPlacement: MarginPlacement?
    @State private var isPreparingMarkdown = false
    @StateObject private var tidy = MarginTidyCardModel()
    /// Missed tries to end the Margin (#5593): the removal held for Undo until the sheet closes or Tidy is answered,
    /// whether a Remove is under way, and whether the last one failed.
    @State private var endTailRemoval: MarginEndTailRemoval.Removal?
    @State private var endTailBusy = false
    @State private var endTailFailed = false
    @State private var endTailAnsweredLeaveIn = false
    /// Saved live-session photos (#4180), observed directly so the photo appears once the launch load finishes.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    /// 40% of this screen, for the photo's height, as on the live session's Margin screen; measured, not read from the device.
    @State private var photoMaxHeight: CGFloat = 320
    let row: MarginRow

    private enum NavigationIntent { case moment, item, share }
    private var current: MarginRow { model.marginRows.first { $0.id == row.id } ?? row }
    /// The open item's placement from its detail; another item's once read, and nil until then.
    private var placement: MarginPlacement? {
        model.selectedItem.id == current.interjection.itemId
            ? model.selectedItem.drafts.placement(of: current.interjection.id) : loadedPlacement
    }

    private var isStarred: Bool { current.interjection.isStarredForSharing == true }

    /// The details screen's Paper note row (#4340): setting a role takes the Margin into that slot; None takes it out.
    private var paperRoleBinding: Binding<PaperNoteRole?> {
        Binding(
            get: { current.interjection.paperRole },
            set: { role in
                guard role != current.interjection.paperRole else { return }
                model.setPaperRole(role, for: current.interjection)
            }
        )
    }

    private var playButton: some View {
        let playing = model.isPlayingInterjectionAudio(current.interjection)
        return Button(playing ? "Stop playing" : "Hear my recording", systemImage: playing ? "stop.fill" : "play.fill") {
            model.toggleInterjectionAudioPlayback(current.interjection)
        }
        .accessibilityIdentifier("marginDetail.playRecording.button")
    }

    private var starButton: some View {
        Button(isStarred ? "Starred" : "Star", systemImage: isStarred ? "star.fill" : "star") {
            model.toggleStarredForSharing(current.interjection, place: .detail)
        }
        .accessibilityLabel(isStarred ? "Unstar Margin" : "Star Margin")
        .accessibilityIdentifier("marginDetail.star.button")
    }

    /// Play beside Star: the two things done most often. At accessibility text sizes they stack.
    @ViewBuilder private var primaryActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                if current.canPlayRecording { playButton }
                starButton
            }
        } else {
            HStack(spacing: 8) {
                if current.canPlayRecording { playButton }
                starButton
            }
        }
    }

    /// "Export this Margin" (#3211). With no choice given it decides what to do from what the Margin has; the question's
    /// answers come back here with the choice made.
    private func exportThisMargin(_ choice: MarginExportChoice? = nil) {
        guard !isPreparingMarkdown else { return }
        isPreparingMarkdown = true
        let row = current
        Task {
            defer { isPreparingMarkdown = false }
            let offer = await model.marginExportOffer(for: row.interjection)
            // A sheet or alert raised while the question is still closing is dropped, and text is ready almost at once.
            if choice != nil { try? await Task.sleep(for: SpokenNoteExportModel.afterAlertCloses) }
            switch (choice, offer) {
            case (_, .nothing):
                model.reportFailure("This Margin has no words or recording on this phone to export yet.")
            case (nil, .askTextOrAudio):
                // The menu is still closing; a dialog raised under it is dropped.
                try? await Task.sleep(for: SpokenNoteExportModel.afterAlertCloses)
                showsExportQuestion = true
            case (_, .audioOnly), (.some(.audioAndText), _):
                // A recording that has gone since the question was asked comes back as words only, and says so.
                guard let files = await model.prepareMarginAudioAndTextExport(for: row.interjection, itemTitle: row.itemTitle) else { return }
                // The folder is removed off the main thread when the share sheet closes.
                let share = MarginExportShare(urls: files.shareURLs, discard: { Task.detached(priority: .utility) { files.discard() } })
                // Audio was wanted (picked, or the only thing there) and did not come out: the recording is gone or
                // unreadable. Say so before offering the words.
                if files.recordingLeftOut || files.audioURL == nil {
                    exportAfterNotice = share
                    showsRecordingLeftOut = true
                } else {
                    exportShare = share
                }
            default: // text only: a written Margin, a voice Margin whose recording is gone, or "Text only" picked
                guard let url = await model.prepareMarginMarkdownFileURL(for: [row.interjection], asItem: false) else { return }
                exportShare = MarginExportShare(urls: [url], discard: { Task.detached(priority: .utility) { MarginMarkdownShare.discardShare(url) } })
            }
        }
    }

    /// Rare actions live here so the screen is not a stack of look-alike buttons (#1980).
    private var moreMenu: some View {
        Menu {
            Button("Copy with Context", systemImage: "doc.on.doc") {
                model.copyInterjectionWithContext(current.interjection)
            }
            .buttonStyle(.automatic)
            .accessibilityIdentifier("marginDetail.copyWithContext.button")
            // Share means another listener (#3211): this opens the friend sheet with only this Margin.
            if MarginPlacePresentation.offersShare(current.interjection) {
                Button("Share this Margin", systemImage: "square.and.arrow.up") {
                    pendingNavigation = .share // the friend sheet opens once this screen has closed
                    dismiss()
                }
                .buttonStyle(.automatic)
                .accessibilityIdentifier("marginDetail.share.button")
            }
            // Export means yourself or your tools (#1866, #3211): this Margin's note as a Markdown file. A voice Margin with
            // its recording on this phone asks first whether to take the audio too; one with no words yet exports its audio.
            if MarginMarkdownShare.hasNote(current.interjection) || (current.interjection.status == "active" && current.canPlayRecording) {
                Button("Export this Margin", systemImage: "doc.text") { exportThisMargin() }
                    .buttonStyle(.automatic)
                    .accessibilityIdentifier("marginDetail.exportMarkdown.button")
            }
            if model.selectedItem.id == current.interjection.itemId,
               model.snapshot.sessionId == current.interjection.sessionId {
                Button("Manage this Margin", systemImage: "slider.horizontal.3") { showsManagement = true }
                    .buttonStyle(.automatic)
                    .accessibilityIdentifier("marginDetail.manage.button")
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12)
                .foregroundStyle(AppColors.evergreen)
                .background(AppColors.softGreen)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityIdentifier("marginDetail.more.button")
    }

    // MARK: Missed tries to end the Margin (#5593)

    private func removeEndTail(_ tail: MarginEndAttemptTail) {
        guard !endTailBusy else { return }
        endTailBusy = true
        model.removeMarginEndTail(current.interjection, tail: tail) { removal in
            endTailBusy = false
            guard let removal else {
                endTailFailed = true
                return
            }
            withMotion(.easeInOut(duration: 0.3)) {
                endTailFailed = false
                endTailRemoval = removal
            }
            AccessibilityNotification.Announcement("Removed. Undo is available.").post()
        }
    }

    private func leaveInEndTail(_ tail: MarginEndAttemptTail) {
        model.leaveInMarginEndTail(current.interjection, tail: tail)
        withMotion(.easeInOut(duration: 0.3)) { endTailAnsweredLeaveIn = true }
    }

    private func undoEndTail() {
        guard let removal = endTailRemoval, !endTailBusy else { return }
        endTailBusy = true
        model.undoMarginEndTail(current.interjection, removal: removal) { undone in
            endTailBusy = false
            if undone {
                withMotion(.easeInOut(duration: 0.3)) { endTailRemoval = nil }
                AccessibilityNotification.Announcement("Put back.").post()
            } else {
                model.reportFailure("Couldn't put the words back.")
            }
        }
    }

    /// The sheet closed or the Tidy card was answered: the removal stands, its backup goes, and Undo is gone.
    private func settleEndTailRemoval() {
        if let removal = endTailRemoval { model.finishMarginEndTail(removal) }
        endTailRemoval = nil
    }

    var body: some View {
        NavigationStack {
            List {
                SpeechAskCardInList(surface: .detail)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                Section {
                    // The live session's photo comes first, above the words (#4180). No lookup entry (any other Margin,
                    // or before the lookup loads) shows nothing, never the missing-file line.
                    if let photo = photoIndex.photo(for: current.interjection) {
                        LiveSessionPhotoDetail(
                            photo: photo.photo, altText: photo.altText(for: current.interjection), maxHeight: photoMaxHeight
                        )
                    }
                    // Missed tries to end the Margin (#5593): the words, the question and the Removed line share one
                    // row, so no separator falls between them. The Tidy proposal waits while the question shows.
                    let endTail = endTailAnsweredLeaveIn || endTailRemoval != nil ? nil : model.marginEndTail(for: current.interjection)
                    VStack(alignment: .leading, spacing: 8) {
                        if let endTail {
                            MarginEndTailText(layout: MarginEndTailWords.layout(shown: current.fullText, margin: current.interjection, tail: endTail))
                            MarginEndTailQuestion(
                                failed: endTailFailed, busy: endTailBusy,
                                onRemove: { removeEndTail(endTail) },
                                onLeaveIn: { leaveInEndTail(endTail) }
                            )
                            .transition(.opacity)
                        } else {
                            Text(current.fullText)
                                .font(.system(.title3, design: .serif))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if endTailRemoval != nil {
                            MarginEndTailRemovedLine(onUndo: undoEndTail)
                                .transition(.opacity)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(endTail == nil ? "marginDetail.words" : "marginDetail.endTail.row")
                    if tidy.showsCard(for: current.interjection),
                       endTail == nil || MarginTidyCardState.state(for: current.interjection) == .used {
                        MarginTidyCard(margin: current.interjection, card: tidy, onAnswered: settleEndTailRemoval)
                            .transition(.opacity.combined(with: .offset(y: 8)))
                    }
                    Text("\(current.isWritten ? "Written Margin" : "Voice Margin") · \(current.itemTitle)")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                    LabeledContent("Attached to", value: current.targetDescription)
                    LabeledContent("Position", value: InterjectionPositionPresentation.detailDescription(for: current.interjection, durationMs: nil))
                    // Which slot of the paper's Paper note this Margin fills, for an item-level Margin on a PDF (#4340).
                    if current.interjection.targetType == .item, model.offersPaperNote(itemId: current.interjection.itemId) {
                        Picker("Paper note", selection: paperRoleBinding) {
                            Text("None").tag(PaperNoteRole?.none)
                            ForEach(PaperNoteRole.allCases, id: \.self) { role in
                                Text(PaperNoteSlots.roleName(role)).tag(PaperNoteRole?.some(role))
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("marginDetail.paperNote.picker")
                    }
                    if let movedFrom = MarginPlacePresentation.movedFromLine(for: current.interjection) {
                        Text(movedFrom)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("marginDetail.movedFrom.label")
                    }
                    if current.needsAttention {
                        Label(current.attentionDescription, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(AppColors.coral)
                    }
                    if let mark = row.cutShort {
                        Label(mark.explanation, systemImage: "scissors")
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("marginDetail.cutShort.label")
                    }
                }
                if current.interjection.replyTo != nil {
                    Section("Replying to") {
                        if let context = model.marginParentContext(of: .local(current.interjection.sessionScopedId), itemId: current.interjection.itemId) {
                            MarginParentContextView(context: context)
                        } else {
                            Text(MarginThreadPresentation.missingParentNote)
                                .foregroundStyle(AppColors.secondaryText)
                                .accessibilityIdentifier("marginDetail.replyMissingParent.label")
                        }
                        Button(MarginReplyWords.stopReplyingTitle, systemImage: "xmark") {
                            model.setSavedMarginReply(current.interjection, to: nil)
                        }
                        .accessibilityIdentifier("marginDetail.makeIndependent.button")
                    }
                } else if let answered = row.interjection.replyTo {
                    // Switched to independent from this screen: the way back stays until the screen closes (#473).
                    Section {
                        Text("\(MarginReplyWords.notAReply).")
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("marginDetail.independent.label")
                        Button("Reply again", systemImage: "arrowshape.turn.up.left.fill") {
                            model.setSavedMarginReply(current.interjection, to: answered)
                        }
                        .accessibilityIdentifier("marginDetail.replyAgain.button")
                    }
                }
                Section {
                    primaryActions
                    if let context = model.marginSourceContext(current) {
                        DisclosureGroup("Context from \(current.targetDescription.lowercased())") {
                            Text(context)
                                .font(.system(.body, design: .serif))
                                .textSelection(.enabled)
                        }
                    }
                    if current.transcriptWaitsForAnswer {
                        Button("Get Transcript", systemImage: "text.bubble") {
                            SpeechAskController.shared.getTranscript(on: .detail, model: model)
                        }
                        .accessibilityIdentifier("marginDetail.getTranscript.button")
                    } else if current.canRetryTranscription {
                        Button(model.isRetryingInterjectionTranscription(current.interjection) ? "Transcribing…" : "Retry Transcription", systemImage: "arrow.clockwise") {
                            model.retryInterjectionTranscription(current.interjection)
                        }
                        .disabled(model.isRetryingInterjectionTranscription(current.interjection))
                    }
                    if current.transcriptWaitsForSpeechRecognition {
                        Button("Open Settings", systemImage: "gearshape") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .accessibilityIdentifier("marginDetail.openSettings.button")
                    }
                    if !current.isWritten, current.interjection.anchorContextStatus == .unavailable {
                        Button(model.isRetryingAnchorContext(current.interjection) ? "Finding Source Words…" : "Retry Finding Source Words", systemImage: "arrow.clockwise") {
                            model.retryAnchorContext(current.interjection)
                        }
                        .disabled(model.isRetryingAnchorContext(current.interjection))
                    }
                    Button("Open the source", systemImage: "doc.text.magnifyingglass") {
                        pendingNavigation = .item
                        dismiss()
                    }
                    moreMenu
                }
            }
            .buttonStyle(MarginDetailActionButtonStyle())
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { photoMaxHeight = max(160, $0 * 0.4) }
            .task(id: MarginTidyCardModel.key(for: current.interjection)) {
                await tidy.refresh(for: current.interjection, using: model)
            }
            .marginExportShareSheet($exportShare) { completed, activityType, failed in
                // Save to Files leaves nothing on screen; say it worked. A cancel or a failure says nothing here (#5051).
                // The activity type is logged so a run can see which identifier iOS reported (no file name or text).
                // Another app's identifier would say what the listener has installed, so it is logged as "other".
                model.recordDeveloperDiagnostic("export.margin.finished", [
                    "completed": String(completed), "failed": String(failed),
                    "activity": activityType.map { $0.hasPrefix("com.apple.") ? $0 : "other" } ?? "none",
                ])
                if let message = ExportSavedConfirmation.message(completed: completed, activityType: activityType, failed: failed) {
                    model.reportConfirmation(message)
                }
            }
            .confirmationDialog("What do you want to export?", isPresented: $showsExportQuestion, titleVisibility: .visible) {
                Button("Text only") { exportThisMargin(.textOnly) }
                    .accessibilityIdentifier("marginDetail.export.textOnly")
                Button("Audio and text") { exportThisMargin(.audioAndText) }
                    .accessibilityIdentifier("marginDetail.export.audioAndText")
                Button("Cancel", role: .cancel) {}
            }
            .alert("The recording can't be read", isPresented: $showsRecordingLeftOut) {
                Button("Export the Words") {
                    // The share sheet waits for the alert to finish closing; one raised while it still goes is dropped.
                    let share = exportAfterNotice
                    exportAfterNotice = nil
                    Task {
                        try? await Task.sleep(for: SpokenNoteExportModel.afterAlertCloses)
                        exportShare = share
                    }
                }
                Button("Cancel", role: .cancel) {
                    exportAfterNotice?.discard()
                    exportAfterNotice = nil
                }
            } message: {
                Text("This Margin's recording isn't readable on this phone, so only its words can be exported.")
            }
            .modifier(SheetFeedbackPresentation())
            .onDisappear {
                exportAfterNotice?.discard()
                exportAfterNotice = nil
                settleEndTailRemoval()
            }
            .onDisappear {
                // Having been opened is what clears the mark (#1976); it stays while the note is on screen.
                guard CutShortMargins.shared.clear(sessionId: row.interjection.sessionId, interjectionId: row.interjection.id) else { return }
                model.refreshMarginRowsInBackground(forItem: row.interjection.itemId)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // A Margin with no place has no moment to go to (#4233).
                // A passage no longer in this draft's text has no moment to go to (#5523).
                // Another item's is read first, so details opened from the Margins tab never offer it for a missing one.
                if let placement, MarginPlacePresentation.offersGoToMoment(current.interjection, placement: placement) {
                    Button("Go to this moment in the source", systemImage: "arrow.turn.down.right") {
                        pendingNavigation = .moment
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("marginDetail.playMoment.button")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(AppColors.bone)
                }
            }
            .task(id: current.interjection.id) { loadedPlacement = await model.marginPlacement(of: current.interjection) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("marginDetail.screen")
            .navigationTitle("Margin")
            .onDisappear { SpeechAskController.shared.surfaceLeft(.detail) }
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("marginDetail.done.button")
                }
            }
            .trackedSheet(isPresented: $showsManagement, onDismiss: { if deletedInManagement { dismiss() } }) {
                InterjectionDetailView(interjection: current.interjection, onDelete: { deletedInManagement = true })
                    .environmentObject(model)
            }
            .onDisappear {
                if model.isPlayingInterjectionAudio(current.interjection) { model.stopInterjectionAudioPlayback() }
                switch pendingNavigation {
                case .moment: MarginMomentTap.start(current, model: model)
                case .item: model.openItemFromTap(id: current.interjection.itemId)
                case .share: model.openMarginShare(current.interjection)
                case nil: break
                }
                pendingNavigation = nil
            }
        }
        .tint(AppColors.evergreen)
    }
}

/// Keep activation visible after a quick tap, including when the action performs
/// synchronous model work. A completion toast is a separate acknowledgement.
struct MarginDetailActionButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MarginDetailActionButton(configuration: configuration)
    }
}

private struct MarginDetailActionButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @State private var activated = false

    var body: some View {
        Button {
            guard !activated else { return }
            activated = true
            Task { @MainActor in
                // Let the highlighted frame render before copy, playback or dismissal.
                try? await Task.sleep(for: .milliseconds(80))
                configuration.trigger()
                try? await Task.sleep(for: .milliseconds(350))
                activated = false
            }
        } label: {
            configuration.label
        }
        .buttonStyle(MarginDetailPressedButtonStyle(activated: activated))
    }
}

private struct MarginDetailPressedButtonStyle: ButtonStyle {
    let activated: Bool

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = configuration.isPressed || activated
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12)
            .foregroundStyle(highlighted ? AppColors.onEvergreen : AppColors.evergreen)
            .background(highlighted ? AppColors.evergreen : AppColors.softGreen)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(highlighted ? 0.75 : 1)
    }
}

