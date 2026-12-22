import Foundation

/// Display-only text that gives a long, space-free token places to break, so at large text sizes the system wraps it
/// at a sensible point instead of hyphenating it mid-word ("Old handout.-doc", "IMG_0412.HEI / C", #6769). The added
/// character is a zero-width space (U+200B): invisible and never read aloud, but a view that VoiceOver reads should
/// still label itself with the plain string.
public enum DisplayLineBreaks {
    static let zeroWidthSpace: Character = "\u{200B}"

    /// A file name with a break chance before each "." (so the extension's dot starts the next line) and after each
    /// "_" and "-". Nothing is added at either end, so ".DS_Store" doesn't start with an empty break.
    public static func fileName(_ name: String) -> String {
        var result = ""
        for character in name {
            if character == ".", !result.isEmpty { result.append(zeroWidthSpace) }
            result.append(character)
            if character == "_" || character == "-" { result.append(zeroWidthSpace) }
        }
        if result.last == zeroWidthSpace { result.removeLast() }
        return result
    }

    /// A web address with a break chance after each "/", "-" and ".", so a long one breaks there.
    public static func address(_ address: String) -> String {
        var result = ""
        for character in address {
            result.append(character)
            if character == "/" || character == "-" || character == "." { result.append(zeroWidthSpace) }
        }
        return result
    }
}
