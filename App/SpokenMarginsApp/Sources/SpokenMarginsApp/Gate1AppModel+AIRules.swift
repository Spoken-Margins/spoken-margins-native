import Foundation
import SessionKit
import SessionKitPersistence
import SwiftUI

/// The AI round trip on the Rules screen as its views watch it (#4050): the rules from the listener's AI waiting for an
/// answer, whether a reply is expected, and the numbers the Send my listening sheet draws. Kept out of `Gate1AppModel`,
/// as `ListeningRulesState` is, so the Rules screen redraws for these and not for every publish of the model.
@MainActor
final class AIRulesState: ObservableObject {
    static let shared = AIRulesState()
    static let sentAtKey = "aiRules.sentAt"
    static let lastReplyAtKey = "aiRules.lastReplyAt"
    static let includeMarginWordsKey = "aiRules.includeMarginWords"
    /// How long the Talk card waits for a reply after a finished share.
    static let waitingDays = 7.0

    @Published private(set) var group: AIRuleProposalGroup?
    @Published private(set) var sentAt: Date?
    @Published private(set) var lastReplyAt: Date?
    /// The last build of the review file, for the Talk card's "anything to talk about" and the sheet's picture.
    @Published private(set) var summary: ListeningReviewSummary?
    /// The latest write of the waiting file; the next one waits for it.
    var lastWrite: Task<Bool, Never>?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sentAt = defaults.object(forKey: Self.sentAtKey) as? Date
        lastReplyAt = defaults.object(forKey: Self.lastReplyAtKey) as? Date
    }

    /// A reply is expected: a share finished less than seven days ago and no rules reply has been read since.
    func isWaiting(now: Date = Date()) -> Bool {
        guard let sentAt else { return false }
        return now.timeIntervalSince(sentAt) < Self.waitingDays * 86_400
    }

    func noteSent(at date: Date = Date()) {
        sentAt = date
        defaults.set(date, forKey: Self.sentAtKey)
    }

    func noteReply(at date: Date) {
        lastReplyAt = date
        sentAt = nil
        defaults.set(date, forKey: Self.lastReplyAtKey)
        defaults.removeObject(forKey: Self.sentAtKey)
    }

    func publish(_ stored: AIRuleProposalGroup?) {
        let shown = stored?.isEmpty == true ? nil : stored
        if shown != group { group = shown }
    }

    func publish(summary built: ListeningReviewSummary) {
        if built != summary { summary = built }
    }
}

/// Thin wiring from the Rules screen, the Send my listening sheet and the paste routes to SessionKit's review file, rules
/// reader and waiting store (#4050). Everything heavy runs off the main actor.
extension Gate1AppModel {
    /// `AIRuleProposals.json` in Application Support.
    nonisolated static func aiRuleProposalsFile() -> AIRuleProposalsFile? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return AIRuleProposalsFile(directory: support)
    }

    /// Reads the waiting rules from their file.
    func reloadAIRuleProposals() async {
        let stored = await Task.detached(priority: .utility) { Self.aiRuleProposalsFile()?.load() }.value
        AIRulesState.shared.publish(stored)
    }

    /// Builds the review file from the store off the main actor; nil when the Library isn't ready or the read failed.
    /// `purpose` `.research` is Your AI's what-I've-heard file (#5872): 6 months, and instructions that follow the job.
    func buildListeningReview(
        includeMarginWords: Bool, purpose: ListeningReviewFile.Purpose = .rules
    ) async -> ListeningReviewFile.Built? {
        guard let store else { return nil }
        // Hear less's refusals go too (#5875): episodes passed on and hidden shows.
        let notForMe = await hearLessNotForMeMarks()
        let hidden = await notForMeHiddenSources()
        let built = await Task.detached(priority: .userInitiated) {
            try? ListeningReviewLoader.build(
                store: store, includeMarginWords: includeMarginWords, purpose: purpose, notForMe: notForMe, hiddenShows: hidden)
        }.value
        if let built, purpose == .rules { AIRulesState.shared.publish(summary: built.summary) }
        return built
    }

    /// Writes the file to `tmp/ListeningReview/`, emptied first so only the newest file is ever there.
    func writeListeningReviewFile(_ built: ListeningReviewFile.Built) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ListeningReview", isDirectory: true)
            try? FileManager.default.removeItem(at: directory)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent(built.fileName, isDirectory: false)
                try Data(built.markdown.utf8).write(to: url, options: .atomic)
                return url
            } catch {
                return nil
            }
        }.value
    }

    // MARK: A reply from the listener's AI

    /// Reads a rules reply off the main actor, from any paste surface, and ends read `surface`'s with the result. On
    /// success the rules wait on the Rules screen, which opens unless the paste came from there.
    func beginAIRulesReply(_ text: String, surface: LinkListPasteRead.Surface) {
        let readID = linkListArrival.beginRead(surface)
        Task { [weak self] in
            let reading = await Task.detached(priority: .userInitiated) { AIRulesReply.read(text) }.value
            guard let self else { return }
            switch reading {
            case .rules(let content):
                let saved = await self.receiveAIRules(content, opensRules: surface != .rules)
                self.linkListArrival.finishRead(readID, saved ? Self.aiRulesArrived(on: surface) : .refused(AIRulesWords.couldNotKeep))
            case .refused(let message):
                self.linkListArrival.finishRead(readID, .refused(message))
            }
        }
    }

    /// How a read that found rules ends for its surface. Paste & go's sheet and the Library card close on `.added`; Your
    /// AI's row goes back to idle, since its "added" line describes the last link list, not these rules.
    static func aiRulesArrived(on surface: LinkListPasteRead.Surface) -> LinkListPasteRead.Phase {
        surface == .yourAI ? .idle : .added
    }

    /// The rules a reply held become the waiting group, replacing any earlier one.
    @discardableResult
    func receiveAIRules(_ content: AIRulesReply.Content, opensRules: Bool) async -> Bool {
        let group = AIRuleProposalGroup(reply: content, receivedAt: Date())
        guard await writeAIRuleProposals(group) else { return false }
        AIRulesState.shared.publish(group)
        AIRulesState.shared.noteReply(at: group.receivedAt)
        if opensRules { CollectionLinkRouter.shared.open(.rules, model: self) }
        return true
    }

    // MARK: Answering the cards

    /// **Turn on**: saves the rule unless the guard or the cap refuses it; then the card stays and the refusal says why.
    func turnOnAIRule(
        _ usable: AIRuleProposalCheck.Usable, usableAfter: @escaping @MainActor (AIRuleProposalGroup) -> Int
    ) async -> ListeningRulesStore.Change? {
        guard let receivedAt = AIRulesState.shared.group?.receivedAt else { return nil }
        let change = await changeListeningRules(context: "Turning on the rule failed") {
            try await $0.addAIRule(usable.rule, proposalID: usable.id, receivedAt: receivedAt)
        }
        if let change, change.refusal == nil, !change.isFull { await answerAIRule(usable.id, usableAfter: usableAfter) }
        return change
    }

    /// **No thanks**, or the card after Turn on: removed from the waiting file too, so a relaunch doesn't bring it back.
    func answerAIRule(_ id: String, usableAfter: @escaping @MainActor (AIRuleProposalGroup) -> Int) async {
        guard var group = AIRulesState.shared.group else { return }
        group.answer(id) { usableAfter($0) }
        await saveAIRuleProposals(group)
    }

    /// **Dismiss** on "None of these rules can be used".
    func dismissAIRuleProposals() async {
        guard var group = AIRulesState.shared.group else { return }
        group.proposals = []
        await saveAIRuleProposals(group)
    }

    /// **Done** on Worth sending.
    func finishWorthSending() async {
        guard var group = AIRulesState.shared.group else { return }
        group.worthSending = []
        await saveAIRuleProposals(group)
    }

    private func saveAIRuleProposals(_ group: AIRuleProposalGroup) async {
        AIRulesState.shared.publish(group)
        if await !writeAIRuleProposals(group) { reportFailure("Saving your answer failed.") }
    }

    /// Writes the waiting file off the main actor, each write after the one before, so two quick answers can't land in
    /// the wrong order and bring an answered card back after a relaunch.
    private func writeAIRuleProposals(_ group: AIRuleProposalGroup) async -> Bool {
        let previous = AIRulesState.shared.lastWrite
        let write = Task.detached(priority: .userInitiated) { () -> Bool in
            _ = await previous?.value
            guard let file = Self.aiRuleProposalsFile() else { return false }
            return (try? file.save(group)) != nil
        }
        AIRulesState.shared.lastWrite = write
        return await write.value
    }
}
