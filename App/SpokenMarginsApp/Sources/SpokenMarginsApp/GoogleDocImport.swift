import Foundation
import SessionKit

/// A Google Doc link, tried once as a Word export on the listener's own share or tap (#2998).
///
/// The fetch, its redirect rules and its 10 MB cap are SessionKit's (`GoogleDocExportFetcher`, `GoogleDocExportOutcome`);
/// this only saves an export under the name Google gave it, in a folder of its own, so the Word import that Files uses
/// titles the item from that name ("Budget sync notes · 3 Dec", `MeetingDocTitle`). Never for a feed item: the callers are
/// the listener's link paths, and the background path checks `feedEntry == nil` first.
enum GoogleDocImport {
    enum Outcome {
        /// The export, saved as `fileURL` (its last component is Google's name). The caller removes `folder` when done.
        case file(fileURL: URL, folder: URL)
        case needsSignIn
        case unavailable
        case tooLarge
        /// No answer (offline, timed out): the caller's own network words.
        case failed(any Error)
    }

    /// "Google didn't answer just now", for a rate limit, a server fault or no answer in 20 s.
    static let unavailableMessage = "Google didn't answer just now. Try again in a minute."
    /// The later banner, when a Doc shared from another app turns out private.
    static let privateMessage = "That Google Doc is private, so it wasn't added."
    /// The summary's reason in a list of links.
    static let privateReason = "private Google Doc"

    static func fetch(_ link: GoogleDocLink, timeout: TimeInterval = 20) async -> Outcome {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoogleDocExports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let result = await GoogleDocExportFetcher.fetch(link, into: folder, timeout: timeout)
        switch result {
        case .file(let downloaded, let name):
            let named = folder.appendingPathComponent(name)
            do {
                if FileManager.default.fileExists(atPath: named.path) { try FileManager.default.removeItem(at: named) }
                try FileManager.default.moveItem(at: downloaded, to: named)
                return .file(fileURL: named, folder: folder)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return .failed(error)
            }
        case .needsSignIn:
            try? FileManager.default.removeItem(at: folder)
            return .needsSignIn
        case .unavailable:
            try? FileManager.default.removeItem(at: folder)
            return .unavailable
        case .tooLarge:
            try? FileManager.default.removeItem(at: folder)
            return .tooLarge
        case .failed(let error):
            try? FileManager.default.removeItem(at: folder)
            // A timeout is Google not answering, not the listener being offline.
            if (error as? URLError)?.code == .timedOut { return .unavailable }
            return .failed(error)
        }
    }
}

/// Why a link in a list wasn't added, when the list's summary can say more than the address (#2998: "private Google Doc").
/// A list run sets one through `LinkListReasonContext` for its own link imports; the link paths record into it.
@MainActor
final class LinkListLinkReasons {
    private(set) var byLink: [String: String] = [:]

    func record(_ link: String, _ reason: String) {
        byLink[link] = reason
    }
}

/// Set while a list runs its own link imports. A task-local, as `CollectionImportMemberContext` is, so an unrelated import
/// that runs on the main actor in between records nothing into the list.
enum LinkListReasonContext {
    @TaskLocal static var current: LinkListLinkReasons?
}
