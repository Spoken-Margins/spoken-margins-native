import Foundation
import SessionKit
import SessionKitSharing

// Structured link lists picked from the Add sheet's Files route (#3767). Kept out of Gate1AppModel.swift.
extension Gate1AppModel {
    /// Reads each picked `.json` file, and the `.json` files in each picked folder, off the main thread and sorts them
    /// by their own `schemaVersion` (never by name or folder). A file that can't be read is left in `others`, so the
    /// edition import reports it the way it always did.
    func splitLinkLists(from urls: [URL], folders: [URL] = []) async -> LinkListPick {
        await Task.detached(priority: .userInitiated) { LinkListPick.sort(files: urls, folders: folders) }.value
    }

    /// The one route for `.json` files, whether picked in the Add sheet's Files route or opened from Files, AirDrop or
    /// Mail (#6439). The file's own `schemaVersion` (`LinkListPick`) decides: a link list adds its links, a titled one
    /// comes back in `collections` for the caller to import as a collection, and any other `.json` goes to the edition
    /// import as before. Each import reports its own banner; `message` is what did not go in, for a sheet to show.
    func importJSONFiles(_ urls: [URL]) async -> (allImported: Bool, message: String?, collections: [LinkListPick.Found]) {
        let split = await splitLinkLists(from: urls).splittingCollections()
        let picks = split.rest
        let editionImportRuns = picks.needsEditionImport(foldersPicked: false)
        var linkResult: (allImported: Bool, message: String?) = (true, nil)
        if !picks.isEmpty { linkResult = await importLinkLists(picks, noteFolderTruncation: !editionImportRuns) }
        var editionsImported = true
        if editionImportRuns { editionsImported = await importListeningEditionFiles(picks.others) }
        let allImported = linkResult.allImported && editionsImported
        let message = allImported ? nil : (editionsImported ? linkResult.message : (lastError ?? linkResult.message))
        return (allImported, message, split.collections)
    }

    /// Adds each link, one at a time and in file order, the way a pasted link is added: the existing link import
    /// resolves podcast, article and PDF links, so there is no second resolver. Nothing starts playing. A link that
    /// can't be resolved is named and the rest still arrive. `message` is what to tell the listener when something did
    /// not go in; the sheet shows it under the Files button itself, because a later import's confirmation, or a
    /// banner that can't replace another, would otherwise lose it.
    @discardableResult
    func importLinkLists(_ pick: LinkListPick, noteFolderTruncation: Bool = false) async -> (allImported: Bool, message: String?) {
        var added = 0
        var failedLinks: [String] = []
        let failedReasons = LinkListLinkReasons()
        var suggested = 0
        var sawFollows = false
        var stopLines: [String] = []
        var stopProblems: [String] = []
        for found in pick.lists {
            // Stops for one item (#5475) open Find the good parts on Preview, as on every other route.
            if let reply = found.list.stopReply, reply.isPerItemReply(listTitle: found.list.title, listEntryCount: found.list.entries.count),
               await openGoodPartsPreview(reply: reply, preferredItemId: nil) {
                continue
            }
            if found.list.entries.contains(where: \.follow) { sawFollows = true }
            // A show the list suggests following is never added as an item: it waits with the listener's other suggestions (#4683).
            suggested += suggestShows(from: found.list)
            for entry in found.list.entries where !entry.follow {
                let landed = await LinkListReasonContext.$current.withValue(failedReasons) {
                    await importSourceLinkAsync(urlString: entry.url, sourceSurface: "link_list", startSession: false)
                }
                if landed {
                    added += 1
                } else {
                    failedLinks.append(entry.url)
                }
            }
            if let reply = found.list.stopReply, reply.stopCount > 0 {
                if let line = await attachArrivalStops(reply) {
                    stopLines.append(line.trimmingCharacters(in: .whitespaces))
                } else if found.list.entries.isEmpty {
                    stopProblems.append(StopLayerPlan.unknownItemMessage)
                }
            }
        }
        let skipped = pick.lists.flatMap(\.list.skipped)
        var problems: [String] = pick.rejections.map { "\($0.name): \($0.message)" } + stopProblems
        if !failedLinks.isEmpty { problems.append(Self.couldNotAddText(failedLinks, reasons: failedReasons.byLink)) }
        if let note = LinkListFile.skippedNote(skipped) { problems.append(note) }
        // The edition import says this itself when it runs; when a folder held only link lists it does not run.
        if noteFolderTruncation, pick.folderTruncated { problems.append(ListeningEditionFolderWalk.truncationNote()) }
        if added > 0 { markOnboardingSteps([.addedOwnSource, .addedFromFiles]) }
        // Shows to follow and no links: a named collection from the listener's AI waits on Following (#5474), otherwise the
        // suggested shows are counted. Stops for brought-in items are said after it, never instead (#5475).
        var followsLine: String?
        var waitingName: String?
        if sawFollows {
            if let name = pick.lists.lazy.compactMap(\.list.followList).first,
               let waiting = aiFollowListsModel.lists.first(where: { FollowListName.sameName($0.name, name) }) {
                waitingName = waiting.name
                followsLine = LinkListArrivalPlan.waitingCollectionMessage(waiting)
            } else {
                followsLine = LinkListArrivalPlan.banner(
                    base: nil, suggested: suggested, madeItems: false, isTitled: false, collectionIsNew: false, mentionsFollowing: true).message
            }
        }
        let summary = LinkListArrivalPlan.filesPickLine(added: added, followsLine: followsLine, stopLines: stopLines, hasProblems: !problems.isEmpty)
        if problems.isEmpty {
            if !summary.isEmpty { reportConfirmation(summary, naming: waitingName) } // empty: a reply for one item opened Find the good parts
            return (true, nil)
        }
        let message = ([summary] + problems).filter { !$0.isEmpty }.joined(separator: " ")
        if added > 0 { reportWarning(message) } else { reportFailure(message) }
        // Skipped entries alone (not https, no url) are named in the banner and still close the sheet.
        let allImported = added > 0 && failedLinks.isEmpty && pick.rejections.isEmpty
        return (allImported, allImported ? nil : message)
    }

    /// "Could not add a, b (private Google Doc), c and 2 more." for the links that did not go in, each named link with its
    /// reason when the import knew one.
    nonisolated static func couldNotAddText(_ failedLinks: [String], reasons: [String: String] = [:]) -> String {
        let named = failedLinks.prefix(3).map { link in reasons[link].map { "\(link) (\($0))" } ?? link }.joined(separator: ", ")
        let more = failedLinks.count > 3 ? " and \(failedLinks.count - 3) more" : ""
        return "Could not add \(named)\(more)."
    }

    /// An untitled list that arrived (#4683): its links as loose items, in order, one at a time, with no banner of their
    /// own. The importers a single link uses report to a capture, so each saved item's ID is known (for Undo) and the
    /// listener sees one line at the end, never one per link. Nothing starts playing. The caller holds the gate.
    func importLooseLinkList(
        _ list: LinkListFile, onboarding: Set<OnboardingStep>
    ) async -> (summary: LibraryCollectionImport.Summary, addedItemIDs: [String], failed: Int) {
        let capture = CollectionImportCapture(membersOnly: true)
        libraryCollections.importCapture = capture
        defer { libraryCollections.importCapture = nil }
        var landed = 0
        var failedLinks: [String] = []
        var addedItemIDs: [String] = []
        let failedReasons = LinkListLinkReasons()
        for entry in list.entries where !entry.follow {
            _ = capture.take()
            let landedLink = await CollectionImportMemberContext.$isActive.withValue(true) {
                await LinkListReasonContext.$current.withValue(failedReasons) {
                    await importSourceLinkAsync(urlString: entry.url, sourceSurface: "link_list", startSession: false)
                }
            }
            addedItemIDs.append(contentsOf: capture.take().itemIDs)
            if landedLink { landed += 1 } else { failedLinks.append(entry.url) }
        }
        var problems: [String] = []
        if !failedLinks.isEmpty { problems.append(Self.couldNotAddText(failedLinks, reasons: failedReasons.byLink)) }
        if let note = LinkListFile.skippedNote(list.skipped) { problems.append(note) }
        if landed > 0 { markOnboardingSteps(onboarding) }
        let line = landed == 0 ? "" : "Added \(landed) \(landed == 1 ? "link" : "links") from your list."
        let message = ([line] + problems).filter { !$0.isEmpty }.joined(separator: " ")
        let kind: LibraryCollectionImport.Summary.Kind = problems.isEmpty ? .success : (landed > 0 ? .warning : .failure)
        return (LibraryCollectionImport.Summary(message: message, kind: kind), addedItemIDs, failedLinks.count)
    }
}
