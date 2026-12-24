import Foundation
import SessionKit

/// The parts of the iPhone's extractor that read PDFKit, over ``PDFDocumentInput`` instead.
extension PDFStructuredTextExtractor {
    static func outlineHeadings(in document: PDFDocument) -> [OutlineHeading] {
        (document.outline ?? []).compactMap { entry -> (String, PDFOutlineInput)? in
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty || !document.pages.indices.contains(entry.pageIndex) ? nil : (title, entry)
        }.enumerated().map { id, pair in
            OutlineHeading(
                id: id, title: pair.0, level: min(6, max(1, pair.1.level)), pageIndex: pair.1.pageIndex,
                point: pair.1.y.map { CGPoint(x: pair.1.x ?? 0, y: $0) })
        }
    }

    /// The Kitten lexicon, which stands where iPhone asks the system spell checker.
    static func dictionary(_ wordListURL: URL?) -> ([String]) -> Set<String> {
        { words in
            guard let wordListURL, let list = try? SortedWordList(contentsOf: wordListURL) else { return [] }
            return Set(words.filter { list.contains($0.lowercased()) || list.contains($0) })
        }
    }

    static func lines(from page: PDFPage, detectSuperscripts: Bool = false) -> [TextLine] {
        var result: [TextLine] = []
        for input in page.lines {
            let text = cleaned(input.text)
            guard !text.isEmpty else { continue }
            let bounds = input.bounds?.rect
            let first = firstVisibleRun(input)
            let main = mainPointSize(input) ?? CGFloat(first?.size ?? 0)
            // A raised number read as a line of its own belongs to the line it is printed against (#4256).
            if detectSuperscripts, let bounds, let last = result.indices.last, let lineBounds = result[last].bounds,
               PDFStrayMarkerLine.isMarker(
                   .init(text: text, bounds: bounds, pointSize: Double(main)),
                   atEndOf: .init(text: result[last].text, bounds: lineBounds, pointSize: Double(result[last].mainPointSize))) {
                let start = result[last].text.count
                result[last].text += text
                result[last].smallRuns.append(SmallRun(
                    range: start..<(start + text.count),
                    baselineShift: Double((bounds.minY - lineBounds.minY) / result[last].mainPointSize)))
                continue
            }
            result.append(TextLine(
                text: text, pointSize: CGFloat(first?.size ?? 0), isBold: first?.bold == true, bounds: bounds,
                mainPointSize: main,
                smallRuns: detectSuperscripts && bounds != nil ? smallRuns(in: input, cleanedText: text) : []))
        }
        return result
    }

    private static func firstVisibleRun(_ line: PDFLineInput) -> PDFRunInput? {
        let units = Array(line.text.utf16)
        var start = 0
        for run in line.runs {
            let end = min(units.count, start + run.length)
            if start < end, units[start..<end].contains(where: { !isSpace($0) }) { return run }
            start = end
        }
        return line.runs.first
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        UnicodeScalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
    }

    /// The point size with the most visible characters; the larger on a tie.
    private static func mainPointSize(_ line: PDFLineInput) -> CGFloat? {
        let units = Array(line.text.utf16)
        var countBySize: [CGFloat: Int] = [:]
        var start = 0
        for run in line.runs {
            let end = min(units.count, start + run.length)
            let visible = units[start..<end].filter { !isSpace($0) }.count
            if visible > 0, run.size > 0 { countBySize[CGFloat(run.size), default: 0] += visible }
            start = end
        }
        return countBySize.max { lhs, rhs in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value < rhs.value }?.key
    }

    /// iPhone's `smallRuns`: short runs of smaller type set after other text, each with how far it sits above or below
    /// the letter before it. A glyph box's bottom is its baseline less the font's descent, about 0.22 of the size.
    private static func smallRuns(in line: PDFLineInput, cleanedText: String) -> [SmallRun] {
        let units = Array(line.text.utf16)
        var lengthBySize: [CGFloat: Int] = [:]
        var runs: [(start: Int, length: Int, size: CGFloat, bottom: CGFloat?)] = []
        var start = 0
        for run in line.runs {
            let length = max(0, min(units.count - start, run.length))
            let size = CGFloat(run.size)
            lengthBySize[size, default: 0] += length
            // Neighbouring runs of one size are one run, as PDFKit's font attribute reports them.
            let bottom = run.baseline.map { CGFloat($0) - size * 0.22 }
            if let last = runs.last, last.size == size, last.bottom == bottom {
                runs[runs.count - 1].length += length
            } else {
                runs.append((start, length, size, bottom))
            }
            start += length
        }
        guard runs.count > 1,
              let main = lengthBySize.max(by: { lhs, rhs in lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value })?.key,
              main > 0 else { return [] }
        var small: [(range: Range<Int>, baselineShift: Double?)] = []
        for run in runs where run.size > 0 && run.size <= main * 0.8 && run.start > 0 {
            var length = run.length
            while length > 0, isSpace(units[run.start + length - 1]) { length -= 1 }
            guard length > 0, length <= 12 else { continue }
            var reference = run.start - 1
            while reference > 0, let scalar = UnicodeScalar(units[reference]), !CharacterSet.alphanumerics.contains(scalar) {
                reference -= 1
            }
            let letter = runs.first { reference >= $0.start && reference < $0.start + $0.length }?.bottom
            let shift = run.bottom.flatMap { bottom in letter.map { Double((bottom - $0) / main) } }
            small.append((run.start..<(run.start + length), shift))
        }
        guard !small.isEmpty else { return [] }
        // UTF-16 offsets of the raw line to Characters of the cleaned one, cleaning the way `cleaned` does.
        var output: [Character] = []
        var rawOffsets: [Int] = []
        var utf16 = 0
        for character in line.text {
            let width = character.utf16.count
            defer { utf16 += width }
            if character.unicodeScalars.allSatisfy({ $0.value < 0x20 && $0 != "\t" && $0 != "\n" && $0 != "\r" || $0.value == 0x7F }) { continue }
            if character.isWhitespace {
                if output.last != " " { output.append(" "); rawOffsets.append(utf16) }
                continue
            }
            output.append(character)
            rawOffsets.append(utf16)
        }
        while output.first == " " { output.removeFirst(); rawOffsets.removeFirst() }
        while output.last == " " { output.removeLast(); rawOffsets.removeLast() }
        guard String(output) == cleanedText else { return [] }
        return small.compactMap { run in
            let kept = rawOffsets.indices.filter { run.range.contains(rawOffsets[$0]) }
            guard let first = kept.first, let last = kept.last else { return nil }
            return SmallRun(range: first..<(last + 1), baselineShift: run.baselineShift)
        }
    }
}
