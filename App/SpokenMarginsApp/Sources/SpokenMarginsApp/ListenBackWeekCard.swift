import SessionKit
import SwiftUI

/// Works out the "Your week" card for the screen that holds it: when the screen appears and when the Margins change.
///
/// Hung on the Margins tab's scroll view, never on the card's own row. The tab's rows sit in a `LazyVStack`, and a lazy
/// stack never makes a 0 pt row appear, so watchers on the hidden card, first on a `Group` around it and then (#6256) on an
/// empty 0 pt first row, never ran: the card stayed hidden for real Margins (Test Desk proof on aba10ad) and in
/// `ListenBackWeekCardAppearTests` on main-t3 (#6258). A modifier, not the screen's body, so the screen's `.equatable()`
/// redraw rule is kept: only this observes the model.
struct ListenBackWeekRefresh: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    let week: ListenBackWeek

    func body(content: Content) -> some View {
        content
            .onAppear { week.refresh(model: model) }
            .onChange(of: model.marginRows.count) { _, _ in week.refresh(model: model) }
            // Hiding a sender changes no own Margin, so the card watches friends' Margins too (audit on 2e6bc4c).
            .onChange(of: model.sharedMarginRows.map(ListenBackWeek.friendKey)) { _, _ in week.refresh(model: model) }
    }
}

/// "Listen back · Your week" (#5630): the first row of the Margins tab, above the search field, once the listener has 3
/// or more Margins on 2 or more days in the last week. ▶ plays a short episode of the week's standout Margins in the
/// ordinary Now Playing. Every state keeps the covers and one line, so the card's height never changes.
struct ListenBackWeekCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var week: ListenBackWeek
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var risen = false

    init(week: ListenBackWeek = .shared) {
        self.week = week
    }

    var body: some View {
        // No watchers here: the card is drawn only once `refresh` has made it, and while hidden this view is 0 pt, which a
        // lazy stack never makes appear. The screen that holds the card runs `refresh` (`ListenBackWeekRefresh`, #6258).
        if week.card != .hidden {
            card
                .padding(.bottom, 12)
                .opacity(risen || reduceMotion ? 1 : 0)
                .offset(y: risen || reduceMotion ? 0 : 8)
                .onAppear {
                    guard !risen else { return }
                    withMotion(.easeOut(duration: 0.45)) { risen = true }
                }
                .task { await itemArtwork.loadIfNeeded() } // the covers' pictures, when the Library hasn't read them yet
        }
    }

    private var card: some View {
        let stacked = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 12) {
            if stacked {
                words
                trailing(fullWidth: true)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    covers
                    words
                    Spacer(minLength: 0)
                    trailing(fullWidth: false)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.border, lineWidth: 0.75))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture { tapBody() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("margins.listenBack.card")
    }

    /// The week's first three sources, stacked: each one's artwork, as its Library row draws it, or the Library's
    /// soft-green kind tile where it has none (Design; audit on 2e6bc4c, finding 7).
    private var covers: some View {
        let ids = week.coverItemIds
        return ZStack(alignment: .leading) {
            ForEach(Array(ids.enumerated()), id: \.offset) { index, id in
                cover(itemId: id)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppColors.panel, lineWidth: 1.5))
                    .offset(x: CGFloat(index) * 11)
                    .zIndex(Double(-index))
            }
        }
        .frame(width: 40 + CGFloat(max(0, ids.count - 1)) * 11, height: 40, alignment: .leading)
        .opacity(isFailed ? 0.5 : 1)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cover(itemId: String) -> some View {
        let kind = model.libraryItems.first { $0.id == itemId }?.mediaType ?? "text"
        let tile = RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(AppColors.softGreen)
            .overlay(Image(systemName: Self.symbol(forMediaType: kind)).font(.body).foregroundStyle(AppColors.evergreen))
        if let url = itemArtwork.url(forItem: itemId, includingSiteIcon: true) {
            ArtworkThumbnail(url: url, fallback: AnyView(tile))
        } else {
            tile
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("LISTEN BACK")
                .font(.caption.weight(.bold))
                .tracking(1.15)
                .foregroundStyle(AppColors.evergreen)
            Text("Your week")
                .font(.system(.title3, design: .serif).weight(.bold))
                .foregroundStyle(AppColors.text)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            line
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var line: some View {
        switch week.card {
        case .ready(let chosen, let total, _, _):
            Text(chosen == total ? "\(chosen) Margins" : "\(chosen) of \(total) Margins").lineText
        case .preparing:
            VStack(alignment: .leading, spacing: 4) {
                Text("Getting it ready…").lineText
                ProgressView().progressViewStyle(.linear).tint(AppColors.evergreen).frame(maxWidth: 160).scaleEffect(y: 0.67)
            }
        case .playing(let number, let count, let left):
            HStack(spacing: 6) {
                Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                    .foregroundStyle(AppColors.evergreen).accessibilityHidden(true)
                Text("Margin \(number) of \(count) · \(left) min left").lineText
            }
        case .paused(let number, let count):
            Text("Paused · Margin \(number) of \(count)").lineText
        case .heard(let weekday, let count):
            Text("Heard \(weekday) · \(count) Margins").lineText
        case .failed(let reason):
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(AppColors.dangerText).accessibilityHidden(true)
                Text(reason).lineText
            }
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder private func trailing(fullWidth: Bool) -> some View {
        switch week.card {
        case .ready(_, _, _, let minutes):
            capsule(fullWidth ? "▶ Play · \(minutes) min" : "▶ \(minutes) min", fullWidth: fullWidth) { week.play(model: model) }
        case .preparing:
            // Only after ▶ was tapped before the episode was ready (Design's card states).
            Button { week.stopPreparing(model: model) } label: {
                Text("Stop")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.evergreen)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(AppColors.softGreen, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("margins.listenBack.stop")
        case .playing:
            EmptyView() // the mini-player has pause
        case .paused:
            capsule("▶ Resume", fullWidth: fullWidth) { week.play(model: model) }
        case .heard:
            textButton("Play again", identifier: "margins.listenBack.playAgain")
        case .failed:
            textButton("Try again", identifier: "margins.listenBack.tryAgain")
        case .hidden:
            EmptyView()
        }
    }

    private func textButton(_ title: String, identifier: String) -> some View {
        Button { week.play(model: model) } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func capsule(_ title: String, fullWidth: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
                .background(AppColors.primaryAction, in: fullWidth
                    ? AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous)) : AnyShape(Capsule()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("margins.listenBack.play")
    }

    private var isFailed: Bool {
        if case .failed = week.card { return true }
        return false
    }

    /// The card body opens Now Playing while the week plays or is paused; otherwise it does what the button does.
    private func tapBody() {
        switch week.card {
        case .playing, .paused:
            if week.isWeek(itemId: model.snapshot.itemId) { model.screen = .playback } else { week.play(model: model) }
        case .ready, .heard, .failed:
            week.play(model: model)
        case .preparing, .hidden:
            break
        }
    }

    private var accessibilityText: String {
        switch week.card {
        case .ready(let chosen, let total, let sources, let minutes):
            let margins = chosen == total ? "\(chosen) of your Margins this week" : "\(chosen) of your \(total) Margins this week"
            let from = sources == 1 ? "1 episode or article" : "\(sources) episodes and articles"
            return "Listen back to your week. \(margins), from \(from). About \(minutes) minutes."
        case .preparing: return "Listen back to your week. Getting it ready."
        case .playing(let number, let count, let left): return "Your week is playing. Margin \(number) of \(count), \(left) minutes left."
        case .paused(let number, let count): return "Your week is paused at Margin \(number) of \(count). Resume."
        case .heard(let weekday, let count): return "Your week, heard \(weekday). \(count) Margins. Play again."
        case .failed(let reason): return "Your week couldn't be made. \(reason). Try again."
        case .hidden: return ""
        }
    }

    static func symbol(forMediaType mediaType: String) -> String {
        switch mediaType.lowercased() {
        case "podcast", "audiobook": "waveform"
        case "pdf": "doc.richtext"
        case "spoken_note": "mic.fill"
        default: "doc.text"
        }
    }
}

private extension Text {
    var lineText: some View {
        font(.footnote).foregroundStyle(AppColors.secondaryText).fixedSize(horizontal: false, vertical: true)
    }
}
