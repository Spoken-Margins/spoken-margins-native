import Foundation
import SessionKit

/// "Where should this go?" (#4672): call sites only. The rules are `MarginDestinationQuestion` in SessionKit; the sheet
/// and its presenter are `MarginDestinationSheet.swift`. Nothing here is stored on the model.
extension Gate1AppModel {
    /// Condition 1: "first Margin heard" on a cold install that no friend's file, link or club invite opened.
    var marginDestinationOwedByFirstRun: Bool {
        MarginDestinationQuestion.firstMarginHeardOnColdInstall(
            heardFirstMargin: isOnboardingStepComplete(.heardFirstMargin),
            entry: firstRunEntry,
            friendArrivalItemRemembered: FirstLaunchArrival().friendArrived
        )
    }

    /// Condition 4: a sheet, a cover or the keyboard holds the screen, or the listener isn't on Now Playing, where their
    /// first Margin was just heard. `uiKitPresentation` is `ShareFilePresenter.rootHasPresentation()`, which sees UIKit's
    /// presentations and any tab's own sheet that the root's flags don't report.
    func marginDestinationScreenIsBusy(drawerShowing: Bool, liveCoverShowing: Bool, keyboardShowing: Bool, uiKitPresentation: Bool) -> Bool {
        drawerShowing || liveCoverShowing || keyboardShowing || uiKitPresentation
            || isTermsOfUsePresented || isHelpPresented || isSharingInterjectionsPresented
            || spokenMarginsPackageImportReview != nil
            || screen != .playback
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
            clubScreenExists: clubs.isOffered // #1799: the build has clubs and the server hasn't switched them off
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
        case .club:
            // With a club already, Following; else the New book club sheet (#1799).
            if clubs.records.isEmpty { clubs.isStartSheetPresented = true } else { requestedExperienceRoot = .sources }
        case .meetings:
            // The meetings door (#4678): Live session's setup, with the 30-second practice. A running session opens instead.
            LiveSessionLinkRouter.shared.openSetup()
        }
    }
}

/// What the sheet hands the root to open once it has been dismissed.
enum MarginDestinationAction: Equatable {
    case keepHere
    case bringMyShows
    case sendMargin(Interjection)
    case club
    /// "Meetings and calls" (#4678).
    case meetings
}
