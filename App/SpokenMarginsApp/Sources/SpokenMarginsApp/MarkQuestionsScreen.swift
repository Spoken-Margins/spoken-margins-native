import SessionKit
import SwiftUI

/// "What did you mean?" (#6854): one mark at a time, its passage, and two ways to answer.
struct MarkQuestionsScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var center: MarkCenter
    let round: MarkCenter.Round
    let close: () -> Void

    @StateObject private var passage = MarkPassagePlayer()
    @State private var index = 0
    /// The Margins made this round, as the end screen lists them.
    @State private var made: [String] = []
    @State private var writing = false
    @State private var text = ""
    @State private var recording = false
    /// Waiting on the microphone: a second tap would start a second recording.
    @State private var starting = false

    private var mark: Interjection? {
        guard round.marks.indices.contains(index) else { return nil }
        let id = round.marks[index].id
        return center.askable.first { $0.id == id } ?? round.marks[index]
    }

    var body: some View {
        Group {
            if let mark {
                question(mark)
            } else {
                end
            }
        }
        .background(AppColors.bone)
        .onDisappear {
            passage.stop()
            passage.screenGone = true
            // Every way out here is off while recording, so something else closed the screen: keep what was said.
            if recording, let mark { _ = model.finishSpokenAnswer(to: mark) }
            // "Keep going" swaps one round for the next; the source waits until the last closes.
            if center.round == nil { model.resumeAfterMarkQuestions() }
        }
    }

    private func question(_ mark: Interjection) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(index + 1) of \(round.marks.count)").font(.subheadline)
                Spacer()
                Button(action: close) {
                    Text("Later").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .disabled(recording || starting)
            }
            .padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // A tapped point's stance is the answer already given to the AI, so it is not changed from here.
                    if mark.answersStop != nil {
                        Text(MarkText.claim(mark.mark?.stance)).frame(minHeight: 44)
                    } else {
                        Menu {
                            ForEach(MarkStance.allCases, id: \.self) { stance in
                                Button(stance.title) { model.setStance(stance, for: mark) }
                            }
                            Button("Just a mark") { model.setStance(nil, for: mark) }
                        } label: {
                            Label(MarkText.claim(mark.mark?.stance), systemImage: "chevron.down").frame(minHeight: 44)
                        }
                    }
                    Text(MarkText.question(mark.mark?.stance))
                        .font(.system(.title, design: .serif))
                    Text("\(center.titles[mark.itemId] ?? "") · \(MarkText.place(mark))")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                    lines(of: mark)
                    // At the largest sizes pinned buttons would cover the question, so they scroll with it.
                    if dynamicTypeSize.isAccessibilitySize, !writing { actions(mark) }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Writing takes the buttons' place, so the field and Save sit whole above the keyboard.
            if writing {
                composer(mark)
            } else if !dynamicTypeSize.isAccessibilitySize {
                actions(mark)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }
        }
    }

    private func composer(_ mark: Interjection) -> some View {
        VStack(spacing: 8) {
            AppTextField("What you meant", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 1...3 : 3...6)
                .accessibilityIdentifier("marks.question.text")
            HStack {
                Button { writing = false } label: {
                    Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                Spacer()
                Button("Save") { save(mark) }
                    .filledActionButton()
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func lines(of mark: Interjection) -> some View {
        if let lines = mark.mark?.lines {
            Text("Tap the line you meant").font(.caption).foregroundStyle(AppColors.secondaryText)
            ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                let chosen = offset == mark.mark?.markedLine
                Button { model.chooseLine(offset, of: mark) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                        Text(line.text).fontWeight(chosen ? .bold : .regular).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 8)
                    .background(chosen ? AppColors.evergreen.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(chosen ? "Marked line: \(line.text)" : line.text)
            }
        } else {
            Text(MarkText.line(mark))
                .foregroundStyle(AppColors.secondaryText)
        }
    }

    /// The same buttons in the same place with or without words.
    private func actions(_ mark: Interjection) -> some View {
        VStack(spacing: 8) {
            Button {
                model.quietForMarkQuestions()
                passage.play(mark.mark?.lines ?? [], mediaURL: model.markMediaURL(mark), tappedAtMs: mark.mark?.tappedAtMs)
            } label: {
                WholeTitleLabel("Hear the passage", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled((mark.mark?.lines == nil && mark.anchor.mediaTimeMs == nil) || recording || starting)
            Button { sayIt(mark) } label: {
                WholeTitleLabel(recording ? "Done" : "Say it", systemImage: recording ? "stop.fill" : "mic.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .filledActionButton()
            .disabled(starting)
            .accessibilityIdentifier("marks.question.say")
            Button { writing = true } label: {
                WholeTitleLabel("Write it", systemImage: "square.and.pencil").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(recording || starting)
            Button {
                model.leaveMark(mark)
                next()
            } label: {
                Text("Don't ask about this one").multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .disabled(recording || starting)
        }
    }

    private var end: some View {
        VStack(spacing: 16) {
            ScrollView {
                VStack(spacing: 12) {
                    Text("That's all \(NumberFormatter.localizedString(from: round.marks.count as NSNumber, number: .spellOut))")
                        .font(.system(.title, design: .serif))
                    ForEach(Array(made.enumerated()), id: \.offset) { _, words in
                        Text(words).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if round.marks.count > made.count { Text("\(round.marks.count - made.count) left as marks") }
                }
                .padding(.top, 24)
                .frame(maxWidth: .infinity)
            }
            let more = MarkRound.waiting(center.askable, now: Date())
                .filter { waiting in !round.marks.contains { $0.id == waiting.id } }
            if round.countsAsRound, !more.isEmpty {
                Text("\(more.count) more waiting")
                Button { model.openQuestions(Array(more.prefix(MarkRound.size)), countsAsRound: true, fromPlayer: round.fromPlayer) } label: {
                    Text("Keep going").frame(minHeight: 44).contentShape(Rectangle())
                }
            }
            Button("Done", action: close).filledActionButton()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .onAppear { if round.countsAsRound { center.finishedRound() } }
    }

    private func sayIt(_ mark: Interjection) {
        passage.stop()
        if recording {
            recording = false
            if model.finishSpokenAnswer(to: mark) {
                made.append("Voice Margin · \(MarkText.place(mark))")
                next()
            }
            return
        }
        guard !starting else { return }
        starting = true
        model.quietForMarkQuestions()
        Task {
            let started = await model.beginSpokenAnswer(to: mark)
            starting = false
            // Closed while the permission question was up: nothing may keep the microphone on.
            if passage.screenGone {
                if started { model.cancelSpokenAnswer() }
                model.resumeAfterMarkQuestions()
            } else {
                recording = started
            }
        }
    }

    private func save(_ mark: Interjection) {
        guard model.answerMark(mark, text: text) else { return }
        AppHaptics.play(.saved)
        made.append(text)
        next()
    }

    private func next() {
        passage.stop()
        writing = false
        text = ""
        index += 1
    }
}

/// Presents the points to check from the item screen.
struct PointCheckCover: ViewModifier {
    @ObservedObject var center: MarkCenter
    let enabled: Bool

    func body(content: Content) -> some View {
        content.trackedFullScreenCover(item: Binding(
            get: { enabled ? center.pointCheck : nil },
            set: { if $0 == nil, enabled { center.pointCheck = nil } }
        )) { check in
            PointCheckScreen(check: check, close: { center.pointCheck = nil })
        }
    }
}

/// An AI's points, one at a time (#6854): the source's own words first, so the AI's words don't steer the answer.
struct PointCheckScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    let check: MarkCenter.PointCheck
    let close: () -> Void

    @State private var index = 0
    @State private var answered = 0

    var body: some View {
        Group {
            if check.records.indices.contains(index) {
                point(check.records[index])
            } else {
                end
            }
        }
        .background(AppColors.bone)
    }

    private func point(_ record: ImportedCommentaryInterjection) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(index + 1) of \(check.records.count)").font(.subheadline)
                Spacer()
                Button(action: close) {
                    Text("Later").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 20)
            // The buttons scroll with the point, so they never cover it at large text.
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Do you agree?").font(.system(.title, design: .serif))
                    if let quote = record.anchorEvidence.exactText {
                        Text("\u{201C}\(quote)\u{201D}").font(.system(.title3, design: .serif))
                    }
                    if let ms = SharedMarginPrompts.mediaTimeMs(record, in: check.layer, durationMs: check.durationMs) {
                        Text("about \(MarkText.time(ms))").font(.subheadline).foregroundStyle(AppColors.secondaryText)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(DecisionAnswers.askerName(check.layer)) picked this")
                            .font(.caption).foregroundStyle(AppColors.secondaryText)
                        Text(record.approvedTranscript).font(.subheadline)
                    }
                    ForEach(MarkStance.allCases, id: \.self) { stance in
                        Button {
                            if model.answerPoint(record, of: check, stance: stance) {
                                answered += 1
                                index += 1
                            }
                        } label: {
                            WholeTitleLabel(stance.title, systemImage: MarkText.glyph(stance))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("marks.point.\(stance.rawValue)")
                    }
                    Button { index += 1 } label: {
                        Text("Skip").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(index)
        }
    }

    private var end: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("That's all \(check.records.count)").font(.system(.title, design: .serif))
            if answered > 0 { Text("\(answered) answered") }
            Spacer()
            Button("Done", action: close).filledActionButton()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }
}
