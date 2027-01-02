import Combine
import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct PlaybackScrubState: Equatable {
    private(set) var draftValue = 0.0
    private(set) var isEditing = false
    private var hasPendingValue = false

    mutating func begin(at canonicalValue: Double, range: ClosedRange<Double>) {
        guard !isEditing else { return }
        if !hasPendingValue { draftValue = Self.clamped(canonicalValue, to: range) }
        isEditing = true
    }

    mutating func updateFromGesture(_ value: Double, range: ClosedRange<Double>) {
        // Binding writes may arrive both before begin and after finish. Only
        // editing callbacks own the gesture; a late write must never freeze
        // subsequent canonical playback ticks.
        hasPendingValue = true
        draftValue = Self.clamped(value, to: range)
    }

    mutating func finish() {
        isEditing = false
        hasPendingValue = false
    }

    func displayedValue(canonicalValue: Double, range: ClosedRange<Double>) -> Double {
        Self.clamped(isEditing ? draftValue : canonicalValue, to: range)
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        max(range.lowerBound, min(value, range.upperBound))
    }
}

struct PlaybackScreen: View {
    @EnvironmentObject private var model: Gate1AppModel
    /// The chapter row's Next in queue follows the queue (#3914).
    @ObservedObject private var playQueue = PlayQueueState.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.firstRunGuide) private var firstRunGuide
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.playbackOpeningWindow) private var openingWindow
    @Environment(\.playbackSplitProbe) private var splitProbe
    @State private var selectedPane: PlaybackPane = .now
    /// A quote link's card and the stretch it is listening to (#6505), read for the bar's link notes and band.
    @State private var quoteLinkCard: QuoteLinkArrival.Card?
    @State private var quoteLinkHearing: QuoteLinkArrival.Hearing?
    @State private var timelineDock = TimelineEditingDock()
    /// The room this item keeps for a friend's card at the top of Now (#7112): the item decides, never the card.
    @State private var cardRoom = NowCardRoom()
    /// The countdown card that room is measured from, chosen when the item loads.
    @State private var roomCard: PinnedMarginCard?
    /// The room an open countdown card would take, from the hidden copy: whether a row of the page fits under it.
    @State private var openCardRoom: CGFloat = 0
    /// The room a folded one takes, the page's where no row fits under an open one.
    @State private var foldedCardRoom: CGFloat = 0
    /// The card drawn in the slot, its gaps included; 0 with none. Taller than the room, it is drawn over the page.
    @State private var slotCardHeight: CGFloat = 0
    /// The card floating above Next Margin's place now, and the tallest this item has shown: the page's end keeps that.
    @State private var floatingCardHeight: CGFloat = 0
    @State private var pageEndCardRoom: CGFloat = 0
    /// The feedback tag came while a card too tall to stand above its place was up, so it stays over that card's headline.
    @State private var tagCameUnderTallCard = false
    /// The tag stood under the card in the slot: after it goes, that card stays as it was until its stage changes.
    @State private var cardKeepsTagRoom = false
    /// What stands at the bottom of the Now page itself: Back to playing's band, or the week's Keep and Next.
    @State private var nowBottomBandHeight: CGFloat = 0
    @StateObject private var followOffer = ArrivalFollowOffer()
    /// Where each pill's hidden measuring copy starts in the pane's space (`roomAbovePill`, #5490 Design ruling, eighth
    /// amendment): never read from the drawn pill.
    @State private var pillTops = PillTops()
    /// The pill a friend's card counts its room for, chosen when the card arrives or changes stage and held
    /// until it leaves or changes stage again (eighth amendment, rule 3), with the card it was chosen for.
    @State private var countedPill: (card: PinnedMarginCard.Phase, pill: PlayerSplitLayout.CountedPill)?
    /// Where the pinned slot starts in the same space (`roomAbovePill`). The pane's top inset is a safe-area inset,
    /// so the space's origin is the pane's top, 10 pt above the slot on its side (Test Desk app tests on edcb358: a card
    /// ended 1.5 pt under Next Margin because the room was counted from the pane's top).
    @State private var pinnedSlotTop: CGFloat = 0
    /// The height the panes, the cards over them and the dock share under the navigation bar (#5483).
    @State private var paneAreaHeight: CGFloat = 0
    /// The upright dock as drawn, the pane switch included: what it takes of `paneAreaHeight` (#5707).
    @State private var dockHeight: CGFloat = 0
    /// The window around the screen, measured: whether the player splits on a phone held on its side (#5490).
    @State private var splitWindow = PlaybackSplitWindow.unknown
    /// The window the split is decided from: the host's, known in the first frame (#6098), else the measured one.
    private var layoutWindow: PlaybackSplitWindow { openingWindow.isMeasured ? openingWindow : splitWindow }

    private func windowMeasured(_ window: PlaybackSplitWindow) {
        splitWindow = window
        #if DEBUG
        PlayerSplitRoomProbe.tallestScreen = max(PlayerSplitRoomProbe.tallestScreen, window.height)
        #endif
    }
    /// The split's controls column as drawn, the height of its rows, and of the guided-start line at its top: the room the
    /// title has above the rows (#5490).
    @State private var splitColumnHeight: CGFloat = 0
    /// The rows the column's scroll holds, the pill's lane included; decisions read `splitDockHeight`.
    @State private var splitRowsHeight: CGFloat = 0
    @State private var splitEyebrowHeight: CGFloat = 0
    @State private var splitBackRowHeight: CGFloat = 0
    @State private var splitSwitchRowHeight: CGFloat = 0
    /// Where the Now page's visible part begins, in the window (#6772): below every bar pinned over its top, which the
    /// page scrolls under. The header's title line is cut by that edge.
    @State private var nowPageVisibleTop: CGFloat = 0
    /// The column's dock rows alone, without the Next Margin pill's lane above them (#5623), so no input to the column's
    /// plan depends on whether the lane shows.
    @State private var splitDockHeight: CGFloat = 0
    /// Now's own row in the split (speed, Export, "Mark complete"), measured from a copy that is never drawn, so its
    /// height and whether it fits the column's width are known whether it is folded or not (#5623).
    @State private var splitNowRowSize: CGSize = .zero
    /// What the column draws, in one order of giving way (`PlayerSplitColumnPlan`, #5623); nil while a new key (a turn, a
    /// pane, a text size, a title) waits for the column's heights, when the pane draws `PlayerSplitColumnPlan.measuring`.
    @State private var columnSettler = PlayerSplitColumnPlan.Settler()
    @State private var heldColumnPlan: PlayerSplitColumnPlan?
    /// False for the turn a new key waits for its heights. As the Design says for that turn, the plan is nil: Now's row
    /// is drawn unfolded to be measured, and no title, show line or pill is drawn (audit on 342df1f: a kept title drew an
    /// earlier item's title state over a new one).
    @State private var columnPlanSettled = false
    /// One settle waits for the next turn of the main loop at a time: a key change and an inputs change in one update
    /// queue one settle, not two that read the same layout (`Hold.settle`'s `pass`, audit on 342df1f).
    @State private var columnSettleQueued = false
    /// Bumped to ask for a settle after the next layout pass: the column's probe changes width with it, so its geometry
    /// action runs once that layout pass is delivered, and only that action moves the settler's layout pass (audit on
    /// 81b9ff5: a pass counted per settle let a re-settle that ran before any new layout confirm stale heights).
    @State private var columnLayoutProbe = 0
    /// A probe request waits for its layout pass. The width is 0 or 1 pt, so a second bump before that pass would put it
    /// back and the pass would never be delivered (review on 9017661): one request at a time.
    @State private var columnLayoutProbePending = false
    /// Ties the full and compact docks' back, play and forward together, so the transport moves between them (#5803).
    @Namespace private var transportNamespace
    @State private var splitTitleHeights = PlayerSplitColumnTitleHeights()
    @State private var selectedInterjection: Interjection?
    @State private var mediaScrubState = PlaybackScrubState()
    @State private var textScrubState = PlaybackScrubState()
    @State private var isSleepTimerPresented = false
    @State private var isFindInTextPresented = false
    @State private var sourceTextTarget: PlaybackTextReaderTarget?
    @State private var isPlaybackOptionsPresented = false
    /// The "Reading voice" row, loaded by the options column, which is always there (`ListeningOptionsVoiceRow`).
    @State private var readingVoiceRow: PublisherAudioAttribution.VoiceRow?
    @State private var pendingOptionsDestination: OptionsDestination?
    /// Settings › About › Labs: "Find the good parts with your AI" (#5475).
    @AppStorage(GoodPartsLabs.defaultsKey) private var goodPartsLabsOn = false
    @Environment(\.openURL) private var openURL

    private enum OptionsDestination { case item, timeline, margins, sourceText, findGoodParts }
    @State private var timelinePull = TimelinePullHolder()
    @State private var playbackTick = 0 // bumped by each progress tick, so this screen follows the clock (#2074)
    @StateObject private var nowScene: NowSceneController

    /// `nowScene` lets a layout test mount the real screen with a scene it can scroll away (#5457). The app passes nothing.
    /// `podcastTranscriptOpen` lets a test mount it with a podcast's transcript open (#6800).
    init(nowScene: @autoclosure @escaping () -> NowSceneController = NowSceneController(), podcastTranscriptOpen: Bool = false) {
        _nowScene = StateObject(wrappedValue: nowScene())
        _podcastTranscriptOpen = State(initialValue: podcastTranscriptOpen)
    }

    /// A spoken note's own words for Now, read off the main actor (#4780).
    @StateObject private var noteTranscript = SpokenNoteNowTranscript()
    /// The note's own screen, opened from the no-words card or the part-missing line.
    @State private var openedNote: SpokenNoteOpening?
    @State private var firstMarginPromptAnnounced = false // said once per showing (#5036)
    /// A podcast's transcript open on Now (#6800), for this visit: Done, another item or another pane closes it.
    @State private var podcastTranscriptOpen = false
    /// The line-up's reports, for the Transcript card's words (#6800).
    @ObservedObject private var podcastTranscriptFollow = PodcastTranscriptFollowStore.shared

    /// Back to the Library while playback goes on. The Library label lower down stays; this one is where a listener
    /// looks first: the top-left corner on every tab (#5329).
    private func libraryExitButton() -> some View {
        Button(action: model.openLibrary) {
            // The Library's own glyph, not a back chevron (#6166): this has always opened the Library (`openLibrary`),
            // and the row under play that drew a second Library button is gone, so the owner asked for one, here.
            Image(systemName: "books.vertical").font(.body.weight(.semibold)).minimumTapTarget()
        }
        // On the always-dark plate the default tint is too dark in light mode (#3733); the tint is set on the button, never a container.
        .tint(AppColors.listeningAccent)
        // "Library" now that it is the only Library button on screen (#5036 named it "Back to Library" while there were two).
        .accessibilityLabel("Library")
        .accessibilityHint("Leaves this screen. Playback keeps going.")
        .accessibilityIdentifier(PlaybackLeadingControl.libraryExitIdentifier)
    }

    /// The selected item is a spoken note (#4780). A note whose reference can't be read keeps the audio layout.
    private var isSpokenNote: Bool { selectedNoteId != nil }
    private var selectedNoteId: String? { SpokenNoteItem.noteId(fromReference: model.selectedItem.externalReference) }
    /// The loaded words, only when they are the selected note's: a change of item never shows the last note's for a pass.
    private var noteIsLoaded: Bool { selectedNoteId != nil && noteTranscript.noteId == selectedNoteId }

    /// Which layout Now draws: a choice tested on the host (`SpokenNoteNowPassage.NowLayout.choose`).
    private var nowLayout: SpokenNoteNowPassage.NowLayout {
        SpokenNoteNowPassage.NowLayout.choose(
            isNativeAudio: model.selectedItem.isNativeAudio, isSpokenNote: isSpokenNote,
            availability: noteIsLoaded ? noteTranscript.availability : .loading)
    }

    /// The podcast's transcript fills Now (#6800).
    private var showsPodcastTranscript: Bool { podcastTranscriptOpen && nowLayout == .audio }

    /// The pane switch's selection. A tap on Now while the podcast's transcript fills it closes it, as Done does (#6826).
    private var paneSelection: Binding<PlaybackPane> {
        Binding(
            get: { selectedPane },
            set: { pane in
                if pane == .now, selectedPane == .now { podcastTranscriptOpen = false }
                selectedPane = pane
            })
    }

    /// The Transcript card on a podcast's Now (#6800): its room is there for every episode, from the first draw.
    private var podcastTranscriptCard: some View {
        PodcastTranscriptCard(
            state: model.podcastTranscriptState(follow: podcastTranscriptFollow),
            sentence: model.podcastSpokenSentence,
            open: {
                podcastTranscriptOpen = true
                // One tap from the card asks for Speech Recognition when it was never asked (#6800 desk): the card says
                // why, and the system's own prompt is the answer. Refused before, the top row's Allow opens Settings.
                if model.podcastTranscriptState(follow: podcastTranscriptFollow) == .needsSpeechRecognition(fixable: true),
                   SpeechRecognitionAccess.state == .notDetermined {
                    model.fixPodcastTranscript(.allowSpeechRecognition)
                }
            })
    }

    /// The open transcript's top row, pinned above the page (#6800): its status and fix, and Done.
    private var podcastTranscriptTopRow: some View {
        PodcastTranscriptTopRow(
            state: model.podcastTranscriptState(follow: podcastTranscriptFollow),
            fix: { model.fixPodcastTranscript($0) },
            done: { podcastTranscriptOpen = false })
            .padding(.horizontal, horizontalSizeClass == .regular ? 36 : 22)
            .padding(.vertical, 6)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(AppColors.listeningBackground)
    }

    /// The open transcript's scroll view, new for each item and each open, so it starts at its own top and its passage
    /// scrolls it to the lit sentence once its scene is built (#6800).
    private var podcastTranscriptScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Self.nowStackSpacing) {
                    PodcastTranscriptScrollingStatus(
                        state: model.podcastTranscriptState(follow: podcastTranscriptFollow),
                        fix: { model.fixPodcastTranscript($0) })
                    podcastTranscriptPane(proxy: proxy)
                }
                .padding(.horizontal, horizontalSizeClass == .regular ? 36 : 22)
                .padding(.vertical, 18)
                .padding(.bottom, CGFloat(NextMarginPillClearance.pageEnd(dockHidden: timelineDock.hidesDock, onNow: true)) + pageEndCardRoom)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollBounceBehavior(.always)
            .closesMarkStripOnScroll()
            .accessibilityIdentifier("playback.now.transcriptScroll")
        }
        .id("podcast-transcript-\(model.selectedItem.id)")
    }

    /// The transcript on Now (#6800): the words, lit and followed once they have times; its top row is pinned above.
    @ViewBuilder
    private func podcastTranscriptPane(proxy: ScrollViewProxy) -> some View {
        PlaybackLivePassageView(scene: nowScene, proxy: proxy, openReader: { _ in },
                                podcastKind: model.selectedItem.transcriptKind)
    }

    private func reloadNoteWords() {
        guard isSpokenNote else { return }
        // The rows' times are on the clock of the file playing, which differs under Shorter pauses (#4779).
        let playing = model.snapshot.itemId == model.selectedItem.id ? model.openSessionMediaURL : nil
        noteTranscript.load(externalReference: model.selectedItem.externalReference, playingMediaURL: playing) {
            try model.applicationSupportDirectory()
        }
    }

    private func openNoteScreen() {
        guard let noteId = SpokenNoteItem.noteId(fromReference: model.selectedItem.externalReference) else { return }
        openedNote = SpokenNoteOpening(noteId: noteId, title: model.selectedItem.title, createdAt: nil)
    }

    @ViewBuilder
    private var guidedCoach: some View {
        if model.shouldShowGuidedOnboardingCoach {
            GuidedOnboardingPlaybackCard {
                openTimeline()
            }
        }
    }

    /// A note with no words yet: says so, and offers the note's own screen, where words are written down and a failed
    /// take has Try again (#4780). Now itself never starts a transcription.
    private var noteNoWordsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No words for this note yet").font(.headline).foregroundStyle(.white)
            Text("Spoken Margins writes a note's words down on this device after you record it. Open the note to write them down, or to try again if it didn't work.")
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open the note", action: openNoteScreen)
                .buttonStyle(.bordered)
                .tint(AppColors.listeningAccent)
                .accessibilityIdentifier("playback.now.note.open")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The Now screen's own always-dark plate, the one the mixed audio card draws and the colour audit measures: the
        // light-mode panel would put white words on a pale card here (#3733).
        .background(AppColors.watchControl.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.note.noWords")
    }

    /// Some takes have words and some don't (#4780).
    private var notePartialWordsLine: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Part of this note has no words yet.")
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
            Button("Open the note", action: openNoteScreen)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(AppColors.listeningAccent)
                .accessibilityIdentifier("playback.now.note.open")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.note.partialWords")
    }

    /// The first-Margin prompt is on screen: it is due and the Now pane, the only one that draws it, is showing (#5036).
    private var firstMarginPromptIsInView: Bool {
        model.isFirstMarginPromptShowing && selectedPane == .now
    }

    /// Where the prompt goes for this layout: in the page for audio, pinned above it for text (#5694).
    private var firstMarginPromptPlacement: FirstMarginPromptPlacement {
        FirstMarginPromptPlacement.choose(for: nowLayout)
    }

    /// For audio the prompt sits under what is playing, before the tour coach (#5602), not at the top of the stack.
    @ViewBuilder
    private var firstMarginPrompt: some View {
        if model.isFirstMarginPromptShowing, firstMarginPromptPlacement == .inPage { FirstMarginPromptCard() }
    }

    /// For text the prompt floats above Next Margin's place (#7112): reading follow scrolls the page to the playing
    /// sentence, and a card inside the page was carried out of view within a second of appearing (#5694).
    ///
    /// Held to `pinnedFirstMarginPromptCap` and drawn no larger than `FirstMarginPromptCardBody.largestPinnedTypeSize`
    /// (#6368): at accessibility5 it had neither, took about a third of the screen, cut off its own words and left a
    /// sliver of the article. Its words now fit whole in two lines; should they not, they scroll inside the cap.
    @ViewBuilder
    private var floatingFirstMarginPrompt: some View {
        if model.isFirstMarginPromptShowing, firstMarginPromptPlacement == .pinnedAbovePage,
           model.nowCardQueue(follow: followOffer, keepsRoom: keepsCardRoom).isFreeForFirstMarginPrompt {
            PinnedSlotHeightCap(maxHeight: pinnedFirstMarginPromptCap) {
                PinnedFirstMarginPromptFit { compact in
                    FirstMarginPromptCard(compact: compact).cardOverPage()
                }
            }
            .guardedOnArrival()
        }
    }

    /// The tallest the pinned prompt may be, its padding included (#6368): a share of the page the listener can see, the
    /// room above the dock upright and the pane under the switch on its side, so the passage stays readable under it.
    private var pinnedFirstMarginPromptCap: CGFloat? {
        guard paneAreaHeight > 0 else { return nil }
        let visible = activeSplit != nil
            ? paneAreaHeight - splitSwitchRowHeight
            : paneAreaHeight - (timelineDock.hidesDock ? 0 : dockHeight)
        return CGFloat(PlayerSplitLayout.firstMarginPromptMaxHeight(visiblePane: Double(visible)))
    }

    private var leadingControlPane: PlaybackLeadingControl.Pane {
        switch selectedPane {
        case .now: .now
        case .timeline: .timeline
        case .margins: .margins
        }
    }

    private var nowBandShowsBackToPlaying: Bool {
        NowBackToPlayingBand.shows(
            scene: nowScene, isText: nowLayout == .text || showsPodcastTranscript, isNoteWords: nowLayout == .noteWords,
            isThisItem: model.snapshot.itemId == model.selectedItem.id)
    }

    /// The Now pane: the page scroll view, with Back to playing in its own band along the bottom (#5457). A function of
    /// its own so the body stays within what the compiler can type-check.
    @ViewBuilder
    private func nowPane(proxy: ScrollViewProxy) -> some View {
        // While Back to playing shows, it has its own opaque band at the bottom edge, and the page's content ends above
        // it, so no Recent Margins row, star or sentence is ever left under the button (#5457). The band is an inset of
        // the scroll view, as the dock is: its coming and going changes the content's insets and never the scroll
        // view's frame. With the band standing under the scroll view instead, in a stack
        // or in a layout of our own, the app or its layout test hung while the scene's lazy list placed rows.
        // A podcast's open transcript is its own scroll view, in the page's place (#6800 desk): inside the page's, it
        // took the page's scroll offset (the transcript opened past its scene's end) and left its own behind on Done (Now
        // blank above the controls). Each comes up at its own start and neither moves the other.
        Group {
            if showsPodcastTranscript { podcastTranscriptScrollView } else { nowScrollView(proxy: proxy) }
        }
        // Each of the two scroll views reports the listener's scrolling and the rows on screen, and pulls into Timeline.
        // A spoken note's words: read when Now appears, and again whenever the note may have changed (#4780).
        .onAppear { reloadNoteWords() }
        .onChange(of: model.selectedItem.id) { _, _ in
            reloadNoteWords()
            podcastTranscriptOpen = false
        }
        // Words waiting for Speech Recognition or Wi-Fi try again when the app comes back or the network changes (#6800).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.retryPodcastTranscriptIfWaiting()
        }
        .onReceive(model.connectivity.$isExpensive.removeDuplicates().dropFirst()) { _ in
            model.retryPodcastTranscriptIfWaiting()
        }
        .onChange(of: model.snapshot.itemId == model.selectedItem.id) { _, isThisItem in
            if isThisItem { reloadNoteWords() }
        }
        .onChange(of: model.openSessionMediaURL) { _, _ in reloadNoteWords() }
        .onReceive(NotificationCenter.default.publisher(for: .spokenNoteChanged)
            .receive(on: DispatchQueue.main)) { _ in reloadNoteWords() }
        .trackedFullScreenCover(item: $openedNote, onDismiss: { reloadNoteWords() }) { opening in
            SpokenNoteRecordingView(opening: opening).environmentObject(model)
        }
        // The sentences on screen, and the listener's own scrolling (a drag or a fling; a scroll the
        // view makes itself reports `.animating`), which stops the scene following playback (#4453).
        .reportsPage(to: nowScene)
        .onScrollPhaseChange { _, phase in
            // Only a finger still on the screen can pull past the bottom into Timeline (#4816).
            timelinePull.tracker.dragChanged(isDragging: phase == .interacting)
            if phase == .interacting, model.markCenter.strip != nil { model.markCenter.strip = nil }
            switch phase {
            case .interacting, .decelerating: nowScene.listenerScrolled()
            case .idle: nowScene.scrollCameToRest()
            default: break
            }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            // ScrollGeometry's container is the inset content viewport.
            // The offset calculation below expects the whole viewport.
            TimelinePullPresentation.overscrollDistance(
                contentOffsetY: geometry.contentOffset.y,
                contentHeight: geometry.contentSize.height,
                containerHeight: geometry.containerSize.height
                    + geometry.contentInsets.top + geometry.contentInsets.bottom,
                bottomInset: geometry.contentInsets.bottom,
                topInset: geometry.contentInsets.top
            )
        } action: { _, distance in
            // A bounce after a fling, a scene that gets shorter, or the view scrolling itself never
            // counts: scrolling to the bottom of Now must not change the tab (#4816).
            if timelinePull.tracker.overscrollChanged(distance) { openTimeline() }
        }
            // Nothing, as the innermost top inset: SwiftUI stacks it under every other one, this pane's and its parents',
            // so where it sits is where the page starts to show (#6772). It must stay the first of these.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { nowPageVisibleTop = $0 }
            }
            // A podcast's open transcript keeps its status and Done above the page, so a scroll to the lit sentence never
            // takes Done off screen (#6800 desk: Done was scrolled off the top on open).
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsPodcastTranscript { podcastTranscriptTopRow }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // The week's Keep and Next, or "Make a note" at its end, pinned above the dock (#6353); nothing for
                    // any other item.
                    ListenBackSortBand()
                    // Only for this item's own scene: not for a podcast, nor while another item plays.
                    NowBackToPlayingBand(
                        scene: nowScene, isText: nowLayout == .text || showsPodcastTranscript, isNoteWords: nowLayout == .noteWords,
                        isThisItem: model.snapshot.itemId == model.selectedItem.id)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { nowBottomBandHeight = $0 }
            }
            // The text area's height: the most a card may take and what a held card has room for (#4588). Read outside
            // the inset, so the band coming or going never moves it.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                nowScene.setVisibleHeight(Double(height))
            }
    }

    private func nowScrollView(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            // The page behind its own `AnyView` (#5993): the scroll view's long modifier chain and the page's own stack are
            // then two shallow builds, not one deep one.
            AnyView(VStack(alignment: .leading, spacing: Self.nowStackSpacing) {
                // The week's Listen Back (#5630) draws its own Now: the Margin being heard, not the text and Nearby Margins.
                if ListenBackItem.isListenBack(itemId: model.selectedItem.id) {
                    ListenBackNowView()
                } else {
                // On its side the header gives way whenever a card holds the slot (`nowHeaderGivesWayToCard`): its line
                // could only sit under the card or Next Margin. It is laid out away at the two moments the title already
                // changes (#3220).
                if !nowHeaderGivesWayToCard {
                    playbackHeader.coveredWhenCut(above: cardEdgeOverPage, in: Self.paneStackSpace)
                }
                // On its side the auto-play row comes before the Transcript card (#6800), card or none: under a card it is
                // the one page row kept clear of Next Margin (#5490 Design ruling, sixth amendment), and a fixed order means
                // a friend's card arriving never swaps the two (a button moves only when the listener moved it, #6478).
                // Upright and on an iPad the Transcript card leads.
                if nowLayout == .audio && activeSplit == nil { podcastTranscriptCard }
                capturePermissionRecovery
                importedCommentaryControl.coveredWhenCut(above: cardEdgeOverPage, in: Self.paneStackSpace)
                if nowLayout == .audio && activeSplit != nil { podcastTranscriptCard }
                switch nowLayout {
                case .audio:
                    PlaybackNowView()
                    firstMarginPrompt
                    guidedCoach
                case .noteNoWords:
                    noteNoWordsCard
                    PlaybackNowView()
                    firstMarginPrompt
                    guidedCoach
                case .noteLoading:
                    // The note is being read: neither the card nor the words yet (#4780).
                    recentMarginPreview
                    firstMarginPrompt
                    guidedCoach
                case .noteWords:
                    if noteIsLoaded, case .partial = noteTranscript.availability { notePartialWordsLine }
                    recentMarginPreview
                    guidedCoach
                    PlaybackLivePassageView(
                        scene: nowScene, proxy: proxy,
                        openReader: { _ in }, // a note has no reader: its rows play
                        noteWords: noteIsLoaded ? noteTranscript.words : nil,
                        noteRevision: noteTranscript.revision,
                        openMargin: { id in
                            selectedInterjection = model.marginRows.first { $0.interjection.id == id }?.interjection
                                ?? model.selectedItem.interjections.first { $0.id == id }
                        }
                    )
                case .text:
                    // Below a long scene these would be out of reach, so they sit above the text (#4453).
                    recentMarginPreview
                    guidedCoach
                    PlaybackLivePassageView(scene: nowScene, proxy: proxy) { offset in
                        sourceTextTarget = PlaybackTextReaderTarget.resolve(
                            text: model.selectedItem.text,
                            chapters: model.selectedItem.chapters,
                            offset: offset,
                            fallbackChapterId: model.currentChapter?.id
                        )
                    }
                }
                }
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 36 : 22)
            .padding(.vertical, 18)
            // Room for the last row to scroll clear of Next Margin, as content: a margin on this scroll view broke the
            // pane's layout (`NextMarginPillClearance.pageEnd`, #5728).
            .padding(.bottom, CGFloat(NextMarginPillClearance.pageEnd(dockHidden: timelineDock.hidesDock, onNow: true)) + pageEndCardRoom)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity, alignment: .top)
            // On its side at accessibility sizes nothing of the page shows under a friend's card (#5490 Design ruling,
            // 2026-12-22): a sliver of the title or a row could only sit under Next Margin or the switch. The page stays
            // laid out, so it keeps its place and doesn't reflow when the card goes.
            .opacity(nowPageGivesWayToCard ? 0 : 1)
            .allowsHitTesting(!nowPageGivesWayToCard)
            .accessibilityHidden(nowPageGivesWayToCard))
        }
        .scrollDisabled(nowPageGivesWayToCard)
        .scrollBounceBehavior(.always)
    }

    /// Whether the item on screen keeps the room for a friend's card (`NowCardRoom`): the title's compact form, the dock,
    /// the header on its side and where the cards draw all follow this, never the card (#7112).
    private var keepsCardRoom: Bool {
        let id = model.selectedItem.id
        if cardRoom.itemId == id { return cardRoom.isKept }
        return cardRoom.isKept(for: id, hasFriendsMargins: model.hasEnabledImportedCommentary,
                               marginsAreOn: model.allowsAutomaticMargin(itemId: id))
    }

    /// The room is drawn on Now only.
    private var showsCardRoom: Bool { keepsCardRoom && selectedPane == .now }

    /// The kept room as `NowCardSlotLayout` lays it out, 0 with none. Worked out from the same measurements, not read back
    /// from the layout: read back, it stayed at the folded card's 87 pt under an open card's 104 on an iPhone 17 on its side.
    private var pinnedTopHeight: CGFloat {
        guard showsCardRoom else { return 0 }
        let room = pageShowsUnderCard ? openCardRoom : foldedCardRoom
        return roomAboveTallPill.map { min(room, max(CGFloat($0), 0)) } ?? room
    }

    /// Where the card in the slot ends, its soft edge included, while it is taller than the item's room and so drawn over the
    /// page; nil otherwise. A title or switch it cuts through is covered whole (`CoveredWhenCut`).
    private var cardEdgeOverPage: CGFloat? {
        guard showsCardRoom, slotCardHeight > pinnedTopHeight + 0.5 else { return nil }
        return pinnedSlotTop + slotCardHeight - CGFloat(NowCardRoom.gapAbovePill) + 6
    }

    private func cardRoomItemShown() {
        let id = model.selectedItem.id
        guard cardRoom.itemShown(id: id, hasFriendsMargins: model.hasEnabledImportedCommentary,
                                 marginsAreOn: model.allowsAutomaticMargin(itemId: id)) else { return }
        roomCard = model.nowRoomCard
        pageEndCardRoom = 0
    }

    /// The most the friend's card's words and buttons may be, inside its padding, so its edge ends 8 pt above the pill it
    /// counts, both ways up (#6798, #7112): no floor, which put the card over "1 note" and Next Margin on an iPhone SE at
    /// the largest text. Its words scroll. Nil until the player is measured.
    private func marginCardCap(slotCap: CGFloat?) -> CGFloat? {
        slotCap.map {
            CGFloat(NowCardRoom.cardContentCap(
                roomAbovePill: Double($0),
                padding: Double(PinnedMarginCardBody.innerPadding(textSize: dynamicTypeSize, onItsSide: activeSplit != nil))))
        }
    }

    /// The same for the other cards, which count 40 pt of padding (`PlayerSplitLayout.pinnedCardPadding`).
    private var pinnedCardCap: CGFloat? { pinnedSlotCap.map { max($0 - CGFloat(PlayerSplitLayout.pinnedCardPadding), 0) } }

    /// On its side the Now page leaves its header out while a card holds the slot, at every text size: at accessibility
    /// sizes by the #5490 Design ruling (2026-12-21, restored by the 22nd's second amendment), at standard sizes by
    /// #6097's Design (2026-12-22), where the header pushed the friend auto-play row under Next Margin (Test Desk on
    /// 0947c07, iPhone SE at the default size). Upright and on an iPad nothing changes.
    /// For the whole item with a friend's card, not while the card is up (#7112).
    private var nowHeaderGivesWayToCard: Bool { activeSplit != nil && keepsCardRoom }

    /// The card's Margin is sounding or about to sound (`PinnedMarginCard.Stage.holdsThePane`), in that state: the Now
    /// page is hidden under it (#5490 Design ruling, 2026-12-22, second amendment). A resting card (the last Margin, caught
    /// up) holds the slot for the rest of a listen, so the page shows under it where a row fits (`pageShowsUnderCard`).
    private var cardHoldsThePane: Bool {
        activeSplit != nil && dynamicTypeSize.isAccessibilitySize && model.pinnedMarginCard?.stage.holdsThePane == true
    }

    /// The pane's height under the switch on its side, which the card's cap and the page's room are counted from.
    private var splitPaneContent: Double {
        Double(paneAreaHeight - splitSwitchRowHeight) - PlayerSplitLayout.switchTop(barBottom: 0)
    }

    /// One whole row of the page fits between the item's open countdown card and the tallest pill (#7112). From the hidden
    /// copies only, never the drawn card, so it holds for the item. Where none fits, the page hides under an open card, the
    /// room is the folded card's and the card offers to fold, upright as well as on its side.
    private var pageShowsUnderCard: Bool {
        NowCardRoom.pageShowsUnderCard(openRoom: Double(openCardRoom), roomAbovePill: roomAboveTallPill)
    }

    /// Where each pill's measuring copy starts in the pane's space, and where they end; nil until they are laid out.
    private struct PillTops: Equatable {
        var oneLine: CGFloat?
        var tall: CGFloat?
        var bottom: CGFloat?
    }

    /// The pane's own space: the pinned slot, the pills' measuring copies and the switch's row are all
    /// measured in it.
    private static let paneStackSpace = "playback.pane"

    /// The room from the top of the pinned slot to the top of a pill, both ways up: what every card's cap is counted from
    /// (#5490 Design ruling, eighth amendment, comment 7947879513; upright too since #7112). The pill's top comes from its
    /// hidden measuring copy (`pillMeasures`), never the drawn pill, and which pill counts is held for the card's stage
    /// (`countedPill`), so nothing here changes when the drawn pill changes shape or comes and goes on its own (call 4 of
    /// the 2026-12-21 ruling; #6478; audit on 088884e). Never past Back to playing's band while the listener has it up.
    /// Nil until the copies are laid out.
    private func roomAbovePill(_ pill: PlayerSplitLayout.CountedPill) -> Double? {
        guard paneAreaHeight > 0, let top = pill == .tall ? pillTops.tall : pillTops.oneLine else { return nil }
        let band = (pillTops.bottom ?? top) - nowBottomBandHeight
        return max(Double(min(top, band) - pinnedSlotTop), 0)
    }

    private var roomAboveTallPill: Double? { roomAbovePill(.tall) }
    /// Above the pill the card in the slot counts; the tall one with no card.
    private var roomAboveCountedPill: Double? { roomAbovePill(heldCountedPill ?? .tall) }

    #if DEBUG
    /// What the room on its side was counted from, for the layout tests' measure lines (`PlayerSplitRoomProbe`).
    private var splitRoomProbe: String {
        func n(_ v: CGFloat?) -> String { v.map { "\($0)" } ?? "nil" }
        return "room \(roomAboveCountedPill.map { "\($0)" } ?? "nil") (one-line top \(n(pillTops.oneLine)), tall top \(n(pillTops.tall)), slot top \(pinnedSlotTop), "
            + "counted \(heldCountedPill.map { "\($0)" } ?? "nil"), held for \(countedPill.map { $0.card.stage } ?? "nil")), "
            + "room kept \(pinnedTopHeight), open card's \(openCardRoom), card \(slotCardHeight), page \(nowPageGivesWayToCard ? "hidden" : "shows"), folded \(cardRoom.isFolded), "
            + "card cap \(n(marginCardCap(slotCap: pinnedSlotCap))), slot cap \(n(pinnedSlotCap)), pane content \(splitPaneContent)"
    }
    #endif

    /// The counted pill, only while it was chosen for the card now in the slot.
    private var heldCountedPill: PlayerSplitLayout.CountedPill? {
        guard let held = countedPill, held.card == model.pinnedMarginCard?.phase else { return nil }
        return held.pill
    }

    /// The tallest pill the model can offer during the card's stage, from the model's state, never from the drawn pill.
    private func chooseCountedPill() {
        guard let phase = model.pinnedMarginCard?.phase else { countedPill = nil; return }
        if countedPill?.card == phase { return }
        let source = MarginsTabSource(model: model)
        let offer: NextMarginPillState = model.recordingNavigationIsLocked ? .hidden : source.pillState(model: model)
        countedPill = (phase, PlayerSplitLayout.countedPill(
            offer: offer, stage: model.pinnedMarginCard?.stage, paperBackOnPause: model.offersPaperBack(itemId: source.itemId)))
    }

    /// Hidden copies of the pills the player can float over the pane, both ways up, laid out where the drawn pill is, with
    /// their real words at this text size (eighth amendment, rule 2). Opacity 0, no hits, hidden from VoiceOver.
    private var pillMeasures: some View {
        ZStack(alignment: .bottomTrailing) {
            NextMarginPillMeasure(shape: .oneLine, corner: noteButtonCorner)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneStackSpace)).maxY } action: { pillTops.bottom = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneStackSpace)).minY } action: { pillTops.oneLine = $0 }
            NextMarginPillMeasure(shape: .tall(tallPillWords), corner: noteButtonCorner)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneStackSpace)).minY } action: { pillTops.tall = $0 }
        }
    }

    /// Every title the tall pill can show for this item: the second listen, and the share and taster callouts at its end.
    private var tallPillWords: [NextMarginPillMeasure.Words] {
        let source = MarginsTabSource(model: model)
        let share = "square.and.arrow.up"
        var words = [NextMarginPillMeasure.Words(title: "Share your Margins", systemImage: share),
                     NextMarginPillMeasure.Words(title: PaperBack.title, systemImage: share)]
        if let listen = source.secondListen { words.append(.init(title: listen.title, systemImage: "bubble.left")) }
        if let reply = model.replyBackOffer(itemID: source.itemId) { words.append(.init(title: reply.title, systemImage: share)) }
        // "A good part next" at a friend's item's end (#6490), in the same tall shape.
        words.append(.init(title: FriendEndTasters.title, systemImage: "headphones"))
        return words
    }

    /// A card the page is hidden under offers to fold (#5490 Design ruling, sixth amendment; upright too since #7112). Not
    /// while its Margin sounds or comes up, and not when a row of the page already fits.
    private var cardOffersFold: Bool {
        showsCardRoom && model.pinnedMarginCard.map { !$0.stage.holdsThePane } == true && !cardRoom.isFolded && !pageShowsUnderCard
    }

    /// The Now page is hidden under an open card (opacity 0, no hits, hidden from VoiceOver, no scroll):
    /// - on its side at accessibility sizes while the card holds the pane (#5490 Design ruling, 2026-12-22): anything of the
    ///   page below it could only sit under the pill or the switch (Test Desk on c1e4462 and fb442ee);
    /// - wherever no whole row of the page fits under the item's countdown card, unless the listener folded the card.
    /// It stays laid out, under the folded card's room, so it is in place when the card folds or goes.
    private var nowPageGivesWayToCard: Bool {
        guard showsCardRoom, slotCardHeight > 0.5 else { return false }
        if cardHoldsThePane { return true }
        return !cardRoom.isFolded && !pageShowsUnderCard
    }

    /// What ends a fold when it changes: the card's friend, its kind of stage (the countdown giving way to the last-Margin
    /// card), the item, and whether its Margin has come up. A countdown ticking changes none of them.
    private struct CardFoldKey: Equatable {
        let subject: PinnedMarginCard.Subject?
        let stageKind: String?
        let itemID: String
        let marginCameUp: Bool
    }

    private var cardFoldKey: CardFoldKey {
        let card: PinnedMarginCard? = model.pinnedMarginCard
        return CardFoldKey(
            subject: card?.subject, stageKind: card?.stage.kind, itemID: model.selectedItem.id,
            marginCameUp: card?.stage.holdsThePane ?? false)
    }

    /// The fold the pinned card reads; nil on an item with no room for it.
    private var pinnedCardFold: PinnedCardFold? {
        guard showsCardRoom else { return nil }
        return PinnedCardFold(offersFold: cardOffersFold, isFolded: cardRoom.isFolded) { folded in cardRoom.folded(folded) }
    }

    /// The tallest the whole pinned slot may be, the cards' padding included: never past the top of the pill it counts
    /// (`roomAboveCountedPill`), on its side at most three quarters of the pane too (#6363), and for a card with no buttons
    /// never past the item's room (#7112), since nothing on it could put it away.
    private var pinnedSlotCap: CGFloat? {
        guard let room = roomAboveCountedPill else { return nil }
        var cap = CGFloat(room)
        if activeSplit != nil {
            cap = min(cap, CGFloat(PlayerSplitLayout.pinnedCardMaxContentHeight(paneContent: splitPaneContent) + PlayerSplitLayout.pinnedCardPadding))
        }
        // The follow offer has buttons and takes the last-Margin card's place.
        if showsCardRoom, pinnedTopHeight > 0.5, pageShowsUnderCard, !followOffer.isShowing, model.pinnedMarginCard?.hasButtons == false {
            cap = min(cap, pinnedTopHeight)
        }
        if tagSharesRoom || (cardKeepsTagRoom && showsCardRoom && feedbackTag == nil), let room = roomAboveTallPill { cap = min(cap, max(CGFloat(room) - PlaybackFeedbackTagView.placeHeight, openCardRoom)) }
        return cap
    }

    /// The tallest a card floating above Next Margin's place may be: up to the pane's top, less the feedback tag beside it.
    private var floatingSpotCap: CGFloat? {
        roomAboveTallPill.map { max(CGFloat($0) - (feedbackTag != nil ? PlaybackFeedbackTagView.placeHeight : 0), 0) }
    }

    /// The feedback tag due now; none while a recording holds the screen.
    private var feedbackTag: (event: UserFeedbackEvent, tag: PlaybackFeedbackTag)? {
        model.recordingNavigationIsLocked ? nil : model.playbackFeedbackTag.map { ($0.event, $0.tag) }
    }

    /// The tag sits above Next Margin's place unless it would touch the card in the slot; then it sits over that card's
    /// headline, never over its buttons. Worked out from the item's room, the pill's place and the tag's one height
    /// (`placeHeight`), none of which a card changes, so it is right however late they are measured: when the player opens
    /// with a tag up, or the listener comes back to Now. A card that comes or grows later is held above the tag
    /// (`pinnedSlotCap`), so neither the tag nor the card's buttons move by themselves.
    private var tagSitsOnHeadline: Bool {
        guard feedbackTag != nil, showsCardRoom else { return false }
        return tagCameUnderTallCard || !tagFits(under: openCardRoom)
    }

    private var tagSharesRoom: Bool { feedbackTag != nil && showsCardRoom && !tagSitsOnHeadline }

    private func tagFits(under card: CGFloat) -> Bool {
        roomAboveTallPill.map { Double(card + PlaybackFeedbackTagView.placeHeight) <= $0 } ?? true
    }

    /// The one thing a card decides: one already drawn, too tall to stand above the tag's place, keeps its height.
    private func feedbackTagCame() {
        tagCameUnderTallCard = feedbackTag != nil && showsCardRoom && !tagFits(under: slotCardHeight)
    }

    @ViewBuilder
    private var feedbackTagView: some View {
        if let feedback = feedbackTag {
            PlaybackFeedbackTagView(event: feedback.event, tag: feedback.tag).overPage
                .guardedOnArrival()
                .id(feedback.event.id)
        }
    }

    /// What the spot above Next Margin's place stands on: the tallest pill's place, or Back to playing's band where that is
    /// taller. Nothing where no pill floats over the pane.
    @ViewBuilder
    private var floatingSpotBase: some View {
        if pillFloatsOverPane {
            NextMarginPillMeasure(shape: .tall(tallPillWords), corner: noteButtonCorner)
                .frame(minHeight: selectedPane == .now ? nowBottomBandHeight : 0, alignment: .bottom)
        } else {
            Color.clear.frame(height: 0)
        }
    }

    /// The floating cards on Now, and the feedback tag on every pane (#7112).
    private var floatingSpot: some View {
        let tagIsHere = feedbackTag != nil && !tagSitsOnHeadline
        return NowFloatingSpot(
            tagIsUp: tagIsHere,
            cardHeightChanged: { height in
                floatingCardHeight = height
                pageEndCardRoom = max(pageEndCardRoom, height)
            }
        ) {
            if selectedPane == .now {
                CappedCards(cap: floatingSpotCap) {
                    NowPlaceCards(place: .spot, draws: !keepsCardRoom, follow: followOffer)
                        .environment(\.pinnedCardCap, marginCardCap(slotCap: floatingSpotCap))
                }
                floatingFirstMarginPrompt
            }
        } tag: {
            if tagIsHere { feedbackTagView }
        } base: {
            floatingSpotBase
        }
        .hiddenUnderMarkStrip(model.markCenter)
    }

    /// The top slot: the room the item keeps and the card drawn over it. Its watchers are here, on what is always laid out,
    /// and not in the playback body's long chain, which the compiler could no longer type-check in time.
    private var topCardSlot: some View {
        let card = showsCardRoom ? (roomCard ?? model.nowRoomCard) : nil
        return NowCardSlotLayout(
            keepsRoom: showsCardRoom, pageShows: pageShowsUnderCard, roomAbovePill: roomAboveTallPill.map { CGFloat($0) }, cap: pinnedSlotCap
        ) {
            NowRoomCopy(card: card, folded: false)
                .onRoomChange { openCardRoom = $0 }
            NowRoomCopy(card: card, folded: true)
                .onRoomChange { foldedCardRoom = $0 }
            VStack(spacing: 0) {
                if selectedPane == .now {
                    CappedCards(cap: pinnedSlotCap) {
                        NowPlaceCards(place: .slot, draws: keepsCardRoom, follow: followOffer)
                            .environment(\.pinnedCardFold, pinnedCardFold)
                            .environment(\.pinnedCardCap, marginCardCap(slotCap: pinnedSlotCap))
                    }
                }
                ArrivalFollowWatcher(follow: followOffer) {
                    selectedPane == .now && model.nowCardQueue(follow: followOffer, keepsRoom: keepsCardRoom).isFreeForFollow
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slotCardHeight = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneStackSpace)).minY } action: { pinnedSlotTop = $0 }
        .onChange(of: model.selectedItem.id, initial: true) { cardRoomItemShown() }
        .onChange(of: model.allowsAutomaticMargin(itemId: model.selectedItem.id)) { _, on in cardRoom.marginsTurned(on: on) }
        // The fold lasts until that card leaves or its next Margin comes up; then the card opens whole (#5490 Design ruling,
        // sixth amendment).
        .onChange(of: cardFoldKey) { (_: CardFoldKey, _: CardFoldKey) in cardRoom.folded(false) }
        .onChange(of: feedbackTag?.event.id) { feedbackTagCame() }
        .onChange(of: showsCardRoom) { tagCameUnderTallCard = false } // the slot's card is drawn anew, above the tag
        .onChange(of: tagSharesRoom, initial: true) { if feedbackTag != nil { cardKeepsTagRoom = tagSharesRoom } }
        .onChange(of: cardFoldKey) { if feedbackTag == nil { cardKeepsTagRoom = false } }
        // On its side the header, and "Finished" with it, is left out for the whole item: the bar at its end shows it.
        .onChange(of: model.snapshot.phase == .finished) { _, finished in
            if finished, nowHeaderGivesWayToCard { AccessibilityNotification.Announcement("Finished").post() }
        }
    }

    /// Where the link note's card goes: whether it is drawn, the tallest it may be, the cap on its words and buttons, and how
    /// far under the item's room it starts. It gets the room between the lower of the room and the card drawn over it, and
    /// the pill (#6962) or the card floating above the pill. Before the player is measured, no cap.
    private var floatingCardRoom: (draws: Bool, maxHeight: CGFloat?, cardCap: CGFloat?, topOffset: CGFloat) {
        guard let slotCap = pinnedSlotCap, let abovePill = roomAboveCountedPill else { return (true, nil, nil, 0) }
        let top = max(pinnedTopHeight, slotCardHeight)
        let standing = max(floatingCardHeight, 0)
        guard let room = PlayerSplitLayout.floatingCardMaxHeight(
            slotCap: Double(max(slotCap, CGFloat(abovePill))), slotHeight: Double(top), roomAbovePill: abovePill - Double(standing),
            accessibilitySize: dynamicTypeSize.isAccessibilitySize) else { return (false, nil, nil, 0) }
        return (true, CGFloat(room), CGFloat(room) - CGFloat(PlayerSplitLayout.pinnedCardPadding), top - pinnedTopHeight)
    }

    /// The link note that is due on Now while its card has no room to draw (#6962); nil otherwise, and while Back to
    /// playing holds the bottom band, where the pill steps aside too.
    private var dueLinkNoteWithoutCard: QuoteLinkNotes.Requested? {
        guard selectedPane == .now, !nowBandShowsBackToPlaying, !floatingCardRoom.draws,
              case .linkNote(let atMs) = model.floatingMarginCard?.subject,
              let id = model.shownSilentMarginLanding?.marginId else { return nil }
        return QuoteLinkNotes.Requested(id: id, atMs: atMs)
    }

    /// On its side the pane is narrow and the pill runs across it: a button under the pill was covered, and a tap on it
    /// turned Margins off (Test Desk on febac557, iPhone SE, accessibility5; hosted run on 43dcea1, default size). The
    /// sign is on the switch's Margins tab at every text size there, which nothing covers. Decided by the layout alone.
    private var linkNoteSignsOnSwitch: Bool { activeSplit != nil }

    /// The corner the floating pill leaves the "1 note" button (#7057): upright on Now only, due or not.
    private var noteButtonCorner: NextMarginPillCorner? {
        selectedPane == .now && activeSplit == nil ? NextMarginPillCorner(windowWidth: Double(layoutWindow.width)) : nil
    }

    /// The due link note the split's switch marks its Margins tab for.
    private var linkNoteDueOnSwitch: QuoteLinkNotes.Requested? { linkNoteSignsOnSwitch ? dueLinkNoteWithoutCard : nil }

    /// The split's switch: choosing a marked Margins tab opens Margins at that note, as the button does.
    private var splitPaneSelection: Binding<PlaybackPane> {
        Binding(get: { selectedPane }, set: { pane in
            if pane == .margins, let due = linkNoteDueOnSwitch { model.quoteLink.showLinkNotes(due) }
            paneSelection.wrappedValue = pane // and Now still closes the transcript (#6826)
        })
    }

    /// The Now, Timeline or Margins pane, with Next Margin over it and the cards pinned above it: the same in the stacked
    /// layout and in the landscape split's right-hand pane (#5490).
    private func paneStack(proxy: ScrollViewProxy) -> some View {
        Group {
            switch selectedPane {
            case .now:
                AnyView(nowPane(proxy: proxy))
                    // Each item gets its own Now scroll view, starting at the top (#6288). Without this, an item that
                    // took over while the player stayed open (the queue moving on at the end of a long article, Next,
                    // a Margin in another item) kept the last item's scroll offset: deep in the article's text, far
                    // below the short podcast page, so Now showed only the dark green background and no title.
                    // A text item still opens at its lit sentence, as on first open.
                    .id(model.selectedItem.id)

            case .timeline:
                ExperienceTimelineRailScreen(
                    onReturnToPlayback: { selectedPane = .now },
                    onEditorFocusChange: { timelineDock.editorFocusChanged($0) },
                    playbackDockHidden: timelineDock.hidesDock
                )
            case .margins:
                PlaybackMarginsView()
            }
        }
        // Next Margin floats over the bottom right of every tab (owner's prototype v3, #3216). Not while the
        // Timeline editor has the keyboard, and not on Now while Back to playing holds the bottom band there
        // (#5457), which it would cover. Timeline's and Margins' lists leave room to scroll their last row
        // clear of it by a margin; Now by room at the end of its page, since a margin there broke its layout
        // (`NextMarginPillClearance`, #5728). Over the compact dock on Timeline and Margins it has a lane of its own
        // instead, so it floats only where the full dock is, and in the landscape split (#5803).
        .contentMargins(.bottom, pillFloatsOverPane ? CGFloat(NextMarginPillClearance.bottom(
            dockHidden: timelineDock.hidesDock, onNow: selectedPane == .now)) : 0, for: .scrollContent)
        .overlay(alignment: .bottomTrailing) {
            // Behind its own `AnyView`, like the pane's other deep subtrees (#5993): with the pills' measuring copies the
            // player went over its stack budget on an iPhone SE (Test Desk on 43ffc4ae4, ScreenStackBudgetTests, +55 KB).
            AnyView(ZStack(alignment: .bottomTrailing) {
                // The pills' measuring copies: every card's room (`roomAbovePill`).
                if pillFloatsOverPane { pillMeasures }
                // Upright, where a due link note's card has no room, a small "1 note" button says so at the bottom left
                // and opens the note in Margins (#6962, #7057). The pill always leaves it that corner, so no shape it
                // takes reaches the button and the button coming or going moves nothing (#6478). On its side the switch's Margins tab
                // says so instead (`linkNoteDueOnSwitch`).
                if let due = dueLinkNoteWithoutCard, !linkNoteSignsOnSwitch {
                    LinkNoteDueButton {
                        model.quoteLink.showLinkNotes(due)
                    }
                    .hiddenUnderMarkStrip(model.markCenter)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if pillDrawnOverPane {
                    NextMarginPill(offersEndTaster: true, corner: noteButtonCorner) // taster: #6490
                        .hiddenUnderMarkStrip(model.markCenter)
                }
            }
            .motionAnimation(LinkNoteDueSign.fade, value: dueLinkNoteWithoutCard != nil))
        }
        .onChange(of: model.pinnedMarginCard?.phase, initial: true) { chooseCountedPill() }
        #if DEBUG
        .onChange(of: splitRoomProbe, initial: true) { _, line in PlayerSplitRoomProbe.room = line }
        #endif
        // A link note's card, which play raises and takes away by itself, floats over the top of Now instead of taking the
        // pinned slot's room: in the slot it pushed the quote link card's Keep, ✕ and More and the Nearby Margins rows
        // down and back up (#6653 audit, #6478). Under the pinned stack, so a pinned card or the feedback tag stays whole.
        // With no card to draw it gets no cap, so it draws nothing at all (Test Desk on 9eadad8).
        .floatingCard(maxHeight: selectedPane == .now && floatingCardRoom.draws ? floatingCardRoom.maxHeight : nil,
                      topOffset: selectedPane == .now ? floatingCardRoom.topOffset : 0) {
            if selectedPane == .now && floatingCardRoom.draws {
                PinnedMarginCardView(placement: .floating)
                    // The card caps its own words from this, so ✕ stays whole in a shorter room.
                    .environment(\.pinnedCardCap, floatingCardRoom.cardCap)
            }
        }
        // One other way to make a Margin, after a save (#6809). Over the pane like the pill, so it moves nothing. It
        // hides under the mark strip, as the pill does (#6854).
        .overlay(alignment: .bottom) {
            AnyView(MarginWayTipSlot(
                allowed: selectedPane == .now && !timelineDock.hidesDock && !nowBandShowsBackToPlaying,
                keepsRoom: keepsCardRoom, follow: followOffer)
                .hiddenUnderMarkStrip(model.markCenter))
        }
        // The cards of an item with no room for them, and a failure about this listen on every pane: it hides the top
        // banner, so it must stay in sight on Timeline and Margins too (#430). Over the page, so they move nothing (#7112).
        .overlay(alignment: .bottom) { AnyView(floatingSpot) }
        // A friend's Margin or a review has one fixed place above the title, never in the scrolling stack, so it can't
        // scroll away (#3220, #1577), in a room the item keeps, so it can't shove the header down either (#7112).
        // Behind its own `AnyView` (#5993), with its measuring and fold modifiers.
        .safeAreaInset(edge: .top, spacing: 0) { AnyView(topCardSlot) }
        // Where the tag would touch the card, it sits over the card's headline instead (`tagSitsOnHeadline`).
        .overlay(alignment: .top) {
            // Clear of what the card keeps at its top right: the fold chevron, a note's ✕.
            if tagSitsOnHeadline { AnyView(feedbackTagView.padding(.trailing, 60)) }
        }
        // After the pinned cards, so the strip is drawn over them where the pane has no room for both (#6961).
        // Behind its own `AnyView`, like the pane's other deep subtrees (#5993).
        .overlay(alignment: .bottom) {
            AnyView(MarkStripSlot(center: model.markCenter, lift: selectedPane == .now && nowBandShowsBackToPlaying ? 56 : 0,
                                  below: max(pinnedTopHeight, slotCardHeight), layout: "\(selectedPane) \(activeSplit != nil)"))
        }
    }

    // Each deep subtree is drawn behind its own `AnyView` (#5993): SwiftUI builds a view's graph by recursing through its
    // whole static type, and with the pane, the dock and the split column's copy of the dock's rows in one type, opening the
    // player took over 1,200 KB of main-thread stack. An iPhone's main thread has 1 MB, so Build 39 crashed on open (a
    // simulator has 8 MB and never showed it). `AnyView` builds its content later, from a shallow stack.
    // `scripts/tests/test_playback_stack_boundaries.py` keeps the boundaries.
    var body: some View {
        let _ = playbackTick
        let _ = splitProbe?.heard(activeSplit != nil)
        NavigationStack {
            ScrollViewReader { proxy in
                AnyView(ZStack {
                    AppColors.listeningBackground.ignoresSafeArea()
                    // One arrangement for both shapes, so the pane keeps its place, and its state, when the phone turns.
                    // Held on its side, a phone puts the controls in a column on the left and gives the pane the whole
                    // height on the right, with the pane switch under it (#5490, #5623, #5803); otherwise the controls
                    // are the dock under the pane, as before.
                    HStack(spacing: 0) {
                        if let split = activeSplit {
                            AnyView(splitColumn(split))
                                // On rotation the column's rows glide up into place (#5490 Design); in one step under
                                // Reduce Motion.
                                .motionTransition(.move(edge: .bottom).combined(with: .opacity))
                            Rectangle()
                                .fill(Self.dockHairline)
                                .frame(width: CGFloat(PlayerSplitLayout.hairline))
                                .padding(.horizontal, CGFloat(PlayerSplitLayout.gutter))
                                .padding(.vertical, 8)
                                .accessibilityHidden(true)
                        }
                        AnyView(paneStack(proxy: proxy))
                            // The pane's content fades as it scrolls under the switch row at the bottom of the split
                            // (#5490 Design, #5803). The stacked layout keeps the system's own choice.
                            .scrollEdgeEffectStyle(activeSplit == nil ? .automatic : .soft, for: .bottom)
                            // On its side the column names the item, so the Margins pane leaves its title out (#5623).
                            // Held per key from the first confirmed plan, so the pane's title line never comes back
                            // while the listener reads (#5623 Design, audit on 81b9ff5).
                            .environment(\.marginsPaneColumnNamesItem, marginsPaneTitleInColumn)
                            .environment(\.pinnedCardCap, pinnedCardCap)
                            // On its side the Margin rows and a friend's card stop growing at xxxLarge (#5490 ruling).
                            .environment(\.playerSplitPane, activeSplit != nil)
                            // In the split the content starts level with Back, where the switch was before #5803.
                            .safeAreaInset(edge: .top, spacing: 0) {
                                if activeSplit != nil {
                                    Color.clear.frame(height: CGFloat(PlayerSplitLayout.switchTop(barBottom: 0)))
                                }
                            }
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if let split = activeSplit {
                                    AnyView(splitSwitchRow(split))
                                } else if !timelineDock.hidesDock {
                                    AnyView(playbackControls)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
                                }
                            }
                            // The pane is exactly as tall as its room, on its side (#6352) and upright (#6910): the
                            // card's and the dock's caps are counted from this height, so it never follows them.
                            .coordinateSpace(.named(Self.paneStackSpace))
                            .modifier(PaneHeightBound())
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paneAreaHeight = $0 }
                            .frame(width: activeSplit.map { CGFloat($0.paneWidth) })
                            // VoiceOver reads the pane and the switch under it before the column (#5490 Design, #5803).
                            .accessibilitySortPriority(activeSplit == nil ? 0 : 1)
                    }
                    .padding(.leading, activeSplit.map { CGFloat(max($0.leadingInset - layoutWindow.leading, 0)) } ?? 0)
                    .padding(.trailing, activeSplit.map { CGFloat(max($0.trailingInset - layoutWindow.trailing, 0)) } ?? 0)
                    .padding(.bottom, activeSplit.map { CGFloat($0.extraBottom) } ?? 0)
                    // The split's bar is hidden and an iPhone on its side has no status bar, so the split starts at the top
                    // of the window, the switch and Back `topPadding` below it. Read from the safe area, a hidden bar still
                    // left 40 to 50 pt there (branch-t3 on d659280: the switch's bottom at y 120 instead of 80).
                    .ignoresSafeArea(.container, edges: activeSplit == nil ? [] : .top)
                    .motionAnimation(.smooth(duration: 0.45), value: activeSplit != nil)
                }
                // The window around the screen: its size and safe areas decide the split (#5490). The navigation bar is
                // part of the top safe area here, so the arrangement starts under it. The app's `PlaybackScreenHost`
                // gives the window before the first frame (#6098); this measurement, which lands a frame later, is the
                // fallback where the player is mounted without the host.
                .onGeometryChange(for: PlaybackSplitWindow.self) { geometry in
                    PlaybackSplitWindow(size: geometry.size, safeArea: geometry.safeAreaInsets)
                } action: { windowMeasured($0) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("playback.screen")
                .announcesScreenChange()
                .onChange(of: model.marginMoment?.target.marginId) { _, target in
                    // A jump from the Margins tab stays there, where its row shows it playing (prototype v3, #3216).
                    if target != nil, selectedPane != .margins { selectedPane = .now }
                }
                // An item with a friend's Margins the listener hasn't heard opens on the Margins tab (#3216), unless a go-to
                // asked for Now: a friend's silent Margin's card is only drawn there (#4934, `PlaybackOpeningPane`).
                .task(id: model.selectedItem.id) {
                    let itemId = model.selectedItem.id
                    // The request is used up either way; with Margins off for this listen the screen stays on Now (#5689).
                    // A friend's Margin already waiting or playing keeps the screen on Now, the only pane that draws its
                    // card (#5728), and so does a review or moment the listener started ("Hear new Margins first", "Skip
                    // to …"), whose lead-in and voice are on that card (#5764). A plain moment that has played its Margin
                    // and only listens on is the slot's standing card. Those (up next, last, caught up) don't (#5738 audit).
                    let cardHoldsNow = PlaybackOpeningPane.cardHoldsNow(
                        friendsMarginWaiting: model.pendingImportedCommentary != nil,
                        friendsMarginPlaying: model.playingImportedCommentary != nil,
                        momentRunning: model.marginMoment.map { $0.isReview || $0.phase != .listening } ?? false,
                        silentLandingShown: model.shownSilentMarginLanding != nil)
                    let opensOnMargins = model.playbackOpening.opensOnMarginsTab(
                        itemId: itemId, rows: MarginsTabSource(model: model).countedRows, cardShown: cardHoldsNow)
                    if opensOnMargins, model.allowsAutomaticMargin(itemId: itemId) {
                        selectedPane = .margins
                    }
                }
                .onDisappear { model.playbackOpening.screenClosed() }
                // The week's Share opened its source's sheet (#5630); once it closes, the player shows the week again.
                .onChange(of: model.isSharingInterjectionsPresented) { _, shown in
                    if !shown { ListenBackWeek.shared.shareSheetClosed(model: model) }
                }
                // "Go to this moment in the source" lands on Now for a written Margin too (#3961); a spoken one is also covered
                // above, and both set the same pane. The first value is never acted on, so a later open never jumps panes.
                // A quote link's card and its "More" line (#6505): the bar draws the card's notes and its finding band, and
                // "2 more link notes" opens the Margins tab, which scrolls to the first link note itself.
                .onReceive(model.quoteLink.cardUpdates) { quoteLinkCard = $0 }
                .onReceive(model.quoteLink.hearingUpdates) { quoteLinkHearing = $0 }
                .onReceive(model.quoteLink.linkNotesRequestUpdates.dropFirst()) { _ in selectedPane = .margins }
                .onChange(of: model.showNowRequests) { _, _ in
                    let onMargins = selectedPane == .margins
                    if PlaybackOpeningPane.nowRequestSwitchesPane(
                        onMarginsTab: onMargins, landingCardShown: model.shownSilentMarginLanding != nil) {
                        selectedPane = .now
                    }
                }
                .onChange(of: PublisherAudioAttribution.PlayingVoice(itemId: model.snapshot.itemId, source: model.snapshot.publisherAudioSource)) { old, new in
                    // VoiceOver hears the automatic switches within one item; a tapped switch is announced by the row's
                    // redraw, and a new item or the end of playback is no switch (#4640).
                    guard !PublisherVoiceSwitchTap.consume(new.source), UIAccessibility.isVoiceOverRunning,
                          let announcement = PublisherAudioAttribution.switchAnnouncement(from: old, to: new) else { return }
                    UIAccessibility.post(notification: .announcement, argument: announcement)
                }
                // The dock returns only once the keyboard has left the Timeline editor (#4043); a missed hide can't
                // strand it.
                .tracksKeyboard(for: $timelineDock)
                .task(id: timelineDock.waitsForKeyboard) {
                    guard timelineDock.waitsForKeyboard else { return }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    timelineDock.keyboardWaitTimedOut()
                }
                .task(id: model.renderFrontierKey) { await model.observeRenderedFrontier() }
                .task(id: "\(model.snapshot.itemId ?? "")|\(model.snapshot.status.rawValue)") {
                    guard model.snapshot.status == .starting, let id = model.snapshot.itemId,
                          model.selectedPodcastDownloadState != nil else { return }
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    model.stopStalledPodcastStart(itemID: id)
                }
                .onCompatibleChange(of: model.guidedOnboardingStage) { stage in
                    if stage == .reviewTimeline {
                        withMotion {
                            proxy.scrollTo("playback.timeline", anchor: .top)
                        }
                    }
                })
            }
            .toolbarBackground(AppColors.listeningBackground, for: .navigationBar)
            // A bar that is only visible once content scrolls under it hands the status bar its style back to the
            // system, so in light mode the clock and battery were dark on this dark green screen (#4607). Same colour
            // as the screen, so nothing changes to the eye; the colour scheme below now reaches the status bar.
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            // In the landscape split the bar is hidden and its buttons are drawn in the split itself: Back at the top of the
            // column, Find and Export beside the switch, all level with it (#5490 Design). With the bar only made clear,
            // it still took the taps in its row: at accessibility5 on an iPhone SE a tap on the top of the Now slot
            // landed on the bar (branch-t3 on 9b38435, PlaybackPaneSwitchReachTests). Hidden, nothing covers the switch.
            .toolbar(activeSplit == nil ? .automatic : .hidden, for: .navigationBar)
            .toolbar {
                PlaybackLeadingToolbar(
                    pane: leadingControlPane, timelineEditorHasFocus: timelineDock.hidesDock,
                    returnToNow: { selectedPane = .now }
                ) { libraryExitButton() }
                // "Guided start · 2 of 3" while the guided start runs (#5602).
                // In the landscape split it heads the controls column instead (#5490 Design).
                if let firstRunGuide, activeSplit == nil {
                    ToolbarItem(placement: .principal) { FirstRunGuideEyebrow(guide: firstRunGuide) }
                }
                if selectedPane == .timeline,
                   FindInTextPresentation.buttonState(isRecordedAudio: model.selectedItem.isNativeAudio, text: model.selectedItem.text) != .hidden {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { isFindInTextPresented = true } label: {
                            Label(FindInTextPresentation.buttonLabel, systemImage: "magnifyingglass")
                        }
                        // Lime like its neighbours: with no glass behind it (#6022) the default tint would sit on the dark plate.
                        .tint(AppColors.listeningAccent)
                        .accessibilityIdentifier("playback.findInText.button")
                    }
                    .onDarkPlate()
                }
                // Share and ⋯ at the top right of every pane (#5803; Now since #6166, the owner: "bring the share button
                // and 3 dots to the Now tab"). By pane, not by dock, so they stay while the Timeline editor hides the dock
                // and the bar never shifts.
                if activeSplit == nil {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if selectedPane == .now { nowTopRightButtons } else { paneTopRightButtons }
                    }
                    .onDarkPlate()
                }
            }
            .trackedSheet(isPresented: $isFindInTextPresented) {
                FindInTextSheet().environmentObject(model)
            }
            .paperBackSheet(model: model) // the end pill's "Send the paper back" (#5603)
            .scrollDismissesKeyboard(.interactively)
            .trackedSheet(item: $selectedInterjection) { interjection in
                ExperienceMarginDetailView(row: MarginRow(interjection: interjection, itemTitle: model.selectedItem.title, sessionDate: nil))
                    .environmentObject(model)
            }
            .trackedSheet(item: $sourceTextTarget) { target in
                NativeTextPeekView(
                    title: model.selectedItem.title, target: target,
                    text: model.selectedItem.text, chapters: model.selectedItem.chapters
                )
            }
            .trackedSheet(isPresented: $isPlaybackOptionsPresented, onDismiss: performPendingOptionsNavigation) {
                AnyView(NavigationStack {
                    ListeningOptionsColumn {
                        if let noteId = playingSpokenNoteId {
                            SpokenNoteAudioVersionControl(clean: model.spokenNoteClean, noteId: noteId, placement: .listeningOptions)
                        }
                        playbackRateControl
                        mixedAudioControl
                        PlaybackFollowOptionsView()
                        PlaybackPreparedAudioView(
                            fraction: model.renderedFractionForPlayback,
                            isNativeAudio: model.selectedItem.isNativeAudio
                        )
                        ListeningOptionsVoiceRow(row: $readingVoiceRow)
                        onDeviceSpeechGenerationControl
                        reflectionOptions
                        if GoodPartsLabs.offers(labsOn: goodPartsLabsOn, item: model.selectedItem) {
                            FindGoodPartsOptionsRow { closeOptions(to: .findGoodParts) }
                        }
                        // The chatbot paste panel waits for the first session to end (#5873).
                        if model.firstSessionShows(.conversationPanel) { conversation }
                        sessionActionDock
                    }
                    // Cleared first: the row is kept here, past the sheet, and must never show another item's voice while it loads.
                    .task(id: model.snapshot.publisherAudioSource) {
                        readingVoiceRow = nil
                        readingVoiceRow = await ListeningOptionsVoiceRow.load(model: model)
                    }
                    .background(AppColors.listeningBackground)
                    .navigationTitle("Listening options")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { isPlaybackOptionsPresented = false }
                        }
                    }
                }
                .preferredColorScheme(.dark)
                .presentationDetents([.medium, .large]))
            }
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        // The friend's end card counts as the first-Margin prompt: once it shows on the Now pane, the prompt is seen
        // (#3790). The card lives on that pane, so another pane showing never marks it.
        .onChange(of: model.friendListenState, initial: true) { _, _ in
            if selectedPane == .now { model.noteFriendListen() }
        }
        // The first-Margin prompt appears above the header while VoiceOver's focus is usually on the play controls: say so
        // once when it comes into view, without moving focus (#5036). It is drawn only on the Now pane, so "in view" is "due
        // and Now showing"; `initial` covers a screen that opens with it already there, and the flag keeps a trip to the
        // Timeline and back from repeating it. `VoiceOverAnnouncements` decides; VoiceOver off makes the post silent.
        .onChange(of: firstMarginPromptIsInView, initial: true) { _, isInView in
            if let text = VoiceOverAnnouncements.firstMarginPrompt(alreadyAnnounced: firstMarginPromptAnnounced, isInView: isInView) {
                AccessibilityNotification.Announcement(text).post()
                firstMarginPromptAnnounced = true
            }
        }
        .onChange(of: columnPlanKey, initial: true) { _, key in
            if let plan = columnSettler.begin(key: key) {
                heldColumnPlan = plan
            } else {
                columnPlanSettled = false
                heldColumnPlan = nil
                settleColumnPlanSoon()
            }
        }
        // Under the same key the rows still grow (a sleep tag, "Preparing voice…", Return to Source) and a Margin comes
        // up, so every change of the inputs settles again; under one key a part can only give way (`Hold.settle`).
        .onChange(of: columnPlanInputs) { settleColumnPlanSoon() }
        // Whether the Now pane, where the saved card is drawn, is showing: the saved banner and the kept news read it (#5554).
        .onChange(of: selectedPane, initial: true) { _, pane in
            PlaybackPaneVisibility.shared.screenShowing = true
            PlaybackPaneVisibility.shared.nowShowing = pane == .now
        }
        .onDisappear { PlaybackPaneVisibility.shared.screenShowing = false; PlaybackPaneVisibility.shared.nowShowing = false }
        .onChange(of: selectedPane) { _, pane in
            // Now's scroll view is built fresh each time, so a drag or overscroll from the last one is stale (#4816).
            timelinePull.tracker = TimelinePullTracker()
            if pane == .now { model.noteFriendListen() } else { podcastTranscriptOpen = false } // per visit (#6800)
        }
    }

    private var dockPane: PlayerDockLayout.Pane {
        switch selectedPane {
        case .now: .now
        case .timeline: .timeline
        case .margins: .margins
        }
    }

    /// Which dock the pane draws (#5803): the full dock on Now, the compact one on Timeline and Margins.
    private var dockForm: PlayerDockLayout.Form {
        PlayerDockLayout.decide(pane: dockPane, editorHidesDock: timelineDock.hidesDock)
    }

    private var dockIsCompact: Bool { dockForm == .compact }

    /// Return to Source away from the rows: above the compact dock upright, and in Back's row on its side (#6349).
    private var returnsToSourceAboveDock: Bool {
        PlayerDockMarginRows.returnsToSourceAboveDock(
            friendMarginPlaying: model.playingImportedCommentary != nil, compact: dockIsCompact || activeSplit != nil)
    }

    /// Where the Next Margin pill sits (#5623): in its lane over the compact dock upright (`NextMarginPillLane`, #5803);
    /// on its side, on Timeline and Margins, where the column's plan puts it; and otherwise floating over the pane's
    /// bottom right. Nil (no pill) for the main-loop turn a new key waits for the column's heights.
    private var pillPlacement: PlayerPillPlacement? {
        guard activeSplit != nil else {
            return PlayerPillPlacement.decide(pane: dockPane, isSplit: false, dockIsCompact: dockIsCompact, columnRoom: 0)
        }
        guard dockIsCompact else { return .overPane }
        return columnPlanSettled ? heldColumnPlan?.pill : nil
    }

    private var pillFloatsOverPane: Bool { pillPlacement == .overPane }

    /// Whether the floating pill is mounted over the pane: one value for the overlay and for the end line's Share
    /// (#6166 audit on 4b667f7), so the end line never gives way to a pill that isn't drawn.
    private var pillDrawnOverPane: Bool {
        pillFloatsOverPane && !timelineDock.hidesDock && !(selectedPane == .now && nowBandShowsBackToPlaying)
    }

    private var pillInColumnLane: Bool { pillPlacement == .columnLane && NextMarginPill.isShowing(model: model) }

    /// What the column's plan is decided for; a new key waits for the column's new heights.
    private var columnPlanKey: PlayerSplitColumnPlan.Key {
        let titleMode = PlaybackTitleMode.choose(cardSlotHeld: keepsCardRoom)
        return PlayerSplitColumnPlan.Key(
            pane: dockPane, isSplit: activeSplit != nil,
            textSize: DynamicTypeSize.allCases.firstIndex(of: dynamicTypeSize) ?? 0,
            title: model.playbackItemHeaderTitle, compactTitle: titleMode == .compact, guidedStart: firstRunGuide != nil)
    }

    /// The column's measured heights, in whole points. The rows are measured without the lane; Now's row is taken out of
    /// them while it is drawn, so the core is the same folded or not; the title's heights come from TextKit.
    private var columnPlanInputs: PlayerSplitColumnPlan.Inputs {
        let onNow = dockPane == .now
        let rowWithGap = splitNowRowSize.height + PlaybackPositionSlider.rowGapOverlap
        let rowDrawn = onNow && activeSplit != nil && !(heldColumnPlan?.nowFolded ?? false)
        let titles = splitColumnTitleHeights
        return PlayerSplitColumnPlan.Inputs(
            column: Double(splitColumnHeight.rounded()), eyebrow: Double(splitEyebrowHeight.rounded(.up)),
            core: Double((splitDockHeight - (rowDrawn ? rowWithGap : 0)).rounded(.up)),
            nowRow: onNow ? Double(rowWithGap.rounded(.up)) : 0,
            nowRowFitsWidth: !onNow || splitNowRowSize.width <= CGFloat(activeSplit?.columnWidth ?? 0) + 0.5,
            titleOnly: titles.titleOnly.map(Double.init), titleWithShow: titles.titleWithShow.map(Double.init),
            marginAhead: NextMarginPill.isShowing(model: model))
    }

    /// Settles a key `begin` left open, and every change of the inputs, on the next turn of the main loop: the column's
    /// heights for a change arrive in the layout that follows it, not in the update that made it.
    ///
    /// Only one settle is queued at a time; it reads the key and the inputs when it runs, so a change while it waits is
    /// in it. Only a settle after a later delivered layout pass can confirm the plan (`PlayerSplitColumnPlan.Settler`):
    /// two settles that read one layout agree whether its heights are stale or not (audits on 342df1f and 81b9ff5).
    private func settleColumnPlanSoon() {
        guard !columnSettleQueued else { return }
        columnSettleQueued = true
        Task { @MainActor in
            columnSettleQueued = false
            guard let plan = columnSettler.settle(key: columnPlanKey, inputs: columnPlanInputs) else { return }
            heldColumnPlan = plan
            columnPlanSettled = true
            // A provisional plan settles again once its own layout has been delivered: the probe's geometry action.
            if columnSettler.wantsSettleAfterLayout, !columnLayoutProbePending {
                columnLayoutProbePending = true
                columnLayoutProbe &+= 1
            }
        }
    }

    /// A clear sliver in the column's background, 0 or 1 pt wide with `columnLayoutProbe`: its width changes in the layout
    /// pass after each request, so its geometry action runs only once that pass is delivered, with the column's heights
    /// from it (#5623, audit on 81b9ff5).
    private var columnLayoutProbeView: some View {
        Color.clear
            .frame(width: CGFloat(columnLayoutProbe & 1), height: 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                columnLayoutProbePending = false
                columnSettler.layoutPassed()
                settleColumnPlanSoon()
            }
            .accessibilityHidden(true)
    }

    /// The pane switch, the dock's bottom row on every pane, so it never jumps when the dock folds (#5803). It is pinned
    /// under the full dock's scroll at accessibility sizes, so a listener with large text can always reach Timeline and
    /// Margins (#5458), and joins the scroll as its last row only while the dock gives way to a card (#5483).
    private var dockPaneSwitch: some View {
        PlaybackPaneSwitchView(selection: paneSelection, friends: friendMargins)
            .id("playback.timeline")
            .padding(.top, CGFloat(PlayerDockLayout.marginRowToSwitch))
    }

    /// Spacing only is tightened (owner, 2026-10-13): the rows, their order and their controls stay as approved, so
    /// the dock is about 40% of a 6.1-inch phone and still leaves the Now pane half of an iPhone SE (#1475). On Timeline
    /// and Margins it folds to the compact dock (#5803): one dock whose rows change, with the switch at its bottom
    /// throughout, and the transport moving and shrinking between the two (`transportNamespace`).
    private var playbackControls: some View {
        VStack(spacing: 0) {
            if dockIsCompact, returnsToSourceAboveDock || NextMarginPill.isShowing(model: model) {
                NextMarginPillLane(returnsToSource: returnsToSourceAboveDock)
            }
            dockBody
                // The compact dock's progress line spans the whole width, so its rows keep their own sides.
                .padding(.horizontal, dockIsCompact ? 0 : 22)
                .padding(.top, dockIsCompact ? 0 : Self.dockTopPadding)
                .padding(.bottom, Self.dockBottomPadding)
                .overlay(alignment: .top) {
                    if !dockIsCompact { Rectangle().fill(Self.dockHairline).frame(height: 1) }
                }
        }
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        // Opaque across the whole inset, wider than the rows on an iPad, and on down to the window's bottom: at
        // accessibility5 the inset measures about 23 pt taller than the rows it places, centring them, and the list
        // showed through under the switch (branch-t3 on 1959402 and cf9d0df, iPhone SE). Only downward, so the list
        // above the dock's top edge stays in view.
        .background(alignment: .top) {
            AppColors.listeningBackground
                .padding(.bottom, -Self.dockBackgroundOverhang)
                .accessibilityHidden(true)
        }
        .motionAnimation(.spring(duration: 0.3, bounce: 0), value: dockIsCompact)
        // The Next Margin pill's lane fades in and out with no slide (#5803 Design); without an animation of its own the
        // lane and the list's bottom snapped in one step whenever the pill came or went.
        .motionAnimation(.easeInOut(duration: 0.2), value: dockIsCompact && NextMarginPill.isShowing(model: model))
        .motionAnimation(.easeInOut(duration: 0.2), value: returnsToSourceAboveDock)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.controls")
    }

    /// Now's rows or the compact rows, bounded at accessibility sizes on Now only (#1933): the compact rows are short
    /// enough at every size. The switch under them comes out of the cap.
    private var dockBody: some View {
        Group {
            if dockIsCompact {
                AnyView(compactDock).transition(.opacity)
            } else {
                AnyView(dockRows).transition(.opacity)
            }
        }
        .boundedScrollDock(
            dynamicTypeSize.isAccessibilitySize && !dockIsCompact,
            spacing: pinsProgressAtDockTop && !dockIsCompact ? PlaybackPositionSlider.rowGapOverlap : 0,
            outsideHeight: Self.dockTopPadding + Self.dockBottomPadding,
            // In a short window a card pinned at the top (a friend's Margin with Listen and Dismiss) gets the room and
            // the dock shrinks to play/pause; without one a little of the Now pane stays, down to play/pause (#5483). For the
            // whole of an item with a friend's card, so the dock never changes height when the card comes (#7112).
            cardShowing: showsCardRoom, reserve: CGFloat(BoundedDockHeight.nowPaneReserve),
            availableHeight: paneAreaHeight
        ) {
            // The progress bar and both times are pinned at the dock's top at accessibility sizes, so they never scroll
            // away (#5898). In the scrolling rows, Mark complete arriving at three quarters of an item made them taller
            // than the dock, and resting at the bottom hid the bar on an iPhone SE at accessibility3 and 5. The chapter
            // row stays a scroll up, as #1933 chose.
            if pinsProgressAtDockTop && !dockIsCompact { playbackPosition.dockPinnedUnderHeader() }
        } footer: {
            dockPaneSwitch.padding(.horizontal, dockIsCompact ? 22 : 0)
        }
    }

    /// Timeline's and Margins' dock (#5803): the progress line, the time with the transport, and Add a Margin.
    private var compactDock: some View {
        PlaybackCompactDock(time: compactTime, openNow: { selectedPane = .now }) {
            playbackTransport(spacing: CGFloat(PlayerDockLayout.compactTransportSpacing))
                .environment(\.playerCompactTransport, true)
        } marginRow: {
            dockMarginRows(compact: true)
        }
    }

    /// The compact dock's time: the media's "30:25 / 41:36", an article's "49% · 6m left", or the percent bar's figures,
    /// whichever Now's scrubber shows; and the start's status ("Preparing voice…") in its place while it lasts.
    ///
    /// The status takes the short words the mini player uses ("Voice didn't start"): it is drawn in the time's own room so
    /// it moves no control (#6479), and the full give-up words come with Retry in the banner (`PlaybackStartGaveUp`).
    private var compactTime: PlaybackCompactTime {
        let status = model.miniPlayerStartSlotText
        if model.isMediaPlaybackSnapshot, mediaDurationMs > 0 {
            let elapsed = Int(canonicalMediaSeconds * 1_000)
            return PlaybackCompactTime(
                text: PlayerDockLayout.mediaTime(elapsedMs: elapsed, durationMs: mediaDurationMs),
                spoken: PlayerDockLayout.mediaTimeSpoken(elapsedMs: elapsed, durationMs: mediaDurationMs),
                fraction: Double(elapsed) / Double(mediaDurationMs), status: status)
        }
        if !model.isMediaPlaybackSnapshot, textLength > 0, model.canShowFullPlaybackScrubber {
            return PlaybackCompactTime(
                text: PlayerDockLayout.textTime(percent: textScrubberPercent, remaining: textTimeEstimate?.compactRemainingText),
                spoken: textTimeEstimate?.scrubberAccessibilityValue(percent: textScrubberPercent) ?? "\(textScrubberPercent) percent",
                fraction: canonicalTextOffset / Double(textLength), status: status)
        }
        // The bar's own end label is "100%" with no estimate, so only an estimate's time left joins the percent.
        let percent = model.displayPlaybackProgressPercent
        let estimate = model.isMediaPlaybackSnapshot ? nil : textTimeEstimate
        let labels = PlaybackProgressBarLabels(percent: percent, estimate: estimate)
        return PlaybackCompactTime(
            text: PlayerDockLayout.textTime(percent: percent, remaining: estimate?.compactRemainingText),
            spoken: labels.accessibilityValue, fraction: Double(percent) / 100, status: status)
    }

    /// The dock's rows under the pane switch, from the chapter row to Add a Margin: under the pane in the stacked layout,
    /// and in the landscape split's controls column (#5490).
    private var dockRows: some View {
        // The scrubber's 44 pt bar reaches into the gaps either side of it (`PlaybackPositionSlider.rowGapOverlap`).
        VStack(spacing: PlaybackPositionSlider.rowGapOverlap) {
            // On its side the chapter row's own line is gone: its controls sit at the ends of the transport (#5623 Design).
            if activeSplit == nil {
                PlaybackChapterRowView(
                    title: model.playbackChapterHeaderTitle,
                    sourceTitle: model.playbackItemHeaderTitle,
                    backward: model.chapterRowBackwardControl,
                    forward: model.chapterRowForwardControl,
                    backwardSpeech: model.chapterRowBackwardSpeech,
                    forwardSpeech: model.chapterRowForwardSpeech,
                    skimLocked: model.snapshot.isRecording,
                    waitingText: model.playbackStartSlotText, // "Preparing voice…", or why a start ended without sound (#5905)
                    startGaveUp: model.playbackStartGaveUp,
                    showItem: model.openCurrentPlaybackItem,
                    nextChapter: model.nextChapterFromChapterRow,
                    skimBackward: model.skimBackward,
                    skimForward: model.skimForward,
                    playNextItem: { [queuedNext = model.chapterRowForwardControl == .playNextItem ? model.chapterRowQueuedNextId : nil] in
                        if let queuedNext { model.playNextQueuedItem(expectedId: queuedNext) }
                    }
                )
            }
            // At accessibility sizes in the stacked dock the progress bar and times are pinned at the dock's top
            // instead (`dockBody`, #5898).
            // In the landscape split's column the bar, its times and every row under it stay in view when they fit, and
            // otherwise the bar rests at the column's top: keeping only the transport left the bar and times above the
            // scroll's top once Mark complete showed (#5968).
            // On its side the start's status ("Preparing voice…") takes the times' place while it lasts (#5623 Design §5).
            if !pinsProgressAtDockTop {
                playbackPosition
                    .environment(\.playbackScrubberStatus, splitScrubberStatus)
                    .dockKeepsInView(activeSplit != nil)
            }
            // At large text in a short landscape window, the transport and every row under it stay in view (#5458).
            // Upright, speed and Next in queue flank the transport and no row sits under it (#6166): Library is Back,
            // Share and ⋯ are at the top right, and Export and Share come in with Mark complete under Add a Margin.
            // While a friend's Margin plays, the Margin row is the kept one instead (#6157, Test Desk on 6592e6e at AX5):
            // the dock gives way to her card (#5483) down to one row's height, and that row must be the way to answer
            // her. Her card's Skip this Margin stops her voice meanwhile. Where play/pause and that row both fit with the
            // card, play/pause stays in view over it (#7062); in a shorter window the transport is a scroll up.
            playbackTransport(skim: activeSplit != nil, flanks: activeSplit == nil)
                .dockKeepsInView(activeSplit == nil && !keepsMarginRowInView, preferred: keepsMarginRowInView)
                .dockRowStartsHere()
            if activeSplit != nil, !nowRowFolded {
                splitNowRow
            }
            // On its side Mark complete is in Now's row, or in ⋯ once the row folds, never a row of its own (#5976).
            if keepsMarginRowInView {
                VStack(spacing: PlaybackPositionSlider.rowGapOverlap) { dockMarginRows(compact: false) }.dockKeepsInView()
            } else {
                dockMarginRows(compact: activeSplit != nil)
            }
        }
    }

    /// The stacked dock keeps Record and the pencil in view, not the transport, while a friend's Margin plays (#6157).
    private var keepsMarginRowInView: Bool { activeSplit == nil && model.playingImportedCommentary != nil }

    /// Whether Now's own row is folded into ⋯ on its side (#5623).
    private var nowRowFolded: Bool { activeSplit != nil && dockPane == .now && (heldColumnPlan?.nowFolded ?? false) }

    /// Now's own row on its side (#5623 Design): speed, Export, and Mark complete once it is offered, one centred row, so
    /// Mark complete arriving at three quarters never grows the column. Library is Back, and Share and More are beside
    /// Back, so none is drawn here. One Share and one Export per pane (#5601): with this row drawn, ⋯ leaves them out.
    private var splitNowRow: some View {
        PlaybackSecondaryControlsRow(spacing: 20) {
            playbackRateButton
            playbackExportButton(words: true)
            if markCompleteOffered {
                PlaybackMarkCompleteButton(presence: model.playbackCompletionPresence)
            } else if markCompleteRoomHeld {
                // A friend's Margin takes Mark complete away for its length; its room stays, so speed and Export
                // don't slide along the centred row (#6349).
                PlaybackMarkCompleteButton(presence: .offered).hidden()
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.splitNowRow")
    }

    /// Now's row as measured: the same words, "Mark complete" always counted, never drawn or spoken. Its height and width
    /// decide whether the row folds (`PlayerSplitColumnPlan`), and they don't change when Mark complete is offered.
    private var splitNowRowMeasure: some View {
        PlaybackSecondaryControlsRow(spacing: 20) {
            playbackRateButton
            playbackExportButton(words: true)
            Label("Mark complete", systemImage: "checkmark.circle").minimumTapTarget()
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { splitNowRowSize = $0 }
    }

    /// Whether Mark complete is offered where it is drawn on its own (Now's row, the ⋯): never once finished, while a
    /// friend's Margin plays, or on the Skim bridge, as the upright dock's Margin rows decide (#5623 review).
    private var markCompleteOffered: Bool {
        model.playingImportedCommentary == nil && markCompleteDue
    }

    private var markCompleteRoomHeld: Bool { model.playingImportedCommentary != nil && markCompleteDue }

    private var markCompleteDue: Bool {
        model.snapshot.phase != .finished && model.snapshot.skimBridgeState == nil
            && model.playbackCompletionPresence == .offered
    }

    /// On its side, the chapter row's waiting text ("Preparing voice…", or why a start gave up, #5905), drawn by the
    /// scrubber row in the times' place while it lasts (#5623 Design §5). Nil upright, where the chapter row carries it.
    private var splitScrubberStatus: PlaybackScrubberStatus? {
        guard activeSplit != nil, let text = model.playbackStartSlotText else { return nil }
        return PlaybackScrubberStatus(text: text, gaveUp: model.playbackStartGaveUp)
    }

    /// Add a Margin with the pencil, and under it on Now the end line (Mark complete, Export, Share; #6166), or Return to
    /// Source in that line's room while a friend's Margin plays (#6349: a row of its own pushed Add a Margin). The row stays while a friend's Margin plays, so the listener can answer it
    /// (#6157, the owner's 2026-10-25 call that a Margin made then is a reply); only Skim, which refuses Margins, puts
    /// Return to Source in the row's place. The compact dock draws the same rows without the end line, whose controls
    /// are in its ⋯ (#5803); the diagnostics stay mounted (#2968). `PlayerDockMarginRows` decides the rows.
    @ViewBuilder
    private func dockMarginRows(compact: Bool) -> some View {
        let rows = PlayerDockMarginRows.rows(
            friendMarginPlaying: model.playingImportedCommentary != nil,
            skimPlaying: model.snapshot.skimBridgeState != nil,
            finished: model.snapshot.phase == .finished,
            compact: compact)
        if rows.contains(.returnFromSkimButton) {
            Button {
                model.returnFromSkim()
            } label: {
                Text("Return to Source").frame(maxWidth: .infinity)
            }
            .buttonStyle(InterjectButtonStyle())
            .accessibilityIdentifier("playback.skim.return.button")
        }
        if rows.contains(.addMargin) {
            if model.playingImportedCommentary == nil && model.snapshot.phase != .finished {
                // Computed here, where the screen follows the playback clock; the diagnostics sit behind a row that
                // is always there, because a button that shows nothing gets no appear or change callbacks (#2968).
                let completion = model.playbackCompletionPresence
                marginRow.background { PlaybackMarkCompleteDiagnostics(presence: completion) }
                if rows.contains(.markComplete) { nowEndLineSlot(nowEndLine(completion: completion)) }
            } else {
                // #142: once finished, the same spoken + written row as during playback, so the flow is finish, add a
                // recap Margin, then Export or Share on the end line under it (#6166).
                marginRow.dockNeedsInView()
                if rows.contains(.returnToSourceLine) {
                    nowEndLineSlot(nowEndLine(completion: .notYet), returnsToSource: true)
                } else if model.snapshot.phase == .finished, !compact {
                    nowEndLineSlot(nowEndLine(completion: .notYet))
                }
            }
        }
    }

    /// What Now's end line draws (#6166, `PlayerNowControls.endLine`): nothing before Mark complete is offered, then Mark
    /// complete, Export and Share together, Export and Share staying once it is tapped and once the item finishes. While
    /// the floating pill is the end-of-item share callout (#6157), the line leaves its Share out: one share prompt.
    private func nowEndLine(completion: PlaybackCompletionOffer.Presence) -> PlayerNowControls.EndLine {
        PlayerNowControls.endLine(
            completion: completion, finished: model.snapshot.phase == .finished, compact: activeSplit != nil,
            friendMarginPlaying: model.playingImportedCommentary != nil,
            skimPlaying: model.snapshot.skimBridgeState != nil, pillIsShareCallout: endSharePillShowing)
    }

    /// Whether the floating Margins pill is on screen as its end-of-item share callout (#6157): mounted over this pane
    /// (`pillDrawnOverPane`, the overlay's own test) and in its `.share` shape, as `NextMarginPill` decides.
    private var endSharePillShowing: Bool {
        guard pillDrawnOverPane, !model.recordingNavigationIsLocked else { return false }
        if case .share = MarginsTabSource(model: model).pillState(model: model) { return true }
        return false
    }

    /// The end line under Add a Margin on Now (#6166): "Mark complete", then Export and Share, which the owner asked to
    /// "come with it". Words at the standard sizes, where all three fit an iPhone SE; above them Export and Share are
    /// 44 pt icons (VoiceOver still says "Export" and "Share Margins") and the line stops growing at the largest of
    /// accessibility1, 2 and 3 where "Mark complete" stays on one line beside them (#5970, `endLineTextSize`): on an
    /// iPhone SE at accessibility5 its two-line wrap at accessibility3 hid the line under the pane switch. Where no size
    /// fits, accessibility1 and the words may wrap rather than be cut. Fixed layouts, not ViewThatFits: the bounded dock
    /// measures its rows.
    ///
    /// The line keeps the room of all three from the first moment of the item (#6479): Mark complete arriving at three
    /// quarters, with Export and Share, rose Add a Margin and the pencil a row under the listener's finger mid-listen. Now
    /// the room is empty until then and nothing above it moves; a dock taller by one quiet row is the cost.
    private func nowEndLineSlot(_ line: PlayerNowControls.EndLine, returnsToSource: Bool = false) -> some View {
        KeepsRoom(alignment: returnsToSource ? .top : .center) {
            nowEndLineView(.fullRoom)
        } content: {
            if returnsToSource {
                // One line at the end line's own size cap, so it is never taller than the room, and at the room's top: on an
                // iPhone SE at the largest text the dock cuts the room's end (#7111, #7112).
                ReturnToSourceButton(
                    largestTextSize: dynamicTypeSize <= .large
                        ? PlaybackSecondaryControlsRow<EmptyView>.largestTypeSize : endLineTextSize.size,
                    lineLimit: 1)
            } else {
                nowEndLineView(line)
            }
        }
    }

    @ViewBuilder
    private func nowEndLineView(_ line: PlayerNowControls.EndLine) -> some View {
        if !line.isEmpty {
            let words = dynamicTypeSize <= .large
            let textSize = endLineTextSize
            HStack(spacing: words ? 20 : CGFloat(PlayerNowControls.endLineIconSpacing)) {
                if line.markComplete {
                    // At accessibility sizes the line's size is chosen so "Mark complete" fits on one line (#5970). Where
                    // no size does, it may take two: on an iPhone SE at accessibility3 the 212 pt beside the two icons cut
                    // it to "Mark comp…" even at the 0.8 scale floor (Test Desk on 5917961). Its own line limit wins over
                    // the line's one; it is laid out first so the icons keep their 44 pt and the words wrap, not shrink.
                    PlaybackMarkCompleteButton(presence: .offered)
                        .lineLimit(words || textSize.oneLine ? 1 : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
                if line.export { playbackExportButton(words: words) }
                if line.share { playbackShareButton(words: words, onEndLine: true) }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .dynamicTypeSize(...(words ? PlaybackSecondaryControlsRow<EmptyView>.largestTypeSize : textSize.size))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("playback.endLine")
        }
    }

    /// The end line's text size cap above the Large size (#5970, `PlaybackEndLineTextSize`). Its width comes from the
    /// screen's geometry, never the line's own frame, so it is known on the first layout, and it depends only on that
    /// width (the line always keeps the room of all three controls), so the line's height holds through a listen: the
    /// landscape split's column, or upright the dock's width (at most 620 pt) less its 22 pt sides.
    private var endLineTextSize: (size: DynamicTypeSize, oneLine: Bool) {
        let window = layoutWindow
        let rowWidth = activeSplit.map(\.columnWidth)
            ?? Double(min(window.width - window.leading - window.trailing, 620) - 44)
        return PlaybackEndLineTextSize.cap(rowWidth: rowWidth)
    }

    /// The line along the dock's top, and between the landscape split's column and pane (#5490): one colour, one use.
    private static let dockHairline = Color.white.opacity(0.18)

    /// Whether the progress bar and times are pinned under the pane switch (#5898): in the stacked dock at accessibility
    /// sizes, but not in a short landscape window. There a header taller by the bar comes out of the Now pane's reserve
    /// once the rows are at their floor, and Back to playing covered the page again on an iPhone SE (#5483, #5514; audit
    /// on 0639335). The landscape split's column (#5490) has no pinned header, so the bar stays in its rows.
    private var pinsProgressAtDockTop: Bool {
        activeSplit == nil && dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact
    }
    private static let dockTopPadding: CGFloat = 6
    private static let dockBottomPadding: CGFloat = 2
    /// How far the dock's background reaches below its rows, past any gap the bottom inset leaves under them.
    private static let dockBackgroundOverhang: CGFloat = 80

    private var playbackRateButton: some View {
        Button(action: model.cyclePlaybackRate) {
            Text(model.compactPlaybackRateDescription).minimumTapTarget()
        }
        .accessibilityLabel("Playback speed, \(model.compactPlaybackRateDescription)")
        .accessibilityIdentifier("playback.rate.button")
    }

    /// Add a Margin (spoken) with the pencil (written) beside it.
    private var marginRow: some View {
        MarginAddButtons(record: model.beginInterjection,
                         write: model.beginWrittenMargin,
                         recordIdentifier: "playback.interject.button",
                         writeIdentifier: "playback.write.button",
                         isDisabled: !model.hasActiveSession,
                         ringsRecord: firstMarginPromptIsInView,
                         mark: { model.markThisPlace() },
                         // The week's audio is the listener's own Margins, so there is nothing of a source to mark.
                         markDisabled: model.snapshot.itemId.map(ListenBackItem.isListenBack(itemId:)) ?? false)
    }

    /// Share without opening More (#1507): the Share Margins sheet opens on its review, so Share here and Share
    /// there are two taps to the iOS share sheet. The arrow at the top right of every pane (#5803, Now since #6166), and
    /// the one more Share the owner asked for at the end of an item, on Now's end line beside Mark complete (#6166).
    /// `scripts/tests/test_playback_one_share.py` allows no other Share on the player.
    private func playbackShareButton(words: Bool, onEndLine: Bool = false) -> some View {
        Button(action: model.openPlaybackShare) {
            if words {
                Label("Share", systemImage: "square.and.arrow.up").minimumTapTarget()
            } else {
                Image(systemName: "square.and.arrow.up")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Share Margins")
        .accessibilityHint("Opens the review of the Margins here, with Share ready")
        // Its own name on the end line, so a test or a script can tell the end's Share from the top right's.
        .accessibilityIdentifier(onEndLine ? Self.endLineShareIdentifier : "playback.shareMargins.button")
        // A touch and hold at accessibility sizes shows the name, not the bare arrow (#5753).
        .accessibilityShowsLargeContentViewer { Label("Share Margins", systemImage: "square.and.arrow.up") }
    }

    /// Export on Now's end line (#6166), from the point where Mark complete is offered to the end; before that Now's
    /// Export is the ⋯'s item (`playbackExportMenuItem`), so each pane has one Export door at a time (#5601). Opened
    /// here, Export's leading button reads Back and returns to this screen. Dimmed, not hidden, with no active session.
    private func playbackExportButton(words: Bool) -> some View {
        Button { model.openExport(returningToPlayback: true) } label: {
            if words {
                Label("Export", systemImage: "doc.text").minimumTapTarget()
            } else {
                Image(systemName: "doc.text")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(!model.hasActiveSession)
        .accessibilityLabel("Export")
        .accessibilityHint("Opens Export, to save a Markdown or JSON file of this listen")
        .accessibilityIdentifier("playback.export.button")
        // A touch and hold at accessibility sizes shows the name, not the bare symbol (#5753).
        .accessibilityShowsLargeContentViewer { Label("Export", systemImage: "doc.text") }
    }

    /// The player's Export as an item of the ⋯ on Timeline and Margins (#5803): the same action and rule as the row's
    /// `playbackExportButton`, which those panes don't draw. Each pane has one Export door (#5601).
    private func playbackExportMenuItem() -> some View {
        Button { model.openExport(returningToPlayback: true) } label: {
            Label("Export", systemImage: "doc.text")
        }
        .disabled(!model.hasActiveSession)
        .accessibilityHint("Opens Export, to save a Markdown or JSON file of this listen")
        .accessibilityIdentifier("playback.paneMenu.export")
    }

    /// Share and ⋯ at the top right of Timeline and Margins (#5803), and beside Back in the landscape split's column on
    /// every pane (#5623). Share is always shown, as on Now, with Now's alert when there is nothing to share, so no sharing
    /// control is hidden and the bar never shifts. The ⋯ holds speed, Next in queue, Export, Mark complete and Listening
    /// options; on Now on its side, while Now's own row draws speed, Export and Mark complete, it leaves those out.
    @ViewBuilder
    private var paneTopRightButtons: some View {
        playbackShareButton(words: false)
            .tint(AppColors.listeningAccent)
        let queueSkip = model.queueSkipControl
        let queuedId = queueSkip != .hidden ? model.chapterRowQueuedNextId : nil
        PlaybackPaneMenu(
            queuedNext: queuedId.map { id in
                (title: model.queuedTitle(id), isDisabled: queueSkip == .disabled,
                 play: { model.playNextQueuedItem(expectedId: id) })
            },
            markCompleteOffered: markCompleteOffered,
            includesNowRowItems: !(activeSplit != nil && dockPane == .now && !nowRowFolded),
            openListeningOptions: { isPlaybackOptionsPresented = true }
        ) {
            playbackExportMenuItem()
        }
        .tint(AppColors.listeningAccent)
    }

    /// Share and ⋯ at the top right of Now, upright (#6166), drawn as Timeline and Margins draw theirs. Speed and Next in
    /// queue flank the transport and Mark complete is in the dock, so the ⋯ holds Export (until the end line draws it)
    /// and Listening options.
    @ViewBuilder
    private var nowTopRightButtons: some View {
        playbackShareButton(words: false)
            .tint(AppColors.listeningAccent)
        PlaybackPaneMenu(
            queuedNext: nil, markCompleteOffered: false,
            includesSpeed: false,
            includesExport: PlayerNowControls.menuIncludesExport(endLine: nowEndLine(completion: model.playbackCompletionPresence)),
            includesMarkComplete: false,
            openListeningOptions: { isPlaybackOptionsPresented = true }
        ) {
            playbackExportMenuItem()
        }
        .tint(AppColors.listeningAccent)
    }

    @ViewBuilder
    private var recentMarginPreview: some View {
        let notes = model.selectedItem.interjections.filter { $0.status == "active" }.suffix(2)
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recent Margins")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.watchSecondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(notes)) { note in
                    recentMarginRow(note)
                }
            }
        }
    }

    /// One of the last two Margins under the player. The star (#4173) sits at the trailing end of the place line, outside the
    /// button that opens the detail sheet, so the words keep the full width. Only a Margin Share can send has one.
    @ViewBuilder
    private func recentMarginRow(_ note: Interjection) -> some View {
        let star = PlaybackMarginRowView.Star.ownMargin(note, place: .now, model: model)
        let preview = PlaybackMarginPreview.text(displayText: note.displayText, cleanedTranscript: note.cleanedTranscript,
                                                 transcript: note.transcript, transcriptionStatus: note.transcriptionStatus,
                                                 captureKind: note.captureKind)
        let details = { (headerInset: CGFloat) in Button { selectedInterjection = note } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(recentMarginCaption(note, isStarred: star?.isStarred == true))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppColors.watchSecondary)
                    .marginHeaderLine(trailingInset: headerInset)
                Text(preview)
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) { Rectangle().fill(AppColors.captureBackground).frame(width: 2) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playback.now.recent.\(note.id)") }
        if let star {
            let starButton = MarginShareStarButton(
                isStarred: star.isStarred,
                title: preview,
                identifier: "playback.now.recent.\(note.id).star", action: star.action)
            // The words take the full width; the star sits at the end of the place line, as on the other Margin rows.
            MarginControlsInHeader { details($0) } controls: { starButton }
        } else {
            details(0)
        }
    }

    private func recentMarginCaption(_ note: Interjection, isStarred: Bool) -> String {
        let place = InterjectionPositionPresentation.detailDescription(for: note, durationMs: model.snapshot.currentPlaybackDurationMs)
        return isStarred ? "\(place) · Starred" : place
    }

    @ViewBuilder
    private var reflectionOptions: some View {
        if model.aiSummaryExperienceAvailable {
            Button(action: model.summarize) {
                Label(model.summaryActionTitle, systemImage: "sparkles")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(!model.canSummarizeInterjections || model.isSummarizingInterjections)
            .accessibilityIdentifier("playback.summary.button")
        }
        Button {
            closeOptions(to: .margins)
        } label: {
            Label("Margins", systemImage: "quote.bubble").frame(minHeight: 44).contentShape(Rectangle())
        }
    }

    private var sessionActionDock: some View {
        ListeningOptionsActionDock(
            showDetails: { closeOptions(to: .item) },
            showTimeline: openTimeline
        )
    }

    private func openTimeline() {
        if isPlaybackOptionsPresented {
            closeOptions(to: .timeline)
            return
        }
        selectedPane = .timeline
    }

    private func closeOptions(to destination: OptionsDestination) {
        pendingOptionsDestination = destination
        isPlaybackOptionsPresented = false
    }

    private func performPendingOptionsNavigation() {
        guard let destination = pendingOptionsDestination else { return }
        pendingOptionsDestination = nil
        switch destination {
        case .item: model.openCurrentPlaybackItem()
        case .timeline: openTimeline()
        case .margins: model.openMargins()
        case .sourceText: openSourceText()
        case .findGoodParts: model.openFindGoodParts()
        }
    }

    /// #1547: the button sits in the More sheet, so close it first, then resolve the playhead when the
    /// reader opens. The target is the sheet's item, so the reader can't open with a stale offset.
    private func openSourceText() {
        if isPlaybackOptionsPresented {
            closeOptions(to: .sourceText)
            return
        }
        sourceTextTarget = PlaybackTextReaderTarget.resolve(
            text: model.selectedItem.text,
            chapters: model.selectedItem.chapters,
            offset: model.snapshot.currentTextStart,
            fallbackChapterId: model.currentChapter?.id
        )
    }

    @ViewBuilder
    private var capturePermissionRecovery: some View {
        if model.recordingPermissionDenied {
            VStack(alignment: .leading, spacing: 10) {
                Label("Microphone access is unavailable", systemImage: "mic.slash")
                    .font(.headline)
                Text("You can write a Margin, or enable microphone access in Settings.")
                    .font(.subheadline)
                ViewThatFits(in: .horizontal) {
                    HStack { permissionRecoveryActions }
                    VStack(alignment: .leading) { permissionRecoveryActions }
                }
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var permissionRecoveryActions: some View {
        Button("Write instead", systemImage: "square.and.pencil", action: model.beginWrittenMargin)
            .accessibilityIdentifier("playback.permission.write.button")
        Button("Open Settings", systemImage: "gearshape") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }

    private var timelineLaunchCard: some View {
        ProductPanel {
            VStack(alignment: .leading, spacing: 12) {
                Label("Timeline", systemImage: "list.bullet.rectangle")
                    .font(.system(.title2, design: .serif).weight(.semibold))
                Text("Review source structure, your Margins, and eligible session reflections without crowding the listening controls.")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                Button(action: { model.openTimeline() }) {
                    Label("Open Timeline", systemImage: "arrow.right")
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("timeline.section")
            }
        }
    }

    @ViewBuilder
    private var importedCommentaryControl: some View {
        // The playing and waiting Margin is on the pinned card (#3220); only the auto-play switch is left here.
        if model.hasEnabledImportedCommentary {
            let isOn = Binding(
                get: { model.importedCommentaryAutoPlayEnabled },
                set: { enabled in
                    model.setImportedCommentaryAutoPlayEnabled(enabled)
                }
            )
            let caption = FriendArrivalWords.autoPlayCaption(isOn: model.importedCommentaryAutoPlayEnabled)
            // On its side under a card, the row is the one page row kept clear of Next Margin (#5490 Design ruling of
            // 2026-12-22, comment 7940859516): its words stop at xLarge so the label takes two lines, and the caption
            // is not drawn; its words become the switch's hint. The label is not renamed.
            let underCard = nowHeaderGivesWayToCard
            Group {
                if activeSplit != nil {
                    // On its side the switch sits level with the label's first line, not centred on it, so under a
                    // resting card it stays in the band above Next Margin even when the label wraps (Test Desk on
                    // 0947c07: centred on three lines at accessibility5 it ran 3 pt under the pill). The words beside it
                    // are drawn only; the switch carries the label for VoiceOver and Voice Control, so the row is still
                    // one control, and its accessibility frame is the switch's.
                    HStack(alignment: .top, spacing: 12) {
                        Text(FriendArrivalWords.autoPlayLabel)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                        Toggle(FriendArrivalWords.autoPlayLabel, isOn: isOn)
                            .labelsHidden()
                            .accessibilityHint(underCard ? Text(caption) : Text(""))
                            .accessibilityIdentifier("importedCommentary.autoPlay")
                    }
                } else {
                    Toggle(FriendArrivalWords.autoPlayLabel, isOn: isOn)
                        .accessibilityIdentifier("importedCommentary.autoPlay")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .tint(AppColors.accent)
            .padding(.horizontal, 4)
            // On its side the row's words stop at xxxLarge, as the Margin rows do, and at xLarge under a card, so the
            // room a resting card leaves for it (`PlayerSplitLayout.pageRowUnderCard`) holds at every size.
            .dynamicTypeSize(...(underCard ? DynamicTypeSize.xLarge : DynamicTypeSize.paneRange(onItsSide: activeSplit != nil).upperBound))
            if !underCard {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .dynamicTypeSize(DynamicTypeSize.paneRange(onItsSide: activeSplit != nil))
                    .accessibilityIdentifier("importedCommentary.autoPlayCaption")
            }
        }
    }

    // MARK: - Landscape split (#5490, #5623)

    /// The split for the measured window, or nil for the stacked layout. With the Timeline editor's keyboard up the
    /// column goes and the pane takes the whole width, the landscape twin of the dock hiding in portrait (#4043).
    private var activeSplit: PlayerSplitLayout.Split? {
        let window = layoutWindow
        guard !timelineDock.hidesDock, window.isMeasured else { return nil }
        return PlayerSplitLayout.decide(
            width: Double(window.width), height: Double(window.height),
            safeLeading: Double(window.leading), safeTrailing: Double(window.trailing),
            safeBottom: Double(window.bottom), isPhone: UIDevice.current.userInterfaceIdiom == .phone)
    }

    /// Whether the item's title heads the split's column, and the show's name under it (#5623 Design): the column's plan
    /// decides, in one order of giving way. What leaves the column heads the Now page, where it is never cut off either.
    private var titleInSplitColumn: Bool { activeSplit != nil && (heldColumnPlan?.title ?? false) }

    /// Whether the Margins pane leaves its own title line out because the column names the item: what the first
    /// confirmed plan under this key said, not the live title, which a Margin coming up can take away.
    private var marginsPaneTitleInColumn: Bool {
        activeSplit != nil && columnPlanSettled && columnSettler.columnNamesItemForPane && columnTitleNamesItem
    }

    private var showLineInSplitColumn: Bool { titleInSplitColumn && (heldColumnPlan?.showLine ?? false) }

    /// The show's name the title block draws under the title, for a podcast with the full title; nil otherwise.
    private var titleBlockShowName: String? {
        let titleMode = PlaybackTitleMode.choose(cardSlotHeld: keepsCardRoom)
        guard titleMode.showsSeparateShowLine, model.selectedItem.isNativeAudio else { return nil }
        return PlaybackTitleMode.showName(
            sourceTitle: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle)
    }

    /// The column title's heights at the column's width, from TextKit with nothing drawn: alone and with the show's name.
    /// While a friend's card is pinned, the compact line as drawn, whole only on one line.
    private var splitColumnTitleHeights: PlayerSplitColumnTitleHeights.Measured {
        guard let split = activeSplit else { return .init() }
        let titleMode = PlaybackTitleMode.choose(cardSlotHeld: keepsCardRoom)
        let title = model.playbackItemHeaderTitle
        let text = titleMode == .compact ? PlaybackTitleMode.compactLine(
            title: title, sourceName: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle) : title
        return splitTitleHeights.measure(
            text: text, showLine: titleBlockShowName,
            sleepTag: PlaybackSourceLabels.sleepTag(
                state: model.sleepTimerState, remainingSeconds: model.sleepTimerRemainingSeconds, noun: model.sleepTimerNoun),
            width: CGFloat(split.columnWidth), size: dynamicTypeSize, compact: titleMode == .compact)
    }

    /// Whether the column's title, when it is drawn, is the item's title rather than the show's compact line.
    private var columnTitleNamesItem: Bool {
        let titleMode = PlaybackTitleMode.choose(cardSlotHeld: keepsCardRoom)
        guard titleMode == .compact else { return true }
        let title = model.playbackItemHeaderTitle
        return PlaybackTitleMode.compactLine(
            title: title,
            sourceName: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle) == title
    }

    /// The column's title: the item's title in the column's size, with the show under it for a podcast; while a friend's
    /// card is pinned, today's one compact line, which already is the show (#3598).
    private var splitColumnTitle: some View {
        let titleMode = PlaybackTitleMode.choose(cardSlotHeld: keepsCardRoom)
        return VStack(alignment: .leading, spacing: 4) {
            PlaybackSourceTitleView(
                title: model.playbackItemHeaderTitle,
                mode: titleMode,
                sourceName: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle,
                sleepTimerState: model.sleepTimerState,
                sleepTimerRemainingSeconds: model.sleepTimerRemainingSeconds,
                sleepTimerNoun: model.sleepTimerNoun,
                showItem: model.openCurrentPlaybackItem,
                inSplitColumn: true,
                status: titleStatus
            )
            if showLineInSplitColumn, let show = titleBlockShowName {
                Text(show)
                    .font(.footnote)
                    .foregroundStyle(AppColors.watchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("playback.showTitle")
            }
        }
        .padding(.bottom, PlayerSplitColumnTitle.spacingBelow)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.splitColumn.title")
    }

    /// The controls column, under the bar's Back button: the guided-start line and the title at its top when they go
    /// there, and the dock's rows at its bottom, where the thumb finds Add a Margin as in portrait. The rows scroll when
    /// they are taller than the room under the title (accessibility sizes), with play/pause always whole
    /// (`splitColumnScroll`). The title stays outside that scroll: a spacer inside a scroll view has no height to take.
    private func splitColumn(_ split: PlayerSplitLayout.Split) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Back, top left, level with the switch: the bar's own Library arrow, drawn here while the bar is hidden.
            // Share and ⋯ sit across from Back on every pane, so they don't move when the pane changes (#5803, #5623).
            HStack(spacing: 0) {
                libraryExitButton()
                Spacer(minLength: 0)
                // Return to Source on its side, on every pane: in Back's row it is never scrolled away and moves
                // nothing (#6349). Where one line doesn't fit, the words take two, capped so the row stays its own
                // height, then drop the arrow and a size more, which fits the narrowest column (an SE, or any phone with
                // side insets). The arrow alone is the last resort.
                if returnsToSourceAboveDock {
                    ViewThatFits(in: .horizontal) {
                        ReturnToSourceButton(largestTextSize: .accessibility1, lineLimit: 1).fixedSize()
                        ReturnToSourceButton(largestTextSize: .xxxLarge, lineLimit: 2, wordsOnTwoLines: true).fixedSize()
                        ReturnToSourceButton(largestTextSize: .xLarge, lineLimit: 2, wordsOnTwoLines: true, showsArrow: false)
                            .fixedSize()
                        ReturnToSourceButton(largestTextSize: .accessibility1, lineLimit: 1, arrowOnly: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 4) { paneTopRightButtons }
            }
            .frame(minHeight: CGFloat(PlayerSplitLayout.switchRowHeight), alignment: .leading)
            .padding(.bottom, CGFloat(PlayerSplitLayout.columnGapUnderBack))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { splitBackRowHeight = $0 }
            if let firstRunGuide {
                // "Guided start · 2 of 3", above the title (#5602, #5490 Design).
                FirstRunGuideEyebrow(guide: firstRunGuide)
                    .padding(.bottom, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { splitEyebrowHeight = $0 }
                    .onDisappear { splitEyebrowHeight = 0 }
            }
            if titleInSplitColumn {
                splitColumnTitle.motionTransition(.opacity)
            }
            VStack(spacing: 0) {
                // On Timeline and Margins the Next Margin pill takes the column's empty middle, right above the progress
                // line, instead of covering the pane's last rows (#5623). It fades in and out with no slide.
                if dockIsCompact, pillInColumnLane { NextMarginPillColumnLane() }
                Group {
                    if dockIsCompact {
                        AnyView(PlaybackCompactDock(time: compactTime, openNow: { selectedPane = .now }, sidePadding: 0) {
                            playbackTransport(spacing: CGFloat(PlayerDockLayout.compactTransportSpacing))
                        } marginRow: {
                            dockMarginRows(compact: true)
                        })
                    } else {
                        AnyView(dockRows)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { splitDockHeight = $0 }
            }
            .motionAnimation(.easeInOut(duration: 0.2), value: pillInColumnLane)
            .splitColumnScroll(rowsHeight: $splitRowsHeight)
        }
        // A Margin coming up takes the title's room: the title fades out as the pill fades in (#5623 Design).
        .motionAnimation(.easeInOut(duration: 0.2), value: titleInSplitColumn)
        .padding(.top, CGFloat(PlayerSplitLayout.switchTop(barBottom: 0)))
        // The column's transport and Margin buttons are a size smaller than portrait's (`playerSplitColumn`).
        .environment(\.playerSplitColumn, true)
        .environment(\.playerCompactTransport, true)
        .frame(width: CGFloat(split.columnWidth))
        .frame(maxHeight: .infinity, alignment: .top)
        // The whole column under Back, measured without the title: the room the title and the rows share. Now's row is
        // measured here too, from a copy never drawn, so its size is known folded or not.
        .background {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                splitColumnHeight = max(height - CGFloat(PlayerSplitLayout.switchTop(barBottom: 0)) - splitBackRowHeight, 0)
            }
            .overlay(alignment: .top) { splitNowRowMeasure }
            .overlay(alignment: .topLeading) { columnLayoutProbeView }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.splitColumn")
    }

    /// The pane switch at the bottom of the split's pane, as in the stacked dock (#5803), at a fixed width for the phone so
    /// it never moves as Timeline's Find comes and goes. Words where they fit, icons at accessibility sizes, as in the dock.
    private func splitSwitchRow(_ split: PlayerSplitLayout.Split) -> some View {
        HStack(spacing: 0) {
            PlaybackPaneSwitchView(selection: splitPaneSelection, friends: friendMargins,
                                   linkNoteDue: linkNoteDueOnSwitch != nil)
                .frame(width: CGFloat(split.switchWidth))
                .id("playback.timeline")
            Spacer(minLength: 0)
            // Timeline's Find, drawn here while the bar is hidden, in the room the switch leaves it (#5490 Design). The
            // Timeline's own Export is gone from the player: its Export is the column's ⋯ (#5803, one per pane, #5601).
            if selectedPane == .timeline {
                if FindInTextPresentation.buttonState(isRecordedAudio: model.selectedItem.isNativeAudio, text: model.selectedItem.text) != .hidden {
                    Button { isFindInTextPresented = true } label: {
                        Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .tint(AppColors.listeningAccent)
                    .accessibilityLabel(FindInTextPresentation.buttonLabel)
                    .accessibilityIdentifier("playback.findInText.button")
                }
            }
        }
        // On the bottom safe area, with the gap to the content above it (#5803).
        .padding(.top, CGFloat(PlayerSplitLayout.switchToContent))
        .background(AppColors.listeningBackground)
        // Its drawn height, which is more than the host figure at accessibility sizes: what the card's cap leaves out.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { splitSwitchRowHeight = $0 }
    }

    /// The Now page's title mode: on its side with the title left out of the column, one pane line (#5490 Design,
    /// 2026-12-20). Keyed on the item keeping a friend's card's room, so the title is small for the whole item and never
    /// changes when a card comes or goes (#3598, #3220, #7112).
    /// A link note's card floats over the pane and holds no slot (#6505), so it never shrinks the title.
    private var nowTitleMode: PlaybackTitleMode {
        PlaybackTitleMode.choose(
            cardSlotHeld: keepsCardRoom,
            onSideTitleInColumn: activeSplit == nil ? nil : titleInSplitColumn)
    }

    /// On its side as the one pane line, the header's lines keep one line each, sit 4 pt apart, stop growing at
    /// accessibility3, and the passage starts 8 pt under them (#5490 Design, Screen 1).
    private var playbackHeader: some View {
        let titleMode = nowTitleMode
        let paneLine = titleMode == .paneLine
        return VStack(alignment: .leading, spacing: paneLine ? CGFloat(PlayerSplitLayout.nowHeaderSpacing) : 12) {
            // On its side the title, and the show's name under it, head the controls column when the column's plan
            // keeps them there (#5490, #5623); what gives way heads the Now page instead.
            if !titleInSplitColumn {
                playbackTitleBlock
            } else if !showLineInSplitColumn, let show = titleBlockShowName {
                Text(show)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.watchSecondary)
                    .accessibilityIdentifier("playback.showTitle")
            }
            if activeSplit != nil, !columnTitleNamesItem {
                // While a friend's card is pinned the compact line is the show, and on its side the chapter row that named
                // the item isn't drawn, so the item's title heads the Now page (#5623 Design).
                Text(model.playbackItemHeaderTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            // On its side the chapter row isn't drawn, so its title (or the narration voice notice it carries, #306)
            // heads the Now page, opening the same item details. Never a repeat of the item's title.
            if activeSplit != nil, let chapter = PlaybackSourceLabels.chapterRowTitle(
                model.playbackChapterHeaderTitle, sourceTitle: model.playbackItemHeaderTitle, sourceTitleShownAbove: true) {
                Button(action: model.openCurrentPlaybackItem) {
                    Text(chapter)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppColors.watchSecondary)
                        .lineLimit(paneLine ? 1 : nil)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.splitChapter.button")
            }

            if let noteId = playingSpokenNoteId {
                SpokenNoteAudioVersionLine(clean: model.spokenNoteClean, noteId: noteId)
                    .lineLimit(paneLine ? 1 : nil)
                    .truncationMode(.tail)
            }

            // One line under the show's name, its room there from the item's first frame, so "Finished" or a Margin being
            // written down moves nothing (#7112). The one-line titles say it in the title's own line instead.
            if titleMode == .full { nowStatusLine } else if paneLine { publisherAudioLine(lines: 1) }

            // The chapter title is not repeated here: the dock's chapter row, right above the bar (just under it at
            // accessibility sizes, #5898), already shows it and opens the same item details (#1475).
        }
        // The pane line's header stops growing at accessibility3, like the dock's secondary row; the passage keeps the
        // listener's own size (#5490 Design, Screen 1).
        .dynamicTypeSize(.xSmall...(paneLine ? PlaybackSecondaryControlsRow<EmptyView>.largestTypeSize : .accessibility5))
        // A container, so the title button and the lines below keep their own identifiers: an identifier on a plain
        // stack is copied onto every child, which made the old Library chevron the first "playback.title" button (#2894).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.title")
        // The page's stack spaces its rows 20 pt; the passage starts 8 pt under the pane line's header.
        .padding(.bottom, paneLine ? CGFloat(PlayerSplitLayout.nowHeaderToPassage) - Self.nowStackSpacing : 0)
    }

    private var itemIsFinished: Bool { model.snapshot.phase == .finished }

    private var marginTranscriptionStatus: PlaybackMarginTranscriptionStatus? {
        // The line is about the listener's own Margins, so it waits while a friend's Margin has the screen (#3790).
        guard !model.friendListenState.isInProgress else { return nil }
        return PlaybackMarginTranscriptionStatus(
            selectedItemId: model.selectedItem.id,
            playingItemId: model.snapshot.itemId,
            sessionId: model.snapshot.sessionId,
            interjections: model.selectedItem.interjections,
            isRetrying: model.isRetryingInterjectionTranscription)
    }

    /// The status the one-line title starts with.
    private var titleStatus: PlaybackTitleStatus? {
        guard nowTitleMode != .full else { return nil }
        if itemIsFinished { return .finished }
        guard let status = marginTranscriptionStatus, let words = status.words else { return nil }
        return PlaybackTitleStatus(words: words, voiceOverWords: status.voiceOverWords ?? words, color: .orange)
    }

    /// The full header's status line: "Finished", else how the listener's Margins are being written down, else whose audio
    /// reads the article, else nothing.
    private var nowStatusLine: some View {
        let lines = dynamicTypeSize.isAccessibilitySize ? 2 : 1
        return KeepsRoom(alignment: .topLeading) {
            Text(" ").font(.subheadline).lineLimit(lines, reservesSpace: true).frame(maxWidth: .infinity)
        } content: {
            if itemIsFinished {
                Text("Finished")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .lineLimit(lines)
                    .accessibilityIdentifier("playback.finished")
            } else if let status = marginTranscriptionStatus, status.words != nil {
                PlaybackMarginTranscriptionStatusView(status: status, largeTextLines: lines)
            } else {
                publisherAudioLine(lines: lines)
            }
        }
    }

    /// Whose audio reads the article (#4640): only while the publisher's recording plays it.
    @ViewBuilder
    private func publisherAudioLine(lines: Int) -> some View {
        if !model.selectedItem.isNativeAudio, model.snapshot.itemId == model.selectedItem.id,
           let line = PublisherAudioAttribution.headerLine(
               source: model.snapshot.publisherAudioSource,
               siteHost: PublisherAudioAttribution.siteName(fromOriginalLink: model.selectedItem.originalSourceURL?.absoluteString)) {
            Text(line)
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .lineLimit(lines)
                .truncationMode(.tail)
                .accessibilityIdentifier("playback.publisherAudioLine")
        }
    }

    /// The spacing of the Now page's stack (`nowScrollView`).
    private static let nowStackSpacing: CGFloat = 20

    /// The item's title (with the sleep-timer readout it carries) and, for a podcast, the show: the top of the Now page,
    /// or the top of the landscape split's controls column (#5490).
    @ViewBuilder
    private var playbackTitleBlock: some View {
        let titleMode = nowTitleMode
        // The title starts at the left margin, in line with the text below; the Library arrow is in the bar (#5329).
        PlaybackSourceTitleView(
            title: model.playbackItemHeaderTitle,
            mode: titleMode,
            sourceName: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle,
            sleepTimerState: model.sleepTimerState,
            sleepTimerRemainingSeconds: model.sleepTimerRemainingSeconds,
            sleepTimerNoun: model.sleepTimerNoun,
            showItem: model.openCurrentPlaybackItem,
            status: titleStatus
        )
        // The title line leads the pane there: cut by the pane's top edge, it isn't drawn (#6772). The rows under it
        // scroll as they always did.
        .modifier(WholeAtPaneTopOrGone(applies: titleMode == .paneLine, visibleTop: nowPageVisibleTop))

        // The compact title already is the show name, so the show appears once while a friend's card is up (#3598).
        if titleMode.showsSeparateShowLine, model.selectedItem.isNativeAudio,
           let show = PlaybackTitleMode.showName(
               sourceTitle: model.libraryItems.first(where: { $0.id == model.selectedItem.id })?.sourceTitle) {
            Text(show)
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .lineLimit(titleMode == .paneLine ? 1 : nil)
                .truncationMode(.tail)
                .accessibilityIdentifier("playback.showTitle")
        }

        // On Play the Stops: which collection, and which of its sources this is (#5872 Design, mockup 5).
        if let trailLine = model.stopTrailSourceLine {
            Text(trailLine)
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("playback.stopTrailSource")
        }
    }

    /// In the landscape split's column at accessibility sizes the scrubber's labels go under the bar, so the bar keeps
    /// the column's width (#5490 Design). Elsewhere the row moves them under the bar itself when, at their widest, they
    /// would leave it narrower than `PlaybackScrubberFit.minimumBarWidth` (#5957).
    private var scrubberLabelsUnderBar: Bool { activeSplit != nil && dynamicTypeSize.isAccessibilitySize }

    @ViewBuilder
    private var playbackPosition: some View {
        if model.isMediaPlaybackSnapshot, mediaDurationMs > 0 {
            // The duration is each time's widest, so whether they fit beside the bar holds for the whole item (#5957).
            PlaybackScrubberRow(labelsUnderBar: scrubberLabelsUnderBar,
                                widestLeading: formatPlaybackTime(mediaDurationMs),
                                widestTrailing: "−\(formatPlaybackTime(mediaDurationMs))") {
                Text(formatPlaybackTime(Int(scrubberDisplaySeconds * 1_000)))
                    .frame(minWidth: 36, alignment: scrubberLabelsUnderBar ? .leading : .trailing)
                    .accessibilityIdentifier("playback.progress.label")
            } bar: {
                PlaybackPositionSlider(
                    value: Binding(
                        get: { mediaScrubState.displayedValue(canonicalValue: canonicalMediaSeconds, range: mediaScrubRange) },
                        set: {
                            mediaScrubState.updateFromGesture($0, range: mediaScrubRange)
                            model.recordDeveloperDiagnostic("scrub.media.drag", ["value": String($0), "canonical": String(canonicalMediaSeconds), "range": String(mediaScrubRange.upperBound)])
                        }
                    ),
                    range: mediaScrubRange,
                    onEditingChanged: { editing in
                        model.recordDeveloperDiagnostic("scrub.media.editing", ["editing": String(editing)])
                        if editing {
                            mediaScrubState.begin(at: canonicalMediaSeconds, range: mediaScrubRange)
                        } else {
                            let targetSeconds = mediaScrubState.displayedValue(
                                canonicalValue: canonicalMediaSeconds,
                                range: mediaScrubRange
                            )
                            model.seekMedia(toMediaTimeMs: Int((targetSeconds * 1_000).rounded()))
                            mediaScrubState.finish()
                        }
                    },
                    onCancelled: {
                        model.recordDeveloperDiagnostic("scrub.media.cancelled", [:])
                        mediaScrubState.finish() // slid off the bar and lifted: no seek (#1930)
                    },
                    barContent: mediaBarContent,
                    marksDimmed: model.isQuietListen(itemId: model.selectedItem.id), // Margins off for this listen (#5689)
                    barPositionUnit: .seconds,
                    positionAccessibilityValue: TimelinePositionLabel.appendingSpokenPercent(
                        to: "\(formatPlaybackTime(Int(scrubberDisplaySeconds * 1_000))) of \(formatPlaybackTime(mediaDurationMs))",
                        currentMs: Int(scrubberDisplaySeconds * 1_000), durationMs: mediaDurationMs)
                )
                .tint(AppColors.accent)
                .padding(.vertical, -PlaybackPositionSlider.rowGapOverlap)
                .onCompatibleChange(of: canonicalMediaSeconds) { value in
                    model.recordDeveloperDiagnostic("scrub.media.display", ["canonical": String(value), "displayed": String(mediaScrubState.displayedValue(canonicalValue: value, range: mediaScrubRange)), "editing": String(mediaScrubState.isEditing), "range": String(mediaScrubRange.upperBound)])
                }
                .disabled(model.snapshot.isRecording)
            } trailing: {
                Text("−\(formatPlaybackTime(displayMediaRemainingMs))")
                    .frame(minWidth: 42, alignment: scrubberLabelsUnderBar ? .trailing : .leading)
                    .accessibilityIdentifier("playback.timeLeft.label")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppColors.watchSecondary)
        } else if !model.isMediaPlaybackSnapshot,
                  textLength > 0,
                  model.canShowFullPlaybackScrubber {
            PlaybackScrubberRow(labelsUnderBar: scrubberLabelsUnderBar, widestLeading: "100%",
                                widestTrailing: textTimeEstimate?.compactRemainingTextWidest) {
                Text("\(textScrubberPercent)%")
                    .frame(minWidth: 34, alignment: scrubberLabelsUnderBar ? .leading : .trailing)
                    .accessibilityIdentifier("playback.progress.label")
            } bar: {
                PlaybackPositionSlider(
                    value: Binding(
                        get: { textScrubState.displayedValue(canonicalValue: canonicalTextOffset, range: textScrubRange) },
                        set: {
                            textScrubState.updateFromGesture($0, range: textScrubRange)
                            model.recordDeveloperDiagnostic("scrub.text.drag", ["value": String($0), "canonical": String(canonicalTextOffset), "range": String(textScrubRange.upperBound)])
                        }
                    ),
                    range: textScrubRange,
                    onEditingChanged: { editing in
                        model.recordDeveloperDiagnostic("scrub.text.editing", ["editing": String(editing)])
                        if editing {
                            textScrubState.begin(at: canonicalTextOffset, range: textScrubRange)
                        } else {
                            let targetOffset = textScrubState.displayedValue(
                                canonicalValue: canonicalTextOffset,
                                range: textScrubRange
                            )
                            model.seekText(toCharOffset: Int(targetOffset.rounded()))
                            textScrubState.finish()
                        }
                    },
                    onCancelled: {
                        model.recordDeveloperDiagnostic("scrub.text.cancelled", [:])
                        textScrubState.finish() // slid off the bar and lifted: no seek (#1930)
                    },
                    barContent: textBarContent,
                    marksDimmed: model.isQuietListen(itemId: model.selectedItem.id), // Margins off for this listen (#5689)
                    barPositionUnit: .characters,
                    positionAccessibilityValue: textTimeEstimate?.scrubberAccessibilityValue(percent: textScrubberPercent) ?? "\(textScrubberPercent) percent"
                )
                .tint(AppColors.accent)
                .padding(.vertical, -PlaybackPositionSlider.rowGapOverlap)
                .onCompatibleChange(of: canonicalTextOffset) { value in
                    model.recordDeveloperDiagnostic("scrub.text.display", ["canonical": String(value), "displayed": String(textScrubState.displayedValue(canonicalValue: value, range: textScrubRange)), "editing": String(textScrubState.isEditing), "range": String(textScrubRange.upperBound)])
                }
                .disabled(model.snapshot.isRecording)
            } trailing: {
                // Compact and as wide as its text, so the slider keeps the rest of the row (#1442). The slider's
                // VoiceOver value above already says the time left in words.
                Text(textTimeEstimate?.compactRemainingText ?? "100%")
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
                    // The label stays its own element (its identifier is queried, #305), so it speaks the words.
                    .accessibilityLabel(textTimeEstimate?.remainingSpokenText ?? "100 percent")
                    .accessibilityIdentifier("playback.timeLeft.label")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppColors.watchSecondary)
        } else {
            let barLabels = PlaybackProgressBarLabels(
                percent: model.displayPlaybackProgressPercent,
                estimate: model.isMediaPlaybackSnapshot ? nil : textTimeEstimate // starter audio still shows time left
            )
            PlaybackScrubberRow(labelsUnderBar: scrubberLabelsUnderBar, widestLeading: "100%",
                                widestTrailing: model.isMediaPlaybackSnapshot ? nil : textTimeEstimate?.compactRemainingTextWidest) {
                Text("\(model.displayPlaybackProgressPercent)%")
                    .frame(minWidth: 34, alignment: scrubberLabelsUnderBar ? .leading : .trailing)
                    .accessibilityIdentifier("playback.progress.label")
            } bar: {
                ProgressView(value: Double(model.displayPlaybackProgressPercent), total: 100)
                    .tint(AppColors.accent)
                    .accessibilityLabel("Playback progress")
                    .accessibilityValue(barLabels.accessibilityValue)
            } trailing: {
                Text(barLabels.trailing)
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
                    .accessibilityLabel(barLabels.trailingSpokenText)
                    .accessibilityIdentifier("playback.timeLeft.label")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppColors.watchSecondary)
        }
    }

    /// Back, play and forward: 22 pt apart in the full dock, 16 in the compact one (`PlayerDockLayout`, #5803). Each button
    /// is matched across the two docks, so when Now folds to the compact dock the transport moves and shrinks to its
    /// place instead of one set fading out and another in (the #5803 Design's motion); instant under Reduce Motion.
    /// The landscape split's column is matched apart from the stacked dock, so turning the phone keeps the column's own
    /// glide (#5490) instead of flying the buttons across.
    ///
    /// With `skim` (Now on its side, #5623 Design) the chapter row's Skim arrows, or Next chapter and Next in queue in the
    /// forward slot, sit at the transport's ends, 10 pt from the skips, each in a slot that stays when it is hidden.
    ///
    /// With `flanks` (Now upright, #6166) the speed sits at the left end and Next in queue at the right end, each in a
    /// 44 pt slot that stays when it is empty, so play stays centred. The skips close up to 14 pt so the row is 328 pt,
    /// inside an iPhone SE's 331 pt between the dock's margins. The circles have fixed sizes, so this holds at every text
    /// size; the speed's words stop growing at xLarge and show full size in the Large Content Viewer.
    private func playbackTransport(spacing: CGFloat = 22, skim: Bool = false, flanks: Bool = false) -> some View {
        let matchGroup = activeSplit == nil ? "playback.dock" : "playback.split"
        return HStack(spacing: flanks ? Self.transportFlankGap : 10) {
            if skim { chapterControl(.backward) }
            if flanks { transportSpeedSlot }
            HStack(spacing: flanks ? Self.flankedSkipSpacing : spacing) {
                Button {
                    if model.isMediaPlaybackSnapshot {
                        model.skipBackMedia()
                    } else {
                        model.skipBack()
                    }
                } label: {
                    if model.isMediaPlaybackSnapshot {
                        Image(systemName: "gobackward.\(model.mediaSkipBackSeconds)")
                    } else {
                        PlaybackTextSkipIcon(direction: .backward, unit: model.skipUnit)
                    }
                }
                .buttonStyle(RoundPlaybackButtonStyle())
                .disabled(!model.hasActiveSession)
                .accessibilityLabel(model.isMediaPlaybackSnapshot ? "Back \(model.mediaSkipBackSeconds) seconds" : "Previous \(model.skipUnit)")
                .accessibilityIdentifier("playback.back.button")
                .matchedGeometryEffect(id: "\(matchGroup).back", in: transportNamespace)

                Button(action: model.playPauseTapped) {
                    Group {
                        if model.playPauseFace == .cancelStart {
                            // A start is pending and a tap cancels it: a stop mark inside the spinner says so (#2098).
                            ZStack {
                                ProgressView()
                                    .tint(.white)
                                StartPendingStopMark(baseSize: 12)
                            }
                        } else {
                            Image(systemName: model.snapshot.phase == .finished && model.playingImportedCommentary == nil ? "arrow.counterclockwise" : (model.snapshot.skimBridgeState?.status == .playing
                                || model.activePlaybackIsPlaying ? "pause.fill" : "play.fill"))
                        }
                    }
                }
                .buttonStyle(MainPlaybackButtonStyle())
                .accessibilityLabel(model.snapshot.phase == .finished && model.playingImportedCommentary == nil ? "Replay in a new session" : (model.snapshot.skimBridgeState?.status == .playing
                    || model.activePlaybackIsPlaying ? "Pause" : "Play"))
                .accessibilityHint(model.playPauseFace.accessibilityHint ?? "")
                .accessibilityIdentifier("playback.play.button")
                .matchedGeometryEffect(id: "\(matchGroup).play", in: transportNamespace)

                Button {
                    if model.isMediaPlaybackSnapshot {
                        model.skipForwardMedia()
                    } else {
                        model.skipForward()
                    }
                } label: {
                    if model.isMediaPlaybackSnapshot {
                        Image(systemName: "goforward.\(model.mediaSkipForwardSeconds)")
                    } else {
                        PlaybackTextSkipIcon(direction: .forward, unit: model.skipUnit)
                    }
                }
                .buttonStyle(RoundPlaybackButtonStyle())
                .disabled(!model.hasActiveSession)
                .accessibilityLabel(model.isMediaPlaybackSnapshot ? "Forward \(model.mediaSkipForwardSeconds) seconds" : "Next \(model.skipUnit)")
                .accessibilityIdentifier("playback.forward.button")
                .matchedGeometryEffect(id: "\(matchGroup).forward", in: transportNamespace)
            }
            .disabled(model.snapshot.isRecording)
            if skim { chapterControl(.forward) }
            if flanks { transportQueueNextSlot }
        }
    }

    static let endLineShareIdentifier = "playback.endShare.button"
    private static let transportFlankGap: CGFloat = 6
    private static let flankedSkipSpacing: CGFloat = 14

    /// The speed at the transport's left end (#6166), the owner's "the speed could go on the left of the skip".
    private var transportSpeedSlot: some View {
        Button(action: model.cyclePlaybackRate) {
            Text(model.compactPlaybackRateDescription)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(.white)
                .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer { Text(model.compactPlaybackRateDescription) }
        .accessibilityLabel("Playback speed, \(model.compactPlaybackRateDescription)")
        .accessibilityIdentifier("playback.rate.button")
    }

    /// Next in queue at the transport's right end (#6166, #5357), only when the chapter row above isn't already offering
    /// it ("I don't think it needs to even be visible if there's already a version of it above"). The slot keeps its
    /// width when empty.
    @ViewBuilder
    private var transportQueueNextSlot: some View {
        let queueSkip = model.queueSkipControl
        let queuedNext = queueSkip != .hidden ? model.chapterRowQueuedNextId : nil
        if let queuedNext, PlayerNowControls.transportShowsQueueNext(
            hasQueuedNext: true, chapterRowOffersNextInQueue: model.chapterRowForwardControl == .playNextItem) {
            PlaybackQueueNextButton(queuedTitle: model.queuedTitle(queuedNext),
                                    isDisabled: queueSkip == .disabled) {
                model.playNextQueuedItem(expectedId: queuedNext) // the id drawn, so a late tap starts nothing
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            // The glyph stops growing at xLarge, so the slot stays 44 pt: at accessibility5 it grew to 67 pt and ran
            // under skip forward (branch-t3 on db9800e). Its Large Content Viewer shows it full size, with its name.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .frame(width: TapTarget.minimum)
        } else {
            Color.clear.frame(width: TapTarget.minimum, height: TapTarget.minimum).accessibilityHidden(true)
        }
    }

    /// One of the chapter row's controls alone, for the transport's ends on its side.
    private func chapterControl(_ part: PlaybackChapterRowView.Part) -> some View {
        PlaybackChapterRowView(
            title: nil,
            sourceTitle: model.playbackItemHeaderTitle,
            backward: model.chapterRowBackwardControl,
            forward: model.chapterRowForwardControl,
            backwardSpeech: model.chapterRowBackwardSpeech,
            forwardSpeech: model.chapterRowForwardSpeech,
            skimLocked: model.snapshot.isRecording,
            showItem: model.openCurrentPlaybackItem,
            nextChapter: model.nextChapterFromChapterRow,
            skimBackward: model.skimBackward,
            skimForward: model.skimForward,
            playNextItem: { [queuedNext = model.chapterRowForwardControl == .playNextItem ? model.chapterRowQueuedNextId : nil] in
                if let queuedNext { model.playNextQueuedItem(expectedId: queuedNext) }
            },
            part: part
        )
    }

    private var playbackRateControl: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                playbackSecondaryControls
            }
            .fixedSize(horizontal: true, vertical: false)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                playbackSecondaryControls
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .buttonStyle(.bordered)
        .tint(AppColors.watchControl)
    }

    @ViewBuilder
    private var playbackSecondaryControls: some View {
        if let state = model.selectedPodcastDownloadState {
            Button(model.selectedPodcastDownloadButtonTitle, action: model.redownloadSelectedPodcast)
                .disabled(state == .downloading)
                .accessibilityIdentifier("playback.download.button")
        }

        if PlaybackTextReaderAvailability.isAvailable(
            targetType: model.snapshot.targetType,
            itemText: model.selectedItem.text,
            itemHasNativeAudio: model.selectedItem.isNativeAudio
        ) {
            // One look since #4781: the icon. VoiceOver and the Large Content Viewer still name it.
            Button(action: openSourceText) {
                Image(systemName: "doc.plaintext")
                .frame(minWidth: 24, minHeight: 32)
                .expandedHitArea(horizontal: 10, vertical: 6)
            }
            .accessibilityLabel("View native source text")
            .accessibilityShowsLargeContentViewer { Label("Text", systemImage: "doc.plaintext") }
            .accessibilityIdentifier("playback.sourceText.button")
        }

        if model.showsMixWithOtherAudioOption {
            Toggle(isOn: Binding(
                get: { mixIsChosenForTheShownItem },
                set: { model.chooseMix($0, forItem: model.selectedItem.id) }
            )) {
                PlaybackControlLabel(
                    title: "Mix",
                    systemImage: mixIsChosenForTheShownItem ? "checkmark.circle.fill" : "circle"
                )
                .frame(minHeight: 32)
                .expandedHitArea(vertical: 6)
            }
            .toggleStyle(.button)
            .disabled(model.snapshot.isRecording)
            .accessibilityLabel("Mix with Other Audio")
            .accessibilityValue(mixIsChosenForTheShownItem ? "On" : "Off")
            .accessibilityIdentifier("playback.mixWithOtherAudio.toggle")
        }

        let sleepItemLeft = sleepItemTimeLeft
        let sleepDescription = model.sleepTimerAccessibilityLabel(itemRemaining: sleepItemLeft)
        Button {
            isSleepTimerPresented = true
        } label: {
            // The moon alone, with the time left beside it while a timer runs (#4781).
            if let text = model.sleepTimerCompactButtonText(itemRemaining: sleepItemLeft) {
                PlaybackControlLabel(title: text, systemImage: "moon.zzz")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minHeight: 32)
                    .expandedHitArea(vertical: 6)
            } else {
                Image(systemName: "moon.zzz")
                    .frame(minWidth: 24, minHeight: 32)
                    .expandedHitArea(horizontal: 10, vertical: 6)
            }
        }
        .accessibilityLabel(sleepDescription)
        .accessibilityShowsLargeContentViewer { Label(sleepDescription, systemImage: "moon.zzz") }
        .accessibilityIdentifier("playback.sleepTimer.button")
        .popover(isPresented: $isSleepTimerPresented, arrowEdge: .top) {
            SleepTimerPopover(itemRemaining: sleepItemLeft, windowWidth: splitWindow.isMeasured ? splitWindow.width : nil) {
                isSleepTimerPresented = false
            }
                .environmentObject(model)
                // Drawn in the listening palette in both themes, as the sheet under it (#5736 Design).
                .preferredColorScheme(.dark)
                .presentationCompactAdaptation(.popover)
        }

        Button {
            model.cyclePlaybackRate()
        } label: {
            Text(model.compactPlaybackRateDescription)
                .font(.caption.weight(.semibold).monospacedDigit())
                .frame(minHeight: 32)
                .expandedHitArea(vertical: 6)
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityLabel("Playback speed, \(model.compactPlaybackRateDescription)")
        .accessibilityHint("Advances to the next playback speed")
        .accessibilityIdentifier("playback.rate.button")
        .contextMenu {
            ForEach(Gate1AppModel.supportedPlaybackRates, id: \.self) { rate in
                Button(String(format: "%.2f×", rate)) {
                    if model.isMediaPlaybackSnapshot {
                        model.setMediaPlaybackRate(rate)
                    } else {
                        model.speechRate = rate * 0.5
                        model.playbackSpeechRateChanged()
                    }
                }
            }
        }
    }

    /// Mix is the listener's choice for one item (#6326), kept by id in the model, so it reads the same before the item
    /// starts, while another item plays, and after it finishes.
    private var mixIsChosenForTheShownItem: Bool { model.mixChoice.applies(to: model.selectedItem.id) }

    /// Lowering other apps changes live audio, so it is offered only on the item that is playing mixed (#6326).
    private var mixIsOnTheShownItem: Bool {
        MixControlAvailability.isOnTheShownItem(
            sessionId: model.snapshot.sessionId, sessionItemId: model.snapshot.itemId, shownItemId: model.selectedItem.id
        )
    }

    private var mixedAudioVolumeSlider: some View {
        VStack(spacing: 4) {
            Slider(
                value: $model.mixedPlaybackVolume,
                in: 0...Gate1AppModel.mixedPlaybackVolumeMaximum,
                step: 0.05,
                onEditingChanged: { isEditing in
                    if !isEditing {
                        model.mixedPlaybackVolumeChanged()
                    }
                }
            )
            .tint(AppColors.ochre)
            .accessibilityLabel("Spoken Margins level")
            .accessibilityValue(
                Text(model.mixedPlaybackVolume, format: .percent.precision(.fractionLength(0)))
            )
            .accessibilityIdentifier("playback.mixedAudioVolume.slider")
            HStack {
                Text("Muted")
                Spacer()
                Text("100%")
            }
            .font(.caption2)
            .foregroundStyle(AppColors.watchSecondary)
        }
    }

    private var lowerBackgroundAudioToggle: some View {
        // The icon swaps between a filled check and an empty circle, as the Mix toggle's does, so "on" doesn't
        // rest on the tint alone (#1923).
        Toggle(
            isOn: Binding(
                get: { model.lowersBackgroundAudio },
                set: { model.setLowersBackgroundAudio($0) }
            )
        ) {
            Label(
                "Lower Background Audio",
                systemImage: model.lowersBackgroundAudio ? "checkmark.circle.fill" : "circle"
            )
        }
        .font(.subheadline.weight(.semibold))
        .tint(AppColors.ochre)
        .disabled(!(mixIsOnTheShownItem && model.mixesWithOtherAudio))
        .accessibilityIdentifier("playback.lowerBackgroundAudio.toggle")
        .accessibilityHint("Lowers other apps’ audio while Spoken Margins plays. Starts off for each session.")
        .toggleStyle(.button)
    }

    @ViewBuilder
    private var mixedAudioControl: some View {
        if model.showsMixWithOtherAudioOption && mixIsOnTheShownItem && model.mixesWithOtherAudio {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Spoken Margins level", systemImage: "speaker.wave.2")
                    Spacer()
                    Text(model.mixedPlaybackVolume, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        mixedAudioVolumeSlider.frame(minWidth: 120)
                        lowerBackgroundAudioToggle.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        mixedAudioVolumeSlider
                        lowerBackgroundAudioToggle
                    }
                }

                Text("Make Spoken Margins easier to hear by lowering other apps while listening. Their volume returns when you pause or turn this off.")
                    .font(.footnote)
                    .foregroundStyle(AppColors.watchSecondary)

                Text("Other audio can continue. Control Spoken Margins here; Lock Screen and headphone controls may control the other app.")
                    .font(.footnote)
                    .foregroundStyle(AppColors.watchSecondary)
            }
            .padding(14)
            .foregroundStyle(.white)
            .background(AppColors.watchControl.opacity(0.72))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .disabled(model.snapshot.isRecording)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("playback.mixedAudio.control")
        }
    }

    /// The note behind the item playing on Now, when it is a spoken note (#4779).
    private var playingSpokenNoteId: String? {
        guard model.selectedItem.id == model.snapshot.itemId else { return nil }
        return SpokenNoteItem.noteId(fromReference: model.selectedItem.externalReference)
    }

    @ViewBuilder
    private var onDeviceSpeechGenerationControl: some View {
        if model.shouldShowOnDeviceSpeechGenerationStatus {
            HStack(spacing: 12) {
                if model.isOnDeviceSpeechGenerating {
                    ProgressView()
                        .tint(AppColors.accent)
                } else if model.canStopOnDeviceSpeechGeneration {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppColors.accent)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "speaker.wave.2.fill")
                        .foregroundStyle(AppColors.accent)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("On-device voice")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    Text(model.onDeviceSpeechGenerationStatusDescription)
                        .font(.caption2)
                        .foregroundStyle(AppColors.watchSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.canStopOnDeviceSpeechGeneration {
                    Button("Stop", action: model.stopOnDeviceSpeechGeneration)
                        .font(.caption.weight(.bold))
                        .buttonStyle(.bordered)
                        .tint(AppColors.watchDanger)
                        .accessibilityHint("Continues playback with the iOS system voice")
                        .accessibilityIdentifier("playback.onDeviceGeneration.stop")
                } else if model.canRetryOnDeviceSpeechGeneration {
                    Button("Retry", action: model.retryOnDeviceSpeechGeneration)
                        .font(.caption.weight(.bold))
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("playback.onDeviceGeneration.retry")
                }
            }
            .padding(12)
            .background(AppColors.watchControl.opacity(0.8))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("playback.onDeviceGeneration.status")
        }
    }

    private var playbackRatePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.isMediaPlaybackSnapshot ? "Playback Speed" : "Speaking Rate")
                .font(.headline)
            Text(model.compactPlaybackRateDescription)
                .font(.title2.weight(.bold).monospacedDigit())
            if model.isMediaPlaybackSnapshot {
                DiscretePlaybackRateSlider(
                    value: Binding(get: { model.mediaPlaybackRate }, set: { model.setMediaPlaybackRate($0) }),
                    accessibilityLabel: "Playback speed",
                    accessibilityValue: String(format: "%.2f times", model.mediaPlaybackRate),
                    accessibilityIdentifier: "playback.mediaRate.slider"
                )
                Text("Transcript: \(model.sourceTranscriptStatusDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback.sourceTranscript.status")
            } else {
                DiscretePlaybackRateSlider(
                    value: Binding(
                        get: { model.speechPlaybackRateMultiplier },
                        set: { model.speechRate = $0 * 0.5 }
                    ),
                    accessibilityLabel: "Speaking rate",
                    accessibilityValue: model.speechRateDescription,
                    accessibilityIdentifier: "playback.speechRate.slider"
                )
                    .onCompatibleChange(of: model.speechRate) { _ in model.playbackSpeechRateChanged() }
                Text("Prepared audio: \(model.preparedTextAudioStatusDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback.preparedAudio.status")
            }
        }
        .padding(20)
        .frame(minWidth: 280, idealWidth: 320)
    }

    /// The item's time left at the listener's speed, for End of Item's row, readout and moon (#5736): the media's time
    /// left over its rate, or the text's estimate. Nil when no item is loaded or it has finished.
    private var sleepItemTimeLeft: SleepTimerPolicy.ItemTimeLeft? {
        guard model.canUseEndOfItemSleepTimer else { return nil }
        if model.isMediaPlaybackSnapshot {
            guard mediaDurationMs > 0 else { return nil }
            let rate = model.mediaPlaybackRate.isFinite && model.mediaPlaybackRate > 0 ? model.mediaPlaybackRate : 1
            return .init(mediaRemainingMs: Int(Double(displayMediaRemainingMs) / rate))
        }
        return textTimeEstimate.map { .init(seconds: $0.remainingSeconds, isEstimate: true) }
    }

    private var gate2CompactValidation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compact Controls")
                .font(.caption.weight(.bold))
                .foregroundStyle(AppColors.watchSecondary)
            Text(model.gate2CompactSnapshot?.chapterTitle ?? "No compact snapshot")
                .font(.caption)
                .foregroundStyle(.white)
                .accessibilityIdentifier("gate2.compact.chapter")
                .accessibilityValue(model.snapshot.status.rawValue)
            HStack(spacing: 8) {
                Button {
                    model.dispatchGate2CompactCommand(.skipBack)
                } label: {
                    Image(systemName: "gobackward.15")
                }
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityLabel("Compact controls skip back")
                .accessibilityIdentifier("gate2.compact.back.button")

                Button {
                    model.dispatchGate2CompactCommand(.togglePlayPause)
                } label: {
                    Image(systemName: "playpause")
                }
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityLabel("Compact controls play or pause")
                .accessibilityIdentifier("gate2.compact.playPause.button")

                Button {
                    model.dispatchGate2CompactCommand(.skipForward)
                } label: {
                    Image(systemName: "goforward.15")
                }
                .buttonStyle(WatchSecondaryButtonStyle())
                .accessibilityLabel("Compact controls skip forward")
                .accessibilityIdentifier("gate2.compact.forward.button")
            }
        }
        .padding(.top, 8)
    }

    private var mediaDurationMs: Int {
        max(0, model.snapshot.currentPlaybackDurationMs ?? 0)
    }

    private var canonicalMediaSeconds: Double {
        Double(model.snapshot.currentMediaTimeMs ?? 0) / 1_000
    }

    private var mediaScrubRange: ClosedRange<Double> {
        0...Double(mediaDurationMs) / 1_000
    }

    private var scrubberDisplaySeconds: Double {
        mediaScrubState.displayedValue(canonicalValue: canonicalMediaSeconds, range: mediaScrubRange)
    }

    private var displayMediaRemainingMs: Int {
        let remainingMs = max(0, mediaDurationMs - Int(scrubberDisplaySeconds * 1_000))
        guard !mediaScrubState.isEditing, model.snapshot.status.isPlaybackActive else { return remainingMs }
        // Millisecond truncation must not claim zero time remains while the
        // canonical transport is still active. Completion will publish paused
        // and allow the terminal 0:00 state.
        return max(1_000, remainingMs)
    }

    private var textLength: Int {
        if model.snapshot.targetType == TargetType.assistantTurnTTS.rawValue || model.snapshot.targetType == TargetType.summaryTurnTTS.rawValue,
           let turn = model.selectedItem.turns.first(where: { $0.id == model.snapshot.targetId }) {
            let text = turn.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { return text.count }
            let summary = turn.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !summary.isEmpty { return summary.count }
            return (turn.rawText ?? "").count
        }
        return model.selectedItem.text.count
    }

    /// The chapters and Margins the bar draws for a playing podcast, where the Timeline lists them (#428).
    private var mediaBarContent: PlaybackBarContent? {
        guard model.snapshot.itemId == model.selectedItem.id else { return nil }
        let imported = importedBarSplit
        return PlaybackBarContent.media(
            durationMs: mediaDurationMs,
            chapterStartsMs: PlaybackBarContent.chapterStartsMs(
                mediaChapters: model.playingMediaChapters, // the recording's chapters on a publisher's voice (#6278)
                scenes: model.selectedItem.listeningMapScenes
            ),
            // A written-over text's missing passages have no mark; a moved one's mark is at its new place (#5523).
            own: model.selectedItem.drafts.placedForPositions(model.selectedItem.interjections),
            // A quote link's notes are link notes, never shared Margins' diamonds: the kept layer's, and the card's before
            // Keep (#6505).
            shared: imported.margins,
            linkNotes: QuoteLinkNotes.combined(
                arriving: QuoteLinkArrival.notes(quoteLinkCard, itemId: model.selectedItem.id), kept: imported.linkNotes),
            hearing: quoteLinkHearing.flatMap { $0.itemId == model.selectedItem.id ? $0.window : nil },
            stopLayerIds: stopLayerIds // an end mark in a stop set draws nothing (#6468)
        )
    }

    /// The open item's imported Margins for the bar: Margins, and a quote link's kept notes apart (#6505).
    private var importedBarSplit: (margins: [ImportedCommentaryInterjection], linkNotes: [QuoteLinkNotes.Note]) {
        QuoteLinkNotes.partition(
            layers: model.selectedItem.importedCommentaryLayers, records: model.selectedItem.importedCommentaryInterjections)
    }

    /// The same for a text source. A spoken summary or reply has its own text and no bar content.
    private var textBarContent: PlaybackBarContent? {
        guard model.snapshot.itemId == model.selectedItem.id,
              model.snapshot.targetType != TargetType.assistantTurnTTS.rawValue,
              model.snapshot.targetType != TargetType.summaryTurnTTS.rawValue
        else { return nil }
        return PlaybackBarContent.text(
            length: textLength,
            chapterStartChars: model.selectedItem.chapters.map(\.startChar),
            // A written-over text's missing passages have no mark; a moved one's mark is at its new place (#5523).
            own: model.selectedItem.drafts.placedForPositions(model.selectedItem.interjections),
            shared: activeImportedMargins.filter { margin in !stopLayerIds.contains(margin.layerId) },
            stops: model.selectedItem.importedCommentaryLayers.filter(\.isLiveStopLayer)
                .flatMap { model.selectedItem.importedCommentaryInterjections[$0.id] ?? [] }
        )
    }

    /// The item's stop sets (#5475): their stops are ticks on the text bar, not diamonds.
    private var stopLayerIds: Set<String> {
        Set(model.selectedItem.importedCommentaryLayers.filter(\.isStopLayer).map(\.id))
    }

    /// A friend's Margins on the open item, as the Margins tab counts them (#5706): the rule the pane's "4 from Ada" uses.
    /// Read from the item, not the loaded Margins list, so the tab doesn't flicker while the list loads, and without
    /// building threads, since this redraws on every clock tick. The pane reads the loaded list once it is in, so the two
    /// can differ for a moment while one of them refreshes (a packet just landed); they settle on the same rows.
    private var friendMargins: FriendMargins {
        // The week's Listen Back (#5630): the Margins tab counts the source now playing, as it does on that source.
        if let source = ListenBackWeek.shared.friendMargins(model: model) { return source }
        return MarginsTabList.friendMargins(item: model.selectedItem, hiddenSenders: model.hiddenSenders.current)
    }

    private var activeImportedMargins: [ImportedCommentaryInterjection] {
        model.selectedItem.importedCommentaryLayers
            .filter { $0.deletedAt == nil }
            .flatMap { model.selectedItem.importedCommentaryInterjections[$0.id] ?? [] }
    }

    private var canonicalTextOffset: Double {
        Double(model.snapshot.currentTextStart ?? 0)
    }

    private var textScrubRange: ClosedRange<Double> {
        0...Double(textLength)
    }

    /// "about 12 min left" at the listener's speed, following a drag (#305).
    private var textTimeEstimate: ListeningTimeEstimate? {
        let offset = textScrubState.displayedValue(canonicalValue: canonicalTextOffset, range: textScrubRange)
        return ListeningTimeEstimator.estimate(
            totalCharacters: textLength,
            charactersHeard: Int(offset.rounded()),
            playbackSpeed: model.speechPlaybackRateMultiplier
        )
    }

    private var textScrubberPercent: Int {
        // The Timeline's current line uses the same function, so the two can't disagree (#3862).
        let offset = textScrubState.displayedValue(canonicalValue: canonicalTextOffset, range: textScrubRange)
        return TimelinePositionLabel.textScrubberPercent(offset: offset, length: textLength)
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Timeline", systemImage: "music.note.list")
                    .font(.headline)
                Spacer()
            }
            if timelineEntries.isEmpty {
                ProductPanel {
                    Text("No chapters or Margins yet.")
                        .foregroundStyle(AppColors.secondaryText)
                }
            } else {
                ForEach(timelineEntries) { entry in
                    switch entry {
                    case .sourceItem:
                        Button {
                            model.playSourceFromBeginning(fromTimeline: true)
                        } label: {
                            TimelineRow(percent: "SRC", title: model.selectedItem.title, subtitle: "Play source from beginning")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.source.play")
                    case .overview:
                        TimelineRow(percent: "MAP", title: "Listening overview", subtitle: model.selectedItem.overview)
                            .accessibilityIdentifier("timeline.overview")
                    case .chapter(let chapter):
                        Button {
                            model.jumpToChapter(chapter, fromTimeline: true)
                        } label: {
                            // A publisher's chapter has its exact start and one detail line, as on the rail (#2060).
                            let exact = model.selectedItem.mediaChapters.first { $0.id == chapter.id }
                            TimelineRow(
                                percent: exact.map { formatPlaybackTime($0.startMs) } ?? "\(chapter.percent)%",
                                title: chapter.title,
                                // An article's or PDF's chapter keeps its percent line; a podcast's shows its one detail line.
                                subtitle: exact.map { model.selectedItem.chapterDetailLine($0) ?? "" } ?? "Starts around \(chapter.percent)%",
                                isCurrent: model.isCurrentTimelineChapter(chapter)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.chapter.jump.\(chapter.id)")
                    case .mediaChapter(let chapter, _):
                        Button {
                            model.jumpToMediaChapter(chapter, fromTimeline: true)
                        } label: {
                            TimelineRow(
                                percent: formatPlaybackTime(chapter.startMs),
                                title: chapter.title,
                                subtitle: model.selectedItem.chapterDetailLine(chapter) ?? "",
                                isCurrent: model.isCurrentTimelineMediaChapter(chapter)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.mediaChapter.jump.\(chapter.id)")
                    case .listeningMapScene(let scene, _):
                        Button {
                            model.jumpToListeningMapScene(scene, fromTimeline: true)
                        } label: {
                            TimelineRow(
                                percent: formatPlaybackTime(scene.startMs),
                                title: scene.title,
                                subtitle: scene.description ?? "Private Listening Map scene",
                                isCurrent: model.isCurrentTimelineListeningMapScene(scene)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.listeningMapScene.jump.\(scene.id)")
                    case .interjection(let interjection):
                        TimelineInterjectionRow(
                            interjectionID: interjection.id,
                            percent: InterjectionPositionPresentation.timelineBadge(
                                for: interjection,
                                durationMs: interjectionMediaDurationMs
                            ),
                            subtitle: interjectionPreview(interjection),
                            isStarred: interjection.isStarredForSharing == true,
                            privateNote: interjection.privateSharingNote,
                            open: {
                                model.recordTimelineInterjectionViewed(interjectionId: interjection.id)
                                selectedInterjection = interjection
                            },
                            toggleStar: {
                                model.toggleStarredForSharing(interjection, place: .detail)
                            }
                        )
                        .accessibilityIdentifier("timeline.interjection.\(interjection.id)")
                    case .importedCommentary(let layer, let margin, _):
                        Button {
                            model.listenToImportedCommentary(layerID: layer.id, interjectionID: margin.id)
                        } label: {
                            TimelineRow(
                                percent: margin.resolution.localMediaTimeMs.map(formatPlaybackTime) ?? "SHR",
                                title: "Shared Margin · \(SharedPacketArrival.senderName(layer.displayLabel) ?? "a friend")",
                                subtitle: margin.shownTranscript
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.importedCommentary.\(margin.id)")
                    case .turn(let turn):
                        Button {
                            model.playTurn(turn, fromTimeline: true)
                        } label: {
                            TimelineRow(percent: turnBadge(turn), title: turnTitle(turn), subtitle: turn.summary ?? turn.text ?? humanizedTurnStatus(turn.status))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.turn.play.\(turn.id)")
                    case .turnChapter(let turn, let chapter):
                        Button {
                            model.jumpToTurnChapter(turn: turn, chapter: chapter, fromTimeline: true)
                        } label: {
                            TimelineRow(
                                percent: "AI \(chapter.percent)%",
                                title: chapter.title,
                                subtitle: turnTitle(turn),
                                isCurrent: model.isCurrentTimelineChapter(chapter, turnId: turn.id)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeline.turnChapter.jump.\(turn.id).\(chapter.id)")
                    }
                }
            }
        }
        .disabled(model.snapshot.isRecording)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline.section")
        .id("playback.timeline")
    }

    private var timelineEntries: [PlaybackTimelineEntry] {
        let hasChapters = !model.selectedItem.chapters.isEmpty
            || !visibleMediaChapters.isEmpty
            || !timelineListeningMapScenes.isEmpty
        let hasSummary = !model.selectedItem.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let sourceHeaderEntries: [PlaybackTimelineEntry]
        if hasSummary {
            sourceHeaderEntries = [.overview]
        } else if hasChapters {
            sourceHeaderEntries = []
        } else {
            sourceHeaderEntries = [.sourceItem]
        }
        let mediaDurationMs = max(1, interjectionMediaDurationMs ?? 1)
        let item = model.selectedItem
        let sourceLength = item.timelineSource.characterCount > 0 ? item.timelineSource.characterCount : item.text.count
        let importedEntries = item.importedCommentaryLayers
            .filter { $0.deletedAt == nil }
            .flatMap { layer in
                (item.importedCommentaryInterjections[layer.id] ?? []).map { margin in
                    // A stop an AI list placed by quote has a place in the text and no time (#6191).
                    let percent = SharedMarginTimelinePlace.place(
                        mediaTimeMs: margin.resolution.localMediaTimeMs,
                        // Only a sure place in an article's or PDF's own text; a podcast's offset may be in its transcript.
                        startChar: margin.resolution.isAmbiguous || item.isNativeAudio ? nil : margin.resolution.localStartChar,
                        roughPercent: margin.anchorEvidence.roughPercent,
                        durationMs: interjectionMediaDurationMs,
                        sourceLength: sourceLength
                    ).position
                    return PlaybackTimelineEntry.importedCommentary(layer, margin, percent)
                }
            }
        let sourceEntries = (model.selectedItem.chapters.map { PlaybackTimelineEntry.chapter($0) } +
            visibleMediaChapters.map { chapter in
                PlaybackTimelineEntry.mediaChapter(
                    chapter,
                    max(0, min(100, Int(
                        (Double(chapter.startMs) / Double(mediaDurationMs) * 100).rounded()
                    )))
                )
            } +
            timelineListeningMapScenes.map { scene in
                PlaybackTimelineEntry.listeningMapScene(
                    scene,
                    max(0, min(100, Int(
                        (Double(scene.startMs) / Double(mediaDurationMs) * 100).rounded()
                    )))
                )
            } +
            model.selectedItem.interjections.filter { $0.targetType == .item }.map { PlaybackTimelineEntry.interjection($0) } +
            importedEntries
        )
        .sorted { lhs, rhs in
            let lhsPercent = timelinePercent(for: lhs)
            let rhsPercent = timelinePercent(for: rhs)
            if lhsPercent == rhsPercent {
                if let lhsTime = lhs.interjectionMediaTimeMs,
                   let rhsTime = rhs.interjectionMediaTimeMs,
                   lhsTime != rhsTime {
                    return lhsTime < rhsTime
                }
                if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
                // Several Margins with no place (#4233) share one position and no time: oldest first, then by id, so
                // the order is the same on every draw.
                if case .interjection(let left) = lhs, case .interjection(let right) = rhs, !left.hasPlace, !right.hasPlace {
                    return left.createdAt != right.createdAt ? left.createdAt < right.createdAt : left.id < right.id
                }
                return false
            }
            return lhsPercent < rhsPercent
        }
        let turnEntries = model.selectedItem.turns.flatMap { turn -> [PlaybackTimelineEntry] in
            let chapters = turn.chapters ?? []
            return [PlaybackTimelineEntry.turn(turn)] +
            chapters.map { PlaybackTimelineEntry.turnChapter(turn, $0) } +
            model.selectedItem.interjections
                .filter { $0.targetId == turn.id && $0.targetType != .item }
                .map { PlaybackTimelineEntry.interjection($0) }
        }
        let turnIds = Set(model.selectedItem.turns.map(\.id))
        let orphanedTurnInterjections = model.selectedItem.interjections
            .filter { $0.targetType != .item && !turnIds.contains($0.targetId) }
            .map { PlaybackTimelineEntry.interjection($0) }
        return sourceHeaderEntries + sourceEntries + turnEntries + orphanedTurnInterjections
    }

    /// The map's scene rows; none when the map follows the publisher's chapters, whose rows carry its sentences (#2060).
    private var timelineListeningMapScenes: [MediaTimelineChapter] {
        model.selectedItem.listeningMapFollowsChapters ? [] : model.selectedItem.listeningMapScenes
    }

    private var visibleMediaChapters: [MediaTimelineChapter] {
        let sourceChapterIDs = Set(model.selectedItem.chapters.map(\.id))
        return model.selectedItem.mediaChapters
            .filter {
                !$0.id.hasPrefix("ch-transcript-")
                    && !$0.id.contains("-ch-transcript-")
                    && !sourceChapterIDs.contains($0.id)
            }
            .sorted { $0.startMs < $1.startMs }
    }

    private var interjectionMediaDurationMs: Int? {
        model.selectedItem.mediaDurationMs
            ?? (model.snapshot.itemId == model.selectedItem.id ? model.snapshot.currentPlaybackDurationMs : nil)
    }

    private func timelinePercent(for entry: PlaybackTimelineEntry) -> Int {
        if case .interjection(let interjection) = entry, interjection.targetType == .item {
            return InterjectionPositionPresentation.sortPercent(
                for: interjection,
                durationMs: interjectionMediaDurationMs
            )
        }
        return entry.percent
    }

    private var conversation: some View {
        ProductPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "info.circle")
                        .accessibilityHidden(true)
                    Spacer()
                    // No paste here (#5872): an AI's reply comes back through one route, Your AI's paste and the
                    // Library's Paste, so the first listen carries no second door back.
                    Text("Conversation")
                        .font(.headline)
                }
                if model.selectedItem.turns.isEmpty {
                    Text("Generate an on-device summary.")
                        .foregroundStyle(AppColors.secondaryText)
                } else {
                    ForEach(model.selectedItem.turns, id: \.id) { turn in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(turnTitle(turn))
                                    .font(.headline)
                                Spacer()
                                if turn.role == "assistant", turn.status == "complete" {
                                    Button {
                                        model.copyTargetInterjections(targetType: turn.turnType == "interjection_summary" ? InterjectionTargetType.summaryTurn.rawValue : InterjectionTargetType.assistantTurn.rawValue, targetId: turn.id)
                                    } label: {
                                        Label("Copy notes", systemImage: "doc.on.doc")
                                            .padding(.horizontal, 10)
                                            .frame(minHeight: 34)
                                    }
                                    .buttonStyle(IconButtonStyle())
                                    .disabled(model.selectedItem.interjections.filter { $0.targetId == turn.id && $0.targetType != .item }.isEmpty)
                                    .accessibilityLabel("Copy Margins for \(turnTitle(turn))")
                                    .accessibilityIdentifier("conversation.copyTurnInterjections.\(turn.id)")
                                    Button {
                                        isPlaybackOptionsPresented = false
                                        model.playTurn(turn)
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .frame(width: 34, height: 34)
                                    }
                                    .buttonStyle(IconButtonStyle())
                                    .accessibilityLabel("Play \(turnTitle(turn))")
                                    .accessibilityIdentifier("conversation.playTurn.\(turn.id)")
                                }
                                Pill(humanizedTurnStatus(turn.status))
                            }
                            Text(turn.summary ?? turn.text ?? turn.rawText ?? "")
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        Divider()
                    }
                }
                if model.canRetryLocalSummary {
                    Button("Retry Summary", action: model.retryPendingAI)
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("conversation.retrySummary.button")
                }
            }
        }
        .accessibilityIdentifier("conversation.section")
    }
}

private struct GuidedOnboardingPlaybackCard: View {
    @EnvironmentObject private var model: Gate1AppModel
    let showTimeline: () -> Void

    var body: some View {
        ProductPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Label("Guided Tour", systemImage: "sparkles")
                        .font(.headline)
                    Spacer()
                    Button(action: model.pauseGuidedOnboarding) {
                        TapTargetIcon(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause guided tour")
                }
                stageContent
            }
        }
        .frame(maxWidth: 720)
        .accessibilityIdentifier("playback.onboarding.card")
    }

    @ViewBuilder
    private var stageContent: some View {
        switch model.guidedOnboardingStage {
        case .practiceInterjection:
            Text("Practice making a Margin")
                .font(.title3.bold())
                .screenTitle()
            Text("Let the welcome source play until an idea occurs to you, then record a short note. Spoken Margins will keep it with this listening session.")
                .foregroundStyle(AppColors.secondaryText)
            if model.snapshot.isRecording {
                Button("Done Recording", action: model.finishInterjection)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.interjection.done.button")
            } else {
                Button("Add a Margin", action: model.beginInterjection)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!model.hasActiveSession)
                    .accessibilityIdentifier("onboarding.interjection.start.button")
            }
        case .reviewTimeline:
            Text("Use the timeline")
                .font(.title3.bold())
                .screenTitle()
            Text("Tap your saved Margin to review it, or tap any source chapter to jump there. Either action completes this step.")
                .foregroundStyle(AppColors.secondaryText)
            Button("Show Timeline", action: showTimeline)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.timeline.show.button")
        case .optionalAI, .exportSession:
            // Retired stages (#5873): OnboardingProgress reads them as complete, so they never show.
            EmptyView()
        case .complete:
            Text("You know the core loop")
                .font(.title3.bold())
                .screenTitle()
            Text("You can now add a source of your own, or keep exploring the welcome session. Source-specific setup remains available in Help.")
                .foregroundStyle(AppColors.secondaryText)
            Button("Finish Tour", action: model.finishGuidedOnboarding)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.finish.button")
        case .inactive:
            EmptyView()
        }
    }
}

private enum PlaybackTimelineEntry: Identifiable {
    case sourceItem
    case overview
    case chapter(Chapter)
    case mediaChapter(MediaTimelineChapter, Int)
    case listeningMapScene(MediaTimelineChapter, Int)
    case interjection(Interjection)
    case importedCommentary(ImportedCommentaryLayer, ImportedCommentaryInterjection, Int)
    case turn(ConversationTurn)
    case turnChapter(ConversationTurn, Chapter)

    var id: String {
        switch self {
        case .sourceItem: return "source-item"
        case .overview: return "overview"
        case .chapter(let chapter): return "chapter-\(chapter.id)"
        case .mediaChapter(let chapter, _): return "media-chapter-\(chapter.id)"
        case .listeningMapScene(let scene, _): return "listening-map-scene-\(scene.id)"
        case .interjection(let interjection): return "interjection-\(interjection.id)"
        case .importedCommentary(_, let margin, _): return "imported-commentary-\(margin.id)"
        case .turn(let turn): return "turn-\(turn.id)"
        case .turnChapter(let turn, let chapter): return "turn-chapter-\(turn.id)-\(chapter.id)"
        }
    }

    var percent: Int {
        switch self {
        case .sourceItem: return 0
        case .overview: return 0
        case .chapter(let chapter): return chapter.percent
        case .mediaChapter(_, let percent): return percent
        case .listeningMapScene(_, let percent): return percent
        case .interjection(let interjection):
            guard interjection.targetType == .item else { return 101 }
            // A Margin with no place (#4233) has zeros, not a position: it sorts after every placed entry.
            return interjection.hasPlace ? interjection.roughPercent : MarginPlacePresentation.timelineSortPosition
        case .importedCommentary(_, _, let percent): return percent
        case .turn: return 101
        case .turnChapter: return 101
        }
    }

    var sortRank: Int {
        switch self {
        case .sourceItem: return -2
        case .overview: return -1
        case .chapter, .mediaChapter: return 0
        case .listeningMapScene: return 1
        case .interjection(let interjection): return interjection.targetType == .item ? 2 : 5
        case .importedCommentary: return 3
        case .turn: return 4
        case .turnChapter: return 5
        }
    }

    var interjectionMediaTimeMs: Int? {
        switch self {
        case .interjection(let interjection): return interjection.hasPlace ? interjection.anchor.mediaTimeMs : nil
        case .importedCommentary(_, let margin, _): return margin.resolution.localMediaTimeMs
        default: return nil
        }
    }
}

private struct TimelineRow: View {
    let percent: String
    let title: String
    let subtitle: String
    var isCurrent = false

    var body: some View {
        ProductPanel(isHighlighted: isCurrent) {
            HStack(alignment: .top, spacing: 14) {
                Text(percent)
                    .font(.headline)
                    .foregroundStyle(AppColors.green)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline)
                        if isCurrent {
                            Text("NOW")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppColors.text)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(AppColors.accentSoft)
                                .clipShape(Capsule())
                        }
                    }
                    // A chapter with no description or summary draws no second line (#2060).
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .lineLimit(3)
                    }
                }
            }
        }
        .accessibilityValue(isCurrent ? "Current chapter" : "")
    }
}

private struct TimelineInterjectionRow: View {
    let interjectionID: String
    let percent: String
    let subtitle: String
    let isStarred: Bool
    let privateNote: String?
    let open: () -> Void
    let toggleStar: () -> Void

    var body: some View {
        ProductPanel {
            HStack(alignment: .top, spacing: 10) {
                Button(action: open) {
                    HStack(alignment: .top, spacing: 14) {
                        Text(percent)
                            .font(.headline)
                            .foregroundStyle(AppColors.green)
                            .frame(width: 64, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Margin")
                                .font(.headline)
                                .foregroundStyle(AppColors.text)
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                                .lineLimit(3)
                            if let privateNote = privateNote?.nilIfEmpty {
                                Label(privateNote, systemImage: "note.text")
                                    .font(.caption)
                                    .foregroundStyle(AppColors.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(RowAccessibilityLabel.label("Open Margin", row: percent, subtitle))
                .accessibilityIdentifier("timeline.interjection.open.\(interjectionID)")

                Button(action: toggleStar) {
                    Image(systemName: isStarred ? "star.fill" : "star")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(isStarred ? AppColors.star : AppColors.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The label names the action, which already says the state; a value would read it twice.
                .accessibilityLabel(isStarred ? "Remove sharing star" : "Star Margin for sharing")
                .accessibilityIdentifier("timeline.interjection.star.\(interjectionID)")
            }
        }
    }
}

private struct Pill: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(AppColors.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppColors.softGreen)
            .clipShape(Capsule())
    }
}

private func turnTitle(_ turn: ConversationTurn) -> String {
    ConversationTurnTitle.numbered(turn)
}

private func turnBadge(_ turn: ConversationTurn) -> String {
    if turn.role == "user" || turn.turnType == "user_response" {
        return "YOU"
    }
    return "AI"
}

private func interjectionPreview(_ interjection: Interjection) -> String {
    if let displayText = interjection.displayText?.trimmingCharacters(in: .whitespacesAndNewlines),
       !displayText.isEmpty {
        return displayText
    }
    if let cleaned = interjection.cleanedTranscript?.trimmingCharacters(in: .whitespacesAndNewlines),
       !cleaned.isEmpty {
        return cleaned
    }
    if let transcript = interjection.transcript?.trimmingCharacters(in: .whitespacesAndNewlines),
       !transcript.isEmpty {
        return transcript
    }
    return TranscriptionFailureWording.marginStatus(transcriptionStatus: interjection.transcriptionStatus, speechRecognitionOff: SpeechRecognitionAccess.isOff, speechRecognitionNotYetAsked: SpeechAskController.marginIsWaitingForAnswer(MarginIdentity.make(sessionId: interjection.sessionId, interjectionId: interjection.id))) ?? interjection.transcriptionStatus
}

private struct LightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .foregroundStyle(AppColors.text)
            .background(AppColors.panel.opacity(configuration.isPressed ? 0.75 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .expandedHitArea(vertical: 1)
    }
}

private struct RoundPlaybackButtonStyle: ButtonStyle {
    /// A size smaller in the landscape split's column (#5490) and the compact dock (#5803).
    @Environment(\.playerCompactTransport) private var compactTransport

    func makeBody(configuration: Configuration) -> some View {
        let side: CGFloat = compactTransport ? PlayerSplitControlSize.skipDiameter : 62
        configuration.label
            .font(compactTransport ? .title3 : .title2)
            .modifier(CompactTransportGlyph(isOn: compactTransport))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(AppColors.watchControl.opacity(configuration.isPressed ? 0.72 : 1))
            .clipShape(Circle())
    }
}

/// The compact transport's glyphs stop growing at `cap` (#5803): its circles stay 44 / 56 pt at every text size, and at
/// accessibility5 a `.title3` "gobackward.15" outgrew its 44 pt circle and was clipped to just "15", so back and forward
/// looked the same (Test Desk on 8de22e4). Past the cap a long press shows the button full size (the Large Content
/// Viewer), as the compact time does. Now's larger circles keep their growing glyphs.
private struct CompactTransportGlyph: ViewModifier {
    /// `PlayerDockLayout.compactGlyphCap`.
    static let cap: DynamicTypeSize = .xLarge

    let isOn: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content
                .dynamicTypeSize(...Self.cap)
                .accessibilityShowsLargeContentViewer()
        } else {
            content
        }
    }
}

private struct PlaybackControlLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let systemImage: String

    @ViewBuilder
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                Text(title)
                    .multilineTextAlignment(.center)
            }
        } else {
            // Short control words ("Sleep", "Mix") shrink a little rather than wrap mid-word
            // when a wide rate label ("2.00×") squeezes the row.
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

private struct MainPlaybackButtonStyle: ButtonStyle {
    /// A size smaller in the landscape split's column (#5490) and the compact dock (#5803).
    @Environment(\.playerCompactTransport) private var compactTransport

    func makeBody(configuration: Configuration) -> some View {
        let side: CGFloat = compactTransport ? PlayerSplitControlSize.playDiameter : 76
        configuration.label
            .font(compactTransport ? .title3 : .title2)
            .modifier(CompactTransportGlyph(isOn: compactTransport))
            .foregroundStyle(AppColors.interjectText)
            .frame(width: side, height: side)
            .background(AppColors.listeningAccent.opacity(configuration.isPressed ? 0.75 : 1))
            .clipShape(Circle())
    }
}

private struct WatchSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background(AppColors.watchControl.opacity(configuration.isPressed ? 0.72 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Holds the Timeline pull tracker by reference: it changes on every overscroll frame, and none of that is drawn,
/// so it must not re-run the playback screen's body (#4816).
private final class TimelinePullHolder {
    var tracker = TimelinePullTracker()
}

#if DEBUG
/// The last room the player on its side counted, written for the app-hosted layout tests to print (#5490).
@MainActor
enum PlayerSplitRoomProbe {
    static var room = ""
    static var offered = ""
    static var slot = ""
    static var slotInsets = ""
    static var card = ""
    static var cardDrawn: CGRect = .null
    /// Whether a card's scrolled words have more below, which is when its chevron shows.
    static var moreWordsBelow = true
    /// The tallest the player's own content has measured since a test set this to 0. Taller than the window means the pane
    /// grew past its room (#6910).
    static var tallestScreen: CGFloat = 0
    static var line: String { [room, offered, slot, slotInsets, card].joined(separator: "; ") }
}
#endif
