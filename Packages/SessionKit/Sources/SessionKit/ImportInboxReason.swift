import Foundation

/// The reason line under a failed share in Import Inbox (#1972). The store keeps the error's own description so
/// the raw text can still go in diagnostics; the listener reads it only when it reads as a sentence.
public enum ImportInboxReason {
    public static let fallback = "It couldn't be read."

    /// `raw` when it is a plain sentence, else the fallback. A code name, a domain dump or a single token is not one.
    public static func plain(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.contains(where: \.isWhitespace) else { return fallback }
        if text.hasPrefix("Error Domain=") || text.contains("UserInfo=") { return fallback }
        if text.range(of: #"^[a-z][a-z0-9_]*:"#, options: .regularExpression) != nil { return fallback }
        if text.range(of: #"^\w+\(.*\)$"#, options: .regularExpression) != nil { return fallback }
        if text.range(of: #" error -?\d+\.?\)$"#, options: .regularExpression) != nil { return fallback }
        return text
    }
}

extension ImportInboxReason {
    /// The reason at least half of the failed shares give, in its listener form; nil when there is none or they split.
    public static func mainReason(_ reasons: [String]) -> String? {
        guard !reasons.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        var order: [String] = []
        for reason in reasons.map(plain) {
            if counts[reason] == nil { order.append(reason) }
            counts[reason, default: 0] += 1
        }
        guard let top = order.max(by: { counts[$0, default: 0] < counts[$1, default: 0] }) else { return nil }
        return counts[top, default: 0] * 2 >= reasons.count ? top : nil
    }

    /// The line under a failed-share count (#5609): the reason most give, "Most often: …" when the top reason covers
    /// fewer than half but more than one, or a pointer to the list when every share failed differently.
    public static func headline(_ reasons: [String]) -> String? {
        guard !reasons.isEmpty else { return nil }
        if let main = mainReason(reasons) { return main }
        let plainReasons = reasons.map(plain)
        var counts: [String: Int] = [:]
        for reason in plainReasons { counts[reason, default: 0] += 1 }
        if let top = plainReasons.first(where: { counts[$0] == counts.values.max() }), counts[top, default: 0] > 1 {
            return "Most often: \(top)"
        }
        return "Each failed for a different reason. Open the list to see them."
    }

    /// A kind for Diagnostics (#5609). It names the class of failure, never the link, title or error text, so an
    /// export can say why shares failed without carrying anything from the listener's Library.
    public static func diagnosticKind(_ raw: String) -> String {
        let text = raw.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("offline", "internet connection", "network connection", "timed out", "could not connect", "hostname", "network") { return "network" }
        if has("404", "not found", "no longer", "doesn't exist", "does not exist") { return "not_found" }
        if has("401", "403", "denied", "permission", "sign in", "log in", "login", "paywall", "subscription", "forbidden", "browser check") { return "access" }
        if has("not supported", "unsupported", "isn't a podcast", "not a podcast", "no audio", "feed", "no episodes") { return "unsupported" }
        if has("empty", "no text", "no readable", "too short", "couldn't find") { return "no_content" }
        if plain(raw) == fallback { return "unreadable" }
        return "other"
    }

    /// "7 · link:3 article:4 · network:2 unreadable:5": counts only, in a fixed order (#5609).
    public static func diagnosticSummary(_ failures: [(kind: String, reason: String)]) -> String {
        guard !failures.isEmpty else { return "0" }
        func tally(_ keys: [String]) -> String {
            var counts: [String: Int] = [:]
            for key in keys { counts[key, default: 0] += 1 }
            return counts.keys.sorted().map { "\($0):\(counts[$0]!)" }.joined(separator: " ")
        }
        return "\(failures.count) · \(tally(failures.map(\.kind))) · \(tally(failures.map { diagnosticKind($0.reason) }))"
    }
}
