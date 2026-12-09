import Foundation

/// Whether a PDF being imported is the PDF an item already holds, read again, or another one (#6001). A title, a file
/// name and an id made from them never say so: two students' papers share all three. The file's own hash does, and where
/// none was recorded (a PDF added before #4338), the words do. In doubt the answer is no, and both are kept.
enum PDFReimportIdentity {
    /// - Parameters:
    ///   - existingDocument: the document stored beside the item; nil for a PDF read before extraction v2.
    ///   - isWebAddress: the PDF came from a web address. A publisher may serve one paper in new bytes on every download,
    ///     so there different bytes with the same words are one paper. A shared file with other bytes is another file,
    ///     even with the same words: two filled-in copies of one form have the same printed text.
    static func isSamePDF(
        existing: Item, existingDocument: StructuredDocument?, document: StructuredDocument, isWebAddress: Bool
    ) -> Bool {
        if let old = existingDocument?.extraction.sourceSHA256, let new = document.extraction.sourceSHA256 {
            if old == new { return true }
            if !isWebAddress { return false }
        }
        guard let existingText = existing.text else { return false }
        if existingText == document.text { return true }
        // Extraction v2 keeps every word of the PDF, so another reading of it has the same words in the same order.
        if existingDocument != nil { return words(existingText) == words(document.text) }
        return isEarlierReading(existingText, title: existing.title, of: document)
    }

    /// Extraction v1 left out running heads, contents lines and the reference list, which v2 keeps under their own roles,
    /// and could put the PDF's title first. The old text is an earlier reading of this PDF when, after that title, it is
    /// the document's segments in order, each whole, with only such segments missing: no word of the old text is lost,
    /// and no sentence of the new one is new.
    private static func isEarlierReading(_ oldText: String, title: String, of document: StructuredDocument) -> Bool {
        let old = words(oldText)
        guard !old.isEmpty else { return false }
        let characters = Array(document.text)
        // How far into the old words the segments so far can reach.
        var reached: Set<Int> = [0]
        let titleWords = words(title)
        if old.starts(with: titleWords) { reached.insert(titleWords.count) }
        for segment in document.segments {
            guard segment.range.start >= 0, segment.range.length >= 0, segment.range.end <= characters.count else { return false }
            let part = words(String(characters[segment.range.start..<segment.range.end]))
            let matched = reached
                .filter { $0 + part.count <= old.count && old[$0..<($0 + part.count)].elementsEqual(part) }
                .map { $0 + part.count }
            reached = leftOutByV1.contains(segment.role) ? reached.union(matched) : Set(matched)
            if reached.isEmpty { return false }
        }
        return reached.contains(old.count)
    }

    private static let leftOutByV1: Set<StructuredDocument.Role> = [.title, .frontMatter, .pageHeader, .pageFooter, .reference]

    /// The words of a text, whatever its line breaks. A hyphen inside a word is dropped with any break after it, so
    /// "agree-" + "ment" and "agreement" are one word. Case, punctuation and numbers count: a revision may change only those.
    static func words(_ text: String) -> [Substring] {
        text.replacingOccurrences(of: #"(?<=\p{L})[-\x{AD}\x{2010}\x{2011}]\s*(?=\p{L})"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
    }
}
