import Foundation
import SessionKit

/// "Where should this go?" (#4672): call sites only. The rules are `MarginDestinationQuestion` in SessionKit; the sheet
/// and its presenter are `MarginDestinationSheet.swift`. Nothing here is stored on the model.
extension Gate1AppModel {
    /// Condition 1: "first Margin heard" on a cold install that no friend's file or link opened.
    var marginDestinationOwedByFirstRun: Bool {
        MarginDestinationQuestion.firstMarginHeardOnColdInstall(
            heardFirstMargin: isOnboardingStepComplete(.heardFirstMargin),
            entry: firstRunEntry,
            friendArrivalItemRemembered: FirstLaunchArrival().itemId != nil
        )
    }

    /// Conditions 4 and 5: a sheet, a cover, a recording or a written draft holds the screen. The sheet rises only over
    /// Now Playing or the tabs. `ShareFilePresenter` sees UIKit's presentations and any tab's own sheet, which the
    /// root's flags don't report.
    func marginDestinationScreenIsBusy(drawerShowing: Bool, liveCoverShowing: Bool) -> Bool {
        drawerShowing || liveCoverShowing || isTermsOfUsePresented || isHelpPresented || isSharingInterjectionsPresented
            || spokenMarginsPackageImportReview != nil
            || !(screen == .playback || screen == .home)
            || ShareFilePresenter.rootHasPresentation()
    }

    var marginDestinationRecording: Bool {
        snapshot.isRecording || isRequestingRecordingPermission || writtenMarginDraft != nil
    }

    /// The listener's newest own Margin: on first run, the one they just heard; from Settings, the latest one.
    var marginDestinationMargin: Interjection? {
        marginRows.map(\.interjection).max { $0.createdAt < $1.createdAt }
    }

    func marginDestinationContext(fromSettings: Bool) -> MarginDestinationQuestion.Context {
        let margin = marginDestinationMargin
        return MarginDestinationQuestion.Context(
            marginOffersShare: margin.map(MarginPlacePresentation.offersShare) ?? false,
            isWelcomeItem: margin?.itemId == Self.welcomeSampleItemId,
            quizAvailable: false, // #4709 PR 1 adds the quiz
            fromSettings: fromSettings,
            clubScreenExists: false // #1799
        )
    }

    /// An answer's root-level screen, run after the sheet has gone (a sheet can't present over another root sheet).
    func runMarginDestinationAction(_ action: MarginDestinationAction, drawer: CatalogDrawerModel) {
        switch action {
        case .keepHere:
            reportConfirmation("Your Margins stay here. You can change this in Settings.")
        case .bringMyShows:
            drawer.present()
        case .sendMargin(let margin):
            openMarginShare(margin)
        case .aiExport:
            guard let margin = marginDestinationMargin else {
                return reportConfirmation("When you have Margins, export them from Now Playing: More, then Export.")
            }
            exportFormat = ExportFormatChoice.markdown.rawValue
            exportOptionsChanged()
            openExport(sessionId: margin.sessionId)
        }
    }
}

/// What the sheet hands the root to open once it has been dismissed.
enum MarginDestinationAction: Equatable {
    case keepHere
    case bringMyShows
    case sendMargin(Interjection)
    case aiExport
}
