import Foundation
import SessionKit

// #4342: one pass that brings Zotero up to date with the listener's Margins on papers. It runs off the main actor, never
// touches playback, recording or the audio session, and writes only the sent-ledger file (never the Library).

/// Why a pass stopped before it finished. Whatever it had done is in the ledger.
public enum ZoteroPassStop: Equatable, Sendable {
    /// 403: Zotero stopped taking the key. The app records the refused key and sends nothing more with it.
    case keyRefused
    /// 429.
    case rateLimited(retryAfter: TimeInterval?)
    /// A reply carried `Backoff`.
    case backoff(TimeInterval)
    case offline
    /// Another HTTP status.
    case http(Int)
    /// A reply the app couldn't read.
    case unreadableReply

    /// How long to wait before the next pass, when Zotero said.
    public var wait: TimeInterval? {
        switch self {
        case .rateLimited(let seconds): return seconds
        case .backoff(let seconds): return seconds
        default: return nil
        }
    }

    init(_ error: ZoteroAPIError) {
        switch error {
        case .keyRefused: self = .keyRefused
        case .rateLimited(let seconds): self = .rateLimited(retryAfter: seconds)
        case .offline: self = .offline
        case .http(let code): self = .http(code)
        case .preconditionFailed: self = .http(412)
        case .notFound: self = .http(404)
        case .unreadableReply: self = .unreadableReply
        }
    }
}

/// Notes done of those this pass creates or updates, for "Sending · 1 of 12".
public struct ZoteroPassProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

/// What one pass did.
public struct ZoteroPassOutcome: Equatable, Sendable {
    public var created = 0
    public var updated = 0
    /// Notes found in Zotero by their `ref` (a write whose reply was lost, or a reinstall).
    public var adopted = 0
    /// Notes Zotero refused in a batch.
    public var refusedNotes = 0
    /// Nil when the pass ran to the end.
    public var stop: ZoteroPassStop?

    public init() {}

    /// The pass created or updated a note: the caption says "sent".
    public var sentSomething: Bool { created + updated > 0 }
}

public enum ZoteroNoteSyncPass {
    /// Waits between searches for a paper that wasn't found: 10 minutes, then 1 hour, then 24 hours.
    public static let searchWaits: [TimeInterval] = [10 * 60, 60 * 60, 24 * 60 * 60]
    /// Refusals in a row that set a paper aside, and for how long.
    public static let refusalLimit = 3
    public static let refusalPause: TimeInterval = 24 * 60 * 60
    /// Updated notes between ledger writes; the pass writes it at its end too.
    public static let updateSaveInterval = 10

    /// Runs one pass for `api.userID`'s account, in this order: match the papers whose search is due; fold in the
    /// gathered Margins; adopt the app's notes already in Zotero; create notes in batches of 50; update changed notes.
    ///
    /// It stops at `keyRefused`, `rateLimited`, `Backoff`, `offline` or a 5xx (see `ZoteroPassOutcome.stop`); a note
    /// Zotero refuses (another 4xx) counts against its paper and the pass goes on. It asks `keyIsCurrent` before each
    /// batch (Disconnect or a new key ends the pass with `CancellationError`) and honours task cancellation. It writes
    /// the ledger after each create batch, after every `updateSaveInterval` updated notes, and at the end of the pass
    /// however it ends (a stop, cancellation or an unexpected error included). It throws
    /// `ZoteroSentLedger.LedgerError.unreadable` when the ledger can't be read, before any request.
    public static func run(
        gathering: ZoteroGathering, api: ZoteroNotesAPI, ledger: ZoteroSentLedger,
        now: @escaping @Sendable () -> Date = { Date() }, batchSize: Int = ZoteroNotesAPI.maximumBatch,
        keyIsCurrent: @escaping @Sendable () -> Bool = { true },
        progress: @escaping @Sendable (ZoteroPassProgress) -> Void = { _ in }
    ) async throws -> ZoteroPassOutcome {
        var pass = Pass(
            api: api, ledger: ledger, now: now, batchSize: max(1, min(batchSize, ZoteroNotesAPI.maximumBatch)),
            keyIsCurrent: keyIsCurrent, progress: progress, account: try ledger.account(userID: api.userID)
        )
        try pass.reconcile(gathering)
        do {
            try await pass.match()
            try await pass.adopt()
            try await pass.create()
            try await pass.updateChanged()
        } catch let error as ZoteroAPIError {
            pass.outcome.stop = ZoteroPassStop(error)
        } catch let stop as BackoffStop {
            pass.outcome.stop = .backoff(stop.seconds)
        } catch {
            // Cancellation, Disconnect or anything unexpected: what went to Zotero is recorded before the error goes on,
            // so the next pass neither sends it twice nor loses an update's new version.
            try? pass.save()
            throw error
        }
        if pass.outcome.stop == nil { pass.account.lastCheckedAt = now() }
        if pass.outcome.sentSomething { pass.account.lastSentAt = now() }
        try pass.save()
        return pass.outcome
    }

    struct BackoffStop: Error { var seconds: TimeInterval }

    struct Pass {
        let api: ZoteroNotesAPI
        let ledger: ZoteroSentLedger
        let now: @Sendable () -> Date
        let batchSize: Int
        let keyIsCurrent: @Sendable () -> Bool
        let progress: @Sendable (ZoteroPassProgress) -> Void
        var account: ZoteroLedgerAccount
        var outcome = ZoteroPassOutcome()
        var bodies: [String: ZoteroNoteBody] = [:]
        var progressDone = 0
        var progressTotal = 0

        init(
            api: ZoteroNotesAPI, ledger: ZoteroSentLedger, now: @escaping @Sendable () -> Date, batchSize: Int,
            keyIsCurrent: @escaping @Sendable () -> Bool, progress: @escaping @Sendable (ZoteroPassProgress) -> Void,
            account: ZoteroLedgerAccount
        ) {
            self.api = api
            self.ledger = ledger
            self.now = now
            self.batchSize = batchSize
            self.keyIsCurrent = keyIsCurrent
            self.progress = progress
            self.account = account
        }

        // MARK: Ledger

        /// Writes the pass's account, keeping what the screens changed meanwhile: the first-send answer and an added DOI.
        mutating func save() throws {
            let local = account
            account = try ledger.update(userID: api.userID) { fresh in
                var merged = local
                merged.firstSendAnswered = local.firstSendAnswered || fresh.firstSendAnswered
                for (itemId, paper) in fresh.papers where paper.addedDOI != nil && paper.addedDOI != local.papers[itemId]?.addedDOI {
                    guard var mine = merged.papers[itemId] else { continue }
                    mine.addedDOI = paper.addedDOI
                    mine.skip = nil
                    mine.parentKey = nil
                    mine.nextSearchAt = nil
                    mine.searchCount = 0
                    merged.papers[itemId] = mine
                }
                fresh = merged
                return merged
            }
        }

        // MARK: Gather

        /// Folds the gathered Margins and papers into the account. A new Margin, or a changed DOI, makes its paper's search
        /// due at once; a pending note whose Margin went away is forgotten; a sent one is marked as on a deleted Margin.
        mutating func reconcile(_ gathering: ZoteroGathering) throws {
            for (itemId, paper) in gathering.papers {
                var record = account.papers[itemId] ?? ZoteroPaperRecord(title: paper.title, isPDF: paper.isPDF)
                let identityChanged = record.doi != paper.doi || record.arxivId != paper.arxivId
                record.title = paper.title
                record.authors = paper.authors
                record.year = paper.year
                record.doi = paper.doi
                record.arxivId = paper.arxivId
                record.isPDF = paper.isPDF
                if identityChanged, account.papers[itemId] != nil {
                    record.parentKey = nil
                    record.skip = nil
                    record.nextSearchAt = nil
                    record.searchCount = 0
                }
                if !record.hasIdentifier {
                    record.skip = .noDOI
                    record.parentKey = nil
                } else if record.skip == .noDOI {
                    record.skip = nil
                }
                account.papers[itemId] = record
            }
            let gathered = Set(gathering.margins.map(\.key))
            for margin in gathering.margins {
                let body = ZoteroNoteBody(margin: margin)
                bodies[margin.key] = body
                let preview = String(margin.words.prefix(280))
                if var record = account.notes[margin.key] {
                    record.itemId = margin.itemId
                    record.inputsDigest = body.digest
                    record.page = margin.page
                    record.preview = preview
                    record.marginGone = nil
                    account.notes[margin.key] = record
                } else {
                    account.notes[margin.key] = ZoteroNoteRecord(
                        itemId: margin.itemId, inputsDigest: body.digest, state: .pending, page: margin.page, preview: preview
                    )
                    if var paper = account.papers[margin.itemId], paper.parentKey == nil {
                        paper.nextSearchAt = nil
                        paper.searchCount = 0
                        account.papers[margin.itemId] = paper
                    }
                }
            }
            for (key, record) in account.notes where !gathered.contains(key) {
                if record.state == .pending {
                    account.notes[key] = nil
                } else if record.marginGone != true {
                    account.notes[key]?.marginGone = true
                }
            }
        }

        /// The one rule for which papers a pass looks at in Zotero. A note that is neither in Zotero nor finished is
        /// `pending` (written by `create` once its paper has an entry) or `needsCheck` (read by `check`). So a paper is due,
        /// once its wait is over, when it has a `needsCheck` note, matched or not, or a `pending` note and no entry. Every
        /// other place a non-finished note can sit is a paper on Skipped (`ZoteroSyncReport.shown`). The switch is
        /// exhaustive so a new state can't be added without deciding which pass revisits it;
        /// `testEveryNoteStateEndsSentShownOrSkipped` holds the rule.
        private func isDue(_ itemId: String, _ paper: ZoteroPaperRecord, at date: Date) -> Bool {
            guard paper.hasIdentifier, paper.skip != .refused, (paper.nextSearchAt ?? .distantPast) <= date else { return false }
            var pending = false
            var toCheck = false
            for note in account.notes.values where note.itemId == itemId {
                switch note.state {
                case .pending: pending = true
                case .needsCheck: toCheck = true
                case .sent, .changedInZotero, .deletedInZotero: break
                }
            }
            return toCheck || (pending && paper.parentKey == nil)
        }

        /// Notes whose entry left My Library, read again whenever their paper is due.
        private func notesToCheck(_ itemId: String) -> [String] {
            account.notes.filter { $0.value.itemId == itemId && $0.value.state == .needsCheck }.map(\.key).sorted()
        }

        private func checkStillCurrent() throws {
            try Task.checkCancellation()
            guard keyIsCurrent() else { throw CancellationError() }
        }

        private mutating func stopOnBackoff(_ seconds: TimeInterval?) throws {
            if let seconds { throw BackoffStop(seconds: seconds) }
        }

        // MARK: Match

        mutating func match() async throws {
            let date = now()
            for (itemId, paper) in account.papers where paper.skip == .refused && (paper.refusedUntil ?? .distantPast) <= date {
                account.papers[itemId]?.skip = nil
                account.papers[itemId]?.refusals = 0
                account.papers[itemId]?.refusedUntil = nil
            }
            var due = account.papers.filter { isDue($0.key, $0.value, at: date) }.map(\.key).sorted()
            guard !due.isEmpty else { return }
            try checkStillCurrent()
            let refreshed = try await ZoteroPaperMatch.refresh(account.library, api: api)
            account.library = refreshed.index
            if !refreshed.deleted.isEmpty {
                for (itemId, paper) in account.papers {
                    guard let parent = paper.parentKey, refreshed.deleted.contains(parent) else { continue }
                    account.papers[itemId]?.parentKey = nil
                    account.papers[itemId]?.nextSearchAt = nil
                    // Not gone for good: the entry may come back from the trash, or have been merged into another
                    // entry that now holds its notes. They are read again below.
                    for (key, note) in account.notes where note.parentKey == parent && note.isInZotero {
                        account.notes[key]?.state = .needsCheck
                    }
                    // Its entry is gone: it is matched again now, like any paper whose search is due.
                    if !due.contains(itemId) { due.append(itemId) }
                }
            }
            let index = refreshed.index
            if index.isComplete {
                for itemId in due {
                    // A matched paper is due only to read its notes to check, below; its entry stands.
                    guard var paper = account.papers[itemId], paper.parentKey == nil else { continue }
                    switch ZoteroPaperMatch.match(doi: paper.effectiveDOI, arxivId: paper.arxivId, in: index) {
                    case .single(let key):
                        paper.parentKey = key
                        paper.skip = nil
                        paper.entryCount = nil
                        paper.searchCount = 0
                        paper.nextSearchAt = nil
                    case .none:
                        paper.skip = .notInMyLibrary
                        paper.entryCount = nil
                        missed(&paper, at: date)
                    case .several(let count):
                        paper.skip = .severalEntries
                        paper.entryCount = count
                        missed(&paper, at: date)
                    }
                    account.papers[itemId] = paper
                }
            }
            var entries: [String: Bool] = [:]
            for itemId in due {
                for key in notesToCheck(itemId) {
                    try checkStillCurrent()
                    try await check(key, entries: &entries)
                }
            }
            try save()
            try stopOnBackoff(refreshed.backoff)
        }

        /// Reads a note whose entry left My Library. Missing, or trashed on its own under its paper's live entry: deleted
        /// in Zotero, never recreated. Alive under a live entry (the same one restored, or the one it was merged into):
        /// counted again, `sent` or `changedInZotero` by its words, and its paper is matched to that entry when the
        /// search found none. Under an entry still in the trash (or gone) while the paper matches another live entry (the
        /// listener saved the paper again): `pending`, so the Margin is written on that entry; the old note stays in the
        /// trash. Under an entry still in the trash with no other entry matched: left to the paper's next search.
        private mutating func check(_ key: String, entries: inout [String: Bool]) async throws {
            guard var note = account.notes[key], let noteKey = note.noteKey else {
                // Never reached Zotero: it waits to be sent like any other.
                account.notes[key]?.state = .pending
                return
            }
            let reply: ZoteroNoteRecordReply
            do {
                reply = try await api.note(key: noteKey)
            } catch ZoteroAPIError.notFound {
                note.state = .deletedInZotero
                account.notes[key] = note
                return
            }
            guard var paper = account.papers[note.itemId], let parent = reply.parentItem else {
                // A note with no entry is no longer the app's to keep up to date.
                note.state = .deletedInZotero
                account.notes[key] = note
                return
            }
            let parentIsLive: Bool
            if parent == paper.parentKey {
                parentIsLive = true
            } else if let known = entries[parent] {
                parentIsLive = known
            } else {
                do {
                    parentIsLive = try await !api.note(key: parent).deleted
                } catch ZoteroAPIError.notFound {
                    parentIsLive = false
                }
                entries[parent] = parentIsLive
            }
            guard parentIsLive else {
                guard let current = paper.parentKey, current != parent else { return }
                if note.marginGone == true {
                    // Nothing to write on the new entry: the Margin is gone too.
                    account.notes[key] = nil
                    return
                }
                note.leftNoteKey = noteKey
                note.noteKey = nil
                note.parentKey = nil
                note.version = nil
                note.sentAt = nil
                note.sentPlainDigest = nil
                note.state = .pending
                account.notes[key] = note
                return
            }
            if reply.deleted {
                note.state = .deletedInZotero
                account.notes[key] = note
                return
            }
            let digest = ListeningEdition.digest(ZoteroNotePlainText.plain(reply.html))
            note.state = digest == note.sentPlainDigest ? .sent : .changedInZotero
            note.parentKey = parent
            note.version = reply.version
            account.notes[key] = note
            if paper.parentKey == nil {
                paper.parentKey = parent
                paper.skip = nil
                paper.entryCount = nil
                paper.searchCount = 0
                paper.nextSearchAt = nil
                account.papers[note.itemId] = paper
            }
        }

        private func missed(_ paper: inout ZoteroPaperRecord, at date: Date) {
            paper.searchCount += 1
            let wait = ZoteroNoteSyncPass.searchWaits[min(paper.searchCount, ZoteroNoteSyncPass.searchWaits.count) - 1]
            paper.nextSearchAt = date.addingTimeInterval(wait)
        }

        // MARK: Adopt

        private func creatable() -> [(key: String, parent: String)] {
            account.notes.compactMap { key, note -> (String, String)? in
                guard note.state == .pending, bodies[key] != nil, let paper = account.papers[note.itemId],
                      paper.skip != .refused, let parent = paper.parentKey else { return nil }
                return (key, parent)
            }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        }

        /// Notes the app wrote whose reply never came back (the app left mid-batch), or that a reinstall forgot, are
        /// found by the `ref` on their last line among the notes tagged "Spoken Margins", and taken over instead of
        /// written again.
        mutating func adopt() async throws {
            let pending = creatable()
            guard !pending.isEmpty else { return }
            try checkStillCurrent()
            var wanted: [String: String] = [:]
            for (key, _) in pending {
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                wanted[ZoteroNoteBody.ref(sessionId: parts[0], marginId: parts[1])] = key
            }
            var start = 0
            var backoff: TimeInterval?
            for _ in 0..<100 {
                let page = try await api.taggedNotes(start: start)
                if let seconds = page.backoff { backoff = max(backoff ?? 0, seconds) }
                for note in page.rows where note.tags.contains(ZoteroNoteBody.tag) {
                    let plain = ZoteroNotePlainText.plain(note.html)
                    guard let ref = ZoteroNoteBody.ref(inPlainText: plain), let key = wanted[ref],
                          var record = account.notes[key] else { continue }
                    // A Margin whose note was left in a trashed entry takes a note only from its paper's current entry.
                    if record.leftNoteKey != nil, note.parentItem != account.papers[record.itemId]?.parentKey { continue }
                    wanted[ref] = nil
                    let digest = ListeningEdition.digest(plain)
                    record.noteKey = note.key
                    record.version = note.version
                    record.parentKey = note.parentItem
                    record.sentPlainDigest = digest
                    record.sentAt = now()
                    record.state = digest == record.inputsDigest ? .sent : .changedInZotero
                    account.notes[key] = record
                    outcome.adopted += 1
                }
                start += page.rows.count
                if page.rows.count < ZoteroNotesAPI.pageSize || start >= (page.total ?? start) || wanted.isEmpty { break }
            }
            if outcome.adopted > 0 || backoff != nil { try save() }
            try stopOnBackoff(backoff)
        }

        // MARK: Create

        private func updatable() -> [String] {
            account.notes.compactMap { key, note -> String? in
                guard note.state == .sent, note.noteKey != nil, note.marginGone != true, bodies[key] != nil,
                      account.papers[note.itemId]?.skip != .refused else { return nil }
                if note.inputsDigest != note.sentPlainDigest { return key }
                if let parent = account.papers[note.itemId]?.parentKey, parent != note.parentKey { return key }
                return nil
            }.sorted()
        }

        mutating func create() async throws {
            let pending = creatable()
            progressTotal = pending.count + updatable().count
            progressDone = 0
            if progressTotal > 0 { progress(ZoteroPassProgress(done: 0, total: progressTotal)) }
            for start in stride(from: 0, to: pending.count, by: batchSize) {
                try checkStillCurrent()
                let batch = Array(pending[start..<min(start + batchSize, pending.count)]).filter { entry in
                    // A batch before this one may have set the paper aside or cleared its entry.
                    guard let note = account.notes[entry.key], let paper = account.papers[note.itemId] else { return false }
                    return note.state == .pending && paper.skip != .refused && paper.parentKey == entry.parent
                }
                guard !batch.isEmpty else { continue }
                let reply = try await api.createNotes(batch.map { ZoteroNewNote(parentKey: $0.parent, html: bodies[$0.key]!.html) })
                let date = now()
                for index in batch.indices {
                    let (key, parent) = batch[index]
                    guard var note = account.notes[key], var paper = account.papers[note.itemId] else { continue }
                    if let created = reply.created[index] {
                        note.noteKey = created.key
                        note.version = created.version
                        note.parentKey = parent
                        note.sentAt = date
                        note.sentPlainDigest = note.inputsDigest
                        note.state = .sent
                        paper.refusals = 0
                        outcome.created += 1
                    } else {
                        // Refused, or missing from the reply: it stays pending and counts against its paper.
                        outcome.refusedNotes += 1
                        paper.refusals += 1
                        if let code = reply.failed[index]?.code, code == 400 || code == 409 {
                            paper.parentKey = nil
                            paper.nextSearchAt = nil
                        }
                        if paper.refusals >= ZoteroNoteSyncPass.refusalLimit {
                            paper.skip = .refused
                            paper.refusedUntil = date.addingTimeInterval(ZoteroNoteSyncPass.refusalPause)
                        }
                    }
                    account.notes[key] = note
                    account.papers[note.itemId] = paper
                }
                progressDone += batch.count
                progress(ZoteroPassProgress(done: min(progressDone, progressTotal), total: progressTotal))
                try save()
                try stopOnBackoff(reply.backoff)
            }
        }

        // MARK: Update

        mutating func updateChanged() async throws {
            var unsaved = 0
            for key in updatable() {
                try checkStillCurrent()
                guard var note = account.notes[key], let noteKey = note.noteKey, let body = bodies[key] else { continue }
                let paperParent = account.papers[note.itemId]?.parentKey
                let move = paperParent.flatMap { $0 != note.parentKey ? $0 : nil }
                var backoff: TimeInterval?
                do {
                    let sent = try await sendUpdate(&note, noteKey: noteKey, html: body.html, move: move)
                    if sent.updated {
                        backoff = sent.backoff
                        outcome.updated += 1
                        account.papers[note.itemId]?.refusals = 0
                    }
                } catch ZoteroAPIError.notFound {
                    // Deleted in Zotero: never recreated.
                    note.state = .deletedInZotero
                } catch ZoteroAPIError.preconditionFailed {
                    // Stale twice in a row: left for the next pass.
                } catch ZoteroAPIError.http(let code) where (400..<500).contains(code) {
                    // Zotero refused this one note (400, 413, …): it counts against its paper, as a refused create does,
                    // and the pass goes on, so one bad note never holds back the updates after it. (403 and 429 arrive as
                    // `keyRefused` and `rateLimited` and stop the pass; so do a 5xx, `offline` and `Backoff`.)
                    outcome.refusedNotes += 1
                    if var paper = account.papers[note.itemId] {
                        paper.refusals += 1
                        if paper.refusals >= ZoteroNoteSyncPass.refusalLimit {
                            paper.skip = .refused
                            paper.refusedUntil = now().addingTimeInterval(ZoteroNoteSyncPass.refusalPause)
                        }
                        account.papers[note.itemId] = paper
                    }
                }
                account.notes[key] = note
                progressDone += 1
                progress(ZoteroPassProgress(done: min(progressDone, progressTotal), total: progressTotal))
                unsaved += 1
                if unsaved >= ZoteroNoteSyncPass.updateSaveInterval {
                    try save()
                    unsaved = 0
                }
                // A stop thrown here is caught by `run`, which writes the ledger.
                try stopOnBackoff(backoff)
            }
        }

        /// Sends a sent note's new words (and moves it to `move`), only if Zotero still holds what the app last wrote.
        /// Returns `updated: false`, with the note marked `changedInZotero`, when the listener edited it there.
        private func sendUpdate(
            _ note: inout ZoteroNoteRecord, noteKey: String, html: String, move: String?
        ) async throws -> (updated: Bool, backoff: TimeInterval?) {
            var version = note.version
            if version == nil {
                let current = try await api.note(key: noteKey)
                guard ListeningEdition.digest(ZoteroNotePlainText.plain(current.html)) == note.sentPlainDigest else {
                    note.state = .changedInZotero
                    return (false, nil)
                }
                version = current.version
            }
            var result: (version: Int?, backoff: TimeInterval?)
            do {
                result = try await api.updateNote(key: noteKey, html: html, version: version ?? 0, parentKey: move)
            } catch ZoteroAPIError.preconditionFailed {
                // Stale version: retry once if the note still says what the app last wrote; else the listener edited it
                // in Zotero, and their edit wins.
                let current = try await api.note(key: noteKey)
                guard ListeningEdition.digest(ZoteroNotePlainText.plain(current.html)) == note.sentPlainDigest else {
                    note.state = .changedInZotero
                    note.version = current.version
                    return (false, nil)
                }
                result = try await api.updateNote(key: noteKey, html: html, version: current.version ?? 0, parentKey: move)
            }
            note.version = result.version
            note.sentPlainDigest = note.inputsDigest
            note.parentKey = move ?? note.parentKey
            note.sentAt = now()
            return (true, result.backoff)
        }
    }
}
