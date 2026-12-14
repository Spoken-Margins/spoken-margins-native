import Foundation
import SessionKit

extension SQLiteSessionStore {
    /// An item's notebook headings for the reading view opened from the Margins tab (#5630): a read only, never the
    /// item-detail load (which writes). Nil when the item is gone.
    ///
    /// The same headings the item's own notebook reads when it is open (`ItemNotebook.build(item:)` on what
    /// `ItemDetailLoader` loads): the unit by the same rule (`ItemNotebook.readingUnit`); for media the publisher's
    /// chapters and the scenes of the listening map on screen (none when that map follows the chapters, #2060); for an
    /// article or PDF its chapters, from its stored map or, before one is saved, the one its canonical source gives
    /// (worked out here, never saved). Paragraph starts and the end come with them.
    public func notebookHeadings(itemId: String, hiddenSenders: HiddenSenders = HiddenSenders()) throws -> ItemNotebookHeadings? {
        guard let item = try? loadItem(id: itemId) else { return nil }
        // Chapters and duration only, as the loader reads them: the full timeline can be several MB (#2073).
        let timeline = try? loadTranscriptTimelineSummary(itemId: itemId)
        let mediaChapters = timeline?.chapters ?? []
        let mediaEnd = item.media?.durationMs ?? timeline?.durationMs
        let isNativeAudio = item.media?.sourceType == .nativeMediaFile || item.media?.sourceType == .remoteStream
        let readsAsMedia = mediaEnd != nil || isNativeAudio || ItemDetailLoader.startsOnMedia(LibraryItemSummary(item), store: self)
        guard !readsAsMedia else {
            // The map on screen, chosen as the item screen chooses it: a friend's shared map, else this phone's own.
            let projection = try? loadResolvedListeningMapProjection(itemId: itemId)
            let committed = (try? loadPortableListeningMapProposals(itemId: itemId)) ?? []
            let layers = hiddenSenders.visible((try? loadImportedCommentaryLayers(itemId: itemId)) ?? [])
            let proposal = SharedListeningMapPlacement.proposal(for: projection, committed: committed, layers: layers)
            let local = ChapterFollowingMap.localProposal(in: committed)
            let localProjection = local.flatMap { local in projection?.proposalId == local.id ? projection : nil }
            let followsChapters = isNativeAudio && proposal?.id == local?.id
                && ChapterFollowingMap.follows(proposal: local, projection: localProjection, publisherChapters: mediaChapters)
            let scenes = followsChapters ? [] : SceneStarts(scenes: proposal?.scenes ?? [], projection: projection).chapters
            return .media(chapters: mediaChapters, scenes: scenes, end: mediaEnd)
        }
        let map = (try? loadListeningMap(itemId: itemId)) ?? (try? loadCanonicalSource(itemId: itemId))?.derivedListeningMap()
        return .text(item.text ?? "", chapters: map?.chapters ?? [])
    }
}
