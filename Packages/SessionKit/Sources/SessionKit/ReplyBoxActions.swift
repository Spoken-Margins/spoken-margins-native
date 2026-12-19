import Foundation

/// The sender's two taps on an answer that came through a reply box (#4675, `docs/design/reply-mailbox.md` screens D and
/// E): stop answers through the link, and report the answer. Each sends one ``ReplyBoxRequests`` request through the
/// app's club transport and saves what it changed in the box's record. Hiding the answer is the app's (its
/// Hide-this-Margin store); ``ReplyBoxActions/ReportResult/hidesAnswer`` says when.
public struct ReplyBoxActions: Sendable {
    public enum StopResult: Equatable, Sendable {
        /// Stopped, or the box had already closed or ended: "Answers through this link are stopped."
        case stopped
        /// Offline, a server problem, or no such record: "Couldn't stop answers. Check your connection and try again."
        case failed
    }

    public enum ReportResult: Equatable, Sendable {
        /// The server filed it (`200`). `closeFailed` is true only when the listener asked to stop answers too and the
        /// close didn't go through; the report stands either way. `reasonOutstanding` keeps the sheet open for a
        /// written reason (a second report within 7 days).
        case filed(reference: String?, reasonOutstanding: Bool, closeFailed: Bool)
        /// `404`: the box ended more than 7 days ago, so nothing is left on the server.
        case boxEnded
        /// Offline, refused or no such record. Nothing is hidden or closed.
        case failed

        /// Whether the app hides the answer's Margins on this phone.
        public var hidesAnswer: Bool {
            switch self {
            case .filed, .boxEnded: true
            case .failed: false
            }
        }
    }

    /// The answers' small JSON bodies.
    static let maximumAnswerBytes = 4 << 10

    private let send: ClubClient.Send
    private let store: @Sendable () async throws -> any ReplyBoxStoring
    private let host: String
    private let now: @Sendable () -> Date

    /// `host` is the product host the transport sends to; an abuse-material report carries the box's link on it.
    public init(
        send: @escaping ClubClient.Send,
        store: @escaping @Sendable () async throws -> any ReplyBoxStoring,
        host: String,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.send = send
        self.store = store
        self.host = host
        self.now = now
    }

    /// The box and post an answer's layer came through, or nil when it came some other way. Only these layers show
    /// "Report this answer" and "Stop answers through this link" on their card.
    public static func answer(carrying layerId: String, in records: [ReplyBoxRecord]) -> (record: ReplyBoxRecord, seq: Int)? {
        for record in records {
            if let answer = record.answers.first(where: { $0.layerId == layerId }) { return (record, answer.seq) }
        }
        return nil
    }

    // MARK: Stop

    public func stop(boxId: String) async -> StopResult {
        guard let store = try? await store(), let record = Self.record(boxId, in: store) else { return .failed }
        return await close(record, in: store) ? .stopped : .failed
    }

    /// Sends the close and saves it as closed on success. A box the server no longer has counts as closed.
    private func close(_ record: ReplyBoxRecord, in store: any ReplyBoxStoring) async -> Bool {
        guard let request = try? ReplyBoxRequests.close(record),
              let response = try? await send(request, Self.maximumAnswerBytes),
              ReplyBoxRequests.closeOutcome(status: response.status) == .closed else { return false }
        let date = now()
        _ = try? store.updateReplyBox(id: record.boxId) { $0 = $0.markingClosed(at: date) }
        return true
    }

    // MARK: Report

    /// Reports post `seq` of the box. With `alsoStop`, a filed report then closes the box; a close that fails doesn't
    /// undo the report.
    public func report(
        boxId: String, seq: Int, category: ReplyReportCategory, reason: String?, alsoStop: Bool
    ) async -> ReportResult {
        guard let store = try? await store(), let record = Self.record(boxId, in: store),
              let request = try? ReplyBoxRequests.report(record, seq: seq, category: category, reason: reason, host: host),
              let response = try? await send(request, Self.maximumAnswerBytes) else { return .failed }
        switch ReplyBoxRequests.reportOutcome(status: response.status, body: response.body) {
        case .failed:
            return .failed
        case .boxEnded:
            let date = now()
            _ = try? store.updateReplyBox(id: boxId) { $0.ended = true; $0.lastChecked = date }
            return .boxEnded
        case .sent(let reference, let reasonOutstanding):
            var closeFailed = false
            if alsoStop, !record.closed {
                closeFailed = !(await close(record, in: store))
            }
            return .filed(reference: reference, reasonOutstanding: reasonOutstanding, closeFailed: closeFailed)
        }
    }

    /// Adds the written reason a second report owes. True when it went in.
    public func sendReason(boxId: String, reference: String, reason: String) async -> Bool {
        guard let store = try? await store(), let record = Self.record(boxId, in: store),
              let request = try? ReplyBoxRequests.reportReason(record, reference: reference, reason: reason),
              let response = try? await send(request, Self.maximumAnswerBytes) else { return false }
        return ReplyBoxRequests.reportReasonSucceeded(status: response.status)
    }

    private static func record(_ boxId: String, in store: any ReplyBoxStoring) -> ReplyBoxRecord? {
        (try? store.loadReplyBoxes())?.first { $0.boxId == boxId }
    }
}

/// A book club's Report sheet sends (#1799, Design on the issue, "Report sheet"): one friend's post ("Report this
/// Margin") or the whole club ("Report this club"), on the reply box's routes with the club's invite. Nothing is saved
/// here: the app marks a reported post skipped and hidden in the club's record (`ClubActions.markReported`), and a
/// club report shows as ended at the club's next check (`410`).
public struct ClubReportActions: Sendable {
    private let send: ClubClient.Send
    private let host: String

    /// `send` is the app's club transport behind the club consent; `host` is the product host it sends to, which an
    /// abuse-material report's link names.
    public init(send: @escaping ClubClient.Send, host: String) {
        self.send = send
        self.host = host
    }

    /// The post a friend's Margin on `layer` reports: the post whose packet made that layer, or nil when it is this
    /// phone's own, already reported, or not this club's. A later post that only carried the same Margins again names
    /// the same layer but made none, so it is never the one reported: a post with new Margins gets a layer of its own
    /// (`ImportedMarginResends.importLayer`), so reporting one post never hides another's Margins.
    public static func post(carrying layer: ImportedCommentaryLayer, in record: ClubRecord) -> Int? {
        guard let post = record.posts.first(where: {
            !$0.isOwn && $0.layerId == layer.id && $0.packageDigest == layer.packageDigest
        }), !record.reportedPostNumbers.contains(post.seq) else { return nil }
        return post.seq
    }

    /// Reports post `seq` of the club, or the whole club when `seq` is nil. Never `closeFailed`: a club has no toggle.
    public func report(
        _ invite: ClubInvite, post seq: Int?, category: ReplyReportCategory, reason: String?
    ) async -> ReplyBoxActions.ReportResult {
        guard let request = try? ReplyBoxRequests.report(invite: invite, post: seq, category: category, reason: reason, host: host),
              let response = try? await send(request, ReplyBoxActions.maximumAnswerBytes) else { return .failed }
        switch ReplyBoxRequests.clubReportOutcome(status: response.status, body: response.body) {
        case .failed: return .failed
        case .boxEnded: return .boxEnded
        case .sent(let reference, let reasonOutstanding):
            return .filed(reference: reference, reasonOutstanding: reasonOutstanding, closeFailed: false)
        }
    }

    /// Adds the written reason a second report owes. True when it went in.
    public func sendReason(_ invite: ClubInvite, post seq: Int?, reference: String, reason: String) async -> Bool {
        let request = ReplyBoxRequests.reportReason(invite: invite, reference: reference, reason: reason, sendsReadProof: seq != nil)
        guard let response = try? await send(request, ReplyBoxActions.maximumAnswerBytes) else { return false }
        return ReplyBoxRequests.reportReasonSucceeded(status: response.status)
    }
}

/// The Report this answer sheet's state (screen E): what is chosen, what the footer says, and what happens when a send
/// comes back. The sheet draws from it; the rules are host-tested here.
public struct ReplyReportForm: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case editing
        case sending
        /// Filed, but the server asks for a written reason: the next send goes to `report/reason`.
        case reasonOwed(reference: String, closeFailed: Bool)
    }

    /// What the sheet does when it closes: the banner to show and whether to hide the answer.
    public struct Completion: Equatable, Sendable {
        public let banner: String
        public let hidesAnswer: Bool
    }

    /// Whose words the closing banners use: a reply box's answer (screen E), or a book club's Margin or whole club
    /// (#1799). The rules are the same; a club has no "Also stop answers" toggle.
    public enum Purpose: Equatable, Sendable {
        case replyBoxAnswer
        case clubMargin
        case club
    }

    public let purpose: Purpose
    /// The reply box's answers were already stopped when the sheet opened (#6146): the toggle would close nothing.
    public let answersStopped: Bool

    public var category: ReplyReportCategory?
    public var reason = ""
    /// "Also stop answers through this link", on by default for a reply box. A club report has no such toggle.
    public var alsoStop: Bool
    public private(set) var phase: Phase = .editing
    /// "Couldn't send the report…" after a failed send, cleared by the next one.
    public private(set) var failed = false

    public init(purpose: Purpose = .replyBoxAnswer, answersStopped: Bool = false) {
        self.purpose = purpose
        self.answersStopped = answersStopped
        alsoStop = purpose == .replyBoxAnswer && !answersStopped
    }

    /// The sheet draws the "Also stop answers" toggle: a reply box whose answers still come in. A stopped box shows
    /// that it is stopped instead.
    public var offersAlsoStop: Bool { purpose == .replyBoxAnswer && !answersStopped }

    /// What a report sends as `alsoStop`: the toggle, and only where the sheet offers it.
    public var sendsAlsoStop: Bool { offersAlsoStop && alsoStop }

    /// Send Report is enabled once a category is chosen and nothing is in flight. A reason owed needs some words.
    public var canSend: Bool {
        switch phase {
        case .editing: category != nil
        case .sending: false
        case .reasonOwed: !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public var isSending: Bool { phase == .sending }

    /// The footer under the reason field, or nil.
    public var footer: String? {
        if failed { return ReplyArrivalWords.reportFailed }
        if case .reasonOwed = phase { return ReplyArrivalWords.reportReasonOutstanding }
        return nil
    }

    /// The reason to send, or nil when none was written.
    public var trimmedReason: String? {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Marks a send as started. Returns the phase it was sent from, so the caller knows which request to make.
    public mutating func beginSending() -> Phase? {
        guard canSend else { return nil }
        let from = phase
        phase = .sending
        failed = false
        return from
    }

    /// The report came back. Nil keeps the sheet open (a failure, or a reason owed); otherwise the sheet closes with
    /// the completion.
    public mutating func finishReport(_ result: ReplyBoxActions.ReportResult) -> Completion? {
        switch result {
        case .failed:
            phase = .editing
            failed = true
            return nil
        case .boxEnded:
            phase = .editing
            return Completion(banner: endedBanner, hidesAnswer: true)
        case .filed(let reference, let reasonOutstanding, let closeFailed):
            if reasonOutstanding, let reference {
                phase = .reasonOwed(reference: reference, closeFailed: closeFailed)
                return nil
            }
            phase = .editing
            return Completion(banner: sentBanner(reference: reference, closeFailed: closeFailed), hidesAnswer: true)
        }
    }

    /// The written reason came back. Nil keeps the sheet open with the failure footer.
    public mutating func finishReason(succeeded: Bool, reference: String, closeFailed: Bool) -> Completion? {
        guard succeeded else {
            phase = .reasonOwed(reference: reference, closeFailed: closeFailed)
            failed = true
            return nil
        }
        phase = .editing
        return Completion(banner: sentBanner(reference: reference, closeFailed: closeFailed), hidesAnswer: true)
    }

    /// Cancel. Once the report is filed (a reason owed), it stands: the sheet closes as if it were sent.
    public func cancelled() -> Completion? {
        guard case .reasonOwed(let reference, let closeFailed) = phase else { return nil }
        return Completion(banner: sentBanner(reference: reference, closeFailed: closeFailed), hidesAnswer: true)
    }

    // MARK: Banners

    /// "Hidden on this phone. The club has ended, so nothing of it is left on our server." A Margin report on a club
    /// the server no longer has (`404`) or already took down (`410`).
    public static let clubMarginEnded = "Hidden on this phone. The club has ended, so nothing of it is left on our server."
    /// A club report on a club that has already ended or been taken down.
    public static let clubAlreadyEnded = "This club has already ended."
    /// A club report the server filed but gave no reference for.
    public static let clubReportedNoReference = "Reported."

    private func sentBanner(reference: String?, closeFailed: Bool) -> String {
        switch purpose {
        case .replyBoxAnswer:
            return ReplyArrivalWords.reportSent(reference: reference, closeFailed: closeFailed)
        case .clubMargin, .club:
            let ref = reference?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ref.isEmpty ? Self.clubReportedNoReference : ClubWords.reported(reference: ref)
        }
    }

    private var endedBanner: String {
        switch purpose {
        case .replyBoxAnswer: ReplyArrivalWords.reportBoxEnded
        case .clubMargin: Self.clubMarginEnded
        case .club: Self.clubAlreadyEnded
        }
    }
}
