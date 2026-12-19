import SwiftUI
import SessionKit

/// One pack's taster (#6005): a real free article from the pack's own source that opens at its best passage. The
/// source's artwork, the article's title (the row's loudest line; the pack's name stays the card's one serif title),
/// the one-line AI note, then "N min · <source>", counted from the passage. A round ▶ plays it; at accessibility sizes
/// it becomes a labelled Listen capsule under the text. No cream box: cream appears once, on the playing screen.
/// VoiceOver reads the row as one element with the action Listen.
struct CatalogTasterRow: View, Equatable {
    let listing: CatalogTasterListing
    let state: CatalogGuidedListenState?
    let isOffline: Bool
    /// Another taster or a Listen is starting.
    let isWaiting: Bool
    /// `catalog.taster.<packId>` in the drawer, `firstRun.article.taster.<packId>` on first run's article sheet.
    let identifier: String
    let play: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.listing == rhs.listing && lhs.state == rhs.state && lhs.isOffline == rhs.isOffline
            && lhs.isWaiting == rhs.isWaiting && lhs.identifier == rhs.identifier
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var taster: SourceCatalogTaster { listing.taster }
    private var isDisabled: Bool { isOffline || (isWaiting && state != .starting) }
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArtworkThumbnail(url: listing.source?.artworkURL.flatMap(URL.init(string:)))
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(taster.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .lineLimit(isAccessibilitySize ? 4 : 2)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    CatalogAITag()
                    Text(taster.note)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .lineLimit(isAccessibilitySize ? nil : 2)
                }
                HStack(spacing: 0) {
                    // The duration never wraps; the source's name gives way first.
                    Text(CatalogTasterWords.minutes(listing.minutesFromStop)).fixedSize()
                    Text(" · \(taster.source)").lineLimit(1).truncationMode(.tail)
                }
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                if let line = statusLine {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(AppColors.warningText)
                        .lineLimit(2)
                }
                if isAccessibilitySize {
                    listenCapsule.padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !isAccessibilitySize {
                roundPlay
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CatalogTasterWords.accessibilityLabel(listing))
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !isDisabled, state != .starting { play() } }
        .accessibilityAction(named: "Listen") { if !isDisabled, state != .starting { play() } }
        .accessibilityIdentifier(identifier)
    }

    private var statusLine: String? {
        if isOffline { return CatalogGuidedListenState.offlineLine }
        if case .failed(let message) = state { return message }
        return nil
    }

    private var accessibilityValue: String {
        if state == .starting { return "Starting \(taster.title)" }
        return statusLine ?? ""
    }

    @ViewBuilder
    private var roundPlay: some View {
        if state == .starting {
            ProgressView().frame(width: TapTarget.minimum, height: TapTarget.minimum)
        } else {
            Button(action: play) {
                Image(systemName: "play.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(AppColors.softGreen))
                    .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.45 : 1)
        }
    }

    @ViewBuilder
    private var listenCapsule: some View {
        if state == .starting {
            ProgressView().frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
        } else {
            Button(action: play) {
                Label("Listen", systemImage: "play.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(GuidedListenButtonStyle())
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.45 : 1)
        }
    }
}

/// The small "AI" tag before a note an AI wrote: `ochreText` on an outline, never a fill.
struct CatalogAITag: View {
    var body: some View {
        Text("AI")
            .font(.caption2.weight(.bold))
            .foregroundStyle(AppColors.ochreText)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(AppColors.ochreText, lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

/// The taster row's words (#6005).
enum CatalogTasterWords {
    static let sectionTitle = "Or hear a good part"

    /// "10 min", with a no-break space so it never wraps.
    static func minutes(_ count: Int) -> String { "\(count)\u{00A0}min" }

    /// "Incentives are for losers, Experimental History. AI note: …. 10 minutes from the good part."
    static func accessibilityLabel(_ listing: CatalogTasterListing) -> String {
        let taster = listing.taster
        let minutes = listing.minutesFromStop
        let note = taster.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteSentence = note.hasSuffix(".") || note.hasSuffix("?") || note.hasSuffix("!") ? note : note + "."
        return "\(taster.title), \(taster.source). AI note: \(noteSentence) \(minutes) \(minutes == 1 ? "minute" : "minutes") from the good part."
    }
}
