import Foundation

/// A PDF the Safari toolbar button hands over as bytes, read in the page with its own cookies (#6520), as the share
/// sheet does (#271). Compiled into the Safari extension too (project.yml), so the extension and the app read one rule.
public enum ToolbarPDFHandoff {
    /// The page reads at most this many bytes (`Tools/BrowserExtraction/pagePDF.mjs`, `maximumPagePDFBytes`).
    public static let maximumPDFBytes = 15 * 1_024 * 1_024

    /// The longest base64 text that cap can give: 4 characters for every 3 bytes, the last group padded.
    public static let maximumBase64Length = (maximumPDFBytes + 2) / 3 * 4

    /// The PDF's bytes, or nil when the text is longer than the cap allows (checked before anything is decoded), isn't
    /// base64, or isn't a PDF. Nil sends the link instead.
    public static func pdfData(fromBase64 encoded: String?) -> Data? {
        guard let encoded, !encoded.isEmpty, encoded.utf8.count <= maximumBase64Length,
              let data = Data(base64Encoded: encoded),
              data.count <= maximumPDFBytes,
              data.prefix(1_024).range(of: Data("%PDF-".utf8)) != nil else {
            return nil
        }
        return data
    }
}
