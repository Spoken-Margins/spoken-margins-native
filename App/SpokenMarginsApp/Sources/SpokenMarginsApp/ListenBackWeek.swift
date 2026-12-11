import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SwiftUI

/// The weekly Listen Back (#5630): a short episode of the listener's own standout Margins, made on the phone, heard in the
/// ordinary Now Playing and moved with Skim.
///
/// This coordinator owns the card's state, preparing the episode (`ListenBackPlanner` picks, `ListenBackRenderer`
/// renders, the store saves the week's item), staleness, and the thoughts saved while hearing it, which go to the source
/// at the Margin being heard (`SessionEngine.marginRedirect`). The model only calls it: once when an engine is installed,
/// and once per snapshot from the player's run loop.
@MainActor
final class ListenBackWeek: ObservableObject {
    static let shared = ListenBackWeek()

    enum CardState: Equatable {
        /// Under 3 Margins, or all on one day: no card.
        case hidden
        case ready(chosen: Int, total: Int, sources: Int, minutes: Int)
        /// Making the episode. `requested`: the listener tapped ▶ and it plays once ready.
        case preparing(requested: Bool)
        case playing(number: Int, count: Int, minutesLeft: Int)
        case paused(number: Int, count: Int)
        case heard(weekday: String, count: Int)
        case failed(reason: String)
    }

    @Published private(set) var card: CardState = .hidden
    /// The week's first three sources, for the card's covers.
    @Published private(set) var coverItemIds: [String] = []
    /// The Margin the latest thought answered, for "✓ Thought saved" until the next Margin plays.
    @Published private(set) var thoughtAnswering: String?
    @Published private(set) var history = ListenBackHistory()

    private var historyLoaded = false
    private var prepareTask: Task<Void, Never>?
    private var playWhenReady = false
    /// Own Margins in the current episode, by id: a thought copies the place of one of them.
    private var planned: [String: Interjection] = [:]

    var episode: ListenBackHistory.Episode? { history.episode }

    func isWeek(itemId: String?) -> Bool {
        guard let itemId, let episode else { return false }
        return episode.itemId == itemId
    }

    // MARK: The card

    /// The Margins tab appeared, or its Margins changed: read the history once, then work out the card and prepare a
    /// missing or stale episode at utility priority, so ▶ plays at once.
    func refresh(model: Gate1AppModel) {
        guard historyLoaded else {
            guard let support = try? model.applicationSupportDirectory() else { return }
            let folder = ListenBackItem.folder(applicationSupport: support)
            Task { [weak self, weak model] in
                let loaded = await Task.detached(priority: .utility) { ListenBackHistory.load(from: folder) }.value
                guard let self, let model else { return }
                if !self.historyLoaded { self.history = loaded; self.historyLoaded = true }
                self.refresh(model: model)
            }
            return
        }
        let own = Self.ownMargins(model)
        guard ListenBackPlanner.isEligible(createdAt: own.map(\.createdAt), now: Date()) || episodeIsUnderWay(model) else {
            if prepareTask == nil { card = .hidden }
            return
        }
        if prepareTask != nil { return } // the card already says "Getting it ready…"
        if let episode {
            let verdict = ListenBackStaleness.verdict(
                episode: episode, ownMargins: own, visibleSharedIds: Set(model.sharedMarginRows.map(\.interjection.id)), now: Date())
            let underWay = episodeIsUnderWay(model)
            switch verdict {
            case .fresh:
                updateCovers(episode, model: model)
                card = state(for: episode, model: model)
                return
            case .newerWeek where underWay:
                // A paused or playing week is kept until it ends.
                card = state(for: episode, model: model)
                return
            case .newerWeek, .remakeBeforePlaying:
                break
            }
        }
        prepare(model: model, requested: false)
    }

    private func updateCovers(_ episode: ListenBackHistory.Episode, model: Gate1AppModel) {
        let itemOf = Dictionary(model.marginRows.map { ($0.interjection.id, $0.interjection.itemId) }, uniquingKeysWith: { first, _ in first })
        var covers: [String] = []
        for id in episode.marginIds {
            if let item = itemOf[id], !covers.contains(item) { covers.append(item) }
        }
        coverItemIds = Array(covers.prefix(3))
    }

    /// ▶ on the card: plays, resumes, plays again, or waits for the episode being made.
    func play(model: Gate1AppModel) {
        switch card {
        case .hidden:
            return
        case .preparing:
            playWhenReady = true
            card = .preparing(requested: true)
        case .failed:
            prepare(model: model, requested: true)
        case .ready:
            guard let episode else { return prepare(model: model, requested: true) }
            model.startNewSession(id: episode.itemId)
        case .paused, .playing:
            guard let episode else { return }
            model.startItem(id: episode.itemId)
        case .heard:
            guard let episode else { return }
            model.startNewSession(id: episode.itemId) // Play again starts at the top
        }
    }

    /// Stop on "Getting it ready…": the partial file is discarded.
    func stopPreparing(model: Gate1AppModel) {
        prepareTask?.cancel()
        prepareTask = nil
        playWhenReady = false
        card = episode.map { state(for: $0, model: model) } ?? .hidden
    }

    private func episodeIsUnderWay(_ model: Gate1AppModel) -> Bool {
        guard let episode, episode.heardAt == nil else { return false }
        return isWeek(itemId: model.snapshot.itemId) || (episode.pausedAtMs ?? 0) > 0
    }

    private func state(for episode: ListenBackHistory.Episode, model: Gate1AppModel) -> CardState {
        let count = episode.marginIds.count
        if isWeek(itemId: model.snapshot.itemId), model.snapshot.status.isPlaybackActive {
            let at = model.snapshot.currentMediaTimeMs ?? 0
            let left = max(0, episode.durationMs - at)
            return .playing(number: episode.marginNumber(atMs: at), count: count, minutesLeft: Int((Double(left) / 60_000).rounded(.up)))
        }
        if let heard = episode.heardAt {
            let weekday = DateFormatter()
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            return .heard(weekday: weekday.string(from: heard), count: count)
        }
        if let at = episode.pausedAtMs, at > 0 {
            return .paused(number: episode.marginNumber(atMs: at), count: count)
        }
        return .ready(chosen: count, total: episode.weekTotal, sources: episode.sourceCount,
                      minutes: max(1, Int((Double(episode.durationMs) / 60_000).rounded(.up))))
    }

    // MARK: Following the player

    /// Called with every snapshot (`PlayerRunController`): keeps the paused place, marks the week heard at its end, and
    /// moves the card's line along.
    func observe(snapshot: SessionSnapshot) {
        guard let episode, isWeek(itemId: snapshot.itemId) else { return }
        var changed = episode
        if snapshot.phase == .finished {
            if episode.heardAt == nil {
                history.markHeard(at: Date())
                history.episode?.pausedAtMs = nil
                saveHistory()
            }
            changed = history.episode ?? episode
        } else if let at = snapshot.currentMediaTimeMs, at > 0 {
            if let answered = thoughtAnswering, ListenBackThought.answeredMarginId(chapters: episode.chapters, playheadMs: at) != answered {
                thoughtAnswering = nil // "✓ Thought saved" stays until the next Margin
            }
            if abs((episode.pausedAtMs ?? 0) - at) >= 1_000 {
                changed.pausedAtMs = at
                history.episode = changed
            }
        }
        let count = changed.marginIds.count
        let at = snapshot.currentMediaTimeMs ?? 0
        if changed.heardAt != nil, snapshot.phase == .finished {
            let weekday = DateFormatter()
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            card = .heard(weekday: weekday.string(from: changed.heardAt ?? Date()), count: count)
        } else if snapshot.status.isPlaybackActive {
            let left = max(0, changed.durationMs - at)
            card = .playing(number: changed.marginNumber(atMs: at), count: count, minutesLeft: Int((Double(left) / 60_000).rounded(.up)))
        } else if at > 0 {
            card = .paused(number: changed.marginNumber(atMs: at), count: count)
        }
    }

    // MARK: Thoughts

    /// Hands the engine the redirect that saves a Margin made on the week as a thought on its source. Called whenever the
    /// model installs an engine.
    func install(on engine: SessionEngine, model: Gate1AppModel) {
        engine.marginRedirect = { [weak self, weak model] draft in
            MainActor.assumeIsolated { self?.thought(for: draft, model: model) }
        }
    }

    /// The thought to save for `draft`, a Margin as the engine would save it on the week; nil for any other item.
    private func thought(for draft: Interjection, model: Gate1AppModel?) -> Interjection? {
        guard let episode, episode.itemId == draft.itemId,
              let answeredId = ListenBackThought.answeredMarginId(chapters: episode.chapters, playheadMs: draft.anchor.mediaTimeMs ?? 0),
              let answered = answeredMargin(answeredId, episode: episode, model: model) else { return nil }
        let thought = ListenBackThought.make(
            answering: answered, captureId: draft.id, kind: draft.captureKind == .written ? .written : .audio,
            audioPath: draft.audioPath, text: draft.displayText, now: Date())
        history.episode?.thoughtIds.append(thought.id)
        thoughtAnswering = answeredId
        saveHistory()
        model?.refreshMarginRowsInBackground(forItem: answered.itemId)
        return thought
    }

    private func answeredMargin(_ id: String, episode: ListenBackHistory.Episode, model: Gate1AppModel?) -> Interjection? {
        if let margin = planned[id] { return margin }
        if let row = model?.marginRows.first(where: { $0.interjection.id == id }) { return row.interjection }
        // After a relaunch, before the Margins tab has read every Margin.
        guard let sessionId = episode.sessionIds[id] else { return nil }
        return try? model?.store?.loadInterjection(id: id, sessionId: sessionId)
    }

    /// Thoughts saved while hearing this week, newest last, for the end of the week on Now Playing.
    func thoughts(model: Gate1AppModel) -> [MarginRow] {
        guard let ids = episode?.thoughtIds, !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        return model.marginRows.filter { wanted.contains($0.interjection.id) }.sorted { $0.interjection.createdAt < $1.interjection.createdAt }
    }

    // MARK: Preparing

    private static func ownMargins(_ model: Gate1AppModel) -> [Interjection] {
        model.marginRows.map(\.interjection).filter { $0.status == "active" && !ListenBackItem.isListenBack(itemId: $0.itemId) }
    }

    private func saveHistory() {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true) else { return }
        let history = self.history
        let folder = ListenBackItem.folder(applicationSupport: support)
        Task.detached(priority: .utility) { try? history.save(to: folder) }
    }

    /// Everything the planner and renderer need, read from what the model already publishes.
    private struct Inputs: Sendable {
        var candidates: [ListenBackCandidate]
        var leadIns: [String: ListenBackFile]
        var ownVoices: [String: URL]
        var friendVoices: [String: URL]
        var words: [String: String]
        var sessions: [String: String]
    }

    private struct ListenBackFile: Sendable {
        let url: URL
        let marginMs: Int
    }

    private func inputs(model: Gate1AppModel) -> Inputs {
        let library = Dictionary(model.libraryItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let window = ListenBackPlanner.window(now: Date())
        var result = Inputs(candidates: [], leadIns: [:], ownVoices: [:], friendVoices: [:], words: [:], sessions: [:])
        let shared = model.sharedMarginRows
        for row in model.marginRows {
            let margin = row.interjection
            guard margin.status == "active", !ListenBackItem.isListenBack(itemId: margin.itemId),
                  margin.createdAt >= window.start else { continue }
            let id = margin.id
            let words = (margin.displayText ?? margin.cleanedTranscript ?? margin.transcript)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.words[id] = words
            result.sessions[id] = margin.sessionId
            let voice: ListenBackCandidate.Voice
            if margin.captureKind == .written || margin.audioPath == nil {
                voice = .written(words: words)
            } else {
                if let path = margin.audioPath, let url = model.resolvedInterjectionAudioURL(for: path) {
                    result.ownVoices[id] = model.leveledMarginURL(url, itemId: margin.itemId, anchorMediaTimeMs: margin.anchor.mediaTimeMs)
                }
                voice = .recorded(durationMs: 0, words: words.isEmpty ? nil : words) // measured off the main thread
            }
            let leadIn: ListenBackCandidate.LeadIn
            if let parent = Self.parent(of: margin, in: shared) {
                let name = parent.layer.displayLabel ?? "A friend"
                let parentWords = parent.interjection.approvedTranscript
                result.words[parent.interjection.id] = parentWords
                if let url = WrittenMarginReadings.audio(for: parent.interjection, in: parent.layer,
                                                         voiceFile: model.resolvedApplicationSupportAssetURL(for:)).voiceURL {
                    result.friendVoices[parent.interjection.id] = url
                    leadIn = .friendMargin(senderName: name, marginId: parent.interjection.id,
                                           voice: .recorded(durationMs: parent.interjection.audioDurationMs ?? 0, words: parentWords))
                } else {
                    leadIn = .friendMargin(senderName: name, marginId: parent.interjection.id, voice: .written(words: parentWords))
                }
            } else if margin.targetType == .item, let ms = margin.anchor.mediaTimeMs, let file = model.localEpisodeFile(for: margin.itemId) {
                result.leadIns[id] = ListenBackFile(url: file, marginMs: ms)
                leadIn = .sourceAudio
            } else if let sentence = Self.lastSentence(margin.anchor.anchorBefore) {
                leadIn = .read(sentence)
            } else {
                leadIn = .none
            }
            var replies: [ListenBackCandidate.Reply] = []
            for reply in Self.replies(to: margin, in: shared) {
                let name = reply.layer.displayLabel ?? "A friend"
                result.words[reply.interjection.id] = reply.interjection.approvedTranscript
                if let url = WrittenMarginReadings.audio(for: reply.interjection, in: reply.layer,
                                                         voiceFile: model.resolvedApplicationSupportAssetURL(for:)).voiceURL {
                    result.friendVoices[reply.interjection.id] = url
                    replies.append(.init(marginId: reply.interjection.id, senderName: name,
                                         voice: .recorded(durationMs: reply.interjection.audioDurationMs ?? 0, words: reply.interjection.approvedTranscript)))
                } else {
                    replies.append(.init(marginId: reply.interjection.id, senderName: name, voice: .written(words: reply.interjection.approvedTranscript)))
                }
            }
            let inLibrary = library[margin.itemId] != nil
            let outsideBook = OutsideBookShelf.shared.index?.entry(itemId: margin.itemId) != nil
            result.candidates.append(ListenBackCandidate(
                marginId: id, itemId: margin.itemId, sourceTitle: row.itemTitle,
                sourceLine: library[margin.itemId]?.sourceTitle,
                placeLine: margin.hasPlace ? row.placeDescription() : nil,
                chapterTitle: row.place?.chapterName,
                position: margin.hasPlace ? (margin.anchor.mediaTimeMs ?? margin.anchor.startChar) : nil,
                mediaTimeMs: margin.anchor.mediaTimeMs,
                createdAt: margin.createdAt, voice: voice, isStarred: margin.isStarredForSharing == true,
                leadIn: leadIn, replies: replies,
                cannotKeepListening: !inLibrary || outsideBook || margin.targetType != .item))
        }
        return result
    }

    /// The friend's Margin an own Margin answers, when it is in this Library.
    private static func parent(of margin: Interjection, in shared: [SharedMarginRow]) -> SharedMarginRow? {
        guard let link = margin.replyTo else { return nil }
        return shared.first { $0.interjection.packageScopedId == link.parentPackageScopedId && $0.layer.itemId == margin.itemId }
    }

    /// Friends' replies to an own Margin: shared Margins whose reply link names a packet this Margin was sent in.
    static func replies(to margin: Interjection, in shared: [SharedMarginRow]) -> [SharedMarginRow] {
        guard let sent = margin.sharedAs, !sent.isEmpty else { return [] }
        let identities = Set(sent)
        return shared.filter { row in
            row.layer.itemId == margin.itemId && (row.interjection.replyLinks ?? []).contains { identities.contains($0.parent) }
        }.sorted { $0.interjection.createdAt < $1.interjection.createdAt }
    }

    /// The last sentence of the text before a Margin, for a lead-in read aloud.
    static func lastSentence(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var sentences: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty { sentences.append(sentence) }
        }
        return sentences.last ?? trimmed
    }

    private func prepare(model: Gate1AppModel, requested: Bool) {
        guard let support = try? model.applicationSupportDirectory(), let store = model.store else {
            card = .failed(reason: "Stopped partway")
            return
        }
        prepareTask?.cancel()
        playWhenReady = requested
        let inputs = inputs(model: model)
        let heard = history.heardMarginIds
        let previous = history
        let ownMargins = Self.ownMargins(model)
        let folder = ListenBackItem.folder(applicationSupport: support)
        let now = Date()
        // "Getting it ready…": with Stop after a tap, and with ▶ (play once ready) when it was started by the tab.
        card = .preparing(requested: requested)
        prepareTask = Task { [weak self, weak model] in
            let outcome = await Task.detached(priority: .utility) {
                await Self.make(inputs: inputs, heard: heard, previous: previous, ownMargins: ownMargins, folder: folder,
                                store: store, now: now)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.prepareTask = nil
            switch outcome {
            case .notEligible:
                self.card = .hidden
            case .failed(let reason):
                self.card = .failed(reason: reason)
            case .made(let history, let planned):
                self.history = history
                self.planned = planned
                var covers: [String] = []
                for id in history.episode?.marginIds ?? [] {
                    if let item = planned[id]?.itemId, !covers.contains(item) { covers.append(item) }
                }
                self.coverItemIds = Array(covers.prefix(3))
                guard let model else { return }
                self.card = history.episode.map { self.state(for: $0, model: model) } ?? .hidden
                if self.playWhenReady, let episode = history.episode {
                    self.playWhenReady = false
                    model.startNewSession(id: episode.itemId)
                }
            }
        }
    }

    private enum Outcome: Sendable {
        case notEligible
        case failed(String)
        case made(ListenBackHistory, [String: Interjection])
    }

    /// Off the main thread: measures the recordings, plans, renders, saves the week's item and replaces the old one.
    private nonisolated static func make(
        inputs: Inputs, heard: Set<String>, previous: ListenBackHistory, ownMargins: [Interjection], folder: URL,
        store: SQLiteSessionStore, now: Date
    ) async -> Outcome {
        var candidates = inputs.candidates
        for index in candidates.indices {
            candidates[index].voice = await measured(candidates[index].voice, url: inputs.ownVoices[candidates[index].marginId])
            for reply in candidates[index].replies.indices {
                let id = candidates[index].replies[reply].marginId
                candidates[index].replies[reply].voice = await measured(candidates[index].replies[reply].voice, url: inputs.friendVoices[id])
            }
        }
        guard let plan = ListenBackPlanner.plan(candidates: candidates, now: now, heardMarginIds: heard) else { return .notEligible }
        let token = String(UUID().uuidString.lowercased().prefix(8))
        let output = folder.appendingPathComponent(ListenBackItem.audioFileName(weekStart: plan.weekStart, token: token))
        let sources = ListenBackRenderer.Sources(
            leadIn: { id in inputs.leadIns[id].map { (url: $0.url, marginMs: $0.marginMs) } },
            ownVoice: { inputs.ownVoices[$0] },
            friendVoice: { inputs.friendVoices[$0] },
            words: { inputs.words[$0] })
        let rendered: ListenBackRenderer.Rendered
        do {
            rendered = try await ListenBackRenderer().render(plan: plan, sources: sources, workFolder: folder.appendingPathComponent("work"),
                                                             outputURL: output)
        } catch ListenBackRenderer.Failure.noSpace {
            return .failed("Needs 40 MB free")
        } catch {
            return Task.isCancelled ? .notEligible : .failed("Stopped partway")
        }
        let item = ListenBackItem.makeItem(plan: plan, audioURL: rendered.audioURL, durationMs: rendered.durationMs, createdAt: now)
        do {
            try await StoreReader(store).read(priority: .utility) { store in
                // The previous week goes for good; it holds no Margins, since thoughts go to their sources.
                if let old = previous.episode?.itemId { try store.purgeGeneratedItem(id: old) }
                try store.saveItem(item)
                try store.saveTranscriptTimeline(SourceTranscriptTimeline(
                    id: ListenBackItem.transcriptId(itemId: item.id), itemId: item.id, createdAt: now, timeline: rendered.timeline))
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            return .failed("Stopped partway")
        }
        // Earlier renders' files, now unused.
        if let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("week-") && file != output { try? FileManager.default.removeItem(at: file) }
        }
        var history = previous
        let starts = Dictionary(rendered.timeline.chapters.map { ($0.id, $0.startMs) }, uniquingKeysWith: { first, _ in first })
        history.episode = .init(
            itemId: item.id, weekStart: plan.weekStart, weekEnd: plan.weekEnd, madeAt: now, marginIds: plan.marginIds,
            fingerprints: ListenBackStaleness.fingerprints(plan: plan, ownMargins: ownMargins), weekTotal: plan.weekTotal,
            sourceCount: plan.sourceCount, durationMs: rendered.durationMs,
            chapterStartsMs: plan.marginIds.map { starts[ListenBackItem.chapterId(marginId: $0)] ?? 0 },
            sessionIds: inputs.sessions.filter { plan.marginIds.contains($0.key) },
            voiceStartsMs: plan.marginIds.map { rendered.marginStartsMs[$0] ?? starts[ListenBackItem.chapterId(marginId: $0)] ?? 0 })
        try? history.save(to: folder)
        let byId = Dictionary(ownMargins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return .made(history, byId.filter { plan.marginIds.contains($0.key) })
    }

    /// A recording's length from its file; with no file, its words read aloud stand in.
    private nonisolated static func measured(_ voice: ListenBackCandidate.Voice, url: URL?) async -> ListenBackCandidate.Voice {
        guard case .recorded(let known, let words) = voice else { return voice }
        if let url, let duration = try? await AVURLAsset(url: url).load(.duration), duration.seconds.isFinite, duration.seconds > 0 {
            return .recorded(durationMs: Int(duration.seconds * 1_000), words: words)
        }
        if known > 0, url != nil { return voice }
        guard let words, !words.isEmpty else { return .recorded(durationMs: 0, words: nil) }
        return .recorded(durationMs: words.split(separator: " ").count * ListenBackPlanner.msPerWord, words: words)
    }
}

private extension SharedMarginAudio {
    /// The file a friend's Margin plays from, when it has one ready.
    var voiceURL: URL? {
        switch self {
        case .voiceFile(let url): url
        case .readingReady(_, let url): url
        default: nil
        }
    }
}
