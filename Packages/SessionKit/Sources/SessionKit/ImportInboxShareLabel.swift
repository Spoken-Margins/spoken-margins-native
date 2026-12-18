import Foundation

/// What an Import Inbox row says for a share that could not be added (#6461): a title from what the share was, and a
/// source line a listener can read.
///
/// Before, every such row was titled "Podcast or audio link", whatever was shared, and its source line was the
/// handoff's raw input, which for a PDF shared from Files is a path inside the app's container. A file is now named by
/// its file name and described in words; a web link keeps its address. No file path is ever returned.
public struct ImportInboxShareLabel: Equatable, Sendable {
    public let title: String
    public let source: String

    /// Surfaces that hand off a PDF (`SourceLinkHandoff`'s `sourceSurface`).
    static let pdfSurfaces: Set<String> = ["share_sheet_pdf", "share_sheet_pdf_file", "safari_extension_pdf"]

    public init(inputURL: String, sourceSurface: String) {
        let input = inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let saysPDF = Self.pdfSurfaces.contains(sourceSurface)
        if input.hasPrefix("/") || input.lowercased().hasPrefix("file:") {
            let url = input.hasPrefix("/") ? URL(fileURLWithPath: input) : URL(string: input)
            let isPDF = saysPDF || url?.pathExtension.lowercased() == "pdf"
            let name = (url.map { $0.hasDirectoryPath ? "" : $0.lastPathComponent } ?? "")
            let shown = Self.oneLine(name == "/" ? "" : name)
            title = shown.isEmpty ? (isPDF ? "Shared PDF" : "Shared file") : shown
            source = isPDF ? "PDF shared from another app" : "File shared from another app"
            return
        }
        guard let url = URL(string: input), let scheme = url.scheme?.lowercased() else {
            title = "Something you shared"
            source = ""
            return
        }
        guard scheme == "https" || scheme == "http", let rawHost = url.host, !rawHost.isEmpty else {
            title = "Shared link"
            source = ""
            return
        }
        let host = rawHost.lowercased().hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost.lowercased()
        if host == "docs.google.com" {
            title = "Google Doc"
        } else if saysPDF || url.pathExtension.lowercased() == "pdf" {
            title = Self.oneLine("PDF from \(host)")
        } else {
            title = Self.oneLine("Link from \(host)")
        }
        source = input
    }

    /// One line of at most 60 characters: control characters become spaces, runs of space collapse.
    static func oneLine(_ text: String) -> String {
        let cleaned = text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.count > 60 ? String(cleaned.prefix(59)) + "\u{2026}" : cleaned
    }
}
