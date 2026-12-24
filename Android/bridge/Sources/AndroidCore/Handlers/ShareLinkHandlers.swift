import Foundation
import SessionKit

/// Sealed share links. SessionKit's own transport is Apple-only, so Kotlin fetches the sealed bytes (anonymously, no
/// redirects, capped) and this opens them. The key in the `#` part never leaves the phone. Android doesn't make links yet.
enum ShareLinkHandlers {
    struct Parse: Decodable { let url: String }
    struct Parsed: Encodable { let linkId: String; let packetURL: String; let maximumBytes: Int }
    /// `status` and `bodyPath` are the server's answer; `status` 0 means the phone couldn't reach it.
    struct Unseal: Decodable { let url: String; let status: Int; let bodyPath: String?; let extractTo: String }
    struct Opened: Encodable { let path: String; let linkId: String }

    static let table: [String: CoreHandler] = [
        "sharelinks.parse": method { (input: Parse) in
            let link = try link(input.url)
            // Without the key nothing can open, so the server is never asked for bytes.
            guard link.key != nil else { throw PacketHandlers.failure(PacketOpenFailureSheetContent(.cutOff, linkID: link.id)) }
            return Parsed(linkId: link.id, packetURL: link.packetURL.absoluteString,
                          maximumBytes: ShareLinkPacketDownloader.maximumSealedBytes)
        },
        "sharelinks.unseal": method { (input: Unseal) in
            let link = try link(input.url)
            let folder = URL(fileURLWithPath: input.extractTo)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let downloader = ShareLinkPacketDownloader(fetch: { _, _ in
                guard input.status != 0 else { throw URLError(.notConnectedToInternet) }
                return (input.status, input.bodyPath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } ?? Data())
            })
            do {
                let file = try await downloader.download(link, into: folder)
                return Opened(path: file.path, linkId: link.id)
            } catch let failure as ShareLinkPacketDownloader.Failure {
                throw PacketHandlers.failure(PacketOpenFailureSheetContent(failure, linkID: link.id))
            }
        },
    ]

    private static func link(_ text: String) throws -> ShareLinkURL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PacketHandlers.failure(PacketOpenFailureSheetContent(row: .notAShareLink))
        }
        guard let link = ShareLinkURL(url: url) else {
            throw PacketHandlers.failure(PacketOpenFailureSheetContent(unparsedShareHostURL: url))
        }
        return link
    }
}
