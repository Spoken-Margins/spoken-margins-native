import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

// `ShareLinkRepairLookup` exists only in a build with share-link creation (#6042), so this file does too.
#if SM_SHARE_LINK_CREATION

/// The app's side of "Check the feed again" on the share screen (#6109): reads the shared item off the main actor,
/// fetches its own feed once (the bounded fetcher a pasted feed uses), and takes the feed block off through the engine,
/// so the item the engine holds, which may be playing, takes it too. The words and the decision are SessionKit's
/// (`ShareLinkRepair`, `PublisherBlockRecheck`).
@MainActor
enum ShareLinkFeedRecheck {
    static func lookup(model: Gate1AppModel, itemChanged: @escaping () -> Void) -> ShareLinkRepairLookup {
        ShareLinkRepairLookup(
            cause: { [weak model] itemId in
                guard let model, let item = await loadItem(itemId, model: model) else { return nil }
                return ShareLinkRepairLookup.Found(cause: ShareLinkRepair.cause(of: item), canCheckFeed: feedURL(of: item) != nil)
            },
            checkFeed: { [weak model] itemId in
                guard let model else { return .couldNotReach }
                return await check(itemId, model: model, itemChanged: itemChanged)
            }
        )
    }

    /// `itemChanged` runs as soon as the lift is saved, whatever the screen shows by then: the sender may have made a
    /// link or gone back to the list while the feed was read, and a packet made before the lift must still be made
    /// again, or every later link from this sheet carries no audio (audit on #6642).
    private static func check(
        _ itemId: String,
        model: Gate1AppModel,
        itemChanged: @escaping () -> Void
    ) async -> ShareLinkRepair.Result {
        guard let item = await loadItem(itemId, model: model), let feed = feedURL(of: item) else { return .couldNotReach }
        let parsed: ParsedFeed
        do {
            parsed = try await SharedEpisodeFeedFetcher.fetch(feed)
        } catch {
            return .couldNotReach
        }
        let repair = PublisherBlockRecheck.repair(item, with: parsed)
        guard repair.item.publisherBlocked != item.publisherBlocked else { return repair.result }
        // No engine, no save: never say "fixed" or rebuild the packet for a lift that was not written.
        guard let engine = model.engine else { return .couldNotReach }
        do {
            try engine.liftPublisherBlock(itemId: itemId)
            itemChanged()
            if let store = try? model.requireStore() {
                // The followed show's stored entries for this episode take the lift too, or adding it again from the
                // show's list before the next refresh puts the block back (audit on #6649).
                let lifted = repair.item
                let entriesLifted = (try? await StoreReader(store).read { try PublisherBlockRecheck.liftStoredEntries(for: lifted, in: $0) }) ?? 0
                // The show's list on screen hands its own copy of an entry to an add, so it is read again.
                if entriesLifted > 0 { await model.reloadFollowedSourceEntries() }
                _ = try? await model.reloadLibraryRowsOffMain(store: store)
            }
        } catch {
            return .couldNotReach
        }
        model.diagnostics["shareLinkFeedRecheck:\(itemId)"] = "\(repair.result)"
        return repair.result
    }

    private static func loadItem(_ itemId: String, model: Gate1AppModel) async -> Item? {
        guard let store = try? model.requireStore() else { return nil }
        return try? await StoreReader(store).read { try $0.loadItem(id: itemId) }
    }

    /// The item's own feed, the one its block came from: a web address only.
    private static func feedURL(of item: Item) -> URL? {
        guard let text = item.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// A made link whose play check says the show hides the episode, for the Test Desk with no share server (#6109, PR
/// #6690). Launched with `-SMSeedBlockedShareLink` (no `--ui-testing` needed, so it works on any test Library with a
/// Margin to share): the sender screen offers Share link without asking the server, a Share link tap makes a link on
/// an `.invalid` host and uploads nothing, its play check says the episode won't play at once, the cause is "The show
/// hides this episode from podcast apps." with Check the feed again, and that read takes `feedReadSeconds` and then
/// says "Still hidden by the show." Nothing reaches the network. Debug builds only; Release answers "off".
@MainActor
enum ShareLinkUITestSeed {
    /// Long enough to tap Share link or Send as a file while the read runs, and to take the looks at each text size.
    nonisolated static let feedReadSeconds = 30

    #if DEBUG
    static var isOn: Bool { CommandLine.arguments.contains("-SMSeedBlockedShareLink") }
    #else
    static var isOn: Bool { false }
    #endif

    /// A fresh link for each Share link tap, so each one gets its own line, as a real link does.
    static func madeLink() -> URL? {
        guard isOn else { return nil }
        return URL(string: "https://seeded-link.invalid/l/\(UUID().uuidString.lowercased())")
    }

    /// The cause and the slow feed read, in place of the item's own.
    static func repairLookup() -> ShareLinkRepairLookup? {
        guard isOn else { return nil }
        return ShareLinkRepairLookup(
            cause: { _ in ShareLinkRepairLookup.Found(cause: .showHidesEpisode, canCheckFeed: true) },
            checkFeed: { _ in
                try? await Task.sleep(for: .seconds(feedReadSeconds))
                return .stillHidden
            }
        )
    }
}

#endif
