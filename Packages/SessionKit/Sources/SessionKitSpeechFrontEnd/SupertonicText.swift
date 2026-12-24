// Adapted from Supertone Inc.'s official Supertonic Swift ONNX example.
// Original source: https://github.com/supertone-inc/supertonic
// Copyright (c) 2026 Supertone Inc. Licensed under the MIT License.

import Foundation

/// The text Supertonic is given, and the ids its models read. Foundation only, so the Android app's core uses the
/// same rules as the iPhone app.
public enum SupertonicText {
    public static let availableLanguages = ["en", "ko", "ja", "ar", "bg", "cs", "da", "de", "el", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi", "na"]

    /// One id per code point of the preprocessed text, from the model's `unicode_indexer.json`; -1 past its end.
    public static func ids(for text: String, language: String, indexer: [Int64]) -> [Int64] {
        preprocess(text, lang: language).unicodeScalars.map { scalar in
            let value = Int(scalar.value)
            return value < indexer.count ? indexer[value] : -1
        }
    }

    public static func preprocess(_ text: String, lang: String) -> String {
        // Use NFKD (decomposed) for proper Hangul Jamo decomposition
        var text = text.decomposedStringWithCompatibilityMapping

        // Remove emojis (wide Unicode range)
        // Swift NSRegularExpression doesn't support Unicode escapes above \uFFFF
        // Use character filtering instead
        text = text.unicodeScalars.filter { scalar in
            let value = scalar.value
            return !((value >= 0x1F600 && value <= 0x1F64F) ||
                     (value >= 0x1F300 && value <= 0x1F5FF) ||
                     (value >= 0x1F680 && value <= 0x1F6FF) ||
                     (value >= 0x1F700 && value <= 0x1F77F) ||
                     (value >= 0x1F780 && value <= 0x1F7FF) ||
                     (value >= 0x1F800 && value <= 0x1F8FF) ||
                     (value >= 0x1F900 && value <= 0x1F9FF) ||
                     (value >= 0x1FA00 && value <= 0x1FA6F) ||
                     (value >= 0x1FA70 && value <= 0x1FAFF) ||
                     (value >= 0x2600 && value <= 0x26FF) ||
                     (value >= 0x2700 && value <= 0x27BF) ||
                     (value >= 0x1F1E6 && value <= 0x1F1FF))
        }.map { String($0) }.joined()

        // Replace various dashes and symbols
        let replacements: [String: String] = [
            "–": "-",      // en dash
            "‑": "-",      // non-breaking hyphen
            "—": "-",      // em dash
            "_": " ",      // underscore
            "\u{201C}": "\"",     // left double quote
            "\u{201D}": "\"",     // right double quote
            "\u{2018}": "'",      // left single quote
            "\u{2019}": "'",      // right single quote
            "´": "'",      // acute accent
            "`": "'",      // grave accent
            "[": " ",      // left bracket
            "]": " ",      // right bracket
            "|": " ",      // vertical bar
            "/": " ",      // slash
            "#": " ",      // hash
            "→": " ",      // right arrow
            "←": " ",      // left arrow
        ]

        for (old, new) in replacements {
            text = text.replacingOccurrences(of: old, with: new)
        }

        // Remove special symbols
        let specialSymbols = ["♥", "☆", "♡", "©", "\\"]
        for symbol in specialSymbols {
            text = text.replacingOccurrences(of: symbol, with: "")
        }

        // Replace known expressions
        let exprReplacements: [String: String] = [
            "@": " at ",
            "e.g.,": "for example, ",
            "i.e.,": "that is, ",
        ]

        for (old, new) in exprReplacements {
            text = text.replacingOccurrences(of: old, with: new)
        }

        // Fix spacing around punctuation
        text = text.replacingOccurrences(of: " ,", with: ",")
        text = text.replacingOccurrences(of: " .", with: ".")
        text = text.replacingOccurrences(of: " !", with: "!")
        text = text.replacingOccurrences(of: " ?", with: "?")
        text = text.replacingOccurrences(of: " ;", with: ";")
        text = text.replacingOccurrences(of: " :", with: ":")
        text = text.replacingOccurrences(of: " '", with: "'")

        // Remove duplicate quotes
        while text.contains("\"\"") {
            text = text.replacingOccurrences(of: "\"\"", with: "\"")
        }
        while text.contains("''") {
            text = text.replacingOccurrences(of: "''", with: "'")
        }
        while text.contains("``") {
            text = text.replacingOccurrences(of: "``", with: "`")
        }

        // Remove extra spaces
        let whitespacePattern = try! NSRegularExpression(pattern: "\\s+")
        let whitespaceRange = NSRange(text.startIndex..., in: text)
        text = whitespacePattern.stringByReplacingMatches(in: text, range: whitespaceRange, withTemplate: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // If text doesn't end with punctuation, quotes, or closing brackets, add a period
        if !text.isEmpty {
            let punctPattern = try! NSRegularExpression(pattern: "[.!?;:,'\"\\u201C\\u201D\\u2018\\u2019)\\]}…。」』】〉》›»]$")
            let punctRange = NSRange(text.startIndex..., in: text)
            if punctPattern.firstMatch(in: text, range: punctRange) == nil {
                text += "."
            }
        }

        // Validate language
        guard availableLanguages.contains(lang) else {
            fatalError("Invalid language: \(lang). Available: \(availableLanguages.joined(separator: ", "))")
        }

        // Wrap text with language tags
        text = "<\(lang)>\(text)</\(lang)>"

        return text
    }
}
