import Foundation
import PDFKit
import UIKit

/// The short paper the pick screen's document sheet offers as "Try a sample paper" (#5602, #5603): "Ten simple rules for
/// reading a scientific paper" (Carey, Steiner and Petri, PLOS Computational Biology, 2020, CC BY 4.0; the licence is
/// beside it in `Resources/SamplePaper`). Six pages, 254 KB, bundled so it opens with no network. It is opened as the
/// listener's own reading, except on "Give feedback" (#6008), where it opens marked "Their paper" so the path reaches
/// its ending.
enum FirstRunSamplePaper {
    static let fileName = "ten-simple-rules-for-reading-a-scientific-paper"
    static let title = "Ten simple rules for reading a scientific paper"

    static var bundledURL: URL? {
        Bundle.main.url(forResource: fileName, withExtension: "pdf", subdirectory: "SamplePaper")
    }

    /// The line under "Try a sample paper".
    static var detail: String? { bundledURL == nil ? nil : "6 pages · no internet needed" }

    /// The paper's first page as PNG bytes, drawn off the main actor for the sheet's small picture (bytes, so nothing
    /// that isn't `Sendable` crosses back). Nil when it can't be read.
    static func firstPagePicture(size: CGSize) async -> Data? {
        guard let url = bundledURL else { return nil }
        return await Task.detached(priority: .userInitiated) {
            PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: size, for: .cropBox).pngData()
        }.value
    }
}
