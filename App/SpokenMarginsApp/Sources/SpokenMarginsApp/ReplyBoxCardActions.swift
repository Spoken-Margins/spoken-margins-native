import SwiftUI
import SessionKit

/// Card D's rows inside a friend card's About (#4675, `docs/design/reply-mailbox.md` screen D), for an answer that came
/// through one of this phone's reply boxes: the line that names on answers are typed, "Report this answer" and "Stop
/// answers through this link". Any other layer shows nothing here. Its own view, so it redraws when the records load
/// while the card list above it stays equatable.
struct ReplyBoxCardActions: View {
    @ObservedObject var replyBoxes: ReplyBoxCoordinator
    let layerID: String
    /// The card's sender label; "A friend" stands in when it names nobody (`ReplyArrivalWords.friendName`).
    let senderLabel: String

    @State private var confirmingStop = false
    @State private var stopping = false
    @State private var reporting: ReportTarget?

    struct ReportTarget: Identifiable, Equatable {
        let boxId: String
        let seq: Int
        /// The box was stopped when the sheet opened, so the sheet offers no "Also stop answers".
        let answersStopped: Bool
        var id: String { "\(boxId)#\(seq)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let answer = replyBoxes.answer(carrying: layerID) {
                answerControls(answer.record, seq: answer.seq)
            }
        }
        .onAppear { replyBoxes.loadRecordsIfNeeded() }
    }

    @ViewBuilder
    private func answerControls(_ record: ReplyBoxRecord, seq: Int) -> some View {
        // The name is a label the sender of the answer typed, not proof of who they are.
        Text(ReplyArrivalWords.namesAreTyped)
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)

        // The friend made no link, and a link report would point at the sender's own link.
        Button {
            reporting = ReportTarget(boxId: record.boxId, seq: seq, answersStopped: record.closed)
        } label: {
            Label(ReplyArrivalWords.reportAnswer, systemImage: "flag")
                .font(.subheadline.weight(.semibold))
        }
        .accessibilityHint("Reports this answer to Spoken Margins and hides it on this phone.")
        .accessibilityIdentifier("build23.imported.layer.\(layerID).reportAnswer")
        .trackedSheet(item: $reporting) { target in
            ReplyReportSheet(
                replyBoxes: replyBoxes, boxId: target.boxId, seq: target.seq,
                answersStopped: target.answersStopped, layerID: layerID)
        }

        if record.closed {
            // A status, not a dimmed button: nothing here is left to tap (#6146).
            AnswersStoppedStatus()
                .accessibilityIdentifier("build23.imported.layer.\(layerID).answersStopped")
        } else {
            Button(role: .destructive) {
                confirmingStop = true
            } label: {
                Label(ReplyArrivalWords.stopAnswers, systemImage: "nosign")
                    .font(.subheadline.weight(.semibold))
            }
            .disabled(stopping)
            .accessibilityHint("New answers through this link won't reach you. The answers already here stay.")
            .accessibilityIdentifier("build23.imported.layer.\(layerID).stopAnswers")
            .confirmationDialog(ReplyArrivalWords.stopConfirmTitle, isPresented: $confirmingStop, titleVisibility: .visible) {
                Button(ReplyArrivalWords.stopConfirmButton, role: .destructive) {
                    stopping = true
                    Task {
                        await replyBoxes.stopAnswers(boxId: record.boxId)
                        stopping = false
                    }
                }
                Button(ReplyArrivalWords.cancel, role: .cancel) {}
            } message: {
                Text(ReplyArrivalWords.stopConfirmMessage(senderLabel: senderLabel))
            }
        }
    }
}

/// "Answers through this link are stopped" as a status line, on the card and in the report sheet (#6146). Secondary text
/// with no button, so it reads as inactive and VoiceOver reads it as text.
private struct AnswersStoppedStatus: View {
    var body: some View {
        Label(ReplyArrivalWords.stoppedRow, systemImage: "nosign")
            .font(.subheadline)
            .foregroundStyle(AppColors.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

/// "Report this answer" (screen E): a standard form in a sheet. The rules (what can be sent, the footers, what a result
/// does) are `ReplyReportForm`; the sends are the coordinator's.
struct ReplyReportSheet: View {
    let replyBoxes: ReplyBoxCoordinator
    let boxId: String
    let seq: Int
    let answersStopped: Bool
    let layerID: String

    var body: some View {
        let replyBoxes = replyBoxes, boxId = boxId, seq = seq, layerID = layerID
        ReportFormSheet(
            title: ReplyArrivalWords.reportTitle,
            purpose: .replyBoxAnswer,
            answersStopped: answersStopped,
            identifierPrefix: "replyBox.report",
            footnote: nil,
            top: { EmptyView() },
            sendReport: { category, reason, alsoStop in
                await replyBoxes.report(boxId: boxId, seq: seq, category: category, reason: reason, alsoStop: alsoStop)
            },
            sendReason: { reference, reason in
                await replyBoxes.sendReportReason(boxId: boxId, reference: reference, reason: reason)
            },
            // The sheet goes first; the answer is hidden and the banner shown after, so nothing on the card moves under it.
            finish: { completion in
                Task { await replyBoxes.finishReport(completion, layerId: layerID) }
            }
        )
    }
}

/// The report form a sheet draws: a reply box's "Report this answer" (screen E), or a book club's "Report this Margin"
/// and "Report this club" (#1799, `ClubReportSheet`). The rules are `ReplyReportForm`; the sends and what a closing
/// result does are the caller's. Only a reply box shows the "Also stop answers" toggle.
struct ReportFormSheet<Top: View>: View {
    let title: String
    let identifierPrefix: String
    /// The line over Report, or nil.
    let footnote: String?
    let top: Top
    /// The category, the written reason (nil when none) and the toggle.
    let sendReport: @MainActor (ReplyReportCategory, String?, Bool) async -> ReplyBoxActions.ReportResult
    /// The filed report's reference and the reason.
    let sendReason: @MainActor (String, String) async -> Bool
    /// Called after the sheet is dismissed, with what it closed with.
    let finish: @MainActor (ReplyReportForm.Completion) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: ReplyReportForm

    init(
        title: String,
        purpose: ReplyReportForm.Purpose,
        answersStopped: Bool = false,
        identifierPrefix: String,
        footnote: String?,
        @ViewBuilder top: () -> Top,
        sendReport: @escaping @MainActor (ReplyReportCategory, String?, Bool) async -> ReplyBoxActions.ReportResult,
        sendReason: @escaping @MainActor (String, String) async -> Bool,
        finish: @escaping @MainActor (ReplyReportForm.Completion) -> Void
    ) {
        self.title = title
        self.identifierPrefix = identifierPrefix
        self.footnote = footnote
        self.top = top()
        self.sendReport = sendReport
        self.sendReason = sendReason
        self.finish = finish
        _form = State(initialValue: ReplyReportForm(purpose: purpose, answersStopped: answersStopped))
    }

    /// Once the report is filed and a reason is owed, the category and the toggle are what was sent: they no longer change.
    private var isFiled: Bool {
        if case .reasonOwed = form.phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                top

                Section(ReplyArrivalWords.reportCategorySection) {
                    ForEach(ReplyReportCategory.allCases) { category in
                        Button {
                            form.category = category
                        } label: {
                            HStack {
                                Text(category.title)
                                    .foregroundStyle(AppColors.text)
                                Spacer()
                                if form.category == category {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(AppColors.evergreen)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(form.category == category ? .isSelected : [])
                        .accessibilityIdentifier("\(identifierPrefix).category.\(category.rawValue)")
                    }
                }
                .disabled(isFiled || form.isSending)

                Section {
                    AppTextField(ReplyArrivalWords.reportReasonPlaceholder, text: $form.reason, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("\(identifierPrefix).reason")
                } header: {
                    Text(ReplyArrivalWords.reportReasonSection)
                } footer: {
                    if let footer = form.footer {
                        Text(footer)
                            .accessibilityIdentifier("\(identifierPrefix).footer")
                    }
                }

                if form.offersAlsoStop {
                    Section {
                        Toggle(ReplyArrivalWords.reportAlsoStop, isOn: $form.alsoStop)
                            .tint(AppColors.evergreen)
                            .accessibilityIdentifier("\(identifierPrefix).alsoStop")
                    }
                    .disabled(isFiled || form.isSending)
                } else if form.purpose == .replyBoxAnswer {
                    // Answers are already stopped, so a toggle would close nothing (#6146).
                    Section {
                        AnswersStoppedStatus()
                            .accessibilityIdentifier("\(identifierPrefix).answersStopped")
                    }
                }

                if let footnote {
                    Section {
                    } footer: {
                        Text(footnote)
                            .accessibilityIdentifier("\(identifierPrefix).footnote")
                    }
                }
            }
            .miniPlayerKeepOut()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReplyArrivalWords.cancel, action: cancel)
                        .disabled(form.isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if form.isSending {
                        ProgressView()
                    } else {
                        Button(ReplyArrivalWords.reportSend, action: send)
                            .disabled(!form.canSend)
                            .accessibilityIdentifier("\(identifierPrefix).send")
                    }
                }
            }
        }
        // A filed report owes its reason or a Cancel, so a swipe can't drop it silently.
        .interactiveDismissDisabled(form.isSending || isFiled)
    }

    private func send() {
        let category = form.category
        guard let from = form.beginSending() else { return }
        Task {
            let completion: ReplyReportForm.Completion?
            if case .reasonOwed(let reference, let closeFailed) = from {
                let succeeded = await sendReason(reference, form.reason)
                completion = form.finishReason(succeeded: succeeded, reference: reference, closeFailed: closeFailed)
            } else if let category {
                let result = await sendReport(category, form.trimmedReason, form.sendsAlsoStop)
                completion = form.finishReport(result)
            } else {
                completion = form.finishReport(.failed)
            }
            if let completion { close(with: completion) }
        }
    }

    private func cancel() {
        if let completion = form.cancelled() { close(with: completion) } else { dismiss() }
    }

    /// The sheet goes first; what the result does comes after.
    private func close(with completion: ReplyReportForm.Completion) {
        dismiss()
        finish(completion)
    }
}

/// What the item's ⋯ menu asked of a reply-box answer (#5818).
enum ReplyAnswerMenuAction: Identifiable, Equatable {
    case report(ReplyAnswerMenu.Entry)
    case stop(ReplyAnswerMenu.Entry)

    var id: String {
        switch self {
        case .report(let entry): "report.\(entry.id)"
        case .stop(let entry): "stop.\(entry.id)"
        }
    }
}

/// The item ⋯ menu's sections for answers through this phone's reply boxes (#5818): "Report this answer" and, while
/// answers still come, "Stop answers through this link", under the answer's name. The same controls as the card's About
/// (`ReplyBoxCardActions`), here too because the card goes with the answer's last visible Margin.
struct ReplyAnswerMenuSections: View {
    let entries: [ReplyAnswerMenu.Entry]
    @Binding var action: ReplyAnswerMenuAction?

    var body: some View {
        ForEach(entries) { entry in
            Section(entry.heading) {
                Button(entry.reportTitle, systemImage: "flag") { action = .report(entry) }
                    .accessibilityHint("Reports this answer to Spoken Margins and hides it on this phone.")
                    .accessibilityIdentifier("item.replyAnswer.\(entry.id).report")
                if entry.canStop {
                    Button(entry.stopTitle, systemImage: "nosign", role: .destructive) { action = .stop(entry) }
                        .accessibilityHint("New answers through this link won't reach you. The answers already here stay.")
                        .accessibilityIdentifier("item.replyAnswer.\(entry.id).stop")
                }
            }
        }
    }
}

extension View {
    /// The report sheet and the stop confirm for `ReplyAnswerMenuSections`: the card's own sheet and words.
    func replyAnswerMenuPresentations(
        _ action: Binding<ReplyAnswerMenuAction?>, replyBoxes: ReplyBoxCoordinator
    ) -> some View {
        modifier(ReplyAnswerMenuPresentations(action: action, replyBoxes: replyBoxes))
    }
}

private struct ReplyAnswerMenuPresentations: ViewModifier {
    @Binding var action: ReplyAnswerMenuAction?
    let replyBoxes: ReplyBoxCoordinator

    private var reporting: ReplyAnswerMenu.Entry? {
        if case .report(let entry) = action { return entry }
        return nil
    }

    private var stopping: ReplyAnswerMenu.Entry? {
        if case .stop(let entry) = action { return entry }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .trackedSheet(item: Binding(get: { reporting }, set: { if $0 == nil, reporting != nil { action = nil } })) { entry in
                // `canStop` is false exactly when the box's record is closed, the state the card's own sheet reads (#6146).
                ReplyReportSheet(
                    replyBoxes: replyBoxes, boxId: entry.boxId, seq: entry.seq,
                    answersStopped: !entry.canStop, layerID: entry.id)
            }
            .confirmationDialog(
                ReplyArrivalWords.stopConfirmTitle,
                isPresented: Binding(get: { stopping != nil }, set: { if !$0, stopping != nil { action = nil } }),
                titleVisibility: .visible,
                presenting: stopping
            ) { entry in
                Button(ReplyArrivalWords.stopConfirmButton, role: .destructive) {
                    let replyBoxes = replyBoxes
                    Task { await replyBoxes.stopAnswers(boxId: entry.boxId) }
                }
                .accessibilityIdentifier("item.replyAnswer.\(entry.id).stop.confirm")
                Button(ReplyArrivalWords.cancel, role: .cancel) {}
            } message: { entry in
                Text(ReplyArrivalWords.stopConfirmMessage(senderLabel: entry.senderLabel))
            }
    }
}
