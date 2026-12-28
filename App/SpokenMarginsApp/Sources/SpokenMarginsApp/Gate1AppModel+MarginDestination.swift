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
        let paths = FirstRunPathStore()
        if let path = paths.path, let heard = firstRunPathHeardMargin(for: path) { return heard } // #6008
        return marginRows.map(\.interjection).max { $0.createdAt < $1.createdAt }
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
    ///
    /// The written Margin screen replaces the playback screen while the draft is open, so at the save the playback screen
    /// is gone. A fresh one opens on Now (`PlaybackScreen.selectedPane`), so a gone screen counts as Now (audit on bd41be3).
    var savedCardIsOnScreen: Bool {
        let panes = PlaybackPaneVisibility.shared
        guard screen == .playback, writtenMarginDraft == nil, !snapshot.isRecording,
              panes.screenShowing ? panes.nowShowing : true,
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
        // An assistant's question is on the card and the banner would cover its title: the kept card says it later (#6345).
        if pinnedMarginCard?.decision != nil { return }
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
    /// `offer` asks about a friend's new Margins before a handed Play All, as the Library row does (#474, #6361).
    func runMarginDestinationAction(
        _ action: MarginDestinationAction, drawer: CatalogDrawerModel, offer: (NewMarginsOfferRequest) -> Void
    ) {
        switch action {
        case .keepHere:
            // The first-run presenter shows the kept news itself (`showsKeptNews`); from Settings the row's value is the
            // confirmation (#5554 Design, Screen 4).
            break
        case .bringMyShows:
            drawer.present()
        case .sendMargin(let margin):
            openMarginShare(margin)
            // "A person" is the answer once its Send this Margin opened the share; a refusal (recording, a Margin that
            // can't be shared) records nothing (#6339).
            if isSharingInterjectionsPresented { MarginDestinationQuestion().record(.person) }
        case .club:
            // With a club already, Following; else the New book club sheet (#1799). "A book club" is recorded by a club
            // the listener is in: an open one now, or the one the New book club sheet starts. Closing that sheet, or
            // having only ended clubs, records nothing (#6339).
            if clubs.records.isEmpty {
                clubs.marginDestinationAwaitsStart = true
                clubs.isStartSheetPresented = true
            } else {
                clubs.marginDestinationAwaitsStart = false
                if clubs.records.contains(where: \.isOpenForChecks) { MarginDestinationQuestion().record(.club) }
                requestedExperienceRoot = .sources
            }
        case .meetings:
            // The meetings door (#4678): Live session's setup, with the 30-second practice. A running session opens instead.
            LiveSessionLinkRouter.shared.openSetup()
        case .playCollection(let play):
            // Your AI's Play All, from inside this sheet: played only now that the sheet has gone (#6361).
            playCollection(play.plan, name: play.name, offer: offer)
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
    /// Play All on a Your AI job's "In your Library" page, opened from this sheet's Your AI step (#6361).
    case playCollection(AIBriefCollectionPlay)
}

/// Whether the playback screen and its Now pane are showing (#5554). `selectedPane` is the screen's view state, so the
/// screen writes it here; not a `Gate1AppModel` property.
@MainActor
final class PlaybackPaneVisibility {
    static let shared = PlaybackPaneVisibility()
    /// The playback screen is on screen. While it is gone (the written Margin screen or a recording replaces it), the next
    /// one opens on Now.
    var screenShowing = false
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
    /// A notes app takes the listener's Margins: a delivery destination, a grown-notes folder (#5554 Design, Screen 5), or
    /// Readwise, which My notes also connects (#5554 audit on bd41be3: Readwise then read "Kept in your Margins tab."), or
    /// Zotero sending notes (#4342 audit on e10e4ac: Settings read "In the app" under a Zotero row). A project is not one:
    /// unfiled Margins stay in the app, so the kept news still shows (#6061).
    var hasNotesFolder: Bool {
        !destinations.isEmpty || !everyMarginFolders.isEmpty || ReadwiseHighlightSync.isEnabledStored
            || ZoteroNoteSync.isSendingStored()
    }

    /// Each notes place set up now, the same places `hasNotesFolder` counts. "Where should your Margins go?" compares it
    /// before and after its My notes step: only a place added there records My notes (#6339).
    var notesPlaces: Set<String> {
        var places = Set(destinations.map { "output:\($0.id)" })
        places.formUnion(grownDestinations.map { "grown:\($0.id)" })
        if ReadwiseHighlightSync.isEnabledStored { places.insert("readwise") }
        if ZoteroNoteSync.isSendingStored() { places.insert("zotero") }
        return places
    }
}
