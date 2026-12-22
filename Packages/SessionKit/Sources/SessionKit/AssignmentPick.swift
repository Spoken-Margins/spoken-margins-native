import Foundation

/// The "Keep these together?" sheet's starting guess (#6007): which of several documents picked at once is the
/// assignment, and the collection's name. Only file names are read; the listener changes either on the sheet.
public enum AssignmentPick {
    /// Words that name an assignment sheet in a file name, matched as whole words in any case, with accents ignored.
    static let assignmentWords: Set<String> = [
        "assignment", "assignments", "prompt", "prompts", "essay", "brief", "question", "questions", "task", "tasks",
        "homework", "hw", "syllabus", "rubric", "instructions",
    ]

    /// The index in `titles` of the first one that reads like an assignment, or nil when none does.
    public static func assignmentIndex(titles: [String]) -> Int? {
        titles.firstIndex { looksLikeAssignment($0) }
    }

    public static func looksLikeAssignment(_ title: String) -> Bool {
        !assignmentWords.isDisjoint(with: words(of: title))
    }

    /// The name the sheet starts with: the assignment's title, else the first title, tidied; "Assignment" when that
    /// leaves nothing.
    public static func suggestedName(titles: [String], assignmentIndex: Int?) -> String {
        let source = assignmentIndex.flatMap { titles.indices.contains($0) ? titles[$0] : nil } ?? titles.first ?? ""
        let name = tidy(source)
        return name.isEmpty ? "Assignment" : name
    }

    /// `titles` in the order they go into the collection: the assignment first, the rest as picked.
    public static func ordered<T>(_ items: [T], assignmentIndex: Int?) -> [T] {
        guard let assignmentIndex, items.indices.contains(assignmentIndex) else { return items }
        var rest = items
        let first = rest.remove(at: assignmentIndex)
        return [first] + rest
    }

    /// A file name without its extension, with `_` and runs of white space made single spaces.
    static func tidy(_ title: String) -> String {
        var name = title.precomposedStringWithCanonicalMapping
        let lower = name.lowercased()
        for ext in [".docx", ".doc", ".pdf", ".txt", ".md"] where lower.hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
            break
        }
        name = name.replacingOccurrences(of: "_", with: " ")
        return name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func words(of title: String) -> Set<String> {
        let folded = tidy(title).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var words = Set<String>()
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else {
                if !current.isEmpty { words.insert(current) }
                current = ""
            }
        }
        if !current.isEmpty { words.insert(current) }
        return words
    }
}
