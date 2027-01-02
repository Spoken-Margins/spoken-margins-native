import AppKit
import CryptoKit
import Foundation
import PDFKit

/// `--figure-clips`: the pictures the app would cut for a paper's picture-only figures (#4587), to look at. One folder
/// per paper with a PNG for each caption float and a summary.json. The box and the cut are the app's own copied code
/// (the extractor, the document builder, `PDFClipGeometry`, `PDFClipBlankCheck`); only the drawing is repeated here,
/// from `PDFClipRenderer`, which needs UIKit.
func runFigureClips(_ entries: [[String: Any]], only: Set<String>, pdfDirectory: URL, to directory: URL, wordListURL: URL) {
    for entry in entries {
        guard let id = entry["id"] as? String, only.isEmpty || only.contains(id) else { continue }
        let url = pdfDirectory.appendingPathComponent("\(id).pdf")
        guard let data = try? Data(contentsOf: url), let pdf = PDFDocument(data: data) else {
            log("skip \(id): not fetched (run tools/fetch.py)")
            continue
        }
        autoreleasepool {
            do {
                try writeFigureClips(of: pdf, data: data, id: id, to: directory.appendingPathComponent(id), wordListURL: wordListURL)
            } catch {
                log("FAIL \(id): \(error)")
            }
        }
    }
}

private func writeFigureClips(of pdf: PDFDocument, data: Data, id: String, to folder: URL, wordListURL: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let lines = try PDFStructuredTextExtractor.structuredLines(from: pdf, wordListURL: wordListURL)
    func captionFloats(textArea: Bool) -> [StructuredDocument.Float] {
        StructuredDocumentBuilder.build(
            lines: lines, engine: "pdfkit_baseline", version: PDFStructuredTextExtractor.structuredExtractionVersion,
            pageCount: pdf.pageCount, sourceSHA256: nil, captionTextArea: textArea
        ).floats.filter { $0.textSegmentId == nil && $0.captionSegmentId != nil }
    }
    let floats = captionFloats(textArea: true)
    let skipped = Set(lines.filter { $0.bounds == nil && ![.title, .pageHeader, .pageFooter].contains($0.role) }
        .compactMap(\.pageIndex))
    var records: [[String: Any]] = []
    let started = Date()
    for float in floats {
        var record: [String: Any] = [
            "page": float.pageIndex + 1, "label": float.label ?? "", "float": float.id,
            "box": [float.bounds.x, float.bounds.y, float.bounds.width, float.bounds.height],
        ]
        if let cut = cutOfPage(pdf, float: float) {
            let blank = isBlankCut(cut)
            record["blank"] = blank
            let png = NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])
            try png?.write(to: folder.appendingPathComponent("\(float.id).png"))
        }
        records.append(record)
    }
    try write([
        "id": id,
        "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
        "pages": pdf.pageCount,
        "pages_skipped_unplaced": skipped.count,
        "caption_floats": floats.count,
        "caption_floats_without_text_area": captionFloats(textArea: false).count,
        "cut_ms": Int(Date().timeIntervalSince(started) * 1000),
        "floats": records,
    ], to: folder.appendingPathComponent("summary.json"))
    log("ok   \(id): \(floats.count) caption floats, \(records.filter { $0["blank"] as? Bool == false }.count) with a picture")
}

/// The page drawn on white at the app's scale, cut to the float's box.
private func cutOfPage(_ pdf: PDFDocument, float: StructuredDocument.Float) -> CGImage? {
    guard let page = pdf.page(at: float.pageIndex) else { return nil }
    let box = page.bounds(for: .cropBox)
    guard box.width > 0, box.height > 0 else { return nil }
    let scale = PDFClipGeometry.pageScale(width: Double(box.width), height: Double(box.height))
    let size = CGSize(width: max(1, box.width * scale), height: max(1, box.height * scale))
    var rect = CGRect(origin: .zero, size: size)
    guard let image = page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: &rect, context: nil, hints: nil),
          let crop = PDFClipGeometry.crop(of: float.bounds, pageWidth: image.width, pageHeight: image.height),
          let cut = image.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)),
          let context = CGContext(
            data: nil, width: crop.outputWidth, height: crop.outputHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    let area = CGRect(x: 0, y: 0, width: crop.outputWidth, height: crop.outputHeight)
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(area)
    context.draw(cut, in: area)
    return context.makeImage()
}

private func isBlankCut(_ image: CGImage) -> Bool {
    let side = 64
    guard let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return true }
    let area = CGRect(x: 0, y: 0, width: side, height: side)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(area)
    context.interpolationQuality = .high
    context.draw(image, in: area)
    guard let data = context.data else { return true }
    let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
    return PDFClipBlankCheck.isBlank(luminance: Array(UnsafeBufferPointer(start: pixels, count: side * side)))
}
