import SessionKit
import SwiftUI

/// "A good part next" (#6490): at the end of a friend's item, once nothing is left to share back and none of the
/// friend's Margins is left unheard, the Margins pill's last shape opens one or two of the catalog's tasters (#6005).
/// The pick is SessionKit's `FriendEndTasters.pick`; the web arrival uses the same rule.
@MainActor
enum FriendEndTasterOffer {
    /// The tasters to offer at the end of the item playing now: none unless it is a friend's (it has a friend's Margins
    /// layer), none offline, none from a catalog without tasters, never one already in the Library, never the item's
    /// own site.
    static func listings(model: Gate1AppModel, drawer: CatalogDrawerModel) -> [CatalogTasterListing] {
        // At the end first: the pill draws on every playback tick, and only the end needs the rest.
        guard QuietListen.reachedEnd(progressPercent: model.snapshot.currentPlaybackProgressPercent),
              let itemId = model.snapshot.itemId, !model.connectivity.isOffline,
              // A friend's item: a live layer a friend sent, whether or not the listener answered any. Stop layers (every
              // taster's own, "Find the good parts") and removed layers are no friend's (`FriendEndTasters.isFriendItem`).
              FriendEndTasters.isFriendItem(itemId, layers: model.sharedMarginRows.map(\.layer)) else { return [] }
        let all = drawer.tasterListings
        guard !all.isEmpty else { return [] }
        return FriendEndTasters.pick(
            from: all, itemId: itemId, item: model.libraryItems.first(where: { $0.id == itemId })?.addresses,
            library: model.libraryItems.map(\.addresses))
    }
}

/// The pill's sheet: the tasters as first run's article sheet draws them (`CatalogTasterRow`). ▶ adds the article with
/// its one stop, the sheet closes, and the article opens at its passage once it has closed.
struct FriendEndTasterSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let listings: [CatalogTasterListing]
    /// The taster added, set before the sheet closes; the pill starts it once the sheet is gone.
    @Binding var added: (itemId: String, listing: CatalogTasterListing)?
    @State private var starting: String?
    @State private var failures: [String: String] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(FriendEndTasters.title)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(Array(listings.enumerated()), id: \.element.id) { index, listing in
                        if index > 0 { Divider().padding(.leading, 80) }
                        CatalogTasterRow(
                            listing: listing,
                            state: state(for: listing),
                            isOffline: model.connectivity.isOffline,
                            isWaiting: starting != nil,
                            identifier: "playback.friendEndTaster.\(listing.id)"
                        ) { play(listing) }
                        .padding(.horizontal, 12)
                    }
                }
                .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
                // #6008: the four pictures, for a friend who wants to know what the app is for.
                Button {
                    dismiss()
                    FirstRunReplayRequest.shared.request += 1
                } label: {
                    Text(FirstRunReplayRequest.title).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.evergreen)
                .accessibilityIdentifier("playback.friendEndTasters.seeWhatItDoes")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .background(AppColors.background)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("playback.friendEndTasters")
    }

    private func state(for listing: CatalogTasterListing) -> CatalogGuidedListenState? {
        if starting == listing.id { return .starting }
        if let message = failures[listing.id] { return .failed(message) }
        return nil
    }

    private func play(_ listing: CatalogTasterListing) {
        guard starting == nil else { return }
        failures[listing.id] = nil
        starting = listing.id
        Task { @MainActor in
            do {
                let itemId = try await model.addTaster(listing)
                model.hangTelemetry.labels.scoped("friendEnd.taster") {
                    starting = nil
                    added = (itemId, listing)
                    dismiss()
                }
            } catch {
                model.hangTelemetry.labels.scoped("friendEnd.taster") {
                    starting = nil
                    failures[listing.id] = (error as? SourceLinkNotPlayableError)?.message ?? ListenerErrorText.message(for: error)
                }
            }
        }
    }
}

extension EnvironmentValues {
    /// The catalog drawer for views that tests also host without it (the Margins pill over the player's panes, #6490):
    /// nil there, and the end of a friend's item offers no taster. The app root sets it beside the environment object.
    @Entry var catalogDrawerIfPresent: CatalogDrawerModel?
}
