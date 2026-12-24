import SessionKit
import SessionKitSharing
import SwiftUI

/// "Find the good parts" (#5475, Design "Screens"): one sheet in six states (Ask, Paste, Refused, reading, Preview,
/// Manage). It watches `GoodPartsModel` alone, never the whole app model, so playback ticks don't redraw it, and every
/// tap goes to `Gate1AppModel+StopLayer`. Nothing on it seeks, plays or pauses.
struct FindGoodPartsSheet: View {
    @ObservedObject var goodParts: GoodPartsModel
    let actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The sheet's height: medium to ask and paste, large for the stops; the listener can still drag it.
    @State private var selectedDetent: PresentationDetent = .medium

    /// What the sheet's buttons do, handed in so the sheet holds no reference to the app model.
    struct Actions {
        let ask: @MainActor () -> Void
        let paste: @MainActor () -> Void
        let add: @MainActor () -> Void
        let notNow: @MainActor () -> Void
        let remove: @MainActor () -> Void
        let startOver: @MainActor () -> Void
        let close: @MainActor () -> Void
        let sendAnswers: @MainActor () -> Void
    }

    var body: some View {
        if let sheet = goodParts.sheet {
            content(sheet)
                .presentationDetents(detents(sheet.phase), selection: $selectedDetent)
                .onAppear { selectedDetent = detent(sheet.phase) }
                .onChange(of: sheet.phase) { _, phase in selectedDetent = detent(phase) }
                .interactiveDismissDisabled(isManage(sheet.phase))
                .accessibilityIdentifier("goodParts.sheet")
        }
    }

    private func content(_ sheet: GoodPartsModel.Sheet) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(sheet)
                    if !typeSize.isAccessibilitySize {
                        GoodPartsStrip(strip: sheet.strip, dots: dots(sheet.phase))
                    }
                    lines(sheet)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(AppColors.bone.ignoresSafeArea())
            .miniPlayerKeepOut()
            .safeAreaInset(edge: .bottom, spacing: 0) { bar(sheet) }
            .toolbar {
                if !isManage(sheet.phase) {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { actions.close() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Close")
                            .accessibilityIdentifier("goodParts.close")
                    }
                }
            }
        }
    }

    // MARK: Header

    @ViewBuilder
    private func header(_ sheet: GoodPartsModel.Sheet) -> some View {
        Text(title(sheet.phase))
            .font(.system(.largeTitle, design: .serif).weight(.bold))
            .foregroundStyle(AppColors.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: 2) {
            Text(sheet.title)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize {
                Text(sheet.kindLine)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
    }

    private func title(_ phase: GoodPartsModel.Phase) -> String {
        switch phase {
        case .preview(let preview): return preview.title
        case .manage(let managed): return managed.title
        default: return GoodPartsSheetWords.sheetTitle
        }
    }

    // MARK: The lines under the strip

    @ViewBuilder
    private func lines(_ sheet: GoodPartsModel.Sheet) -> some View {
        switch sheet.phase {
        case .ask:
            Label(sheet.sourceLine, systemImage: "doc.plaintext")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
        case .paste(let askedAt):
            askedLine(askedAt)
        case .reading(let askedAt):
            askedLine(askedAt)
            Text(GoodPartsSheetWords.readingLine)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
        case .refused(let message, let askedAt):
            askedLine(askedAt)
            GoodPartsRefusal(message: message)
        case .preview(let preview):
            stopList(rows: preview.rows, unplaced: preview.unplaced)
        case .manage(let managed):
            // One list in reading order: a decision's row shows where it stands (#6345 Design, "Sheet").
            stopList(rows: managed.rows, unplaced: managed.unplaced, answers: currentAnswers(managed))
            Button(GoodPartsSheetWords.askAgainTitle, systemImage: "arrow.clockwise") { actions.startOver() }
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("goodParts.askAgain")
            // With decisions, Send answers takes the bar and Remove waits at the end of the list (#6345). Decided from the
            // set itself when the sheet opens, never from the answers loading after it (audit 1 on b687538).
            if managed.hasDecisions { removeButton }
        }
    }

    @ViewBuilder
    private func askedLine(_ askedAt: Date?) -> some View {
        if let askedAt {
            Label(GoodPartsSheetWords.askedLine(at: askedAt), systemImage: "checkmark")
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
        }
    }

    @ViewBuilder
    private func stopList(
        rows: [StopLayerPlan.Row], unplaced: [StopLayerPlan.Unplaced], answers: GoodPartsModel.Answers? = nil
    ) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    GoodPartsStopRow(row: row, answer: row.decision.flatMap { decision in answers?.rows.first { $0.id == decision.id } })
                    if row.id != rows.last?.id { Divider().padding(.leading, 38) }
                }
            }
            .padding(.horizontal, 12)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        if !unplaced.isEmpty {
            Text(GoodPartsSheetWords.notFoundHeader)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(unplaced) { stop in
                    GoodPartsUnplacedRow(stop: stop)
                }
            }
            .padding(.horizontal, 12)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: The pinned bar

    @ViewBuilder
    private func bar(_ sheet: GoodPartsModel.Sheet) -> some View {
        VStack(spacing: 10) {
            switch sheet.phase {
            case .ask:
                primary(GoodPartsSheetWords.askTitle, symbol: "square.and.arrow.up", id: "goodParts.ask", action: actions.ask)
            case .paste, .refused, .reading:
                primary(GoodPartsSheetWords.pasteTitle, symbol: "doc.on.clipboard", id: "goodParts.paste", action: actions.paste)
                    .disabled(isReading(sheet.phase))
                Button(GoodPartsSheetWords.askAgainTitle) { actions.ask() }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("goodParts.askAgain")
            case .preview(let preview):
                if let line = preview.replacingLine {
                    Text(line).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                // What the listener told their AI about hearing the notes (#6476): it arrives with the preview, never later.
                if let line = preview.readingLine {
                    Label(line, systemImage: preview.reply.readAloud == true ? "speaker.wave.2" : "bell")
                        .font(.footnote).foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("goodParts.readingLine")
                }
                if preview.nothingFound {
                    primary(GoodPartsSheetWords.askAgainTitle, symbol: "arrow.clockwise", id: "goodParts.askAgain", action: actions.startOver)
                    notNow
                } else if case .alreadyThere = preview.variant {
                    primary(GoodPartsSheetWords.doneTitle, symbol: nil, id: "goodParts.done", action: actions.close)
                } else {
                    primary(preview.addTitle, symbol: "plus", id: "goodParts.add", action: actions.add)
                        .disabled(goodParts.isAdding)
                    notNow
                }
            case .manage(let managed):
                GoodPartsManageBar(
                    hasDecisions: managed.hasDecisions, asker: managed.asker, answersReady: currentAnswers(managed) != nil,
                    sendAnswers: actions.sendAnswers, close: actions.close, remove: actions.remove)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var removeButton: some View {
        Button(GoodPartsSheetWords.removeTitle(hasDecisions: hasDecisions)) { actions.remove() }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.dangerText)
            .accessibilityIdentifier("goodParts.remove")
    }

    /// Whether the managed set asks anything: its Remove names decisions.
    private var hasDecisions: Bool {
        guard case .manage(let managed)? = goodParts.sheet?.phase else { return false }
        return managed.hasDecisions
    }

    /// The decisions of the set the sheet manages, once read; nil for a set with none.
    private func currentAnswers(_ managed: StopLayerPlan.Managed) -> GoodPartsModel.Answers? {
        guard let answers = goodParts.answers, answers.layerId == managed.layerId, !answers.rows.isEmpty else { return nil }
        return answers
    }

    private var notNow: some View {
        Button(GoodPartsSheetWords.notNowTitle) { actions.notNow() }
            .font(.subheadline.weight(.semibold))
            .accessibilityIdentifier("goodParts.notNow")
    }

    private func primary(_ title: String, symbol: String?, id: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: { action() }) {
            Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityIdentifier(id)
    }

    // MARK: Phase reads

    private func dots(_ phase: GoodPartsModel.Phase) -> GoodPartsStrip.Dots {
        switch phase {
        case .ask: return .demo
        case .paste, .refused, .reading: return .waiting
        case .preview(let preview): return .placed(preview.rows.map(\.fraction))
        case .manage(let managed): return .placed(managed.rows.map(\.fraction))
        }
    }

    private func detents(_ phase: GoodPartsModel.Phase) -> Set<PresentationDetent> {
        typeSize.isAccessibilitySize ? [.large] : [.medium, .large]
    }

    private func detent(_ phase: GoodPartsModel.Phase) -> PresentationDetent {
        if typeSize.isAccessibilitySize { return .large }
        switch phase {
        case .preview, .manage: return .large
        default: return .medium
        }
    }

    private func isManage(_ phase: GoodPartsModel.Phase) -> Bool {
        if case .manage = phase { return true }
        return false
    }

    private func isReading(_ phase: GoodPartsModel.Phase) -> Bool {
        if case .reading = phase { return true }
        return false
    }
}

/// The Manage sheet's pinned bar (#6345). Laid out from what the set is when the sheet opens: a set that asks has Send
/// answers on top (waiting, not hidden, until its answers are read) and Done under it, with Remove at the end of the list;
/// any other set has Done and Remove. The answers loading in the background only enable Send answers: no button moves
/// (AGENTS.md, #6478; audit 1 on b687538). `ButtonsStayPutTests` mounts it before and after.
struct GoodPartsManageBar: View {
    let hasDecisions: Bool
    let asker: String
    let answersReady: Bool
    let sendAnswers: @MainActor () -> Void
    let close: @MainActor () -> Void
    let remove: @MainActor () -> Void

    var body: some View {
        if hasDecisions {
            Button(action: { sendAnswers() }) {
                Label("Send answers to \(asker)", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!answersReady)
            .accessibilityIdentifier("goodParts.sendAnswers")
            Button(GoodPartsSheetWords.doneTitle) { close() }
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("goodParts.done")
        } else {
            Button(GoodPartsSheetWords.doneTitle) { close() }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("goodParts.done")
            Button(GoodPartsSheetWords.removeTitle(hasDecisions: false)) { remove() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.dangerText)
                .accessibilityIdentifier("goodParts.remove")
        }
    }
}

/// One placed stop: its number, its note, and where it is. A decision's row (#6345 Design, "Sheet") shows what stands for
/// it instead of where it is, and its badge's shape says the state: filled ✓ answered, ring default, heavy ring open,
/// dashed ring not reached.
private struct GoodPartsStopRow: View {
    let row: StopLayerPlan.Row
    var answer: DecisionAnswers.Row? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            badge
            VStack(alignment: .leading, spacing: 2) {
                Text(row.note)
                    .font(.headline.weight(.medium))
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                Text(answer?.statusLine ?? row.footnote)
                    .font(.footnote.weight(answer?.state == .answered ? .semibold : .regular))
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(answer.map { "\(row.accessibilityLabel). \($0.statusLine)" } ?? row.accessibilityLabel)
        .accessibilityIdentifier(answer == nil ? "goodParts.stop.\(row.number)" : "goodParts.decision.\(row.number)")
    }

    @ViewBuilder
    private var badge: some View {
        switch answer?.state.badge {
        case nil:
            Text("\(row.number)")
                .font(.footnote.weight(.bold))
                .glyphFitsItsSlot()
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(AppColors.plum, in: Circle())
        case .filledCheck?:
            Image(systemName: "checkmark")
                .accessibilityHidden(true) // the row's label says "✓ …" in words
                .font(.footnote.weight(.bold))
                .glyphFitsItsSlot()
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(AppColors.plum, in: Circle())
        case .ring?:
            ringed(StrokeStyle(lineWidth: 1.5))
        case .heavyRing?:
            ringed(StrokeStyle(lineWidth: 3), color: AppColors.dangerText) // the Design's red ring; its weight says it too
        case .dashedRing?:
            ringed(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        }
    }

    private func ringed(_ style: StrokeStyle, color: Color = AppColors.plum) -> some View {
        Text("\(row.number)")
            .font(.footnote.weight(.bold))
            .foregroundStyle(AppColors.plum)
            .frame(width: 26, height: 26)
            .overlay(Circle().inset(by: style.lineWidth / 2).stroke(color, style: style))
    }
}

/// One stop that wasn't placed: the note, and why.
private struct GoodPartsUnplacedRow: View {
    let stop: StopLayerPlan.Unplaced

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("?")
                .font(.footnote.weight(.bold))
                .foregroundStyle(AppColors.secondaryText)
                .frame(width: 26, height: 26)
                .overlay(Circle().strokeBorder(AppColors.secondaryText, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let note = stop.note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(stop.reason)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("goodParts.unplaced.\(stop.number)")
    }
}

/// A Paste that couldn't be used: one ochre box, never red, announced when it appears.
private struct GoodPartsRefusal: View {
    let message: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(AppColors.ochre).frame(width: 3)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
            Spacer(minLength: 0)
        }
        .background(AppColors.ochre.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("goodParts.refusal")
    }
}

/// The Listening options row (Design "Menu rows"): full width and bordered, like the action dock's Timeline button,
/// above Conversation.
struct FindGoodPartsOptionsRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(GoodPartsSheetWords.menuTitle, systemImage: GoodPartsSheetWords.menuSymbol)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .tint(.white)
        .foregroundStyle(.white)
        .accessibilityIdentifier("more.findGoodParts")
    }
}

/// Settings › About › Labs: the switch, off by default (Design "Flow" 1).
struct GoodPartsLabsSection: View {
    @AppStorage(GoodPartsLabs.defaultsKey) private var isOn = false

    var body: some View {
        Section {
            Toggle(GoodPartsLabs.toggleTitle, isOn: $isOn)
                .accessibilityIdentifier("labs.goodParts")
        } header: {
            Text("Labs")
        } footer: {
            Text(GoodPartsLabs.toggleFooter)
        }
    }
}

/// Presents the sheet from the root view, over whichever screen asked for it.
struct FindGoodPartsPresentation: ViewModifier {
    @ObservedObject var goodParts: GoodPartsModel
    let model: Gate1AppModel

    func body(content: Content) -> some View {
        content.trackedSheet(item: $goodParts.sheet, onDismiss: { goodParts.isAdding = false }) { _ in
            FindGoodPartsSheet(goodParts: goodParts, actions: FindGoodPartsSheet.Actions(
                ask: { model.goodPartsAsk() },
                paste: { model.goodPartsPaste() },
                add: { model.goodPartsAdd() },
                notNow: { model.goodPartsNotNow() },
                remove: { model.goodPartsRemove() },
                startOver: { model.goodPartsStartOver() },
                close: { model.goodParts.close() },
                sendAnswers: { model.sendDecisionAnswers() }))
        }
    }
}
