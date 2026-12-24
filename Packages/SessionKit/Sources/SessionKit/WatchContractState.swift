import Foundation

// The Watch's two state machines (#2487 slice 1b), pure so they are host-tested in SessionKit and compiled straight
// into the Watch app (Foundation only, like WatchContract.swift). The Watch app wraps them with WatchConnectivity,
// the recorder and a file on disk; every decision is made here.

/// What the Watch holds until the phone says "filed" (DESIGN section 4 points 2 and 3; WATCH.md 2.6 and 3.6).
///
/// - A recording stays until an answer for its exact id confirms the phone holds the same bytes and filed them.
/// - An unanswered Margin is sent again after `retryAfter` once WatchConnectivity no longer holds it, and at once
///   after a "hello" that didn't answer it. A failed transfer goes back to "saved" and is sent again.
/// - Answers can be lost, repeated, or arrive out of order: "filed" is final, a later rejection of the same id never
///   undoes it, and an answer for a Margin the Watch no longer holds (filed, or deleted here) changes nothing.
/// - A rejection whose bytes arrived (the listener deleted it on the iPhone) waits with Retry and Delete. A damaged
///   transfer is sent again on its own. After a rejection, only a filing that names its session lets go (#6532).
public struct WatchMarginLedger: Codable, Equatable, Sendable {
    public enum Status: Codable, Equatable, Sendable {
        /// Closed and safe on the Watch; not handed to WatchConnectivity yet, or the last try failed.
        case saved
        /// Handed to WatchConnectivity at this time (the Watch's clock), with no answer yet.
        case sent(at: Date)
        /// The phone answered that it can't file it, in plain words. Waits for Retry or Delete.
        case rejected(reason: String)
    }

    public struct Held: Codable, Equatable, Sendable, Identifiable {
        /// What the Watch holds (#6527): a spoken Margin with its recording, or a Mark, which has none.
        public enum Kind: String, Codable, Equatable, Sendable {
            case margin
            case mark
        }

        public var transfer: WatchMarginTransfer
        /// The recording's file name in the Watch's recordings folder. A Mark's names no file that exists
        /// (`<id>.mark`), never an empty name, which resolves to the recordings folder itself: a build that doesn't know
        /// Marks then finds no file to send or remove, and every file operation here asks `recordingFileName` instead.
        public var fileName: String
        public var status: Status
        /// When it was saved, by the Watch's clock.
        public var savedAt: Date
        public var lastError: String?
        /// The phone's last refusal, kept through Retry (#6532). After one, an "already filed" that names no session is
        /// what a phone before #6532 said for a recording it had thrown away at the refusal, so it is no proof the phone
        /// holds it. Absent in state saved by an earlier build.
        public var refusedFor: String?
        /// Absent in every row saved before #6527, and for a spoken Margin: those read as a Margin.
        public var kind: Kind?
        /// Sends since the phone last filed or refused it, or the listener tapped Retry: the backoff's count (#6551).
        /// Absent in rows saved by an earlier build, which read as 0.
        public var unansweredSends: Int?

        public var id: String { transfer.id }

        public var isMark: Bool { kind == .mark }

        /// The recording to send or remove, or nil for a Mark, which has none. Every file operation reads this.
        public var recordingFileName: String? { isMark ? nil : fileName }
    }

    /// A Margin the phone filed: kept, without audio, so the Watch can say where it went.
    public struct Filed: Codable, Equatable, Sendable, Identifiable {
        /// Where the phone put it, for the one line above the Watch's buttons (#6552).
        public enum Place: String, Codable, Equatable, Sendable {
            /// On the item the phone was playing: "On this episode".
            case item
            /// In a named session: "On the session".
            case session
            /// In a quick session.
            case quick
            /// The phone named no place ("Filed in your iPhone").
            case unknown

            /// Read from the phone's answer. Phones before #6552 said "what was playing" for the item too.
            public init(answer: WatchMarginAnswer) {
                self.init(sessionId: answer.sessionId, filedIn: answer.filedIn)
            }

            init(sessionId: String?, filedIn: String?) {
                let place = filedIn?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                if place == WatchMarginAnswer.quickSession {
                    self = .quick
                } else if sessionId != nil {
                    self = .session
                } else if place == WatchMarginAnswer.thisEpisode || place == "what was playing" {
                    self = .item
                } else {
                    self = .unknown
                }
            }
        }

        public var id: String
        /// The full sentence: "Filed in this episode, about 12:30".
        public var words: String
        public var sessionId: String?
        public var filedAt: Date
        /// Absent in a record saved by a build before #6552: `resolvedPlace` reads it from the words then.
        public var place: Place?
        public var positionMs: Int?

        public init(
            id: String, words: String, sessionId: String?, filedAt: Date, place: Place? = nil, positionMs: Int? = nil
        ) {
            self.id = id
            self.words = words
            self.sessionId = sessionId
            self.filedAt = filedAt
            self.place = place
            self.positionMs = positionMs
        }

        private enum CodingKeys: String, CodingKey {
            case id, words, sessionId, filedAt, place, positionMs
        }

        /// The new fields are read leniently: a place a later build adds reads as unknown, never costs the row.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            words = try container.decode(String.self, forKey: .words)
            sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
            filedAt = try container.decode(Date.self, forKey: .filedAt)
            if let raw = try? container.decodeIfPresent(String.self, forKey: .place) {
                place = Place(rawValue: raw) ?? .unknown
            } else {
                place = nil
            }
            positionMs = try? container.decodeIfPresent(Int.self, forKey: .positionMs)
        }

        /// Where it went, for a record of any age: the saved place, else read from the sentence an older build kept.
        public var resolvedPlace: Place {
            if let place { return place }
            let prefix = "Filed in "
            var named = words.hasPrefix(prefix) ? String(words.dropFirst(prefix.count)) : words
            if let comma = named.range(of: ", about ") { named = String(named[..<comma.lowerBound]) }
            return Place(sessionId: sessionId, filedIn: named)
        }
    }

    /// The one line above the Watch's buttons while the last Margin is news (#6552): short words that echo the button
    /// it landed on, a time pinned to the right, a symbol whose shape carries the state, and the tint of that button's
    /// plate for the symbol only (the words carry the meaning; the owner is red-green colour-blind). VoiceOver reads
    /// `spoken`, the full sentence.
    public struct Headline: Equatable, Sendable {
        public enum Tint: Equatable, Sendable {
            /// The "On this episode" plate's header colour.
            case episode
            /// The "On the session" plate's header colour.
            case session
            /// The ordinary text colour.
            case plain
        }

        public var words: String
        /// "12:30", or nil when the phone gave no position (or for a quick session).
        public var time: String?
        public var symbol: String
        public var tint: Tint
        public var spoken: String
    }

    /// What the Watch shows for one Margin, in words and an icon shape (never colour alone).
    public enum Display: Equatable, Sendable {
        case savedOnWatch
        case waitingForIPhone
        case filed(String)
        case couldNotFile(String)

        public var words: String {
            switch self {
            case .savedOnWatch: "Saved on Watch"
            case .waitingForIPhone: "Waiting for iPhone"
            case .filed(let words): words
            case .couldNotFile(let reason): "Not filed: \(reason)"
            }
        }

        /// An SF Symbol whose shape carries the state.
        public var symbol: String {
            switch self {
            case .savedOnWatch: "applewatch"
            case .waitingForIPhone: "hourglass"
            case .filed: "checkmark.circle"
            case .couldNotFile: "exclamationmark.triangle"
            }
        }
    }

    /// What applying an answer did, for the app to act on.
    public enum Effect: Equatable, Sendable {
        /// Nothing held by that id: already filed, deleted here, or never recorded on this Watch.
        case ignored
        /// The phone filed it: delete this recording file.
        case filed(fileName: String)
        /// The phone filed a Mark (#6527): there is no file to delete.
        case filedMark
        /// The transfer was damaged: it is sent again on the next turn.
        case willResend
        /// The phone refused it: it waits with Retry and Delete.
        case rejected
    }

    public private(set) var held: [Held] = []
    public private(set) var filed: [Filed] = []
    /// Ids the listener deleted here, so a late answer or a hello never brings one back. The newest 500.
    public private(set) var deleted: [String] = []
    /// How many recent filed records to keep for display.
    public static let filedKept = 20

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case held, filed, deleted
    }

    /// Reads the saved ledger and drops what the Watch can't show: a Margin with no id, a second record of an id, a
    /// filed record that repeats an id or one the Watch still holds. A list row needs a unique id, and a saved record
    /// the Watch can't use must cost one row, not the app (#2964). A missing list reads as empty. A row that doesn't
    /// decode costs that row only, never the list (#6549): a held recording whose row is lost comes back as an orphan.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var seen = Set<String>()
        held = WatchStateDecoding.rows(Held.self, in: container, forKey: .held, decoder: decoder).filter { item in
            !item.id.isEmpty && seen.insert(item.id).inserted
        }
        // A build before #6532 kept a refusal only as the status: keep it through the next Retry too.
        for index in held.indices where held[index].refusedFor == nil {
            if case let .rejected(reason) = held[index].status { held[index].refusedFor = reason }
        }
        filed = WatchStateDecoding.rows(Filed.self, in: container, forKey: .filed, decoder: decoder).filter { item in
            !item.id.isEmpty && seen.insert(item.id).inserted
        }
        deleted = Array(WatchStateDecoding.rows(String.self, in: container, forKey: .deleted, decoder: decoder).suffix(500))
    }

    public func held(_ id: String) -> Held? { held.first { $0.id == id } }

    /// The ids the Watch still holds, for "hello".
    public var holdingIds: [String] { held.map(\.id) }

    /// The phone filed it, or the listener deleted it here, and the Watch holds it no more: a recording left on disk
    /// with this id is spare. One the app ended before removing is cleared at the next launch (#6521).
    public func isSettled(_ id: String) -> Bool {
        held(id) == nil && (filed.contains { $0.id == id } || deleted.contains(id))
    }

    /// Margins not yet filed: the "1 waiting" count on Home. Marks count too (#6527).
    public var waitingCount: Int { held.count }

    /// The recording file names the Watch still holds, for the launch's orphan check. A Mark names none.
    public var recordingFileNames: Set<String> { Set(held.compactMap(\.recordingFileName)) }

    // MARK: Recording and sending

    /// A finished recording, closed and on the Watch's disk.
    public mutating func record(_ transfer: WatchMarginTransfer, fileName: String, now: Date) {
        guard held(transfer.id) == nil, !deleted.contains(transfer.id), !filed.contains(where: { $0.id == transfer.id }) else { return }
        held.append(Held(transfer: transfer, fileName: fileName, status: .saved, savedAt: now))
    }

    /// A Mark tapped on the Watch (#6527): held like a Margin, sent as a message, never as a file.
    public mutating func recordMark(_ transfer: WatchMarginTransfer, now: Date) {
        guard held(transfer.id) == nil, !deleted.contains(transfer.id), !filed.contains(where: { $0.id == transfer.id }) else { return }
        var mark = transfer
        mark.durationMs = 0
        mark.sha256 = ""
        held.append(Held(
            transfer: mark, fileName: "\(WatchMarginTransfer.safeFileStem(mark.id)).mark", status: .saved, savedAt: now, kind: .mark
        ))
    }

    /// The ids to hand to WatchConnectivity now, oldest first: never sent, failed, or sent with no answer for this
    /// row's backoff (`retryDelay`) and no longer in WatchConnectivity's own queue (`inFlight`). A rejected Margin waits
    /// for Retry.
    public func due(now: Date, inFlight: Set<String>) -> [String] {
        held.compactMap { item in
            switch item.status {
            case .saved:
                return inFlight.contains(item.id) ? nil : item.id
            case .sent(let at):
                guard !inFlight.contains(item.id), now.timeIntervalSince(at) >= WatchContract.retryDelay(unansweredSends: item.unansweredSends ?? 0) else {
                    return nil
                }
                return item.id
            case .rejected:
                return nil
            }
        }
    }

    /// Marks it handed to WatchConnectivity, and returns what to send, its attempt counted.
    public mutating func markSent(_ id: String, now: Date) -> WatchMarginTransfer? {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return nil }
        if case .rejected = held[index].status { return nil }
        held[index].transfer.attempt = sentBefore(held[index]) ? held[index].transfer.attempt + 1 : held[index].transfer.attempt
        held[index].status = .sent(at: now)
        held[index].unansweredSends = (held[index].unansweredSends ?? 0) + 1
        held[index].lastError = nil
        return held[index].transfer
    }

    private func sentBefore(_ item: Held) -> Bool {
        if case .saved = item.status, item.lastError == nil { return false }
        return true
    }

    /// How many failed transfers in a row are sent again at once, before the backoff applies (#6551).
    public static let failuresResentAtOnce = 3

    /// WatchConnectivity gave up on a transfer. It goes back to "saved" and is sent again on the next turn, until it has
    /// gone unanswered more than `failuresResentAtOnce` times: then it waits out its backoff. With `phoneFull`
    /// (`WCError.insufficientSpace`) it is refused, as when the phone answers that it has no room (#6551).
    public mutating func transferFailed(_ id: String, error: String, phoneFull: Bool = false, now: Date = Date()) {
        guard let index = held.firstIndex(where: { $0.id == id }), case .sent = held[index].status else { return }
        if phoneFull {
            refuse(index, reason: WatchMarginAnswer.notStoredWords)
        } else if (held[index].unansweredSends ?? 0) <= Self.failuresResentAtOnce {
            held[index].status = .saved
        } else {
            held[index].status = .sent(at: now) // the wait runs from the failure, however long the transfer was held
        }
        held[index].lastError = error
    }

    /// After a "hello" whose reply didn't answer these ids, one sent `retryAfter` or longer ago is due at once unless
    /// WatchConnectivity still holds it (WATCH.md 3.6 point 3). One sent more recently waits, so opening the app over and
    /// over doesn't send the whole recording each time (#6551).
    public mutating func unansweredAfterHello(answered: Set<String>, inFlight: Set<String>, now: Date = Date()) {
        for index in held.indices where !answered.contains(held[index].id) && !inFlight.contains(held[index].id) {
            if case .sent(let at) = held[index].status, now.timeIntervalSince(at) >= WatchContract.retryAfter {
                held[index].status = .saved
                held[index].lastError = "not answered after hello"
            }
        }
    }

    /// A recording found at launch that can't be played (#6434): held with the reason, waiting for Retry or Delete like
    /// a Margin the phone refused, so the listener sees it and it is never sent on its own. Retry sends it as it is.
    public mutating func holdUnplayable(_ transfer: WatchMarginTransfer, fileName: String, reason: String, now: Date) {
        guard held(transfer.id) == nil else { return } // never a Margin already held
        record(transfer, fileName: fileName, now: now)
        guard let index = held.firstIndex(where: { $0.id == transfer.id }) else { return }
        refuse(index, reason: reason)
    }

    // MARK: The phone's answers

    /// Applies one answer. Safe to repeat, and safe in any order.
    public mutating func apply(_ answer: WatchMarginAnswer, now: Date) -> Effect {
        let id = answer.receipt.captureId
        guard let index = held.firstIndex(where: { WatchMarginTransfer.safeFileStem($0.id) == id }) else { return .ignored }
        let item = held[index]
        if answer.confirmsFiled {
            // The phone must hold these exact bytes. An empty checksum is a Margin filed before the phone kept one.
            let sameBytes = answer.receipt.sha256.isEmpty || item.transfer.sha256.isEmpty || answer.receipt.sha256 == item.transfer.sha256
            guard sameBytes else {
                refuse(index, reason: WatchMarginAnswer.differentCopyWords)
                return .rejected
            }
            // An "already filed" naming "this episode" is proof: only a phone from #6552 on sends it, and only with these
            // bytes in place on the item. Older phones never name a place on a repeat, so they stay guarded.
            if let refusal = item.refusedFor, answer.outcome == .alreadyFiled, answer.sessionId == nil,
               answer.filedIn != WatchMarginAnswer.thisEpisode {
                refuse(index, reason: refusal) // the Watch's copy may be the only one (#6532)
                return .rejected
            }
            held.remove(at: index)
            filed.append(Filed(
                id: item.id, words: answer.filedWords ?? "Filed", sessionId: answer.sessionId, filedAt: now,
                place: Filed.Place(answer: answer), positionMs: answer.positionMs
            ))
            filed = Array(filed.suffix(Self.filedKept))
            guard let fileName = item.recordingFileName else { return .filedMark }
            return .filed(fileName: fileName)
        }
        if !answer.receipt.confirmsDelivery {
            // The first damaged copy is sent again at once; one that keeps arriving damaged backs off (#6551).
            held[index].status = (item.unansweredSends ?? 0) <= 1 ? .saved : .sent(at: now)
            held[index].lastError = "phone_\(answer.receipt.status.rawValue)"
            return .willResend
        }
        refuse(index, reason: answer.reason ?? "Your iPhone couldn't file it.")
        return .rejected
    }

    private mutating func refuse(_ index: Int, reason: String) {
        held[index].status = .rejected(reason: reason)
        held[index].refusedFor = reason
        held[index].unansweredSends = nil
    }

    // MARK: The listener's Retry and Delete

    /// Retry: sent again on the next turn.
    public mutating func retry(_ id: String) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        held[index].status = .saved
        held[index].unansweredSends = nil
        held[index].lastError = "retried by the listener"
    }

    /// Delete: the Watch lets go of it. Returns the recording's file name to remove (nil for a Mark, or when not held).
    public mutating func delete(_ id: String) -> String? {
        remove(id)?.recordingFileName
    }

    /// Delete, returning what was held, so the caller removes a recording only when there is one (#6527).
    public mutating func remove(_ id: String) -> Held? {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return nil }
        let item = held.remove(at: index)
        deleted.append(item.id)
        deleted = Array(deleted.suffix(500))
        return item
    }

    // MARK: Showing it

    /// Whether this Margin's state is still news, so the first screen says it at the top: the Watch still holds it, or the
    /// phone filed it within `WatchContract.filedIsNewsFor`.
    public func isNews(_ id: String, now: Date) -> Bool {
        if held(id) != nil { return true }
        guard let done = filed.last(where: { $0.id == id }) else { return false }
        return now.timeIntervalSince(done.filedAt) <= WatchContract.filedIsNewsFor
    }

    public func display(_ id: String, now: Date) -> Display? {
        if let item = held(id) {
            switch item.status {
            case .rejected(let reason):
                return .couldNotFile(reason)
            case .saved, .sent:
                return now.timeIntervalSince(item.savedAt) >= WatchContract.waitingAfter ? .waitingForIPhone : .savedOnWatch
            }
        }
        if let done = filed.last(where: { $0.id == id }) { return .filed(done.words) }
        return nil
    }

    /// The one line above the buttons for this Margin (#6552), or nil when the Watch knows nothing of it.
    public func headline(_ id: String, now: Date) -> Headline? {
        if let item = held(id) {
            switch item.status {
            case .rejected(let reason):
                return Headline(words: "Not filed", time: nil, symbol: "exclamationmark.triangle", tint: .plain, spoken: "Not filed: \(reason)")
            case .saved, .sent:
                let display: Display = now.timeIntervalSince(item.savedAt) >= WatchContract.waitingAfter ? .waitingForIPhone : .savedOnWatch
                return Headline(words: display.words, time: nil, symbol: display.symbol, tint: .plain, spoken: display.words)
            }
        }
        guard let done = filed.last(where: { $0.id == id }) else { return nil }
        let place = done.resolvedPlace
        let words: String
        let tint: Headline.Tint
        switch place {
        case .item:
            (words, tint) = (WatchRecordingTarget.episode.words, .episode)
        case .session:
            (words, tint) = (WatchRecordingTarget.session.words, .session)
        case .quick:
            (words, tint) = ("In a quick session", .plain)
        case .unknown:
            (words, tint) = ("Filed on your iPhone", .plain)
        }
        let positionMs = place == .quick || place == .unknown ? nil : done.positionMs ?? Self.position(in: done.words)
        let spoken = positionMs.map { done.words.replacingOccurrences(of: WatchContractFormat.clock(ms: $0), with: WatchContractFormat.spokenClock(ms: $0)) }
        return Headline(
            words: words, time: positionMs.map(WatchContractFormat.clock(ms:)), symbol: "checkmark", tint: tint,
            spoken: spoken ?? done.words
        )
    }

    /// The "12:30" at the end of a sentence an older build kept, in milliseconds.
    private static func position(in words: String) -> Int? {
        guard let about = words.range(of: ", about ", options: .backwards) else { return nil }
        let parts = words[about.upperBound...].split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return seconds * 1_000
    }
}

// MARK: A phone with no room (#6551)

extension WatchMarginLedger {
    /// The ids of rows now refused. Compared before and after an answer, it says when a row has just been refused, which
    /// is when the Watch taps the wrist: a repeat of the same refusal is not news.
    public var refusedIds: Set<String> {
        Set(held.compactMap { item in
            if case .rejected = item.status { return item.id }
            return nil
        })
    }

    /// The Margin whose state the line above the buttons and the status room show: the one recorded last, else, after
    /// the app restarted and forgot it, the newest refused Margin.
    public func shownMarginId(lastMarginId: String?) -> String? {
        if let lastMarginId { return lastMarginId }
        let refused = refusedIds
        return held.filter { !$0.isMark && refused.contains($0.id) }.max { $0.savedAt < $1.savedAt }?.id
    }

    /// The link to Waiting at the end of Home: "1 not filed" when any held row is refused, else "2 waiting".
    public struct WaitingLink: Equatable, Sendable {
        public var words: String
        public var symbol: String
        public var spoken: String
    }

    public var waitingLink: WaitingLink? {
        guard !held.isEmpty else { return nil }
        let refused = refusedIds.count
        guard refused > 0 else {
            return WaitingLink(words: "\(held.count) waiting", symbol: "hourglass", spoken: "\(held.count) waiting. Opens Waiting.")
        }
        return WaitingLink(
            words: "\(refused) not filed", symbol: "exclamationmark.triangle", spoken: "\(refused) not filed. Opens Waiting."
        )
    }
}

// MARK: Marks and the Waiting row (#6527, #6525)

extension WatchMarginLedger {
    /// The ids of held Marks to send now, by the same rule as recordings (`due`). They go as messages, never files.
    public func dueMarks(now: Date, inFlight: Set<String> = []) -> [String] {
        due(now: now, inFlight: inFlight).filter { held($0)?.isMark == true }
    }

    /// The one-line state trailing the Mark row while the last Mark is news (#6527 item 3): a symbol whose shape carries
    /// the state, and for a filed Mark where it landed ("at 1:10"). Nil once it is no longer news, so the row reads
    /// plain "Mark" again. Its height never changes.
    public struct MarkState: Equatable, Sendable {
        public var symbol: String
        /// "at 1:10", or nil.
        public var words: String?
        /// For VoiceOver: "Marked, filed in Budget meeting, about 1:10".
        public var spoken: String
    }

    public func markState(_ id: String, now: Date) -> MarkState? {
        guard isNews(id, now: now) else { return nil }
        if let item = held(id) {
            switch item.status {
            case .rejected(let reason):
                return MarkState(symbol: "exclamationmark.triangle", words: nil, spoken: "Mark not filed: \(reason)")
            case .saved, .sent:
                let display: Display = now.timeIntervalSince(item.savedAt) >= WatchContract.waitingAfter ? .waitingForIPhone : .savedOnWatch
                return MarkState(symbol: display.symbol, words: nil, spoken: "Marked, \(display.words.lowercased())")
            }
        }
        guard let done = filed.last(where: { $0.id == id }) else { return nil }
        let place = done.resolvedPlace
        let positionMs = place == .quick || place == .unknown ? nil : done.positionMs
        let sentence = done.words.prefix(1).lowercased() + done.words.dropFirst()
        return MarkState(
            symbol: "checkmark", words: positionMs.map { "at \(WatchContractFormat.clock(ms: $0))" }, spoken: "Marked, \(sentence)"
        )
    }
}

/// The sheet Delete opens on a Waiting row (#6525): every held Margin is one the phone has not confirmed (filed ones
/// leave the ledger at once), so Delete always asks first.
public struct WatchDeleteAsk: Equatable, Sendable {
    /// "Delete this Margin?", or "Delete this Mark?".
    public var title: String
    /// "Not on iPhone yet · 0:18"; a Mark has no length.
    public var detail: String
    /// What VoiceOver says for the row's two buttons: "Retry the 10:42 Margin", "Delete the 10:42 Margin".
    public var retryLabel: String
    public var deleteLabel: String

    public static let notOnIPhone = "Not on iPhone yet"
    /// For a refused row: a full phone may hold a copy it couldn't file, so "not on iPhone" isn't known (#6551).
    public static let notFiled = "Not filed"

    public init(_ item: WatchMarginLedger.Held, timeZone: TimeZone = .current) {
        let noun = item.isMark ? "Mark" : "Margin"
        title = "Delete this \(noun)?"
        var state = Self.notOnIPhone
        if case .rejected = item.status { state = Self.notFiled }
        detail = item.isMark ? state : "\(state) · \(WatchContractFormat.clock(ms: item.transfer.durationMs))"
        let time = WatchContractFormat.timeOfDay(item.transfer.wallStart, timeZone: timeZone)
        retryLabel = "Retry the \(time) \(noun)"
        deleteLabel = "Delete the \(time) \(noun)"
    }

    /// Whether the sheet for `id` still has something to ask about. The phone may file the Margin while the sheet is
    /// open: then it leaves the ledger, and the sheet closes itself with nothing deleted.
    public static func stillAsks(_ id: String, in ledger: WatchMarginLedger) -> Bool {
        ledger.held(id) != nil
    }
}

/// The session as the Watch knows it (DESIGN section 3; WATCH.md 2.2, 2.4, 2.13): the phone's board, a session
/// started here that the phone hasn't confirmed, and Ends made here. It picks Home's state line.
public struct WatchSessionModel: Codable, Equatable, Sendable {
    /// The phone's latest board, and when it arrived by the Watch's clock. The arrival is kept for the record only:
    /// the board's age is judged by when the phone made it (`boardMadeAt`), since WatchConnectivity re-delivers an old
    /// application context at every activation, stamped "now" (#5621, #6426).
    public private(set) var board: WatchBoard?
    public private(set) var boardReceivedAt: Date?
    /// A session started or resumed on this Watch that the board doesn't show running yet. Times by the Watch's clock.
    public private(set) var local: WatchSessionInfo?
    /// Sessions ended here, by id, with their end by the Watch's clock, until the board stops showing them running.
    public private(set) var endedHere: [String: Date] = [:]
    /// The last session ended here or by the phone, for Resume and the "ended" line. Times by the Watch's clock.
    public private(set) var lastEnded: WatchSessionInfo?
    /// "Lecture ended at 10:20, when you started Meeting on iPhone", when the phone ended a session the Watch started.
    public private(set) var endNote: String?
    /// The latest clock measurement.
    public var clock: WatchClockStamp?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case board, boardReceivedAt, local, endedHere, lastEnded, endNote, clock
    }

    /// Reads the saved model part by part (#6549). A part that doesn't decode (a field a later build made required, a
    /// board from a phone build this Watch doesn't know) reads as empty and is noted, never failing the whole model: the
    /// phone sends a fresh board at the next activation, and the rest of the state stays.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        board = WatchStateDecoding.part(WatchBoard.self, in: container, forKey: .board, decoder: decoder)
        boardReceivedAt = WatchStateDecoding.part(Date.self, in: container, forKey: .boardReceivedAt, decoder: decoder)
        local = WatchStateDecoding.part(WatchSessionInfo.self, in: container, forKey: .local, decoder: decoder)
        endedHere = WatchStateDecoding.part([String: Date].self, in: container, forKey: .endedHere, decoder: decoder) ?? [:]
        lastEnded = WatchStateDecoding.part(WatchSessionInfo.self, in: container, forKey: .lastEnded, decoder: decoder)
        endNote = WatchStateDecoding.part(String.self, in: container, forKey: .endNote, decoder: decoder)
        clock = WatchStateDecoding.part(WatchClockStamp.self, in: container, forKey: .clock, decoder: decoder)
    }

    /// Home's state.
    public struct Home: Equatable, Sendable {
        public enum Place: Equatable, Sendable {
            case none
            case onPhone
            case onWatch
        }

        public var place: Place
        public var session: WatchSessionInfo?
        /// "as of 14:05" when the phone can't be reached and the board is old.
        public var asOf: Date?
        /// A session ended within the resume window, while nothing runs.
        public var resumable: WatchSessionInfo?
        public var endNote: String?

        /// "No session", "Budget meeting · on iPhone · about 12:40", "Lecture · on Watch · 14:02".
        public func line(now: Date) -> String {
            guard let session else { return "No session" }
            var parts = [session.displayTitle, place == .onWatch ? "on Watch" : "on iPhone"]
            if let start = session.startPositionMs {
                let elapsed = WatchContract.milliseconds(seconds: now.timeIntervalSince(session.startedAt))
                parts.append("about \(WatchContractFormat.clock(ms: start.addingReportingOverflow(elapsed).overflow ? Int.max : start + elapsed))")
            } else {
                parts.append(WatchContractFormat.timeOfDay(session.startedAt))
            }
            if let asOf { parts.append("as of \(WatchContractFormat.timeOfDay(asOf))") }
            return parts.joined(separator: " · ")
        }

        /// An SF Symbol whose shape carries the state: an empty circle, a phone, a watch.
        public var symbol: String {
            switch place {
            case .none: "circle"
            case .onPhone: "iphone"
            case .onWatch: "applewatch"
            }
        }
    }

    /// The board's time on the Watch's clock.
    private func watchTime(_ phoneTime: Date) -> Date {
        guard let clock else { return phoneTime }
        return phoneTime.addingTimeInterval(clock.offset)
    }

    /// When the phone made the board, on the Watch's clock when an offset was measured. Every reader of the board's age
    /// uses this, never `boardReceivedAt` (#6426).
    public var boardMadeAt: Date? { board.map { watchTime($0.phoneTime) } }

    private func onWatchClock(_ info: WatchSessionInfo) -> WatchSessionInfo {
        var converted = info
        converted.startedAt = watchTime(info.startedAt)
        converted.endedAt = info.endedAt.map(watchTime)
        converted.stoppedAt = info.stoppedAt.map(watchTime)
        return converted
    }

    private static func endsItself(_ info: WatchSessionInfo, now: Date) -> Bool {
        now.timeIntervalSince(info.startedAt) >= WatchContract.autoEndAfter
    }

    /// The running session, by the Watch's clock, and where it runs.
    public func running(now: Date) -> (WatchSessionInfo, Home.Place)? {
        if let local, endedHere[local.id] == nil, !Self.endsItself(local, now: now) {
            return (local, local.owner == .watch ? .onWatch : .onPhone)
        }
        if let running = board?.running, endedHere[running.id] == nil {
            let converted = onWatchClock(running)
            if !Self.endsItself(converted, now: now) { return (converted, running.owner == .watch ? .onWatch : .onPhone) }
        }
        return nil
    }

    // MARK: The item the phone is playing (#3494)

    /// A time by the Watch's clock, on the phone's clock.
    public func phoneTime(of watchTime: Date) -> Date {
        guard let clock else { return watchTime }
        return watchTime.addingTimeInterval(-clock.offset)
    }

    /// The item the phone has loaded, for Home and for the record button: shown while the phone is reachable, or while
    /// its last board is less than `WatchContract.nowPlayingStaleAfter` old by when the phone made it (`boardMadeAt`), not
    /// when the Watch applied it: an old board re-applied at launch would otherwise offer "On this episode" and aim the
    /// Margin hours past where the phone stopped, at the episode's end (#6426). Nil when the board names no item, or is
    /// stale and the phone can't be asked, so Home stays the single Record. A paused item goes after
    /// `WatchContract.pausedItemShownFor` from when it was paused (#6708).
    public func nowPlaying(now: Date, phoneReachable: Bool) -> WatchNowPlaying? {
        guard let playing = board?.nowPlaying, let made = boardMadeAt else { return nil }
        if Self.pausedTooLong(playing, phoneNow: phoneTime(of: now)) { return nil }
        if phoneReachable { return playing }
        return now.timeIntervalSince(made) <= WatchContract.nowPlayingStaleAfter ? playing : nil
    }

    /// A paused item's `positionAt` is when the phone paused it, or the Watch did (`noteTransport`): the phone sends a
    /// paused item again only when it changes (`WatchNowPlayingFeed.shouldPublish`), so the time is not refreshed while it
    /// sits paused (#6708).
    static func pausedTooLong(_ playing: WatchNowPlaying, phoneNow: Date) -> Bool {
        !playing.isPlaying && phoneNow.timeIntervalSince(playing.positionAt) > WatchContract.pausedItemShownFor
    }

    /// The item the phone has loaded, for the complication's one tap (#5621): the same rule as Home's.
    public func nowPlayingForOneTap(now: Date, phoneReachable: Bool) -> WatchNowPlaying? {
        nowPlaying(now: now, phoneReachable: phoneReachable)
    }

    /// Whether a reachable phone's "playing" board is too old to trust without asking again (#6523). The phone sends a
    /// board only when something changes, so one made long ago may come from a phone app that crashed or was ended while
    /// playing, and Home would keep "On this episode" with a clock running on. Judged by when the phone made the board
    /// (`boardMadeAt`), since an old context re-applied at activation is applied "now" (#6426). False out of reach, where
    /// `nowPlaying` already ages the board, and for a paused board, whose position does not move on. `lastAskedAt` (the
    /// Watch's clock) keeps the Watch from asking more often than once per `WatchContract.playingBoardRecheckAfter`.
    public func playingBoardNeedsRecheck(now: Date, phoneReachable: Bool, lastAskedAt: Date? = nil) -> Bool {
        guard isPlayingBoardUnconfirmed(now: now, phoneReachable: phoneReachable) else { return false }
        guard let lastAskedAt else { return true }
        return now.timeIntervalSince(lastAskedAt) >= WatchContract.playingBoardRecheckAfter
    }

    /// The item Record aims a Margin at, and pauses (#6523): Home's item, except that a reachable phone's "playing" board
    /// older than `WatchContract.playingBoardRecheckAfter` counts as unknown. The Watch asks the phone first and waits up
    /// to `WatchContract.playingBoardRecheckWait`; an answer brings a fresh board, so only a phone that didn't answer in
    /// time leaves the Margin unaimed, with no pause sent and so no Play sent later to an item nobody was hearing.
    public func nowPlayingForRecord(now: Date, phoneReachable: Bool) -> WatchNowPlaying? {
        if isPlayingBoardUnconfirmed(now: now, phoneReachable: phoneReachable) { return nil }
        return nowPlaying(now: now, phoneReachable: phoneReachable)
    }

    private func isPlayingBoardUnconfirmed(now: Date, phoneReachable: Bool) -> Bool {
        guard phoneReachable, board?.nowPlaying?.isPlaying == true else { return false }
        guard let made = boardMadeAt else { return true }
        return now.timeIntervalSince(made) > WatchContract.playingBoardRecheckAfter
    }

    /// Where the item is now, by the phone's clock as the Watch works it out. Nil when the board names no item.
    public func nowPlayingPosition(now: Date) -> Int? {
        board?.nowPlaying?.position(at: phoneTime(of: now))
    }

    /// The button just pressed, drawn at once: play and pause flip the board's play state, from where the item is now.
    /// The phone's next board replaces it. A skip changes nothing here, since the phone says where it landed.
    public mutating func noteTransport(_ transport: WatchTransport, now: Date) {
        guard var playing = board?.nowPlaying else { return }
        switch transport {
        case .play, .pause:
            let phoneNow = phoneTime(of: now)
            playing.positionMs = playing.position(at: phoneNow)
            playing.positionAt = phoneNow
            playing.isPlaying = transport == .play
        case .skipBack, .skipForward, .markPlace:
            return
        }
        board?.nowPlaying = playing
    }

    public func home(now: Date, phoneReachable: Bool) -> Home {
        if let (session, place) = running(now: now) {
            var asOf: Date?
            if place == .onPhone, !phoneReachable, let made = boardMadeAt,
               now.timeIntervalSince(made) > WatchContract.staleBoardAfter {
                asOf = made
            }
            return Home(place: place, session: session, asOf: asOf, resumable: nil, endNote: nil)
        }
        return Home(place: .none, session: nil, asOf: nil, resumable: resumable(now: now), endNote: endNote)
    }

    /// The session Resume would reopen, while nothing runs.
    public func resumable(now: Date) -> WatchSessionInfo? {
        var candidates: [WatchSessionInfo] = []
        if let lastEnded { candidates.append(lastEnded) }
        if let ended = board?.recentlyEnded { candidates.append(onWatchClock(ended)) }
        return candidates
            .filter { info in
                guard let end = info.endedAt else { return false }
                let since = now.timeIntervalSince(end)
                return since >= 0 && since <= WatchContract.resumeWindow
            }
            .max { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }
    }

    /// The session a Margin recorded now belongs to. Nil with none, so the phone files it by time (a quick session).
    public func sessionIdForMargin(now: Date) -> String? {
        running(now: now)?.0.id
    }

    // MARK: Changes made here

    /// Start session, then a kind: running at once (WATCH.md 2.4). The later start ends any earlier one.
    public mutating func start(kind: WatchSessionKind, id: String, now: Date) -> WatchSessionInfo {
        if let (previous, _) = running(now: now) { endedHere[previous.id] = now }
        let info = WatchSessionInfo(id: id, kind: kind, title: kind.sessionTitle, owner: .watch, startedAt: now)
        local = info
        endNote = nil
        lastEnded = nil
        return info
    }

    /// End: whichever session runs, on either device. Returns its id and end, to send. `stoppedAt` is when the listener
    /// said it stopped (#2709), kept only when it is earlier than now; one before the start is brought back to the start.
    /// The Resume window runs from `now`, the tap, and the "Ended 14:05" line shows the stopped time.
    public mutating func end(now: Date, stoppedAt: Date? = nil) -> (id: String, endedAt: Date, stoppedAt: Date?)? {
        guard let (session, _) = running(now: now) else { return nil }
        let stopped = stoppedAt.map { min(now, max(session.startedAt, $0)) }
            .flatMap { now.timeIntervalSince($0) > WatchEndChoice.sameInstant ? $0 : nil }
        endedHere[session.id] = now
        var ended = session
        ended.endedAt = now
        ended.stoppedAt = stopped
        lastEnded = ended
        if local?.id == session.id { local = nil }
        endNote = nil
        return (session.id, now, stopped)
    }

    /// Resume, within ten minutes of an End: the same session runs again. Returns its id, to send.
    public mutating func resume(now: Date) -> String? {
        guard running(now: now) == nil, var session = resumable(now: now) else { return nil }
        endedHere[session.id] = nil
        session.endedAt = nil
        session.stoppedAt = nil
        local = session // shown running until the phone's board agrees
        lastEnded = nil
        endNote = nil
        return session.id
    }

    /// "Your place" set on the Watch (#6527 item 4): the running session's source was at `clockMs` at `at`. Updates the
    /// Watch's own copy at once, so the state line reads "about 1:23" before the phone answers; the phone's next board
    /// carries what it set. Returns the session's id, to send, or nil when no session runs.
    public mutating func setClock(clockMs: Int, at: Date, now: Date) -> String? {
        guard let (session, _) = running(now: now) else { return nil }
        let sinceStart = WatchContract.milliseconds(seconds: max(0, at.timeIntervalSince(session.startedAt)))
        let start = clockMs - sinceStart
        if local?.id == session.id { local?.startPositionMs = start }
        if board?.running?.id == session.id { board?.running?.startPositionMs = start }
        return session.id
    }

    // MARK: The phone's board

    /// `keepingNowPlaying` is for the reply to a transport command: the phone made it around the moment the command ran, so
    /// its play state may be the old one, and the button already drawn must not flip back. A board sent after the command
    /// says what really happened (#3494).
    public mutating func apply(_ newBoard: WatchBoard, receivedAt: Date, keepingNowPlaying: Bool = false) {
        let drawn = board?.nowPlaying
        board = newBoard
        if keepingNowPlaying { board?.nowPlaying = drawn }
        boardReceivedAt = receivedAt
        let running = newBoard.running

        // Ends made here are done once the phone no longer shows that session running.
        for id in endedHere.keys where running?.id != id { endedHere[id] = nil }
        // A resumed session the phone shows running again is no longer "last ended".
        if let lastEnded, running?.id == lastEnded.id, endedHere[lastEnded.id] == nil { self.lastEnded = nil }

        guard let mine = local else { return }
        if running?.id == mine.id {
            local = nil // the phone has it
            return
        }
        if let note = newBoard.endNotes[mine.id] {
            endPhoneSide(mine, note: note, at: newBoard.recentlyEnded?.id == mine.id ? newBoard.recentlyEnded?.endedAt.map(watchTime) : nil)
            return
        }
        if let other = running, watchTime(other.startedAt) >= mine.startedAt {
            // The phone started one after this one: the later start ends the earlier (DESIGN default 1).
            let at = watchTime(other.startedAt)
            endPhoneSide(mine, note: "\(mine.displayTitle) ended at \(WatchContractFormat.timeOfDay(at)), when you started \(other.displayTitle) on iPhone", at: at)
        }
        // Otherwise the phone hasn't heard of it yet: it stays "on Watch".
    }

    private mutating func endPhoneSide(_ session: WatchSessionInfo, note: String, at: Date?) {
        var ended = session
        // With no end on the board, the phone ended it no later than it made the board (#6426).
        ended.endedAt = at ?? boardMadeAt.map { max(session.startedAt, $0) }
        lastEnded = ended
        local = nil
        endNote = note
    }
}

/// Where the listener aimed a spoken Margin on the Watch: the item the phone is playing, or the running session (#3494).
public enum WatchRecordingTarget: Equatable, Sendable {
    case episode
    case session

    /// Said in large words on the recording screen, so the target never rests on colour alone.
    public var words: String {
        switch self {
        case .episode: "On this episode"
        case .session: "On the session"
        }
    }

    /// Where the complication's one tap records (#5621): on what the listener is hearing now. A playing item wins; a
    /// running session wins over a paused item (the listener paused it for the meeting); a paused item with no session is
    /// the episode; with nothing loaded it is the session target, which the phone files into the running session or a
    /// quick session. Home's own buttons don't use this.
    public static func forOneTap(nowPlaying: WatchNowPlaying?, sessionRuns: Bool) -> WatchRecordingTarget {
        if nowPlaying?.isPlaying == true { return .episode }
        if sessionRuns { return .session }
        return nowPlaying != nil ? .episode : .session
    }
}

/// What a complication tap does when the Watch app opens (#5621): start a recording, or only show the one already
/// running or starting. A second tap never stops a recording or starts a second one.
public enum WatchOneTapAction: Equatable, Sendable {
    case start
    case showOnly

    public static func decide(isRecording: Bool, isSwitching: Bool) -> WatchOneTapAction {
        isRecording || isSwitching ? .showOnly : .start
    }
}

/// What the Watch decides when a recording starts and ends: whether to pause the phone's item, which item the Margin
/// is aimed at, and when the phone is played again (#3494; the owner's calls of 2026-11-06 on the issue). Pure, so the
/// rules are tested on the host.
public struct WatchRecordingPlan: Equatable, Sendable {
    /// Under this long, Discard asks nothing and a short clip is simply thrown away. Past it, Discard asks once.
    public static let discardAsksAfter: TimeInterval = 30

    public var target: WatchRecordingTarget
    /// The item the Margin belongs on. Nil for the session, and for "this episode" when the board named no item.
    public var itemTarget: WatchItemTarget?
    /// The Watch paused the phone's item when recording began, so it plays it again when recording ends.
    public var pausedPhone: Bool
    /// The item the Watch paused (the same for either target), so Play is not sent to a different one later.
    public var pausedItemId: String?

    /// Starting a recording at `phoneNow` (the phone's clock) with what the board says is loaded. Record pauses an item
    /// that is playing, whichever the target. An episode target carries where the item is as the Watch works it out, a
    /// fallback for the phone when its own record of playing is missing.
    public static func begin(target: WatchRecordingTarget, nowPlaying: WatchNowPlaying?, phoneNow: Date) -> WatchRecordingPlan {
        var itemTarget: WatchItemTarget?
        if target == .episode, let nowPlaying {
            itemTarget = WatchItemTarget(
                itemId: nowPlaying.itemId, positionMs: nowPlaying.position(at: phoneNow), mediaFile: nowPlaying.mediaFile)
        }
        let pauses = nowPlaying?.isPlaying == true
        return WatchRecordingPlan(target: target, itemTarget: itemTarget, pausedPhone: pauses, pausedItemId: pauses ? nowPlaying?.itemId : nil)
    }

    /// The command to send when recording starts: pause the item that is playing.
    public var pauseOnStart: WatchTransport? { pausedPhone ? .pause : nil }

    /// The command to send when recording ends (Stop or Discard): play again, but only if the Watch paused it, and not
    /// when the board now names another item (the listener moved on). A board that is missing, or still shows the same
    /// item even playing, gets `play`, which a playing phone ignores.
    public func resumeOnEnd(nowPlaying current: WatchNowPlaying?) -> WatchTransport? {
        guard pausedPhone else { return nil }
        if let current, let pausedItemId, current.itemId != pausedItemId { return nil }
        return .play
    }

    /// The item to mark on a Margin saved with Done, so the phone plays it again (#6695): the item the Watch paused, unless
    /// the board now names another (the listener moved on). Nil when the Watch paused nothing. Lives here, not beside
    /// `WatchMarginResumeHold`, because the Watch target compiles this file and not that one.
    public func resumeItemOnDone(nowPlaying current: WatchNowPlaying?) -> String? {
        guard resumeOnEnd(nowPlaying: current) != nil, let pausedItemId, !pausedItemId.isEmpty else { return nil }
        return pausedItemId
    }

    public init(target: WatchRecordingTarget, itemTarget: WatchItemTarget? = nil, pausedPhone: Bool = false, pausedItemId: String? = nil) {
        self.target = target
        self.itemTarget = itemTarget
        self.pausedPhone = pausedPhone
        self.pausedItemId = pausedItemId
    }

    /// Whether Discard asks first, after `elapsed` seconds of recording.
    public func discardAsks(afterRecording elapsed: TimeInterval) -> Bool {
        elapsed >= Self.discardAsksAfter
    }
}

/// The Watch's first screen with an item loaded, as plain numbers (#3674). Its buttons stack in one column, and each
/// one is drawn at exactly the height named here: the Watch app gives them a plate that fills their frame and no more,
/// so the plates cannot spill onto a neighbour. Pure, so the stacking and the tap sizes are tested on the host, where
/// no Watch is needed.
public struct WatchHomeLayout: Equatable, Sendable {
    /// One tap target in the column, top to bottom.
    public enum Row: Equatable, Sendable {
        case episodeButton
        case sessionButton
        case transport
    }

    /// The least height a tap target gets, and the gap kept between two of them.
    public static let minimumTapHeight = 38.0
    public static let spacing = 4.0
    /// The gap between the three transport buttons, side by side.
    public static let transportSpacing = 6.0
    /// The screen's side padding.
    public static let sidePadding = 4.0
    /// What a 40 mm Watch (162 pt wide) offers; the smallest supported one.
    public static let smallestContentWidth = 162.0
    /// What a 41 mm Watch (215 pt tall) leaves for the column once the status bar, the state line, the header and the
    /// gaps between them are out. A 40 mm Watch has 18 pt less and scrolls with the crown; its buttons still never overlap.
    public static let columnBudget41mm = 143.0

    public struct Frame: Equatable, Sendable {
        public var row: Row
        public var top: Double
        public var height: Double
        public var bottom: Double { top + height }
    }

    /// Whether a session is running: the episode button is then smaller, and "On the session" sits under it.
    public var sessionRuns: Bool

    public init(sessionRuns: Bool) {
        self.sessionRuns = sessionRuns
    }

    public func height(of row: Row) -> Double {
        switch row {
        case .episodeButton: sessionRuns ? 56 : 90
        case .sessionButton: Self.minimumTapHeight
        case .transport: Self.minimumTapHeight
        }
    }

    public var rows: [Row] {
        sessionRuns ? [.episodeButton, .sessionButton, .transport] : [.episodeButton, .transport]
    }

    /// Where each row sits in the column, with `spacing` between rows.
    public var frames: [Frame] {
        var top = 0.0
        return rows.map { row in
            let frame = Frame(row: row, top: top, height: height(of: row))
            top = frame.bottom + Self.spacing
            return frame
        }
    }

    public var totalHeight: Double {
        frames.last?.bottom ?? 0
    }

    /// The width of one of the three transport buttons on a screen `contentWidth` points wide.
    public static func transportButtonWidth(contentWidth: Double) -> Double {
        (contentWidth - 2 * sidePadding - 2 * transportSpacing) / 3
    }
}

/// The level bars beside "Recording 0:04" on the Watch (#5621): the microphone's average power, mapped to how tall the
/// mark's four bars stand. Pure, so the mapping is tested on the host.
public enum WatchLevelMeter {
    /// At or below this the room counts as silent.
    public static let silenceDecibels = -50.0
    /// At or above this the voice counts as loud speech.
    public static let loudDecibels = -12.0
    /// A bar's height in silence, as a share of its full height. Loud speech is 1.
    public static let restingHeight = 0.3
    /// The mark's four bars, tallest 1: their heights 4.8, 12, 19 and 10 in the app icon's 32-unit frame.
    public static let barProportions: [Double] = [4.8 / 19, 12 / 19, 1, 10 / 19]

    /// 0 for silence, 1 for loud speech, straight in decibels between. A missing or not-a-number reading is silence.
    public static func fraction(averagePower decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        let share = (decibels - silenceDecibels) / (loudDecibels - silenceDecibels)
        return min(1, max(0, share))
    }

    /// How tall one bar stands, as a share of the meter's height: its proportion, scaled from the resting 30% at
    /// silence to 100% at loud speech.
    public static func height(bar index: Int, fraction: Double) -> Double {
        guard barProportions.indices.contains(index) else { return 0 }
        let clamped = min(1, max(0, fraction))
        return barProportions[index] * (restingHeight + (1 - restingHeight) * clamped)
    }
}

// MARK: - The Watch's saved state (#6549)

/// What the Watch keeps across launches, in `WatchLinkState.json`.
///
/// Each part decodes on its own, with defaults for what is missing, so a later build that adds a field to one part
/// doesn't cost the ledger of held Margins. A part that doesn't decode is noted in the decoder's
/// `WatchStateDecoding.reportKey`, and `WatchLinkStateFile.read` keeps the file aside before the app writes over it.
public struct WatchLinkState: Codable, Equatable, Sendable {
    public var ledger: WatchMarginLedger
    public var model: WatchSessionModel
    public var seq: Int

    public init(ledger: WatchMarginLedger, model: WatchSessionModel, seq: Int) {
        self.ledger = ledger
        self.model = model
        self.seq = seq
    }

    private enum CodingKeys: String, CodingKey {
        case ledger, model, seq
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ledger = WatchStateDecoding.part(WatchMarginLedger.self, in: container, forKey: .ledger, decoder: decoder) ?? WatchMarginLedger()
        model = WatchStateDecoding.part(WatchSessionModel.self, in: container, forKey: .model, decoder: decoder) ?? WatchSessionModel()
        seq = WatchStateDecoding.part(Int.self, in: container, forKey: .seq, decoder: decoder) ?? 0
    }
}

/// Tolerant decoding for the Watch's saved state: a part or a row that fails is left out and noted, never thrown.
public enum WatchStateDecoding {
    /// What a decode left out, by coding path, such as `ledger.held[2]` or `model.board`.
    public final class Report: @unchecked Sendable {
        private let lock = NSLock()
        private var _lost: [String] = []

        public init() {}

        public var lost: [String] {
            lock.lock()
            defer { lock.unlock() }
            return _lost
        }

        func note(_ path: [CodingKey], _ key: CodingKey, index: Int? = nil) {
            var name = (path + [key]).map(\.stringValue).joined(separator: ".")
            if let index { name += "[\(index)]" }
            lock.lock()
            _lost.append(name)
            lock.unlock()
        }
    }

    /// Put a `Report` under this key in a decoder's `userInfo` to learn what was left out.
    public static let reportKey = CodingUserInfoKey(rawValue: "com.spokenmargins.watch.stateDecodeReport")!

    private static func report(_ decoder: Decoder) -> Report? { decoder.userInfo[reportKey] as? Report }

    /// One part: nil when absent, nil and noted when present but unreadable.
    static func part<T: Decodable, K: CodingKey>(
        _ type: T.Type, in container: KeyedDecodingContainer<K>, forKey key: K, decoder: Decoder
    ) -> T? {
        do {
            return try container.decodeIfPresent(type, forKey: key)
        } catch {
            report(decoder)?.note(container.codingPath, key)
            return nil
        }
    }

    /// A list whose rows decode one by one: an unreadable row is left out and noted; an absent or unreadable list reads
    /// as empty.
    static func rows<T: Decodable, K: CodingKey>(
        _ type: T.Type, in container: KeyedDecodingContainer<K>, forKey key: K, decoder: Decoder
    ) -> [T] {
        guard container.contains(key) else { return [] }
        guard var list = try? container.nestedUnkeyedContainer(forKey: key) else {
            if (try? container.decodeNil(forKey: key)) != true { report(decoder)?.note(container.codingPath, key) }
            return []
        }
        var rows: [T] = []
        while !list.isAtEnd {
            let index = list.currentIndex
            if let row = try? list.decode(type) {
                rows.append(row)
            } else {
                report(decoder)?.note(container.codingPath, key, index: index)
                // Step past the unreadable row.
                guard (try? list.decode(Skipped.self)) != nil else { break }
            }
        }
        return rows
    }

    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

/// Reads `WatchLinkState.json` without ever losing it (#6549). When a part was left out, or the file doesn't read at
/// all, a copy is kept beside it as `WatchLinkState.unreadable-<seconds>.json` before the app's next save writes over
/// the original, so a later build can still recover what this one couldn't read. The newest three copies are kept.
public enum WatchLinkStateFile {
    public struct Read: Sendable {
        /// Nil when there is no file, or nothing in it could be read.
        public var state: WatchLinkState?
        /// What was left out, by coding path; `["file"]` when the file didn't read at all.
        public var lost: [String]
        /// The copy kept aside, when anything was lost and the copy was written.
        public var keptAside: URL?
    }

    public static let keptAsideLimit = 3
    static let asidePrefix = "WatchLinkState.unreadable-"

    public static func read(_ url: URL, now: Date = Date(), fileManager: FileManager = .default) -> Read {
        guard let data = try? Data(contentsOf: url) else { return Read(state: nil, lost: [], keptAside: nil) }
        let report = WatchStateDecoding.Report()
        let decoder = WatchContractCoding.decoder
        decoder.userInfo[WatchStateDecoding.reportKey] = report
        let state = try? decoder.decode(WatchLinkState.self, from: data)
        let lost = state == nil ? ["file"] : report.lost
        guard !lost.isEmpty else { return Read(state: state, lost: [], keptAside: nil) }
        return Read(state: state, lost: lost, keptAside: keepAside(data, beside: url, now: now, fileManager: fileManager))
    }

    private static func keepAside(_ data: Data, beside url: URL, now: Date, fileManager: FileManager) -> URL? {
        let directory = url.deletingLastPathComponent()
        let aside = directory.appendingPathComponent("\(asidePrefix)\(Int(now.timeIntervalSince1970)).json")
        guard (try? data.write(to: aside, options: .atomic)) != nil else { return nil }
        let copies = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(asidePrefix) && $0.hasSuffix(".json") }
            .sorted { seconds($0) > seconds($1) }
        for name in copies.dropFirst(keptAsideLimit) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        return aside
    }

    private static func seconds(_ name: String) -> Int {
        Int(name.dropFirst(asidePrefix.count).dropLast(".json".count)) ?? 0
    }
}
