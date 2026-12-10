import Foundation
import SessionKit

/// Where a copied link goes once the resolver has read it (#5876), whichever door it came in by: the Library card or
/// the Add sheet's bar. `ClipboardLinkOffer.pasteResult` decides first whether the paste is a link at all (or a list,
/// an AI reply, a friend's link); this is the next row of the same table, for a `.link`.
///
/// The order is the app's: a PDF goes to the PDF reader before anything else (#758), audio is a show's or an
/// episode's (`ShowLinkRule`), and a page with no audio is read as an article (#144), which only an HTTPS page can be.
public enum CopiedLinkRoute: Equatable, Sendable {
    case pdf
    /// The show's newest episode is added, and the banner offers Follow.
    case show(ShowOffer)
    /// That episode is added; no Follow.
    case episode
    /// The page is read as an article (or Open in Safari is offered when it can't be read).
    case article
    /// Nothing to add on its own: the candidate review, or the resolver's failure message.
    case notAdded

    public static func of(copiedURL: String, result: LinkResolutionResult) -> CopiedLinkRoute {
        if result.isPDFDocument { return .pdf }
        if result.status == .playable {
            return ShowLinkRule.offer(copiedURL: copiedURL, result: result).map(CopiedLinkRoute.show) ?? .episode
        }
        let url = URL(string: copiedURL.trimmingCharacters(in: .whitespacesAndNewlines))
        if result.foundNoAudio, url?.scheme?.lowercased() == "https" { return .article }
        return .notAdded
    }
}
