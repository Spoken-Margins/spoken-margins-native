import Combine
import SessionKit
import SessionKitPersistence
import SwiftUI
import UIKit

/// What "Play from here" does on the Now tab (#5936): the strip beside a sentence and its VoiceOver action both call this,
/// and so does the app-hosted test (#6744), so the test runs the handler the listener does. It seeks to the sentence's start,
/// keeping the play state as every other seek does, and moves the scene as the listener's own control before playback's
/// next offset arrives, so even a jump one sentence ahead while playing turns following on and Back to playing goes.
/// Nothing happens with no pivot (marks hidden), on the playing sentence itself, while a Margin is recorded or written, or
/// when the engine refuses the seek. True when playback moved.
@MainActor
enum NowSentenceJumpAction {
    @discardableResult
    static func perform(toSentence start: Int, pivot: Int?, model: Gate1AppModel, scene: NowSceneController,
                        margins: [PlaybackLivePassage.Margin]) -> Bool {
        guard let pivot, start != pivot,
              !model.rejectNavigationOrSessionMutationWhileRecording("play_from_sentence") else { return false }
        let moved = MainThreadOperationLabels.shared.scoped("now.sentenceJump") { model.seekText(toCharOffset: start) }
        guard moved else { return false }
        scene.move(offset: start, margins: margins, byListenerControl: true)
        return true
    }
}

/// What the Now tab's scene is doing, shared by the playback screen (which sees the scroll) and the passage (which
/// draws the scene): the scene state and which sentences are on screen (#4453).
///
/// It follows the playhead and never moves audio. All of its rules are `PlaybackNowSceneState`'s, which is host-tested.
@MainActor
final class NowSceneController: ObservableObject {
    @Published private(set) var state: PlaybackNowSceneState?
    /// Whether the scene lights its playing row: false on a spoken note that is not the one playing, or before its first
    /// worded sentence (#4780). Articles always light. Back to playing shows only while it is true.
    @Published var showsLit = true
    /// The ids (first Character offsets) of the sentences on screen. Not published: a scroll changes it constantly, and
    /// only `playingIsAbove` is drawn.
    private(set) var visibleSentenceIDs: Set<Int> = []
    /// Which way the playing sentence is from what is on screen, for the Back to playing arrow.
    @Published private(set) var playingIsAbove = false
    /// Bumped when the view should scroll to the lit sentence: Back to playing, and a jump the listener chose.
    @Published private(set) var scrollToLitRequest = 0
    /// The last sentence's row is in place and the cut edge fits under it (#7148): the light moves before its row does.
    @Published private(set) var cutEdgeRequest = 0

    /// The tables' and figures' cards of a PDF, with where their pictures are read from and the room they have (#4588).
    /// `clipsVersion` moves whenever the cards or their folder change, so the list can tell without comparing them.
    private(set) var cards = NowClipCards.none
    @Published private(set) var clipsVersion = 0
    /// The height of the text area the cards and the hold are sized against. Published so a rotation resizes the cards;
    /// guarded, so a scroll never redraws the list.
    @Published private(set) var visibleHeight: Double = 0
    /// The width of the scene list, for sizing cards and estimating how tall a sentence is. Not published: it only
    /// changes with the layout, and the cards read it when they are drawn.
    private(set) var listWidth: Double = 0
    /// Bumped when a hold that did not keep the lit sentence on screen is dropped, so the view scrolls the usual way.
    @Published private(set) var holdDroppedRequest = 0
    /// The cards whose hold did not keep the lit sentence on screen. They hold no more, so a wrong height estimate costs
    /// one correction, not one for every sentence after (`ClipHold.stillDropped`).
    private var droppedHolds: Set<Int> = []

    /// The playing sentence's row on the page and the page's height and movement, for checking that a scroll to it got
    /// there (#7055). Not published: a scroll changes them constantly and nothing drawn depends on them.
    private var litRow: (id: Int, place: NowSceneLanding.Row)?
    fileprivate var pageHeight: Double = 0
    fileprivate var pageIsMoving = false
    private var landingCheck: Task<Void, Never>?

    /// The page left the screen: there is nothing to check, and a page taken away mid-scroll never says it stopped.
    fileprivate func pageWentAway() {
        landingCheck?.cancel()
        pageIsMoving = false
    }

    /// A row's place on the page: its own while it is the lit one, nil when it no longer is.
    fileprivate func rowPlace(_ place: NowSceneLanding.Row?, sentence id: Int) {
        let showed = showsCutEdgeUnderLit
        defer { if !showed, showsCutEdgeUnderLit { cutEdgeRequest &+= 1 } }
        if let place {
            litRow = (id, place)
        } else if litRow?.id == id {
            litRow = nil
        }
    }

    /// After the view scrolled to the lit sentence: looks at where the page came to rest and scrolls again, up to a few
    /// times, when the sentence isn't in view (`NowSceneLanding`). A later scroll replaces the check, and a listener who
    /// scrolls away or a new sentence ends it.
    ///
    /// With VoiceOver running it scrolls again once at most: moving its focus is not a scroll the page reports, so more
    /// could pull the page from under a listener who has moved on.
    func checkLanding(voiceOver: Bool, scrollAgain: @escaping @MainActor () -> Void) {
        landingCheck?.cancel()
        guard let lit = state?.litSentenceID else { return }
        landingCheck = Task { @MainActor [weak self] in
            var landing = NowSceneLanding(maximumTries: voiceOver ? 1 : NowSceneLanding.usualTries)
            // A ceiling for a page that never rests; a scroll of the view's own takes well under a second.
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, let state = self.state, state.follow.isFollowing,
                      state.litSentenceID == lit else { return }
                // A row scrolled far away is dropped without a last report, so it counts only while it is on screen.
                let row = self.litRow.flatMap { $0.id == lit && self.visibleSentenceIDs.contains(lit) ? $0.place : nil }
                switch landing.next(.init(isMoving: self.pageIsMoving, onScreen: self.visibleSentenceIDs, row: row,
                                          pageHeight: self.pageHeight > 0 ? self.pageHeight : self.visibleHeight)) {
                case .lookAgain: continue
                case .scrollAgain: scrollAgain()
                case .done: return
                }
            }
        }
    }

    func reset(text: String, chapters: [Chapter], sentenceStarts: [Int]? = nil, isNote: Bool = false) {
        state = PlaybackNowSceneState(text: text, chapters: chapters, sentenceStarts: sentenceStarts, isNote: isNote)
        showsLit = true
        // The cards belong to the text that is gone; the view finds them again for the new one.
        cards = NowClipCards(source: .none, anchors: [], listWidth: listWidth, visibleHeight: visibleHeight)
        droppedHolds = []
        clipsVersion &+= 1
    }

    /// The text is only the free opening of its article (#7148): the last scene ends in the cut edge.
    func setEndsWithFreeOpening(_ value: Bool) {
        guard var next = state, next.endsWithFreeOpening != value else { return }
        next.endsWithFreeOpening = value
        state = next
    }

    /// Whether the cut edge fits under the lit sentence, which is the item's last: then the page is scrolled to the
    /// edge's bottom. It stays on the sentence when that would push the sentence's top off the page.
    var showsCutEdgeUnderLit: Bool {
        guard let state, state.endLine.isFreeOpening, let lit = state.litSentenceID,
              state.shownScene.sentences.last?.id == lit, let row = litRow, row.id == lit else { return false }
        return (row.place.bottom - row.place.top) + Self.cutEdgeHeight < visibleHeight
    }

    private static let cutEdgeHeight = 130.0

    /// The cards the scene shows, found off the main actor. An empty list clears them.
    func setClips(anchors: [PDFClipAnchor], saved: Set<String>, source: TimelineClipSource) {
        guard var next = state else { return }
        let source = saved.isEmpty ? TimelineClipSource.none : source
        // The same cards from the same folder: nothing to redraw.
        guard anchors != cards.anchors || source != cards.source else { return }
        next.setClips(anchors: anchors, saved: saved)
        state = next
        droppedHolds = []
        cards = NowClipCards(source: source, anchors: anchors, listWidth: listWidth, visibleHeight: visibleHeight)
        clipsVersion &+= 1
    }

    func setVisibleHeight(_ height: Double) {
        guard abs(height - visibleHeight) >= 1 else { return }
        visibleHeight = height
        cards.visibleHeight = height
    }

    func setListWidth(_ width: Double) {
        guard abs(width - listWidth) >= 1 else { return }
        listWidth = width
        cards.listWidth = width
        clipsVersion &+= 1
    }

    /// Where following scrolls for the lit sentence: a card whose caption is being read, held at the top while what is
    /// read fits under it, or the sentence itself (#4588).
    func scrollTarget(sentences: (PlaybackLivePassage.Sentence) -> [PlaybackLivePassage.Fragment]) -> PlaybackLivePassage.ScrollTarget {
        guard let state, let lit = state.litSentence, let litID = state.litSentenceID, !state.clipHoldStarts.isEmpty,
              visibleHeight > 0, listWidth > 0 else { return .sentence }
        let scene = state.shownScene
        droppedHolds = PlaybackLivePassage.ClipHold.stillDropped(
            droppedHolds, holdStarts: state.clipHoldStarts, litStart: scene.sentences[lit].start)
        let body = UIFont.preferredFont(forTextStyle: .body)
        let metrics = PlaybackLivePassage.ClipHold.Metrics(
            // The text column: the list's width less the diamond gutter (18), the spacing (10) and the row's own padding (20).
            columnWidth: listWidth - 18 - 10 - 20, visibleHeight: visibleHeight,
            bodyPointSize: Double(body.pointSize), lineHeight: Double(body.lineHeight))
        // The cards in the order they stand: ids run -1, -2, ... in the order of the anchor list.
        let clips = state.clipHoldStarts.keys.sorted(by: >).compactMap { id -> (id: Int, holdStart: Int, height: Double)? in
            guard let start = state.clipHoldStarts[id], let anchor = cards.anchor(forCard: id) else { return nil }
            return (id, start, cards.rowHeight(for: anchor))
        }
        let target = PlaybackLivePassage.ClipHold.target(
            scene: scene, lit: lit, clips: clips, visibleHeight: visibleHeight, dropped: droppedHolds,
            sentenceHeight: { index in
                PlaybackLivePassage.ClipHold.rowHeight(fragments: sentences(scene.sentences[index]), metrics: metrics)
            })
        if case .clip(let card) = target { checkHoldKeptLitSentence(litID, card: card) }
        return target
    }

    /// A held card must never leave the sentence being read out of sight (the height estimate can be wrong). Once the
    /// scroll has settled, a hold that left the lit sentence off screen is dropped and the view scrolls the usual way.
    /// Judged after a pause, not on the first report of what is on screen: that one can come mid-scroll, and a scroll
    /// that moves nothing (the card already at the top) reports nothing at all.
    private func checkHoldKeptLitSentence(_ litID: Int, card: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled, let state = self.state, state.follow.isFollowing,
                  state.litSentenceID == litID, !self.visibleSentenceIDs.contains(litID) else { return }
            self.droppedHolds.insert(card)
            self.holdDroppedRequest &+= 1
        }
    }

    func move(offset: Int, margins: [PlaybackLivePassage.Margin], byListenerControl: Bool = false) {
        guard var next = state else { return }
        guard next.move(offset: offset, margins: margins, byListenerControl: byListenerControl) else { return }
        state = next
    }

    /// A spoken note's Margins, as rows after their sentences (#4780).
    func setNoteMargins(_ items: [SpokenNoteNowPassage.MarginItem]) {
        guard var next = state else { return }
        next.setNoteMargins(items)
        state = next
    }

    func listenerScrolled() {
        guard var next = state, next.follow.isFollowing else { return }
        next.listenerScrolled()
        state = next
    }

    /// A scroll came to rest: following starts again when the lit sentence is on screen.
    func scrollCameToRest() {
        guard var next = state, !next.follow.isFollowing else { return }
        let lit = next.litSentenceID.map { visibleSentenceIDs.contains($0) } ?? false
        next.scrollCameToRest(litSentenceIsVisible: lit)
        state = next
    }

    func backToPlaying() {
        guard var next = state else { return }
        next.backToPlaying()
        state = next
        scrollToLitRequest &+= 1
    }

    func sentencesOnScreen(_ ids: [Int]) {
        // Cards have negative ids and are not sentences: one on screen never counts as the lit sentence being visible.
        visibleSentenceIDs = Set(ids.filter { $0 >= 0 })
        guard let state, let playing = state.playingSentenceID, !state.isReadingAnotherScene,
              let first = visibleSentenceIDs.min() else {
            if playingIsAbove { playingIsAbove = false }
            return
        }
        let above = playing < first
        if above != playingIsAbove { playingIsAbove = above }
    }
}

/// The whole scene of the item's retained source text, scrollable, with the playing sentence lit (#4453).
///
/// It sits in the Now pane's page scroll view. While the scene follows, the lit sentence is kept about a third of the way
/// down; a scroll by the listener stops that and Back to playing (drawn by the playback screen) brings it back. Scrolling
/// never moves playback. The rows are lazy and equatable, so a long scene costs nothing per tick.
struct PlaybackLivePassageView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject var scene: NowSceneController
    /// The page scroll view's proxy, from the reader that wraps it: a proxy scrolls only the scroll views inside its own reader.
    let proxy: ScrollViewProxy
    let openReader: (Int) -> Void
    /// A spoken note's own words (#4780): when set, the scene is the note's sentences, a tap plays from a sentence, and
    /// Margins are rows. Nil is an article or PDF, as before.
    var noteWords: SpokenNoteNowPassage.Words? = nil
    var noteRevision = 0
    /// Opens a Margin's detail sheet, by the Margin's id (a note's Margin row).
    var openMargin: (String) -> Void = { _ in }
    /// A podcast's transcript on Now (#6800): what its stored transcript is. Its words always show, lit and followed
    /// only once they have times; a tap plays from a sentence through the media clock. Nil is an article, PDF or note.
    var podcastKind: PodcastTranscriptFollow.Kind? = nil
    /// Where the podcast transcript's segment starts come from: the store, off the main actor. A test supplies its own,
    /// to have them arrive after the open as they do in the app.
    var podcastStartsSource: (@MainActor (String) async -> PodcastTranscriptFollow.SegmentStarts?)? = nil
    /// Where the podcast transcript's segments start, read off the main actor when its scene is built.
    @State private var podcastStarts: PodcastTranscriptFollow.SegmentStarts?
    /// The podcast transcript's chapters, placed by time once its starts are read (`PodcastTranscriptFollow.textChapters`).
    @State private var podcastChapters: [Chapter] = []
    /// For which item the podcast transcript's starts (and so its chapters) were read. A transcript with times is built
    /// only once they are, so its scene is built once, split as it will stay (#6800 desk: a scene built whole and then
    /// split by chapters shrank under the scroll, which ended past its end, "End of this scene").
    @State private var podcastStartsReadFor: String?
    /// What decides a podcast's friend marks besides the rows: a layer switched, a Margin placed again in this copy, the
    /// episode's length, or Margins off for this listen (#6804).
    private struct FriendMarginsInput: Equatable {
        let layers: [ImportedCommentaryLayer]
        let records: [String: [ImportedCommentaryInterjection]]
        let durationMs: Int?
        let quiet: Bool
    }
    private var friendMarginsInput: FriendMarginsInput? {
        guard podcastKind != nil else { return nil }
        let item = model.selectedItem
        return FriendMarginsInput(layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
                                  durationMs: item.mediaDurationMs, quiet: model.isQuietListen(itemId: item.id))
    }
    private var waitsForPodcastStarts: Bool {
        podcastKind?.follows == true && podcastStartsReadFor != model.selectedItem.id
    }
    @State private var sourceIndex = PlaybackLivePassage.SourceIndex(TimelineSourceContent(text: ""))
    @State private var sourceVersion = 0
    /// The item's footnote markers as shown (#5109), scanned once per text.
    @State private var footnotes = FootnoteDisplayText.none
    @State private var margins: [PlaybackLivePassage.Margin] = []
    @State private var lastOffset: Int?
    @State private var playbackTick = 0 // bumped by each progress tick: the current sentence follows the source offset (#2074)
    /// Bumped when the item's clips were saved (a PDF just imported, or imported again) and by each rebuild of the scene,
    /// so the cards are found again for the scene that now stands (#4588).
    @State private var clipsSaved = 0
    @State private var rebuilds = 0
    @State private var selectedClip: TimelineClipSelection?
    /// The input the scene was last built for by this view. A full-screen cover takes the view under it off screen and
    /// back, so `onAppear` also runs when the picture viewer closes; the scene is rebuilt only for an input it has not
    /// been built for, never to return from the viewer, where it would lose the listener's place and the cards.
    @State private var builtInput: Input?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var focusedSentence: Int?
    /// A spoken note's following (#4780). A reference, not observed: it changes on every clock tick and draws nothing.
    @State private var noteFollow = NoteFollow()
    @State private var noteMarginItems: [SpokenNoteNowPassage.MarginItem] = []
    @State private var noteMarginPreviews: [String] = []
    /// Each Margin row's preview text, by Margin id, so a row draws without searching the model's Margins.
    @State private var noteMarginPreviewByID: [String: String] = [:]
    @State private var marginRevision = 0
    /// Bumped by each jump that moved playback (#5936): the selection haptic's trigger.
    @State private var jumps = 0

    /// The row offset last fed to the scene, the clock's last media time, and whether the next change is the listener's
    /// own (a tap on a sentence).
    private final class NoteFollow {
        var offset: Int?
        var lastTickMs: Int?
        var pendingListenerMove = false
    }

    private struct Input: Equatable {
        let itemID: String
        let text: String
        let chapters: [Chapter]
        let noteRevision: Int
    }
    private var input: Input {
        // A note's scene is its own words: an item refresh (a seek refreshes the item) never rebuilds it.
        if noteWords != nil { return Input(itemID: model.selectedItem.id, text: "", chapters: [], noteRevision: noteRevision) }
        // A podcast's map chapters are placeholders on its text; its transcript is split by its own chapters' times (#6800).
        let chapters = podcastKind == nil ? model.selectedItem.chapters : podcastChapters
        return Input(itemID: model.selectedItem.id, text: model.selectedItem.text, chapters: chapters, noteRevision: 0)
    }
    private var isNoteSessionItem: Bool { model.snapshot.itemId == model.selectedItem.id }
    /// The note is the session's item and its own audio is what plays (not a Margin on it).
    private var noteSourceIsPlaying: Bool {
        isNoteSessionItem && model.snapshot.targetType.flatMap(TargetType.init(rawValue:)) == .transcriptBackedMedia
    }
    /// The clock's media time while the note's own audio plays; nil otherwise, which keeps the last row lit.
    private var noteMediaTimeMs: Int? {
        guard noteWords != nil, noteSourceIsPlaying else { return nil }
        return model.playbackClock.position.mediaTimeMs
    }
    private var noteTapState: SpokenNoteNowPassage.RowTap {
        // While a Margin is recorded or written, the listener's place is held: no row moves it.
        if model.recordingNavigationIsLocked { return .inert }
        return SpokenNoteNowPassage.RowTap.rowTap(
            hasActiveSession: model.hasActiveSession, isSessionItem: isNoteSessionItem,
            targetIsSource: model.snapshot.targetType.flatMap(TargetType.init(rawValue:)) == .transcriptBackedMedia,
            phase: model.snapshot.phase, hasAudio: true)
    }
    /// What finding the cards depends on, as counts: this is read on every tick, so it never compares the document.
    private struct ClipsInput: Equatable {
        let itemID: String
        let textLength: Int
        let floats: Int
        let segments: Int
        let saved: Int
        let rebuilds: Int
    }
    private var clipsInput: ClipsInput {
        let source = model.selectedItem.pdfClipSource
        return ClipsInput(itemID: model.selectedItem.id, textLength: model.selectedItem.text.utf8.count,
                          floats: source?.floats.count ?? 0, segments: source?.segments.count ?? 0,
                          saved: clipsSaved, rebuilds: rebuilds)
    }
    private var sourceOffset: Int? {
        // A note's lit row comes from the clock and its own timeline, never the engine's text offset (#4780).
        guard noteWords == nil else { return nil }
        // A podcast's words light only once they have times: an untimed block's offset is 0 for the whole episode (#6800).
        if let podcastKind {
            guard podcastKind.follows else { return nil }
            return PlaybackLivePassage.sourceOffset(snapshot: model.snapshot, itemID: model.selectedItem.id,
                                                    isNativeAudio: false, textLength: scene.state?.characterCount ?? 0)
        }
        return PlaybackLivePassage.sourceOffset(snapshot: model.snapshot, itemID: model.selectedItem.id,
                                         isNativeAudio: model.selectedItem.isNativeAudio,
                                         textLength: scene.state?.characterCount ?? 0)
    }
    /// Shown while this item plays its own source, and while a Margin or summary plays on it (the scene stays, with
    /// its last sentence lit). Hidden for another item or before anything starts, as before.
    private var isShowing: Bool {
        // A note's words show whenever there are any, lit or not (#4780).
        // Only a scene built for this note: the shared controller may still hold the last item's for one pass.
        if noteWords != nil { return builtInput == input && !(scene.state?.isEmpty ?? true) }
        // A podcast's transcript was opened to read: its words show whatever plays (#6800).
        if podcastKind != nil { return builtInput == input && !(scene.state?.isEmpty ?? true) }
        guard let state = scene.state, !state.isEmpty, model.snapshot.itemId == model.selectedItem.id else { return false }
        return sourceOffset != nil || state.litSentence != nil
    }
    private static let litAnchor = UnitPoint(x: 0.5, y: 0.33)

    /// Where playback is, for the rewind and fast-forward marks beside each sentence (#5936): the playing sentence's start
    /// (`NowSceneJump.pivot`). Nil hides every mark: while a Margin is recorded or written, while a Margin's voice (on its
    /// own or inside a Margin moment) or a summary plays, and on a spoken note, whose rows already play on a tap. A moment's
    /// source lead-in keeps the marks: a jump there is a seek like the scrubber's, which tells the moment the source moved.
    private var jumpPivot: Int? {
        let voiceOrSummary = model.playingImportedCommentary != nil || model.playingInterjectionAudioId != nil
            || model.marginMomentConductor?.isPlayingVoice == true || model.snapshot.skimBridgeState != nil
        guard NowSceneJump.marksShown(sourcePlaying: sourceOffset != nil, voiceOrSummaryPlaying: voiceOrSummary,
                                      capturing: model.recordingNavigationIsLocked, isNote: noteWords != nil),
              let state = scene.state else { return nil }
        return NowSceneJump.pivot(playingSentenceStart: state.playingSentenceID,
                                  shownSceneStart: state.shownScene.sentences.first?.start,
                                  shownIsPlaying: !state.isReadingAnotherScene)
    }

    /// What a note's scene adds to the list; nil for an article or PDF.
    private var noteList: NowSceneList.Note? {
        noteWords.map { words in
            NowSceneList.Note(
                showsLit: scene.showsLit, tapState: noteTapState, tappableIds: words.rowIdsWithAudio,
                revision: noteRevision, marginRevision: marginRevision, marginPreviews: noteMarginPreviewByID,
                playFrom: playNote(fromRow:), openMargin: openMargin)
        }
    }

    var body: some View {
        let _ = playbackTick
        return VStack(spacing: 0) {
                if isShowing, let state = scene.state {
                    let note = noteList
                    NowSceneList(
                        items: state.shownItems, revision: state.sceneRevision, lit: state.litSentence, litID: state.litSentenceID,
                        sourceVersion: sourceVersion, sourceIndex: sourceIndex, endLine: state.endLine,
                        cards: scene.cards, clipsVersion: scene.clipsVersion, visibleHeight: scene.visibleHeight,
                        focus: $focusedSentence, openReader: openCurrentSentence,
                        openClip: { selectedClip = $0 },
                        jumpPivot: jumpPivot, jump: jump(toSentence:), replaysFriends: podcastKind != nil,
                        note: note, noteDrawKey: note?.drawKey,
                        rowPlace: { [scene] place, id in scene.rowPlace(place, sentence: id) }
                    )
                    .equatable()
                    .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { scene.setListWidth($0) }
                }
            }
            .onAppear {
                // Back from the picture viewer: the scene, the cards and the listener's place are as they were left.
                guard builtInput != input || scene.state == nil, !waitsForPodcastStarts else { return }
                rebuild()
                // Opening Now always starts with following on, at the lit sentence, without a scroll animation, once
                // its rows are laid out.
                Task { @MainActor in scrollToLit(animated: false) }
            }
            .onChange(of: input) { _, _ in if !waitsForPodcastStarts, builtInput != input { rebuild() } }
            .onChange(of: model.selectedItem.timelineSource) { _, value in
                guard noteWords == nil else { return } // a note's rows are its own words
                sourceIndex = PlaybackLivePassage.SourceIndex(value, footnotes: footnotes)
                sourceVersion &+= 1
            }
            .onChange(of: model.marginRows) { _, _ in updateMargins() }
            .onChange(of: model.sharedMarginRows) { _, _ in updateMargins() }
            .onChange(of: friendMarginsInput) { _, _ in updateMargins() }
            .onChange(of: sourceOffset) { _, _ in follow() }
            .onChange(of: noteMediaTimeMs) { _, time in followNote(to: time) }
            .onChange(of: isNoteSessionItem) { _, _ in updateNoteShowsLit() }
            .onChange(of: scene.state?.litSentenceID) { _, _ in
                guard let state = scene.state, state.follow.scrollsOnItsOwn(assistiveTechnologyRunning: voiceOverEnabled) else { return }
                scrollToLit(animated: true)
            }
            .onChange(of: scene.cutEdgeRequest) { _, _ in
                guard let state = scene.state, state.follow.scrollsOnItsOwn(assistiveTechnologyRunning: voiceOverEnabled) else { return }
                scrollToLit(animated: true)
            }
            .onChange(of: dynamicTypeSize) { _, _ in
                // A text-size change reflows every row but keeps the scroll offset in points, so the lit sentence slid out
                // of the pane (from accessibility5 to the default on an iPhone SE on its side, #6760 and the app test
                // `testOnItsSideAfterTheTextSizeDropsNowStillShowsThePassage`). While following, go back to it once the
                // rows are laid out at the new size.
                guard let state = scene.state, state.follow.scrollsOnItsOwn(assistiveTechnologyRunning: voiceOverEnabled) else { return }
                Task { @MainActor in scrollToLit(animated: false) }
            }
            .onChange(of: scene.scrollToLitRequest) { _, _ in
                // The scene is replaced in this update; scroll once its rows are in place.
                Task { @MainActor in
                    scrollToLit(animated: true)
                    if voiceOverEnabled { focusedSentence = scene.state?.litSentenceID }
                }
            }
            .onChange(of: scene.state?.shownScene.chapterStart) { old, new in
                guard voiceOverEnabled, old != nil, old != new, let title = scene.state?.shownScene.chapterTitle else { return }
                AccessibilityNotification.Announcement("Now in \(title)").post()
            }
            .onChange(of: model.showNowRequests) { _, _ in scene.backToPlaying() }
            .onChange(of: scene.holdDroppedRequest) { _, _ in
                // A held card left the lit sentence off screen: go to the sentence the usual way.
                guard let state = scene.state, state.follow.scrollsOnItsOwn(assistiveTechnologyRunning: voiceOverEnabled) else { return }
                scrollToLit(animated: true)
            }
            // The tables and figures of a PDF with a picture to show. Found off the main actor, and again when the item's
            // clips are saved; until then there are no cards and the scene is its text, as it always was (#4588).
            .task(id: clipsInput) { await findClips() }
            .task(id: podcastStartsInput) { await readPodcastStarts() }
            .onReceive(NotificationCenter.default.publisher(for: PDFClipStore.didSaveClipsNotification)
                .receive(on: DispatchQueue.main)) { notice in
                if notice.userInfo?[PDFClipStore.itemIdKey] as? String == input.itemID { clipsSaved &+= 1 }
            }
            .trackedFullScreenCover(item: $selectedClip) { clip in
                TimelineClipViewer(selection: clip)
            }
            .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
            .sensoryFeedback(.selection, trigger: jumps)
    }

    private func rebuild() {
        lastOffset = nil
        rebuilds &+= 1
        builtInput = input
        if let words = noteWords {
            rebuildNote(words)
            return
        }
        scene.reset(text: input.text, chapters: input.chapters)
        scene.setEndsWithFreeOpening(model.selectedItem.openingOnly == true)
        footnotes = FootnoteDisplayText(text: input.text)
        sourceIndex = PlaybackLivePassage.SourceIndex(model.selectedItem.timelineSource, footnotes: footnotes)
        sourceVersion &+= 1
        updateMargins()
        // A podcast's transcript is built once its starts are read, after the view appeared: it opens at the lit
        // sentence, without animation, in its own scroll view (#6800).
        if podcastKind != nil { Task { @MainActor in scrollToLit(animated: false) } }
    }

    /// A note's scene: its sentences as rows, no footnotes or structure, then lit at the clock's time when the note is
    /// the one playing. Built at its first row so it shows unlit (another item, or before the first worded sentence).
    private func rebuildNote(_ words: SpokenNoteNowPassage.Words) {
        noteFollow.offset = nil
        noteFollow.lastTickMs = nil
        noteFollow.pendingListenerMove = false
        noteMarginItems = []
        noteMarginPreviews = []
        scene.reset(text: words.text, chapters: [], sentenceStarts: words.sentenceStarts, isNote: true)
        footnotes = .none
        sourceIndex = PlaybackLivePassage.SourceIndex(TimelineSourceContent(text: words.text))
        sourceVersion &+= 1
        if let first = words.sentenceStarts.first { scene.move(offset: first, margins: []) }
        updateMargins()
        let time = noteMediaTimeMs
        followNote(to: time)
        updateNoteShowsLit()
    }

    private func updateNoteShowsLit() {
        guard noteWords != nil else { return }
        let lit = isNoteSessionItem && noteFollow.offset != nil
        if scene.showsLit != lit { scene.showsLit = lit }
    }

    /// Moves a note's lit row to the clock's media time. Playback going on feeds every row it passed, so a short sentence
    /// between two ticks is never read as a jump; a seek, a skip, a rewind or a tap is one move by the listener. No time,
    /// or a time before the first worded sentence, changes nothing: the last row stays lit.
    private func followNote(to time: Int?) {
        guard let words = noteWords else { return }
        let previousTick = noteFollow.lastTickMs
        noteFollow.lastTickMs = time
        guard let time, let offset = words.sourceOffset(mediaTimeMs: time), offset != noteFollow.offset else { return }
        let previous = noteFollow.offset
        noteFollow.offset = offset
        defer { updateNoteShowsLit() }
        if noteFollow.pendingListenerMove || previous == nil
            || !SpokenNoteNowPassage.Words.isContinuous(fromMs: previousTick, toMs: time) {
            noteFollow.pendingListenerMove = false
            scene.move(offset: offset, margins: [], byListenerControl: true)
            return
        }
        for crossed in words.rowsCrossed(fromOffset: previous, toOffset: offset) {
            scene.move(offset: crossed, margins: [])
        }
    }

    /// A tap on a note's sentence: play from its start. The next move of the lit row is the listener's own, so following
    /// starts again at the tapped row and Back to playing goes away.
    private func playNote(fromRow id: Int) {
        guard let words = noteWords, noteTapState == .seeks, let row = words.row(id: id), let startMs = row.startMs,
              !model.rejectNavigationOrSessionMutationWhileRecording("play_note_sentence") else { return }
        let moved = MainThreadOperationLabels.shared.scoped("spokenNote.nowJump") { () -> Bool in
            guard model.seekMedia(toMediaTimeMs: startMs) else { return false }
            if !model.snapshot.status.isPlaybackActive { model.resumePlayback() }
            return true
        }
        // Only a seek that happened makes the next move the listener's; a refused one must not later pull a reader back.
        guard moved else { return }
        if row.start == noteFollow.offset {
            scene.backToPlaying()
        } else {
            noteFollow.pendingListenerMove = true
        }
        if voiceOverEnabled { focusedSentence = id }
    }

    /// A tap on the strip beside a sentence, or its VoiceOver action (#5936): play from the sentence's start, keeping the
    /// play state as every other seek does. The scene is moved as the listener's own control before playback's next
    /// offset arrives, so even a jump one sentence ahead while playing turns following on and Back to playing goes.
    private func jump(toSentence start: Int) {
        if let podcastKind {
            let friend = scene.state?.shownScene.sentences.first { $0.start == start }?.diamonds.first { $0.origin == .shared }
            // The playing sentence plays again only for a friend's Margin on it (#6804).
            guard jumpPivot != nil, start != jumpPivot || friend != nil,
                  !model.rejectNavigationOrSessionMutationWhileRecording("play_from_sentence") else { return }
            // A recording can't seek by text (`seekText` refuses it): the sentence's time, a little early when the
            // times are spot-checked. It lights when the clock gets there, not before (#6800).
            guard let startMs = podcastStarts?.startMs(atCharacter: start) else { return }
            let target = PodcastTranscriptFollow.jumpStartMs(segmentStartMs: startMs, kind: podcastKind,
                                                             earliestSharedMs: friend?.mediaTimeMs)
            let moved = MainThreadOperationLabels.shared.scoped("now.podcastSentenceJump") { model.seekMedia(toMediaTimeMs: target) }
            // A refused seek changes nothing.
            guard moved else { return }
            if let friend { model.offerFriendMarginsAgain(friend.announcementIDs) }
            jumps &+= 1
            if voiceOverEnabled { focusedSentence = start }
            return
        }
        // A refused seek changes nothing: no haptic, no focus move, following as it was.
        guard NowSentenceJumpAction.perform(toSentence: start, pivot: jumpPivot, model: model, scene: scene, margins: margins)
        else { return }
        jumps &+= 1
        if voiceOverEnabled { focusedSentence = start }
    }

    private struct PodcastStartsInput: Equatable {
        let itemID: String
        let kind: PodcastTranscriptFollow.Kind?
        let textLength: Int
    }
    private var podcastStartsInput: PodcastStartsInput {
        PodcastStartsInput(itemID: model.selectedItem.id, kind: podcastKind, textLength: model.selectedItem.text.utf16.count)
    }

    /// Where a podcast transcript's segments start, for play-from and its Margins (#6800). Two integer lists cut out by
    /// SQLite off the main actor; nothing for an article, a note or an untimed block.
    private func readPodcastStarts() async {
        let store = model.store
        guard let podcastKind, podcastKind.follows, store != nil || podcastStartsSource != nil else {
            if podcastStarts != nil { podcastStarts = nil }
            // A transcript with times but no store to read them from (a test's model) is built as it is, unsplit.
            if podcastKind?.follows == true { startsWereRead(for: model.selectedItem.id) }
            return
        }
        let itemID = model.selectedItem.id
        let starts: PodcastTranscriptFollow.SegmentStarts?
        if let podcastStartsSource {
            starts = await podcastStartsSource(itemID)
        } else if let store {
            starts = (try? await StoreReader(store).read { try $0.transcriptSegmentStarts(itemId: itemID) }) ?? nil
        } else {
            starts = nil
        }
        guard !Task.isCancelled, model.selectedItem.id == itemID else { return }
        podcastStarts = starts
        // Character offsets, as the scene counts them: read once per load, not per draw.
        let chapters = PodcastTranscriptFollow.textChapters(
            mediaChapters: model.selectedItem.mediaChapters, starts: starts, textLength: model.selectedItem.text.count)
        if chapters != podcastChapters { podcastChapters = chapters }
        startsWereRead(for: itemID)
    }

    /// The transcript's starts and chapters are known: its scene is built now, once, or its Margins placed again.
    private func startsWereRead(for itemID: String) {
        podcastStartsReadFor = itemID
        if builtInput != input || scene.state == nil {
            rebuild()
        } else {
            updateMargins()
        }
    }

    private func updateMargins() {
        if let words = noteWords {
            // A note's Margins are rows after their sentences, placed by segment id; no diamonds (#4780).
            let items = words.marginItems(model.marginRows.map(\.interjection), itemId: input.itemID)
            let previews = items.map { item in
                model.marginRows.first { $0.interjection.id == item.marginId }.map { NowSceneMarginRow.previewText($0.interjection) } ?? ""
            }
            if items != noteMarginItems || previews != noteMarginPreviews {
                noteMarginItems = items
                noteMarginPreviews = previews
                noteMarginPreviewByID = Dictionary(zip(items.map(\.marginId), previews), uniquingKeysWith: { first, _ in first })
                marginRevision &+= 1
                scene.setNoteMargins(items)
            }
            return
        }
        let length = scene.state?.characterCount ?? 0
        if let podcastKind {
            // A podcast's Margins by their media time, once the words have times (#6800). Friends' are the ones the player
            // would offer when crossed (#6804): none while Margins are off for this listen.
            margins = podcastKind.follows ? podcastStarts.map { starts in
                let own = model.marginRows.compactMap {
                    PlaybackLivePassage.Margin(own: $0.interjection, itemID: input.itemID, starts: starts)
                }
                guard model.allowsAutomaticMargin(itemId: input.itemID) else { return own }
                // Stops too: one with no voice chosen is offered when crossed all the same, so it has its mark.
                let item = model.selectedItem
                let stops = StopCues.crossingPrompts(
                    layers: item.importedCommentaryLayers, recordsByLayerID: item.importedCommentaryInterjections,
                    durationMs: item.mediaDurationMs)
                var seen = Set<String>()
                return own + (model.importedCommentaryPrompts(includeAnnounced: true) + stops)
                    .filter { seen.insert($0.id).inserted }
                    .compactMap { PlaybackLivePassage.Margin(prompt: $0, itemID: input.itemID, starts: starts) }
            } ?? [] : []
            follow()
            return
        }
        // A written-over text's missing passages are not marked; a moved one at its new place (#5523).
        margins = model.selectedItem.drafts.placedForPositions(model.marginRows.map(\.interjection)).compactMap {
            PlaybackLivePassage.Margin(own: $0, itemID: input.itemID, textLength: length)
        } + model.sharedMarginRows.compactMap {
            PlaybackLivePassage.Margin(shared: $0.interjection, layer: $0.layer, itemID: input.itemID, textLength: length)
        }
        follow()
    }

    /// Moves the scene to where playback is. Called when the source offset changes, which is once per sentence.
    private func follow() {
        guard let offset = sourceOffset else {
            // A Margin or summary plays: the scene stays as it was. A change of Margins still needs the last offset.
            if let lastOffset { scene.move(offset: lastOffset, margins: margins); return }
            // A podcast's transcript was opened to read while its words aren't playing (paused after a relaunch, another
            // item, an untimed block): its scene is drawn only once moved, so it goes to where the episode is (#6800).
            if podcastKind != nil {
                let mediaTimeMs = model.snapshot.itemId == model.selectedItem.id ? model.playbackClock.position.mediaTimeMs : nil
                let opening = PodcastTranscriptFollow.openingOffset(playingOffset: nil, starts: podcastStarts, mediaTimeMs: mediaTimeMs)
                scene.move(offset: opening, margins: margins, byListenerControl: true)
            }
            return
        }
        lastOffset = offset
        // Playback going on moves the light only while playing. A move while paused or starting is the listener's (a seek,
        // Skim, Rewind), even one sentence on, and starts following again.
        scene.move(offset: offset, margins: margins, byListenerControl: model.snapshot.status != .playing)
    }

    /// The lit sentence about a third of the way down the visible area. Near the start of a scene the scroll view's own
    /// top edge stops it, so the header stays in sight. While a table's or figure's caption is read and what is read still
    /// fits under its card, the card is held at the top instead, with the caption directly under it (#4588).
    private func scrollToLit(animated: Bool) {
        guard let id = scene.state?.litSentenceID else { return }
        let target = scene.scrollTarget { [sourceIndex] in sourceIndex.fragments(for: $0) }
        let (scrollID, anchor): (Int, UnitPoint) = switch target {
        case .sentence: (id, Self.litAnchor)
        case .clip(let cardID): (cardID, .top)
        }
        // The item's last sentence: aim at the bottom of the cut edge, so it is seen as it is said (#7148).
        if scene.showsCutEdgeUnderLit {
            withMotion { proxy.scrollTo(NowFreeOpeningEnd.scrollID, anchor: .bottom) }
            return
        }
        if animated {
            withMotion { proxy.scrollTo(scrollID, anchor: anchor) }
        } else {
            proxy.scrollTo(scrollID, anchor: anchor)
        }
        // The rows are lazy, so a long scroll can stop short of its row (#7055).
        scene.checkLanding(voiceOver: voiceOverEnabled) { proxy.scrollTo(scrollID, anchor: anchor) }
    }

    /// Finds which of a PDF's tables and figures have a picture on this phone and where each stands in the text. The work
    /// is off the main actor: the anchors are pure CPU over the segment table and the folder is listed once (no clip file
    /// is opened). Nothing is found for an article, a page or a podcast, or a PDF imported before pictures were kept.
    private func findClips() async {
        let itemID = input.itemID
        let text = input.text
        guard let source = model.selectedItem.pdfClipSource, let store = model.pdfClipStore() else {
            scene.setClips(anchors: [], saved: [], source: .none)
            return
        }
        let found = await Task.detached(priority: .utility) {
            (anchors: PDFClipAnchors.make(text: text, source: source), available: store.available(forItem: itemID))
        }.value
        // The listener may have moved to another item, or the text may have been rebuilt, while this ran.
        guard !Task.isCancelled, input.itemID == itemID, input.text == text else { return }
        let saved = Set(found.anchors.map(\.floatId).filter { found.available.contains(floatId: $0) })
        scene.setClips(anchors: found.anchors, saved: saved,
                       source: TimelineClipSource(store: store, itemId: itemID, available: found.available))
        // Cards arriving in a scene that is following re-scroll to where the reading line now is, without animation.
        guard let state = scene.state, state.follow.scrollsOnItsOwn(assistiveTechnologyRunning: voiceOverEnabled) else { return }
        Task { @MainActor in scrollToLit(animated: false) }
    }

    /// Tapping a sentence opens the reader at the playing sentence, as it always has.
    private func openCurrentSentence() {
        guard let offset = sourceOffset ?? lastOffset else { return }
        openReader(offset)
    }
}

extension View {
    /// Tells the scene what its page's scroll view shows: the sentences on screen, the height they show in and whether
    /// the page is moving (#4453, #7055). For the scroll view that holds the scene.
    func reportsPage(to scene: NowSceneController) -> some View {
        onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.1) { scene.sentencesOnScreen($0) }
            // The container is the part inside the insets, which is where the rows' places are measured from.
            .onScrollGeometryChange(for: Double.self) { Double($0.containerSize.height) } action: { _, height in
                scene.pageHeight = height
            }
            .onScrollPhaseChange { _, phase in scene.pageIsMoving = phase != .idle }
            .onDisappear { scene.pageWentAway() }
    }
}

/// The scene's rows. Equatable on what changes what is drawn (the scene's revision, the lit sentence, the source's
/// fragments), so a playback tick that changes none of them draws nothing, however long the scene is.
private struct NowSceneList: View, Equatable {
    /// The scene's sentences with a card before the sentence that holds each caption (`PlaybackNowSceneState.shownItems`).
    let items: [PlaybackLivePassage.SceneItem]
    let revision: Int
    let lit: Int?
    /// The lit sentence's id (`lit` is its index among the sentences; the items hold cards between them).
    let litID: Int?
    let sourceVersion: Int
    let sourceIndex: PlaybackLivePassage.SourceIndex
    let endLine: PlaybackNowSceneState.EndLine
    let cards: NowClipCards
    let clipsVersion: Int
    let visibleHeight: Double
    let focus: AccessibilityFocusState<Int?>.Binding
    let openReader: () -> Void
    let openClip: (TimelineClipSelection) -> Void
    /// The playing sentence's start, for each row's mark (#5936); nil shows no marks.
    let jumpPivot: Int?
    let jump: (Int) -> Void
    /// A podcast's lit row holding a friend's mark plays again from before that Margin (#6804).
    let replaysFriends: Bool
    /// A spoken note's scene (#4780); nil for an article or PDF.
    let note: Note?
    /// `note`'s drawing key, kept apart so `==` reads only Sendable values.
    let noteDrawKey: Note.DrawKey?
    /// Hears where the lit sentence's row is on the page, and nil from a row that is no longer lit (#7055).
    let rowPlace: (NowSceneLanding.Row?, Int) -> Void

    /// What a note's scene adds: whether the playing row is lit, what a tap on a row does, and its Margin rows.
    struct Note {
        let showsLit: Bool
        let tapState: SpokenNoteNowPassage.RowTap
        /// The rows that have audio to play from.
        let tappableIds: Set<Int>
        /// The note's words' revision: `tappableIds` changes only with it.
        let revision: Int
        /// Moves when the Margin rows or any of their previews change.
        let marginRevision: Int
        /// Each Margin row's preview text, by Margin id.
        let marginPreviews: [String: String]
        let playFrom: (Int) -> Void
        let openMargin: (String) -> Void

        /// What changes how the rows are drawn; the closures never do.
        struct DrawKey: Equatable, Sendable {
            let showsLit: Bool
            let tapState: SpokenNoteNowPassage.RowTap
            let revision: Int
            let marginRevision: Int
        }
        var drawKey: DrawKey { DrawKey(showsLit: showsLit, tapState: tapState, revision: revision, marginRevision: marginRevision) }
    }

    // The cards' version and the text area's height are what change a card; a tick changes neither, so it draws nothing.
    nonisolated static func == (lhs: NowSceneList, rhs: NowSceneList) -> Bool {
        lhs.revision == rhs.revision && lhs.lit == rhs.lit && lhs.sourceVersion == rhs.sourceVersion
            && lhs.clipsVersion == rhs.clipsVersion && lhs.visibleHeight == rhs.visibleHeight
            && lhs.noteDrawKey == rhs.noteDrawKey && lhs.jumpPivot == rhs.jumpPivot && lhs.replaysFriends == rhs.replaysFriends
    }

    private var hint: String {
        guard let note else { return "Open the full source at the current sentence" }
        switch note.tapState {
        case .seeks: return "Plays from this sentence."
        case .inertFinished: return "Play the note again to jump to a sentence."
        case .inert: return ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    switch item {
                    case .sentence(let sentence):
                        Group {
                            if let note {
                                let tappable = note.tapState == .seeks && note.tappableIds.contains(sentence.id)
                                NowSceneRow(
                                    sentence: sentence, fragments: sourceIndex.fragments(for: sentence),
                                    isLit: note.showsLit && sentence.id == litID, focus: focus,
                                    isTappable: tappable, hint: tappable || note.tapState == .inertFinished ? hint : "",
                                    onTap: { id in if tappable { note.playFrom(id) } }
                                )
                            } else {
                                NowSceneRow(
                                    sentence: sentence, fragments: sourceIndex.fragments(for: sentence), isLit: sentence.id == litID,
                                    focus: focus, isTappable: true, hint: hint, onTap: { _ in openReader() },
                                    jump: sentence.id != litID
                                        ? NowSceneJump.direction(rowStart: sentence.start, playingSentenceStart: jumpPivot)
                                        : replaysFriends && jumpPivot != nil && sentence.diamonds.contains { $0.origin == .shared }
                                            ? .behind : nil,
                                    onJump: jump
                                )
                            }
                        }
                        // Only the lit row reads its place, so the others report nothing as the page scrolls.
                        .onGeometryChange(for: NowSceneLanding.Row?.self) { [isLit = sentence.id == litID] proxy in
                            guard isLit else { return nil }
                            let frame = proxy.frame(in: .scrollView(axis: .vertical))
                            return NowSceneLanding.Row(top: Double(frame.minY.rounded()), bottom: Double(frame.maxY.rounded()))
                        } action: { rowPlace($0, sentence.id) }
                    case .clip(_, let id):
                        if let anchor = cards.anchor(forCard: id) {
                            NowClipCard(anchor: anchor, cards: cards, open: openClip)
                        }
                    case .margin(let margin, _):
                        if let preview = note?.marginPreviews[margin.marginId] {
                            NowSceneMarginRow(item: margin, preview: preview, open: { note?.openMargin(margin.marginId) })
                        }
                    }
                }
            }
            .scrollTargetLayout()
            if endLine.isFreeOpening {
                NowFreeOpeningEnd(heading: endLine.heading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(endLine.heading).font(.footnote.weight(.semibold))
                    if let next = endLine.next { Text("Next: \(next)").font(.footnote) }
                }
                .foregroundStyle(AppColors.watchSecondary)
                .padding(.horizontal, 28)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("playback.now.passage.end")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.passage")
    }
}

#if DEBUG
/// How many row bodies have run, and which sentences have had one, so an app-hosted test can show a long scene
/// realizes only the rows near the screen (distinct sentences: a redraw of the same row is not a new row) and a tick
/// that keeps the same sentence draws none (body count) (#4453).
@MainActor
enum NowSceneRowCounter {
    private(set) static var bodies = 0
    private(set) static var sentences: Set<Int> = []
    static func count(sentence: Int) -> Int {
        bodies += 1
        sentences.insert(sentence)
        return bodies
    }
    static func reset() { sentences = [] }
}
#endif

/// Internal, not private, so an app-hosted test can show its frame never changes with its marks (#6804).
struct NowSceneRow: View {
    let sentence: PlaybackLivePassage.Sentence
    let fragments: [PlaybackLivePassage.Fragment]
    let isLit: Bool
    let focus: AccessibilityFocusState<Int?>.Binding
    /// False for a note's row that does nothing on a tap: it keeps its look but is not a button (#4780).
    let isTappable: Bool
    let hint: String
    /// Called with the sentence's id: an article opens the reader, a note plays from the sentence.
    let onTap: (Int) -> Void
    /// Which way a jump to this sentence moves playback (#5936); nil draws no mark and the strip does nothing.
    var jump: NowSceneJump.Direction? = nil
    var onJump: (Int) -> Void = { _ in }
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorSchemeContrast) private var contrast
    /// The mark's size, at most 16 pt so it always fits the 18 pt gutter.
    @ScaledMetric(relativeTo: .caption) private var markSize: CGFloat = 11
    /// The body text's line height, scaled with Dynamic Type: the diamonds and the mark are centred in it, below the
    /// text's own padding, so they sit on the sentence's first line at every size (#5936).
    @ScaledMetric(relativeTo: .body) private var firstLineHeight: CGFloat = 22
    /// The diamonds' size: a caption glyph's, scaled with Dynamic Type, capped at 16 pt so it stays in the 18 pt gutter.
    @ScaledMetric(relativeTo: .caption) private var diamondSize: CGFloat = 12
    /// The height a gutter glyph is laid in (the mark's frame), for centring both on the first line.
    @ScaledMetric(relativeTo: .caption) private var glyphHeight: CGFloat = 13
    private var gutterGlyphHeight: CGFloat { min(glyphHeight, 17) }
    /// The strip is held down: the mark shows at full strength.
    @State private var stripPressed = false
    /// Full strength under Increase Contrast or while pressed; otherwise 60%, which is 3.4:1 on the listening surface,
    /// above the 3:1 a control's glyph needs (#5936 Design).
    private var markIsStrong: Bool { contrast == .increased || stripPressed }

    private var gutterMarks: some View {
        VStack(spacing: 5) {
            if sentence.diamonds.isEmpty, let jump {
                // A row with Margins shows only its diamonds; its strip still plays from it (#5936).
                Image(systemName: NowSceneJump.symbol(jump))
                    .font(.system(size: min(markSize, 16), weight: .semibold))
                    .foregroundStyle(AppColors.watchSecondary.opacity(markIsStrong ? 1 : 0.6))
                    .frame(height: gutterGlyphHeight)
                    .accessibilityHidden(true)
            }
            ForEach(sentence.diamonds) { diamond in
                Image(systemName: diamond.origin == .own ? "diamond.fill" : "diamond")
                    // Capped like the mark: at AX5 a caption diamond grew to about 48 pt, out of the gutter and over
                    // the lit sentence's bar (#5936 before captures).
                    .font(.system(size: min(diamondSize, 16), weight: .semibold))
                    // Friends are plum, the app's friends colour, filled against hollow so neither depends on colour.
                    .foregroundStyle(diamond.origin == .own ? AppColors.listeningAccent
                                     : Color.playbackSegment(PlaybackSegmentPalette.friendGlyph))
                    .accessibilityLabel(diamond.spokenLabel)
                    .accessibilityIdentifier("playback.now.passage.margin.\(diamond.id)")
                    .motionTransition(.opacity)
            }
        }
        .frame(width: 18)
        .motionAnimation(.easeIn(duration: 0.3), value: sentence.diamonds.map(\.id))
    }

    var body: some View {
        #if DEBUG
        let _ = NowSceneRowCounter.count(sentence: sentence.id)
        #endif
        HStack(alignment: .top, spacing: 10) {
            // The gutter never sizes the row (#6478, #6804): a mark arriving must not push the strips under a finger. The
            // marks are drawn over a frame with no height of its own.
            Color.clear
                .frame(width: 18, height: 0)
                .overlay(alignment: .top) { gutterMarks.fixedSize() }
                .padding(.top, 10 + max(0, (firstLineHeight - gutterGlyphHeight) / 2))
                .allowsHitTesting(false)
            Button { onTap(sentence.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(fragments) { fragment in
                        if let label = fragment.label {
                            Text(label).font(.caption.weight(.semibold))
                        }
                        Text(fragment.text)
                            .font(fragment.role == .table ? .body.monospaced() : .body)
                            .fontWeight(fragment.role == .heading || fragment.role == .title ? .semibold : .regular)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .foregroundStyle(isLit ? Color.white : AppColors.watchSecondary)
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(isLit ? AppColors.listeningAccent.opacity(0.18) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .leading) {
                    if isLit {
                        Capsule().fill(AppColors.listeningAccent).frame(width: 3).padding(.vertical, 5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fragments.map(\.text).joined())
            .accessibilityHint(hint)
            .accessibilityValue(isLit ? "Current sentence" : "")
            .accessibilityAddTraits(isLit ? .isSelected : [])
            .accessibilityRemoveTraits(isTappable ? [] : .isButton)
            .accessibilityFocused(focus, equals: sentence.id)
            .accessibilityIdentifier("playback.now.passage.sentence.\(sentence.id)")
            .accessibilityActions {
                if let jump {
                    Button(NowSceneJump.actionName(jump)) { onJump(sentence.id) }
                }
            }
        }
        // Behind the row, so the strip is the row's full height; the gutter above it lets taps through.
        .background(alignment: .leading) {
            if let jump { jumpStrip(jump) }
        }
    }

    /// The strip that plays from this sentence (#5936): the gutter, the spacing after it and the page margin to its left,
    /// the row's full height (rows are at least 44 pt), ending where the sentence's own button begins, so the two never
    /// overlap. Hidden from VoiceOver, which has the row's action instead.
    private func jumpStrip(_ jump: NowSceneJump.Direction) -> some View {
        // The page margin (22 compact, 36 regular) less 6 pt kept clear of the screen edge.
        let reach: CGFloat = horizontalSizeClass == .regular ? 30 : 16
        return Button { onJump(sentence.id) } label: {
            Color.clear
                .frame(width: 18 + 10 + reach)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(NowSceneJumpStripStyle(pressed: $stripPressed))
        .padding(.leading, -reach)
        .accessibilityHidden(true)
        .accessibilityShowsLargeContentViewer {
            Label("Play from here", systemImage: NowSceneJump.symbol(jump))
        }
        .accessibilityIdentifier("playback.now.passage.jump.\(sentence.id)")
    }
}

/// The strip draws nothing of its own; while it is pressed the row's mark goes to full strength, as the Design asks, so
/// the finger sees the target.
private struct NowSceneJumpStripStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, isPressed in pressed = isPressed }
    }
}

/// One of the listener's Margins on a spoken note, as a one-line row after the sentence it sits on (#4780): the Recent
/// Margins row's look, indented under the text, never lit and never a place following scrolls to. A tap opens it.
private struct NowSceneMarginRow: View {
    let item: SpokenNoteNowPassage.MarginItem
    let preview: String
    let open: () -> Void

    static func previewText(_ note: Interjection) -> String {
        PlaybackMarginPreview.text(displayText: note.displayText, cleanedTranscript: note.cleanedTranscript,
                                   transcript: note.transcript, transcriptionStatus: note.transcriptionStatus,
                                   captureKind: note.captureKind)
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your Margin").font(.caption).foregroundStyle(AppColors.watchSecondary)
                Text(preview).font(.body).foregroundStyle(Color.white).lineLimit(1)
            }
            .padding(.leading, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) { Rectangle().fill(AppColors.captureBackground).frame(width: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Under the text, not the gutter: the gutter (18) and the spacing after it (10).
        .padding(.leading, PlaybackLivePassage.ClipCardLayout.leadingInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your Margin: \(preview)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("playback.now.passage.margin.\(item.key)")
    }
}

/// The band along the bottom of the Now pane that holds Back to playing while the passage is scrolled away (#5457). It
/// is a bottom inset of the scroll view, not an overlay: the page's content ends at its top edge, so every Recent Margins
/// row, star and sentence scrolls clear of the button.
/// It shows only for this item's own scene: an article, or a spoken note with its words lit, while this item plays.
struct NowBackToPlayingBand: View {
    @ObservedObject var scene: NowSceneController
    let isText: Bool
    let isNoteWords: Bool
    let isThisItem: Bool
    /// In landscape the band's margins are halved, so at accessibility text sizes the page above it keeps a tap
    /// target's height on the smallest phone.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var shows: Bool { Self.shows(scene: scene, isText: isText, isNoteWords: isNoteWords, isThisItem: isThisItem) }

    /// Whether the band holds Back to playing. The Next Margin pill steps aside while it does (#5658).
    @MainActor
    static func shows(scene: NowSceneController, isText: Bool, isNoteWords: Bool, isThisItem: Bool) -> Bool {
        guard isThisItem, isText || (isNoteWords && scene.showsLit), let state = scene.state else { return false }
        return state.offersBackToPlaying && state.playingSentenceID != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if shows {
                NowBackToPlayingButton(scene: scene)
                    .padding(.vertical, verticalSizeClass == .compact ? 4 : 8)
                    .frame(maxWidth: .infinity)
                    // Opaque, in the screen's colour, so no text shows through behind the glass.
                    .background(AppColors.listeningBackground)
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motionAnimation(.smooth(duration: 0.2), value: shows)
    }
}

/// The button that brings the playing sentence back after the listener has read elsewhere (#4453). A control, not
/// content, so it takes the system's glass. It sits in `NowBackToPlayingBand`, above the dock.
struct NowBackToPlayingButton: View {
    @ObservedObject var scene: NowSceneController
    /// Compact in landscape: the "Now in:" line is dropped so the scroll view keeps its room. VoiceOver still says it.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        if let state = scene.state, state.offersBackToPlaying, state.playingSentenceID != nil {
            let title = state.nowInTitle
            // In landscape the page above the button is short: past this text size the button would leave less than a
            // tap target of it on the smallest phone. Holding the button shows its words at the full size.
            let largestText: DynamicTypeSize = verticalSizeClass == .compact ? .accessibility3 : .accessibility5
            Button {
                scene.backToPlaying()
            } label: {
                VStack(spacing: 2) {
                    Label("Back to playing", systemImage: scene.playingIsAbove ? "arrow.up" : "arrow.down")
                        .font(.subheadline.weight(.semibold))
                    if let title, verticalSizeClass != .compact {
                        Text("Now in: \(title)").font(.caption).lineLimit(2).multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
            }
            .buttonStyle(.glass)
            .dynamicTypeSize(...largestText)
            .accessibilityShowsLargeContentViewer {
                Label("Back to playing", systemImage: scene.playingIsAbove ? "arrow.up" : "arrow.down")
            }
            .accessibilityLabel(title.map { "Back to the playing sentence, now in \($0)" } ?? "Back to the playing sentence")
            .accessibilityHint("Scrolls to the sentence being read. Playback doesn't change.")
            .accessibilityIdentifier("playback.now.passage.back")
        }
    }
}
