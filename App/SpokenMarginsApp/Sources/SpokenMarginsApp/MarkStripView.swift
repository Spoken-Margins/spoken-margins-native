import SessionKit
import SwiftUI

/// The strip after a mark (#6854): Agree, Disagree, Question, Undo and Close. It floats over the pane, so nothing
/// under a thumb moves, and it stays until the listener picks, closes, marks again, records, or changes item.
struct MarkStripSlot: View {
    @ObservedObject var center: MarkCenter
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Room below for a band the strip must not cover.
    var lift: CGFloat = 0
    /// The height of the cards pinned at the top of the pane. The strip is offered the room under them, so it takes its
    /// compact form there; where that is still too little it rises over them, drawn on top, so Undo and Close stay in
    /// reach (#6961). The cards themselves never move.
    var below: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if let mark = center.strip, mark.itemId == model.snapshot.itemId, !model.snapshot.isRecording,
               model.writtenMarginDraft == nil {
                strip(mark)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8 + lift)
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

    private func strip(_ mark: Interjection) -> some View {
        VStack(spacing: 8) {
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
            ViewThatFits(in: .vertical) {
                choices(stacked: dynamicTypeSize.isAccessibilitySize, height: 64, compact: false)
                choices(stacked: false, height: 44, compact: true)
            }
        }
        // It floats over the pane, so it stops growing before its words break (the largest sizes cut them to a letter).
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 6, y: 2)
        .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 30 { center.strip = nil } })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.mark.strip")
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
