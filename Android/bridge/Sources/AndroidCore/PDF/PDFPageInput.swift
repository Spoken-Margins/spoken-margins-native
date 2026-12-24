import Foundation
import SessionKit

// What Kotlin reads from a PDF with PdfBox, under the names the iPhone's rules use for PDFKit's types.
// Coordinates are PDF space: points, origin at the bottom left of the page.

struct PDFRectInput: Codable, Sendable {
    let x: Double, y: Double, width: Double, height: Double
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Characters of a line set in one size and weight on one baseline. `length` counts UTF-16 units.
struct PDFRunInput: Codable, Sendable {
    let length: Int
    let size: Double
    var bold: Bool?
    var baseline: Double?
}

struct PDFLineInput: Codable, Sendable {
    let text: String
    var bounds: PDFRectInput?
    let runs: [PDFRunInput]
}

struct PDFPageInput: Codable, Sendable {
    let mediaBox: PDFRectInput
    var cropBox: PDFRectInput?
    var rotation: Int
    let lines: [PDFLineInput]

    enum Box { case mediaBox, cropBox }
    func bounds(for box: Box) -> CGRect { box == .cropBox ? (cropBox ?? mediaBox).rect : mediaBox.rect }
    var string: String? { lines.map(\.text).joined(separator: "\n") }
}

enum PDFDocumentAttribute: Hashable { case titleAttribute, authorAttribute, creationDateAttribute }

struct PDFOutlineInput: Codable, Sendable {
    let title: String
    let level: Int
    let pageIndex: Int
    var x: Double?
    var y: Double?
}

struct PDFDocumentInput: Codable, Sendable {
    let pages: [PDFPageInput]
    var outline: [PDFOutlineInput]?
    var title: String?
    var author: String?
    var created: Date?

    var pageCount: Int { pages.count }
    func page(at index: Int) -> PDFPageInput? { pages.indices.contains(index) ? pages[index] : nil }
    var documentAttributes: [PDFDocumentAttribute: Any]? {
        var attributes: [PDFDocumentAttribute: Any] = [:]
        attributes[.titleAttribute] = title
        attributes[.authorAttribute] = author
        attributes[.creationDateAttribute] = created
        return attributes
    }
}

typealias PDFDocument = PDFDocumentInput
typealias PDFPage = PDFPageInput
