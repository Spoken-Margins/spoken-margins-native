import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Settings › Connected Apps › **Your AI** (#4683; #5472; four jobs since #5604, Design 2026-12-03): "What should your AI
/// help with?" over four job tiles (New shows, Crash course, For a friend, Tidy my shows). A tile opens `AIBriefFlow`, its
/// tap questions and the brief the listener copies into their own AI. "Bring it back" pastes the AI's reply (one tap,
/// #5608), picks its file, or names the Quick Folder; its Paste row says how the last list went. Spoken Margins runs no AI
/// here and sends nothing to one; nothing on the screen fetches.
///
/// Its words are `YourAIWords` and `AIBriefJob`, a paste is decided by `ClipboardLinkOffer.pasteResult(for:surface:)`, a
/// chosen file by `YourAIWords.readFile`, and the last list is `LinkListArrivalRecord`, each host-tested in SessionKit. It
/// observes only the Quick Folder's state and the arrival's phase, never the whole model, so a model publish while audio
/// renders doesn't redraw it.
///
/// There is no "Queue New Quick Folder Files" switch here, though the Design placed one: the owner decided on 2026-11-17
/// to remove that setting (#4274), so a list the AI saves in the Quick Folder waits on Following like any new file.
struct YourAISettingsScreen: View {
    let model: Gate1AppModel
    @ObservedObject private var quickAccess: QuickAccessFolderState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The last list that arrived, as `LinkListArrivalRecord` stores it; read live so the row updates while open.
    @AppStorage(LinkListArrivalRecord.defaultsKey) private var lastArrivalData: Data?
    /// The tiles rise in once, the first time the screen opens (Design 2026-12-03); still under Reduce Motion.
    @AppStorage("yourAITilesRoseV1") private var tilesRose = false
    @State private var paste = PasteRow.idle
    /// Presents Choose a File… and the Quick Folder picker in "2 · Bring the list back" from outside the Form (#5615):
    /// pickers on those rows closed whenever the Form re-hosted them. The screen's one `.fileImporter` is this one's.
    @StateObject private var rowPresenter = ListRowPresenter()
    /// The job whose sheet is open (#5604): its questions, the brief, and the Paste that brings the reply back.
    @State private var briefTile: AIBriefJob.Tile?
    /// A pasted collection's follow preview, pushed on this screen's own stack (#5474). Not the catalog drawer: this
    /// screen is also pushed inside "Where should this go?", a sheet the root can't present the drawer over.
    @State private var collectionPreview: OPMLImportModel?
    /// Play All in a job's "In your Library" page: played here once the job's sheet has gone (#6361), as
    /// Save from Safari's sheet does, since playing takes away the tabs this screen and its sheet sit in.
    @State private var collectionToPlay: AIBriefCollectionPlay?
    /// A friend's new Margins in that collection, asked about here as the Library row asks (#474).
    @State private var pendingNewMarginsOffer: NewMarginsOfferRequest?

    /// What the "Paste your AI's reply" row shows.
    private enum PasteRow: Equatable {
        case idle
        case reading
        case added
        case refused(String)
    }

    /// Set when this screen sits inside a sheet ("Where should this go?"): a job's Play All is handed to that sheet, which
    /// closes and then plays (#6361). Nil in Settings, where this screen plays it itself.
    let playsAfterHostCloses: ((AIBriefCollectionPlay) -> Void)?

    init(model: Gate1AppModel, playsAfterHostCloses: ((AIBriefCollectionPlay) -> Void)? = nil) {
        self.model = model
        self.playsAfterHostCloses = playsAfterHostCloses
        _quickAccess = ObservedObject(wrappedValue: model.quickAccess)
    }

    var body: some View {
        Form {
            jobsSection
            bringBackSection
        }
        .listRowPresenterHost(rowPresenter)
        .navigationTitle("Your AI")
        .navigationBarTitleDisplayMode(.large)
        .background {
            // The paste row and Choose a File… follow their own read, as Paste & go's bar and the Library card do (#5472).
            LinkListPhaseWatcher(arrival: model.linkListArrival, surface: .yourAI) { phase in
                guard paste == .reading else { return }
                switch phase {
                case .added:
                    paste = .added
                    // A collection from the listener's AI opens its preview at once (#5474, Design 2d), unless a job's
                    // sheet pasted it and shows the preview itself.
                    if briefTile == nil, let key = model.linkListArrival.read?.aiListKey { openCollection(key) }
                case .refused(let message): paste = .refused(message)
                case .idle: paste = .idle
                case .reading: break
                }
            }
        }
        // A sheet with the large detent covers the mini-player and the tab bar, so its pinned buttons stay clear.
        .navigationDestination(isPresented: Binding(
            get: { collectionPreview != nil },
            set: { if !$0 { collectionPreview = nil } }
        )) {
            if let collectionPreview {
                OPMLImportScreen(importer: collectionPreview, onDone: { self.collectionPreview = nil })
                    .id(ObjectIdentifier(collectionPreview))
                    .miniPlayerKeepOut()
            }
        }
        .trackedSheet(isPresented: Binding(get: { briefTile != nil }, set: { if !$0 { briefTile = nil } }), onDismiss: {
            guard let play = collectionToPlay else { return }
            collectionToPlay = nil
            if let playsAfterHostCloses {
                playsAfterHostCloses(play)
            } else {
                model.playCollection(play.plan, name: play.name) { pendingNewMarginsOffer = $0 }
            }
        }) {
            if let briefTile {
                AIBriefFlow(model: model, tile: briefTile, playAfterClose: { collectionToPlay = $0 })
                    .presentationDetents([.large])
            }
        }
        .newMarginsOffer($pendingNewMarginsOffer)
    }

    /// Opens the waiting collection `key` that this screen's Paste row brought in.
    private func openCollection(_ key: String) {
        guard let importer = model.makeAIFollowListImport(key: key) else { return }
        importer.onShowCollection = { listID in
            collectionPreview = nil
            model.showFollowingCollection(listID)
        }
        collectionPreview = importer
    }

    // MARK: The four jobs (#5604, Design 2026-12-03)

    /// "What should your AI help with?" over the tiles: a 2-column grid, or one column of rows at accessibility sizes,
    /// where the question line drops (the title says it) and the examples wrap in full.
    private var jobsSection: some View {
        let followCount = model.feedSubscriptions.count
        let isLarge = dynamicTypeSize.isAccessibilitySize
        return Section {
            VStack(alignment: .leading, spacing: 14) {
                if !isLarge {
                    Text(AIBriefJob.screenQuestion)
                        .font(.headline.weight(.regular))
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isLarge {
                    VStack(spacing: 12) {
                        ForEach(Array(AIBriefJob.Tile.allCases.enumerated()), id: \.element) { index, tile in
                            jobButton(tile, followCount: followCount, index: index, asRow: true)
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(Array(AIBriefJob.Tile.allCases.enumerated()), id: \.element) { index, tile in
                            jobButton(tile, followCount: followCount, index: index, asRow: false)
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        }
        .task {
            // The first open lets the tiles rise in; every later open shows them in place.
            if !tilesRose { tilesRose = true }
        }
    }

    /// One tile: a 40 pt circle with the job's symbol, its name and its example. A tapped tile opens its sheet once (a
    /// double tap sets the same job twice). Tidy with nothing followed is dimmed and isn't a button.
    @ViewBuilder
    private func jobButton(_ tile: AIBriefJob.Tile, followCount: Int, index: Int, asRow: Bool) -> some View {
        let available = AIBriefJob.isAvailable(tile, followCount: followCount)
        let hidden = !tilesRose && !reduceMotion
        let content = jobTile(tile, example: AIBriefJob.tileExample(tile, followCount: followCount), available: available, asRow: asRow)
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? 12 : 0)
            .motionAnimation(.easeOut(duration: 0.3).delay(0.05 * Double(index)), value: tilesRose)
        if available {
            Button {
                if briefTile == nil { briefTile = tile }
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AIBriefJob.tileAccessibilityLabel(tile, followCount: followCount))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(tile.identifier)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AIBriefJob.tileAccessibilityLabel(tile, followCount: followCount))
                .accessibilityIdentifier(tile.identifier)
        }
    }

    private func jobTile(_ tile: AIBriefJob.Tile, example: String, available: Bool, asRow: Bool) -> some View {
        let circle = Circle()
            .fill(tile.isFriendTinted ? AppColors.plum.opacity(0.14) : AppColors.softGreen)
            .frame(width: 40, height: 40)
            .overlay {
                Image(systemName: tile.symbol)
                    .slotGlyphFont(17)
                    .foregroundStyle(tile.isFriendTinted ? AppColors.plum : AppColors.evergreen)
            }
            .opacity(available ? 1 : 0.45)
        let words = VStack(alignment: .leading, spacing: 2) {
            Text(tile.title)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .opacity(available ? 1 : 0.45)
            Text(example)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        return Group {
            if asRow {
                HStack(spacing: 12) {
                    circle
                    words
                    Spacer(minLength: 8)
                    if available {
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    circle
                    words
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 116 - 28, alignment: .topLeading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: Bring it back

    private var folderStatus: QuickFolderStatus { quickAccess.status() }

    private var bringBackSection: some View {
        let status = folderStatus
        return Section {
            pasteRow
            Button {
                rowPresenter.pickFiles([.json, .plainText]) { result in
                    guard case .success(let urls) = result, let url = urls.first else { return }
                    begin(model.importAIReplyFile(url))
                }
            } label: {
                YourAIRowLabel(title: YourAIWords.chooseFile, systemImage: "doc", stacked: dynamicTypeSize.isAccessibilitySize)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(paste == .reading)
            .accessibilityIdentifier("yourAI.chooseFile")
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent {
                    if status.cantOpen {
                        Label(QuickFolderStatus.cantOpenTitle, systemImage: QuickFolderStatus.cantOpenSymbol)
                    } else {
                        Text(status.hasFolder ? status.displayName : QuickFolderStatus.noneChosen)
                    }
                } label: {
                    YourAIRowLabel(title: YourAIWords.quickFolder, systemImage: "folder", stacked: dynamicTypeSize.isAccessibilitySize)
                }
                .accessibilityIdentifier("yourAI.quickFolder")
                QuickFolderPickerButton(
                    hasWorkingFolder: status.hasFolder && !status.cantOpen,
                    choose: { model.configureQuickAccessFolder(url: $0) },
                    failed: { model.reportImportFailure($0) }
                )
                .buttonStyle(.borderless)
                Text(YourAIWords.quickFolderCaption)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
        } header: {
            Text(YourAIWords.bringBackHeader)
        } footer: {
            Label(YourAIWords.privacyFootnote, systemImage: "lock")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("yourAI.privacy")
        }
    }

    /// "Paste your AI's reply": one full-width row that reads the clipboard itself when tapped (#5608). It used the
    /// system `PasteButton`, which drew nothing on the owner's iPhone, so the row read as a label and Choose a File… was
    /// the only way in. Reading the clipboard directly may bring up iOS's own "Allow Paste" alert; the listener can set
    /// Paste from Other Apps to Allow in iOS Settings. It takes lists only: never text, never a single link.
    private var pasteRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                pasteFromClipboard()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        // At the largest text sizes the label wraps in full instead of ending in "…" (#5646, #6367); so
                        // does every other row label on this screen.
                        YourAIRowLabel(title: paste == .reading ? YourAIWords.readingList : YourAIWords.pasteReply,
                                       systemImage: "doc.on.clipboard", stacked: dynamicTypeSize.isAccessibilitySize)
                        // The old "Last list" row merged into this detail (#5604).
                        if let lastDetail {
                            Text(lastDetail)
                                .font(.footnote)
                                .foregroundStyle(AppColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if paste == .reading {
                        Spacer(minLength: 8)
                        ProgressView()
                            .accessibilityHidden(true)
                    }
                }
                // A borderless button in a `Form` row only takes taps on its label's own size (#1436).
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(paste == .reading)
            .accessibilityLabel(paste == .reading ? YourAIWords.readingListSpoken : YourAIWords.pasteReply)
            .accessibilityValue(paste == .reading ? "" : (lastDetail ?? ""))
            .accessibilityIdentifier("yourAI.pasteReply")
            .feedbackBannerKeepClear() // a banner never sits on Paste (#6208)
            switch paste {
            case .added:
                Label(LinkListArrivalRecord.resultLine(lastRecord) ?? "Added.", systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("yourAI.pasteReply.result")
            case .refused(let message):
                // Attention, not danger: nothing was lost (#4050; danger colours are for destructive acts).
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.ochreText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("yourAI.pasteReply.message")
            case .idle, .reading:
                EmptyView()
            }
        }
    }

    /// Reads the clipboard on the tap (iOS may ask "Allow Paste" first) and hands the text to the same paste path the
    /// Library card uses. The read stays outside the hang label: a waiting "Allow Paste" alert is the listener's time.
    private func pasteFromClipboard() {
        guard paste != .reading else { return }
        #if canImport(UIKit)
        let pasteboard = UIPasteboard.general
        let content = pasteboard.string ?? pasteboard.url?.absoluteString
        #else
        let content: String? = nil
        #endif
        model.hangTelemetry.labels.scoped("yourAIPaste") {
            begin(model.pasteAIReply(content, surface: .yourAI))
        }
    }

    /// What the row shows right after a paste or a chosen file: reading (then the arrival's phase moves it on) or why
    /// nothing was added.
    private func begin(_ outcome: Gate1AppModel.PasteAndGoOutcome) {
        switch outcome {
        case .readingLinkList:
            paste = .reading
            AccessibilityNotification.Announcement(YourAIWords.readingListSpoken).post()
        case .notAdded(let message):
            paste = .refused(message)
            AccessibilityNotification.Announcement(message).post()
        case .resolvingLink, .addedText, .openingShareLink, .openingQuoteLink, .openingClubInvite:
            // Not reachable: the Your AI surface takes lists only.
            paste = .idle
        }
    }

    private var lastRecord: LinkListArrivalRecord? { lastArrivalData.flatMap(LinkListArrivalRecord.decode) }

    /// "Last: Space news · today" once a list has arrived; nil before the first.
    private var lastDetail: String? {
        guard let record = lastRecord else { return nil }
        return YourAIWords.lastDetail(title: record.title, when: Self.dayText(record.date))
    }

    /// "today", "yesterday", or the short date.
    private static func dayText(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today" }
        if calendar.isDateInYesterday(date) { return "yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A row label on Your AI that always shows its whole title (#6367). A system `Label` in these Form rows still ended in
/// "…" at AX5 with `.fixedSize(horizontal: false, vertical: true)` on it (#5682): "Paste your AI's r…", and "Choose a file"
/// broke inside a word ("Cho / ose a fi…") because the icon column left the title too narrow. So the title is a plain
/// `Text` with no line limit, beside its icon at ordinary sizes and under it at accessibility sizes, where it gets the
/// row's full width.
struct YourAIRowLabel: View {
    let title: String
    let systemImage: String
    let stacked: Bool

    var body: some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        layout {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }
}
