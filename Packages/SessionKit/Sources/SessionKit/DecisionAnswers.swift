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

        /// The Manage sheet's number badge. Its shape carries the state, never colour alone (Design "Sheet").
        public var badge: Badge {
            switch self {
            case .answered: .filledCheck
            case .defaultTaken: .ring
            case .open: .heavyRing
            case .notReached: .dashedRing
            }
        }
    }

    /// A row's badge on the Manage sheet: a filled disc with ✓ (answered), a ring around the number (the default stands), a
    /// heavy ring (open, no default) and a dashed ring (not reached).
    public enum Badge: Equatable, Sendable {
        case filledCheck
        case ring
        case heavyRing
        case dashedRing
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
        return readingOrder(records).enumerated().compactMap { index, record in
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

    /// Every stop set of `layer`'s contributor on the item, keyed by digest, the set itself included: the `related` that
    /// `rows` and `cardDecision` read, so answers follow a question's id into a re-sent set.
    /// Whom a stop set's decisions are answered to, as Send answers names them: the set's `by`, or "your AI".
    public static func askerName(_ layer: ImportedCommentaryLayer) -> String {
        SilentMarginLanding.subject(for: layer).name ?? "your AI"
    }

    public static func related(
        to layer: ImportedCommentaryLayer, layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]
    ) -> [String: [ImportedCommentaryInterjection]] {
        let subject = SilentMarginLanding.subject(for: layer)
        var related: [String: [ImportedCommentaryInterjection]] = [:]
        for other in layers where other.isStopLayer && SilentMarginLanding.subject(for: other) == subject {
            related[other.packageDigest] = records[other.id] ?? []
        }
        related[layer.packageDigest] = records[layer.id] ?? []
        return related
    }

    /// The line under a stop set's card on the item screen ("1 answered · 1 open", Design "Item screen"): nil for a set
    /// with no decision, or none answered or open yet.
    public static func countsLine(
        layer: ImportedCommentaryLayer, layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]],
        margins: [Interjection]
    ) -> String? {
        let own = records[layer.id] ?? []
        guard layer.isStopLayer, own.contains(where: { $0.decision != nil }) else { return nil }
        return countsLine(rows(records: own, related: related(to: layer, layers: layers, records: records), margins: margins))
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
    public static func message(title rawTitle: String, url: String?, by: String, rows: [Row]) -> String {
        let title = AIBriefLink.name(rawTitle)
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

            /// `words` is written as `null` while a voice answer isn't written out (Design "What Send answers sends").
            func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(words, forKey: .words)
                try fields.encode(kind, forKey: .kind)
                try fields.encodeIfPresent(wordsPending, forKey: .wordsPending)
            }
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

    /// The eyebrow over a decision on the Margins tab's sheet: "✦ Claude asks · 9 min in" (#6345 Design). Without a
    /// place, "✦ Claude asks".
    public static func askingEyebrow(by: String, minutesIn: Int?) -> String {
        let head = "\u{2726} \(by) asks"
        guard let minutesIn else { return head }
        return head + " \u{00B7} " + (minutesIn > 0 ? "\(minutesIn) min in" : "at the start")
    }

    /// One choice as the card and the Margins tab draw it: the default first and marked by its shape and its words.
    public struct Choice: Equatable, Sendable, Identifiable {
        public var title: String
        public var isDefault: Bool
        public var id: String { title }
        /// "Ship Friday, default".
        public var accessibilityLabel: String { isDefault ? "\(title), default" : title }
    }

    /// The choices of `decision`, the default first.
    public static func choices(_ decision: StopDecision) -> [Choice] {
        let ordered = decision.options.filter { $0 == decision.defaultOption } + decision.options.filter { $0 != decision.defaultOption }
        return ordered.map { Choice(title: $0, isDefault: $0 == decision.defaultOption) }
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
        let tapped = decision.isPointCheck
            ? margins.first { $0.id == newest?.marginId }?.mark?.stance?.title : nil
        let answered = tapped ?? newest.map { $0.words.map { decision.choice(matching: $0) ?? $0 } ?? "your voice answer" }
        return PinnedMarginCard.Decision(
            question: record.approvedTranscript, options: decision.options, defaultOption: decision.defaultOption, answeredWith: answered,
            place: place(of: record, among: related[layer.packageDigest] ?? [record]))
    }

    /// A decision's place among its set's decisions: "2 of 3".
    public struct Place: Equatable, Sendable {
        public var number: Int
        public var count: Int
    }

    /// Where `record` stands among the decisions of `siblings` (its set's stops), in reading order. Nil when it is not one
    /// of them, or is the set's only decision (never "1 of 1").
    public static func place(of record: ImportedCommentaryInterjection, among siblings: [ImportedCommentaryInterjection]) -> Place? {
        let ordered = readingOrder(siblings)
        guard ordered.count > 1, let index = ordered.firstIndex(where: { $0.id == record.id }) else { return nil }
        return Place(number: index + 1, count: ordered.count)
    }

    /// The decisions of `records`, in reading order: by place (the character in a text, or the time in an episode, #5872),
    /// then by stop number.
    static func readingOrder(_ records: [ImportedCommentaryInterjection]) -> [ImportedCommentaryInterjection] {
        records.filter { $0.decision != nil }.sorted { lhs, rhs in
            let left = lhs.resolution.localStartChar ?? lhs.resolution.localMediaTimeMs ?? Int.max
            let right = rhs.resolution.localStartChar ?? rhs.resolution.localMediaTimeMs ?? Int.max
            return left != right ? left < right : stopNumber(lhs) < stopNumber(rhs)
        }
    }

    static func stopKey(_ digest: String, _ scopedId: String) -> String { digest + "\u{1F}" + scopedId }

    static func stopNumber(_ record: ImportedCommentaryInterjection) -> Int {
        Int(record.packageScopedId.split(separator: "-").last ?? "") ?? .max
    }

    static func answer(_ margin: Interjection) -> Answer {
        var words = [margin.displayText, margin.cleanedTranscript, margin.transcript]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        // A point explained later keeps the stance that was tapped, ahead of the words (#6854).
        if let stance = margin.mark?.stance, margin.mark?.answeredAt != nil {
            words = words.map { "\(stance.title). \($0)" }
        }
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

extension DecisionAnswers {
    /// The points of one stop set still to check: placed on the item, with no answer yet, in reading order (#6854).
    public static func pointsToCheck(
        layer: ImportedCommentaryLayer, layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]],
        margins: [Interjection]
    ) -> [ImportedCommentaryInterjection] {
        let own = records[layer.id] ?? []
        guard layer.isStopLayer, own.contains(where: { $0.decision?.isPointCheck == true }) else { return [] }
        let answered = Set(rows(records: own, related: related(to: layer, layers: layers, records: records), margins: margins)
            .filter { $0.state == .answered }.map(\.stopRecordId))
        return readingOrder(own).filter {
            $0.decision?.isPointCheck == true && !answered.contains($0.id)
                && ($0.resolution.localStartChar != nil || $0.resolution.localMediaTimeMs != nil)
        }
    }
}
