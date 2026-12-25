import SessionKit
import SwiftUI

/// The strip's forms, tallest first; the first that fits under the pinned cards is drawn (#6961 Design).
enum MarkStripForm { case tall, compact, oneRow }

/// The strip after a mark (#6854): Agree, Disagree, Question, Undo and Close. It floats over the pane, so nothing
/// under a thumb moves, and it stays until the listener picks, closes, marks again, records, or changes item.
struct MarkStripSlot: View {
    @ObservedObject var center: MarkCenter
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The form on screen now, before it is held.
    @State private var shownForm: MarkStripForm?
    /// Room below for a band the strip must not cover.
    var lift: CGFloat = 0
    /// The height of the cards pinned at the top of the pane. The strip is offered the room under them and takes the
    /// form that fits there; where none does it rises over them, drawn on top, so Undo and Close stay in reach
    /// (#6961). The cards themselves never move.
    var below: CGFloat = 0
    /// The pane on screen and whether the phone is on its side: a change chooses the form again.
    var layout = ""

    var body: some View {
        VStack(spacing: 0) {
            if let mark = center.strip, mark.itemId == model.snapshot.itemId, !model.snapshot.isRecording,
               model.writtenMarginDraft == nil {
                fittedStrip(mark)
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .bottom)
        .padding(.top, below)
        // The player's questions are presented here: mounted on every pane (Now, Timeline and Margins rows open them).
        .modifier(MarkQuestionsCover(center: center, fromPlayer: true))
        // Opening the player takes the words off the Lock Screen card: the choice is here now.
        .onAppear { if MarkLockScreenCard.mark != nil { model.showOnMarkCard(nil) } }
        .onChange(of: model.snapshot.itemId) {
            center.strip = nil
        }
        .onChange(of: model.snapshot.isRecording) { _, recording in if recording { center.strip = nil } }
        .onChange(of: model.writtenMarginDraft != nil) { _, writing in if writing { center.strip = nil } }
    }

    /// The first form that fits, then that form alone. It is held a moment after it appears, not at once: after a turn
    /// or a pane switch the cards' height settles a frame or two late.
    private func fittedStrip(_ mark: Interjection) -> some View {
        let key = "\(mark.id)|\(layout)"
        let held = center.heldStripForm.flatMap { $0.key == key ? $0.form : nil }
        // Each form keeps its place in the list, so holding one doesn't rebuild its buttons.
        return ViewThatFits(in: .vertical) {
            if held == nil || held == .tall {
                twoRows(mark, height: 64, compact: false).onAppear { shownForm = .tall }
            }
            if held == nil || held == .compact {
                twoRows(mark, height: 44, compact: true).onAppear { shownForm = .compact }
            }
            if held == nil || held == .oneRow {
                oneRow(mark).onAppear { shownForm = .oneRow }
            }
        }
        .id(key)
        .task(id: key) {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let shownForm else { return }
            center.heldStripForm = .init(key: key, form: shownForm)
        }
    }

    private func twoRows(_ mark: Interjection, height: CGFloat, compact: Bool) -> some View {
        chrome(VStack(spacing: 8) {
            HStack(spacing: 4) {
                Label("Marked \(MarkText.place(mark))", systemImage: "bookmark.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button { model.deleteMark(mark) } label: {
                    Text("Undo").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("playback.mark.undo")
                Button { center.strip = nil } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("playback.mark.close")
            }
            choices(stacked: !compact && dynamicTypeSize.isAccessibilitySize, height: height, compact: compact)
        }
        .padding(12))
        .padding(.bottom, 8 + lift)
    }

    /// Where two rows don't fit: the same five buttons in one, each with its words. The place is left to VoiceOver.
    private func oneRow(_ mark: Interjection) -> some View {
        chrome(HStack(spacing: 4) {
            ForEach(MarkStance.allCases, id: \.self) { stance in
                rowButton(stance.title, systemImage: MarkText.glyph(stance), filled: true) {
                    model.chooseStanceOnStrip(stance)
                }
                .accessibilityIdentifier("playback.mark.\(stance.rawValue).button")
            }
            rowButton("Undo", systemImage: "arrow.uturn.backward", filled: false) { model.deleteMark(mark) }
                .accessibilityIdentifier("playback.mark.undo")
            Button { center.strip = nil } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel("Close")
            .accessibilityShowsLargeContentViewer { Label("Close", systemImage: "xmark") }
            .accessibilityIdentifier("playback.mark.close")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4), label: "Marked \(MarkText.place(mark))")
        .padding(.bottom, 4 + lift)
    }

    private func rowButton(_ title: String, systemImage: String, filled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 20)).frame(height: 22)
                Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(filled ? AnyShapeStyle(TintShapeStyle().opacity(0.15)) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: systemImage) }
    }

    /// `label` names the strip for VoiceOver where its place isn't drawn.
    private func chrome(_ content: some View, label: String = "") -> some View {
        content
            // It floats over the pane, so it stops growing before its words break (the largest sizes cut them to a letter).
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 6, y: 2)
            .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 30 { center.strip = nil } })
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityIdentifier("playback.mark.strip")
            .padding(.horizontal, 12)
    }

    @ViewBuilder
    private func choices(stacked: Bool, height: CGFloat, compact: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            ForEach(MarkStance.allCases, id: \.self) { stance in
                Button { model.chooseStanceOnStrip(stance) } label: {
                    let inner = compact ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
                    inner {
                        Image(systemName: MarkText.glyph(stance))
                        Text(stance.title).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity, minHeight: height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .accessibilityShowsLargeContentViewer()
                .accessibilityIdentifier("playback.mark.\(stance.rawValue).button")
            }
        }
    }
}

/// Design B: scrolling the pane closes the strip, and what floats under it hides while it is up, keeping its place.
private struct ClosesMarkStripOnScroll: ViewModifier {
    @EnvironmentObject private var model: Gate1AppModel

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { _, phase in
            if phase == .interacting, model.markCenter.strip != nil { model.markCenter.strip = nil }
        }
    }
}

private struct HiddenUnderMarkStrip: ViewModifier {
    @ObservedObject var center: MarkCenter

    func body(content: Content) -> some View {
        content.opacity(center.strip == nil ? 1 : 0).allowsHitTesting(center.strip == nil)
            .accessibilityHidden(center.strip != nil)
    }
}

extension View {
    func closesMarkStripOnScroll() -> some View { modifier(ClosesMarkStripOnScroll()) }
    func hiddenUnderMarkStrip(_ center: MarkCenter) -> some View { modifier(HiddenUnderMarkStrip(center: center)) }
}
