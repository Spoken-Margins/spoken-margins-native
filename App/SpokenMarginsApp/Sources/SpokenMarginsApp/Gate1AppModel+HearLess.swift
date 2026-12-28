import Foundation
import SessionKit
import SessionKitPersistence
import SwiftUI

/// What Rules' Hear less group lists (#5875), as the Rules screen and its lists watch it. Built by `HearLessLedger` from
/// the stores that already exist; empty until the first read.
@MainActor
final class HearLessState: ObservableObject {
    static let shared = HearLessState()
    @Published private(set) var ledger: HearLessLedger = .empty
    @Published private(set) var loaded = false
    private var generation = 0

    func nextGeneration() -> Int {
        generation += 1
        return generation
    }

    func publish(_ ledger: HearLessLedger, generation: Int) {
        guard generation == self.generation else { return }
        if ledger != self.ledger { self.ledger = ledger }
        loaded = true
    }
}

/// The three places a Hear less sheet opens for (#5875).
enum HearLessSubject {
    /// An episode row in Following's New list or a show's screen.
    case entry(FeedEntry, FeedSubscription)
    /// The Item screen's menu: a Library item from a followed show. It stays in the Library.
    case item(ShowLessTarget)
    /// The show screen's Hear less row: no Not this episode, words from the newest ten titles.
    case show(FeedSubscription)

    var subscription: FeedSubscription {
        switch self {
        case .entry(_, let subscription), .show(let subscription): subscription
        case .item(let target): target.subscription
        }
    }

    var episodeTitle: String? {
        switch self {
        case .entry(let entry, _): entry.title
        case .item(let target): target.item.title
        case .show: nil
        }
    }
}

/// Thin wiring for Hear less (#5875). What the sheet offers, the words and the one reader are SessionKit's
/// (`HearLessChoices`, `HearLessWords`, `HearLessLedger`); every choice writes a store that already exists, through the
/// paths Not for me, Quiet, rules and No more already use. No new model state beyond `HearLessState`.
extension Gate1AppModel {
    // MARK: What the sheet offers

    func hearLessChoices(for subject: HearLessSubject) -> HearLessChoices {
        let subscription = feedSubscriptions.first { $0.id == subject.subscription.id } ?? subject.subscription
        let rules = ListeningRulesState.shared.rules
        let suggestions = RuleSuggestionsState.shared.suggestions
        let lists = FollowListsState.shared.lists
        switch subject {
        case .show:
            return HearLessChoices.forShow(
                subscription: subscription, entries: followingShowEntries, rules: rules, suggestions: suggestions, lists: lists)
        case .entry, .item:
            return HearLessChoices.forEpisode(
                title: subject.episodeTitle ?? "", subscription: subscription, rules: rules, suggestions: suggestions, lists: lists)
        }
    }

    // MARK: Row 1, Not this episode

    /// From New or a show's screen: today's Not for me (dismiss, mark, listening signal, banner with Undo).
    func hearLessNotThisEpisode(_ entry: FeedEntry) {
        dismissFollowedSourceEntry(entry)
    }

    /// From the Item screen: a Not for me mark on the episode, which stays in the Library. An episode with nothing to
    /// recognise it by gets a Show less mark by item id instead, so Rules and the learner still see it.
    func hearLessNotThisItem(_ target: ShowLessTarget) async {
        let title = target.item.title
        let entry = target.entryId.flatMap { id in followingShowEntries.first { $0.id == id } }
        var undo: (@MainActor () async -> Void)?
        do {
            let store = try requireNotForMeStore()
            if let entry {
                try await store.markItem(entry, of: target.subscription)
                undo = { [weak self] in await self?.unmarkNotForMe(entry) }
            } else {
                let keys = Self.hearLessKeys(of: target.item)
                try await store.markItem(
                    feedURL: target.subscription.source.canonicalURL, guid: keys.guid, canonicalURL: keys.page,
                    audioURL: keys.audio, title: title)
                let feedURL = target.subscription.source.canonicalURL
                undo = { [weak self] in
                    guard let store = try? self?.requireNotForMeStore() else { return }
                    try? await store.unmarkItem(feedURL: feedURL, guid: keys.guid, canonicalURL: keys.page, audioURL: keys.audio)
                    await self?.reloadHearLessLedger()
                }
            }
        } catch NotForMeStore.StoreError.unidentifiableItem {
            guard let store else { return reportFailure(HearLessWords.failed) }
            let mark = target.mark
            do {
                _ = try await ListeningRulesState.shared.service(for: store).markShowLess(mark)
            } catch {
                return reportFailure(HearLessWords.failed)
            }
            await reloadFollowingShowEntries()
            undo = { [weak self] in await self?.unmarkShowLess(entryId: mark.entryId, itemId: mark.itemId) }
        } catch {
            diagnostics["notForMeMark"] = Self.notForMeFailure(error)
            return reportFailure(HearLessWords.failed)
        }
        presentHearLessBanner(HearLessWords.notThisEpisodeBanner(title: title), identifier: "hearLess.episode.undo", naming: title, undo: undo)
        await reloadRuleSuggestions()
        await reloadHearLessLedger()
    }

    /// The GUID, page and audio address an item was imported with, the keys a Not for me mark is taken by.
    nonisolated static func hearLessKeys(of item: Item) -> (guid: String?, page: String?, audio: String?) {
        let page = item.externalReference.flatMap { URL(string: $0)?.scheme?.hasPrefix("http") == true ? $0 : nil }
        return (item.episodeGUID, page, item.media?.url)
    }

    // MARK: Row 2, Skip episodes about

    /// A word chip. The suggested word turns its suggestion on (origin `.suggested`); a word with an old switched-off rule
    /// turns that rule back on; any other word saves a new rule (origin `.listener`). The guard still runs: the refusal or
    /// the full store comes back for the caller to show, after the sheet has closed.
    func hearLessSkip(_ word: HearLessWord, choices: HearLessChoices) async -> ListeningRuleScreens.Refusal? {
        if let ruleId = word.skippingRuleId {
            await hearLessStopSkipping(word: word.word, ruleId: ruleId)
            return nil
        }
        let banner = HearLessWords.skippingBanner(show: choices.showTitle, word: word.word)
        let change: ListeningRulesStore.Change?
        let undo: @MainActor () async -> Void
        if let suggestion = word.suggestion {
            change = await hearLessRuleChange("Turning on the suggested rule failed") { try await $0.turnOn(suggestion) }
            let id = change?.changedRuleID
            undo = { [weak self] in if let id { await self?.deleteListeningRule(id: id) } }
        } else if let off = HearLessRules.offRule(word: word.word, member: choices.member, rules: ListeningRulesState.shared.rules) {
            change = await hearLessRuleChange("Changing the rule failed") { try await $0.setOn(id: off.id, isOn: true) }
            undo = { [weak self] in _ = await self?.setListeningRuleOn(id: off.id, isOn: false) }
        } else {
            let id = UUID().uuidString
            change = await hearLessRuleChange("Saving the rule failed") {
                try await $0.create(action: .skip, wordsField: word.word, scope: .show(choices.member), id: id)
            }
            undo = { [weak self] in await self?.deleteListeningRule(id: id) }
        }
        guard let change else { return nil }
        if change.isFull { return ListeningRuleScreens.fullRefusal }
        if let refusal = change.refusal { return refusal }
        if change.problem != nil { reportFailure(HearLessWords.failed); return nil }
        presentHearLessBanner(banner, identifier: "hearLess.skip.undo", naming: choices.showTitle, undo: undo)
        return nil
    }

    /// A chip's rule change: a failure says Hear less's own words, not the Rules screen's "context: error".
    private func hearLessRuleChange(
        _ context: String, _ change: (ListeningRulesStore) async throws -> ListeningRulesStore.Change
    ) async -> ListeningRulesStore.Change? {
        await changeListeningRules(context: context, listenerMessage: HearLessWords.failed, change)
    }

    /// A ticked chip: the rule is switched off, not deleted. Undo switches it on again.
    func hearLessStopSkipping(word: String, ruleId: String) async {
        guard await hearLessRuleChange("Changing the rule failed", { try await $0.setOn(id: ruleId, isOn: false) }) != nil else { return }
        presentHearLessBanner(HearLessWords.stoppedSkippingBanner(word: word), identifier: "hearLess.skip.undo") { [weak self] in
            _ = await self?.setListeningRuleOn(id: ruleId, isOn: true)
        }
    }

    // MARK: Row 3, Quiet

    /// Quiet is the muted subscription state, unchanged (#5875 Default 3). Undo sets it back.
    func hearLessSetQuiet(subscriptionId: String, quiet: Bool, showTitle: String, withBanner: Bool = true) async {
        guard let coordinator = followedSourceCoordinator else { return reportFailure(HearLessWords.failed) }
        do {
            try await coordinator.setMuted(subscriptionId: subscriptionId, muted: quiet)
        } catch {
            return reportFailure(HearLessWords.failed)
        }
        await publishFeedSubscriptionsAfterChange()
        hangTelemetry.labels.scoped("hearLessQuiet") { refreshFollowedSources(force: false, trigger: .localChange) }
        await reloadHearLessLedger()
        guard withBanner else { return }
        let message = quiet ? HearLessWords.quietBanner(show: showTitle) : HearLessWords.unquietBanner(show: showTitle)
        presentHearLessBanner(message, identifier: "hearLess.quiet.undo", naming: showTitle) { [weak self] in
            await self?.hearLessSetQuiet(subscriptionId: subscriptionId, quiet: !quiet, showTitle: showTitle, withBanner: false)
        }
    }

    // MARK: Row 4, No more

    /// Unfollows and hides the show: today's Not for me on a show, with its Undo (follow again, back in its collections,
    /// then the hide lifted).
    func hearLessNoMore(_ subscription: FeedSubscription) {
        notForMeShow(subscription)
    }

    // MARK: Rules › Hear less

    func reloadHearLessLedger() async {
        let state = HearLessState.shared
        let generation = state.nextGeneration()
        guard let notForMeStore = try? requireNotForMeStore() else { return }
        await notForMeStore.load()
        let marked = await notForMeStore.allMarkedItems()
        let hidden = await notForMeStore.hiddenSources()
        var read: [ShowLessMark]?
        if let store { read = try? await ListeningRulesState.shared.service(for: store).marks() }
        let showLess = read ?? followingRuleInputs.marks
        let subscriptions = feedSubscriptions, entries = followingShowEntries
        let ledger = await Task.detached(priority: .userInitiated) {
            HearLessLedger.build(subscriptions: subscriptions, showLess: showLess, notForMe: marked, hidden: hidden, entries: entries)
        }.value
        state.publish(ledger, generation: generation)
    }

    /// **Bring back**: every mark on the episode goes; a stored entry this app set aside returns to New.
    func hearLessBringBack(_ row: HearLessLedger.PassedOn) async {
        if let item = row.notForMe {
            do {
                try await requireNotForMeStore().unmarkItem(feedKey: item.feedKey, entryKey: item.entryKey)
            } catch {
                return reportFailure(HearLessWords.failed)
            }
        }
        if let mark = row.showLess { await unmarkShowLess(entryId: mark.entryId, itemId: mark.itemId) }
        if let entryId = row.entryId, let coordinator = followedSourceCoordinator,
           followingShowEntries.first(where: { $0.id == entryId })?.state == .dismissed {
            try? await coordinator.undoDismissEntry(id: entryId, restoring: .unseen)
            await reloadFollowedSourceEntries()
        }
        await reloadRuleSuggestions()
        await reloadHearLessLedger()
    }

    /// **Hear as usual** on a Quiet show.
    func hearLessHearAsUsual(_ show: HearLessLedger.QuietShow) async {
        await hearLessSetQuiet(subscriptionId: show.subscriptionId, quiet: false, showTitle: show.title, withBanner: false)
    }

    /// **Show again** on a hidden show: the hide goes; it is not followed again (as before).
    func hearLessShowAgain(_ show: HearLessLedger.HiddenShow) async {
        do {
            try await requireNotForMeStore().showAgain(feedKey: show.feedKey)
        } catch {
            diagnostics["notForMeShowAgain"] = Self.notForMeFailure(error)
            return reportFailure(HearLessWords.failed)
        }
        await reloadHearLessLedger()
    }

    // MARK: Banner

    /// The one top banner, naming what the tap did, with **Undo**.
    func presentHearLessBanner(_ message: String, identifier: String, naming title: String? = nil, undo: (@MainActor () async -> Void)?) {
        presentFeedback(UserFeedbackEvent(
            kind: .success,
            message: message,
            action: undo.map { undo in
                UserFeedbackEvent.Action(
                    title: HearLessWords.undo,
                    accessibilityLabel: HearLessWords.undoLabel(message),
                    identifier: identifier,
                    perform: { [weak self] in
                        Task { [weak self] in
                            await undo()
                            await self?.reloadHearLessLedger()
                        }
                    })
            }).naming(title))
    }
}
