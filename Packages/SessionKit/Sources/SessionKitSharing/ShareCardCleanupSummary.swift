import Foundation
import SessionKit

/// What a Share Margins card says its cleanup changed (#5312). The struck pause tokens are the edits; a card claims them
/// as "pauses shortened" only when its version is Without ums and its pause step didn't fail. A Margin that fell back, or
/// goes As recorded or Words only, sends no shortened pause, so it counts only the words removed: its words go as edited.
public enum ShareCardCleanupSummary {
    public static func pausesShortened(
        marked: Int,
        displayedVersion: ShareMarginRepresentationChoice,
        pauseAnalysisFailed: Bool
    ) -> Int {
        displayedVersion == .cleaned && !pauseAnalysisFailed ? marked : 0
    }
}
