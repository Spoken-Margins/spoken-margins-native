import Foundation
import UniformTypeIdentifiers

/// What a system Paste button reads from the clipboard (#145): the Add sheet's bar and the Library's copied-link card.
/// The button offers to paste only while the clipboard holds one of `supportedTypes`, and hands the items to
/// `text(from:)` or `content(from:)`.
///
/// A link copied with "Copy Link" is a URL item, often with no plain-text copy. The button used to accept plain
/// text only, so it stayed disabled for such a link (the owner's FAIL on cb3d6c4). A passage selected on a page carries
/// an HTML copy beside its plain text; the bar reads it too, so headings survive as the Paste Text form kept them (#5876).
@MainActor
enum PastedClipboardContent {
    static let supportedTypes: [UTType] = [.plainText, .url, .html]

    /// The HTML copy is read only up to this size, as the Paste Text form read it.
    nonisolated static let maxHTMLBytes = 2_000_000

    /// The first item's text, or its link when it carries only a URL. Text wins when an item has both, so
    /// "Title https://…" copied from a share sheet reads as before.
    static func text(from providers: [NSItemProvider]) async -> String? {
        await content(from: providers).text
    }

    /// The text (as `text(from:)`) and the same item's HTML copy, when it has one.
    static func content(from providers: [NSItemProvider]) async -> (text: String?, html: String?) {
        for provider in providers {
            if let text = await loadText(from: provider) { return (text, await loadHTML(from: provider)) }
            if let link = await loadLink(from: provider) { return (link, nil) }
        }
        return (nil, nil)
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { reading, _ in
                continuation.resume(returning: reading as? String)
            }
        }
    }

    private static func loadLink(from provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSURL.self) { reading, _ in
                continuation.resume(returning: (reading as? URL)?.absoluteString)
            }
        }
    }

    private static func loadHTML(from provider: NSItemProvider) async -> String? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) else { return nil }
        let limit = maxHTMLBytes
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.html.identifier) { data, _ in
                let html = data.flatMap { $0.count <= limit ? String(data: $0, encoding: .utf8) : nil }
                continuation.resume(returning: html)
            }
        }
    }
}
