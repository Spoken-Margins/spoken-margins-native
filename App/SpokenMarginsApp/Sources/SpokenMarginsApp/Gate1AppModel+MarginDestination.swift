import Foundation
import SessionKit

/// "Where should your Margins go?" (#4672, #5554): call sites only. The rules are `MarginDestinationQuestion` in SessionKit; the sheet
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

    /// The written card is on screen: the saved card is that `.savedHere` card and the Now pane, where it is drawn, is
    /// showing (#5554 Design, Screen 1). One test for the save banner and for the kept news.
    var savedCardIsOnScreen: Bool {
        guard PlaybackPaneVisibility.shared.nowShowing, screen == .playback,
              case .savedHere? = pinnedMarginCard?.stage else { return false }
        return true
    }

    /// The first-run question closed with the Margins kept in the app (#5554 Design, Screen 4): the saved card says
    /// "Kept in your Margins tab." with Change, or, when that card can't be on screen, the success banner says it. Never both.
    func showKeptInApp() {
        let itemId = snapshot.itemId ?? selectedItem.id
        // The written card's place, when it is up, so its headline never changes under the listener.
        var atMs: Int?
        if case .savedHere(let ms, _)? = hearItLandWrittenCard?.stage { atMs = ms }
        HearItLandState.shared.aftermath.keptInApp(itemId: itemId, atMs: atMs, at: Date())
        objectWillChange.send()
        if savedCardIsOnScreen, case .savedHere(_, .keptInApp)? = pinnedMarginCard?.stage { return }
        let banner = UserFeedbackEvent(
            kind: .success, message: PinnedMarginCard.keptInAppDetail,
            action: .init(title: "Change", accessibilityLabel: "Change where your Margins go",
                          identifier: "app.feedback.changeMarginDestination",
                          perform: { [weak self] in self?.reopenMarginDestination() }),
            symbol: "tray.full")
        presentFeedback(banner)
        // Never both, never neither: the card forgets the news only once the banner took it. A banner that refused the
        // replacement (an error still up) leaves the card to say it when the Now pane shows.
        if feedbackEvent?.id == banner.id { HearItLandState.shared.aftermath.forgetKept() }
    }

    /// "Change" on the kept card or banner: the root presents "Where should your Margins go?" in its Settings form over
    /// Now Playing (`MarginDestinationQuestionPresentation` watches the token). Cancel there records nothing.
    func reopenMarginDestination() {
        MarginDestinationReopen.shared.request += 1
    }

    /// An answer's root-level screen, run after the sheet has gone (a sheet can't present over another root sheet).
    func runMarginDestinationAction(_ action: MarginDestinationAction, drawer: CatalogDrawerModel) {
        switch action {
        case .keepHere:
            // The first-run presenter shows the kept news itself (`showsKeptNews`); from Settings the row's value is the
            // confirmation (#5554 Design, Screen 4).
            break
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

/// Whether the playback screen's Now pane is showing (#5554). `selectedPane` is the screen's view state, so the screen
/// writes it here; not a `Gate1AppModel` property. False whenever the playback screen is gone.
@MainActor
final class PlaybackPaneVisibility {
    static let shared = PlaybackPaneVisibility()
    var nowShowing = false
}

/// The kept card's and banner's "Change" (#5554): a token the root's presenter observes, so the sheet opens over Now
/// Playing from the root and never from Settings' presenter. Not on `Gate1AppModel`.
@MainActor
final class MarginDestinationReopen: ObservableObject {
    static let shared = MarginDestinationReopen()
    @Published var request = 0
}

extension MarginOutputCoordinator {
    /// A notes folder takes the listener's Margins: a delivery destination or a grown-notes folder (#5554 Design, Screen 5).
    var hasNotesFolder: Bool { !destinations.isEmpty || !grownDestinations.isEmpty }
}
