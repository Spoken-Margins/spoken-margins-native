import SwiftUI
import SessionKit

/// What the share drains tell the first-run arrival (#5626). The model holds it weakly (`firstRunArrivalSink`).
@MainActor
protocol FirstRunArrivalSink: AnyObject {
    /// True from launch until the pick is spent, while the pick may be owed: what arrives is the pick's to show.
    /// False while a "Save pages from Safari" coach is open: its Saved state is the confirmation (#5837).
    var isClaiming: Bool { get }
    /// Returns once the launch has decided whether the pick is owed (at once when it has), or after `ceiling`.
    func launchDecided(ceiling: Duration) async
    /// `fileDates`: each handoff's file date; the card is the newest by it.
    func arrivalListed(_ ids: [String], fileDates: [String: Date])
    /// `sourceURL`: the handoff's link as shared; the arrival takes the host from it as the source line does.
    func arrivalReading(_ id: String, sourceURL: String?, title: String?)
    func arrivalAdded(_ id: String, itemId: String)
    func arrivalWaiting(_ id: String)
    /// `refusal`: a refused share's banner text, which the card shows as it is; nil for a quarantine.
    func arrivalFailed(_ id: String, reason: String, refusal: String?)
    func arrivalEndPass(listed: [String], settled: Set<String>)
    /// True when the banner is the claim's: dropped if the arrival shows what it is about, else held until the
    /// claim ends. `ids` are item ids or handoff ids; empty means "about nothing the card shows". `dropped` runs
    /// instead of `post` when the card said it: what the banner's call did besides the banner. `carriesOwnAction`: the
    /// banner's action is one the card doesn't offer, so it is posted even when the card said it.
    func holdsBanner(about ids: [String], carriesOwnAction: Bool, post: @escaping @MainActor () -> Void,
                     dropped: (@MainActor () -> Void)?) -> Bool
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
    private var heldBanners: [(ids: [String], carriesOwnAction: Bool, post: @MainActor () -> Void, dropped: (@MainActor () -> Void)?)] = []
    private var knownIds = Set<String>()
    /// The ids an earlier, killed launch held, read before this launch's own arrivals can overwrite the key.
    private let previouslyHeld: [String]
    /// Whether a "Save pages from Safari" coach is up. Its practice share is the coach's to confirm: fed to the
    /// arrival, the card's appearance would close the article sheet the coach sits on (#5837, J11 step 5).
    private let coachIsOpen: @MainActor () -> Bool

    init(defaults: UserDefaults = .standard, pickSeen: Bool,
         coachIsOpen: @escaping @MainActor () -> Bool = { ShareSetupWatch.shared.isCoachOpen }) {
        self.defaults = defaults
        self.coachIsOpen = coachIsOpen
        previouslyHeld = defaults.stringArray(forKey: Self.heldItemIdsKey) ?? []
        claim = pickSeen ? .off : .undecided
    }

    var isClaiming: Bool { claim != .off && !coachIsOpen() }

    private var decisionWaiters: [CheckedContinuation<Void, Never>] = []

    func launchDecided(ceiling: Duration) async {
        guard claim == .undecided else { return }
        // The ceiling is a backstop, not the wait: a launch that never decides (no pick guide) must not keep the share.
        let backstop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: ceiling)
            self?.resumeDecisionWaiters()
        }
        await withCheckedContinuation { decisionWaiters.append($0) }
        backstop.cancel()
    }

    private func resumeDecisionWaiters() {
        let waiting = decisionWaiters
        decisionWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// What the pick screen shows in place of its question and tiles; nil for the plain pick.
    func shown(accessibilitySize: Bool) -> FirstRunArrival.Shown? {
        guard claim == .claiming, !tilesAsked else { return nil }
        return arrival.shown(accessibilitySize: accessibilitySize)
    }

    /// The launch's Library read is in: whether this launch owes the pick. `postHeld` posts today's banner for items
    /// an earlier claim held when the app was killed before a choice.
    func decideLaunch(pickOwed: Bool, existingItemIds: Set<String>, postHeld: ([String]) -> Void) {
        defer { resumeDecisionWaiters() }
        if pickOwed {
            guard claim != .off else { return }
            claim = .claiming
            return
        }
        // What this launch drained gets its own banners from `end`; the earlier launch's items get one.
        let kept = previouslyHeld.filter { existingItemIds.contains($0) && !arrival.shows(id: $0) }
        defaults.removeObject(forKey: Self.heldItemIdsKey)
        end(postingShown: true)
        if !kept.isEmpty, !heldPosted {
            heldPosted = true
            postHeld(kept)
        }
    }

    /// The pick was spent by sound or Skip: banners about what the card showed are dropped.
    func pickSpent() { end(postingShown: false) }

    private var heldPosted = false

    /// A friend's file made the pick give way, or its item spent the pick: the arrival's items get today's banners too.
    func pickWithdrawn() { end(postingShown: true) }

    func showPickTiles() { tilesAsked = true }

    // MARK: FirstRunArrivalSink

    func arrivalListed(_ ids: [String], fileDates: [String: Date]) {
        guard isClaiming, !ids.isEmpty else { return }
        noteNew(ids)
        arrival.listed(ids, fileDates: fileDates)
    }

    func arrivalReading(_ id: String, sourceURL: String?, title: String?) {
        guard isClaiming else { return }
        arrival.reading(id, sourceURL: sourceURL, title: title)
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

    func arrivalFailed(_ id: String, reason: String, refusal: String?) {
        guard isClaiming else { return }
        noteNew([id])
        arrival.failed(id, reason: reason, refusal: refusal)
    }

    func arrivalEndPass(listed: [String], settled: Set<String>) {
        guard isClaiming else { return }
        arrival.endPass(listed: listed, settled: settled)
    }

    func holdsBanner(about ids: [String], carriesOwnAction: Bool, post: @escaping @MainActor () -> Void,
                     dropped: (@MainActor () -> Void)?) -> Bool {
        guard isClaiming else { return false }
        heldBanners.append((ids, carriesOwnAction, post, dropped))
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
            if postingShown || !shown.dropsBanner(about: banner.ids, carriesOwnAction: banner.carriesOwnAction) {
                banner.post()
            } else {
                banner.dropped?()
            }
        }
    }
}

extension Gate1AppModel {
    /// A share drain's banner (#5626): while the first-run pick claims what arrives it is the claim's, posted only if
    /// the card didn't say it, or if its action is one the card doesn't offer (`carriesOwnAction`).
    func postImportBanner(about ids: [String], carriesOwnAction: Bool = false, dropped: (@MainActor () -> Void)? = nil,
                          _ post: @escaping @MainActor () -> Void) {
        if let sink = firstRunArrivalSink,
           sink.holdsBanner(about: ids, carriesOwnAction: carriesOwnAction, post: post, dropped: dropped) { return }
        post()
    }
}
