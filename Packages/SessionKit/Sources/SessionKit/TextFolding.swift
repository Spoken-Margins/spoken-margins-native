import Foundation

/// A text folded to its letters and digits: case and accents folded, every run of anything else one space. The shared
/// packet matcher (`PortableArticleAnchorResolver.normalizedContentSHA256`) and the draft matcher (`DraftMatch`, #5523)
/// both fold through this, so "the same text" means the same thing to both.
public enum TextFolding {
    private static let locale = Locale(identifier: "en_US_POSIX")

    public static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(with: locale)
    }
}
