import Foundation

/// The phone's side of the Watch contract (#2487 slice 1b; DESIGN section 4): messages from the Watch change the
/// store here, on the worker, and every answer carries the board. Spoken Margins themselves arrive as files and are
/// filed by `fileWatchInbox`; this handles everything else.
extension LiveSessionFileWorker {
    /// Applies one message from the Watch and returns the reply: the phone's clock, the board, and answers for
    /// Margins already filed. Safe to apply twice (each message travels on both lanes).
    public func applyWatch(_ envelope: WatchEnvelope, now: Date = Date()) -> WatchPhoneReply {
        let all = sessions()
        var answers: [WatchMarginAnswer] = []
        var changed: [LiveSession] = []
        switch envelope.message {
        case .hello(let holding):
            answers = holding.compactMap { answerForHeld(id: $0) ?? standingSpaceRefusal(id: $0) }
        case .marginDetails(let transfer):
            if let answer = answerForHeld(id: transfer.id) ?? standingSpaceRefusal(id: transfer.id) { answers = [answer] }
        case .sessionStart(let info):
            changed = LiveSessionWatchSessions.start(info, clock: envelope.clock, sessions: all, deletions: deletions, now: now)
        case let .sessionEnd(id, endedAt, stoppedAt):
            if let ended = LiveSessionWatchSessions.end(id: id, endedAt: endedAt, stoppedAt: stoppedAt, clock: envelope.clock, sessions: all) {
                changed = [ended]
            }
        case .sessionResume(let id):
            let asked = LiveSessionWatchSessions.phoneTime(envelope.sentAt, clock: envelope.clock).time
            if let resumed = LiveSessionWatchSessions.resume(id: id, at: min(asked, now), sessions: all) { changed = [resumed] }
        case .withdraw(let id):
            withdraw(watchMarginId: id)
        case .transport:
            break // the app runs it on the player; nothing here changes
        case .diagnostics:
            break // kept by the phone's receiver, which has the file; nothing in a session changes
        case .mark(let transfer):
            answers = [fileWatchMark(transfer, now: now)]
        case let .sessionClock(id, at, clockMs):
            if let set = LiveSessionWatchSessions.setClock(id: id, at: at, clockMs: clockMs, clock: envelope.clock, sessions: all) {
                changed = [set]
            }
        }
        if !changed.isEmpty {
            // A clock Set changes no start, end or resume: recording it as a lifecycle change would let a later End
            // saved by the screen be undone (#6527). `keepingUnseen` keeps the clock by its own stamp.
            let changesLifecycle = if case .sessionClock = envelope.message { false } else { true }
            for session in changed {
                if let before = all[session.id] { noteUnseen(from: before, to: session) }
                if changesLifecycle { unseenLifecycle[session.id] = Lifecycle(session) }
            }
            try? persist(changed)
        }
        return WatchPhoneReply(phoneTime: now, board: watchBoard(now: now), answers: answers)
    }

    /// The phone's view for the Watch, sent as the application context.
    public func watchBoard(now: Date = Date()) -> WatchBoard {
        LiveSessionWatchSessions.board(sessions: Array(sessions().values), now: now)
    }

    /// The answer for a Margin the Watch still holds: filed (with where, and only with its recording in place), refused
    /// because the listener deleted it here, or nil when the phone doesn't have it yet, so the Watch sends it again.
    func answerForHeld(id: String) -> WatchMarginAnswer? {
        let transfer = WatchMarginTransfer(id: id, wallStart: Date(timeIntervalSince1970: 1), durationMs: 0)
        let sha = openWatchInbox()?.entry(transfer.captureId)?.metadata.sha256 ?? ""
        return watchVerdict(for: transfer, expected: sha).answer
    }

    /// What the phone holds for one Watch Margin, decided in one order for every path that answers the Watch: a hello,
    /// a Margin's details, a fresh copy, a repeat of a capture already dealt with, and a repeat whose file is gone
    /// (#6532). The order:
    ///
    /// 1. Recorded as gone from its session (deleted, its session deleted, or moved onto an item; the store can't tell
    ///    which): refused, with words true for all three. First, because deleting a Margin or its session leaves its
    ///    recording file on disk (only photos are removed), so the file alone would say "already filed" for something
    ///    deleted.
    /// 2. Neither held by a session nor dealt with by the inbox: `.notHeld`, for the caller to file or refuse.
    /// 3. The recording in place with these bytes: "already filed". A Margin a session holds first gets its recording
    ///    put back from `source` when it went missing or is half a copy (`WatchRecordingHold.ensure`).
    /// 4. Other bytes in place: refused as a different copy, and the caller keeps the copy that arrived.
    /// 5. A session holds it but its recording is not in place: `.wait`, no answer, so the Watch sends it again.
    ///
    /// `expected` is the checksum the phone recorded for this capture (empty when it never kept one).
    func watchVerdict(
        for transfer: WatchMarginTransfer, expected: String, putBackFrom source: URL? = nil,
        status: WatchMarginReceipt.Status = .duplicate
    ) -> WatchVerdict {
        let captureId = transfer.captureId
        let receipt = WatchMarginReceipt(captureId: captureId, sha256: expected, status: status)
        if deletions.marginIds.contains(transfer.marginId) {
            // A move onto an item is recorded the same way as a delete, so the words fit both.
            return .answer(WatchMarginAnswer(receipt: receipt, outcome: .rejected, reason: WatchMarginAnswer.deletedOrMovedWords))
        }
        let holder = sessions().values.first { $0.margins.contains { $0.id == transfer.marginId } }
        if let holder, let mark = holder.margins.first(where: { $0.id == transfer.marginId }), mark.isBlindMark, mark.audioPath == nil {
            // A Watch Mark (#6527) has no recording, so nothing is put back or checked: held is filed. Through
            // `WatchRecordingHold.ensure` it would wait for a file that never comes, and the Watch would hold it for ever.
            return .answer(WatchMarginAnswer(
                receipt: WatchMarginReceipt(captureId: captureId, sha256: "", status: status), outcome: .alreadyFiled,
                sessionId: holder.id, filedIn: Self.name(of: holder), positionMs: mark.sessionOffsetMs
            ))
        }
        let entry = openWatchInbox()?.entry(captureId)
        let dealtWith = entry?.state == .incorporated
        guard holder != nil || dealtWith else { return .notHeld }
        let destination = recordingURL(for: transfer.audioPath)
        // Only a Margin a session holds gets a recording put back: one dealt with and held by none (refused, or on an
        // episode) is answered by what is there.
        let hold = holder == nil
            ? WatchRecordingHold.check(destination, expected: expected)
            : WatchRecordingHold.ensure(destination, from: source, expected: expected, watchSent: transfer.sha256)
        switch hold {
        case let .held(sha):
            let receipt = WatchMarginReceipt(captureId: captureId, sha256: sha, status: status)
            if holder == nil, entry?.placedOnItem == true {
                // Written onto the playing item: said as the first answer said it (#6552). Only this build sends an
                // "already filed" naming "this episode", and only with these bytes in place, so the Watch may trust it
                // after a refusal.
                return .answer(WatchMarginAnswer(
                    receipt: receipt, outcome: .alreadyFiled, filedIn: WatchMarginAnswer.thisEpisode, positionMs: entry?.itemPositionMs
                ))
            }
            return .answer(WatchMarginAnswer(
                receipt: receipt, outcome: .alreadyFiled,
                sessionId: holder?.id, filedIn: holder.map(Self.name(of:)),
                positionMs: holder?.margins.first { $0.id == transfer.marginId }?.sessionOffsetMs
            ))
        case .different:
            return .differentCopy(WatchMarginAnswer(receipt: receipt, outcome: .rejected, reason: WatchMarginAnswer.differentCopyWords))
        case .missing:
            return holder == nil ? .notHeld : .wait
        }
    }

    /// True when the phone filed this Watch recording onto an item rather than a session: the inbox records it as
    /// written onto the item (`completePlacement`, `placedOnItem`, #6552), no session holds it, and the listener hasn't
    /// deleted it here. A capture dealt with but refused carries no such mark, so a Watch Delete of it still records
    /// the deletion.
    public func isFiledOnItem(watchMarginId id: String) -> Bool {
        isFiledOnItem(WatchMarginTransfer(id: id, wallStart: Date(timeIntervalSince1970: 1), durationMs: 0))
    }

    private func isFiledOnItem(_ transfer: WatchMarginTransfer) -> Bool {
        let all = sessions() // loads the deletions too
        guard let entry = openWatchInbox()?.entry(transfer.captureId), entry.state == .incorporated, entry.placedOnItem == true,
              !deletions.marginIds.contains(transfer.marginId) else { return false }
        return !all.values.contains { $0.margins.contains { $0.id == transfer.marginId } }
    }

    /// The listener deleted a waiting Margin on the Watch: a copy that arrives later is refused, and one the phone
    /// already filed into a session not yet saved is taken out again.
    func withdraw(watchMarginId id: String) {
        let transfer = WatchMarginTransfer(id: id, wallStart: Date(timeIntervalSince1970: 1), durationMs: 0)
        let marginId = transfer.marginId
        // One the phone already put on an item stays: the Watch's Delete lets go of a copy it showed as still waiting,
        // never a Margin the listener can already hear on the item (#6521). It records no deletion either, so a later
        // move of that Margin is not refused.
        guard !isFiledOnItem(transfer) || wasRefusedForSpace(transfer) else { return }
        let all = sessions()
        deletions.marginIds.insert(marginId)
        try? collection?.saveDeletions(deletions)
        guard var holder = all.values.first(where: { $0.savedItemId == nil && $0.margins.contains { $0.id == marginId } }) else { return }
        scrub([marginId])
        holder.margins.removeAll { $0.id == marginId }
        noteUnseen(from: all[holder.id] ?? holder, to: holder)
        try? persist([holder])
    }
}

/// `LiveSessionFileWorker.watchVerdict`: what the phone can say about one Watch Margin from what it holds now.
enum WatchVerdict: Equatable {
    /// Final: "already filed" with the recording in place, or refused because the listener deleted it here.
    case answer(WatchMarginAnswer)
    /// Refused: another recording is in place. The phone keeps the copy that arrived.
    case differentCopy(WatchMarginAnswer)
    /// A session holds it but its recording is not in place: no answer yet, so the Watch sends it again.
    case wait
    /// Not held and not dealt with: the caller files it (a first arrival) or refuses it (a repeat).
    case notHeld

    var answer: WatchMarginAnswer? {
        switch self {
        case let .answer(answer), let .differentCopy(answer): answer
        case .wait, .notHeld: nil
        }
    }
}
