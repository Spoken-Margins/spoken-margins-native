import SessionKit
import SwiftUI

/// One unanswered mark in a list (#6854). Tapping it asks what the listener meant.
struct MarkRowView: View {
    @EnvironmentObject private var model: Gate1AppModel
    let mark: Interjection
    /// False on the Margins tab, which the player covers: only one of the two presents the questions.
    var fromPlayer = true

    var body: some View {
        Button { model.openQuestions([mark], countsAsRound: false, fromPlayer: fromPlayer) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label("\(MarkText.name(mark.mark?.stance)) · \(MarkText.place(mark))", systemImage: MarkText.glyph(mark.mark?.stance))
                    .font(.caption.weight(.semibold))
                Text(MarkText.line(mark))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            // The player paints its own dark green in both appearances, so `.primary` there is black on it.
            .foregroundStyle(fromPlayer ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
        .contextMenu { MarkActions(mark: mark, fromPlayer: fromPlayer) }
        .accessibilityActions { MarkActions(mark: mark, fromPlayer: fromPlayer) }
        .accessibilityIdentifier("marks.row")
    }
}

/// A mark's menu, the same wherever a mark is listed.
struct MarkActions: View {
    @EnvironmentObject private var model: Gate1AppModel
    let mark: Interjection
    let fromPlayer: Bool

    var body: some View {
        Button("Play from here") { model.playFromMark(mark) }
        Button("Say what you meant") { model.openQuestions([mark], countsAsRound: false, fromPlayer: fromPlayer) }
        Menu("Change to…") {
            ForEach(MarkStance.allCases, id: \.self) { stance in
                if stance != mark.mark?.stance {
                    Button(stance.title) { model.setStance(stance, for: mark) }
                }
            }
            if mark.mark?.stance != nil { Button("Just a mark") { model.setStance(nil, for: mark) } }
        }
        Button("Delete", role: .destructive) { model.deleteMark(mark) }
    }
}

/// The open item's marks, at the top of the player's Margins pane.
struct ItemMarksSection: View {
    @ObservedObject var center: MarkCenter
    @EnvironmentObject private var model: Gate1AppModel
    let itemId: String
    /// The pane has no Margins. Its empty outline shows only when there are no marks either.
    var showsEmptyOutline = false

    var body: some View {
        let marks = center.unanswered.filter { $0.itemId == itemId }
            .sorted { ($0.anchor.mediaTimeMs ?? $0.anchor.startChar) < ($1.anchor.mediaTimeMs ?? $1.anchor.startChar) }
        VStack(alignment: .leading, spacing: 10) {
            if showsEmptyOutline, marks.isEmpty { MarginsEmptyOutline() }
            ForEach(marks, id: \.id) { MarkRowView(mark: $0) }
        }
        .onAppear { model.refreshMarks() }
    }
}

/// The marks near the playhead, under Nearby Margins.
struct NearbyMarks: View {
    static let reachMs = 120_000
    static let reachPercent = 5
    static let limit = 2

    @ObservedObject var center: MarkCenter
    let itemId: String
    /// nil for an item with no recording's clock, such as an article read aloud: its marks are near by how far in.
    let playheadMs: Int?
    let percent: Int

    var body: some View {
        let near = center.unanswered
            .compactMap { mark -> (mark: Interjection, away: Int)? in
                guard mark.itemId == itemId else { return nil }
                if let playheadMs, let ms = mark.anchor.mediaTimeMs {
                    let away = abs(ms - playheadMs)
                    return away <= Self.reachMs ? (mark, away) : nil
                }
                let away = abs(mark.roughPercent - percent)
                return playheadMs == nil && away <= Self.reachPercent ? (mark, away) : nil
            }
            .sorted { $0.away < $1.away }
            .map(\.mark)
        ForEach(near.prefix(Self.limit), id: \.id) { MarkRowView(mark: $0) }
    }
}

/// Every unanswered mark, at the end of the Margins tab's own list.
struct AllMarksSection: View {
    @ObservedObject var center: MarkCenter

    var body: some View {
        if !center.unanswered.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Marks").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(center.unanswered.reversed(), id: \.id) { mark in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(center.titles[mark.itemId] ?? "").font(.caption).foregroundStyle(AppColors.secondaryText)
                        MarkRowView(mark: mark, fromPlayer: false)
                    }
                }
            }
            .padding(.top, 20)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("margins.marks.list")
        }
    }
}

/// "What did you mean?" above Your week in the Margins tab. What it offers is decided when the tab first draws and
/// held until the listener leaves or ends a round, so the row never pushes the week's Play button (#6478).
struct MarkRoundCard: View {
    @ObservedObject var center: MarkCenter
    @EnvironmentObject private var model: Gate1AppModel
    let offered: [Interjection]

    private var countLine: String {
        let weekAgo = Date().addingTimeInterval(-MarkRound.gap)
        let when = offered.contains { $0.createdAt > weekAgo } ? "from this week" : "from earlier"
        return "\(offered.count == 1 ? "1 mark" : "\(offered.count) marks") \(when)"
    }

    var body: some View {
        if !offered.isEmpty {
            Button { model.openQuestions(offered, countsAsRound: true, fromPlayer: false) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("What did you mean?").font(.headline)
                        Text(countLine).font(.subheadline)
                    }
                    Spacer()
                    ForEach(Array(Set(offered.map { MarkText.glyph($0.mark?.stance) })).sorted(), id: \.self) {
                        Image(systemName: $0).accessibilityHidden(true)
                    }
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                .padding(14)
                .foregroundStyle(AppColors.interjectText)
                .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)
            .accessibilityIdentifier("margins.marks.row")
        }
    }
}

/// Holds the round offered on one visit to the Margins tab, and presents the questions.
struct MarkRoundHost: ViewModifier {
    @ObservedObject var center: MarkCenter
    let model: Gate1AppModel
    @Binding var offered: [Interjection]
    @State private var decided = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                decided = false
                decide()
                model.refreshMarks()
            }
            .onChange(of: center.askable) { _, marks in
                guard decided else { return }
                offered = offered.compactMap { kept in marks.first { $0.id == kept.id && $0.mark?.leftAt == nil } }
            }
            .onChange(of: center.round == nil) { _, closed in
                guard closed, decided else { return }
                let still = Set(center.offeredRound.map(\.id)) // none, once the round is finished
                offered = offered.filter { still.contains($0.id) }
            }
    }

    /// Once per visit, on the first draw: marks not read by then wait for the next visit, so no row arrives late and
    /// pushes Play (#6478).
    private func decide() {
        guard !decided else { return }
        decided = true
        offered = center.loaded ? center.offeredRound : []
    }
}

/// Presents the questions from whichever screen asked for them.
struct MarkQuestionsCover: ViewModifier {
    @ObservedObject var center: MarkCenter
    let fromPlayer: Bool
    /// False where another view on screen already presents for this side.
    var enabled = true

    func body(content: Content) -> some View {
        content.trackedFullScreenCover(item: Binding(
            get: { enabled && center.round?.fromPlayer == fromPlayer ? center.round : nil },
            set: { if $0 == nil, enabled { center.round = nil } }
        )) { round in
            MarkQuestionsScreen(center: center, round: round, close: { center.round = nil }).id(round.id)
        }
    }
}
