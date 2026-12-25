import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// The source-link import behind the Add sheet's bar and the Library card: start, candidate review and reset (#979, #5876).
extension Gate1AppModel {
    var isResolvingSourceLink: Bool { sourceLinkGate.isBusy }

    @discardableResult
    func beginSourceLinkImportFromForm(startSession: Bool = true) -> Bool {
        guard !sourceLinkGate.isBusy else { return false }
        // A friend's share link is not a source to resolve: open it as a tapped link, clear the field and let the sheet
        // close (#3782). Pasting it into the field used to import it as a web page the app could not read.
        // A quote link from the listener's AI likewise (#6922): both go where a tap would take them.
        switch PasteIntake.classify(sourceLinkURL) {
        case .shareLink(let link), .quoteLink(let link):
            sourceLinkURL = ""
            sourceLinkSafariOffer = nil
            sourceLinkImportMessage = nil
            sourceLinkImportState = "success"
            handleIncomingURL(link)
            return true
        case .intake:
            break
        }
        let submittedURL = sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // The link comes out of what was typed or pasted, as it does for Paste & go: "Check this out https://…" is that link (#4809).
        guard let parsedURL = PasteIntake.webLink(in: submittedURL) ?? URL(string: submittedURL),
              let scheme = parsedURL.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              parsedURL.host != nil else {
            sourceLinkImportState = "failure"
            // The decision table's own words for the Add sheet's bar (#5876).
            sourceLinkImportMessage = submittedURL.isEmpty
                ? ClipboardLinkOffer.PasteResult.nothingPasted.message(on: .bar)
                : ClipboardLinkOffer.typedWordsMessage
            reportFailure(sourceLinkImportMessage ?? ClipboardLinkOffer.typedWordsMessage)
            return false
        }
        sourceLinkGate.begin()
        sourceLinkSafariOffer = nil
        googleDocSteps = nil
        sourceLinkImportState = "resolving"
        // The listener's words while it resolves; `SourceLinkImportStatusView` moves to the long-wait line (#5049).
        sourceLinkImportMessage = SourceLinkProgressMessage.looking
        statusMessage = "Resolving source link..."
        lastError = nil
        diagnostics["lastSourceLinkButtonTap"] = "registered"
        Task { @MainActor in
            defer { sourceLinkGate.end() }
            await Task.yield()
            let imported = await importSourceLinkAsync(
                urlString: parsedURL.absoluteString,
                sourceSurface: "paste",
                startSession: startSession && !hasActiveSession
            )
            hangTelemetry.labels.scoped("sourceLinkFormFinish") {
                if imported, sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines) == submittedURL {
                    sourceLinkURL = ""
                }
                // The review's request holds the https address the link was opened at (#6533).
                let openedAt = ArxivPaperLink.openingURL(for: SecureWebLink(parsedURL)?.url ?? parsedURL)
                let awaitsCandidateReview = sourceLinkCandidateReview?.request.inputURL == openedAt.absoluteString
                if awaitsCandidateReview {
                    sourceLinkImportState = "review"
                    sourceLinkImportMessage = "Choose the matching podcast episode."
                } else if !imported, googleDocSteps != nil {
                    // A private Google Doc: the sheet shows the copy steps and stays open (#2998).
                    sourceLinkImportState = "review"
                    sourceLinkImportMessage = "This Doc opens only with your Google sign-in."
                } else {
                    sourceLinkImportState = imported ? "success" : "failure"
                    sourceLinkImportMessage = imported ? "Source added." : (sourceLinkSafariOffer?.message ?? lastError ?? "This source could not be added.")
                }
            }
        }
        return true
    }

    /// Fills the Following feed field from the clipboard (#153). Returns false when the clipboard has no link.
    @discardableResult
    func pasteFollowedSourceFromClipboard() -> Bool {
        #if canImport(UIKit)
        guard let text = UIPasteboard.general.string, let url = Self.firstURL(in: text) else { return false }
        followedSourceURL = url.absoluteString
        return true
        #else
        return false
        #endif
    }

    func resetSourceLinkImportState() {
        guard !sourceLinkGate.isBusy else { return }
        sourceLinkImportState = "idle"
        sourceLinkImportMessage = nil
        sourceLinkSafariOffer = nil
        googleDocSteps = nil
    }

    static let collectionImportNeedsChoiceMessage = "Several episodes match this link. Add it on its own to choose one."

    func presentSourceLinkCandidateReviewIfAvailable(
        request: LinkResolutionRequest,
        result: LinkResolutionResult,
        startSession: Bool
    ) -> Bool {
        let playableCandidates = result.candidates.filter { candidate in
            guard let audioURL = candidate.audioURL,
                  let url = URL(string: audioURL) else { return false }
            return url.scheme?.lowercased() == "https"
        }
        guard result.status == .needsReview, playableCandidates.count > 1 else { return false }
        // During a collection import nobody is there to choose: the link counts as not added, with the reason, instead
        // of a review sheet left open after the import ends (#3769).
        guard libraryCollections.importCapture == nil else {
            reportWarning(Self.collectionImportNeedsChoiceMessage)
            return true
        }
        var reviewResult = result
        reviewResult.candidates = playableCandidates
        sourceLinkCandidateReview = SourceLinkCandidateReviewState(
            request: request,
            result: reviewResult,
            startSession: startSession
        )
        diagnostics["lastSourceLinkReviewCandidates"] = "\(playableCandidates.count)"
        reportSuccess("Choose the matching podcast episode. Nothing has been imported yet.")
        return true
    }

    func selectSourceLinkCandidate(_ candidate: LinkResolutionCandidate) {
        guard let review = sourceLinkCandidateReview,
              review.result.candidates.contains(candidate) else { return }
        sourceLinkCandidateReview = nil
        var selected = review.result
        selected.status = .playable
        selected.selectedCandidate = candidate
        selected.candidates = [candidate]
        selected.failureReason = nil
        let imported = importResolvedSourceLink(request: review.request, result: selected, startSession: review.startSession)
        sourceLinkImportState = imported ? "success" : "failure"
        sourceLinkImportMessage = imported ? "Source added." : (lastError ?? "This source could not be added.")
        let typed = sourceLinkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if imported, typed == review.request.inputURL || SecureWebLink(typed)?.url.absoluteString == review.request.inputURL {
            sourceLinkURL = ""
        }
    }

    func cancelSourceLinkCandidateReview() {
        sourceLinkCandidateReview = nil
        sourceLinkImportState = "idle"
        sourceLinkImportMessage = "Podcast import cancelled."
        reportSuccess("Podcast import cancelled. Nothing was added.")
    }
}
