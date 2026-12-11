import SwiftUI
import SessionKit

/// What the share drains tell the first-run arrival (#5626). The model holds it weakly (`firstRunArrivalSink`).
@MainActor
protocol FirstRunArrivalSink: AnyObject {
    /// True from launch until the pick is spent, while the pick may be owed: what arrives is the pick's to show.
    var isClaiming: Bool { get }
    func arrivalListed(_ ids: [String])
    func arrivalReading(_ id: String, host: String?, title: String?)
    func arrivalAdded(_ id: String, itemId: String)
    func arrivalWaiting(_ id: String)
    func arrivalFailed(_ id: String, reason: String)
    func arrivalEndPass(listed: [String], settled: Set<String>)
    /// True when the banner is the claim's: dropped if the arrival shows what it is about, else held until the
    /// claim ends. `ids` are item ids or handoff ids; empty means "about nothing the card shows".
    func holdsBanner(about ids: [String], post: @escaping @MainActor () -> Void) -> Bool
}

/// #5626: a page (or PDF, or recording) shared to Spoken Margins before its first launch is offered on the pick
/// screen as "You sent this" with one Play, instead of a banner over the pick.
///
/// The claim starts provisionally at launch when the pick hasn't been seen, because the share drain can finish before
/// the Library read decides whether the pick is owed (`decideLaunch`). Owed: the claim holds until the pick is spent
/// (sound, Skip, a friend's item) or withdrawn (a friend's file). Not owed: everything held is posted at once, and a
/// kill before an earlier arrival was answered gets its one "Added … Play now" banner.
@MainActor
final class FirstRunArrivalFeed: ObservableObject, FirstRunArrivalSink {
    /// The items a claim held, kept so a kill before the listener chose still says they came, once, next launch.
    static let heldItemIdsKey = "firstRun.heldArrivalItemIds"

    enum Claim: Equatable { case undecided, claiming, off }

    @Published private(set) var arrival = FirstRunArrival()
    /// "Pick something else" was tapped: the four tiles show instead, until something new arrives.
    @Published private(set) var tilesAsked = false
    @Published private(set) var claim: Claim

    private let defaults: UserDefaults
    private var heldBanners: [(ids: [String], post: @MainActor () -> Void)] = []
    private var knownIds = Set<String>()

    init(defaults: UserDefaults = .standard, pickSeen: Bool) {
        self.defaults = defaults
        claim = pickSeen ? .off : .undecided
    }

    var isClaiming: Bool { claim != .off }

    /// What the pick screen shows in place of its question and tiles; nil for the plain pick.
    func shown(accessibilitySize: Bool) -> FirstRunArrival.Shown? {
        guard claim == .claiming, !tilesAsked else { return nil }
        return arrival.shown(accessibilitySize: accessibilitySize)
    }

    /// The launch's Library read is in: whether this launch owes the pick. `postHeld` posts today's banner for items
    /// an earlier claim held when the app was killed before a choice.
    func decideLaunch(pickOwed: Bool, existingItemIds: Set<String>, postHeld: ([String]) -> Void) {
        let kept = (defaults.stringArray(forKey: Self.heldItemIdsKey) ?? []).filter(existingItemIds.contains)
        if pickOwed {
            guard claim != .off else { return }
            claim = .claiming
            return
        }
        defaults.removeObject(forKey: Self.heldItemIdsKey)
        if !kept.isEmpty { postHeld(kept) }
        end(postingShown: true)
    }

    /// The pick was spent by sound, Skip or a friend's item: banners about what the card showed are dropped.
    func pickSpent() { end(postingShown: false) }

    /// A friend's file made the pick give way: the arrival's items get today's banners too.
    func pickWithdrawn() { end(postingShown: true) }

    func showPickTiles() { tilesAsked = true }

    // MARK: FirstRunArrivalSink

    func arrivalListed(_ ids: [String]) {
        guard isClaiming, !ids.isEmpty else { return }
        noteNew(ids)
        arrival.listed(ids)
    }

    func arrivalReading(_ id: String, host: String?, title: String?) {
        guard isClaiming else { return }
        arrival.reading(id, host: host, title: title)
    }

    func arrivalAdded(_ id: String, itemId: String) {
        guard isClaiming else { return }
        noteNew([id])
        arrival.added(id, itemId: itemId)
        defaults.set(arrival.itemIds, forKey: Self.heldItemIdsKey)
    }

    func arrivalWaiting(_ id: String) {
        guard isClaiming else { return }
        arrival.waiting(id)
    }

    func arrivalFailed(_ id: String, reason: String) {
        guard isClaiming else { return }
        noteNew([id])
        arrival.failed(id, reason: reason)
    }

    func arrivalEndPass(listed: [String], settled: Set<String>) {
        guard isClaiming else { return }
        arrival.endPass(listed: listed, settled: settled)
    }

    func holdsBanner(about ids: [String], post: @escaping @MainActor () -> Void) -> Bool {
        guard isClaiming else { return false }
        heldBanners.append((ids, post))
        return true
    }

    // MARK: -

    /// Something new arrived while the tiles were asked for (or while a tile's sheet was up): the arrival shows again.
    private func noteNew(_ ids: [String]) {
        let fresh = ids.filter { knownIds.insert($0).inserted }
        if !fresh.isEmpty { tilesAsked = false }
    }

    private func end(postingShown: Bool) {
        guard claim != .off else { return }
        claim = .off
        let banners = heldBanners
        let shown = arrival
        heldBanners = []
        arrival = FirstRunArrival()
        tilesAsked = false
        defaults.removeObject(forKey: Self.heldItemIdsKey)
        for banner in banners {
            let aboutTheCard = !banner.ids.isEmpty && banner.ids.allSatisfy { shown.shows(id: $0) }
            if postingShown || !aboutTheCard { banner.post() }
        }
    }
}

extension Gate1AppModel {
    /// A share drain's banner (#5626): while the first-run pick claims what arrives it is the claim's, posted only if
    /// the card didn't say it.
    func postImportBanner(about ids: [String], _ post: @escaping @MainActor () -> Void) {
        if let sink = firstRunArrivalSink, sink.holdsBanner(about: ids, post: post) { return }
        post()
    }
}
