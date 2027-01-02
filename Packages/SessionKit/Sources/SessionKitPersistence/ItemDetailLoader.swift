import Foundation
import SessionKit

/// Loads item presentation while retaining the store's existing read and write policies. `hiddenSenders` is the
/// listener's own list of hidden senders (kept on the device, outside the library database).
public struct ItemDetailLoader {
    public static func load(
        id: String,
        store: SQLiteSessionStore,
        snapshotItemId: String?,
        snapshotSessionId currentSnapshotSessionId: String?,
        placementPasses: SharedMarginPlacementPasses,
        hiddenSenders: HiddenSenders = HiddenSenders(),
        now: Date = Date()
    ) throws -> ItemDetailState {
        let item = try store.loadItem(id: id)
        var map = try store.loadListeningMap(itemId: id)
        let canonicalSource = try store.loadCanonicalSource(itemId: id)
        if map == nil,
           let canonicalSource,
           let derivedMap = canonicalSource.derivedListeningMap() {
            try store.saveListeningMap(derivedMap)
            map = derivedMap
        }
        // Chapters and duration only: the full timeline is thousands of segments, several MB of JSON (#2073).
        let timelineSummary = try store.loadTranscriptTimelineSummary(itemId: id)
        let mediaChapters = timelineSummary?.chapters ?? []
        let projection = try store.loadResolvedListeningMapProjection(itemId: id)
        let committed = try store.loadPortableListeningMapProposals(itemId: id)
        let proposal = SharedListeningMapPlacement.proposal(
            for: projection, committed: committed,
            layers: hiddenSenders.visible(try store.loadImportedCommentaryLayers(itemId: id)))
        let sceneStarts = SceneStarts(scenes: proposal?.scenes ?? [], projection: projection)
        let listeningMapScenes = sceneStarts.chapters
        let sessions = try store.loadSessions(itemId: id)
        // A snapshot session is valid only for its own item. Without this
        // ownership check, an asynchronous selection bug can display one
        // item's title with another item's interjections and turns.
        let snapshotSessionId = snapshotItemId == id ? currentSnapshotSessionId : nil
        let activeSessionId = snapshotSessionId.flatMap { candidate in
            sessions.contains(where: { $0.id == candidate }) ? candidate : nil
        } ?? sessions.first?.id
        let storedInterjections = activeSessionId.flatMap {
            try? store.loadInterjections(sessionId: $0).filter { $0.status == "active" }
        } ?? []
        let isNativeAudio = item.media?.sourceType == .nativeMediaFile || item.media?.sourceType == .remoteStream
        // A Margin on a spoken note's sentence is placed by that sentence, not by time: the note's audio is joined again when a
        // take is added, so a time read back now could name other words (#3664). It keeps the words it was made on.
        let isNote = SpokenNoteItem.isSpokenNote(mediaType: item.mediaType)
        func placedByTime(_ margin: Interjection) -> Bool {
            // A moved Margin with no place stores a zero media time that names the episode's opening, not its moment
            // (#4233): it keeps the empty context it has rather than words from the start of the episode.
            margin.targetType == .item && margin.hasPlace && margin.anchor.mediaTimeMs != nil
                && !(isNote && SpokenNoteMargins.isSentenceAnchored(margin.anchor))
        }
        // Only a Margin that is placed by media time needs the segments to name its surrounding words.
        let needsSegments = isNativeAudio && storedInterjections.contains(where: placedByTime)
        let anchorContexts = try needsSegments
            ? store.resolveSourceAnchorContexts(
                itemId: id,
                mediaTimesMs: Set(storedInterjections.filter(placedByTime).compactMap { $0.anchor.mediaTimeMs })
            )
            : [:]
        let interjections = storedInterjections.map { interjection -> Interjection in
            guard isNativeAudio,
                  placedByTime(interjection),
                  let mediaTimeMs = interjection.anchor.mediaTimeMs,
                  let answer = anchorContexts[mediaTimeMs] else {
                return interjection
            }
            var resolved = interjection
            if let context = answer {
                resolved.anchor.anchorBefore = context.anchorBefore
                resolved.anchor.anchorAfter = context.anchorAfter
                resolved.anchor.transcriptSegmentId = context.transcriptSegmentId
                resolved.anchor.startChar = context.startChar
                resolved.anchor.endChar = context.endChar
                resolved.anchorContextStatus = .ready
            } else {
                resolved.anchor.anchorBefore = ""
                resolved.anchor.anchorAfter = ""
                resolved.anchor.transcriptSegmentId = nil
                resolved.anchor.startChar = 0
                resolved.anchor.endChar = 0
                resolved.anchorContextStatus = .unavailable
            }
            return resolved
        }
        let activeInterjectionIDs = Set(storedInterjections.map(\.id))
        let turns = (activeSessionId.flatMap { try? store.loadTurns(sessionId: $0) } ?? []).filter { turn in
            guard turn.turnType == "interjection_summary", !turn.sourceInterjectionIds.isEmpty else {
                return true
            }
            return Set(turn.sourceInterjectionIds).isSubset(of: activeInterjectionIDs)
        }
        let activeNotesBySession = sessions.map { session in
            (session, ((try? store.loadInterjections(sessionId: session.id)) ?? []).filter { $0.status == "active" })
        }
        let itemOwnMargins = activeNotesBySession.flatMap { $0.1 }
        let sessionRows = activeNotesBySession.map { session, notes in
            SessionPresentation(
                session: session,
                interjectionCount: notes.count,
                interjectionPreview: notes.reversed().compactMap { note in
                    let text = note.cleanedTranscript ?? note.transcript ?? note.displayText
                    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return trimmed.isEmpty ? nil : String(trimmed.prefix(120))
                }.first
            )
        }
        // Every screen reads the layers from here, so a hidden sender's Margins are gone from all of them at once.
        // Nothing is deleted: the layers stay in the store and come back when the listener shows the sender again (#2846).
        let layersBeforeEchoes = hiddenSenders.visible(
            try store.loadImportedCommentaryLayers(itemId: id).filter { $0.deletedAt == nil })
        // A copy of the listener's own Margin that came back in a packet is theirs, not a friend's, so it is left out
        // here for the same reason: every screen, count and in-place play then agrees. It stays stored as imported (#4910).
        let friendMargins = OwnMarginEchoes.friendMargins(
            layers: layersBeforeEchoes,
            records: Dictionary(uniqueKeysWithValues: layersBeforeEchoes.map { layer in
                (layer.id, hiddenSenders.visible((try? store.loadImportedCommentaryInterjections(layerId: layer.id)) ?? []))
            }),
            ownMargins: itemOwnMargins)
        let importedLayers = friendMargins.layers
        let importedInterjections = friendMargins.records
        // Worked out here so the Item screen's `body` doesn't read the store for it on every render (#2506). It
        // reads the layers before copies are left out, so a map placement sees every live layer, as it did before #4910.
        let sharedMapRefusalReason = SharedListeningMapPlacement.storedRefusalReason(
            layers: layersBeforeEchoes,
            listenerHasMap: SharedListeningMapPlacement.listenerHasMap(
                proposalIds: committed.map(\.id), hasTimelineChapters: !mediaChapters.isEmpty))
        // An article or PDF has no media; its scene summaries are what the Item screen may offer to write (#3461).
        let textSceneSummaries: TextSceneSummaryProgress.State = item.media == nil
            ? TextSceneSummaryProgress.state(
                proposals: committed, friendsMapIsHere: map?.id == TextSceneSummaryProgress.sharedMapId(itemId: id))
            : .notApplicable
        // A meeting transcript's line under the title, from its small times record: no cue is read (#2997).
        let meetingLine = item.externalReferenceType == TranscriptItemText.referenceType
            ? (try? store.loadTranscriptTimes(itemId: id))?.meetingLine(now: now)
            : nil
        var detail = ItemDetailState(
            id: item.id,
            title: item.title,
            status: item.status,
            text: item.text ?? "",
            externalReference: item.externalReference ?? "",
            publishedDateText: ItemMetadata.publishedDateText(item.publishedAt),
            addedDateText: ItemMetadata.addedDateText(item.createdAt),
            descriptionText: item.descriptionText,
            externalReferenceType: item.externalReferenceType ?? "",
            overview: map?.overview ?? "",
            navigation: canonicalSource?.navigation ?? [],
            chapters: map?.chapters ?? [],
            mediaChapters: mediaChapters,
            listeningMapScenes: listeningMapScenes,
            listeningMapSummarySpans: sceneStarts.summarySpans,
            mediaDurationMs: item.media?.durationMs ?? timelineSummary?.durationMs,
            isNativeAudio: isNativeAudio,
            isSpokenNote: isNote,
            lengthMs: PlayableLength.ms(media: item.media),
            lengthTextCharacterCount: isNativeAudio ? nil : item.textCharacterCount,
            documentStructure: item.documentStructure,
            sessions: sessions,
            addedAgainAt: item.addedAgainAt,
            sessionRows: sessionRows,
            interjections: interjections,
            itemOwnMargins: itemOwnMargins,
            importedCommentaryLayers: importedLayers,
            importedCommentaryInterjections: importedInterjections,
            sharedMarginPlacement: placementPasses.pass(itemId: item.id),
            sharedMapRefusalReason: sharedMapRefusalReason,
            textSceneSummaries: textSceneSummaries,
            turns: turns,
            sourceNoun: SourceNoun(
                mediaType: item.mediaType, sourceReference: item.externalReference,
                sourceReferenceType: item.externalReferenceType),
            meetingLine: meetingLine
        ).includingTimelineSource(
            try? store.loadStructuredDocument(itemId: id),
            elements: try? store.loadSourceElements(itemId: id))
        // Chapter summaries (#2060): only this phone's own map counts, never a friend's.
        let localProposal = ChapterFollowingMap.localProposal(in: committed)
        let localProjection = localProposal.flatMap { local in projection?.proposalId == local.id ? projection : nil }
        // Only when the map on screen is this phone's own: a friend's current map keeps its scene rows and wording.
        detail.listeningMapFollowsChapters = isNativeAudio && proposal?.id == localProposal?.id && ChapterFollowingMap.follows(
            proposal: localProposal, projection: localProjection, publisherChapters: mediaChapters)
        detail.chapterSummariesSavedStop = detail.listeningMapFollowsChapters
            ? ChapterFollowingMap.savedStop(localProposal) : nil
        // Worked out from the address, so the hidden button stays hidden after a relaunch (audit on 129eec8).
        detail.chapterSummariesMediaCanDownload = ChapterSummaryDownload.canDownload(mediaURL: item.media?.url)
        detail.chapterSummaries = isNativeAudio
            ? ChapterFollowingMap.summaries(proposal: localProposal, publisherChapters: mediaChapters) : [:]
        detail.mediaAddress = item.media?.url // #7285
        if let recording = try? store.loadPublisherAudio(itemId: item.id), PublisherAudioPlayback.playsRecording(
            summary: LibraryItemSummary(item), record: recording,
            choice: try? store.loadPublisherAudioChoice(itemId: item.id)) {
            detail.mediaAddress = recording.audioURL
        }
        detail.startsOnMedia = startsOnMedia(LibraryItemSummary(item), store: store)
        detail.drafts = DraftDetailLoader.load(item: item, ownMargins: itemOwnMargins, store: store) // #5523
        detail.feedbackPaper = item.feedbackPaper == true // #5603
        detail.paperSentBackAt = item.paperSentBackAt
        // A podcast's words on Now (#6800): whether they follow the audio, read without decoding the timeline.
        if isNativeAudio, !isNote, item.transcriptId != nil {
            detail.transcriptKind = (try? store.transcriptFollowKind(itemId: id)) ?? .none
        }
        return detail
    }

    /// Whether a new session on `item` starts on media, as `SessionEngine.playbackTargetType` decides it (a media type,
    /// or media with a url), or because the article plays its publisher's recording, which is never stored as the item's
    /// media (`PublisherAudioPlayback.playsRecording`, the check every play start makes) (#5409).
    public static func startsOnMedia(_ item: LibraryItemSummary, store: SQLiteSessionStore) -> Bool {
        let mediaTypes: Set<String> = [TargetType.transcriptBackedMedia.rawValue, TargetType.browserOwnedMedia.rawValue]
        if mediaTypes.contains(item.mediaType) || item.media?.url != nil { return true }
        return PublisherAudioPlayback.playsRecording(
            summary: item, record: try? store.loadPublisherAudio(itemId: item.id),
            choice: try? store.loadPublisherAudioChoice(itemId: item.id))
    }
}
