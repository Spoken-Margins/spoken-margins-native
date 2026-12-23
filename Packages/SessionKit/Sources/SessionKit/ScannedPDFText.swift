import Foundation

/// A scanned PDF read from its page pictures (#6408): which pages need reading, and how the lines on-device text
/// recognition finds on them become the lines of a structured document, in reading order, with page furniture labelled
/// and every line kept on its page. The recognition itself is the app's (Vision); everything after it is here.
public enum ScannedPDFText {
    /// A page whose text layer has fewer letters than this is a picture of a page: a scan, or a scan with a stamp
    /// ("Licensed copy, do not distribute") over it. A page of real text has well over a thousand.
    public static let minimumTextLayerCharacters = 200

    /// One line the recognizer found, with where it sits on its page as fractions of the page, origin bottom left.
    public struct RecognizedLine: Equatable, Sendable {
        public var text: String
        public var bounds: PDFNormalizedRect

        public init(text: String, bounds: PDFNormalizedRect) {
            self.text = text
            self.bounds = bounds
        }
    }

    /// The pages to read from their pictures, given each page's text layer and whether the page draws a picture. A page
    /// is a picture when its text layer is empty, or when it draws a picture and its short text is the same short text
    /// that sits on other short pages too (a stamp over every scan). A short page of its own words (a slide, a poem, a
    /// chapter opener) is text, and so is a short page with no picture under its words, however alike its neighbours
    /// read: a collection whose story pages differ only by their numbers was read as a scan and lost its chapters
    /// (#6603). A PDF is read this way only when half or more of its pages are pictures, so a PDF of text with a few
    /// figure pages keeps its exact text, and a scan with a typed cover page is still read. Empty means: use the text
    /// layer as it is.
    public static func pagesToRecognize(textLayerByPage texts: [String?], drawsPictureByPage pictures: [Bool]) -> [Int] {
        guard !texts.isEmpty else { return [] }
        let counts = texts.map(textLayerCharacterCount)
        func drawsPicture(_ index: Int) -> Bool { index < pictures.count && pictures[index] }
        let short = texts.indices.filter { counts[$0] < minimumTextLayerCharacters }
        // Only short pages that are empty or draw a picture can be scans; typed short pages don't raise the bar a stamp
        // must clear, or a scan with a few typed pages among it would go unread.
        let candidates = short.filter { counts[$0] == 0 || drawsPicture($0) }
        var stampPages: [String: Int] = [:]
        for index in candidates where counts[index] > 0 { stampPages[stampKey(texts[index]), default: 0] += 1 }
        let picturePages = candidates.filter { index in
            counts[index] == 0 || (stampPages[stampKey(texts[index])] ?? 0) >= max(2, (candidates.count + 1) / 2)
        }
        guard picturePages.count * 2 >= texts.count else { return [] }
        return picturePages
    }

    /// A short text layer with its numbers and spacing taken out, so the same stamp on pages 3 and 4 matches.
    static func stampKey(_ text: String?) -> String {
        let folded = (text ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.letters.contains($0) }))
    }

    /// Non-space characters in a page's text layer, as `pagesToRecognize` counts them.
    public static func textLayerCharacterCount(_ text: String?) -> Int {
        guard let text else { return 0 }
        return text.unicodeScalars.reduce(0) { $0 + (CharacterSet.whitespacesAndNewlines.contains($1) ? 0 : 1) }
    }

    /// One page's lines in reading order: top to bottom, and on a two-column page the left column before the right.
    /// A page is two columns only when at least three lines sit wholly in each half; then a line that crosses the
    /// page's middle (a title, a one-column paragraph) closes the columns above it. Any other page (a short last line,
    /// an indented quote, a date set right) reads top to bottom.
    public static func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        func top(_ line: RecognizedLine) -> Double { line.bounds.y + line.bounds.height }
        func spansMiddle(_ line: RecognizedLine) -> Bool { line.bounds.x < 0.45 && line.bounds.x + line.bounds.width > 0.55 }
        let sorted = lines.sorted { top($0) != top($1) ? top($0) > top($1) : $0.bounds.x < $1.bounds.x }
        let leftOnly = lines.filter { $0.bounds.x + $0.bounds.width <= 0.52 }.count
        let rightOnly = lines.filter { $0.bounds.x >= 0.48 }.count
        guard leftOnly >= 3, rightOnly >= 3 else { return sorted }
        var ordered: [RecognizedLine] = []
        var left: [RecognizedLine] = []
        var right: [RecognizedLine] = []
        func closeBand() {
            ordered += left + right
            left = []
            right = []
        }
        for line in sorted {
            if spansMiddle(line) {
                closeBand()
                ordered.append(line)
            } else if line.bounds.x + line.bounds.width / 2 < 0.5 {
                left.append(line)
            } else {
                right.append(line)
            }
        }
        closeBand()
        return ordered
    }

    /// The document lines of the read pages, keyed by page index, in page order. Within a page the lines are in
    /// reading order. A line at the top or bottom edge of its page that is only a page number, or whose words repeat
    /// at the edge of several pages (a running head, a copy-shop stamp), is page furniture and stays silent.
    ///
    /// How many pages a repeat needs: on three or more read pages, at least three (and a fifth of the pages on a long
    /// scan), at either edge. On two read pages (a two-page chapter scan, #6519) a repeat can only be two, so both
    /// pages must carry the same words at the same edge: a running head on both tops is furniture, while the same words
    /// at the top of one page and the bottom of the other are left as body. Two pages of one scan opening with the same
    /// four or more letters in the top tenth of the page is page furniture far more often than prose. One read page has
    /// no repeats.
    public static func documentLines(recognizedPages: [Int: [RecognizedLine]]) -> [StructuredDocumentLine] {
        let pages = recognizedPages.keys.sorted().map { (index: $0, lines: readingOrder(recognizedPages[$0] ?? [])) }
        let twoPages = pages.count == 2
        // On two pages the edge is part of the key, so a match must sit at the same edge of both.
        func repeatKey(_ text: String, _ edge: Edge) -> String {
            let key = furnitureKey(text)
            guard !key.isEmpty else { return "" }
            return twoPages ? "\(edge == .top ? "top" : "bottom")|\(key)" : key
        }
        var edgeKeyPages: [String: Set<Int>] = [:]
        for page in pages {
            for line in page.lines {
                guard let lineEdge = edge(of: line) else { continue }
                let key = repeatKey(line.text, lineEdge)
                if !key.isEmpty { edgeKeyPages[key, default: []].insert(page.index) }
            }
        }
        let repeatsOn = twoPages ? 2 : max(3, (pages.count + 4) / 5)
        var result: [StructuredDocumentLine] = []
        for page in pages {
            for line in page.lines {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                var role = StructuredDocument.Role.body
                if let edge = edge(of: line) {
                    let key = repeatKey(text, edge)
                    if isPageNumber(text) || (!key.isEmpty && (edgeKeyPages[key]?.count ?? 0) >= repeatsOn) {
                        role = edge == .top ? .pageHeader : .pageFooter
                    }
                }
                result.append(StructuredDocumentLine(text: text, role: role, pageIndex: page.index))
            }
        }
        return result
    }

    /// The text-layer lines of the pages not read from pictures, with the read pages' lines put in their place, in
    /// page order. A text-layer line on a read page (a stamp over the scan) is dropped: the recognizer read it too.
    /// A line with no page stays where it was relative to the lines around it.
    public static func merge(textLayer: [StructuredDocumentLine], recognized: [StructuredDocumentLine], recognizedPages: Set<Int>) -> [StructuredDocumentLine] {
        let kept = textLayer.filter { line in line.pageIndex.map { !recognizedPages.contains($0) } ?? true }
        var result: [StructuredDocumentLine] = []
        var pending = recognized[...]
        var lastPage = -1
        for line in kept {
            if let page = line.pageIndex {
                while let next = pending.first, (next.pageIndex ?? lastPage) < page {
                    result.append(next)
                    pending = pending.dropFirst()
                }
                lastPage = page
            }
            result.append(line)
        }
        result += pending
        return result
    }

    private enum Edge { case top, bottom }

    /// The band at a page's top or bottom where running heads, page numbers and stamps sit.
    private static func edge(of line: RecognizedLine) -> Edge? {
        if line.bounds.y >= 0.9 { return .top }
        if line.bounds.y + line.bounds.height <= 0.1 { return .bottom }
        return nil
    }

    /// "12", "- 12 -", "Page 12", "xii": a printed page number. Roman numbers only in lower case, as front matter is
    /// numbered, and only well formed, so "civil" or a lone "I" is a word.
    static func isPageNumber(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—.|[]()"))
        if trimmed.range(of: #"^(?i:page\s+|p\.\s*)?[0-9]{1,4}$"#, options: .regularExpression) != nil { return true }
        return !trimmed.isEmpty
            && trimmed.range(of: #"^(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})$"#, options: .regularExpression) != nil
    }

    /// An edge line's words with numbers taken out, folded, so "Chapter 3 · 41" and "Chapter 3 · 42" match. Empty for
    /// a line with under four letters, which is too little to call a repeat.
    static func furnitureKey(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let letters = folded.unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }
        let words = String(String.UnicodeScalarView(letters)).split(separator: " ")
        let key = words.joined(separator: " ")
        return key.filter(\.isLetter).count >= 4 ? key : ""
    }
}
