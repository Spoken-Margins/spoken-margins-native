import Combine
import SwiftUI
import SessionKit

/// The podcast's source-clock neighbourhood, backed by the already-published Margin collections.
struct PlaybackNowView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var selectedMargin: MarginRow?
    @State private var selectedSharedMargin: SharedMarginRow?
    @State private var playbackTick = 0 // bumped by each progress tick: the rows count down on the playhead (#2074)
    /// Which rows are listed, held so none leaves or moves while it plays (#7114).
    @State private var nearby = NearbyList()
    /// Bumped each time Now appears or the app comes back from the background: the list is then chosen afresh.
    @State private var visit = 0
    @State private var wasInBackground = false
    @Environment(\.scenePhase) private var scenePhase
    /// Saved live-session photos on own rows (#4180), for a session saved with its recording.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    /// For a spoken note playing its Shorter pauses version, the map onto that file's clock, read off the main thread
    /// (#5288). Own Margins are saved on the recording's clock (#4779); the playhead is on the file's.
    @State private var noteClock: NoteClock?
    /// A quote link's card (#6505): its notes list among Nearby Margins as "Link note" rows before Keep.
    @State private var quoteLinkCard: QuoteLinkArrival.Card?
    private struct NoteClock: Equatable {
        let mediaURL: String
        let map: SpokenNoteCleanMap?
    }

    /// Not observed: the body writes it as it works out what to draw, like `ArrivalVisit`.
    private final class NearbyList {
        var hold = NearbyMarginsHold()
        /// Each mark as last read, so an answered one draws until its Margin's row arrives.
        var marks: [String: Interjection] = [:]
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
        // A quote link's notes before Keep (#6505); kept ones come with the shared rows and are drawn as link notes below.
        let arrivingNotes = QuoteLinkArrival.notes(quoteLinkCard, itemId: model.selectedItem.id).filter(\.isListed)
        // A written-over text's missing passages count down to nothing; a moved one at its new place (#5523).
        let sharedClock = model.engine?.sharedMarginClock(itemId: model.selectedItem.id) ?? .media
        // A generated response has its own clock. Never count down episode Margins against it.
        let isSourceClock = model.snapshot.itemId == model.selectedItem.id
            && (model.snapshot.targetType == TargetType.transcriptBackedMedia.rawValue
                || model.snapshot.targetType == TargetType.browserOwnedMedia.rawValue)
        let list = listing(own: own, ownOnPlayingClock: ownOnPlayingClock, shared: shared, arrivingNotes: arrivingNotes,
                           clock: clock, sharedClock: sharedClock, clockRead: clockRead, isSourceClock: isSourceClock)
        let listed = list.entries
        let countdowns = list.countdowns
        let approximate = list.approximate
        let lingerEnds = list.lingerEnds

        // The scene under the playhead on the listener's own clock (#1629). Only while the source is playing:
        // a generated response has its own clock, and another item's map must never show here.
        let sceneSummary = isSourceClock
            ? SceneSummarySelector.summary(at: model.snapshot.currentMediaTimeMs ?? 0, in: model.selectedItem.listeningMapSummarySpans)
            : nil

        VStack(alignment: .leading, spacing: 8) {
            if let sceneSummary {
                Text(model.selectedItem.listeningMapFollowsChapters ? "In this chapter" : "In this scene") // #2060
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.watchSecondary)
                    .accessibilityAddTraits(.isHeader)
                Text(sceneSummary)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playback.now.sceneSummary")
                    .padding(.bottom, 12)
            }
            // A quote link's card (#6376) takes the Nearby Margins slot, above its rows.
            QuoteLinkCardSlot(arrival: model.quoteLink)
            Text("Nearby Margins")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                .accessibilityAddTraits(.isHeader)
            if listed.isEmpty {
                Text(isSourceClock ? "Record or write a Margin as you listen. Your notes and shared Margins appear here." : "Nearby Margins appear while listening to the source.")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.watchSecondary)
            }
            // One list, rows only joining at its end while it plays (#7114).
            ForEach(listed) { entry in
                Group {
                    if let row = own.first(where: { $0.id == entry.id }) {
                        PlaybackMarginRowView(title: PlaybackMarginPreview.text(displayText: row.interjection.displayText,
                            cleanedTranscript: row.interjection.cleanedTranscript, transcript: row.interjection.transcript,
                            transcriptionStatus: row.interjection.transcriptionStatus, captureKind: row.interjection.captureKind),
                            detail: row.placeDescription(), countdown: countdowns[entry.id],
                            reservedCountdown: reservedCountdown(isApproximate: false, lengthMs: list.lengthMs),
                            isShared: false, identifier: "playback.now.margin.\(row.id)",
                            canPlay: MarginPlacePresentation.offersPlay(row.interjection),
                            goesTo: SilentMarginWords.ownWrittenGoesTo(row.interjection), sourceNoun: model.sourceNoun,
                            thumbnail: entry.showsPhoto ? photoThumbnail(photoIndex, for: row) : nil,
                            reservesWords: entry.reservesWords,
                            star: .ownMargin(row.interjection, place: .now, model: model),
                            showDetails: { selectedMargin = row }, play: { MarginMomentTap.start(row, model: model) })
                    } else if let note = arrivingNotes.first(where: { $0.id == entry.id }) {
                        QuoteLinkNoteRow(note: note, countdown: countdowns[entry.id],
                                         reservedCountdown: reservedCountdown(isApproximate: !note.heard, lengthMs: list.lengthMs),
                                         identifier: "playback.now.linkNote.\(note.number)")
                    } else if let row = shared.first(where: { $0.id == entry.id }), QuoteLinkNotes.isLinkNoteLayer(row.layer) {
                        // A quote link's kept note: never read aloud, so its row goes to it rather than offering Play.
                        QuoteLinkNoteRow(note: QuoteLinkNotes.kept(row.interjection), countdown: countdowns[entry.id],
                                         reservedCountdown: reservedCountdown(isApproximate: approximate.contains(entry.id), lengthMs: list.lengthMs),
                                         identifier: "playback.now.margin.\(row.id)", goTo: { model.goToSharedMargin(row) })
                    } else if let row = shared.first(where: { $0.id == entry.id }) {
                        PlaybackMarginRowView(title: row.interjection.shownTranscript,
                            detail: SilentMarginWords.detail("\(row.collectionLabel) · \(approximate.contains(entry.id) && row.layer.itemIdentity.itemType != .podcast ? SharedMarginPlacementWording.approximate : row.positionDescription)", goesTo: row.goesToFromList),
                            countdown: countdowns[entry.id],
                            reservedCountdown: reservedCountdown(isApproximate: approximate.contains(entry.id), lengthMs: list.lengthMs),
                            isShared: true, identifier: "playback.now.margin.\(row.id)",
                            canPlay: row.canPlayFromNearbyList || row.goesToFromList,
                            goesTo: row.goesToFromList, sourceNoun: model.sourceNoun,
                            reservesWords: entry.reservesWords,
                            showDetails: { selectedSharedMargin = row },
                            play: { row.goesToFromList ? model.goToSharedMargin(row) : model.playSharedMarginMoment(row) }) // a voiced Margin keeps its moment
                    } else if entry.isMark, let mark = nearby.marks[entry.id] {
                        MarkRowView(mark: mark, reservesWords: entry.reservesWords)
                    }
                }
                // Margins off for this listen (#5689): the rows stay, dimmed, and a tap on one still starts it (and turns
                // them on). Marks are not Margins and are not dimmed.
                .opacity(!entry.isMark && model.isQuietListen(itemId: model.selectedItem.id) ? 0.55 : 1)
                .motionTransition(.rowJoining)
            }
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
        // A mark made or answered while paused: no tick comes.
        .onReceive(model.markCenter.objectWillChange) { playbackTick &+= 1 }
        .task(id: lingerEnds) {
            guard let lingerEnds else { return }
            try? await Task.sleep(for: .seconds(max(0, lingerEnds.timeIntervalSinceNow) + 0.05))
            if !Task.isCancelled { playbackTick &+= 1 }
        }
        .onAppear { visit &+= 1 }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { wasInBackground = true }
            if phase == .active, wasInBackground {
                wasInBackground = false
                visit &+= 1
            }
        }
        .onReceive(model.quoteLink.cardUpdates) { quoteLinkCard = $0 }
        .task(id: model.openSessionMediaURL) { await readNoteClock(for: model.openSessionMediaURL) }
    }

    private struct Listing {
        var entries: [NearbyMarginsHold.Entry] = []
        var countdowns: [String: String] = [:]
        var approximate: Set<String> = []
        /// The longest a countdown here can run: the item's length, or a Margin placed past it (a friend's rough time).
        /// Nil when the length is unknown.
        var lengthMs: Int?
        /// When an answered mark still drawn is due to leave.
        var lingerEnds: Date?
    }

    /// What Nearby Margins lists at this reading (#7114): the candidates, and what `NearbyMarginsHold` keeps of them.
    private func listing(own: [MarginRow], ownOnPlayingClock: [MarginRow], shared: [SharedMarginRow],
                         arrivingNotes: [QuoteLinkNotes.Note], clock: SpokenNoteCleanMap?, sharedClock: SharedMarginClock,
                         clockRead: Bool, isSourceClock: Bool) -> Listing {
        let playingURL = model.openSessionMediaURL
        // An unread clock is nil, never 0:00.
        let playhead = isSourceClock ? model.snapshot.currentMediaTimeMs.map { Double($0) / 1_000 } : nil

        var margins: [PlaybackNowMargins.Margin] = []
        var candidates: [NearbyMarginsHold.Candidate] = []
        let ownByID = Dictionary(own.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for interjection in model.selectedItem.drafts.placedForPositions(ownOnPlayingClock.map(\.interjection)) {
            guard let margin = PlaybackNowMargins.Margin(own: interjection, itemID: model.selectedItem.id, clock: clock) else { continue }
            margins.append(margin)
            let words: [String?] = [interjection.displayText, interjection.cleanedTranscript, interjection.transcript]
            let wordsPending = interjection.captureKind != .written && words.allSatisfy { $0?.isEmpty ?? true }
            var hasPhoto = false
            if let row = ownByID[margin.id] { hasPhoto = photoThumbnail(photoIndex, for: row) != nil }
            candidates.append(.init(id: margin.id, position: margin.position, ownCreatedAt: interjection.createdAt,
                                    wordsPending: wordsPending, hasPhoto: hasPhoto))
        }
        for row in shared {
            // On an article's narration a friend's text Margin counts down to its passage there (#6459).
            guard let margin = PlaybackNowMargins.Margin(shared: row.interjection, layer: row.layer, itemID: model.selectedItem.id,
                                                         clock: sharedClock) else { continue }
            margins.append(margin)
            candidates.append(.init(id: margin.id, position: margin.position,
                                    wordsPending: row.interjection.shownTranscript.isEmpty))
        }
        for margin in arrivingNotes.compactMap({ PlaybackNowMargins.Margin(linkNote: $0) }) {
            margins.append(margin)
            candidates.append(.init(id: margin.id, position: margin.position))
        }
        let marks = model.markCenter.unanswered.filter { $0.itemId == model.selectedItem.id }
        var markIDs: Set<String> = []
        for mark in marks {
            let id = MarginIdentity.make(sessionId: mark.sessionId, interjectionId: mark.id)
            markIDs.insert(id)
            nearby.marks[id] = mark
            guard let ms = mark.anchor.mediaTimeMs else { continue }
            candidates.append(.init(id: id, isMark: true, position: Double(ms) / 1_000, ownCreatedAt: mark.createdAt,
                                    wordsPending: mark.mark?.markedText == nil && mark.anchorContextStatus != .unavailable))
        }

        // What is still held, not what is a candidate: a note's rows are no candidates while its clock is read.
        // A quote link's notes, before Keep and after: the list is chosen again when they arrive under either.
        let linkNoteIDs = Set(arrivingNotes.map(\.id))
            .union(shared.filter { QuoteLinkNotes.isLinkNoteLayer($0.layer) }.map(\.id))
        var held = Set(own.map(\.id))
        held.formUnion(shared.filter { $0.layer.deletedAt == nil }.map(\.id))
        held.formUnion(arrivingNotes.map(\.id))
        var listed: [NearbyMarginsHold.Entry] = []
        if isSourceClock {
            let source: String = model.selectedItem.id + "\n" + (playingURL ?? "")
            let isLoading = !clockRead && SpokenNoteCleanFiles.namesCleanAudio(playingURL)
            let cardBelow = model.isFirstMarginPromptShowing || model.shouldShowGuidedOnboardingCoach
            let reading = NearbyMarginsHold.Reading(
                source: source, visit: visit, linkNoteIDs: linkNoteIDs, moveCount: model.listenerMoveCount,
                playhead: playhead, now: Date(), isLoading: isLoading, mayGrow: !cardBelow)
            listed = nearby.hold.update(reading, candidates: candidates, margins: held, marks: markIDs,
                                        deleted: model.markCenter.deleted)
        } else {
            nearby.hold = NearbyMarginsHold() // chosen afresh when the source's clock applies again
        }
        let countdowns = playhead.map { PlaybackNowMargins.countdowns(playhead: $0, margins: margins) } ?? [:]
        let approximate = Set(margins.filter(\.isApproximate).map(\.id))
        let furthestMs = Int((margins.map(\.position).max() ?? 0) * 1_000)
        return Listing(entries: listed, countdowns: countdowns, approximate: approximate,
                       lengthMs: model.selectedItem.mediaDurationMs.map { max($0, furthestMs) },
                       lingerEnds: nearby.hold.lingerEnds)
    }

    /// The room every row keeps on its first line for a countdown (#7114).
    private func reservedCountdown(isApproximate: Bool, lengthMs: Int?) -> String {
        PlaybackNowMargins.widestCountdownSuffix(isApproximate: isApproximate, durationMs: lengthMs)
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
