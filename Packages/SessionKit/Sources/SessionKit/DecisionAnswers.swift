import Foundation

/// Where each of an assistant's decisions stands, and the words that take the answers back to it (#6345, Design "What
/// Send answers sends"). Pure: the caller reads the stop set, the item's other stop layers and the listener's own Margins
/// on the item (off the main actor), and this works out the rest.
public enum DecisionAnswers {
    public static let schemaVersion = "spoken-margins.decision-answers.v1"

    public enum State: String, Codable, Equatable, Sendable {
        /// The listener answered: by voice, in writing, or with a tap on a choice.
        case answered
        /// Reached and passed without an answer, and the decision had a default, which stands.
        case defaultTaken = "default_taken"
        /// Reached and passed without an answer, and nobody named a default.
        case open
        /// Never reached: not heard, not landed on.
        case notReached = "not_reached"
    }

    public enum Kind: String, Codable, Equatable, Sendable {
        case voice
        case written
        case choice
    }

    public struct Answer: Equatable, Sendable {
        public var marginId: String
        public var kind: Kind
        /// The words, or nil while a voice answer isn't written out yet.
        public var words: String?
        public var createdAt: Date

        public init(marginId: String, kind: Kind, words: String?, createdAt: Date) {
            self.marginId = marginId
            self.kind = kind
            self.words = words
            self.createdAt = createdAt
        }

        public var wordsPending: Bool { words == nil }
    }

    /// One decision of the set, in reading order.
    public struct Row: Equatable, Sendable, Identifiable {
        /// 1-based, in reading order among the set's decisions.
        public var number: Int
        public var question: String
        public var decision: StopDecision
        public var state: State
        /// Oldest first; the last one is the listener's latest word.
        public var answers: [Answer]
        /// The stop's record id, so the sheet and the player can find it.
        public var stopRecordId: String
        public var id: String { decision.id }

        /// The line under the question on the sheet: `✓ "words"` (the newest answer), "Default · Ship Friday", "Not reached",
    /// "Open · no default".
        public var statusLine: String {
            switch state {
            case .answered:
                guard let latest = answers.last else { return "Answered" }
                guard let words = latest.words else { return "\u{2713} Answered by voice" }
                return "\u{2713} \u{201C}\(words)\u{201D}"
            case .defaultTaken: return "Default \u{00B7} \(decision.defaultOption ?? "")"
            case .open: return "Open \u{00B7} no default"
            case .notReached: return "Not reached"
            }
        }
    }

    /// The decisions of `records` (one stop set), in reading order, with their state.
    /// - Parameters:
    ///   - records: the set's stops; plain stops are left out.
    ///   - related: every stop of the same contributor's sets on the item, live or removed, keyed by layer digest (the set
    ///     itself included). An answer names a stop by its set's digest and stop id; a set the assistant re-sent keeps the
    ///     answers to questions that kept their id.
    ///   - margins: the listener's own Margins on the item.
    public static func rows(
        records: [ImportedCommentaryInterjection],
        related: [String: [ImportedCommentaryInterjection]],
        margins: [Interjection]
    ) -> [Row] {
        // Only answers follow a question's id across rounds. Reached is the stop's own: a new round that kept an id is
        // not reached because the last round was (it may name another default).
        var decisionIdByStop: [String: String] = [:]
        for (digest, stops) in related {
            for stop in stops {
                guard let decision = stop.decision else { continue }
                decisionIdByStop[stopKey(digest, stop.packageScopedId)] = decision.id
            }
        }
        var answersById: [String: [Answer]] = [:]
        for margin in margins where margin.status == "active" {
            guard let link = margin.answersStop,
                  let id = decisionIdByStop[stopKey(link.parentPackageDigest, link.parentPackageScopedId)] else { continue }
            answersById[id, default: []].append(answer(margin))
        }
        let ordered = records.filter { $0.decision != nil }.sorted { lhs, rhs in
            let left = lhs.resolution.localStartChar ?? Int.max
            let right = rhs.resolution.localStartChar ?? Int.max
            return left != right ? left < right : stopNumber(lhs) < stopNumber(rhs)
        }
        return ordered.enumerated().compactMap { index, record in
            guard let decision = record.decision else { return nil }
            let answers = (answersById[decision.id] ?? [])
                .map { reKind($0, decision: decision) }
                .sorted { $0.createdAt < $1.createdAt }
            let reached = decision.reachedAt != nil
            let state: State
            if !answers.isEmpty { state = .answered }
            else if reached { state = decision.hasDefault ? .defaultTaken : .open }
            else { state = .notReached }
            return Row(number: index + 1, question: record.approvedTranscript, decision: decision, state: state,
                       answers: answers, stopRecordId: record.id)
        }
    }

    /// "1 answered · 1 open" under the set's title, or nil when there is nothing to count yet.
    public static func countsLine(_ rows: [Row]) -> String? {
        let answered = rows.filter { $0.state == .answered }.count
        let open = rows.filter { $0.state == .open }.count
        let parts = [answered > 0 ? "\(answered) answered" : nil, open > 0 ? "\(open) open" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    // MARK: - What goes back

    /// The text Send answers shares: sentences the assistant can read, then a JSON block it can parse. Every decision of
    /// the set is in it, tied to its own id. No times, places or other listening data.
    public static func message(title: String, url: String?, by: String, rows: [Row]) -> String {
        var lines = ["Answers to \(by)'s decisions on \u{201C}\(title)\u{201D}, from Spoken Margins."]
        lines.append("")
        for row in rows {
            lines.append("\(row.number). \(row.question) [\(row.decision.id)]")
            lines.append("   " + sentence(row))
        }
        lines.append("")
        lines.append("When a question has more than one answer, the last one is the listener's final word.")
        lines.append("")
        lines.append("```json")
        lines.append(json(title: title, url: url, by: by, rows: rows))
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    static func sentence(_ row: Row) -> String {
        switch row.state {
        case .answered:
            let said = row.answers.map { answer -> String in
                guard let words = answer.words else { return "(answered by voice; the words aren't written out yet)" }
                return "\u{201C}\(words)\u{201D}"
            }
            return "Answered: " + said.joined(separator: ", then ")
        case .defaultTaken: return "Not answered, so your default stands: \(row.decision.defaultOption ?? "")."
        case .open: return "Passed without an answer. It had no default, so it is still open."
        case .notReached: return "Not reached yet."
        }
    }

    struct Payload: Codable, Equatable {
        struct Document: Codable, Equatable {
            var title: String
            var url: String?
        }
        struct Said: Codable, Equatable {
            var words: String?
            var kind: Kind
            var wordsPending: Bool?
        }
        struct Decision: Codable, Equatable {
            var id: String
            var question: String
            var state: State
            var answers: [Said]?
            var `default`: String?
        }
        var schemaVersion: String
        var document: Document
        var by: String
        var decisions: [Decision]
    }

    static func payload(title: String, url: String?, by: String, rows: [Row]) -> Payload {
        Payload(
            schemaVersion: schemaVersion, document: .init(title: title, url: url), by: by,
            decisions: rows.map { row in
                Payload.Decision(
                    id: row.decision.id, question: row.question, state: row.state,
                    answers: row.answers.isEmpty ? nil : row.answers.map {
                        Payload.Said(words: $0.words, kind: $0.kind, wordsPending: $0.wordsPending ? true : nil)
                    },
                    default: row.state == .defaultTaken ? row.decision.defaultOption : nil)
            })
    }

    /// The JSON block alone, keys sorted, one line per decision's worth of fields kept compact.
    public static func json(title: String, url: String?, by: String, rows: [Row]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(payload(title: title, url: url, by: by, rows: rows))) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Hearing a decision

    /// What the voice reads when a decision is reached with Autoplay on: "Claude asks: Ship Friday, or wait a week for new
    /// screenshots? Ship Friday, or Wait a week. If you say nothing, Claude will go with Ship Friday."
    public static func spokenWords(by: String, question: String, decision: StopDecision) -> String {
        let parts = spokenParts(by: by, question: question, decision: decision)
        return "\(parts.intro) \(parts.text)"
    }

    /// The same, as the voice's intro ("Claude asks:") and the rest.
    public static func spokenParts(by: String, question: String, decision: StopDecision) -> (intro: String, text: String) {
        var parts = [question]
        if !decision.options.isEmpty {
            parts.append(orList(decision.options) + ".")
        }
        if let fallback = decision.defaultOption {
            parts.append("If you say nothing, \(by) will go with \(fallback).")
        } else {
            parts.append("There is no default, so it stays open until you answer.")
        }
        return ("\(by) asks:", parts.joined(separator: " "))
    }

    static func orList(_ options: [String]) -> String {
        guard options.count > 1 else { return options.first ?? "" }
        return options.dropLast().joined(separator: ", ") + ", or " + (options.last ?? "")
    }

    // MARK: - Helpers

    /// What the pinned card shows for one decision stop (#6345): its question and choices, and the newest answer the listener
    /// already gave (a voice answer not yet written out reads "your voice answer"). Nil for a stop that is no decision.
    /// `related` is as for `rows`: the contributor's other sets, so an answer given before the assistant re-sent the set
    /// still shows.
    public static func cardDecision(
        for record: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, margins: [Interjection],
        related: [String: [ImportedCommentaryInterjection]] = [:]
    ) -> PinnedMarginCard.Decision? {
        guard let decision = record.decision else { return nil }
        var keys: Set<String> = [stopKey(layer.packageDigest, record.packageScopedId)]
        for (digest, stops) in related {
            for stop in stops where stop.decision?.id == decision.id { keys.insert(stopKey(digest, stop.packageScopedId)) }
        }
        let newest = margins
            .filter { margin in
                margin.status == "active"
                    && margin.answersStop.map { keys.contains(stopKey($0.parentPackageDigest, $0.parentPackageScopedId)) } == true
            }
            .max { $0.createdAt < $1.createdAt }
            .map(answer)
        let answered = newest.map { $0.words.map { decision.choice(matching: $0) ?? $0 } ?? "your voice answer" }
        return PinnedMarginCard.Decision(
            question: record.approvedTranscript, options: decision.options, defaultOption: decision.defaultOption, answeredWith: answered)
    }

    static func stopKey(_ digest: String, _ scopedId: String) -> String { digest + "\u{1F}" + scopedId }

    static func stopNumber(_ record: ImportedCommentaryInterjection) -> Int {
        Int(record.packageScopedId.split(separator: "-").last ?? "") ?? .max
    }

    static func answer(_ margin: Interjection) -> Answer {
        let words = [margin.displayText, margin.cleanedTranscript, margin.transcript]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let kind: Kind = margin.captureKind == .written ? .written : .voice
        return Answer(marginId: margin.id, kind: kind, words: words, createdAt: margin.createdAt)
    }

    /// A written answer whose words are exactly one of the choices is a choice.
    static func reKind(_ answer: Answer, decision: StopDecision) -> Answer {
        guard answer.kind == .written, let words = answer.words, decision.choice(matching: words) != nil else { return answer }
        var copy = answer
        copy.kind = .choice
        return copy
    }
}
