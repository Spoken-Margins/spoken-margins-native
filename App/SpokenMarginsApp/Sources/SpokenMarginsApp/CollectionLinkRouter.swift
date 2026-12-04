import Combine
import SessionKit

/// Where a collection's link row leads (#4343): the other tab's screen for the same collection. A tap sets `pending`
/// and then asks the root to switch tabs (`Gate1AppModel.requestedExperienceRoot`); the tab it lands on opens the
/// collection and clears `pending`. Kept out of `Gate1AppModel`.
@MainActor
final class CollectionLinkRouter: ObservableObject {
    static let shared = CollectionLinkRouter()

    enum Target: Equatable, Sendable {
        /// The Following screen of one collection, by its Following part's id.
        case following(String)
        /// The Library's collection screen, by its Library part's id.
        case library(String)
        /// The Rules screen, where a reply from the listener's AI waits (#4050).
        case rules
    }

    @Published var pending: Target?

    /// Follows a link row: switches to the target's tab, which opens the collection there. The rows are disabled during
    /// the recording lock, so the tab switch is never refused after a tap.
    func open(_ target: Target, model: Gate1AppModel) {
        pending = target
        switch target {
        case .following, .rules: model.requestedExperienceRoot = .sources
        case .library: model.requestedExperienceRoot = .library
        }
    }
}
