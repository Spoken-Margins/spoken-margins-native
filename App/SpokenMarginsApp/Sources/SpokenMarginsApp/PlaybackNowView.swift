import SwiftUI
import SessionKit

/// The podcast's source-clock neighbourhood, backed by the already-published Margin collections.
struct PlaybackNowView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var selectedMargin: MarginRow?
    @State private var selectedSharedMargin: SharedMarginRow?
    @State private var playbackTick = 0 // bumped by each progress tick: the rows count down on the playhead (#2074)
    /// Saved live-session photos on own rows (#4180), for a session saved with its recording.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    /// For a spoken note playing its Shorter pauses version, the map onto that file's clock, read off the main thread
    /// (#5288). Own Margins are saved on the recording's clock (#4779); the playhead is on the file's.
    @State private var noteClock: NoteClock?
    private struct NoteClock: Equatable {
        let mediaURL: String
        let map: SpokenNoteCleanMap?
    }

    /// "In this chapter" (or scene) and its summary (#1629, #2060).
    private func sceneSummaryBlock(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.selectedItem.listeningMapFollowsChapters ? "In this chapter" : "In this scene") // #2060
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("playback.now.sceneSummary")
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let _ = playbackTick
        let own = model.marginRows
        let shared = model.sharedMarginRows
        let playingURL = model.openSessionMediaURL
        let clockRead = noteClock?.mediaURL == playingURL
        let clock = clockRead ? noteClock?.map : nil
        // Until the Shorter pauses file's clock is read, own rows wait rather than count down on the recording's clock.
        let ownOnPlayingClock = clockRead || !SpokenNoteCleanFiles.namesCleanAudio(playingURL) ? own : []
        // A written-over text's missing passages count down to nothing; a moved one at its new place (#5523).
        let candidates = model.selectedItem.drafts.placedForPositions(ownOnPlayingClock.map(\.interjection))
            .compactMap { PlaybackNowMargins.Margin(own: $0, itemID: model.selectedItem.id, clock: clock) }
            + shared.compactMap { PlaybackNowMargins.Margin(shared: $0.interjection, layer: $0.layer, itemID: model.selectedItem.id) }
        // A generated response has its own clock. Never count down episode Margins against it.
        let isSourceClock = model.snapshot.itemId == model.selectedItem.id
            && (model.snapshot.targetType == TargetType.transcriptBackedMedia.rawValue
                || model.snapshot.targetType == TargetType.browserOwnedMedia.rawValue)
        let rows = isSourceClock ? PlaybackNowMargins.rows(
            playhead: Double(model.snapshot.currentMediaTimeMs ?? 0) / 1_000, margins: candidates
        ) : []

        // The scene under the playhead on the listener's own clock (#1629). Only while the source is playing:
        // a generated response has its own clock, and another item's map must never show here.
        let sceneSummary = isSourceClock
            ? SceneSummarySelector.summary(at: model.snapshot.currentMediaTimeMs ?? 0, in: model.selectedItem.listeningMapSummarySpans)
            : nil

        VStack(alignment: .leading, spacing: 8) {
            // The summary keeps the room of the item's longest few from the start of the listen, so a scene passing
            // changes its words and never moves Nearby Margins' rows (#6512). Empty before the first scene.
            let room = isSourceClock ? SceneSummarySelector.roomSummaries(in: model.selectedItem.listeningMapSummarySpans) : []
            if !room.isEmpty {
                KeepsRoom(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(room, id: \.self) { summary in
                            sceneSummaryBlock(summary)
                        }
                    }
                } content: {
                    if let sceneSummary { sceneSummaryBlock(sceneSummary) }
                }
            }
            Text("Nearby Margins")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                .accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                Text(isSourceClock ? "Record or write a Margin as you listen. Your notes and shared Margins appear here." : "Nearby Margins appear while listening to the source.")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.watchSecondary)
            }
            ForEach(rows) { entry in
                if let row = own.first(where: { $0.id == entry.id }), entry.origin == .own {
                    PlaybackMarginRowView(title: PlaybackMarginPreview.text(displayText: row.interjection.displayText,
                        cleanedTranscript: row.interjection.cleanedTranscript, transcript: row.interjection.transcript,
                        transcriptionStatus: row.interjection.transcriptionStatus, captureKind: row.interjection.captureKind),
                        detail: row.placeDescription(), countdown: entry.countdown,
                        isShared: false, identifier: "playback.now.margin.\(row.id)",
                        canPlay: MarginPlacePresentation.offersPlay(row.interjection),
                        goesTo: SilentMarginWords.ownWrittenGoesTo(row.interjection), sourceNoun: model.sourceNoun,
                        thumbnail: photoThumbnail(photoIndex, for: row),
                        star: .ownMargin(row.interjection, place: .now, model: model),
                        showDetails: { selectedMargin = row }, play: { MarginMomentTap.start(row, model: model) })
                } else if let row = shared.first(where: { $0.id == entry.id }), entry.origin == .shared {
                    PlaybackMarginRowView(title: row.interjection.shownTranscript,
                        detail: SilentMarginWords.detail("\(row.collectionLabel) · \(entry.isApproximate && row.layer.itemIdentity.itemType != .podcast ? SharedMarginPlacementWording.approximate : row.positionDescription)", goesTo: row.goesToFromList),
                        countdown: entry.countdown, isShared: true, identifier: "playback.now.margin.\(row.id)",
                        canPlay: row.canPlayFromNearbyList || row.goesToFromList,
                        goesTo: row.goesToFromList, sourceNoun: model.sourceNoun,
                        showDetails: { selectedSharedMargin = row },
                        play: { row.goesToFromList ? model.goToSharedMargin(row) : model.playSharedMarginMoment(row) }) // a voiced Margin keeps its moment
                }
            }
            // Margins off for this listen (#5689): the rows stay, dimmed, and a tap on one still starts it (and turns them on).
            .opacity(model.isQuietListen(itemId: model.selectedItem.id) ? 0.55 : 1)
        }
        // The player paints its own dark green whatever the system appearance,
        // so text that sets no style must default to white here, not `.primary`.
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.margins")
        .trackedSheet(item: $selectedMargin) { row in
            ExperienceMarginDetailView(row: row).environmentObject(model)
        }
        .trackedSheet(item: $selectedSharedMargin) { row in
            SharedMarginDetailView(row: row).environmentObject(model)
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        .task(id: model.openSessionMediaURL) { await readNoteClock(for: model.openSessionMediaURL) }
    }

    /// Reads the clock map of the file playing when it is a spoken note's Shorter pauses version. Any other file needs
    /// none, and no file is touched for it (a string check first).
    private func readNoteClock(for mediaURL: String?) async {
        guard let mediaURL, SpokenNoteCleanFiles.namesCleanAudio(mediaURL) else {
            if noteClock != nil { noteClock = nil }
            return
        }
        let map = await Task.detached(priority: .userInitiated) { SpokenNoteCleanClock.map(forMediaURL: mediaURL) }.value
        guard model.openSessionMediaURL == mediaURL else { return } // the note moved to the other file while it was read
        noteClock = NoteClock(mediaURL: mediaURL, map: map)
    }
}
