import Combine
import SessionKit

/// The line-up's last report for each episode in this launch (#6800), for the Transcript card's words. Kept out of
/// `Gate1AppModel`: only the card and the transcript's top row read it, and the mapper's report writes it.
@MainActor
final class PodcastTranscriptFollowStore: ObservableObject {
    static let shared = PodcastTranscriptFollowStore()

    @Published private(set) var statuses: [String: String] = [:]

    func report(_ status: String, itemId: String) {
        guard statuses[itemId] != status else { return }
        statuses[itemId] = status
    }

    func status(for itemId: String) -> String? { statuses[itemId] }
}
