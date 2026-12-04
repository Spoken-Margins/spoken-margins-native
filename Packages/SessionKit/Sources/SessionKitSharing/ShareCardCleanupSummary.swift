import Foundation
import SessionKit

/// What a Share Margins card says its cleanup changed (#5312, #5462). The struck pause tokens are the cuts in the voice
/// Without ums, whether they came from the word timing or the long-pause check, so a card going Without ums claims them
/// all. A card going As recorded or Words only sends no shortened pause.
public enum ShareCardCleanupSummary {
    public static func pausesShortened(marked: Int, displayedVersion: ShareMarginRepresentationChoice) -> Int {
        displayedVersion == .cleaned ? marked : 0
    }
}
