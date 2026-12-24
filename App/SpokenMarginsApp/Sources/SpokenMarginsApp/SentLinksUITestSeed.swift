import Foundation
import SessionKit

#if DEBUG
/// The Test Desk's offline look at **Links you sent** (#6274), for a Mac with no share server. Launched with
/// `-SMSeedSentLinks <answer>`, the first item heading the Margins tab draws gets three sent links: two that can be
/// withdrawn (one opened) and one made on a server from before #6274, which has no Withdraw button. Every Withdraw tap
/// waits two seconds, so the spinner can be seen, then gets `<answer>`:
/// - `withdraws`: the server's `{"withdrawn":true}`, so the row reads "Withdrawn · no longer opens".
/// - `fails`: no connection, so the row reads "Couldn't connect. Try again." and keeps its button.
/// - `cant`: the server's `not_found`, so the row reads "Can't be withdrawn · ends <day>".
///
/// Nothing is uploaded and nothing reaches the network: both clients talk to an `.invalid` host through a transport
/// that never sends, and the records live in a fresh temporary folder, never in the app's own sent-links file, so a
/// later launch without the argument sees none of them. Debug builds only: Release has no seed and no argument.
@MainActor
enum SentLinksUITestSeed {
    enum Answer: String, Sendable { case withdraws, fails, cant }

    static let answer: Answer? = {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "-SMSeedSentLinks"), index + 1 < args.count else { return nil }
        return Answer(rawValue: args[index + 1])
    }()

    private static let host = "seeded-link.invalid"

    /// The seeded status in place of the app's own, or nil without the argument.
    static func status() -> SentLinkStatus? {
        guard let answer else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sent-links-seed-\(UUID().uuidString)")
        let file = SentShareLinkFile(url: folder.appendingPathComponent("sent-share-links.json"))
        let opened = ShareLinkOpenedClient(host: host) { _ in throw URLError(.notConnectedToInternet) }
        let withdraw = ShareLinkWithdrawClient(host: host) { _ in
            try await Task.sleep(for: .seconds(2))
            switch answer {
            case .withdraws: return (200, Data(#"{"withdrawn":true}"#.utf8))
            case .fails: throw URLError(.notConnectedToInternet)
            case .cant: return (404, Data(#"{"error":"not_found"}"#.utf8))
            }
        }
        return SentLinkStatus(file: file, client: opened, withdrawClient: withdraw)
    }

    private static var seeded = false

    /// Adds the three links to `itemID` once per launch; does nothing without the argument.
    static func seedIfNeeded(itemID: String) {
        guard answer != nil, !seeded else { return }
        seeded = true
        let now = Date()
        func link(_ hex: Character, hoursAgo: Double, opened: Bool = false) -> SentShareLink {
            let sent = now.addingTimeInterval(-hoursAgo * 3600)
            return SentShareLink(id: String(repeating: hex, count: 32), token: String(repeating: "ab", count: 32), itemID: itemID,
                                 createdAt: sent, expiresAt: sent.addingTimeInterval(30 * 86_400), opened: opened)
        }
        SentLinkStatus.shared.add(link("a", hoursAgo: 1), secret: .random())
        SentLinkStatus.shared.add(link("b", hoursAgo: 26, opened: true), secret: .random())
        SentLinkStatus.shared.add(link("c", hoursAgo: 50)) // made on an older server: no secret, no Withdraw button
    }
}
#else
/// Release builds carry no seed (#6274).
@MainActor
enum SentLinksUITestSeed {
    static func seedIfNeeded(itemID: String) {}
}
#endif
