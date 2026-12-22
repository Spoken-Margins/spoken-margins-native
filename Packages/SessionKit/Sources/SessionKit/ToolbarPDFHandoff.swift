import Foundation

/// A PDF the Safari toolbar button hands over as bytes, read in the page with its own cookies (#6520), as the share
/// sheet does (#271). Compiled into the Safari and share extensions too (project.yml), so the extensions and the app
/// read one rule.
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

    /// The web address the handed-over file came from, kept as the item's source, as the link route kept it: the
    /// same address, unchanged. Nil for anything but https with a host, and for an address carrying a user name or
    /// password, which is never written anywhere new.
    public static func webSourceAddress(_ address: String?) -> String? {
        guard let address,
              let components = URLComponents(string: address),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return nil
        }
        return address
    }

    /// The web address of a PDF the share sheet's preprocessor read in the page (#6559): the PDF's own `documentURL`,
    /// then the page's `url`, each only as `webSourceAddress` allows. Nil keeps the file address, as before.
    public static func pageSourceAddress(fromPageResults results: [String: Any]) -> String? {
        for key in ["documentURL", "url"] {
            if let address = webSourceAddress(results[key] as? String) { return address }
        }
        return nil
    }

    /// `MarginPlacementCheck.sharedFilePrefix`, spelled out because the extension doesn't compile that file.
    static let sharedFilePrefix = "shared-file://share-sheet/"

    /// The source a shared PDF file records: its web address when it came from a page (#6520), so a PDF already in
    /// the Library is found again by address and the item keeps its link; otherwise the share sheet's file address.
    public static func recordedSourceAddress(fileURL: URL, webAddress: String?) -> String {
        if let web = webSourceAddress(webAddress) { return web }
        let encodedName = fileURL.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            ?? "shared.pdf"
        return sharedFilePrefix + encodedName
    }
}
