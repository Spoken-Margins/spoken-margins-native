import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence
#if canImport(UIKit)
import UIKit
#endif

/// #3205: the Follow sheet's two ways to follow a link. Paste reads the clipboard and follows a link there at once;
/// the typed field follows what was typed. Both show one line with an Undo that takes the show back out, and
/// the Undo is offered only when this tap added the show (a show the listener already follows is left alone).
/// The link is never shown or logged here: a private feed link carries a token.
extension Gate1AppModel {
    enum FollowLinkOutcome: Equatable {
        /// The show is followed; the sheet can close.
        case followed
        /// The link found several feeds; the choice is on the sheet.
        case needsChoice
        /// Nothing was followed. The line says why; the sheet shows it, because the app's banner sits behind a sheet.
        case stopped(String?)
        /// The link is a list of shows (#4046 PR 7a): the sheet opens its "Add <list>" preview.
        case list(URL)
        /// The link is a book club invite (#1799): Join opens, so the sheet closes.
        case club
    }

    /// Paste on the Follow sheet: a copied link is followed with no further tap.
    func followFromClipboard() async -> FollowLinkOutcome {
        #if canImport(UIKit)
        let clipboard = UIPasteboard.general.string
        #else
        let clipboard: String? = nil
        #endif
        switch FollowPasteDecision.decide(clipboard: clipboard) {
        case .notALink:
            reportFailure(FollowPasteDecision.notALinkMessage)
            return .stopped(FollowPasteDecision.notALinkMessage)
        case .follow(let link):
            return await followLinkWithUndo(link)
        }
    }

    /// The typed field's Follow button.
    func followTypedLink() async -> FollowLinkOutcome {
        await followLinkWithUndo(followedSourceURL)
    }

    /// A feed picked from the choices a link found: the same close, line and Undo as a link that found one feed.
    func followCandidateWithUndo(_ candidate: SourceCandidateEvidence) async -> FollowLinkOutcome {
        await perform { _ in candidate }
    }

    /// Also the Added banner's Follow after a show's link was added (#5876).
    func followLinkWithUndo(_ link: String) async -> FollowLinkOutcome {
        guard !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .stopped(nil) }
        // A book club invite opens Join (#1799). It is never fetched as a feed or list: nothing is sent before Join.
        if ClubsFeature.built {
            switch ClubIncomingLink.parse(pasted: link) {
            case .notAClubLink: break
            case .incompleteOrDamaged: return .stopped(ClubWords.damagedLink)
            case .invite(let invite):
                clubs.receive(invite)
                return .club
            }
        }
        // A list of shows opens its preview. Anything else, including a page that names a feed, follows as it always did,
        // and an address that didn't answer gets the follow path's own words (#4046 PR 7a).
        if let url = ListLinkWords.webURL(link) {
            let session = ListLinkTransport.makeSession()
            let kind = await ListLinkProbe.probe(url, session: session)
            // A session with a delegate lives until it is invalidated.
            session.finishTasksAndInvalidate()
            if kind == .list { return .list(url) }
        }
        return await perform { [weak self] coordinator in
            let candidates = try await coordinator.discover(urlString: link)
            self?.diagnostics["followedSourceNetworkHosts"] = DiagnosticsHostRedaction.hostCount(await coordinator.contactedHosts)
            guard candidates.count == 1, let candidate = candidates.first, !candidate.needsConfirmation else {
                self?.followedSourceCandidates = candidates
                return nil
            }
            return candidate
        }
    }

    /// `choose` returns the feed to follow, or nil when the listener has to choose first.
    private func perform(
        fileID: String = #fileID,
        line: Int = #line,
        choose: (FollowedSourceCoordinator) async throws -> SourceCandidateEvidence?
    ) async -> FollowLinkOutcome {
        let alreadyFollowed = Set(feedSubscriptions.map(\.id))
        do {
            let store = try requireStore()
            let coordinator = requireFollowedSourceCoordinator(store: store)
            guard let candidate = try await choose(coordinator) else {
                reportConfirmation(Self.chooseFeedMessage, fileID: fileID, line: line)
                return .needsChoice
            }
            await loadNotForMe() // a refollow must see the marks (#4285)
            let subscription = try await coordinator.follow(candidate: candidate)
            await publishFeedSubscriptionsAfterChange()
            followedSourceCandidates = []
            followedSourceURL = ""
            diagnostics["followSourceFailure"] = nil
            let wasAlreadyFollowed = alreadyFollowed.contains(subscription.id)
            let title = subscription.source.title
            let undo: UserFeedbackEvent.Action? = wasAlreadyFollowed ? nil : UserFeedbackEvent.Action(
                title: FollowPasteDecision.undoTitle,
                accessibilityLabel: FollowPasteDecision.undoAccessibilityLabel(showTitle: title),
                identifier: "following.follow.undo.button",
                perform: { [weak self] in self?.unfollowSource(id: subscription.id) }
            )
            reportConfirmation(
                FollowPasteDecision.followedMessage(showTitle: title, wasAlreadyFollowed: wasAlreadyFollowed),
                action: undo, fileID: fileID, line: line)
            // The first look at the new show's episodes can wait on the network; the sheet does not.
            refreshFollowedSources(force: true, trigger: .afterFollow)
            return .followed
        } catch {
            if let coordinator = followedSourceCoordinator {
                diagnostics["followSourceFailure"] = FollowedSourceMatching.stampedDiagnostic(await coordinator.failureDiagnostic(for: error))
            }
            reportFailure(error, fileID: fileID, line: line)
            let reason = (error as? URLError).map { Self.userFacingMessage(for: $0) } ?? ListenerErrorText.message(for: error)
            return .stopped(reason)
        }
    }

    static let chooseFeedMessage = "Choose which feed to follow."
}

extension Gate1AppModel {
    /// What Paste would do with the clipboard right now, for a control that follows at once when it can.
    var clipboardFollowDecision: FollowPasteDecision {
        #if canImport(UIKit)
        FollowPasteDecision.decide(clipboard: UIPasteboard.general.string)
        #else
        FollowPasteDecision.decide(clipboard: nil)
        #endif
    }
}
