import Foundation
import SessionKit

/// One tap between the Share Margins sheet and the Export screen, for the same item (#5306). The rules and words are in
/// SessionKit (`ShareExportSwitch`); this adds no stored state. Neither door sends, builds or writes anything by itself.
extension Gate1AppModel {
    /// The session Export should start on when the listener leaves the Share Margins sheet for it. Read before the sheet
    /// closes, while `exportSessionId` still names the session the sheet was sharing from. Nil: nothing to export.
    func exportSessionForShareSwitch() -> String? {
        ShareExportSwitch.exportSessionId(
            sharingSessionId: exportSessionId,
            itemSessionIdsNewestFirst: selectedItem.sessions.map(\.id))
    }

    /// The Share Margins sheet's Export, after the sheet has been closed: the Export screen on the same item. When the
    /// sheet was opened from an Export screen that came from the player, Export's Back still returns to the player
    /// (#5601, the #5306 switch both ways); from anywhere else it is Home, as before.
    func openExportFromShareSheet(sessionId: String) {
        let keepsBackToPlayback = screen == .export && exportReturnsToPlayback
        openExport(sessionId: sessionId)
        if keepsBackToPlayback, screen == .export { exportReturnsToPlayback = true }
    }
}
