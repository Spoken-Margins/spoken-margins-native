import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// Your AI's "New shows" (#5474, Design 2026-12-03): three tap questions, then the brief the listener copies into their
/// own AI, and on the same screen the Paste that brings the AI's reply back. A reply that names a collection opens its
/// follow preview, pushed in this sheet; the result's collection row closes the sheet and shows the collection on
/// Following.
///
/// The words, choices and rules are `AIBriefJob` and `AIBriefAnswers` in SessionKit; the prompt is
/// `AssistantSetupPrompt.make(job:)`; a paste goes through the same `pasteAIReply(_:surface: .yourAI)` path as Your AI's
/// Paste row. The answers and the step are kept as one string in scene storage, so the sheet comes back on the Paste
/// step after the listener's AI app and a suspend. Spoken Margins runs no AI here and sends nothing to one.
struct AIBriefFlow: View {
    let model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @SceneStorage("aiBriefFlowV1") private var stored = ""
    @State private var answers = AIBriefAnswers()
    @State private var didRestore = false
    @State private var paste = PasteState.idle
    @State private var preview: OPMLImportModel?
    @State private var copiedAgain = false
    @State private var isPreparingShare = false
    @State private var sharedWithoutSignals = false
    @FocusState private var topicFocused: Bool

    /// What the brief's Paste shows.
    private enum PasteState: Equatable {
        case idle
        case reading
        /// Nothing was added; the message says why, in the ochre box.
        case refused(String)
        /// A reply with no collection arrived as it would through Your AI's Paste row; the box says how it went.
        case arrived(String)
    }

    var body: some View {
        NavigationStack {
            content
                .background(AppColors.bone.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(isPresented: Binding(
                    get: { preview != nil },
                    set: { if !$0 { preview = nil } }
                )) {
                    if let preview {
                        OPMLImportScreen(importer: preview, onDone: { finish() })
                            .id(ObjectIdentifier(preview))
                    }
                }
        }
        .onAppear {
            guard !didRestore else { return }
            didRestore = true
            answers = AIBriefAnswers(stored: stored)
        }
        .onChange(of: answers) { _, newValue in stored = newValue.stored }
        .background {
            // Only this sheet's own read moves it: Your AI's Paste row shares the surface, and it is under this sheet.
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .yourAI) { phase in
                guard paste == .reading else { return }
                switch phase {
                case .added:
                    if let key = model.linkListArrival.read?.aiListKey, let importer = model.makeAIFollowListImport(key: key) {
                        paste = .idle
                        importer.onShowCollection = { listID in
                            finish()
                            model.showFollowingCollection(listID)
                        }
                        preview = importer
                    } else {
                        paste = .arrived(LinkListArrivalRecord.load()?.summary ?? "Added.")
                    }
                case .refused(let message):
                    paste = .refused(Self.refusal(message))
                case .idle:
                    paste = .idle
                case .reading:
                    break
                }
            }
        }
    }

    /// Chat text with no block reads as the chat, not the collection yet; every other refusal keeps today's words.
    static func refusal(_ message: String) -> String {
        message == YourAIWords.notAList ? AIBriefJob.chatNotCollection : message
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if answers.hasBack {
                Button {
                    paste = .idle
                    answers.goBack()
                } label: {
                    if dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "chevron.backward")
                    } else {
                        Label(AIBriefJob.back, systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                    }
                }
                .accessibilityLabel(AIBriefJob.back)
                .accessibilityIdentifier("aiBrief.back")
            }
        }
        ToolbarItem(placement: .principal) {
            if let number = answers.questionNumber {
                ProgressDots(current: number)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(AIBriefJob.cancel) { finish() }
                .accessibilityIdentifier("aiBrief.cancel")
        }
    }

    /// Cancel, Done and the collection row: the answers are dropped and the sheet closes.
    private func finish() {
        stored = ""
        dismiss()
    }

    // MARK: Steps

    @ViewBuilder
    private var content: some View {
        switch answers.step {
        case .topic, .kinds, .count:
            questionPage
        case .brief, .paste:
            briefPage
        }
    }

    private var questionPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(questionTitle)
                    .font(.system(.title, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                switch answers.step {
                case .topic: topicQuestion
                case .kinds: kindsQuestion
                default: countQuestion
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            primaryButton(AIBriefJob.next, symbol: nil, id: "aiBrief.next", isEnabled: answers.canAdvance) {
                answers.advance()
            }
        }
    }

    private var questionTitle: String {
        switch answers.step {
        case .topic: AIBriefJob.topicQuestion
        case .kinds: AIBriefJob.kindsQuestion
        default: AIBriefJob.countQuestion
        }
    }

    private var topicQuestion: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppTextField(AIBriefJob.topicPlaceholder, text: Binding(
                get: { answers.topic },
                set: { answers.topic = AIBriefAnswers.limitedTopic($0) }
            ))
            .focused($topicFocused)
            .submitLabel(.next)
            .onSubmit { answers.advance() }
            .padding(12)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(AppColors.border, lineWidth: 1))
            .accessibilityLabel(AIBriefJob.topicQuestion)
            .accessibilityIdentifier("aiBrief.topic")
            ChipFlow(spacing: 8) {
                ForEach(AIBriefJob.topicExamples, id: \.self) { example in
                    let isPicked = answers.trimmedTopic == example
                    Button {
                        answers.topic = example
                    } label: {
                        Text(example)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .foregroundStyle(isPicked ? AppColors.onEvergreen : AppColors.text)
                            .background(isPicked ? AppColors.evergreen : AppColors.panel, in: Capsule())
                            .overlay(Capsule().stroke(isPicked ? AppColors.evergreen : AppColors.border, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                    .accessibilityIdentifier("aiBrief.example.\(example)")
                }
            }
        }
    }

    private var kindsQuestion: some View {
        VStack(spacing: 10) {
            ForEach(AIBriefJob.Kind.allCases, id: \.self) { kind in
                choiceRow(kind.title, detail: kind.detail, isOn: answers.kinds.contains(kind), round: false,
                          id: "aiBrief.kind.\(kind.rawValue)") {
                    answers.toggle(kind)
                }
            }
        }
    }

    private var countQuestion: some View {
        VStack(spacing: 10) {
            ForEach(AIBriefJob.Size.allCases, id: \.self) { size in
                choiceRow(size.title, detail: size.detail, isOn: answers.size == size, round: true,
                          id: "aiBrief.size.\(size.rawValue)") {
                    answers.size = size
                }
            }
        }
    }

    /// A choice row: radius 14, a 1 pt border; picked, a 2 pt evergreen border on soft green and a filled check (square
    /// for the kinds, round for the count). VoiceOver reads "News, What happened this week, checkbox, checked".
    private func choiceRow(_ title: String, detail: String, isOn: Bool, round: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: checkSymbol(isOn: isOn, round: round))
                    .font(.title3)
                    .foregroundStyle(isOn ? AppColors.evergreen : AppColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isOn ? AppColors.softGreen : AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isOn ? AppColors.evergreen : AppColors.border, lineWidth: isOn ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityValue(isOn ? "checked" : "unchecked")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(id)
    }

    private func checkSymbol(isOn: Bool, round: Bool) -> String {
        switch (isOn, round) {
        case (true, false): "checkmark.square.fill"
        case (false, false): "square"
        case (true, true): "checkmark.circle.fill"
        case (false, true): "circle"
        }
    }

    // MARK: Brief

    private var briefPage: some View {
        ScrollView {
            VStack(spacing: 44) {
                VStack(spacing: 8) {
                    Text(AIBriefJob.briefEyebrow)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                    Text(answers.trimmedTopic)
                        .font(.system(.largeTitle, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(AIBriefJob.briefFootnote(answers.size))
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .multilineTextAlignment(.center)
                }
                RoundTripStrip(stage: answers.step == .paste ? (answers.shared ? .shared : .copied) : .ready,
                               animates: answers.step == .brief && !reduceMotion)
                pasteBox
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { briefButtons }
    }

    /// The refusal (ochre, never red) or how a reply with no collection went (neutral).
    @ViewBuilder
    private var pasteBox: some View {
        switch paste {
        case .refused(let message):
            noteBox(message, symbol: "exclamationmark.triangle", color: AppColors.ochreText, border: AppColors.ochreText, id: "aiBrief.refused")
        case .arrived(let line):
            noteBox(line, symbol: "checkmark.circle", color: AppColors.text, border: AppColors.border, id: "aiBrief.arrived")
        case .idle, .reading:
            if sharedWithoutSignals {
                Text(YourAIWords.noSignalsYet)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("aiBrief.noSignalsYet")
            }
        }
    }

    private func noteBox(_ text: String, symbol: String, color: Color, border: Color, id: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(border, lineWidth: 1.5))
            .accessibilityIdentifier(id)
    }

    private var briefButtons: some View {
        VStack(spacing: 8) {
            if case .arrived = paste {
                primaryButton(AIBriefJob.done, symbol: nil, id: "aiBrief.done", isEnabled: true) { finish() }
            } else if answers.step == .paste {
                primaryButton(paste == .reading ? AIBriefJob.readingReply : AIBriefJob.pasteReply, symbol: "doc.on.clipboard",
                              id: "aiBrief.paste", isEnabled: paste != .reading) {
                    pasteFromClipboard()
                }
                secondaryButton(copiedAgain ? AIBriefJob.copiedAgain : AIBriefJob.copyAgain, id: "aiBrief.copyAgain") {
                    copyBrief()
                    copiedAgain = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedAgain = false
                    }
                }
            } else {
                primaryButton(AIBriefJob.copyBrief, symbol: "doc.on.doc", id: "aiBrief.copy", isEnabled: true) {
                    copyBrief()
                    answers.shared = false
                    answers.step = .paste
                    AccessibilityNotification.Announcement(AIBriefJob.copiedAnnouncement).post()
                }
                secondaryButton(AIBriefJob.shareBrief, id: "aiBrief.share") { shareBrief() }
                    .disabled(isPreparingShare)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func promptText() -> String {
        AssistantSetupPrompt.make(job: answers.job, date: Date())
    }

    /// Copies the brief and starts expecting the AI's reply, so the brief itself never reads as the reply.
    private func copyBrief() {
        #if canImport(UIKit)
        UIPasteboard.general.string = promptText()
        AIReplyExpectation.start(changeCount: UIPasteboard.general.changeCount)
        #endif
    }

    /// Share, with my listening history: the brief and today's signals file in one share sheet (the brief alone, with
    /// today's line, when nothing is recorded yet). The brief is copied first, so a target that takes only the file still
    /// leaves it ready to paste. A cancelled sheet changes nothing on this screen.
    private func shareBrief() {
        guard !isPreparingShare else { return }
        let prompt = promptText()
        copyBrief()
        isPreparingShare = true
        Task { @MainActor in
            let url = await model.listeningSignals.exportFileURL()
            isPreparingShare = false
            sharedWithoutSignals = url == nil
            #if canImport(UIKit)
            ShareFilePresenter.present(items: ShareFilePresenter.yourAIItems(prompt: prompt, signalsFileURL: url)) { (completed: Bool) in
                AIReplyExpectation.recordChangeCount(UIPasteboard.general.changeCount)
                guard completed else { return }
                answers.shared = true
                answers.step = .paste
                AccessibilityNotification.Announcement(AIBriefJob.copiedAnnouncement).post()
            }
            #endif
        }
    }

    /// Reads the clipboard on the tap (iOS may ask "Allow Paste" first) and hands it to Your AI's paste path.
    private func pasteFromClipboard() {
        guard paste != .reading else { return }
        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let content = pasteboard.string ?? pasteboard.url?.absoluteString
        #else
        let content: String? = nil
        #endif
        let outcome = model.hangTelemetry.labels.scoped("aiBriefPaste") {
            model.pasteAIReply(content, surface: .yourAI)
        }
        switch outcome {
        case .readingLinkList:
            paste = .reading
            AccessibilityNotification.Announcement(YourAIWords.readingListSpoken).post()
        case .notAdded(let message):
            paste = .refused(Self.refusal(message))
            AccessibilityNotification.Announcement(Self.refusal(message)).post()
        case .resolvingLink, .addedText, .openingShareLink:
            // Not reachable: the Your AI surface takes lists only.
            paste = .idle
        }
    }

    // MARK: Buttons

    private func primaryButton(_ title: String, symbol: String?, id: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Label(title, systemImage: symbol)
                } else {
                    Text(title)
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .disabled(!isEnabled)
        .accessibilityIdentifier(id)
    }

    private func secondaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .tint(AppColors.evergreen)
        .accessibilityIdentifier(id)
    }
}

/// The question's progress: three 8 pt dots, the current one 22 pt wide, evergreen. VoiceOver reads "Question 1 of 3".
private struct ProgressDots: View {
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...3, id: \.self) { step in
                Capsule()
                    .fill(step == current ? AppColors.evergreen : AppColors.border)
                    .frame(width: step == current ? 22 : 8, height: 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AIBriefJob.progressLabel(current))
    }
}

/// Copy the brief → Ask your AI → Paste the reply: three 40 pt circles on a dashed line. Before Copy, a 9 pt evergreen
/// dot travels the dashes (none under Reduce Motion); after it, the first circle is filled with a check and the others
/// get evergreen rings. Hidden from VoiceOver: the buttons carry the meaning.
private struct RoundTripStrip: View {
    enum Stage { case ready, copied, shared }

    let stage: Stage
    let animates: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                GeometryReader { proxy in
                    let y = proxy.size.height / 2
                    let start = proxy.size.width / 6, end = proxy.size.width * 5 / 6
                    Path { path in
                        path.move(to: CGPoint(x: start, y: y))
                        path.addLine(to: CGPoint(x: end, y: y))
                    }
                    .stroke(AppColors.border, style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                    if animates {
                        TimelineView(.animation) { context in
                            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2) / 3.2
                            Circle()
                                .fill(AppColors.evergreen)
                                .frame(width: 9, height: 9)
                                .position(x: start + (end - start) * phase, y: y)
                        }
                    }
                }
                HStack {
                    circle(index: 0)
                    Spacer()
                    circle(index: 1)
                    Spacer()
                    circle(index: 2)
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 40)
            HStack(alignment: .top) {
                label(stage == .ready ? AIBriefJob.stepCopy : (stage == .shared ? AIBriefJob.stepShared : AIBriefJob.stepCopied))
                label(AIBriefJob.stepAsk)
                label(AIBriefJob.stepPaste)
            }
        }
        .accessibilityHidden(true)
    }

    private func circle(index: Int) -> some View {
        let done = index == 0 && stage != .ready
        let ringed = index > 0 && stage != .ready
        return ZStack {
            Circle().fill(done ? AppColors.evergreen : AppColors.panel)
            Circle().stroke(done || ringed ? AppColors.evergreen : AppColors.border, lineWidth: 2)
            Image(systemName: done ? "checkmark" : ["doc.on.doc", "text.bubble", "doc.on.clipboard"][index])
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(done ? AppColors.onEvergreen : AppColors.evergreen)
        }
        .frame(width: 40, height: 40)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(AppColors.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

/// Example chips that wrap onto the next line, with `spacing` between them in both directions.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
