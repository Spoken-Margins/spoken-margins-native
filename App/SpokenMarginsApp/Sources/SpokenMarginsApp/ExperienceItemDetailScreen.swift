import SwiftUI
import SessionKit
import SessionKitPersistence

struct ExperienceItemDetailScreen: View {
    /// The tab the back button lands on (#3214): the Item screen replaces the tab view, so back shows the tab
    /// the listener left. It names that tab instead of always saying "Library".
    let backTitle: String

    init(backTitle: String = AppRoot.library.itemBackTitle) {
        self.backTitle = backTitle
    }

    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var sharingCoordinator: Build23SharingCoordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.liveSessionWindow) private var liveSessionWindow
    /// Saved live-session photos for Recent Margins (#4180), observed directly so they appear once the launch load finishes.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared

    /// Settings › About › Labs: "Find the good parts with your AI" (#5475).
    @AppStorage(GoodPartsLabs.defaultsKey) private var goodPartsLabsOn = false
    /// The followed show this item came from, for **Show less like this** (#4046 PR 12); nil for an item from no followed show.
    @State private var showLessTarget: ShowLessTarget?
    @State private var confirmsTrash = false
    /// Why Share has nothing to send, when it has none (#4229).
    @State private var shareExplanation: ItemShareStart.Explanation?
    /// Share is re-reading the item's Margins; a second tap meanwhile does nothing.
    @State private var checksShare = false
    @State private var confirmsNewSession = false
    @State private var showsAdvanced = false
    /// Set while Continue waits on the "hear new Margins first?" question (#474). The item screen asks it only when no friend Margins wait (#3219).
    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?
    @State private var episodeLinkStatus = ImportedFileEpisodeLinker.Status()
    /// True while a link or unlink saves, so a second tap cannot race it.
    @State private var isChangingEpisodeLink = false
    @State private var asksForEpisodeLink = false
    @State private var episodeLinkText = ""
    @State private var showsReactions = false
    @State private var collectionItem: LibraryItemRow?
    /// The arrival preview (#3216): Play on an item a friend's unheard Margins arrived on, before the listener has a place.
    @State private var showsArrivalPreview = false
    /// The preview was brought up by a row's ▶ (#5704): its Back goes home, so the page the listener never asked for
    /// leaves with it.
    @State private var arrivalOpenedFromRow = false
    /// A Margin with no place, opened from Recent Margins (#4233): it has no moment to show in the Timeline.
    @State private var unplacedMargin: MarginRow?
    /// A friend's Margin opened from the Margins section: its details, as on the Margins tab (#5685).
    @State private var selectedSharedMargin: SharedMarginRow?
    /// The reading view: every Margin here in full (#5685).
    @State private var showsReadingView = false
    // Outside books (#1989)
    @ObservedObject private var bookShelf = OutsideBookShelf.shared
    @State private var editsBook = false
    @State private var bookTitleDraft = ""
    @State private var bookAuthorDraft = ""
    /// The document's drafts (#5523): the Drafts sheet, an earlier draft's Margins, and "Make it a draft of…".
    @State private var showsDrafts = false
    @State private var earlierDraftMargins: DraftDetail.EarlierMargins?
    @State private var makesDraftOf = false
    /// Hear less (#5875) for an item from a followed show, and a rule-guard refusal it hands back once closed.
    @State private var hearLessTarget: ShowLessTarget?
    @State private var hearLessRefusal: ListeningRuleScreens.Refusal?
    /// The friend help, from a friend's episode whose download failed (#5268).
    @State private var helpTopic: FriendHelpTopic?
    /// "Report this answer" or "Stop answers through this link" picked in the ⋯ menu (#5818).
    @State private var replyAnswerAction: ReplyAnswerMenuAction?
    /// Whether the open item is a PDF, so the menu offers "Export PDF with Margins" (#4338). Looked up off the main thread
    /// when the item opens, with the kept copy of its file when this iPhone holds one (`keptPDFOriginal`). With no copy
    /// the sheet asks the listener to choose the file (PR 6).
    @State private var isPDFItem = false
    @State private var keptPDFOriginal: URL?
    /// The kept copy of this item's Word document, when it was added as one and this iPhone holds its file: the only
    /// case the menu offers "Export Word document with Margins" (#4595).
    @State private var keptWordOriginal: URL?
    /// Line Up on a saved live session's item (#6301): what it offers, the sheet, and a count that reads it again.
    @State private var lineUpOffer: Gate1AppModel.SavedSessionLineUpOffer?
    @State private var lineUpSheet: Gate1AppModel.SavedSessionLineUpOffer?
    @State private var lineUpReads = 0
    @State private var pdfExport: PDFCommentExportModel?
    /// A tap on Play or "Skip to …" made before its start is possible, kept until it can run (#3788).
    @StateObject private var arrival = FriendArrivalPresenter()
    /// Settings' "Show when links are opened" (#5275): off means no notice here and no mark sent.
    @AppStorage(ShareLinkOpenedPolicy.defaultsKey) private var showsOpenedReceipts = true
    /// The listener's own sent links: no notice until they are read, so their own link never shows it (#5275).
    @ObservedObject private var sentLinks = SentLinkStatus.shared
    /// The item whose screen tapped Don't tell, or sent the mark from a start control; the notice changes or goes there.
    @State private var linkNoticeToldNotItemID: String?
    @State private var linkNoticeSentItemID: String?
    /// "Keep Sam’s readings together" under the friend's intro, from the second packet from one sender (#5033).
    @StateObject private var senderOffer = SenderCollectionOfferPresenter()
    /// Which friends' cards have scrolled past, so the page stays on the cards when one leaves (#6141).
    @State private var friendCardsPlace = FriendCardsPlace()
    private let episodeLinker = ImportedFileEpisodeLinker()

    /// Finds whether the open item is a PDF, or a Word document with a kept original (#4338, #4595). A PDF needs only the
    /// Library row: with no kept .pdf the sheet asks for the file. Word needs a kept .docx, and a kept .docx wins over a
    /// row that reads as a PDF, so no row offers the wrong export.
    private func refreshKeptOriginal() async {
        let id = model.selectedItem.id
        guard !id.isEmpty, let row = model.libraryItems.first(where: { $0.id == id }) else {
            isPDFItem = false
            keptPDFOriginal = nil
            keptWordOriginal = nil
            return
        }
        let isPDF = LibraryQueryEngine.isPDF(row)
        let kept = await model.keptOriginal(itemId: id)
        guard id == model.selectedItem.id else { return }
        isPDFItem = isPDF && kept?.kind != .docx
        keptPDFOriginal = isPDF && kept?.kind == .pdf ? kept?.url : nil
        // The kept file's own kind is authoritative for Word: a file named "x.pdf.docx" reads as a PDF row by its name.
        keptWordOriginal = kept?.kind == .docx ? kept?.url : nil
    }

    /// Line Up with a Transcript on a saved live session's item, and once lined up, Line Up Again and Undo Line Up
    /// (#6301 Design).
    @ViewBuilder
    private func lineUpMenuItems(_ offer: Gate1AppModel.SavedSessionLineUpOffer) -> some View {
        Button(offer.canUndo ? "Line Up Again" : "Line Up with a Transcript", systemImage: "text.line.first.and.arrowtriangle.forward") {
            lineUpSheet = offer
        }
        .accessibilityIdentifier("item.menu.lineUp")
        if offer.canUndo {
            Button("Undo Line Up", systemImage: "arrow.uturn.backward") { undoLineUp(itemId: offer.itemId) }
                .accessibilityIdentifier("item.menu.lineUp.undo")
        }
    }

    private func undoLineUp(itemId: String) {
        // The player lets go of the item before its Margins move back, as for Line Up.
        model.hangTelemetry.labels.scoped("savedSessionLineUpRelease") { model.releaseSavedSessionFromPlayer(itemId: itemId) }
        Task {
            do {
                try await model.undoSavedSessionLineUp(itemId: itemId)
                // Labelled, so a hang here reports its operation (#2255).
                model.hangTelemetry.labels.scoped("savedSessionLineUpUndone") {
                    model.reportConfirmation(Gate1AppModel.savedSessionLineUpUndoneLine)
                }
            } catch {
                model.reportFailure(error, context: "Couldn't undo the line-up")
            }
            lineUpReads += 1
        }
    }

    private func openPDFExport() {
        guard isPDFItem else { return }
        openCommentExport(original: keptPDFOriginal, document: .pdf)
    }

    private func openWordExport() {
        guard let original = keptWordOriginal else { return }
        openCommentExport(original: original, document: .word)
    }

    private func openCommentExport(original: URL?, document: PDFCommentExportState.Document) {
        let id = model.selectedItem.id
        pdfExport = PDFCommentExportModel(
            itemId: id, itemTitle: model.selectedItem.title,
            sourceReference: model.selectedItem.externalReference, original: original,
            margins: model.ownMargins(itemId: id), store: model.store, originals: try? model.pdfOriginalStore(),
            document: document)
    }

    // The page is built in stages, each behind its own `AnyView` (#5993). A `some View` body is one concrete type made of
    // every stack, modifier and `some View` helper it uses, and SwiftUI and the Swift runtime build a newly shown screen by
    // recursing through that whole type in one call stack. As one type this page took 1,328 KB of main-thread stack to open
    // from a Library row, and an iPhone has 1 MB, so Build 39 crashed there (a simulator has 8 MB). `AnyView` ends the
    // recursion: what it holds is built later, from a shallow stack. `ScreenStackBudgetTests` opens this page from the
    // app's root and holds it to a budget well under the phone's limit.
    var body: some View {
        NavigationStack {
            AnyView(presentations(AnyView(lifecycle(AnyView(chrome)))))
                .miniPlayerKeepOut()
        }
    }

    /// The page, read for scrolling: a scroll view keeps its offset when a friend's card above the visible part leaves, so
    /// the page goes back to the cards itself (#6141, `FriendCardsPlace`).
    private var chrome: some View {
        ScrollViewReader { reader in
            AnyView(page.onChange(of: friendCards) { before, after in
                friendCardsPlace.cardsChanged(from: before, to: after, page: reader)
            })
        }
    }

    private var friendCards: FriendCardLeaving.Cards {
        .init(itemId: model.selectedItem.id, cardIds: sharingCoordinator.importedLayers.map(\.id))
    }

    /// The scrolling page, its pinned start controls and its header.
    private var page: some View {
        ScrollView {
            // A plain stack, not a lazy one: on a friend's item the lazy stack's placement and its on-screen
            // bookkeeping fed each other and never settled, freezing the screen on scroll (#3781). The sections are short.
            AnyView(
            VStack(alignment: .leading, spacing: 22) {
                pageSections
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 30 : 18)
            .padding(.vertical, 22)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
            )
        }
        // The main listening button stays pinned at the bottom, within thumb reach, above the mini player (#149).
        .safeAreaInset(edge: .bottom, spacing: 0) { AnyView(pinnedStart) }
        .background(AppColors.bone)
        // A container, not a stamp: a bare identifier here is copied onto the pinned Play and "Skip to"
        // buttons in the inset above and replaces their own, so tests and journeys can't find them (#3818).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("item.screen")
        .announcesScreenChange()
        .arrivalVisit(restartingOn: model.selectedItem.id)
        .navigationTitle(outsideBookKind != nil ? "Book" : model.selectedItem.sourceNoun.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: model.openHome) {
                    Label(backTitle, systemImage: "arrow.left")
                }
                .accessibilityLabel("Back to \(backTitle)")
                .accessibilityIdentifier("item.home.button")
            }
            // Share sits before the options menu, so the header reads back, title, Share, options (#4229). It is the
            // friend sheet the player opens; Export, in the menu, takes text out for yourself.
            if !model.selectedItem.id.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: share) {
                        Label("Share Margins", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Share Margins")
                    .accessibilityHint("Sends your Margins here to a friend")
                    .accessibilityIdentifier("item.share.button")
                }
            }
            ToolbarItem(placement: .topBarTrailing) { AnyView(optionsMenu) }
        }
    }

    /// The page's sections, inside its plain stack.
    @ViewBuilder
    private var pageSections: some View {
        // Each section is its own `AnyView` too, so no one stack holds every section's type at once (#5993).
        if let bookKind = outsideBookKind {
          // An outside book's page (#1989): the hero and its sessions. Description, completion, structure,
          // Listening Map, download and "Skip to your Margins" don't apply to a book played or read elsewhere.
          OutsideBookPageContent(
              itemId: model.selectedItem.id, kind: bookKind, title: model.selectedItem.title,
              author: bookShelf.entry(itemId: model.selectedItem.id)?.author,
              margins: itemMargins,
              onOpen: { unplacedMargin = $0 },
              onReadAll: { showsReadingView = true },
              onChangeStop: { sessionId, text in
                  let itemId = model.selectedItem.id
                  Task { await model.changeOutsideBookStop(itemId: itemId, sessionId: sessionId, kind: bookKind, text: text) }
              }
          )
        } else {
          // A friend's waiting Margins lead: who sent them, then the title, then how many and what a
          // Margin is (#3219), whether or not they can play yet (#5400). Mark complete stays in the options
          // menu until the ones that play are heard (2026-11-02).
          let friendIntro = self.friendIntro
          let introHasPlayable = (friendIntro?.playableCount ?? 0) > 0
          if let friendIntro { FriendMarginsSenderLine(intro: friendIntro) }
          AnyView(friendLinkNotice)
          // "Draft 2 of 2 ›" sits at the top of the scroll, right above the title (#5523).
          DraftLine(drafts: model.selectedItem.drafts) { showsDrafts = true }
          AnyView(hero)
          // Only the free opening came in (#7148): said right under the title, from the first draw.
          if model.selectedItem.openingOnly == true {
              GetTheRestStrip(itemId: model.selectedItem.id, wholeId: wholeArticleId, offersListen: wholeTakesMainButton == nil)
          }
          // Where this draft changed, and where the draft before it had Margins on revised passages (#6006).
          if let changes = model.selectedItem.drafts.offeredChanges, model.draftChangesCanPlay(itemId: model.selectedItem.id) {
              DraftChangeStrip(plan: changes) // only with the run it maps (Design: the strip shows only when the run is offered)
          }
          if let question = model.selectedItem.drafts.question {
              DraftQuestionPanel(
                  itemId: model.selectedItem.id, question: question,
                  thisAddedAt: model.libraryItems.first { $0.id == model.selectedItem.id }?.addedAt,
                  thisTextCharacterCount: model.selectedItem.lengthTextCharacterCount)
              .transition(.opacity.combined(with: .move(edge: .top)))
          }
          // At the accessibility text sizes the status lines and the second choice sit here, under the
          // title, and only the main button stays pinned, so the pinned area leaves room to read (#5110).
          // Below those sizes the layout pins every part, so the choices aren't worked out a second time.
          if ItemStartControlsLayout(accessibilityTextSize: dynamicTypeSize.isAccessibilitySize) != .allPinned {
              // Above every section, so its lines and second choice leaving on their own (audio prepared) moved the whole
              // page up: the block never gives back room this visit (#6512). Arrivals are not held, so the listener's own
              // Prepare is answered at once; one arriving on its own mid-visit (a friend's Margins coming in while the page
              // is open) still moves the page, a rare case left for the next pass.
              let inlineStart = startControls(.inline)
              HoldsArrival(key: "item.inlineStart", isPresent: inlineStart.drawsAnything, keepsRoomWhenGone: true,
                           holdsArrivals: false) {
                  VStack(alignment: .leading, spacing: 8) { inlineStart }
              }
          }
          if let friendIntro { FriendMarginsSummary(intro: friendIntro, receipt: sharingCoordinator.introReceipt) }
          SenderCollectionOfferRow(presenter: senderOffer)
          if let description = model.selectedItem.descriptionText {
              ItemDescriptionPreview(text: description).id(model.selectedItem.id)
          }
          AnyView(secondaryActions)
          // An intro with nothing that plays doesn't hold Mark complete back: an unplaced Margin the friend
          // never taps would hide it for good (#5400).
          if !introHasPlayable { AnyView(completionControl) }
          AnyView(downloadRecovery)
          ItemLastFailureCard(itemId: model.selectedItem.id)
          if !sharingCoordinator.importedLayers.isEmpty {
              Build23ImportedMarginPresentation(
                  coordinator: sharingCoordinator, hidesHeading: friendIntro != nil, friendIntroShowing: friendIntro != nil,
                  place: friendCardsPlace
              )
              .id(FriendCardsPlace.headingID)
          }
          AnyView(belowFriendCards)
        }
    }

    /// The sections under the friends' cards, as one block so its top marks where the cards were once the last one has
    /// left (#6141). Same spacing as the page, so the block draws as the page did.
    private var belowFriendCards: some View {
        VStack(alignment: .leading, spacing: 22) {
          AnyView(reactionsEntry)
          SourceFollowSuggestionCard()
          ManualSourceFollowButton()
          if !model.selectedItem.overview.isEmpty { AnyView(overview) }
          // A PDF's Paper note: purpose, findings and evidence from the listener's own Margins (#4340).
          if model.offersPaperNote(itemId: model.selectedItem.id) { PaperNoteSection() }
          AnyView(sessions)
          AnyView(structure)
          if let edition = model.selectedListeningEdition { ListeningEditionScenes(edition: edition) }
          // A map that follows the publisher's chapters shows on the chapter rows, not as a second list (#2060).
          if !model.selectedItem.listeningMapScenes.isEmpty, !model.selectedItem.listeningMapFollowsChapters { AnyView(listeningMap) }
          AnyView(recentMargins)
          EarlierDraftMarginsRows(drafts: model.selectedItem.drafts) { earlierDraftMargins = $0 }
          AnyView(itemLinks)
          AnyView(advanced)
        }
        .id(FriendCardsPlace.afterCardsID)
    }

    private var pinnedStart: some View {
        VStack(alignment: .leading, spacing: 8) {
            if outsideBookKind != nil {
                bookStartButton
            } else if let whole = wholeTakesMainButton {
                // The best button must not play the short one once the whole article is here (#7148).
                Button { _ = model.startItem(id: whole) } label: {
                    Label(FreeOpening.listenToWhole, systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("item.listenToWhole.button")
            } else {
                startControls(.pinned)
            }
        }
        .padding(.horizontal, horizontalSizeClass == .regular ? 30 : 18)
        .padding(.vertical, 10)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
        .background(AppColors.bone)
        // A bone fade 22 pt above the pinned buttons, so rows no longer show around them (#2060, Defaults taken 15).
        .background(alignment: .top) {
            LinearGradient(colors: [AppColors.bone.opacity(0), AppColors.bone], startPoint: .top, endPoint: .bottom)
                .frame(height: 22)
                .offset(y: -22)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var optionsMenu: some View {
        Menu {
            if !model.selectedItem.id.isEmpty {
                Button("Share Margins", systemImage: "square.and.arrow.up", action: share)
                    .accessibilityIdentifier("item.menu.share.button")
            }
          if outsideBookKind != nil {
            bookMenuItems
          } else {
            Button("Export", systemImage: "doc.text") {
                model.openExport(sessionId: model.selectedItem.sessions.first?.id)
            }
            .disabled(model.selectedItem.sessions.isEmpty)
            if let lineUpOffer { lineUpMenuItems(lineUpOffer) }
            // A copy of the PDF with the listener's own Margins as comments (#4338). For every PDF item: with no
            // copy on this iPhone the sheet asks for the file. Off while the item has no Margin of the listener's own.
            if isPDFItem {
                Button(PDFCommentExportState.Document.pdf.menuTitle, systemImage: "doc.richtext", action: openPDFExport)
                    .disabled(model.ownMargins(itemId: model.selectedItem.id).isEmpty)
                    .accessibilityIdentifier("item.menu.exportPDF.button")
            }
            // The same for a Word document: a copy with the listener's own Margins as real Word comments (#4595).
            if keptWordOriginal != nil {
                Button(PDFCommentExportState.Document.word.menuTitle, systemImage: "doc.text", action: openWordExport)
                    .disabled(model.ownMargins(itemId: model.selectedItem.id).isEmpty)
                    .accessibilityIdentifier("item.menu.exportWord.button")
            }
            // Someone else's paper (#5603): kept out of notes, Readwise and Zotero, and "Send the paper back" when the
            // listener stops. Only on a PDF or Word document.
            if isPDFItem || keptWordOriginal != nil {
                Toggle(isOn: Binding(
                    get: { model.selectedItem.feedbackPaper },
                    set: { model.setFeedbackPaper(itemId: model.selectedItem.id, $0) }
                )) {
                    Label(PaperBack.markTitle, systemImage: "person.text.rectangle")
                }
                .accessibilityIdentifier("item.menu.theirPaper.toggle")
                .accessibilityHint("Someone else's paper you're giving feedback on: kept out of your notes, Readwise and Zotero, with Send the paper back when you stop")
            }
            quickActionButtons
            // Find the good parts (#5475): Labs on, a long text item.
            if GoodPartsLabs.offers(labsOn: goodPartsLabsOn, item: model.selectedItem) {
                Button(GoodPartsSheetWords.menuTitle, systemImage: GoodPartsSheetWords.menuSymbol) { model.openFindGoodParts() }
                    .accessibilityIdentifier("item.menu.findGoodParts")
            }
            // A missed match (a renamed file, a heavy rewrite) is linked by hand (#5523).
            if offersMakeDraftOf {
                Button("Make it a draft of…", systemImage: "doc.on.doc") { makesDraftOf = true }
                    .accessibilityIdentifier("item.menu.makeDraftOf.button")
            }
            // An episode or post from a followed show: Hear less… (#5875, was Show less like this, #4046 PR 12). An item
            // from an unfollowed show, a friend or a file gets none.
            if let target = showLessTarget {
                Button(HearLessWords.menuTitle, systemImage: HearLessWords.menuSymbol) { hearLessTarget = target }
                    .accessibilityHint(HearLessWords.menuHint)
                    .accessibilityIdentifier("item.menu.hearLess.button")
            }
            if episodeLinkStatus.canLink && !episodeLinkStatus.canChange {
                Button("Episode can't change: friends' Margins are on it", systemImage: "link") {}
                    .disabled(true)
            }
            if episodeLinkStatus.canLink && episodeLinkStatus.canChange {
                Button(
                    episodeLinkStatus.episodeTitle == nil ? "This is a podcast episode…" : "Change linked episode…",
                    systemImage: "link.badge.plus"
                ) {
                    episodeLinkText = ""
                    asksForEpisodeLink = true
                }
                .disabled(isChangingEpisodeLink)
                .accessibilityIdentifier("item.linkEpisode.button")
                if episodeLinkStatus.episodeTitle != nil {
                    Button("Unlink episode", systemImage: "minus.circle") { unlinkEpisode() }
                        .disabled(isChangingEpisodeLink)
                }
            }
            // A friend's link opens its share page, where the report form is; no account and no key (#2239).
            ForEach(sharingCoordinator.reportEntries) { entry in
                Link(destination: entry.url) {
                    Label(entry.title, systemImage: "flag")
                }
                .accessibilityHint("Opens the share page in your browser, where you can report this link.")
                .accessibilityIdentifier("item.reportLink.\(entry.id)")
            }
            // An answer through one of this phone's reply boxes: its card's report and stop controls, here as well, since
            // the card goes with the answer's last visible Margin (#5818).
            ReplyAnswerMenuSections(entries: sharingCoordinator.replyAnswerEntries, action: $replyAnswerAction)
            if !model.selectedItem.id.isEmpty {
                Button("Move to Recently Deleted", systemImage: "trash", role: .destructive) {
                    confirmsTrash = true
                }
                .accessibilityIdentifier("item.delete.button")
            }
          }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("\(model.selectedItem.sourceNoun.capitalized) options")
        // One fixed id whatever the source is called, so tests and the Test Desk open the menu by id, not by its
        // noun-dependent label (#5755).
        .accessibilityIdentifier(ItemOptionsMenu.identifier)
    }

    /// The tasks and observers that follow the item shown.
    private func lifecycle(_ content: AnyView) -> some View {
        content
            .task(id: model.selectedItem.id) { await refreshEpisodeLinkStatus() }
            .task(id: "\(model.selectedItem.id)|\(model.feedSubscriptions.count)") {
                showLessTarget = await model.showLessTarget(itemId: model.selectedItem.id)
            }
            .trackedFullScreenCover(isPresented: $showsArrivalPreview) {
                MarginsArrivalPreviewView(starting: sendingOpenedReceipt, back: arrivalBack)
                    .environmentObject(model)
            }
            // Runs again when the item's Library row arrives, so the entry is not missed on a screen opened before the row.
            .task(id: "\(model.selectedItem.id)|\(model.libraryItems.contains { $0.id == model.selectedItem.id })") {
                await refreshKeptOriginal()
            }
            .task(id: "\(model.selectedItem.id)|\(lineUpReads)") {
                let id = model.selectedItem.id
                let offer = await model.savedSessionLineUpOffer(itemId: id)
                if id == model.selectedItem.id { lineUpOffer = offer }
            }
            .task(id: WrittenMarginReadings.waitingKey(model.selectedItem)) { WrittenMarginReadings.prepare(newSharedMargins) } // readings ready before "Skip to the Margins" (#3365)
            .task {
                await sentLinks.load() // the listener's own links, so opening one never signals it (#5275)
                // A row's ▶ opened this page because the preview is due (#5704): press Play once the links are read, so
                // the preview's starts send "Opened". A page gone while the links were read presses nothing.
                guard !Task.isCancelled else { return }
                if model.takeRowStartPlay(itemId: model.selectedItem.id) {
                    playTapped(holdsEarlyTap: !newSharedMargins.isEmpty, fromRow: true)
                }
            }
            .onAppear { senderOffer.refresh(model: model, arriving: !newSharedMargins.isEmpty) }
            .onChange(of: senderOfferKey) { senderOffer.refresh(model: model, arriving: !newSharedMargins.isEmpty) }
            .onDisappear {
                WrittenMarginReadings.leftItemScreen(model.selectedItem.id)
                arrival.cancel()
            }
    }

    /// The sheets, alerts and offers the page presents.
    private func presentations(_ content: AnyView) -> some View {
        AnyView(content
            .trackedSheet(item: $pdfExport) { export in
                PDFCommentExportSheet(export: export) { count in
                    model.presentFeedback(UserFeedbackEvent(kind: .success, message: PDFCommentExportState.doneMessage(count: count)))
                }
                .environmentObject(model) // the Tidy version card it opens acts through the model (#4339)
            }
            .trackedSheet(item: $lineUpSheet) { offer in
                LiveSessionLineUpView(offer: offer) { count, name in
                    lineUpSheet = nil
                    lineUpReads += 1
                    model.reportConfirmation(
                        Gate1AppModel.savedSessionLinedUpLine(count: count, transcriptName: name),
                        action: UserFeedbackEvent.Action(
                            title: "Undo", accessibilityLabel: "Undo Line Up", identifier: "item.lineUp.undo.banner",
                            perform: { undoLineUp(itemId: offer.itemId) }
                        ),
                        naming: name
                    )
                }
                .environmentObject(model)
            }
            .trackedSheet(item: $collectionItem) { item in
                ItemCollectionSheet(item: item).environmentObject(model)
            }
            .trackedSheet(isPresented: $showsReactions) {
                ExperienceReactionsScreen().environmentObject(model)
            }
            .trackedSheet(item: $unplacedMargin) { row in
                ExperienceMarginDetailView(row: row).environmentObject(model)
            }
            .trackedSheet(item: $selectedSharedMargin) { row in
                SharedMarginDetailView(row: row).environmentObject(model)
            }
            .trackedSheet(isPresented: $showsReadingView) {
                MarginsReadingView(itemId: model.selectedItem.id, itemTitle: model.selectedItem.title).environmentObject(model)
            }
            .trackedSheet(item: $hearLessTarget) { target in
                HearLessSheet(model: model, subject: .item(target)) { refusal in hearLessRefusal = refusal }
                    .environmentObject(model)
            }
            .alert(
                hearLessRefusal?.title ?? "",
                isPresented: Binding(get: { hearLessRefusal != nil }, set: { if !$0 { hearLessRefusal = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(hearLessRefusal?.message ?? "")
            }
            .trackedSheet(isPresented: $showsDrafts) {
                DraftsSheet(drafts: model.selectedItem.drafts, currentItemId: model.selectedItem.id).environmentObject(model)
            }
            .trackedSheet(item: $earlierDraftMargins) { earlier in
                MarginsReadingView(itemId: earlier.id, itemTitle: "\(model.selectedItem.title), draft \(earlier.number)")
                    .environmentObject(model)
            }
            .trackedSheet(isPresented: $makesDraftOf) {
                MakeDraftOfSheet(itemId: model.selectedItem.id).environmentObject(model)
            }
            .trackedSheet(item: $helpTopic) { FriendHelpScreen(focus: $0) }
            .replyAnswerMenuPresentations($replyAnswerAction, replyBoxes: sharingCoordinator.replyBoxes)
        )
            .alert("Which episode is this?", isPresented: $asksForEpisodeLink) {
                TextField("Episode link", text: $episodeLinkText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Link") { linkEpisode() }
            } message: {
                Text("Paste the link to this episode, like the one a friend shared. Margins a friend shares by link for it will then land on this file.")
            }
            .alert(
                shareExplanation?.title ?? "",
                isPresented: Binding(get: { shareExplanation != nil }, set: { if !$0 { shareExplanation = nil } }),
                presenting: shareExplanation
        ) { _ in
                Button("OK", role: .cancel) {}
            } message: { explanation in
                Text(explanation.message)
            }
            .alert("Edit Title and Author", isPresented: $editsBook) {
                TextField("Title", text: $bookTitleDraft)
                TextField("Author", text: $bookAuthorDraft)
                Button("Save") { model.editOutsideBook(itemId: model.selectedItem.id, title: bookTitleDraft, author: bookAuthorDraft) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Move to Recently Deleted?", isPresented: $confirmsTrash) {
                Button("Cancel", role: .cancel) {}
                Button("Move to Recently Deleted", role: .destructive) {
                    model.moveItemToTrash(id: model.selectedItem.id)
                }
            } message: {
                Text("\(model.selectedItem.title) can be restored from Settings.")
            }
            .confirmationDialog("Start a separate listening session?", isPresented: $confirmsNewSession) {
                Button("Start New Session") {
                    model.noteItemStartForStopTrail(id: model.selectedItem.id, trigger: .play) // ends Play the Stops (#5872)
                    model.startNewSession(id: model.selectedItem.id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your existing listening position and Margins remain in their current session.")
            }
            .newMarginsOffer($pendingNewMarginsOffer)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.selectedItem.title)
                .font(.title.weight(.bold))
                .screenTitle()
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            // A meeting transcript's start, length and speakers (#2997). Read in `ItemDetailLoader`, off the main actor.
            if let meetingLine = model.selectedItem.meetingLine {
                Text(meetingLine)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("item.meetingLine")
            }
            if let published = model.selectedItem.publishedDateText {
                Text("Published \(published)")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("item.publishedDate")
            }
            if let added = model.selectedItem.addedDateText {
                Text("Added \(added)")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("item.addedDate")
            }
            // Read once per render: ViewThatFits builds its content twice, and the count merges every listen (#5533).
            let marginsPill = ItemMarginsPill.text(
                ownCount: model.selectedItem.everyListenOwnMargins.count, friendIntroShowing: !newSharedMargins.isEmpty)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { metadataPills(marginsPill: marginsPill) }
                VStack(alignment: .leading, spacing: 7) { metadataPills(marginsPill: marginsPill) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func refreshEpisodeLinkStatus() async {
        let itemId = model.selectedItem.id
        guard let store = model.store, !itemId.isEmpty else {
            episodeLinkStatus = ImportedFileEpisodeLinker.Status()
            return
        }
        let read = await episodeLinker.status(itemId: itemId, store: store)
        // The listener may have moved to another item while the read ran; that item's own refresh sets its status.
        guard let status = read, !Task.isCancelled, model.selectedItem.id == itemId else { return }
        episodeLinkStatus = status
    }

    /// The header's Share and the menu's Share Margins (#4229): the friend sheet when there are Margins to send, otherwise
    /// an alert that says why. A second tap while the check runs or the sheet is up does nothing.
    private func share() {
        guard !checksShare, !model.isSharingInterjectionsPresented else { return }
        checksShare = true
        let itemId = model.selectedItem.id
        Task {
            defer { checksShare = false }
            let start = await model.itemShareStart()
            // The re-read can take a moment; if the listener has gone to another item, Share is for the one they tapped on.
            guard model.selectedItem.id == itemId else { return }
            switch start {
            // The sheet's store reads run on this task; label them for the hang probe (#4229).
            case .share: model.hangTelemetry.labels.scoped("itemShare") { model.openItemShareSheet() }
            case .nothingYet(let explanation): shareExplanation = explanation
            }
        }
    }

    private func linkEpisode() {
        guard let store = model.store, !isChangingEpisodeLink else { return }
        let itemId = model.selectedItem.id
        let pasted = episodeLinkText
        isChangingEpisodeLink = true
        Task { @MainActor in
            defer { isChangingEpisodeLink = false }
            do {
                let title = try await episodeLinker.link(itemId: itemId, to: pasted, store: store)
                await refreshEpisodeLinkStatus()
                model.hangTelemetry.labels.scoped("episodeLinked") {
                    model.refreshSpokenMarginsPackageImportAfterAddingSource()
                    model.reportConfirmation("Linked to \u{201C}\(title)\u{201D}. Margins a friend shares by link for it will land on this file.")
                }
            } catch {
                model.reportFailure(error, itemId: itemId)
            }
        }
    }

    private func unlinkEpisode() {
        guard let store = model.store, !isChangingEpisodeLink else { return }
        let itemId = model.selectedItem.id
        isChangingEpisodeLink = true
        Task { @MainActor in
            defer { isChangingEpisodeLink = false }
            do {
                try await episodeLinker.unlink(itemId: itemId, store: store)
                await refreshEpisodeLinkStatus()
                model.reportConfirmation("Episode unlinked. The file and its Margins are unchanged.")
            } catch {
                model.reportFailure(error, itemId: itemId)
            }
        }
    }

    @ViewBuilder
    private func metadataPills(marginsPill: String?) -> some View {
        // The item's total length, first (#4186): the same words the Library row uses, always the total, never the time left.
        if let length = lengthPillWords {
            metadataPill(length.visible, systemImage: "clock", accessibilityLabel: length.spoken)
        }
        if let episodeTitle = episodeLinkStatus.episodeTitle {
            metadataPill("Episode: \(episodeTitle)", systemImage: "link")
        }
        if chapterCount > 0 {
            metadataPill("\(chapterCount) chapter\(chapterCount == 1 ? "" : "s")", systemImage: "list.bullet")
        }
        if !model.selectedItem.listeningMapScenes.isEmpty, !model.selectedItem.listeningMapFollowsChapters {
            let count = model.selectedItem.listeningMapScenes.count
            metadataPill(
                "\(count) map scene\(count == 1 ? "" : "s")",
                systemImage: "map"
            )
        }
        // The listener's own Margins from every listen, as the Library row, Share and the Margins tab count them (#5533).
        // Only while a friend's intro counts Margins that play does it stand in for this count (#3788, #5400).
        if let marginsPill {
            metadataPill(marginsPill, systemImage: "quote.bubble")
                .numericTextTransition()
                .motionAnimation(.default, value: marginsPill)
        }
        if let tableCount = model.selectedItem.documentStructure?.tables.count,
           tableCount > 0 {
            metadataPill(
                "\(tableCount) table\(tableCount == 1 ? "" : "s") skipped",
                systemImage: "tablecells"
            )
        }
    }

    private var wholeArticleId: String? {
        guard model.selectedItem.openingOnly == true,
              let row = model.libraryItems.first(where: { $0.id == model.selectedItem.id }) else { return nil }
        return FreeOpening.wholeArticle(for: .init(row), in: model.libraryItems.map(FreeOpening.Copy.init))?.id
    }

    /// The whole article, when it takes the pinned button: not while a friend's Margins wait or a place is part-way.
    private var wholeTakesMainButton: String? {
        guard newSharedMargins.isEmpty, model.selectedItemPreferredContinuationSession == nil else { return nil }
        return wholeArticleId
    }

    /// Nil for a meeting transcript (its meeting line gives the length) and for text with no character count.
    private var lengthPillWords: (visible: String, spoken: String)? {
        let item = model.selectedItem
        let words = ItemLengthWords.pill(
            isNativeAudio: item.isNativeAudio,
            isMeetingTranscript: item.externalReferenceType == TranscriptItemText.referenceType,
            textCharacterCount: item.lengthTextCharacterCount,
            lengthMs: item.lengthMs,
            playbackSpeed: model.speechPlaybackRateMultiplier
        )
        guard item.openingOnly == true, !item.isNativeAudio else { return words }
        return words.map { (FreeOpening.pillPrefix + $0.visible, "Opening only, \($0.spoken)") }
    }

    private var chapterCount: Int {
        model.selectedItem.chapters.isEmpty
            ? model.selectedItem.mediaChapters.count
            : model.selectedItem.chapters.count
    }

    /// The Library row's Mark Complete, Add to Collection and Prepare Offline, as visible menu entries (#1973).
    /// They call what the row's swipe and long-press call. The row is the Library's, so an item the Library
    /// doesn't list gets none.
    @ViewBuilder private var quickActionButtons: some View {
        if let row = model.libraryItems.first(where: { $0.id == model.selectedItem.id }) {
            ForEach(ItemQuickAction.actions(for: row), id: \.self) { action in
                switch action {
                case .markComplete:
                    Button("Mark Complete", systemImage: "checkmark.circle") { model.markItemCompleted(id: row.id) }
                        .accessibilityIdentifier("item.markComplete.button")
                case .markUnfinished:
                    Button("Mark Not Complete", systemImage: "arrow.uturn.backward.circle") { model.markItemUnfinished(id: row.id) }
                        .accessibilityIdentifier("item.markUnfinished.button")
                case .markMarginsHeard:
                    Button("Mark Margins Heard", systemImage: "checkmark.bubble") { model.markItemMarginsHeard(id: row.id) }
                        .accessibilityIdentifier("item.markMarginsHeard.button")
                case .playNext:
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { model.queuePlayNext(itemId: row.id) }
                        .accessibilityIdentifier("item.playNext.button")
                case .addToQueue:
                    Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { model.queueAppend(itemId: row.id) }
                        .accessibilityIdentifier("item.addToQueue.button")
                case .addToCollection:
                    Button("Add to Collection…", systemImage: "folder.badge.plus") { collectionItem = row }
                        .accessibilityIdentifier("item.addToCollection.button")
                case .prepareOffline:
                    Button("Prepare Offline", systemImage: "arrow.down.circle") { model.prioritizeOfflinePreparation(id: row.id) }
                        .accessibilityIdentifier("item.prepareOffline.button")
                }
            }
        }
    }

    /// Mark Complete where the listener is already looking, not only in the options menu (#2393). The same
    /// action and undo the Library swipe uses; an item that finished by listening shows nothing.
    @ViewBuilder private var completionControl: some View {
        if let row = model.libraryItems.first(where: { $0.id == model.selectedItem.id }),
           let action = ItemQuickAction.completionAction(for: row) {
            Button {
                switch action {
                case .markComplete: model.markItemCompleted(id: row.id)
                case .markMarginsHeard: model.markItemMarginsHeard(id: row.id)
                default: model.markItemUnfinished(id: row.id)
                }
            } label: {
                Label(
                    action == .markComplete ? "Mark complete" : action == .markMarginsHeard ? "Mark Margins heard" : "Mark not complete",
                    systemImage: action == .markComplete ? "checkmark.circle" : action == .markMarginsHeard ? "checkmark.bubble" : "arrow.uturn.backward.circle"
                )
                .frame(maxWidth: .infinity, minHeight: 40)
                .expandedHitArea(vertical: 2)
            }
            .buttonStyle(.bordered)
            .tint(AppColors.evergreen)
            .accessibilityIdentifier(
                action == .markComplete ? "item.markCompleteVisible.button"
                    : action == .markMarginsHeard ? "item.markMarginsHeardVisible.button" : "item.markUnfinishedVisible.button")
        }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if model.selectedItemPreferredContinuationSession != nil || hasItemMargins {
            // Read once per render: the choices look through the item's Margins, and ViewThatFits builds its content twice.
            let quietMarginsLink = listeningChoices.marginsOnlyTitle != nil
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { secondaryActionButtons(quietMarginsLink: quietMarginsLink) }
                VStack(alignment: .leading, spacing: 8) { secondaryActionButtons(quietMarginsLink: quietMarginsLink) }
            }
        }
    }

    /// "Where people reacted" (#476): offered once the item has Margins from two or more people.
    @ViewBuilder
    private var reactionsEntry: some View {
        let item = model.selectedItem
        if MarginLayerSynthesis.offersReactions(
            itemId: item.id,
            layers: item.importedCommentaryLayers,
            interjections: item.importedCommentaryInterjections,
            ownMargins: model.ownMargins(itemId: item.id)
        ) {
            Button {
                showsReactions = true
            } label: {
                Label("Where people reacted", systemImage: "person.2.fill")
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .expandedHitArea(vertical: 2)
            }
            .buttonStyle(.bordered)
            .tint(AppColors.evergreen)
            .accessibilityIdentifier("item.reactions.button")
        }
    }

    /// The start controls in one place on the screen (#5110): pinned at the bottom, or at the top of the scrolling
    /// content. `ItemStartControlsLayout` says which parts each place draws at the listener's text size.
    private func startControls(_ placement: ItemStartControls.Placement) -> ItemStartControls {
        let choices = listeningChoices
        // While the friend's intro has Margins that play, a tap that can't start yet is kept (#3788, #5400). Otherwise the
        // buttons act as before.
        let holdsEarlyTap = !newSharedMargins.isEmpty
        let startup = model.selectedItemStartupAudioState
        return ItemStartControls(
            placement: placement,
            layout: ItemStartControlsLayout(accessibilityTextSize: dynamicTypeSize.isAccessibilitySize),
            preparing: [.waiting, .preparing].contains(startup)
                ? ItemStartControls.Preparing(showsSpinner: startup == .preparing, description: model.selectedItemStartupAudioProgressDescription)
                : nil,
            arrivalLine: arrival.line,
            choices: choices,
            onMainButton: { playTapped(holdsEarlyTap: holdsEarlyTap) },
            // Only "Skip to …" waits on a Margin's audio; "Listen without them" and "Play from the start" need none.
            onSecondChoice: {
                tapped(.skip, holdsEarlyTap: holdsEarlyTap && choices.secondaryAction == .reviewNewMargins(thenContinue: false))
            }
        )
    }

    /// The preview's Back: home when a row's ▶ opened it, otherwise the preview's own close.
    private var arrivalBack: (() -> Void)? {
        guard arrivalOpenedFromRow else { return nil }
        return { closeToHome() }
    }

    /// Back on a preview a row's ▶ opened (#5704): the cover closes and the screen goes home in the same update, so the
    /// page the listener never asked for is not seen on the way out.
    private func closeToHome() {
        showsArrivalPreview = false
        model.openHome() // a row-opened preview's Back
    }

    /// Play. The arrival preview comes first on a fresh item with friends' unheard Margins (#3216), by the one decision
    /// a row's ▶ asks too (#5704); otherwise Play runs as before, through the early-tap keeper (#3788).
    private func playTapped(holdsEarlyTap: Bool, fromRow: Bool = false) {
        if model.arrivalPreviewDue(itemId: model.selectedItem.id) {
            arrivalOpenedFromRow = fromRow
            showsArrivalPreview = true
            return
        }
        tapped(.play, holdsEarlyTap: holdsEarlyTap)
    }

    /// A tap on a pinned button. With the friend's intro showing it goes through the keeper, which runs it now or keeps it
    /// until it can start (#3788); the rest of the time it runs as it always did.
    private func tapped(_ choice: FriendArrivalStart.Choice, holdsEarlyTap: Bool) {
        guard holdsEarlyTap else { return start(choice) }
        arrival.tap(choice, model: model) { start($0) }
    }

    /// Plays or skips to the Margins, as the buttons are labelled now.
    private func start(_ choice: FriendArrivalStart.Choice) {
        let choices = listeningChoices
        let behind = marginsBehindPlace
        switch choice {
        case .play: perform(choices.primaryAction, behind: behind)
        case .skip: if let action = choices.secondaryAction { perform(action, behind: behind) }
        }
    }

    /// What a pinned button does. The choice is `ItemListeningChoices`'s; this only calls the model (#4125).
    private func perform(_ action: ItemListeningChoices.Action, behind: [SharedMarginReview.Entry]) {
        sendingOpenedReceipt { run(action, behind: behind) }
    }

    /// Runs a start, then tells the friend whose link brought the item that it was opened. Every start from this screen
    /// goes through here, the arrival preview's too. The links are read before the start changes what is waiting, and
    /// the mark is sent after it, so it never delays audio (#5275).
    private func sendingOpenedReceipt(_ start: () -> Void) {
        let itemId = model.selectedItem.id
        let openedLinkIDs = friendLinkArrival.linkIDs
        start()
        if !openedLinkIDs.isEmpty {
            linkNoticeSentItemID = itemId
            FriendLinkSignaller.shared.signal(ids: openedLinkIDs)
        }
    }

    private func run(_ action: ItemListeningChoices.Action, behind: [SharedMarginReview.Entry]) {
        let itemId = model.selectedItem.id
        switch action {
        case .play:
            // "Replay" is a new listen, with Margins on (#5689).
            if hasFinishedSession { model.endQuietListen(itemId: itemId, reason: .replay) }
            // Friend Margins ahead of the place play in place as the episode reaches them (#3219).
            model.continueListening(itemId: itemId, surface: .itemScreen) { pendingNewMarginsOffer = $0 }
        case .hearChanges:
            // A later draft's changed passages only, each after the Margin that asked for it (#6006).
            if let plan = model.selectedItem.drafts.offeredChanges { model.hearDraftChanges(itemId: itemId, plan: plan) }
        case .reviewOwnMargins:
            // The first of the listener's own Margins Play would still reach, from its lead-in; Next Margin or Skim goes
            // on from there (#5637). Part way through, never one behind the saved place (#5794).
            MarginsTabSource(model: model).startOwnAhead(model: model)
        case .reviewNewMargins(let thenContinue):
            // In catch-up the big button plays only what is new and pauses after it (#4785).
            model.reviewNewMargins(
                itemId: itemId, thenContinue: thenContinue, entries: thenContinue ? behind : nil, catchUp: catchUp != nil)
        case .continueWithout:
            model.continueWithoutNewMargins(NewMarginsOfferRequest(itemId: itemId, entries: behind))
        case .startFromBeginning:
            model.startItemFromBeginning(itemId: itemId, entries: behind)
        }
    }

    private var marginsBehindPlace: [SharedMarginReview.Entry] {
        model.itemScreenMarginsBehindSavedPlace(itemId: model.selectedItem.id)
    }

    /// The start controls for this item: today's single button, or the two choices when a friend's Margins wait (#3219).
    private var listeningChoices: ItemListeningChoices {
        let catchUp = catchUp
        return ItemListeningChoices(
            unheardFriendMargins: newSharedMargins.map(\.waitingMargin),
            marginsBehindPlace: marginsBehindPlace.map(\.waitingMargin),
            placeIsAtEnd: model.selectedItemSavedPlaceIsAtEnd(),
            hasFinishedSession: hasFinishedSession,
            hasContinuationSession: model.selectedItemPreferredContinuationSession != nil,
            isPreparingAudio: [.waiting, .preparing].contains(model.selectedItemStartupAudioState),
            catchUp: catchUp,
            resumesShortOfEnd: catchUp != nil && model.selectedItemCatchUpResumesARelisten(),
            ownParentDurationsMs: catchUp.map { model.catchUpOwnParentLengthsMs($0) } ?? [],
            ownMargins: MarginsTabSource(model: model).ownRowsAhead(model: model).map(MarginsTabSource.ownWaiting),
            // Only a draft read aloud on the device: a prepared narration's playhead isn't a place in the text (#6006).
            draftChanges: model.draftChangesCanPlay(itemId: model.selectedItem.id) ? model.selectedItem.drafts.offeredChanges.map {
                ItemListeningChoices.DraftChangesChoice($0, playbackSpeed: model.speechPlaybackRateMultiplier)
            } : nil
        )
    }

    /// Catch-up (#4785), as the arrival preview's decision reads it.
    private var catchUp: ConversationCatchUp? { model.selectedItemCatchUp }

    @ViewBuilder
    private func secondaryActionButtons(quietMarginsLink: Bool) -> some View {
        if model.selectedItemPreferredContinuationSession != nil {
            Button {
                confirmsNewSession = true
            } label: {
                Label("Start over", systemImage: "plus.circle")
                    .frame(minHeight: 40)
                    .expandedHitArea(vertical: 2)
            }
            .buttonStyle(.bordered)
            .tint(AppColors.evergreen)
            .accessibilityHint("Begins a separate pass. Your current place and Margins stay where they are.")
            .accessibilityIdentifier("item.startNew.button")
        }

        if hasItemMargins {
            Button {
                model.marginCollectionQuery = MarginCollectionQuery(itemID: model.selectedItem.id)
                model.openMargins()
            } label: {
                Label("Review Margins", systemImage: "quote.bubble")
                    .frame(minHeight: 40)
                    .expandedHitArea(vertical: 2)
            }
            // Beside the two start choices it is a quiet link, not a third peer button (#3219). Quiet means no fill,
            // not grey: grey text on a grey fill is how iOS draws a disabled button (#3854).
            .modifier(MarginsLinkStyleModifier(style: ItemMarginsLinkStyle.style(quiet: quietMarginsLink)))
            .accessibilityIdentifier("item.reviewMargins.button")
        }
    }

    /// The publisher's chapters with one slot under each title (#2060). Sentences rise in as the run writes them; the
    /// row being written shows placeholder bars.
    private var publisherChapterRows: some View {
        let chapters = model.selectedItem.publisherMediaChapters
        let state = model.chapterSummaryButtonState
        let writingIndex: Int? = if case .writing(let decided, _) = state.kind { decided } else { nil }
        let details = chapters.map { model.chapterDetailLine($0) }
        return ExperienceSurface {
            VStack(spacing: 0) {
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                    if index > 0 { Divider() }
                    ChapterSummaryRow(
                        chapter: chapter,
                        detail: details[index],
                        isBeingWritten: writingIndex == index,
                        play: { model.jumpToMediaChapter(chapter) }
                    )
                    .motionAnimation(.easeOut(duration: 0.45), value: details[index])
                }
            }
        }
        .onDisappear { [itemId = model.selectedItem.id] in model.leaveChapterSummaries(itemId: itemId) }
    }

    private var hasFinishedSession: Bool { model.selectedItemHasFinishedSession }

    private var overview: some View {
        ExperienceSurface {
            VStack(alignment: .leading, spacing: 10) {
                Text("Overview")
                    .font(.system(.title3, design: .serif).weight(.bold))
                Text(model.selectedItem.overview)
                    .font(.body)
                    .foregroundStyle(AppColors.secondaryText)
                    .lineSpacing(3)
            }
        }
    }

    /// An episode's publisher chapters, drawn with their exact starts and summaries (#2060).
    private var showsPublisherChapters: Bool {
        model.selectedItem.isNativeAudio && model.selectedItem.navigation.isEmpty
            && !model.selectedItem.publisherMediaChapters.isEmpty
    }

    private var structure: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsPublisherChapters {
                ChapterSummaryHeading(
                    state: model.chapterSummaryButtonState,
                    downloadFraction: model.chapterSummaryDownloadFraction,
                    summarize: { model.summarizeChapters() }
                )
            } else {
                sectionHeading("Chapters", detail: "The chapters and headings in the source itself")
            }
            if !model.selectedItem.navigation.isEmpty {
                ExperienceSurface {
                    ExperienceCanonicalNavigationTree(
                        nodes: model.selectedItem.navigation,
                        chapters: model.selectedItem.chapters,
                        action: { model.jumpToChapter($0) }
                    )
                }
            } else if showsPublisherChapters {
                publisherChapterRows
            } else if !model.selectedItem.chapters.isEmpty {
                ExperienceSurface {
                    VStack(spacing: 0) {
                        ForEach(Array(model.selectedItem.chapters.enumerated()), id: \.element.id) { index, chapter in
                            if index > 0 { Divider() }
                            Button { model.jumpToChapter(chapter) } label: {
                                GutterRow(gutterWidth: 42, spacing: 8) {
                                    Text("\(chapter.percent)%")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(AppColors.evergreen)
                                } content: {
                                    HStack {
                                        Text(chapter.title)
                                            .font(.headline)
                                            .foregroundStyle(AppColors.text)
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .foregroundStyle(AppColors.evergreen)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: 52)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("chapter.jump.\(chapter.id)")
                        }
                    }
                }
            } else if !model.selectedItem.mediaChapters.isEmpty {
                ExperienceSurface {
                    VStack(spacing: 0) {
                        ForEach(Array(model.selectedItem.mediaChapters.sorted { $0.startMs < $1.startMs }.enumerated()), id: \.element.id) { index, chapter in
                            if index > 0 { Divider() }
                            Button { model.jumpToMediaChapter(chapter) } label: {
                                GutterRow(gutterWidth: 52, alignment: .center, spacing: 12) {
                                    Text(formatPlaybackTime(chapter.startMs))
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(AppColors.evergreen)
                                } content: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(chapter.title)
                                                .font(.headline)
                                                .foregroundStyle(AppColors.text)
                                                .multilineTextAlignment(.leading)
                                            if let description = chapter.description, !description.isEmpty {
                                                Text(description)
                                                    .font(.caption)
                                                    .foregroundStyle(AppColors.secondaryText)
                                                    .lineLimit(2)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .foregroundStyle(AppColors.evergreen)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: 52)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("mediaChapter.jump.\(chapter.id)")
                        }
                    }
                }
            } else {
                ExperienceSurface {
                    Label("No chapters in this source", systemImage: "doc.text")
                        .font(.headline)
                    Text("You can listen from the beginning. A Listening Map, if you want one, is under Advanced.")
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .padding(.top, 4)
                }
            }
        }
    }

    private var listeningMap: some View {
        ExperienceListeningMapSection(
            scenes: model.selectedItem.listeningMapScenes,
            isCommunityMap: model.selectedItem.listeningMapIsCommunity,
            model: model
        )
            .equatable()
    }

    /// A Margin with a place opens in the Timeline at that place; one with no place opens its details (#4233).
    private func openRecentMargin(_ row: MarginRow) {
        // A passage no longer in a written-over text has no moment to go to: its details show its saved words (#5523).
        if model.selectedItem.drafts.placement(of: row.interjection.id) == .missing {
            unplacedMargin = row
            return
        }
        switch MarginRowTap.action(for: row.interjection) {
        case .playMoment: model.openMarginInTimeline(row)
        case .openDetails: unplacedMargin = row
        }
    }

    /// The item's Margins (#5685): "9 Margins", the first three of the same list the reading view and the Margins tab
    /// show (own and friends', hidden senders left out, so the counts agree, #5533), and a last row that opens the
    /// reading view. Shown whenever that list has a Margin, a friend's alone included.
    @ViewBuilder
    private var recentMargins: some View {
        let source = MarginsTabSource(model: model)
        let total = source.rows.count
        if total > 0 {
            // The open item's own rows, for a list read before the Margins screen's rows arrived.
            let ownFallback = MarginsControlCenter.ownIndex(itemMargins) { $0.interjection }
            VStack(alignment: .leading, spacing: 12) {
                Text(MarginCountText.count(total))
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("item.margins.heading")
                ExperienceSurface(tint: AppColors.coral.opacity(0.34)) {
                    VStack(spacing: 0) {
                        // The first rows of the reading view's page, in its order across listens (#5989); a passage
                        // no longer in a written-over text sorts after the rest there (#5523).
                        let rows = MarginsReadingSections.itemScreenRows(
                            MarginsReadingView.sections(source: source, model: model, drafts: model.selectedItem.drafts))
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider() }
                            if row.isYours, let own = source.ownRow(row) ?? ownFallback[Self.localId(row)] {
                                ownMarginRow(own)
                            } else if !row.isYours {
                                friendMarginRow(row, source: source)
                            }
                        }
                        Divider()
                        Button { showsReadingView = true } label: {
                            Text(MarginsReadingSections.itemScreenReadAllTitle(total: total))
                                .font(.headline)
                                .foregroundStyle(AppColors.evergreen)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens every Margin here in full.")
                        .accessibilityIdentifier("item.margins.readAll")
                    }
                }
                // A text written over before #5523: the one footnote under the list when a passage is gone.
                if model.selectedItem.drafts.hasMissingPassages {
                    Text(MarginPlacePresentation.passageMissingFootnote)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                        .accessibilityIdentifier("item.margins.passageMissingFootnote")
                }
            }
        }
    }

    // MARK: Outside book (#1989)

    /// The book's kind when this item is an outside book, else nil.
    private var outsideBookKind: ElsewhereKind? { OutsideBook.kind(referenceType: model.selectedItem.externalReferenceType) }

    /// The pinned Start Session, in the existing pinned slot: it opens the live session with this book's Pick up sheet.
    private var bookStartButton: some View {
        Button {
            LiveSessionLinkRouter.shared.openPickUp(bookItemId: model.selectedItem.id, window: liveSessionWindow)
        } label: {
            Label("Start Session", systemImage: "clock.badge").frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .accessibilityIdentifier("book.startSession")
    }

    /// The book's ⋯ menu after Share Margins, which every item's menu leads with.
    @ViewBuilder
    private var bookMenuItems: some View {
        Button("Export", systemImage: "doc.text") {
            model.openExport(sessionId: model.selectedItem.sessions.first?.id)
        }
        .disabled(model.selectedItem.sessions.isEmpty)
        Button("Edit Title and Author…", systemImage: "pencil") {
            bookTitleDraft = model.selectedItem.title
            bookAuthorDraft = bookShelf.entry(itemId: model.selectedItem.id)?.author ?? ""
            editsBook = true
        }
        .accessibilityIdentifier("book.edit")
        let finished = bookShelf.entry(itemId: model.selectedItem.id)?.isFinished ?? false
        Button(finished ? "Mark Not Finished" : "Mark as Finished", systemImage: finished ? "arrow.uturn.backward.circle" : "checkmark.circle") {
            model.setOutsideBookFinished(itemId: model.selectedItem.id, finished: !finished)
        }
        .accessibilityIdentifier("book.finished")
        Button("Delete Book", systemImage: "trash", role: .destructive) { confirmsTrash = true }
            .accessibilityIdentifier("item.delete.button")
    }

    /// "Make it a draft of…" is for text the listener imported from a file (#5523).
    private var offersMakeDraftOf: Bool {
        // File text and PDFs, and pasted text (#6006): the items the draft rules take.
        guard !model.selectedItem.id.isEmpty else { return false }
        return model.libraryItems.first { $0.id == model.selectedItem.id }.map(Gate1AppModel.takesPartInDrafts) ?? false
    }

    /// One of the listener's own Margins: tap opens it in the Timeline at its place, or its details with no place.
    private func ownMarginRow(_ row: MarginRow) -> some View {
        // A live-session photo sits on the right at standard sizes and under the words at accessibility sizes, so the
        // words keep the row's width (#4180). No photo, no slot.
        let photo = photoIndex.photo(for: row.interjection)
        let drafts = model.selectedItem.drafts
        let revisedIn = drafts.revisedInByMarginId[row.interjection.id]
        return Button { openRecentMargin(row) } label: {
            marginRowLabel(
                text: row.preview,
                line: MarginPlacePresentation.itemScreenLine(
                    for: drafts.placed(row.interjection), revisedIn: revisedIn, placement: drafts.placement(of: row.interjection.id)),
                photo: photo)
        }
        .buttonStyle(.plain)
        .accessibilityHint(MarginPlacePresentation.revisedSpoken(revisedIn))
        .modifier(OptionalAccessibilityValue(value: photo == nil ? nil : LiveSessionPhotoMargin.rowAccessibilityValue))
    }

    /// A friend's Margin: the friend's name in its place line ("Sam · 8:42"); tap opens its details, as the Margins tab
    /// does. Before the Margins list has read the item there is no detail to open yet, and the row is plain words.
    @ViewBuilder
    private func friendMarginRow(_ row: MarginsControlCenter.Row, source: MarginsTabSource) -> some View {
        let words = Self.wordsText(row)
        let line = MarginsReadingSections.friendPlaceLine(name: row.shownName, timeMs: row.timeMs, placeText: source.placeText(row))
        if let shared = source.sharedRow(row) {
            Button { selectedSharedMargin = shared } label: { marginRowLabel(text: words, line: line, photo: nil) }
                .buttonStyle(.plain)
        } else {
            marginRowLabel(text: words, line: line, photo: nil)
        }
    }

    /// A row's words, or "Words still coming" for a voice Margin whose words haven't arrived.
    private static func wordsText(_ row: MarginsControlCenter.Row) -> String {
        switch row.words {
        case .text(let text): return text
        case .coming: return MarginsReadingView.wordsComing
        }
    }

    /// The id a `.local` row reference carries (`MarginsControlCenter.localReferenceId`); empty for a friend's row.
    private static func localId(_ row: MarginsControlCenter.Row) -> String {
        if case .local(let id) = row.reference { return id }
        return ""
    }

    private func marginRowLabel(text: String, line: String, photo: SavedMarginPhoto?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "quote.bubble.fill")
                .foregroundStyle(AppColors.coral)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(line)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppColors.secondaryText)
                if let photo, dynamicTypeSize.isAccessibilitySize {
                    LiveSessionPhotoThumbnail(source: .kept(photo.photo), surface: .page)
                }
            }
            Spacer()
            if let photo, !dynamicTypeSize.isAccessibilitySize {
                LiveSessionPhotoThumbnail(source: .kept(photo.photo), surface: .page)
            }
            Image(systemName: "chevron.right")
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 12)
    }

    /// "Open Original Source" and "Open in Readwise" side by side above Advanced, one under the other
    /// when they don't fit (narrow phones, large text).
    private var itemLinks: some View {
        ItemLinksRow(
            sync: model.readwiseHighlightSync,
            itemId: model.selectedItem.id,
            originalSource: model.selectedItem.originalSourceURL
        )
    }

    private var sessions: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("Listening sessions", detail: "Each one keeps its own place and Margins")
            if model.selectedItem.sessionRows.isEmpty {
                ExperienceSurface { Text("No sessions yet.").foregroundStyle(AppColors.secondaryText) }
            } else {
                ExperienceSurface {
                    VStack(spacing: 0) {
                        ForEach(Array(model.selectedItem.sessionRows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider() }
                            HStack(spacing: 12) {
                                Button { model.openSession(row.session) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(sessionTitle(row.session, index: index))
                                            .font(.headline)
                                            .foregroundStyle(AppColors.text)
                                        Text("\(row.session.completionPercent)% · \(row.interjectionCount) Margin\(row.interjectionCount == 1 ? "" : "s")")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(AppColors.secondaryText)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("session.inspect.\(row.session.id)")
                                Button {
                                    model.noteItemStartForStopTrail(id: row.session.itemId, trigger: .play) // #5872
                                    model.resumeSession(row.session)
                                } label: {
                                    Image(systemName: "play.fill").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel(RowAccessibilityLabel.label("Resume this session", row: sessionTitle(row.session, index: index), "\(row.session.completionPercent)%"))
                                .accessibilityIdentifier("session.resume.\(row.session.id)")
                                Button { model.openExport(sessionId: row.session.id) } label: {
                                    Image(systemName: "doc.text").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(RowAccessibilityLabel.label("Export this session", row: sessionTitle(row.session, index: index), "\(row.session.completionPercent)%"))
                                .accessibilityIdentifier("session.export.\(row.session.id)")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var downloadRecovery: some View {
        switch model.selectedPodcastDownloadState {
        case .waitingForWiFi, .streamingOnly, .failed, .evicted, .downloading:
            VStack(alignment: .leading, spacing: 8) {
                // The status beside its button, or one above the other when they don't fit (large text, #1938).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        downloadStatusLabel
                        Spacer(minLength: 8)
                        downloadRecoveryControl
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        downloadStatusLabel
                        downloadRecoveryControl
                    }
                }
                .accessibilityIdentifier("item.podcastDownload.status")
                // A friend's episode that can't be fetched is where a receiver gets stuck: one tap to why (#5268).
                if downloadFailedUnderFriendsMargins {
                    Button { helpTopic = .cantHear } label: {
                        Text("Get Help").minimumTapTarget()
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                        .accessibilityIdentifier("item.podcastDownload.help")
                }
            }
        case .availableOffline:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    downloadStatusLabel
                        .accessibilityIdentifier("item.podcastDownload.saved")
                    Spacer(minLength: 8)
                    Button("Download Again", action: model.redownloadSelectedPodcast)
                        .buttonStyle(.bordered)
                }
                VStack(alignment: .leading, spacing: 8) {
                    downloadStatusLabel
                        .accessibilityIdentifier("item.podcastDownload.saved")
                    Button("Download Again", action: model.redownloadSelectedPodcast)
                        .buttonStyle(.bordered)
                }
            }
        case .none:
            EmptyView()
        }
    }

    private var downloadFailedUnderFriendsMargins: Bool {
        switch model.selectedPodcastDownloadState {
        // Follows visible friend Margins (#5818 Design, Default 7): a card kept for its About alone (a Listening Map, an
        // open reply box) has nothing to hear, so the plain download-failed row shows.
        case .failed, .evicted: return sharingCoordinator.importedLayers.contains { !$0.margins.isEmpty }
        default: return false
        }
    }

    private var downloadStatusLabel: some View {
        Label(readinessLabel, systemImage: readinessIcon)
            .font(.subheadline)
            .foregroundStyle(readinessColor)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var downloadRecoveryControl: some View {
        switch model.selectedPodcastDownloadState {
        case .waitingForWiFi, .streamingOnly:
            Button("Download Now", action: model.downloadSelectedPodcastNow)
                .buttonStyle(.bordered)
                .tint(AppColors.evergreen)
        case .failed, .evicted:
            Button("Retry Download", action: model.retrySelectedPodcastDownload)
                .buttonStyle(.bordered)
                .tint(AppColors.evergreen)
        case .downloading:
            if let progress = model.selectedPodcastDownloadProgress {
                ProgressView(value: progress)
                    .tint(readinessColor)
                    .frame(width: 72)
                    .accessibilityLabel("Download progress")
            } else {
                ProgressView()
                    .accessibilityLabel("Downloading")
                    .tint(readinessColor)
            }
        case .availableOffline, .none:
            EmptyView()
        }
    }

    private var advanced: some View {
        DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
            VStack(alignment: .leading, spacing: 12) {
                if !model.selectedItem.externalReference.isEmpty {
                    LabeledContent("Source reference") {
                        // A public web address opens in the browser, the same check as Open Original Source (#6277);
                        // a file path, a label or a link that may hold a secret stays plain text.
                        if let source = model.selectedItem.originalSourceURL {
                            Link(destination: source) {
                                Text(model.selectedItem.externalReference)
                                    .font(.caption)
                                    .underline()
                                    .multilineTextAlignment(.trailing)
                            }
                            .tint(AppColors.evergreen)
                            // The visible address stays the label, so Voice Control can say it; the hint says where it goes.
                            .accessibilityHint("Opens the source page in Safari")
                            .accessibilityIdentifier("item.externalReference.link")
                            .contextMenu {
                                Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = source }
                            }
                        } else {
                            Text(model.selectedItem.externalReference)
                                .font(.caption)
                                .foregroundStyle(AppColors.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                    .accessibilityIdentifier("item.externalReference")
                }
                if let reason = model.sharedListeningMapRefusal(itemId: model.selectedItem.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        FailureMessageLabel("A shared map couldn't be placed on your copy")
                            .font(.subheadline.weight(.semibold))
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("item.sharedMap.refusal")
                }
                if model.canGenerateListeningMap {
                    Button(model.episodeMapPreparationStatus == "Preparing" ? "Preparing Listening Map…" : "Prepare Listening Map", systemImage: "sparkles") {
                        model.startPublicSourceCheck(itemId: model.activeItemId) // the tap itself, not the shared function a finished transcript also calls (#3449)
                        model.generateListeningMapFromTap()
                    }
                    .disabled(model.isGeneratingListeningMap || model.episodeMapPreparationStatus == "Preparing")
                    .accessibilityIdentifier("item.generateMap.button")
                    if model.episodeMapPreparationStatus != "Not started" {
                        Text(model.episodeMapPreparationStatus)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("item.episodeMap.status")
                    }
                } else if model.selectedItem.textSceneSummaries.offersRun, !model.selectedItem.chapters.isEmpty {
                    sceneSummariesControl
                } else if !model.listeningMapGenerationAvailabilityDescription.isEmpty {
                    Text(model.listeningMapGenerationAvailabilityDescription)
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
            .padding(.top, 12)
        }
        .font(.headline)
        .padding(16)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppColors.border) }
    }

    /// An article or PDF that has chapters but not all of its scene summaries: write them, or pick up where a run that
    /// failed, was cancelled or paused stopped (#3461). The scenes already written are kept.
    private var sceneSummariesControl: some View {
        let state = model.selectedItem.textSceneSummaries
        let writing = model.isWritingSceneSummaries
        return VStack(alignment: .leading, spacing: 6) {
            Button(writing ? "Writing Scene Summaries…" : (state == .notStarted ? "Write Scene Summaries" : "Continue Scene Summaries"),
                   systemImage: "sparkles") {
                model.writeSceneSummaries()
            }
            .disabled(writing)
            .accessibilityIdentifier("item.writeSceneSummaries.button")
            Text(sceneSummariesCaption(state))
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
                .accessibilityIdentifier("item.writeSceneSummaries.caption")
        }
    }

    private func sceneSummariesCaption(_ state: TextSceneSummaryProgress.State) -> String {
        switch state {
        case .partial(let decided, let total):
            return "\(decided) of \(total) scenes are done. Scenes already written are kept, and nothing leaves this device."
        default:
            return "The on-device model writes a short summary for each scene, for Skim. Nothing leaves this device."
        }
    }

    /// `!itemMargins.isEmpty` without building and sorting the rows, for the checks `body` makes on every render.
    private var hasItemMargins: Bool {
        // Every listen's, so Review Margins stays after Start over (#5533).
        !model.selectedItem.everyListenOwnMargins.isEmpty
    }

    /// Shared Margins on this item that the listener hasn't heard (#474).
    /// Whether this arrival by link shows the opened notice, and which links its start controls signal (#5275).
    private var friendLinkArrival: FriendLinkArrival {
        // Until the listener's own links are read, nothing counts: the error is a missed notice, never their own link.
        guard let own = sentLinks.knownLinkIDs else { return FriendLinkArrival(linkIDs: [], senderName: nil) }
        // Every Margin the friend sent that the listener hasn't heard counts, not only the ones that can play yet: a
        // written Margin before its reading is made, or a voice Margin that couldn't be placed, still arrived (#5351).
        let item = model.selectedItem
        return FriendLinkArrival.make(
            layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
            ownMargins: model.ownMargins(itemId: item.id), signals: FriendLinkSignals().all(now: Date()),
            receiptsOn: showsOpenedReceipts, ownLinkIDs: own)
    }

    /// "When you open these Margins, Ana can see that you did." under the sender line, until a start control sends the
    /// mark; after Don't tell, what that changed, for the rest of this screen's life (#5275).
    @ViewBuilder
    private var friendLinkNotice: some View {
        let itemID = model.selectedItem.id
        if linkNoticeSentItemID != itemID {
            let linkArrival = friendLinkArrival
            if linkNoticeToldNotItemID == itemID {
                FriendLinkOpenedNotice(text: linkArrival.toldNotText, dontTellTitle: nil) {}
            } else if linkArrival.showsNotice {
                FriendLinkOpenedNotice(text: linkArrival.noticeText, dontTellTitle: linkArrival.dontTellTitle) {
                    linkNoticeToldNotItemID = itemID
                    showsOpenedReceipts = false
                }
            }
        }
    }

    private var newSharedMargins: [SharedMarginReview.Entry] {
        model.newSharedMargins(itemId: model.selectedItem.id)
    }

    /// The top of the screen while a friend's Margins wait (#3219): counted from the ones that play, with a line for the
    /// rest, so a link whose Margins can't play at their place still says who sent them (#5400).
    private var friendIntro: FriendMarginsIntro? {
        let item = model.selectedItem
        let unheard = FriendUnheardMargins.waiting(
            layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
            ownMargins: model.ownMargins(itemId: item.id))
        return FriendMarginsIntro(entries: newSharedMargins, unheard: unheard, noun: item.sourceNoun)
    }

    /// Changes when something the sender collection offer reads changes: the open item, the Library's rows (a Margin the
    /// listener saved, a packet that arrived), the collections, or the friend's waiting Margins.
    private var senderOfferKey: String {
        "\(model.selectedItem.id)|\(model.libraryPresentationRevision)|\(model.libraryCollections.collections.count)|\(newSharedMargins.count)"
    }

    private var itemMargins: [MarginRow] {
        model.selectedItem.everyListenOwnMargins
            .sorted { $0.createdAt > $1.createdAt }
            .map { MarginRow(interjection: $0, itemTitle: model.selectedItem.title, sessionDate: nil, transcriptWaitsForAnswer: MarginRow.waitsForAnswer($0)) }
    }

    private var readinessLabel: String {
        switch model.selectedPodcastDownloadState {
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .streamingOnly: "Streaming available"
        case .failed, .evicted: "Download needs attention"
        case .downloading: model.selectedPodcastDownloadStatusText ?? "Downloading"
        case .availableOffline: model.selectedPodcastDownloadStatusText ?? "Available offline"
        case .none: ""
        }
    }

    private var readinessIcon: String {
        switch model.selectedPodcastDownloadState {
        case .availableOffline: "arrow.down.circle.fill"
        case .failed, .evicted: "exclamationmark.arrow.circlepath"
        case .downloading: "arrow.down.circle.dotted"
        case .waitingForWiFi: "wifi.exclamationmark"
        case .streamingOnly, .none: "play.circle"
        }
    }

    private var readinessColor: Color {
        switch model.selectedPodcastDownloadState {
        case .failed, .evicted: AppColors.coral
        case .downloading, .waitingForWiFi: AppColors.ochreText
        case .availableOffline, .streamingOnly, .none: AppColors.evergreen
        }
    }

    private func metadataPill(_ text: String, systemImage: String, accessibilityLabel: String? = nil) -> some View {
        Label(text, systemImage: systemImage)
            .accessibilityLabel(accessibilityLabel ?? text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            // At accessibility sizes a pill wraps: held on one line, "Opening · about 2 min" was wider than the screen and
            // took the whole page with it (#7148). An episode's title can be longer still.
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .frame(minHeight: 30)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func formatPlaybackTime(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func sectionHeading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(.title3, design: .serif).weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText)
        }
    }

    private func sessionTitle(_ session: Session, index: Int) -> String {
        let marker = index == 0 ? "Most recent" : "Earlier session"
        guard let date = session.updatedAt ?? session.createdAt else { return marker }
        return "\(marker) · \(date.formatted(date: .abbreviated, time: .omitted))"
    }

}

// Playback publishes frequent model updates. The scene section depends only on
// its value inputs; keep those updates from rebuilding every summary row.
private struct ExperienceListeningMapSection: View, Equatable {
    let scenes: [MediaTimelineChapter]
    let isCommunityMap: Bool
    let model: Gate1AppModel

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scenes == rhs.scenes && lhs.isCommunityMap == rhs.isCommunityMap && lhs.model === rhs.model
    }

    var body: some View {
        // Plain stacks: nothing on the item screen is lazy (#3781).
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                isCommunityMap ? "Community map" : "Listening Map",
                detail: isCommunityMap
                    ? "Made from other listeners' transcripts. Scene navigation and Skim summaries."
                    : "Scene navigation and Skim summaries"
            )
            .accessibilityIdentifier(isCommunityMap ? "listeningMap.heading.community" : "listeningMap.heading")
            ExperienceSurface(tint: AppColors.evergreen.opacity(0.18)) {
                VStack(spacing: 0) {
                    ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                        VStack(spacing: 0) {
                            if index > 0 { Divider() }
                            Button { model.jumpToListeningMapScene(scene) } label: {
                                GutterRow(gutterWidth: 52, alignment: .center, spacing: 12) {
                                    Text(formatPlaybackTime(scene.startMs))
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(AppColors.evergreen)
                                } content: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(scene.title)
                                                .font(.headline)
                                                .foregroundStyle(AppColors.text)
                                                .multilineTextAlignment(.leading)
                                            if let description = scene.description, !description.isEmpty {
                                                Text(description)
                                                    .font(.caption)
                                                    .foregroundStyle(AppColors.secondaryText)
                                                    .lineLimit(3)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .foregroundStyle(AppColors.evergreen)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .frame(minHeight: 52)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("listeningMap.scene.jump.\(scene.id)")
                        }
                    }
                }
            }
        }
    }

    private func formatPlaybackTime(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func sectionHeading(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(.title3, design: .serif).weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText)
        }
    }

}

/// The links off the Item screen: the original page (#1167), and Readwise once this item's Margins
/// have been sent there (#623). Nothing here fetches anything; the system browser opens the address.
private struct ItemLinksRow: View {
    @ObservedObject var sync: ReadwiseHighlightSync
    let itemId: String
    let originalSource: URL?

    var body: some View {
        let readwise = sync.links[itemId]
        if originalSource != nil || readwise != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { links(readwise: readwise) }
                VStack(alignment: .leading, spacing: 0) { links(readwise: readwise) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func links(readwise: URL?) -> some View {
        if let originalSource {
            Link(destination: originalSource) {
                // The height is inside the label so the whole 44 pt row takes the tap, not only the text.
                Label("Open Original Source", systemImage: "safari")
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("item.originalSource.link")
        }
        if let readwise {
            Link(destination: readwise) {
                // The height is inside the label so the whole 44 pt row takes the tap, not only the text.
                Label("Open in Readwise", systemImage: "arrow.up.right.square")
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("item.readwise.link")
        }
    }
}

/// "Review Margins" drawn as `ItemMarginsLinkStyle` says: an evergreen outline capsule with no fill, or the bordered
/// evergreen button (#3854). The outline is at least 44 pt tall, and its stroke is a shape cue as well as a colour.
private struct MarginsLinkStyleModifier: ViewModifier {
    let style: ItemMarginsLinkStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        switch style {
        case .outline:
            content
                .buttonStyle(.plain)
                .foregroundStyle(AppColors.evergreen)
                .padding(.horizontal, 16)
                .frame(minHeight: TapTarget.minimum)
                .overlay { Capsule().stroke(AppColors.evergreen, lineWidth: 1) }
                .contentShape(Capsule())
        case .bordered:
            content
                .buttonStyle(.bordered)
                .tint(AppColors.evergreen)
        }
    }
}

/// The item screen's options menu (⋯) as tests and the Test Desk find it (#5755).
enum ItemOptionsMenu {
    static let identifier = "item.options.menu"
}
