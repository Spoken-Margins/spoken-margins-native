import SwiftUI
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// The listener's Margins, grouped by item, and the Margins friends shared.
///
/// It does not watch `Gate1AppModel`: it reads what it shows through a `ScreenInputsFeed`, so a model publish that
/// leaves the list as it was does not rebuild it while the listener scrolls (#4028). The tab bar redraws on every publish
/// and shows it with `.equatable()`, as it does Following and Settings: it is equal to its last copy while the model is
/// the same one, so the tab bar's redraw stops here.
struct ExperienceMarginsScreen: View, Equatable {
    fileprivate struct MarginGroup: Identifiable, Equatable {
        let itemID: String
        let itemTitle: String
        let rows: [MarginRow]
        /// The group holding the listener's newest Margin (#1866).
        var isNewest = false

        var id: String { itemID }


    }

    let model: Gate1AppModel
    /// The "Your week" card's state (#5630); a test passes its own.
    let week: ListenBackWeek
    @StateObject private var feed: ScreenInputsFeed<Inputs>
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Saved live-session photos, keyed by saved Margin id (#4180). Observed directly, not through the feed's `Inputs`:
    /// it publishes about once per launch plus once per save or purge, and redraws this view through `.equatable()`.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    /// The links this install sent, for "Link sent today · Opened" under an item's heading (#5275). Observed directly,
    /// like the photo index: it publishes when the file is read, a link is sent or a check answers.
    @ObservedObject private var sentLinks = SentLinkStatus.shared
    /// Settings' "Show when links are opened": off asks the server nothing and never shows "Opened".
    @AppStorage(ShareLinkOpenedPolicy.defaultsKey) private var showsOpenedReceipts = true

    @State private var selectedMargin: MarginRow?
    @State private var selectedSharedMargin: SharedMarginRow?
    /// The item whose reading view is open, from a group's "Read all" (#5685).
    @State private var readingItem: MarginsReadingTarget?
    /// The item whose "Links you sent" sheet is open, from its "Link sent …" line (#6274).
    @State private var sentLinksItem: SentLinksTarget?
    @State private var markdownFileURL: URL?
    @State private var isPreparingExportAll = false
    @State private var offeredMarks: [Interjection] = []
    @State private var choosingPaperTableFormat = false
    @State private var preparingMarkdownItemID: String?
    @State private var collections: [ItemCollection] = []
    /// The first read of the Margin rows has finished, so an empty Shared list is empty and not still loading (#4105).
    @State private var rowsLoaded = false

    init(model: Gate1AppModel, week: ListenBackWeek = .shared) {
        self.model = model
        self.week = week
        _feed = StateObject(wrappedValue: ScreenInputsFeed(model: model, read: Inputs.init))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        #if DEBUG
        ScreenRedrawProbe.recordEqualityCheck("margins")
        #endif
        return lhs.model === rhs.model
    }

    /// Everything the screen shows from the model. A publish that changes none of it leaves the screen alone.
    struct Inputs: Equatable {
        var query: MarginCollectionQuery
        var hasMargins: Bool
        var hasActiveSession: Bool
        /// A paper in scope has a Paper note, so the Export menu's "Paper notes table" is on (#4340).
        var hasPaperNotes: Bool
        /// Only each item's id and title: a playing item's progress must not count as a change here (#3605).
        var scopeItemChoices: [MarginScopeChoice]
        var privateRowCount: Int
        fileprivate var groups: [MarginGroup]
        /// The Retry each row offers, by row id, only for rows that offer one (#3856). It takes part in equality, so a
        /// retry that starts or finishes redraws the row, and so does Speech Recognition changing in Settings.
        var rowRepairs: [String: MarginRowRepair]
        var speechRecognitionOff: Bool
        /// "Share replies with Ana" for each group whose item has a friend's Margins (#3221).
        var replyBackOffers: [String: ReplyBackOffer]
        var sharedRowCount: Int
        /// Read only while the Shared filter is on; empty otherwise.
        fileprivate var sharedGroups: [SharedListGroup]
        /// Friends' unheard Margins in the current scope; search text does not change it (#4105).
        var newFromFriends: SharedMarginGroups.NewFromFriends?
        /// "Read all N" under each item group: how many Margins its reading view lists, own and friends' (#5685).
        var readAllCounts: [String: Int]

        @MainActor init(_ model: Gate1AppModel) {
            query = model.marginCollectionQuery
            hasMargins = !model.marginRows.isEmpty
            hasActiveSession = model.hasActiveSession
            hasPaperNotes = model.hasPaperNotesInScope
            scopeItemChoices = MarginCollectionQuery.scopeChoices(items: model.marginScopeItems)
            let privateRows = model.visiblePrivateMarginRows
            privateRowCount = privateRows.count
            groups = ExperienceMarginsScreen.groupedRows(privateRows)
            let speechOff = SpeechRecognitionAccess.isOff
            speechRecognitionOff = speechOff
            var repairs: [String: MarginRowRepair] = [:]
            for row in privateRows {
                let repair = MarginRowRepair.of(
                    isWritten: row.isWritten,
                    speechRecognitionOff: speechOff,
                    speechRecognitionNotYetAsked: row.transcriptWaitsForAnswer,
                    transcriptionStatus: row.interjection.transcriptionStatus,
                    contextStatus: row.interjection.anchorContextStatus,
                    recordingMissing: row.interjection.audioStatus == "missing",
                    canRetryTranscription: row.canRetryTranscription,
                    contextRetryRunning: model.pendingSourceContextInterjectionIds.contains(row.id),
                    transcriptionRetryRunning: model.retryingInterjectionTranscriptionIds.contains(row.id))
                if repair != .none { repairs[row.id] = repair }
            }
            rowRepairs = repairs
            var offers: [String: ReplyBackOffer] = [:]
            for group in groups { offers[group.itemID] = model.replyBackOffer(itemID: group.itemID) }
            replyBackOffers = offers
            let visibleShared = model.visibleSharedMarginRows
            sharedRowCount = visibleShared.count
            let scopeQuery = model.marginCollectionQuery
            let scoped = model.sharedMarginRows.filter { scopeQuery.includes(itemID: $0.layer.itemId) }
            newFromFriends = SharedMarginGroups.newFromFriends(
                scoped.map { MarginCollection.SharedEntry(interjection: $0.interjection, layer: $0.layer, itemTitle: $0.itemTitle) },
                libraryItemIDs: Set(scoped.compactMap(\.layer.itemId)))
            sharedGroups = query.filter == .shared ? ExperienceMarginsScreen.sharedGroups(visibleShared, model: model) : []
            let shownItemIDs = query.filter == .shared ? Set(sharedGroups.compactMap(\.itemID)) : Set(groups.map(\.itemID))
            readAllCounts = MarginsTabSource.readingCounts(model: model, itemIds: shownItemIDs)
        }
    }

    var body: some View {
        #if DEBUG
        let _ = ScreenRedrawProbe.record("margins")
        #endif
        let inputs = feed.inputs
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // A re-ask after Not now, when the listener typed in the search field below (#4715).
                    SpeechAskCardInList(surface: .margins)
                    // The week's Listen Back (#5630). Searching hides it; it ignores scope and chips.
                    // The week's card is made by async work after the screen opens: one made while the listener is here
                    // waits for the next visit, so it never pushes the search box and the rows down (#6512).
                    if inputs.query.text.isEmpty {
                        MarkRoundCard(center: model.markCenter, offered: offeredMarks)
                        HeldListenBackWeekCard(week: week)
                    }
                    AppSearchField("Search your notes or a title", text: model.screenBinding(\.marginCollectionQuery.text), identifier: "margins.search.field")
                        .padding(.bottom, 12)
                    scopeRow(inputs)
                    filterBar(inputs)
                        .padding(.bottom, 8)
                    orderCaption(inputs)
                    if inputs.query.filter == .shared { sharedCollection(inputs) } else {
                        collection(inputs).environment(\.marginFilingScreen, "marginsTab") // chips per visit (#6061)
                    }
                    // After the Margins, so a new mark never pushes anything above it (#6478).
                    if inputs.query == MarginCollectionQuery() { AllMarksSection(center: model.markCenter) }
                }
                .padding(.horizontal, horizontalSizeClass == .regular ? 28 : 16)
                .padding(.vertical, 12)
                .frame(maxWidth: horizontalSizeClass == .regular ? 920 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .background(AppColors.bone)
            // The week card's refresh, on the scroll view: its own row is 0 pt while hidden and never appears (#6258).
            .modifier(ListenBackWeekRefresh(model: model, week: week))
            .modifier(MarkRoundHost(center: model.markCenter, model: model, offered: $offeredMarks))
            .modifier(MarkQuestionsCover(center: model.markCenter, fromPlayer: false))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("margins.screen")
            .arrivalVisit()
            // Typing in the search is reaching for text: a listener who said Not now is asked once more (#4715).
            .onChange(of: model.marginCollectionQuery.text) { old, new in
                if old.isEmpty, !new.isEmpty { SpeechAskController.shared.reachedForText(on: .margins) }
            }
            .onDisappear {
                SpeechAskController.shared.surfaceLeft(.margins)
                MarginFilingCenter.shared.screenLeft("marginsTab") // the File all bar and chips decide again next visit (#6061)
                MarginTagCenter.shared.screenLeft("marginsTab")
            }
            .fileShareSheet($markdownFileURL)
            .navigationTitle("Margins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // #5873: nothing to export until the store holds a Margin of the listener's own. `hasMargins` is
                    // the unfiltered own-Margin list, so search and the Shared filter never hide it.
                    if FirstSession.shows(.marginsExportMenu, isOn: false, ownMarginCount: inputs.hasMargins ? 1 : 0) {
                        // One Export control, not two (#3211): Export means yourself or your tools, so both ways of taking
                        // Margins out sit in one menu and the document glyph says it is not Share.
                        Menu {
                            Button("All Margins, one file", systemImage: "doc.text") {
                                guard !isPreparingExportAll, preparingMarkdownItemID == nil else { return }
                                isPreparingExportAll = true
                                Task {
                                    markdownFileURL = await model.prepareAllMarginsMarkdownFileURL()
                                    isPreparingExportAll = false
                                }
                            }
                            .disabled(isPreparingExportAll || preparingMarkdownItemID != nil)
                            .accessibilityIdentifier("margins.exportAll.button")
                            Button("One file per session", systemImage: "doc.on.doc", action: openBatchExport)
                                .accessibilityIdentifier("margins.export.button")
                            Button(PaperNoteTableExport.menuTitle, systemImage: "tablecells") { choosingPaperTableFormat = true }
                                .disabled(!inputs.hasPaperNotes || isPreparingExportAll || preparingMarkdownItemID != nil)
                                .accessibilityIdentifier("margins.paperNotesTable.button")
                        } label: {
                            if isPreparingExportAll {
                                ProgressView().frame(minWidth: 44, minHeight: 44)
                            } else {
                                Label("Export", systemImage: "doc.text")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                        }
                        .disabled(isPreparingExportAll)
                        .accessibilityLabel(isPreparingExportAll ? "Preparing Margins" : "Export Margins")
                        .accessibilityIdentifier("margins.exportMenu.button")
                    }
                }
            }
            .confirmationDialog(PaperNoteTableExport.dialogTitle, isPresented: $choosingPaperTableFormat, titleVisibility: .visible) {
                ForEach(PaperNoteTableExport.Format.allCases, id: \.self) { format in
                    Button(format.buttonTitle) { exportPaperNotesTable(format) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(PaperNoteTableExport.dialogMessage(scopeName: PaperNoteTableExport.scopeName(
                    inputs.query, collectionName: scopeTitle(inputs), itemTitle: scopeTitle(inputs))))
            }
            .task {
                loadCollections() // first, so the menu's collections don't wait for the Margins read (#4022)
                await model.refreshMarginRowsAsync() // off the main thread (#2505)
                rowsLoaded = true
            }
            // One screen-level check each time the tab appears, never per heading, never in the background (#5275).
            .task { await sentLinks.runChecks() }
            .refreshable { await model.refreshMarginRowsAsync() }
            .scrollDismissesKeyboard(.interactively)
            .searchKeyboardDoneBar() // #4636
            .trackedSheet(item: $selectedMargin) { row in
                ExperienceMarginDetailView(row: row).environmentObject(model)
            }
            .trackedSheet(item: $sentLinksItem) { target in
                SentLinksSheet(target: target)
            }
            .trackedSheet(item: $selectedSharedMargin) { row in
                SharedMarginDetailView(row: row).environmentObject(model)
            }
            .trackedSheet(item: $readingItem) { target in
                MarginsReadingView(itemId: target.itemId, itemTitle: target.itemTitle).environmentObject(model)
            }
            .miniPlayerKeepOut()
        }
    }

    private func scopeRow(_ inputs: Inputs) -> some View {
        MarginsScopeRow(
            title: scopeTitle(inputs),
            countText: MarginCountText.count(inputs.query.filter == .shared ? inputs.sharedRowCount : inputs.privateRowCount),
            selection: Self.scopeTag(model),
            collections: collections,
            itemChoices: inputs.scopeItemChoices
        )
        .equatable()
    }

    /// What the scope control reads: the collection, the item, or all items.
    private func scopeTitle(_ inputs: Inputs) -> String {
        let query = inputs.query
        if let scope = query.collection {
            return collections.first { $0.id == scope.collectionID }?.name ?? "Collection"
        }
        if let itemID = query.itemID {
            return inputs.scopeItemChoices.first { $0.tag == itemID }?.title ?? "Untitled"
        }
        return "Everything"
    }

    /// The scope picker's choice: one item, one collection (#490) or all items. A picked collection is read from the
    /// store when it is picked, not from the screen's copy, which is only as new as the last `.task`: an item added to
    /// it since must be in scope (#4022). A failed read keeps the scope as it was.
    static func scopeTag(_ model: Gate1AppModel) -> Binding<String?> {
        Binding(
            get: { model.marginCollectionQuery.scopeTag },
            set: { tag in
                var collections: [ItemCollection] = []
                if tag?.hasPrefix(MarginCollectionQuery.collectionTagPrefix) == true {
                    guard let stored = try? model.store?.loadItemCollections() else { return }
                    collections = model.shownCollections(from: stored)
                }
                model.marginCollectionQuery.selectScope(tag: tag, collections: collections)
            }
        )
    }

    private func loadCollections() {
        guard let stored = try? model.store?.loadItemCollections() else { return }
        // A Following collection's saved episodes make it a collection here too (#5583).
        collections = model.shownCollections(from: stored)
        model.marginCollectionQuery.refreshCollection(from: collections)
    }

    /// "Paper notes table" › Markdown or CSV: the table for the tab's scope, then the share sheet (#4340).
    private func exportPaperNotesTable(_ format: PaperNoteTableExport.Format) {
        guard !isPreparingExportAll else { return }
        isPreparingExportAll = true
        Task {
            markdownFileURL = await model.preparePaperNotesTableFileURL(format: format)
            isPreparingExportAll = false
        }
    }

    /// Export Sessions starts with only the scoped collection's sessions selected.
    private func openBatchExport() {
        model.openBatchExport(scopedTo: model.marginCollectionQuery.collection)
    }

    private func filterBar(_ inputs: Inputs) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MarginCollectionFilter.allCases.filter { $0 != .attention }, id: \.self) { option in
                    Button { model.marginCollectionQuery.filter = option } label: {
                        ExperienceFilterChip(isActive: inputs.query.filter == option) {
                            Text(option.title)
                            if option == .shared, let news = inputs.newFromFriends {
                                // An outlined capsule with the count in words, so it shows on the active chip too (#4105).
                                Text(news.chipText)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .overlay(Capsule().stroke(lineWidth: 1))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option == .shared && inputs.newFromFriends != nil ? "\(option.title), \(inputs.newFromFriends?.chipText ?? "")" : option.title)
                    .accessibilityIdentifier("margins.filter.\(option.rawValue)")
                }
            }
        }
    }

    /// Says how the list is ordered (#4105): Mine and Starred run by the newest Margin, Shared by the newest arrival.
    @ViewBuilder
    private func orderCaption(_ inputs: Inputs) -> some View {
        let isShared = inputs.query.filter == .shared
        if (isShared ? inputs.sharedRowCount : inputs.privateRowCount) > 0 {
            Text(isShared ? "Newest arrivals first · Margins in play order" : "Newest first · Margins in play order")
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
                .accessibilityIdentifier("margins.orderCaption")
        }
    }

    /// The one-row shortcut to a friend's unheard Margins (#4105): to their item when they are on one, else to Shared.
    private func newFromFriendsRow(_ news: SharedMarginGroups.NewFromFriends) -> some View {
        Button {
            if let itemID = news.itemID { model.openItemFromTap(id: itemID) } else { model.marginCollectionQuery.filter = .shared }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.2.fill").foregroundStyle(AppColors.evergreen)
                Text("\(news.text) \(Text(Image(systemName: "chevron.right")).font(.caption.weight(.bold)).foregroundStyle(AppColors.secondaryText))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                NewMarginBadge()
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(news.accessibilityLabel)
        .accessibilityHint(news.accessibilityHint)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("margins.newFromFriends")
        .overlay(alignment: .bottom) { Divider() }
    }

    /// The item heading, then Share and Export as Markdown. At accessibility sizes the buttons take their own
    /// row under the title instead of squeezing it (#1938).
    @ViewBuilder
    private func groupHeading(_ group: MarginGroup, offer: ReplyBackOffer?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            groupHeadingRow(group)
            if let line = sentLinks.line(forItem: group.itemID, receiptsOn: showsOpenedReceipts) {
                SentLinkLineView(line: line, itemID: group.itemID) {
                    sentLinksItem = SentLinksTarget(itemID: group.itemID, itemTitle: group.itemTitle)
                }
            }
            sendRepliesButton(group, offer: offer)
        }
        // The Test Desk's offline sent links (#6274): a no-op without `-SMSeedSentLinks`, and in every Release build.
        .task { SentLinksUITestSeed.seedIfNeeded(itemID: group.itemID) }
    }

    /// "Share replies with Ana" (or "Share your Margins with Ana") under an item whose Margins the listener has answered or added since they opened a
    /// friend's (#3221): the two-tap way back to the person who shared.
    @ViewBuilder
    private func sendRepliesButton(_ group: MarginGroup, offer: ReplyBackOffer?) -> some View {
        if let offer {
            Button { model.openReplyBackExport(itemID: group.itemID) } label: {
                Label(offer.title, systemImage: "square.and.arrow.up") // the same icon as every other Share (#3906)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityHint("Opens the Share sheet with your replies selected, or your new Margins when none is a reply.")
            .accessibilityIdentifier("margins.sendReplies.\(group.itemID)")
        }
    }

    @ViewBuilder
    private func groupHeadingRow(_ group: MarginGroup) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                groupOpenItemButton(group)
                HStack(spacing: 8) {
                    groupShareButtons(group)
                    Spacer(minLength: 0)
                }
            }
        } else {
            HStack(alignment: .top) {
                groupOpenItemButton(group)
                Spacer(minLength: 8)
                groupShareButtons(group)
            }
        }
    }

    @ViewBuilder
    private func groupOpenItemButton(_ group: MarginGroup) -> some View {
        // The heading opens the item, as the Library row does (#1256). The chevron says it goes somewhere.
        Button { model.openItemFromTap(id: group.itemID) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(group.itemTitle) \(Text(Image(systemName: "chevron.right")).font(.caption.weight(.bold)).foregroundStyle(AppColors.secondaryText))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(MarginCountText.itemLine(group.rows.count, isNewest: group.isNewest) + DraftDetail.groupLineSuffix(model.draftNumber(itemId: group.itemID)))
                    .font(.caption)
                    .foregroundStyle(AppColors.secondaryText)
            }
            .frame(minHeight: 44, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.isNewest ? "Newest. " : "")\(group.itemTitle)\(DraftDetail.spokenSuffix(model.draftNumber(itemId: group.itemID))), \(MarginCountText.count(group.rows.count))")
        .accessibilityHint("Opens it.")
        .accessibilityAddTraits([.isButton, .isHeader])
        .accessibilityIdentifier("margins.openItem.\(group.itemID)")
    }

    @ViewBuilder
    private func groupShareButtons(_ group: MarginGroup) -> some View {
        Button { model.openMarginItemExport(itemID: group.itemID) } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Share Margins from \(group.itemTitle)")
        .accessibilityIdentifier("margins.shareItem.\(group.itemID)")
        // Every active Margin of the item, not only those the search shows (#493).
        Button {
            guard preparingMarkdownItemID == nil, !isPreparingExportAll else { return }
            preparingMarkdownItemID = group.itemID
            let margins = model.marginRows.filter { $0.interjection.itemId == group.itemID }.map(\.interjection)
            Task {
                markdownFileURL = await model.prepareMarginMarkdownFileURL(for: margins, asItem: true)
                preparingMarkdownItemID = nil
            }
        } label: {
            if preparingMarkdownItemID == group.itemID {
                ProgressView().frame(minWidth: 44, minHeight: 44)
            } else {
                Image(systemName: "doc.text").frame(minWidth: 44, minHeight: 44)
            }
        }
        .disabled(preparingMarkdownItemID != nil || isPreparingExportAll)
        .buttonStyle(.borderless)
        .accessibilityLabel("Export Margins from \(group.itemTitle) as Markdown")
        .accessibilityIdentifier("margins.shareItemMarkdown.\(group.itemID)")
    }

    @ViewBuilder
    private func collection(_ inputs: Inputs) -> some View {
        if inputs.query.filter == .all, let news = inputs.newFromFriends { newFromFriendsRow(news) }
        // File all (#6061): every suggestion in the shown list, which search, scope and filter narrow.
        MarginFilingBarView(screen: "marginsTab", marginIDs: inputs.groups.flatMap { $0.rows.map(\.id) }, surface: .page)
            .padding(.vertical, 8)
        if inputs.privateRowCount == 0 {
            SMExperienceEmptyState(
                systemImage: "quote.bubble",
                title: !inputs.hasMargins ? "No Margins yet" : "Nothing in this view",
                detail: !inputs.hasMargins ? "While listening, record or write what you want to remember." : "Try a different search or filter.",
                actionTitle: !inputs.hasMargins ? (inputs.hasActiveSession ? "Open Now Playing" : "Choose something to play") : "Clear search & filters"
            ) {
                if model.marginRows.isEmpty {
                    if model.hasActiveSession { model.openPlayback() } else { model.openLibrary() }
                } else { model.marginCollectionQuery = MarginCollectionQuery() }
            }
        } else if sentLinks.loaded {
            // The groups wait for the sent-link file (one small read), so a "Link sent …" line is there from the first
            // frame and never pushes "Share replies" and the rows below when it lands (#6274). The screen's
            // `.task { await sentLinks.runChecks() }` reads it (runChecks loads first, whatever the switch says); keep it.
            ForEach(inputs.groups) { group in
                VStack(alignment: .leading, spacing: 0) {
                    groupHeading(group, offer: inputs.replyBackOffers[group.itemID])
                    .padding(.top, 16)
                    .padding(.bottom, 6)

                    ForEach(group.rows) { row in
                        marginRow(row, itemTitle: group.itemTitle, repair: inputs.rowRepairs[row.id] ?? .none)
                    }
                    readAllRow(itemID: group.itemID, title: group.itemTitle, count: inputs.readAllCounts[group.itemID] ?? 0)
                }
            }
        }
    }

    /// An item group's last row (#5685): "Read all 9 ›" opens the reading view, every Margin of the item in full, own and
    /// friends'. No row when the reading view would be empty.
    @ViewBuilder
    private func readAllRow(itemID: String, title: String, count: Int) -> some View {
        if count > 0 {
            Button { readingItem = MarginsReadingTarget(itemId: itemID, itemTitle: title) } label: {
                Text(MarginsReadingSections.tabReadAllTitle(total: count))
                    .font(.headline)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Read all \(MarginCountText.count(count)) from \(title)")
            .accessibilityIdentifier("margins.readAll.\(itemID)")
        }
    }

    /// One Margin's row (#3856). The body plays the Margin's moment, the chevron opens its details (#1866), and a row
    /// that needs attention and can be fixed shows Retry between them. At accessibility sizes Retry takes its own line
    /// under the text, so the words keep their width.
    @ViewBuilder
    private func marginRow(_ row: MarginRow, itemTitle: String, repair: MarginRowRepair) -> some View {
        VStack(alignment: .leading, spacing: 0) {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        marginRowBody(row, itemTitle: itemTitle, repair: repair)
                        marginRowChevron(row, itemTitle: itemTitle)
                    }
                    if repair != .none {
                        // Lines up with the text: the icon's width (28) plus the row spacing (12).
                        marginRowRetryButton(row, repair: repair)
                            .padding(.leading, 40)
                            .padding(.bottom, 8)
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 0) {
                    marginRowBody(row, itemTitle: itemTitle, repair: repair)
                    if repair != .none { marginRowRetryButton(row, repair: repair) }
                    marginRowChevron(row, itemTitle: itemTitle)
                }
            }
        }
            // Its project (#6061): under the words, lined up with them, outside the row's play button.
            MarginChipRow(marginID: row.id, surface: .page)
                .padding(.leading, 40)
                .padding(.bottom, 6)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppColors.border.opacity(0.75)).frame(height: 1)
        }
    }

    private func marginRowBody(_ row: MarginRow, itemTitle: String, repair: MarginRowRepair) -> some View {
        // A live-session photo sits after the text at standard sizes and under it at accessibility sizes, inside the
        // row's tap area, so the leading icon keeps its meaning (#4180). No photo, no slot. The key is the Margin's own
        // id; `row.id` is the composite "session::interjection" id.
        let photo = photoIndex.photo(for: row.interjection)
        // The row plays the Margin's moment; the chevron beside it opens details (#1866).
        return Button { tapOwnRow(row) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: row.interjection.isStarredForSharing == true ? "star.fill" : (row.needsAttention ? "exclamationmark.bubble.fill" : (row.isWritten ? "square.and.pencil" : "quote.bubble")))
                    .foregroundStyle(row.needsAttention ? AppColors.coral : AppColors.evergreen)
                    .frame(width: 28, height: 32)
                    .overlay(alignment: .bottomTrailing) {
                        // A starred Margin that needs attention shows the star, so the warning is
                        // a second shape and not only coral against evergreen (#1925).
                        if row.needsAttention && row.interjection.isStarredForSharing == true {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppColors.coral)
                                .background(Circle().fill(AppColors.panel))
                                .accessibilityHidden(true)
                        }
                    }
                VStack(alignment: .leading, spacing: 5) {
                    // Where it was made comes first, then the opening words. A bold one-line gist
                    // missed the point on 15 of 40 of the owner's real Margins, so none is shown (#777).
                    Text(row.captionDescription())
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(row.needsAttention ? AppColors.coral : AppColors.text)
                        .multilineTextAlignment(.leading)
                    if row.interjection.answersStop != nil {
                        Label("Answer to a question", systemImage: "checkmark.bubble")
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    } else if row.interjection.replyTo != nil {
                        Label("Reply to a shared Margin", systemImage: "arrowshape.turn.up.left")
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    if !row.needsAttention || row.preview != row.attentionDescription {
                        Text(row.preview)
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(AppColors.secondaryText)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    if let photo, dynamicTypeSize.isAccessibilitySize {
                        LiveSessionPhotoThumbnail(source: .kept(photo.photo), surface: .page)
                    }
                }
                Spacer(minLength: 8)
                if let photo, !dynamicTypeSize.isAccessibilitySize {
                    LiveSessionPhotoThumbnail(source: .kept(photo.photo), surface: .page)
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(Self.ownRowKind(row.interjection)). \(row.captionDescription().trimmingCharacters(in: CharacterSet(charactersIn: "."))). \(row.needsAttention && row.preview == row.attentionDescription ? "" : "\(row.preview). ")\(itemTitle).")
        // The star and the photo on the row are pictures; the listener hears them as the row's value.
        .accessibilityValue(MarginRowAccessibility.value(
            starred: row.interjection.isStarredForSharing == true,
            hasPhoto: photo != nil
        ))
        .accessibilityIdentifier("margins.row.\(row.id)")
        .contextMenu { ownMarginActions(row, repair: repair) }
        // The same actions for VoiceOver and Switch Control, which can't long-press (#1917).
        .accessibilityActions { ownMarginActions(row, repair: repair) }
    }

    /// A Margin with a place plays its moment; one with no place has none to play, so its row opens its details (#4233).
    /// So does one whose passage a written-over text no longer has, found as the tap reads the item (#5523).
    private func tapOwnRow(_ row: MarginRow) {
        switch MarginRowTap.action(for: row.interjection) {
        case .playMoment: MarginMomentTap.start(row, model: model) { selectedMargin = row }
        case .openDetails: selectedMargin = row
        }
    }

    private func marginRowChevron(_ row: MarginRow, itemTitle: String) -> some View {
        Button { selectedMargin = row } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(AppColors.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(RowAccessibilityLabel.label("Details", row: row.preview, itemTitle))
        .accessibilityHint("Opens this Margin's details.")
        .accessibilityIdentifier("margins.rowDetails.\(row.id)")
    }

    /// The fix for the fault the row's status names (#3856): the same retry the details offer, one tap from the row.
    /// It leaves the row the moment the retry starts, because the model's running sets feed `Inputs`.
    private func marginRowRetryButton(_ row: MarginRow, repair: MarginRowRepair) -> some View {
        Button { retry(row, repair: repair) } label: {
            // Inside the label, where the frame grows the tappable area (#3727).
            Label("Retry", systemImage: "arrow.clockwise").minimumTapTarget()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(AppColors.evergreen)
        .accessibilityLabel(Self.retryLabel(repair))
        .accessibilityHint(repair == .retryContext
            ? "Tries again to find the words around this Margin."
            : "Tries again to transcribe this Margin.")
        .accessibilityIdentifier("margins.rowRetry.\(row.id)")
    }

    private static func retryLabel(_ repair: MarginRowRepair) -> String {
        repair == .retryTranscription ? "Retry transcription" : "Retry finding source words"
    }

    /// The model's own retries, as the details call them.
    private func retry(_ row: MarginRow, repair: MarginRowRepair) {
        switch repair {
        case .retryContext: model.retryAnchorContext(row.interjection)
        case .retryTranscription: model.retryInterjectionTranscription(row.interjection)
        case .none: break
        }
    }

    @ViewBuilder
    private func ownMarginActions(_ row: MarginRow, repair: MarginRowRepair) -> some View {
        if MarginPlacePresentation.offersGoToMoment(row.interjection) {
            // Your own written Margin moves the source to its place and plays on, with nothing read aloud: it is not Play (#4938).
            if SilentMarginWords.ownWrittenGoesTo(row.interjection) {
                Button(SilentMarginWords.goToTitle, systemImage: "arrow.turn.down.right") { tapOwnRow(row) }
            } else {
                Button("Play this moment", systemImage: "play.fill") { tapOwnRow(row) }
            }
        }
        // Also for VoiceOver and the long-press menu (#3856).
        if repair != .none {
            Button(Self.retryLabel(repair), systemImage: "arrow.clockwise") { retry(row, repair: repair) }
        }
        Button("Copy with Context", systemImage: "doc.on.doc") { model.copyInterjectionWithContext(row.interjection) }
        Button(row.interjection.isStarredForSharing == true ? "Unstar" : "Star", systemImage: "star") {
            model.setStarredForSharing(row.interjection, starred: row.interjection.isStarredForSharing != true, place: .marginsTab)
        }
    }

    @ViewBuilder
    private func sharedCollection(_ inputs: Inputs) -> some View {
        if inputs.sharedRowCount == 0 {
            // Blank until the first read of the Margin rows finishes, so a returning listener never sees
            // "No shared Margins" flash before their friends' Margins load (#4105).
            if rowsLoaded {
                ContentUnavailableView(
                    inputs.query.text.isEmpty ? "No shared Margins" : "No matches",
                    systemImage: "person.2",
                    description: Text(inputs.query.text.isEmpty
                        ? "When a friend sends you Margins, they show here under the episode or article they're on."
                        : "Try a different search.")
                )
            }
        } else {
            ForEach(inputs.sharedGroups) { group in
                sharedGroupHeading(group)
                ForEach(group.entries) { entry in
                    if let row = entry.shared {
                        sharedRowButton(row, depth: entry.depth, note: entry.note)
                    } else if let own = entry.own {
                        ownReplyRowButton(own, depth: entry.depth, note: entry.note)
                    }
                }
                if let itemID = group.itemID, group.inLibrary {
                    readAllRow(itemID: itemID, title: group.title ?? "From a friend", count: inputs.readAllCounts[itemID] ?? 0)
                }
            }
        }
    }

    /// One item's heading on the Shared list (#4098, #4105): the item, how many Margins and how many are new. It opens
    /// the item as Mine's heading does. No Share or export here: those act on the listener's own Margins. A group
    /// whose item is not in the Library has nothing to open, so it is plain words.
    @ViewBuilder
    private func sharedGroupHeading(_ group: SharedListGroup) -> some View {
        let title = group.title ?? "From a friend"
        let line = group.inLibrary ? group.line : "Not in your Library"
        if let itemID = group.itemID {
            Button { model.openItemFromTap(id: itemID) } label: {
                sharedGroupHeadingLabel(title: title, line: line, opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(group.isNewest ? "Newest. " : "")\(title), \(group.countAndNew)")
            .accessibilityHint("Opens it.")
            .accessibilityAddTraits([.isButton, .isHeader])
            .accessibilityIdentifier("margins.shared.openItem.\(itemID)")
        } else {
            sharedGroupHeadingLabel(title: title, line: line, opens: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title), not in your Library")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("margins.shared.missingItem")
        }
    }

    private func sharedGroupHeadingLabel(title: String, line: String, opens: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if opens {
                Text("\(title) \(Text(Image(systemName: "chevron.right")).font(.caption.weight(.bold)).foregroundStyle(AppColors.secondaryText))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(line)
                .font(.caption)
                .foregroundStyle(AppColors.secondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .contentShape(Rectangle())
        .padding(.top, 12)
    }

    /// One row of the Shared list: a friend's Margin, or the listener's own Margin in a conversation with it.
    fileprivate struct SharedListEntry: Identifiable, Equatable {
        let id: String
        let depth: Int
        let note: String?
        var shared: SharedMarginRow?
        var own: MarginRow?
    }

    /// The shared Margins the filters keep, in conversations: replies indented under the Margin they answer, the
    /// listener's own replies among them, and every conversation kept whole when one of its Margins matches (#473).
    fileprivate static func sharedGroups(_ visible: [SharedMarginRow], model: Gate1AppModel) -> [SharedListGroup] {
        let visibleIDs = Set(visible.map(\.interjection.id))
        let visibleByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sharedByID = Dictionary(model.sharedMarginRows.map { ($0.interjection.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ownByID = Dictionary(model.marginRows.map { ($0.interjection.sessionScopedId, $0) }, uniquingKeysWith: { first, _ in first })
        // A layer with an item id has its item: `MarginCollection.build` drops the layers of deleted items.
        let libraryIDs = Set(visible.compactMap(\.layer.itemId))
        let groups = SharedMarginGroups.groups(
            from: visible.map { MarginCollection.SharedEntry(interjection: $0.interjection, layer: $0.layer, itemTitle: $0.itemTitle) },
            libraryItemIDs: libraryIDs)
        return groups.map { group in
            var entries: [SharedListEntry] = []
            var placed = Set<String>()
            if let itemID = group.itemID {
                let kept = MarginThreadPresentation.threads(in: model.marginThreadRows(itemId: itemID)) {
                    if case .imported(let id) = $0.reference { return visibleIDs.contains(id) }
                    return false
                }
                for threadRow in kept {
                    switch threadRow.reference {
                    case .imported(let id):
                        guard let row = sharedByID[id] else { continue }
                        placed.insert(id)
                        entries.append(SharedListEntry(id: threadRow.id, depth: threadRow.depth, note: threadRow.note, shared: row))
                    case .local(let id):
                        guard let row = ownByID[id] else { continue }
                        entries.append(SharedListEntry(id: threadRow.id, depth: threadRow.depth, note: threadRow.note, own: row))
                    }
                }
            }
            // A Margin the conversation view didn't list, or one whose source isn't in the Library, keeps its play order.
            for entry in group.entries where !placed.contains(entry.interjection.id) {
                guard let row = visibleByID[entry.id] else { continue }
                entries.append(SharedListEntry(id: "unplaced-\(row.id)", depth: 0, note: nil, shared: row))
            }
            let count = MarginCountText.count(group.count)
            return SharedListGroup(
                itemID: group.itemID, title: group.title, line: group.line,
                countAndNew: group.newCount > 0 ? "\(count), \(group.newCount) new" : count,
                isNewest: group.isNewest, inLibrary: group.inLibrary, entries: entries)
        }
    }

    /// One item's heading and rows on the Shared list.
    fileprivate struct SharedListGroup: Identifiable, Equatable {
        let itemID: String?
        let title: String?
        let line: String
        let countAndNew: String
        let isNewest: Bool
        let inLibrary: Bool
        let entries: [SharedListEntry]

        var id: String { itemID ?? "not-in-library" }
    }

    private func threadIndent(_ depth: Int) -> CGFloat { CGFloat(min(depth, 3)) * 20 }

    private func sharedRowButton(_ row: SharedMarginRow, depth: Int, note: String?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { tapSharedRow(row) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Label(sharedRowTopLine(row, isReply: depth > 0), systemImage: depth > 0 ? "arrowshape.turn.up.left" : "person.2")
                                .font(.caption)
                                .foregroundStyle(AppColors.secondaryText)
                            if row.isNew { NewMarginBadge() }
                        }
                        if let note {
                            Text(note)
                                .font(.caption.italic())
                                .foregroundStyle(AppColors.secondaryText)
                        }
                        Text(row.interjection.shownTranscript)
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(AppColors.text)
                            .lineLimit(3)
                        // Words this phone wrote out from a friend's voice (#6155), so they aren't taken for words the friend typed.
                        if row.interjection.showsWordsWrittenHere {
                            Text(MarginsControlCenter.wordsWrittenHereLine)
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("margins.shared.row.\(row.id).writtenHere")
                        }
                        // The item is the group's heading, so the row says only where in it the Margin is.
                        Text(row.positionDescription)
                            .font(.caption)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 14)
                    .padding(.leading, threadIndent(depth))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("margins.shared.row.\(row.id)")
                .accessibilityActions {
                    if sharedRowPlays(row) { Button("Play this moment") { model.playSharedMarginMoment(row) } }
                    if sharedRowGoesTo(row) { Button(SilentMarginWords.goToTitle) { model.goToSharedMargin(row) } }
                    Button("Details") { selectedSharedMargin = row }
                }
                .contextMenu {
                    if sharedRowPlays(row) {
                        Button("Play this moment", systemImage: "play.fill") { model.playSharedMarginMoment(row) }
                    }
                    if sharedRowGoesTo(row) {
                        Button(SilentMarginWords.goToTitle, systemImage: "arrow.turn.down.right") { model.goToSharedMargin(row) }
                    }
                    Button("Details", systemImage: "info.circle") { selectedSharedMargin = row }
                }
                Button { selectedSharedMargin = row } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(AppColors.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Details")
                .accessibilityIdentifier("margins.shared.rowDetails.\(row.id)")
            }
            Divider()
        }
    }

    /// "Sam · 12:40": the friend, then where the Margin plays in the listener's copy when it is placed (#4105).
    private func sharedRowTopLine(_ row: SharedMarginRow, isReply: Bool) -> String {
        let name = FriendName.usable(row.layer.displayLabel) ?? "A friend"
        let who = isReply ? "Reply · \(name)" : name
        // A Margin that is never read aloud says so, as its row on the playback screen does (#4934).
        let notRead = sharedRowGoesTo(row) ? SilentMarginWords.notReadAloudSuffix : ""
        guard row.layer.itemId != nil, let position = SharedMarginPlaybackPosition(row.interjection) else { return who + notRead }
        return "\(who) · \(MarginReplyWords.clock(milliseconds: position.mediaTimeMs))" + notRead
    }

    /// The Timeline's rule (#158): a Margin with a place in the item plays its moment; one with no place, no item in the
    /// Library, or words the phone can't read aloud opens its details, where its words and Reply are.
    private func tapSharedRow(_ row: SharedMarginRow) {
        if sharedRowPlays(row) {
            model.playSharedMarginMoment(row)
        } else if sharedRowGoesTo(row) {
            model.goToSharedMargin(row) // a Margin never read aloud still has a place to go (#4934); opens the item first
        } else {
            selectedSharedMargin = row
        }
    }

    /// A friend's Margin the phone never reads aloud, with a place in an item in the Library: a tap goes there with no voice.
    private func sharedRowGoesTo(_ row: SharedMarginRow) -> Bool {
        SilentMarginWords.libraryRowTap(row.interjection, in: row.layer) == .goTo
    }

    private func sharedRowPlays(_ row: SharedMarginRow) -> Bool {
        SilentMarginWords.libraryRowTap(row.interjection, in: row.layer) == .playMoment
    }

    /// The listener's own reply, shown in the conversation it belongs to.
    private func ownReplyRowButton(_ row: MarginRow, depth: Int, note: String?) -> some View {
        VStack(spacing: 0) {
            Button { selectedMargin = row } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Label(depth > 0 ? "Your reply" : "Your Margin", systemImage: depth > 0 ? "arrowshape.turn.up.left.fill" : "quote.bubble")
                        .font(.caption)
                        .foregroundStyle(AppColors.evergreen)
                    if let note {
                        Text(note)
                            .font(.caption.italic())
                            .foregroundStyle(AppColors.secondaryText)
                    }
                    Text(row.preview)
                        .font(.system(.body, design: .serif))
                        .foregroundStyle(AppColors.text)
                        .lineLimit(3)
                    Text("\(row.itemTitle) · \(row.placeDescription())")
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 14)
                .padding(.leading, threadIndent(depth))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("margins.shared.ownRow.\(row.id)")
            Divider()
        }
    }

    fileprivate static func groupedRows(_ filteredRows: [MarginRow]) -> [MarginGroup] {
        // Groups run by their newest Margin, and the first is marked Newest (#1866).
        let rowsByItem = Dictionary(grouping: filteredRows, by: \.interjection.itemId)
        let entries = filteredRows.map { MarginGroupOrdering.Entry(itemID: $0.interjection.itemId, createdAt: $0.interjection.createdAt) }
        return MarginGroupOrdering.groups(from: entries).compactMap { ordered in
            guard let rows = rowsByItem[ordered.itemID], let first = rows.first else { return nil }
            // Within an item, Margins read in the order they were heard (#777).
            let heardInOrder = rows.sorted { MarginSourceOrder.isOrderedBefore($0.interjection, $1.interjection) }
            return MarginGroup(itemID: ordered.itemID, itemTitle: first.itemTitle, rows: heardInOrder, isNewest: ordered.isNewest)
        }
    }

}

struct SharedMarginDetailView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var shouldOpenItem = false
    @State private var goesToMargin = false
    @State private var pendingReply: ReplyKind?
    @State private var confirmingHide = false
    let row: SharedMarginRow
    /// The model's current copy, so placement progress updates while the sheet is open (#872).
    private var current: SharedMarginRow { model.sharedMarginRows.first { $0.id == row.id } ?? row }

    private enum ReplyKind: Equatable { case voice, written, choice(String) }

    /// The Margin this one answers, when this Margin is itself a reply and the parent is in the Library (#473).
    private var parentContext: MarginThreadPresentation.ParentContext? {
        guard let itemId = row.layer.itemId, row.interjection.replyLinks?.isEmpty == false else { return nil }
        return model.marginParentContext(of: .imported(row.interjection.id), itemId: itemId)
    }

    private var isReplyWithoutParent: Bool {
        row.interjection.replyLinks?.isEmpty == false && parentContext == nil
    }

    /// "✦ Claude asks · 9 min in" for an assistant's decision; nil for any other Margin.
    private var decisionEyebrow: String? {
        guard row.layer.isStopLayer, row.interjection.decision != nil else { return nil }
        let by = SilentMarginLanding.subject(for: row.layer).name ?? "Your AI"
        return DecisionAnswers.askingEyebrow(by: by, minutesIn: row.interjection.resolution.localStartChar.map(StopLayerPlan.minutesIn(offset:)))
    }

    /// The sheet closes first and the recorder opens when it has gone, as Open Item does.
    private func reply(inWriting: Bool) {
        pendingReply = inWriting ? .written : .voice
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let eyebrow = decisionEyebrow {
                        // "✦ Claude asks · 9 min in" over the question (#6345 Design, "Margins tab row sheet").
                        Text(eyebrow)
                            .font(.subheadline)
                            .accessibilityIdentifier("sharedMargin.decision.eyebrow")
                    } else {
                        Label("Shared · \(row.collectionLabel)", systemImage: row.layer.isStopLayer ? "sparkles" : "person.2")
                            .font(.subheadline)
                    }
                    Text(row.interjection.shownTranscript)
                        .font(.system(.title3, design: .serif))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if row.interjection.showsWordsWrittenHere { // #6155
                        Text(MarginsControlCenter.wordsWrittenHereLine)
                            .font(.footnote)
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
                // A stop (#5475) stays silent: it has no read-aloud switch.
                if current.interjection.isWritten, !current.layer.isStopLayer {
                    // The listener's say on whether the phone's voice reads this one (#3427). The words are above, so a
                    // Margin that is not read aloud is still read here, and on the Timeline.
                    Section {
                        Toggle("Read this aloud", isOn: Binding(
                            get: { current.interjection.readAloudChoice },
                            set: { model.setSharedMarginReadAloud(current.interjection, readAloud: $0) }
                        ))
                        .accessibilityIdentifier("sharedMargin.readAloud.toggle")
                    } footer: {
                        Text(ReadAloudWords.footer(
                            for: current.interjection, senderName: SharedPacketArrival.senderName(current.layer.displayLabel),
                            hasPlace: SharedMarginListPlay.isSilentSkimStop(current.interjection, in: current.layer)))
                            .accessibilityIdentifier("sharedMargin.readAloud.footer")
                    }
                }
                if let context = parentContext {
                    Section("Replying to") {
                        MarginParentContextView(context: context)
                    }
                } else if isReplyWithoutParent {
                    Section {
                        Label(MarginThreadPresentation.missingParentNote, systemImage: "arrowshape.turn.up.left")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityIdentifier("sharedMargin.replyMissingParent.label")
                    }
                }
                // No reply to a stop (#5475): it came from no one's packet.
                if current.layer.itemId != nil, !current.layer.isStopLayer, SharedMarginReplyPlace(current.interjection) != nil {
                    Section {
                        Button("Reply", systemImage: "arrowshape.turn.up.left.fill") { reply(inWriting: false) }
                            .accessibilityIdentifier("sharedMargin.reply.button")
                        Button("Reply in writing", systemImage: "square.and.pencil") { reply(inWriting: true) }
                            .accessibilityIdentifier("sharedMargin.replyWritten.button")
                    } footer: {
                        Text("Your reply is saved at this moment and goes out with the Margins. Their recording is not sent again.")
                    }
                }
                // An assistant's question is answered here too (#6345): the answer stays on this phone until Send answers.
                if current.layer.itemId != nil, current.layer.isStopLayer, current.interjection.decision != nil,
                   SharedMarginReplyPlace(current.interjection) != nil {
                    Section {
                        // The choices, tappable as on the card: the default first, marked by its filled dot and its words.
                        ForEach(current.interjection.decision.map(DecisionAnswers.choices) ?? []) { choice in
                            Button(choice.title, systemImage: choice.isDefault ? "largecircle.fill.circle" : "circle") {
                                pendingReply = .choice(choice.title)
                                dismiss()
                            }
                            .accessibilityLabel(choice.accessibilityLabel)
                            .accessibilityIdentifier("sharedMargin.decision.choice.\(choice.isDefault ? "default" : choice.title)")
                        }
                        Button("Answer", systemImage: "mic.fill") { reply(inWriting: false) }
                            .accessibilityIdentifier("sharedMargin.answer.button")
                        Button("Answer in writing", systemImage: "square.and.pencil") { reply(inWriting: true) }
                            .accessibilityIdentifier("sharedMargin.answerWritten.button")
                    } footer: {
                        Text("Your answer is saved at this moment and stays on this phone until you send your answers.")
                    }
                }
                Section {
                    Button("Hide this Margin", systemImage: "eye.slash", role: .destructive) { confirmingHide = true }
                        .accessibilityIdentifier("sharedMargin.hide.button")
                } footer: {
                    Text("Hides it on this phone only. You can show it again in Settings.")
                }
                Section("Source & position") {
                    Text(row.itemTitle)
                    Text(current.positionDescription)
                    if row.layer.itemId != nil {
                        Button("Open it with the shared controls", systemImage: "doc.text") {
                            shouldOpenItem = true
                            dismiss()
                        }
                    } else {
                        Text("The source is missing. Open the original shared file to match it.")
                    }
                }
                Section {
                    DisclosureGroup("About this file") {
                        Text("We can't prove who sent this. It does not limit what plays.")
                        Text("Imported \(row.layer.importedAt.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // A Margin that is never read aloud still has a place to go (#4934): the same button your own Margin's details
                // have. The sheet closes first, then the go-to runs, as Open Item does. A voiced Margin has Play on its row.
                if SilentMarginWords.friendGoesTo(current.interjection, in: current.layer) {
                    Button(SilentMarginWords.goToTitle, systemImage: "arrow.turn.down.right") {
                        goesToMargin = true
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("sharedMargin.goTo.button")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(AppColors.bone)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .navigationTitle("Shared Margin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .modifier(SheetFeedbackPresentation()) // "Hear what it answers" can report a line, and the root's banner is behind this sheet
            .confirmationDialog("Hide this Margin?", isPresented: $confirmingHide, titleVisibility: .visible) {
                Button("Hide this Margin", role: .destructive) {
                    model.hideMargin(layer: current.layer, margin: current.interjection)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(FriendArrivalWords.hideMarginMessage)
            }
            .onAppear {
                // A written Margin reading was turned off for is only ever met here, so seeing its words is meeting it (#3427).
                // One with no voice on this phone isn't marked (#3402): a voice downloaded later still has it to read.
                let margin = current.interjection
                if margin.isWritten, margin.isNewToListener, !margin.readAloudChoice { model.markSharedMarginHeard(margin) }
            }
            .onDisappear {
                if shouldOpenItem, let itemID = row.layer.itemId { model.openItemFromTap(id: itemID) }
                if goesToMargin { model.goToSharedMargin(current) }
                goesToMargin = false
                switch pendingReply {
                case .choice(let words)?: model.answerDecisionAtItsPlace(current.interjection, in: current.layer, words: words)
                case .voice?, .written?: model.replyToSharedMargin(current, inWriting: pendingReply == .written)
                case nil: break
                }
                pendingReply = nil
            }
        }
    }
}

/// The Margin a reply answers, named with its sender and words, and a way to hear it first (#473). The heading says
/// where the Margin sits, so two listening passes' Margins read apart (#5453).
struct MarginParentContextView: View {
    @EnvironmentObject private var model: Gate1AppModel
    let context: MarginThreadPresentation.ParentContext

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MarginReplyWords.parentHeading(context))
                .font(.subheadline.weight(.semibold))
            if let words = MarginReplyWords.parentWords(context) {
                Text(words)
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(AppColors.secondaryText)
                    .lineLimit(6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MarginReplyWords.parentHeadingSpoken(context))
        .accessibilityIdentifier("margin.parentContext.text")
        Button("Hear what it answers", systemImage: "play.fill") { model.playMarginParent(context) }
            .accessibilityIdentifier("margin.parentContext.play.button")
    }
}

/// The scope control and the Margins count. The control is a menu whose label is one line, cut with an ellipsis,
/// so a long item title can't wrap into the filters and the group heading under it (#1631). The menu's own rows
/// still show the full titles. A view of its own so a test can measure its height without the screen around it.
/// It is Equatable over what it draws, and the screen shows it with `.equatable()`: the screen redraws whenever
/// the model publishes, about once a second while something plays, and rebuilding the menu while it was open
/// dropped the listener's choice, leaving the scope on Everything (#3605).
struct MarginsScopeRow: View, Equatable {
    let title: String
    let countText: String
    @Binding var selection: String?
    /// The choice when this row was made, so a change of choice redraws it; the binding alone can't be compared.
    private let selectedTag: String?
    private let collectionChoices: [MarginScopeChoice]
    private let itemChoices: [MarginScopeChoice]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        title: String, countText: String, selection: Binding<String?>,
        collections: [ItemCollection], items: [LibraryItemRow]
    ) {
        self.init(title: title, countText: countText, selection: selection, collections: collections,
                  itemChoices: MarginCollectionQuery.scopeChoices(items: items))
    }

    init(
        title: String, countText: String, selection: Binding<String?>,
        collections: [ItemCollection], itemChoices: [MarginScopeChoice]
    ) {
        self.title = title
        self.countText = countText
        _selection = selection
        selectedTag = selection.wrappedValue
        collectionChoices = MarginCollectionQuery.scopeChoices(collections: collections)
        self.itemChoices = itemChoices
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.countText == rhs.countText && lhs.selectedTag == rhs.selectedTag
            && lhs.collectionChoices == rhs.collectionChoices && lhs.itemChoices == rhs.itemChoices
    }

    var body: some View {
        // At accessibility sizes the count drops under the scope menu so the title keeps the full width (#1938).
        (dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))) {
            scopeMenu
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(countText)
                .font(.caption).foregroundStyle(AppColors.secondaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var scopeMenu: some View {
        Menu {
            Picker("Scope", selection: $selection) {
                Text("Everything").tag(String?.none)
                if !collectionChoices.isEmpty {
                    Section("Collections") {
                        ForEach(collectionChoices) { choice in Text(choice.title).tag(Optional(choice.tag)) }
                    }
                }
                Section("In your Library") {
                    ForEach(itemChoices) { choice in Text(choice.title).tag(Optional(choice.tag)) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .frame(minHeight: 44, alignment: .leading)
        }
        .layoutPriority(1)
        .accessibilityLabel("Scope")
        .accessibilityValue(title)
        .accessibilityIdentifier("margins.scope.picker")
    }
}

/// "Link sent today", or "Link sent today · Opened" with an open envelope, under an item's heading (#5275, Screen A).
/// A plain button with a chevron (#6274): it opens "Links you sent", where a link can be withdrawn. The words carry the
/// meaning; the icon and the evergreen colour only back them up.
private struct SentLinkLineView: View {
    let line: SentLinkLine
    let itemID: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            words
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.footnote)
        .foregroundStyle(AppColors.evergreen)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line.accessibilityLabel)
        .accessibilityHint("Shows the links you sent for this, and lets you withdraw one.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("margins.sentLink.\(itemID)")
    }

    /// One Text, symbols inline, so at accessibility sizes the line wraps between words like a sentence and never
    /// breaks inside one ("opene/d" at AX5 when the words were separate views beside the chevron, #6274).
    private var words: Text {
        let chevron = Text(Image(systemName: "chevron.right")).font(.footnote.weight(.bold)).foregroundStyle(AppColors.secondaryText)
        if line.showsOpenedIcon, let split = line.text.range(of: " · ") {
            let sent = String(line.text[..<split.lowerBound]), opened = String(line.text[split.upperBound...])
            let envelope = Text(Image(systemName: "envelope.open")).foregroundStyle(AppColors.accent)
            return Text("\(sent) · \(envelope) \(opened)\u{00A0}\(chevron)")
        }
        return Text("\(line.text)\u{00A0}\(chevron)")
    }
}

extension ExperienceMarginsScreen {
    /// What VoiceOver calls one of the listener's own rows: an answer to an assistant's question (#6345), a reply, or a Margin.
    static func ownRowKind(_ margin: Interjection) -> String {
        if margin.answersStop != nil { return "My answer to a question" }
        if margin.replyTo != nil { return "My reply to a shared Margin" }
        return "My Margin"
    }
}

/// The week's card, held while the Margins tab shows (#6512): this Equatable screen doesn't watch the week, so the hold
/// watches it here.
private struct HeldListenBackWeekCard: View {
    @ObservedObject var week: ListenBackWeek

    var body: some View {
        HoldsArrival(key: "margins.week", isPresent: week.card != .hidden) { ListenBackWeekCard(week: week) }
    }
}
