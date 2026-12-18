import SessionKit
import SwiftUI

// The model-facing half of the sharing star (#4173), kept apart from the button so the button compiles without
// Gate1AppModel (render spike, 12-18).
extension PlaybackMarginRowView.Star {
    /// The star for the listener's own Margin row, or nil for a Margin Share can't send (#4173).
    @MainActor
    static func ownMargin(_ interjection: Interjection, place: ShareStarPlace, model: Gate1AppModel) -> PlaybackMarginRowView.Star? {
        guard interjection.isOfferedShareStar else { return nil }
        return PlaybackMarginRowView.Star(isStarred: interjection.isStarredForSharing == true) {
            model.toggleStarredForSharing(interjection, place: place)
        }
    }
}
