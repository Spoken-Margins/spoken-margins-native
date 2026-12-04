import Foundation

/// One rule as the listener's AI wrote it (#4050), before it is checked against what the listener follows. Kept as
/// written, so the check runs again when the Rules screen draws: a show unfollowed after the paste is then left out.
public struct AIRuleDraft: Codable, Equatable, Sendable {
    public var action: String
    public var words: [String]
    /// A follow id from the review file (a subscription id).
    public var show: String?
    /// One of the listener's collections, by name.
    public var collection: String?
    public var why: String?

    public init(action: String, words: [String], show: String? = nil, collection: String? = nil, why: String? = nil) {
        self.action = action
        self.words = words
        self.show = show
        self.collection = collection
        self.why = why
    }
}

/// One of the listener's own Margins the AI thinks is worth sending to a friend.
public struct AIWorthSendingPick: Codable, Equatable, Sendable {
    public var sessionId: String
    public var marginId: String
    public var why: String?

    public init(sessionId: String, marginId: String, why: String? = nil) {
        self.sessionId = sessionId
        self.marginId = marginId
        self.why = why
    }
}

/// Reads a reply from the listener's AI for its `spokenmargins.rules` block (#4050). The reply is prose around one JSON
/// block, often in a code fence, sometimes with curly quotes. Pure, and bounded by `maxBytes`; call it off the main actor.
public enum AIRulesReply {
    public static let format = "spokenmargins.rules"
    public static let version = 1
    public static let maxBytes = 1_000_000
    public static let maxWhyCharacters = 200
    /// At most this many rules are read from one reply; the ones past `ListeningRuleWords.maxRules` are left out anyway.
    static let maxDrafts = 400
    static let maxWorthSending = 10
    static let maxCandidates = 16

    /// The template's placeholders. A block holding one is the example from the review file's instructions, echoed back,
    /// and is never read.
    static let placeholders = ["SHOW ID FROM THIS FILE", "ONE OF MY COLLECTION NAMES", "A MARGIN'S LINK FROM THIS FILE"]

    public struct Content: Equatable, Sendable {
        public var rules: [AIRuleDraft]
        public var worthSending: [AIWorthSendingPick]

        public init(rules: [AIRuleDraft], worthSending: [AIWorthSendingPick]) {
            self.rules = rules
            self.worthSending = worthSending
        }
    }

    public enum Reading: Equatable, Sendable {
        case rules(Content)
        case refused(String)
    }

    /// A plain substring check, cheap enough for the main thread: the text names `"format"` and the rules format, or the
    /// review file's (its JSON block copied from View › alone, which `read` names). Paste routes check this before the
    /// link list marker.
    public static func mightContain(_ text: String) -> Bool {
        (text.contains(format) || text.contains(ListeningReviewFile.format))
            && (text.contains("\"format\"") || text.contains("“format”"))
    }

    public static func read(_ text: String) -> Reading {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .refused(AIRulesWords.nothingCopied) }
        if text.utf8.count > maxBytes { return .refused(AIRulesWords.tooMuch) }
        var sawReviewFile = false
        var sawBrokenBlock = false
        for candidate in candidates(in: text).prefix(maxCandidates) {
            if placeholders.contains(where: candidate.contains) { continue }
            guard let object = parse(candidate) else {
                if candidate.contains(format) { sawBrokenBlock = true }
                continue
            }
            let format = object["format"] as? String
            if format == ListeningReviewFile.format { sawReviewFile = true }
            guard format == Self.format else { continue }
            if let version = object["version"] as? Int, version > Self.version { return .refused(AIRulesWords.newerVersion) }
            let content = Content(rules: drafts(object["rules"]), worthSending: picks(object["worthSending"]))
            if content.rules.isEmpty, content.worthSending.isEmpty { return .refused(AIRulesWords.noRules) }
            return .rules(content)
        }
        if sawReviewFile { return .refused(AIRulesWords.reviewFile) }
        if sawBrokenBlock || endsInsideABlock(text) { return .refused(AIRulesWords.cutOff) }
        return .refused(AIRulesWords.noRules)
    }

    // MARK: Finding the block

    /// Each fenced block in order, then each outermost balanced `{…}` in the text, earliest first.
    static func candidates(in text: String) -> [String] {
        var found = LinkListText.fencedBlocks(in: text).filter { $0.hasPrefix("{") }
        let bytes = Array(text.utf8)
        let closed = LinkListText.scanObjects(in: bytes).closed
        let outermost = closed
            .filter { range in !closed.contains { $0 != range && $0.contains(range.lowerBound) && $0.contains(range.upperBound) } }
            .sorted { $0.lowerBound < $1.lowerBound }
        for range in outermost {
            if let object = String(bytes: bytes[range], encoding: .utf8), !found.contains(object) { found.append(object) }
        }
        return found
    }

    /// The raw text first; only if that fails, with the curly quotes around strings straightened and trailing commas
    /// dropped. So a `why` that holds “quotes” survives, in a block that is otherwise plain JSON or curly throughout.
    static func parse(_ candidate: String) -> [String: Any]? {
        if let object = jsonObject(candidate) { return object }
        return jsonObject(cleaned(candidate))
    }

    private static func jsonObject(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    static func cleaned(_ text: String) -> String {
        // A curly double quote is straightened only where it opens a string (after `{ [ , :` or at the start) or closes
        // one (before `: , } ]` or at the end), so curly quotes inside a value stay as written.
        var straightened = text
            .replacingOccurrences(of: #"(^|[\{\[,:])(\s*)[“”„]"#, with: "$1$2\"", options: .regularExpression)
            .replacingOccurrences(of: #"[“”](\s*(?:[:,\}\]]|$))"#, with: "\"$1", options: .regularExpression)
        for (curly, plain) in [("‘", "'"), ("’", "'")] {
            straightened = straightened.replacingOccurrences(of: curly, with: plain)
        }
        return straightened.replacingOccurrences(of: #",(\s*[}\]])"#, with: "$1", options: .regularExpression)
    }

    /// The reply stops inside an open object after the format is named as a value: the AI's message was cut off.
    private static func endsInsideABlock(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let firstOpen = LinkListText.scanObjects(in: bytes).unclosedStarts.min() else { return false }
        return LinkListText.offsets(of: Array(format.utf8), in: bytes)
            .contains { $0 > firstOpen && LinkListText.startsAJSONValue(at: $0, in: bytes) }
    }

    // MARK: Reading the block

    private static func drafts(_ value: Any?) -> [AIRuleDraft] {
        guard let list = value as? [Any] else { return [] }
        return list.prefix(maxDrafts).compactMap { element in
            guard let rule = element as? [String: Any] else { return nil }
            let words: [String]
            if let array = rule["words"] as? [Any] {
                words = array.compactMap { $0 as? String }
            } else if let single = rule["words"] as? String {
                words = ListeningRuleWords.split(single)
            } else {
                words = []
            }
            return AIRuleDraft(
                action: (rule["action"] as? String) ?? "",
                words: words,
                show: nonEmpty(rule["show"]),
                collection: nonEmpty(rule["collection"]),
                why: nonEmpty(rule["why"]).map(trimmedWhy)
            )
        }
    }

    /// Only links that parse as this app's Margin links; which of them are the listener's own is checked when drawn.
    private static func picks(_ value: Any?) -> [AIWorthSendingPick] {
        guard let list = value as? [Any] else { return [] }
        var picks: [AIWorthSendingPick] = []
        for element in list {
            guard picks.count < maxWorthSending, let pick = element as? [String: Any],
                  let link = nonEmpty(pick["link"]), let url = URL(string: link), let parsed = MarginDeepLink(url: url),
                  !picks.contains(where: { $0.sessionId == parsed.sessionId && $0.marginId == parsed.marginId }) else { continue }
            picks.append(AIWorthSendingPick(sessionId: parsed.sessionId, marginId: parsed.marginId, why: nonEmpty(pick["why"]).map(trimmedWhy)))
        }
        return picks
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func trimmedWhy(_ why: String) -> String {
        why.count > maxWhyCharacters ? String(why.prefix(maxWhyCharacters)) : why
    }
}
