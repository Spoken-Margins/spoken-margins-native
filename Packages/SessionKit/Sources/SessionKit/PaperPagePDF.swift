import Foundation

/// #7201: most paper web pages give only the abstract, and name the paper's open PDF in their `citation_pdf_url` tag
/// (the tag Google Scholar reads). This says when that PDF is worth asking for, whether it is the paper, and what the
/// item says when it couldn't be had. No site list: the page's own tag and the two lengths decide.
public enum PaperPagePDF {
    /// A page with this many words already reads as a whole article (PLOS 4,115, Nature 8,926), so nothing is asked for.
    /// The longest abstract page measured, with its references, had 1,134.
    static let wholePageWords = 4_000
    /// The PDF is the paper when it has this many times the page's words. Abstract pages measured 12 to 140 times;
    /// an article page beside its own PDF measured 0.8 to 1.3 times. A short report on a page padded with author
    /// names (bioRxiv, 1,134 words) is about 2.2 times.
    static let paperRatio = 1.8
    /// Only a page this short is said to be short of its paper when the PDF can't be read: a whole short article
    /// (a 2,260-word editorial on PubMed Central) also names a PDF that answers with a web page.
    static let markedPageWords = 1_500

    /// Appended to a page kept without its paper, so it is said aloud and seen where the item ends.
    public static let closingLine = "That is all this web page showed. The paper's PDF couldn't be read here. "
        + "If there is more to the paper, share its PDF to Spoken Margins."
    /// The banner when that page is added.
    public static let addedMessage = "Added only what the page showed. The paper's PDF couldn't be read."

    /// The https PDF address to ask for before saving this page; nil when the page is to be saved as it is.
    public static func candidate(for handoff: BrowserTextHandoff) -> URL? {
        guard handoff.captureMode == .readablePage, handoff.itemId == nil, let named = handoff.paperPDF,
              let link = SecureWebLink(named), wordCount(handoff.text) < wholePageWords else { return nil }
        return link.url
    }

    public static func isThePaper(pdfText: String, pageText: String) -> Bool {
        Double(wordCount(pdfText)) >= paperRatio * Double(wordCount(pageText))
    }

    /// The page to save when its PDF couldn't be read.
    public static func pageOnly(_ handoff: BrowserTextHandoff) -> BrowserTextHandoff {
        guard !isPageOnly(handoff.text), wordCount(handoff.text) < markedPageWords else { return handoff }
        var page = handoff
        page.text = handoff.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + closingLine
        return page
    }

    public static func isPageOnly(_ itemText: String) -> Bool {
        itemText.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(closingLine)
    }

    /// The same page, kept once with the closing line and once without: one item, not two.
    static func differOnlyByClosingLine(_ first: String, _ second: String) -> Bool {
        func bare(_ text: String) -> String {
            var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasSuffix(closingLine) { body.removeLast(closingLine.count) }
            return body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return isPageOnly(first) != isPageOnly(second) && bare(first) == bare(second)
    }

    /// Words between spaces, plus half of each Chinese or Japanese character, which are written without spaces.
    static func wordCount(_ text: String) -> Int {
        var words = 0, ideographs = 0, inWord = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                ideographs += 1
                inWord = false
            default:
                if scalar.properties.isWhitespace {
                    inWord = false
                } else if !inWord {
                    words += 1
                    inWord = true
                }
            }
        }
        return words + ideographs / 2
    }
}
