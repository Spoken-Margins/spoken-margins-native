import SwiftUI
import UniformTypeIdentifiers
import SessionKit
import SessionKitFeeds

/// #463: follows the feeds in another app's OPML export. The listener sees what is new, already
/// followed, repeated or unusable, unticks what they don't want, and follows the rest one at a
/// time through the app's normal follow path. Nothing is added to the Library, downloaded or
/// prepared. Opens from Following and from the first-run drawer, and with a list of feed links from the
/// "Follow Podcasts in Spoken Margins" Shortcut action (#4284), or with the shows the listener's own AI suggested
/// (Following's "Suggested by your AI" row, #4683). A long list can be unticked or ticked in one tap, is shown A to Z, and
/// above 10 new shows can be searched (#4920, `OPMLImportSelection`). A file's lists, the lists it includes by web address
/// and its rules are offered and saved too (#4046 PR 5, 8, 13), through `saveExtras`.
@MainActor
final class OPMLImportModel: ObservableObject {
    /// Where the previewed feeds came from, for the screen's words.
    enum Origin: Equatable {
        case file
        case shortcut
        /// The shows the listener's own AI suggested (#4683): a list of links, as a Shortcut's, under its own title.
        case assistant
        /// A named collection the listener's own AI made (#5474), waiting on Following under `key`, titled with its name.
        case assistantList(key: String, name: String)

        /// A list of links rather than a file: the screen says "list", never "file", and Cancel leaves.
        var isLinkList: Bool { self != .file }

        /// The same origin, for the preview's words in SessionKit (#4858).
        var wordsSource: OPMLImportPreviewWords.Source {
            switch self {
            case .file: return .file
            case .shortcut: return .shortcut
            case .assistant: return .assistant
            case .assistantList(_, let name): return .assistantList(name: name)
            }
        }

        /// The waiting collection's key, for `.assistantList`.
        var aiListKey: String? {
            if case .assistantList(let key, _) = self { return key }
            return nil
        }
    }

    enum Phase: Equatable {
        case choosing
        case preview(OPMLImportPreview)
        case following(done: Int, total: Int)
        case finished(OPMLImportResult)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .choosing
    /// The listener's ticks on the preview, with its sorted rows (#4920); nil outside the preview.
    @Published private(set) var selection: OPMLImportSelection?
    /// The preview's search text (#4920). Ticks hidden by a search stay ticked.
    @Published var searchText = "" {
        didSet { if searchText != oldValue { refreshMatches() } }
    }
    /// The rows the current search shows, worked out once per change to the search or the preview.
    @Published private(set) var matches: OPMLImportSelection.Matches?
    /// Ids of the new feeds that will be followed: every new one when a list is read, except home-network feeds (#4858).
    var selected: Set<String> { selection?.ticked ?? [] }
    @Published private(set) var origin: Origin = .file
    /// The links a Shortcut or the listener's AI passed in, as they were passed.
    private(set) var passedFeedLinks: [String] = []
    /// The preview this import showed, kept after Follow so a closed import knows what it offered.
    private var previewed: OPMLImportPreview?
    /// Called with the feed links an import followed, so they leave the AI's suggestions (#4683). Set by whoever made it.
    var onFollowed: (@MainActor ([String]) -> Void)?
    /// The listener's lists, so a list in the file says it adds to one of theirs (#4046 PR 5). Set by whoever made it.
    var existingLists: @MainActor () -> [FollowList] = { [] }
    /// Saves the file's lists, includes and rules after the follows, and answers with the line the result shows. Set by
    /// whoever made it; without it the file's lists are not offered.
    var saveExtras: (@MainActor (OPMLImportExtras) async -> String?)?
    /// Ids of the file's lists that will be saved; all of them when a file is read.
    @Published private(set) var listsOn: Set<String> = []
    /// Ids of the file's included lists that will keep updating; all of them when a file is read.
    @Published private(set) var includesOn: Set<String> = []
    /// "Added 2 lists." after an import that saved lists.
    @Published private(set) var extrasLine: String?
    /// Told once a waiting collection's preview has finished following, with whether any show ended up followed and
    /// whether the collection was saved, so the collection leaves Following or keeps waiting (#5474, Design 2e). A Cancel
    /// before Follow tells nothing: the collection keeps waiting.
    var onCollectionSettled: (@MainActor (_ key: String, _ followedAny: Bool, _ savedList: Bool) -> Void)?
    /// The result's collection row: shows that collection on Following (#5474). Set by whoever opened the preview, which
    /// closes itself first.
    var onShowCollection: (@MainActor (_ listID: String) -> Void)?

    private let subscriptions: @MainActor () -> [FeedSubscription]
    private let follow: @MainActor (String) async throws -> Void
    private let didFollow: @MainActor () -> Void
    private var run: Task<Void, Never>?

    /// - Parameters:
    ///   - subscriptions: the feeds already followed, for the preview.
    ///   - follow: follows one feed link (the drawer's path, without its per-feed refresh).
    ///   - didFollow: called once after an import that followed anything.
    init(
        subscriptions: @escaping @MainActor () -> [FeedSubscription],
        follow: @escaping @MainActor (String) async throws -> Void,
        didFollow: @escaping @MainActor () -> Void = {}
    ) {
        self.subscriptions = subscriptions
        self.follow = follow
        self.didFollow = didFollow
    }

    /// The picker accepts any file: OPML exports carry .opml, .xml or no useful type at all, and
    /// the parser turns anything else away with a plain message.
    static let contentTypes: [UTType] = [.data]

    var isFollowing: Bool {
        if case .following = phase { return true }
        return false
    }

    /// Back to "choose a file", unless a run is still following. A Shortcut's list is dropped too.
    func reset() {
        guard !isFollowing else { return }
        phase = .choosing
        setSelection(nil)
        origin = .file
        passedFeedLinks = []
        previewed = nil
        listsOn = []
        includesOn = []
        extrasLine = nil
    }

    func showFailure(_ error: Error) {
        guard !isFollowing else { return }
        setSelection(nil)
        phase = .failed(Self.message(for: error, origin: origin))
    }

    func load(fileAt url: URL) {
        guard !isFollowing else { return }
        origin = .file
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= OPMLLimits().maximumBytes else { throw OPMLError.tooLarge }
            load(data: try Data(contentsOf: url))
        } catch {
            showFailure(error)
        }
    }

    func load(data: Data) {
        load(.file) { try OPMLParser.parse(data) }
    }

    /// The links a Shortcut (#4284) or the listener's AI (#4683) passed in, previewed exactly as the same feeds in a
    /// file would be.
    func load(feedLinks: [String], origin: Origin = .shortcut) {
        guard !isFollowing else { return }
        passedFeedLinks = feedLinks
        load(origin.isLinkList ? origin : .shortcut) { try FeedLinkListParser.parse(feedLinks) }
    }

    /// A named collection from the listener's AI (#5474): its shows under its name, previewed with the existing planner,
    /// so the collection merges into the listener's own of that name. `linkedListIDs` are the collections that came from a
    /// web address, which it never merges into.
    func load(aiList: AIFollowLists.WaitingList, linkedListIDs: Set<String>) {
        guard !isFollowing else { return }
        passedFeedLinks = aiList.feedLinks
        let lists = existingLists()
        load(.assistantList(key: aiList.key, name: aiList.name)) {
            AIFollowListDocument.make(aiList, existingLists: lists, linkedListIDs: linkedListIDs)
        }
    }

    /// The listener's collection this preview made or added to, once it has finished: found by the planned name.
    var savedCollection: FollowList? {
        guard origin.aiListKey != nil, case .finished = phase, let planned = previewed?.lists.first else { return nil }
        return existingLists().first { FollowListName.sameName($0.name, planned.name) }
    }

    /// The passed links this import has settled, which leave the AI's suggestions when it closes: those it followed,
    /// and those it did not offer to follow (already followed, or unusable). Offered and not followed stays.
    func settledFeedLinks() -> [String] {
        let followed: [String]
        switch phase {
        case .following: return []
        case .finished(let result): followed = result.followed.compactMap { $0.feed?.url }
        case .choosing, .preview, .failed: followed = []
        }
        let offered = previewed?.toFollow.compactMap { $0.feed?.url } ?? []
        return AIFollowSuggestionsRow.settled(passed: passedFeedLinks, offered: offered, followed: followed)
    }

    private func load(_ origin: Origin, document: () throws -> OPMLDocument) {
        guard !isFollowing else { return }
        self.origin = origin
        previewed = nil
        if !origin.isLinkList { passedFeedLinks = [] }
        do {
            var preview = OPMLImportPlanner.preview(try document(), existing: subscriptions(), existingLists: existingLists())
            if saveExtras == nil {
                preview.lists = []
                preview.includes = []
                preview.rules = []
            }
            // A home-network feed starts unticked (#4858); the listener can still tick it.
            setSelection(OPMLImportSelection(preview: preview, startingTicks: preview.defaultSelection))
            listsOn = Set(preview.lists.map(\.id))
            includesOn = Set(preview.includes.map(\.id))
            extrasLine = nil
            previewed = preview
            phase = .preview(preview)
        } catch {
            showFailure(error)
        }
    }

    func isSelected(_ candidate: SourceCandidate) -> Bool { selection?.isTicked(candidate.id) ?? false }

    func setListOn(_ id: String, _ isOn: Bool) {
        if isOn { listsOn.insert(id) } else { listsOn.remove(id) }
    }

    func setIncludeOn(_ id: String, _ isOn: Bool) {
        if isOn { includesOn.insert(id) } else { includesOn.remove(id) }
    }

    /// The import button's title and whether it can be tapped: "Follow 3", "Add lists" or a disabled "Follow".
    func primaryButton(for preview: OPMLImportPreview) -> (title: String, isEnabled: Bool) {
        OPMLImportListWords.primaryButton(ticked: selected.count, preview: preview, listsOn: listsOn, source: origin.wordsSource)
    }

    /// The list the file's includes attach to, or nil, and then they are not offered.
    func includeTarget(for preview: OPMLImportPreview) -> OPMLPlannedList? {
        preview.includes.isEmpty ? nil : OPMLIncludeImporter.targetList(preview: preview, listsOn: listsOn)
    }

    func setSelected(_ candidate: SourceCandidate, _ isOn: Bool) {
        selection?.setTicked(candidate.id, isOn)
    }

    /// Select All: ticks every new show the search shows (all of them with no search).
    func selectAllShown() {
        guard let matches else { return }
        selection?.selectAll(matches)
    }

    /// Deselect All: unticks every new show the search shows (all of them with no search).
    func deselectAllShown() {
        guard let matches else { return }
        selection?.deselectAll(matches)
    }

    private func setSelection(_ newSelection: OPMLImportSelection?) {
        selection = newSelection
        searchText = ""
        refreshMatches()
    }

    private func refreshMatches() {
        matches = selection?.matches(searchText)
    }

    /// At the preview: drops the file without following anything. While following: stops before
    /// the next feed; feeds already followed stay followed.
    func cancel() {
        if isFollowing {
            run?.cancel()
        } else {
            reset()
        }
    }

    func startFollowing() {
        guard run == nil else { return }
        run = Task { [weak self] in
            await self?.followSelected()
            self?.run = nil
        }
    }

    func followSelected() async {
        guard case .preview(let preview) = phase else { return }
        let ticked = preview.toFollow.filter { selected.contains($0.id) }
        guard !ticked.isEmpty else {
            // "Add lists": every show in the lists that are on is already followed.
            guard primaryButton(for: preview).isEnabled else { return }
            let result = OPMLImportResult()
            phase = .finished(result)
            await saveFileExtras(preview: preview, result: result)
            // "Add collection": nothing new to follow, so a saved collection settles it.
            settleCollection(result, savedList: extrasLine != nil)
            return
        }
        // Follow counts every ticked show, shown or hidden by a search; the search goes before following starts.
        searchText = ""
        phase = .following(done: 0, total: ticked.count)
        let result = await OPMLImportRunner.follow(
            preview,
            selected: selected,
            progress: { done, total in self.phase = .following(done: done, total: total) }
        ) { candidate in
            guard let feedURL = candidate.feed?.url else { throw FollowedSourceError.invalidURL }
            try await self.follow(feedURL)
        }
        phase = .finished(result)
        if !result.followed.isEmpty {
            onFollowed?(result.followed.compactMap { $0.feed?.url })
            didFollow()
        }
        await saveFileExtras(preview: preview, result: result)
        // Shows were ticked: only a followed one settles the collection. Offline, every follow fails, and a collection
        // saved with only shows already followed must not take the failed ones off Following (Design, device conditions).
        settleCollection(result, savedList: false)
    }

    /// A waiting collection leaves Following when a show ended up followed or the collection was saved (Design 2e). A
    /// swipe down while following stops before the next feed and still lands here, for the shows it followed.
    private func settleCollection(_ result: OPMLImportResult, savedList: Bool) {
        guard let key = origin.aiListKey else { return }
        onCollectionSettled?(key, !result.followed.isEmpty, savedList)
    }

    /// Lists, includes and rules are saved after the follows, for the shows that ended up followed, so a list never names a
    /// show the listener doesn't follow.
    private func saveFileExtras(preview: OPMLImportPreview, result: OPMLImportResult) async {
        guard let saveExtras, !preview.lists.isEmpty || !preview.includes.isEmpty || !preview.rules.isEmpty else { return }
        let target = includeTarget(for: preview)
        extrasLine = await saveExtras(OPMLImportExtras(
            preview: preview, result: result, listsOn: listsOn, includesOn: target == nil ? [] : includesOn))
    }

    static func message(for error: Error, origin: Origin = .file) -> String {
        switch (error as? OPMLError, origin) {
        case (.tooLarge, .assistant), (.tooLarge, .assistantList):
            return "Your AI's list is more than 4 MB of text, which is more than a podcast list needs. Nothing was imported."
        case (.tooManyOutlines, .assistant), (.tooManyOutlines, .assistantList):
            return "Your AI's list has more than 5,000 lines. Nothing was imported."
        case (.tooLarge, .shortcut):
            return "The Shortcut passed in more than 4 MB of text, which is more than a podcast list needs. Nothing was imported."
        case (.tooManyOutlines, .shortcut):
            return "The Shortcut passed in more than 5,000 lines. Nothing was imported."
        case (.tooLarge, _):
            return "This file is larger than 4 MB, which is more than a subscription list needs. Nothing was imported."
        case (.tooManyOutlines, _):
            return "This file lists more than 5,000 entries. Nothing was imported."
        case (.tooDeep, _):
            return "This file's folders are nested too deeply to read. Nothing was imported."
        case (.notOPML, _):
            return "This isn't an OPML file. In your other app, export your subscriptions as OPML, then choose that file."
        case (.malformed, _):
            return "This OPML file is damaged or cut off, so nothing was imported. Try exporting it again."
        case (nil, _):
            return ListenerErrorText.line(prefix: "The file couldn't be read.", error: error)
        }
    }
}

struct OPMLImportScreen: View {
    /// A fresh import each time the screen opens, so an old preview never reappears.
    @StateObject private var importer: OPMLImportModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isChoosingFile = false
    @State private var didOpenFilePicker = false
    /// Following's Follow sheet opens this screen from "Import from another app" (#3205): the file picker
    /// opens at once instead of waiting for a second tap.
    private let opensFilePickerOnAppear: Bool
    /// What Done does instead of popping this screen: a Shortcut's import closes the whole drawer (#4290), and an
    /// import from Following's Follow sheet closes that sheet (#5052). Cancel and the back button still pop.
    private let onDone: (() -> Void)?
    /// The drawer's own import ends on something to play (#6005): the result's pinned button plays the newest episode of
    /// the first followed show, as the list shows them, and answers whether it started. Nil for a Shortcut's import,
    /// Your AI's and Following's: their results end on Done alone.
    private let playNewest: (@MainActor ([SourceCandidate]) async -> Bool)?
    @State private var playNewestState: ImportPlayNewestState = .ready

    init(
        importer: @autoclosure @escaping () -> OPMLImportModel, opensFilePickerOnAppear: Bool = false,
        onDone: (() -> Void)? = nil, playNewest: (@MainActor ([SourceCandidate]) async -> Bool)? = nil
    ) {
        _importer = StateObject(wrappedValue: importer())
        self.opensFilePickerOnAppear = opensFilePickerOnAppear
        self.onDone = onDone
        self.playNewest = playNewest
    }

    /// Whether this result ends on the play button: an import from the drawer's own row that followed something.
    private func endsOnPlay(_ result: OPMLImportResult) -> Bool {
        playNewest != nil && importer.origin.aiListKey == nil && !result.followed.isEmpty
    }

    var body: some View {
        List { content }
            .listStyle(.insetGrouped)
            .modifier(ImportSearchField(isOn: showsSearchField, text: $importer.searchText))
            .scrollDismissesKeyboard(.immediately)
            .scrollContentBackground(.hidden)
            .background(AppColors.bone)
            .safeAreaInset(edge: .bottom) { actions }
            .navigationTitle(Self.title(for: importer.origin))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(importer.isFollowing)
            .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: OPMLImportModel.contentTypes) { result in
                switch result {
                case .success(let url): importer.load(fileAt: url)
                case .failure(let error): importer.showFailure(error)
                }
            }
            // A container, so the identifier doesn't replace the Cancel and Stop buttons' in the inset (#3818).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("opml.import.screen")
            .task {
                // Once, after the push settles: a picker raised mid-transition can be dropped.
                guard opensFilePickerOnAppear, !didOpenFilePicker else { return }
                didOpenFilePicker = true
                try? await Task.sleep(for: .milliseconds(450))
                if case .choosing = importer.phase { isChoosingFile = true }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch importer.phase {
        case .choosing:
            Section {
                Text("In your other podcast or RSS app, export your subscriptions as an OPML file. Then choose that file here. You'll see the list before anything is followed.")
                Text("Following adds new episodes to Following only. Nothing is added to your Library or downloaded.")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
            }
        case .preview(let preview):
            previewSections(preview)
        case .following(let done, let total):
            Section {
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Following \(min(done + 1, total)) of \(total)")
                }
                .accessibilityIdentifier("opml.import.progress")
            }
        case .finished(let result):
            resultSections(result)
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("opml.import.error")
            }
        }
    }

    /// The search field shows only in the preview, above 10 new shows (#4920).
    private var showsSearchField: Bool {
        guard case .preview = importer.phase else { return false }
        return importer.selection?.showsSearch == true
    }

    private var isSearching: Bool { importer.matches?.isSearching == true }

    @ViewBuilder
    private func previewSections(_ preview: OPMLImportPreview) -> some View {
        let source = importer.origin.wordsSource
        if let selection = importer.selection, let matches = importer.matches {
            // A collection from the listener's AI names it first, with no switch: making it is the point (#5474).
            if importer.origin.aiListKey != nil, !matches.isSearching, let planned = preview.lists.first {
                let row = OPMLImportPreviewWords.collectionRow(planned, existing: importer.existingLists())
                Section {
                    HStack(spacing: 12) {
                        CollectionTile()
                        feedLabel(row.title, detail: row.detail)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel)
                    .accessibilityIdentifier("opml.import.aiCollection")
                }
            }
            newSection(preview, selection: selection, matches: matches)
            if !matches.alreadyFollowed.isEmpty {
                Section {
                    ForEach(matches.alreadyFollowed) { row in
                        feedLabel(OPMLImportPreviewWords.title(row.feed.title, feedURL: row.feed.feedURL), detail: nil)
                    }
                } header: {
                    countHeader("Already followed", matches.alreadyFollowed.count, of: matches.isSearching ? selection.alreadyFollowed.count : nil)
                } footer: {
                    Text("These stay as they are, including any you've muted.")
                }
            }
            if !matches.repeated.isEmpty {
                Section {
                    ForEach(matches.repeated) { row in
                        feedLabel(OPMLImportPreviewWords.title(row.feed.title, feedURL: row.feed.feedURL), detail: nil)
                    }
                } header: {
                    countHeader(importer.origin.isLinkList ? "Repeated in the list" : "Repeated in the file", matches.repeated.count,
                                of: matches.isSearching ? selection.repeated.count : nil)
                } footer: {
                    Text("Each feed is followed once.")
                }
            }
            // The search is for shows to follow: sections with nothing to tick are hidden while one is typed.
            if !matches.isSearching {
                fileExtrasSections(preview)
            }
            if !matches.isSearching, let unusable = OPMLImportPreviewWords.unusableSection(preview, source: source) {
                Section {
                    if unusable.names.isEmpty {
                        Text(unusable.note)
                    } else {
                        ForEach(Array(unusable.names.enumerated()), id: \.offset) { _, name in
                            feedLabel(name, detail: nil)
                        }
                        if let more = unusable.more {
                            Text(more).foregroundStyle(AppColors.secondaryText)
                        }
                    }
                } header: {
                    Text(unusable.header)
                } footer: {
                    if !unusable.names.isEmpty {
                        Text(unusable.note)
                    }
                }
            }
        } else {
            // Not reachable: the preview and its selection are set together. Drawn as an empty preview.
            Section {
                Text(OPMLImportPreviewWords.emptyNewLine(preview, source: source)
                     ?? (importer.origin.isLinkList ? "Nothing new to follow in this list." : "Nothing new to follow in this file."))
            } header: {
                countHeader("New", 0)
            }
        }
    }

    /// The file's lists, the lists it includes by web address and its rules (#4046 PR 5, 8, 13).
    @ViewBuilder
    private func fileExtrasSections(_ preview: OPMLImportPreview) -> some View {
        // A collection from the listener's AI is named in the first row instead, with no switch (#5474).
        if !preview.lists.isEmpty, importer.origin.aiListKey == nil {
            Section {
                ForEach(preview.lists) { list in
                    Toggle(isOn: Binding(get: { importer.listsOn.contains(list.id) }, set: { importer.setListOn(list.id, $0) })) {
                        feedLabel(OPMLImportListWords.row(list), detail: OPMLImportListWords.mergeLine(list, existing: importer.existingLists()))
                    }
                    .tint(AppColors.evergreen)
                    .accessibilityIdentifier("opml.import.list.\(list.name)")
                }
            } header: {
                Text(OPMLImportListWords.sectionTitle)
            } footer: {
                Text(OPMLImportListWords.footer)
            }
        }
        if importer.includeTarget(for: preview) != nil {
            Section {
                ForEach(preview.includes) { include in
                    Toggle(isOn: Binding(get: { importer.includesOn.contains(include.id) }, set: { importer.setIncludeOn(include.id, $0) })) {
                        feedLabel(include.rowText, detail: ListLinkWords.host(include.url))
                    }
                    .tint(AppColors.evergreen)
                    .accessibilityIdentifier("opml.import.include.\(include.title)")
                }
            } header: {
                Text(OPMLImportListWords.includesTitle)
            }
        }
        if let rulesLine = preview.rulesLine {
            Section {
                Label(rulesLine, systemImage: "line.3.horizontal.decrease")
                    .accessibilityIdentifier("opml.import.rules")
            }
        }
    }

    @ViewBuilder
    private func newSection(_ preview: OPMLImportPreview, selection: OPMLImportSelection, matches: OPMLImportSelection.Matches) -> some View {
        let source = importer.origin.wordsSource
        let hidden = selection.hiddenTickedCount(matches)
        Section {
            if let line = OPMLImportPreviewWords.emptyNewLine(preview, source: source) {
                Text(line)
            } else if matches.new.isEmpty {
                Text("No new shows match.")
                    .foregroundStyle(AppColors.secondaryText)
                    .accessibilityIdentifier("opml.import.noMatch")
            }
            ForEach(matches.new) { candidate in
                let row = OPMLImportPreviewWords.row(candidate, source: source)
                Toggle(isOn: Binding(
                    get: { importer.isSelected(candidate) },
                    set: { importer.setSelected(candidate, $0) }
                )) {
                    feedLabel(row.title, detail: row.detail)
                }
                .tint(AppColors.evergreen)
                .accessibilityLabel(row.accessibilityLabel)
                // Keyed by the parsed title, as before #4858, so journey steps that tap a row keep working.
                .accessibilityIdentifier("opml.import.toggle.\(candidate.title)")
            }
        } header: {
            newHeader(selection: selection, matches: matches)
        } footer: {
            // During a search the footer counts hidden ticks; otherwise a Shortcut list with nameless rows says how to fix it (#4858).
            if hidden > 0 {
                Text(hidden == 1 ? "1 selected show is hidden by this search." : "\(hidden) selected shows are hidden by this search.")
                    .accessibilityIdentifier("opml.import.hiddenSelected")
            } else if !matches.isSearching, let footer = OPMLImportPreviewWords.newFooter(preview, source: source) {
                Text(footer)
            }
        }
    }

    /// "New (N)", or "New (12 of 97)" during a search, with Select All and Deselect All when New has 2 or more rows.
    /// At accessibility text sizes the buttons go on their own line under the title.
    @ViewBuilder
    private func newHeader(selection: OPMLImportSelection, matches: OPMLImportSelection.Matches) -> some View {
        let title = countHeader("New", matches.new.count, of: matches.isSearching ? selection.newRows.count : nil)
        if selection.showsBulkButtons {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    title
                    bulkButtons(selection: selection, matches: matches)
                }
            } else {
                HStack(spacing: 12) {
                    title
                    Spacer(minLength: 8)
                    bulkButtons(selection: selection, matches: matches)
                }
            }
        } else {
            title
        }
    }

    private func bulkButtons(selection: OPMLImportSelection, matches: OPMLImportSelection.Matches) -> some View {
        let shown = matches.new.count
        let selectLabel = matches.isSearching
            ? "Select the \(shown) shown \(shown == 1 ? "show" : "shows")"
            : "Select all \(shown) new \(shown == 1 ? "show" : "shows")"
        let deselectLabel = matches.isSearching
            ? "Deselect the \(shown) shown \(shown == 1 ? "show" : "shows")"
            : "Deselect all \(shown) new \(shown == 1 ? "show" : "shows")"
        return HStack(spacing: 16) {
            headerButton("Select All", id: "opml.import.selectAll", label: selectLabel, isEnabled: selection.canSelectAll(matches)) {
                importer.selectAllShown()
            }
            headerButton("Deselect All", id: "opml.import.deselectAll", label: deselectLabel, isEnabled: selection.canDeselectAll(matches)) {
                importer.deselectAllShown()
            }
        }
    }

    private func headerButton(_ title: String, id: String, label: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            let count = importer.selected.count
            let words = count == 0 ? "No shows selected" : (count == 1 ? "1 show selected" : "\(count) shows selected")
            AccessibilityNotification.Announcement(words).post()
        } label: {
            Text(title)
                .font(.subheadline)
                .textCase(nil)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(AppColors.evergreen)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func resultSections(_ result: OPMLImportResult) -> some View {
        if importer.origin.aiListKey != nil {
            aiCollectionResult(result)
        } else if let line = importer.extrasLine {
            Section {
                Label(line, systemImage: "list.bullet")
                    .accessibilityIdentifier("opml.import.listsResult")
            }
        }
        Section {
            if result.followed.isEmpty {
                Text("No feeds were followed.")
            }
            ForEach(Self.sortedCandidates(result.followed)) { candidate in
                if endsOnPlay(result) {
                    // With the play button under them, followed rows carry their artwork, the check trailing (#6005).
                    HStack(spacing: 12) {
                        ArtworkThumbnail(url: candidate.artworkURL.flatMap(URL.init(string:)))
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                        Text(OPMLImportPreviewWords.title(candidate.title, feedURL: candidate.feed?.url)).lineLimit(2)
                        Spacer(minLength: 8)
                        Image(systemName: "checkmark")
                            .foregroundStyle(AppColors.evergreen)
                            .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue("Followed")
                } else {
                    Label(OPMLImportPreviewWords.title(candidate.title, feedURL: candidate.feed?.url), systemImage: "checkmark")
                }
            }
        } header: {
            countHeader("Followed", result.followed.count)
        } footer: {
            if !result.followed.isEmpty {
                Text("New episodes show up in Following. Nothing downloads until you choose it.")
            }
        }
        if !result.failed.isEmpty {
            Section {
                ForEach(OPMLImportOrder.sorted(result.failed, title: \.candidate.title, feedURL: { $0.candidate.feed?.url }), id: \.candidate.id) { failure in
                    feedLabel(OPMLImportPreviewWords.title(failure.candidate.title, feedURL: failure.candidate.feed?.url), detail: failure.reason)
                }
            } header: {
                countHeader("Couldn't follow", result.failed.count)
            }
            .accessibilityIdentifier("opml.import.failures")
        }
        if !result.notTried.isEmpty {
            Section {
                ForEach(Self.sortedCandidates(result.notTried)) { candidate in
                    feedLabel(OPMLImportPreviewWords.title(candidate.title, feedURL: candidate.feed?.url), detail: nil)
                }
            } header: {
                countHeader("Stopped before", result.notTried.count)
            }
        }
    }

    /// The result for a collection from the listener's AI (#5474, Design 2026-12-03 "Result"): a check, what was
    /// followed, and the collection's row, which opens it on Following.
    @ViewBuilder
    private func aiCollectionResult(_ result: OPMLImportResult) -> some View {
        let saved = importer.savedCollection
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(AppColors.evergreen)
                    .accessibilityHidden(true)
                Text(AIBriefJob.resultTitle(followed: result.followed.count, savedCollection: importer.extrasLine != nil))
                    .font(.system(.title2, design: .serif).weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("opml.import.aiResultTitle")
            }
            .padding(.vertical, 8)
            if let saved {
                Button {
                    importer.onShowCollection?(saved.id)
                } label: {
                    HStack(spacing: 12) {
                        CollectionTile()
                        feedLabel(saved.name, detail: AIBriefJob.collectionDetail(showCount: saved.members.count))
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(importer.onShowCollection == nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(saved.name), \(AIBriefJob.collectionDetail(showCount: saved.members.count))")
                .accessibilityHint("Opens the collection on Following.")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("opml.import.aiCollectionResult")
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 8) {
            switch importer.phase {
            case .choosing, .failed:
                primaryButton(importer.phase == .choosing ? "Choose OPML file" : "Choose another file", id: "opml.import.choose") {
                    isChoosingFile = true
                }
            case .preview(let preview):
                let button = importer.primaryButton(for: preview)
                primaryButton(button.title, id: "opml.import.follow") {
                    importer.startFollowing()
                }
                .disabled(!button.isEnabled)
                // While a search is typed, the field's own Cancel sits at the top; this one would drop the whole import.
                if !isSearching {
                    Button {
                        // A list of links has no file to go back to choosing: Cancel leaves the import as it is, so whoever
                        // hears it close can still read what it offered (#4683).
                        if importer.origin.isLinkList { dismiss() } else { importer.cancel() }
                    } label: { Text("Cancel").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                        .accessibilityIdentifier("opml.import.cancel")
                }
            case .following:
                Button { importer.cancel() } label: { Text("Stop").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityIdentifier("opml.import.stop")
            case .finished(let result):
                if endsOnPlay(result), let playNewest, let first = ImportEnding.firstShow(followed: result.followed) {
                    playNewestButton(first: first, followed: result.followed, play: playNewest)
                    Button { if let onDone { onDone() } else { dismiss() } } label: {
                        Text("Done").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("opml.import.done")
                } else {
                    primaryButton("Done", id: "opml.import.done") { if let onDone { onDone() } else { dismiss() } }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// "▶ 99% Invisible, newest" with the show's artwork (#6005). It closes the drawer and plays that show's newest
    /// episode through the followed path, replacing whatever plays, as any ▶ does. With nothing to play after one
    /// refresh it rests disabled: "Nothing to play yet".
    private func playNewestButton(
        first: SourceCandidate, followed: [SourceCandidate], play: @escaping @MainActor ([SourceCandidate]) async -> Bool
    ) -> some View {
        let name = OPMLImportPreviewWords.title(first.title, feedURL: first.feed?.url)
        return Button {
            guard playNewestState == .ready else { return }
            playNewestState = .starting
            Task { @MainActor in
                playNewestState = await play(followed) ? .ready : .nothingToPlay
            }
        } label: {
            HStack(spacing: 10) {
                ArtworkThumbnail(url: first.artworkURL.flatMap(URL.init(string:)))
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                switch playNewestState {
                case .starting:
                    ProgressView().tint(AppColors.onEvergreen)
                    Text(name).lineLimit(1)
                case .nothingToPlay:
                    Text(ImportPlayNewestState.nothingToPlayLine)
                case .ready:
                    Label("\(name), newest", systemImage: "play.fill").labelStyle(.titleAndIcon).lineLimit(1)
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .disabled(playNewestState != .ready)
        .accessibilityLabel(playNewestState == .nothingToPlay ? ImportPlayNewestState.nothingToPlayLine : "Play the newest from \(name)")
        .accessibilityIdentifier("opml.import.playNewest")
    }

    static func title(for origin: OPMLImportModel.Origin) -> String {
        switch origin {
        case .file: return "Import from another app"
        case .shortcut: return "Import from Apple Podcasts"
        case .assistant: return AIFollowSuggestionsRow.title
        case .assistantList(_, let name): return name
        }
    }

    private func primaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }
        .filledActionButton()
        .accessibilityIdentifier(id)
    }

    /// "New (3)", or "New (2 of 97)" while a search hides some.
    private func countHeader(_ title: String, _ count: Int, of total: Int? = nil) -> Text {
        if let total { return Text("\(title) (\(count) of \(total))") }
        return Text("\(title) (\(count))")
    }

    /// The result lists use the preview's A to Z order (#4920).
    static func sortedCandidates(_ candidates: [SourceCandidate]) -> [SourceCandidate] {
        OPMLImportOrder.sorted(candidates, title: \.title, feedURL: { $0.feed?.url })
    }

    private func feedLabel(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).lineLimit(2)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(AppColors.secondaryText).lineLimit(2)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
    }
}

/// The collection tile a Following collection shows (a soft-green rounded square with `square.stack`), for the
/// preview's and the result's collection rows (#5474).
struct CollectionTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(AppColors.softGreen)
            .frame(width: 40, height: 40)
            .overlay {
                Image(systemName: "square.stack")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppColors.evergreen)
            }
            .accessibilityHidden(true)
    }
}

/// #4920: the preview's "Search shows" field, applied only when the list is long enough to need it, so `.fileImporter`,
/// `.task` and the bottom bar stay outside the condition.
private struct ImportSearchField: ViewModifier {
    let isOn: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isOn {
            content
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search shows")
        } else {
            content
        }
    }
}

/// What an OPML import brings beyond follows (#4046 PR 5, 8, 13), handed to whoever saves it.
struct OPMLImportExtras: Sendable {
    var preview: OPMLImportPreview
    var result: OPMLImportResult
    var listsOn: Set<String>
    var includesOn: Set<String>
}

/// The import result's play button (#6005).
enum ImportPlayNewestState: Equatable {
    case ready
    case starting
    case nothingToPlay

    static let nothingToPlayLine = "Nothing to play yet"
}
