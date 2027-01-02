import Foundation
import SessionKit
import SessionKitPersistence
#if canImport(UIKit)
import UIKit
#endif

/// Margin Output (#161, #171, #492): writes each Margin as a Markdown note into every destination the listener set up.
///
/// A destination is a named folder plus what goes into it (`MarginOutputDestination`, kept in a JSON file in
/// Application Support). A pass runs when the app becomes active and then once a minute, a few seconds after a Margin
/// or its transcript is saved, and once more under a background task when the app leaves the foreground, so a Margin
/// recorded just before switching apps still arrives. Passes never overlap; one asked for during a pass runs right
/// after it. The writer only rewrites its own unedited files, so repeated passes are safe.
///
/// Each destination is planned, built and written on its own (`MarginNotePassPlanner` is per destination, because its
/// scope and its folder differ), so one that has lost access to its folder is marked "Needs folder access" while the
/// others keep delivering. A pass rebuilds only the notes whose sessions changed, and does nothing when none did; every
/// 30 minutes, on the first pass and when the folder or the destination's choices change it rebuilds all of them (#1192).
@MainActor
final class MarginOutputCoordinator: ObservableObject {
    /// One destination as Settings shows it.
    struct Row: Identifiable, Equatable {
        var destination: MarginOutputDestination
        /// The folder's own name, which can differ from what the listener calls the destination.
        var folderName: String
        var status: MarginOutputStatus
        /// The folder can't be reached; delivery to it waits for the listener to reselect it.
        var needsAccess: Bool
        var id: String { destination.id }
    }

    /// How the coordinator makes and reads bookmarks; tests swap it to simulate a folder that was revoked.
    struct FolderAccess: Sendable {
        var makeBookmark: @Sendable (URL) throws -> Data
        var resolve: @Sendable (Data) throws -> (url: URL, refreshedBookmark: Data?)
        var folderName: @Sendable (Data) -> String?
        var isReachable: @Sendable (URL) -> Bool
        /// The folder's path as the bookmark stored it, without resolving it, so a folder the app has lost access to can
        /// still be recognised when it is picked again (#5641).
        var folderPath: @Sendable (Data) -> String? = { SavedFolderSetting.folderPath(inBookmark: $0) }

        static let live = FolderAccess(
            makeBookmark: { try SavedFolderSetting.makeBookmark(for: $0) },
            resolve: { try SavedFolderSetting.resolve(bookmark: $0) },
            folderName: { SavedFolderSetting.folderName(inBookmark: $0) },
            isReachable: { url in
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            folderPath: { SavedFolderSetting.folderPath(inBookmark: $0) }
        )
    }

    static let quickPassDelay: Duration = .seconds(2)
    static let loopInterval: Duration = .seconds(60)

    /// The destinations in the order the listener sees them.
    @Published private(set) var destinations: [MarginOutputDestination] = []
    /// What the last pass, test or change said about each destination, by id.
    @Published private(set) var statuses: [String: MarginOutputStatus] = [:]
    /// How many times each destination's status was written; see `writeStatus`.
    private var statusStamps: [String: Int] = [:]
    /// Destinations whose folder can't be reached.
    @Published private(set) var accessLost: Set<String> = []
    /// Something that isn't about one destination: the saved list couldn't be read or written.
    @Published private(set) var notice: MarginOutputStatus?
    /// Which spoken notes were saved to which folders (#3661).
    let spokenNotes = SpokenNoteFolderLedger()
    /// Folders set up through "Grow your notes" (#6004), kept in their own file so an older build never sees them.
    @Published private(set) var grownDestinations: [GrownNotesDestination] = []
    /// Settings' Choose Notes Folder / Add Destination asks for the "Grow your notes" screens; the Settings sheet's
    /// presenter watches this and opens them (Settings' Form must not present a sheet itself, #5610).
    @Published private(set) var growNotesRequest = 0
    /// "Rename N Notes" results (#5551), by grown folder, shown until the listener leaves its page.
    @Published private(set) var olderNotesResults: [String: OlderNotesRenameResult] = [:]
    /// Grown folders renaming their older notes now.
    @Published private(set) var olderNotesRenaming: Set<String> = []

    var rows: [Row] {
        destinations.map { destination in
            Row(
                destination: destination,
                folderName: folderNames[destination.id] ?? folders.folderName(destination.bookmark) ?? "Folder",
                status: statuses[destination.id] ?? Self.defaultStatus(for: destination),
                needsAccess: accessLost.contains(destination.id)
            )
        }
    }

    /// The folders Margins go out to, as Settings' top card lists them (#5550): the old destinations, then the folders set
    /// up through "Grow your notes" (#6004). Each shows by its folder's own name, with the listener's name for it as the
    /// location line when the two differ. Zotero and Readwise are the card's to add after these.
    var outgoingFolders: [SettingsNotesFlow.Folder] {
        rows.map { Self.cardFolder(folderName: $0.folderName, destinationName: $0.destination.name) }
            + grownRows.map { Self.cardFolder(folderName: $0.folderName, destinationName: $0.destination.name) }
    }

    private static func cardFolder(folderName: String, destinationName: String) -> SettingsNotesFlow.Folder {
        SettingsNotesFlow.Folder(name: folderName, location: destinationName == folderName ? nil : destinationName)
    }

    /// Whether a delivering destination's last attempt failed (#5550). Since #5553 Settings has no "Retry Delivery" row; the
    /// failing folder's row says why and its page leads with Try Again. Kept for the rule's tests.
    var offersRetry: Bool {
        MarginNoteDelivery.offersRetry(rows.map { .init(isDelivering: $0.destination.isEnabled, lastFailed: $0.status.isFailure) })
            || grownRows.contains { $0.destination.isEnabled && $0.status.isFailure }
    }

    /// Cheap: the Library is open.
    private let store: @MainActor () -> SQLiteSessionStore?
    /// Skips a pass while a Margin is being recorded; the save at the end of the recording asks for one.
    private let isRecording: @MainActor () -> Bool
    private let recordGather: @MainActor (_ ms: Int, _ sessions: Int, _ notes: Int) -> Void
    let journalURL: () throws -> URL
    private let destinationStore: MarginOutputDestinationStore
    private let folders: FolderAccess
    /// False when the saved list exists but couldn't be read: it is left alone rather than replaced by a guess.
    private var canSave = true

    private var loop: Task<Void, Never>?
    private var quickPass: Task<Void, Never>?
    private var isDelivering = false
    private var passRequestedDuringPass = false
    private var writer: AutomaticMarginWriter?
    /// One writer for spoken notes, so two saves at once take turns instead of both reading the same journal (#3661).
    var spokenNoteWriter: SpokenNoteFolderWriter?
    /// What each destination's last finished pass left to do next time (#1192).
    private var planners: [String: MarginNotePassPlanner] = [:]
    private var folderNames: [String: String] = [:]
    /// For linked notes (#4727): the listener's own notes in the folder and the people found, from the last full pass.
    /// Listing a big vault and naming people over every Margin are done on full passes only.
    private var linkCaches: [String: (index: VaultNoteIndex, people: VaultPeople?)] = [:]
    // Grown notes (#6004): their own store, journal, writer and planners. Old destinations never touch these.
    private let grownStore: GrownNotesDestinationStore
    private let grownJournalURL: () throws -> URL
    /// False until the grown folders are loaded (off the main thread, just after launch), and for good if they can't be
    /// read: nothing saves over a file this build hasn't read. Tests wait on it: a count of grown folders is already
    /// right before the load ends when there are none (#6685).
    private(set) var canSaveGrown = false
    /// Every read and write of `GrownNotesDestinations.json` runs here, in order, off the main thread.
    private let grownFileQueue = DispatchQueue(label: "com.spokenmargins.grown-notes-destinations")
    private var grownWriter: GrownNotesWriter?
    /// Vault tags on Margins (#6062): the listener's picks, and each vault's tags and note names. Beside the grown
    /// folders' file, so a test's coordinator never touches the listener's.
    lazy var vaultTagsStore = MarginVaultTagsStore(fileURL: besideGrownFile("MarginVaultTags.json", suffix: "vault-tags.json"))
    lazy var vaultVocabularyStore = VaultVocabularyStore(
        fileURL: besideGrownFile("VaultVocabulary.json", suffix: "vault-vocabulary.json"))
    private var grownPlanners: [String: MarginNotePassPlanner] = [:]
    /// Folders whose next pass may make the notes folder again ("Try Again" after it went missing).
    private var grownRecreate: Set<String> = []
    /// Folders whose last pass found the notes folder missing.
    private var grownFolderMissing: Set<String> = []

    /// `databaseURLOverride` is a test database: the destinations and the journal then live beside it, and there is no
    /// single folder from the earlier builds to migrate, so a test never touches the real settings.
    init(
        store: @escaping @MainActor () -> SQLiteSessionStore?,
        isRecording: @escaping @MainActor () -> Bool,
        recordGather: @escaping @MainActor (_ ms: Int, _ sessions: Int, _ notes: Int) -> Void = { _, _, _ in },
        databaseURLOverride: URL? = nil,
        destinationStore: MarginOutputDestinationStore? = nil,
        legacy: (() -> MarginOutputMigration.LegacySettings)? = nil,
        folders: FolderAccess = .live,
        journalURL: (() throws -> URL)? = nil
    ) {
        self.store = store
        self.isRecording = isRecording
        self.recordGather = recordGather
        self.folders = folders
        if let databaseURLOverride {
            self.journalURL = journalURL ?? { databaseURLOverride.appendingPathExtension("margin-output-journal.json") }
            self.destinationStore = destinationStore ?? MarginOutputDestinationStore(fileURL: databaseURLOverride.appendingPathExtension("margin-output.json"))
            grownStore = GrownNotesDestinationStore(fileURL: databaseURLOverride.appendingPathExtension("grown-notes.json"))
            grownJournalURL = { databaseURLOverride.appendingPathExtension("grown-notes-journal.json") }
        } else {
            // A test's own store keeps the grown folders beside it, never in the real settings.
            grownStore = GrownNotesDestinationStore(
                fileURL: destinationStore.map { $0.fileURL.appendingPathExtension("grown-notes.json") }
                    ?? (try? GrownNotesDestinationStore.defaultFileURL())
                    ?? FileManager.default.temporaryDirectory.appendingPathComponent("GrownNotesDestinations.json")
            )
            grownJournalURL = journalURL.map { custom in { try custom().appendingPathExtension("grown-notes.json") } }
                ?? GrownNotesWriter.defaultJournalURL
            self.journalURL = journalURL ?? MarginOutputCoordinator.defaultJournalURL
            self.destinationStore = destinationStore ?? MarginOutputDestinationStore(
                fileURL: (try? MarginOutputDestinationStore.defaultFileURL()) ?? FileManager.default.temporaryDirectory.appendingPathComponent("MarginOutputDestinations.json")
            )
        }
        let legacySettings = legacy ?? (databaseURLOverride == nil
            ? MarginOutputCoordinator.liveLegacySettings
            : { MarginOutputMigration.LegacySettings(bookmark: nil, destinationID: nil, isEnabled: false) })
        do {
            destinations = try MarginOutputMigration.loadOrMigrate(store: self.destinationStore, legacy: legacySettings)
        } catch {
            canSave = false
            notice = MarginOutputStatus.failure("Your Margin Output destinations couldn't be read, so none are shown and none can be changed. Your Margins remain safely in the Library.")
        }
        loadSpokenNoteLedger()
        Task { [weak self] in await self?.loadGrown() }
    }

    nonisolated static func defaultJournalURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/MarginOutputJournal.json")
    }

    /// Today's single notes folder, as the earlier builds kept it in UserDefaults. They stay in place for the previous
    /// build to read. Splitting the notes folder from the export folder (#930) runs first, so an install from before
    /// it still finds its folder.
    nonisolated static func liveLegacySettings() -> MarginOutputMigration.LegacySettings {
        SavedFolderSetting.separateMarginNotesFromSessionExport()
        let defaults = UserDefaults.standard
        return MarginOutputMigration.LegacySettings(
            bookmark: SavedFolderSetting.marginNotes.bookmark(),
            destinationID: defaults.string(forKey: "marginOutputDestinationID"),
            isEnabled: defaults.bool(forKey: "automaticMarginOutputEnabled")
        )
    }

    // MARK: - Delivering

    /// Cheap: some destination is delivering and the Library is open.
    var isEnabled: Bool {
        store() != nil && (destinations.contains { $0.isEnabled } || grownDestinations.contains { $0.isEnabled })
    }

    /// Called when the app becomes active and when delivery is turned on.
    func start() {
        guard isEnabled, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pass()
                do { try await Task.sleep(for: Self.loopInterval) } catch { break }
            }
        }
    }

    /// Called when the last destination stops delivering. A pass already writing finishes its current note set.
    func stop() {
        loop?.cancel(); loop = nil
        quickPass?.cancel(); quickPass = nil
    }

    /// A Margin or its transcript changed: deliver within a few seconds instead of on the next minute.
    /// Repeated calls while one is pending don't push it back.
    func deliverSoon() {
        guard quickPass == nil, isEnabled else { return }
        quickPass = Task { [weak self] in
            do { try await Task.sleep(for: Self.quickPassDelay) } catch { return }
            guard let self else { return }
            self.quickPass = nil
            await self.pass()
        }
    }

    /// Called when the app leaves the foreground: stops the loop, then runs one last pass under a background task
    /// (after any pass already running), so a Margin saved just before is written now, not on the next foreground.
    @discardableResult
    func finishBeforeBackground() -> Task<Void, Never>? {
        stop()
        guard isEnabled else { return nil }
        let backgroundWork = BackgroundWork(name: "Save Margins to Notes Folder")
        return Task { [weak self] in
            defer { backgroundWork.end() }
            guard let self else { return }
            while self.isDelivering {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            await self.pass()
        }
    }

    func pass() async {
        guard isEnabled, !isRecording() else { return }
        guard !isDelivering else { passRequestedDuringPass = true; return }
        isDelivering = true
        defer { isDelivering = false }
        repeat {
            passRequestedDuringPass = false
            await deliverOnce()
        } while passRequestedDuringPass && isEnabled && !isRecording()
    }

    private func deliverOnce() async {
        guard let store = store() else { return }
        var claimedFolders: [String: String] = [:]
        for id in destinations.filter(\.isEnabled).map(\.id) {
            // Re-read each time: the listener can pause or remove a destination while an earlier one is writing.
            guard let destination = destination(id), destination.isEnabled else { continue }
            await deliver(to: destination, store: store, claimedFolders: &claimedFolders)
        }
        // Grown folders after the old ones, in the same pass, sharing the claimed folders (#6004 rule 3). Projects go
        // first, so a filed Margin is in its project's note before the vault's every-Margin note says where it is (#6062).
        for id in grownDestinations.filter(\.isEnabled).sorted(by: { $0.filedOnly && !$1.filedOnly }).map(\.id) {
            guard let destination = grownDestination(id), destination.isEnabled else { continue }
            await deliverGrown(to: destination, store: store, claimedFolders: &claimedFolders)
        }
    }

    private func deliver(to destination: MarginOutputDestination, store: SQLiteSessionStore, claimedFolders: inout [String: String]) async {
        do {
            let folder = try MainThreadOperationLabels.shared.scoped("marginOutputResolveFolder") { try resolveFolder(of: destination) }
            // Resolving can refresh a stale bookmark and save it. Compare against that, or `isCurrent` would see the
            // refresh as the listener repointing the destination and drop this pass's notes.
            guard let destination = self.destination(destination.id) else { return }
            let path = folder.standardizedFileURL.path
            if let owner = claimedFolders[path] {
                // Two destinations writing one folder would take each other's notes for edits.
                setStatus(.failure("\(owner) already delivers to this folder. Pick a different folder here so the two don't overwrite each other."), for: destination.id)
                return
            }
            claimedFolders[path] = destination.name
            let content = destination.content
            // The choices are part of the key, so changing one rebuilds every note instead of waiting for the repair pass.
            let key = [
                destination.id, path, content.scope.rawValue, String(content.includesContext), content.text.rawValue,
                content.shape.rawValue, String(content.itemNotesSince?.timeIntervalSince1970 ?? 0),
                String(content.linksNotes), String(content.createsPersonNotes),
            ].joined(separator: "|")
            // Planning reads every transcript's size and the Margin changes across the Library: off the main actor, which
            // only waits. It ran on main as the app left the foreground, just after a Margin was saved (#2184).
            let planner = planners[destination.id] ?? MarginNotePassPlanner()
            let pass = try await Task.detached(priority: .utility) { try planner.plan(store: store, targetKey: key) }.value
            guard isCurrent(destination) else { return }
            var delivered: (noteIDs: [String], keptEditIDs: Set<String>) = ([], [])
            if pass.scope != .nothing {
                var sessionIds: Set<String>?
                if case .sessions(let changed) = pass.scope { sessionIds = changed }
                // Built on a background task (#161); the main actor only waits.
                // Linked notes (#4727) also need the writer's names and, on a full pass, a fresh list of the folder's notes.
                var link: MarginNoteComposer.LinkInput?
                if content.linksNotes {
                    let cached = linkCaches[destination.id]
                    let fullPass = pass.scope == .everything || cached == nil
                    let state = try await currentWriter().linkState(folder: folder, destinationID: destination.id, scanFolder: fullPass)
                    link = MarginNoteComposer.LinkInput(
                        state: state, index: state.index ?? cached?.index ?? VaultNoteIndex(), people: fullPass ? nil : cached?.people
                    )
                    guard isCurrent(destination) else { return }
                }
                let gathered = try await AutomaticMarginNoteGatherer.gather(store: store, sessionIds: sessionIds, content: content, link: link)
                recordGather(gathered.elapsedMs, gathered.sessionCount, gathered.notes.count)
                // Gathering can take seconds. If the listener paused, removed, repointed or re-scoped this destination
                // meanwhile, these notes were built for choices that no longer hold: write nothing.
                guard isCurrent(destination) else { return }
                let result = try await currentWriter().deliverReportingKeptEdits(gathered.notes, to: folder, destinationID: destination.id)
                // Source, publisher and person notes written beside Margin notes aren't counted as Margins (#4727).
                // A source note skipped because the name is the listener's own note wasn't written, so it isn't counted.
                let countedIDs = gathered.countedIDs.filter { !result.skippedIDs.contains($0) }
                delivered = (countedIDs, result.keptEditIDs.intersection(Set(countedIDs)))
                if let link {
                    linkCaches[destination.id] = (link.index, gathered.people ?? link.people)
                }
            }
            // Removed or paused while it was writing: its planner is not kept, so a later start begins with a full pass.
            guard isCurrent(destination) else { return }
            // Committed in place: a completion noted while this pass was writing stays in the planner for the next one.
            planners[destination.id, default: MarginNotePassPlanner()].commit(pass, noteIDs: delivered.noteIDs, keptEditIDs: delivered.keptEditIDs)
            setStatus(MarginOutputStatus(MarginNoteDelivery.statusLine(
                planners[destination.id]?.folderSummary ?? .init(),
                checkedAt: Date().formatted(date: .omitted, time: .shortened),
                noun: content.shape == .itemOnCompletion ? ("source note", "source notes") : ("Margin", "Margins")
            )), for: destination.id)
        } catch is NeedsFolderAccess {
            // Already marked; the other destinations carry on.
        } catch {
            setStatus(.failure(ListenerErrorText.line(prefix: "Couldn't write notes:", error: error)), for: destination.id)
        }
    }

    /// The destination is still there, still delivering, with the same folder and choices as when the pass began.
    private func isCurrent(_ started: MarginOutputDestination) -> Bool {
        guard let now = destination(started.id) else { return false }
        return now.isEnabled && now.content == started.content && now.bookmark == started.bookmark
    }

    func currentWriter() throws -> AutomaticMarginWriter {
        if let writer { return writer }
        let created = AutomaticMarginWriter(journalURL: try journalURL())
        writer = created
        return created
    }

    // MARK: - The folder behind a destination

    struct NeedsFolderAccess: Error {}

    /// The destination's folder. A stale bookmark that still resolves is refreshed and saved. One that doesn't, or a
    /// folder that is gone, marks only this destination "Needs folder access" and throws `NeedsFolderAccess`.
    func resolveFolder(of destination: MarginOutputDestination) throws -> URL {
        let url: URL
        do {
            let resolved = try folders.resolve(destination.bookmark)
            if let refreshed = resolved.refreshedBookmark { update(destination.id, save: true) { $0.bookmark = refreshed } }
            url = resolved.url
        } catch {
            markNeedsAccess(destination)
            throw NeedsFolderAccess()
        }
        guard folders.isReachable(url) else {
            markNeedsAccess(destination)
            throw NeedsFolderAccess()
        }
        folderNames[destination.id] = url.lastPathComponent
        if accessLost.remove(destination.id) != nil { writeStatus(nil, for: destination.id) }
        return url
    }

    private func markNeedsAccess(_ destination: MarginOutputDestination) {
        accessLost.insert(destination.id)
        // The page's title says "Needs folder access" and names the folder (#5553).
        writeStatus(MarginOutputStatus.failure("Reselect it to keep delivering. Your Margins stay safe in the Library."), for: destination.id)
    }

    // MARK: - What the listener can do

    /// Adds a destination for a folder the listener picked. It starts paused: choosing a folder doesn't write
    /// anything until the listener has sent a test note and chosen to deliver.
    /// A folder that is already a destination's adds nothing: that destination comes back (#5641; the Test Desk saw
    /// "Margins 2" added for the same folder, which would have written every Margin twice). A grown folder's comes back
    /// as nil with `notice` saying where it already goes.
    @discardableResult
    func addDestination(folder url: URL) -> MarginOutputDestination? {
        switch destinationUsing(folder: url) {
        case .old(let existing): return existing
        case .grown(let existing):
            notice = MarginOutputStatus.failure(existing.filedOnly
                ? MarginFilingWords.folderTaken(by: existing.name) // a project gets only filed Margins (#6061)
                : "\(existing.name) already gets your Margins from this folder.")
            return nil
        case nil: return addNewDestination(folder: url)
        }
    }

    private func addNewDestination(folder url: URL) -> MarginOutputDestination? {
        guard canSave else { return nil }
        do {
            let destination = MarginOutputDestination(
                name: MarginOutputDestination.nextName(base: url.lastPathComponent, existing: destinations),
                bookmark: try folders.makeBookmark(url),
                isEnabled: false
            )
            destinations.append(destination)
            guard persist() else {
                destinations.removeLast()
                return nil
            }
            folderNames[destination.id] = url.lastPathComponent
            writeStatus(MarginOutputStatus("Nothing is written until you start delivery."), for: destination.id)
            return destination
        } catch {
            notice = MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error))
            return nil
        }
    }

    /// The destination, old or grown, already writing to a folder (#5641).
    enum FolderUse {
        case old(MarginOutputDestination)
        case grown(GrownNotesDestination)

        var id: String {
            switch self {
            case .old(let destination): destination.id
            case .grown(let destination): destination.id
            }
        }
    }

    /// The destination already using `url` (#5641): an old destination whose bookmark resolves to it, or a grown one whose
    /// picked folder or notes folder is it, the same folders `pickGrownFolder` compares (rule 3). Paths are compared with
    /// symlinks resolved, so `/var` and `/private/var` (the simulator's containers) are one folder. A destination whose
    /// bookmark no longer resolves is compared by the path its bookmark stored (`comparableFolder`).
    func destinationUsing(folder url: URL) -> FolderUse? {
        let picked = Self.comparablePath(url)
        for old in destinations {
            guard let folder = comparableFolder(old.bookmark), Self.comparablePath(folder) == picked else { continue }
            return .old(old)
        }
        for grown in grownDestinations {
            guard let folder = comparableFolder(grown.bookmark) else { continue }
            guard Self.comparablePath(folder) == picked || Self.comparablePath(grown.notesFolder(in: folder)) == picked else { continue }
            return .grown(grown)
        }
        return nil
    }

    /// The folder a destination's bookmark points to, for telling whether a pick is the same folder: resolved, or, when
    /// it no longer resolves (access lost), the path the bookmark stored. Without that, picking such a folder again added
    /// a second destination for it (#5641 rule 5).
    private func comparableFolder(_ bookmark: Data) -> URL? { Self.comparableFolder(bookmark, folders: folders) }

    nonisolated static func comparableFolder(_ bookmark: Data, folders: FolderAccess) -> URL? {
        if let url = try? folders.resolve(bookmark).url { return url }
        return folders.folderPath(bookmark).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// A folder that doesn't exist yet (a grown notes folder before its first note) is resolved through its nearest
    /// existing parent, so it is spelled the same way as one that does.
    nonisolated static func comparablePath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        if path == "/" || path.isEmpty || FileManager.default.fileExists(atPath: path) {
            return standardized.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let parent = comparablePath(standardized.deletingLastPathComponent())
        return (parent == "/" ? "" : parent) + "/" + standardized.lastPathComponent
    }

    /// Points a destination at a folder the listener picked: re-granting access to the same folder, or choosing another.
    /// The id stays, so the writer's journal still recognizes the notes already written.
    func replaceFolder(of id: String, with url: URL) {
        guard canSave, destination(id) != nil else { return }
        do {
            let bookmark = try folders.makeBookmark(url)
            update(id, save: true) { $0.bookmark = bookmark }
            folderNames[id] = url.lastPathComponent
            accessLost.remove(id)
            writeStatus(MarginOutputStatus("Folder set to \(url.lastPathComponent)."), for: id)
            planners[id] = nil
            deliverSoon()
        } catch {
            writeStatus(MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error)), for: id)
        }
    }

    func reportFolderPickFailure(_ error: Error) {
        notice = MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Folder selection failed:", error: error))
    }

    func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id, save: true) { $0.name = trimmed }
    }

    /// Changes what a destination's notes hold. The next pass rewrites the notes this build wrote, not ones the listener edited.
    func setContent(of id: String, scope: MarginOutputDestination.Scope? = nil, includesContext: Bool? = nil, text: MarginOutputDestination.TextChoice? = nil) {
        update(id, save: true) {
            if let scope { $0.scope = scope }
            if let includesContext { $0.includesContext = includesContext }
            if let text { $0.text = text }
        }
        deliverSoon()
    }

    /// Chooses a note for each Margin, or one note per item when it is marked complete (#587). Choosing the second shape
    /// remembers when, so items already finished don't each get a note.
    /// Turns linked notes on or off (#4727), and person notes within them. The pass key holds both, so the next pass
    /// rebuilds every note.
    func setLinks(of id: String, linksNotes: Bool? = nil, createsPersonNotes: Bool? = nil) {
        update(id, save: true) {
            if let linksNotes { $0.linksNotes = linksNotes }
            if let createsPersonNotes { $0.createsPersonNotes = createsPersonNotes }
        }
        linkCaches[id] = nil
        deliverSoon()
    }

    func setShape(of id: String, _ shape: MarginNotesShape) {
        guard let current = destination(id), current.shape != shape else { return }
        update(id, save: true) {
            $0.shape = shape
            $0.itemNotesSince = shape == .itemOnCompletion ? Date() : nil
        }
        deliverSoon()
    }

    /// An item was marked complete (#587). That writes no Margin row, so tell the destinations that write item notes.
    /// Finishing an item by listening isn't reported here; the 30-minute repair pass picks it up.
    func noteCompletion(ofItem itemId: String) {
        var asked = false
        for destination in destinations where destination.isEnabled && destination.shape == .itemOnCompletion {
            planners[destination.id, default: MarginNotePassPlanner()].noteCompletion(ofItem: itemId)
            asked = true
        }
        if asked { deliverSoon() }
    }

    /// Pauses a destination or starts it again. Pausing keeps its folder, choices and journal.
    func setEnabled(_ id: String, _ enabled: Bool) {
        update(id, save: true) { $0.isEnabled = enabled }
        if enabled {
            writeStatus(nil, for: id)
            start()
            deliverSoon()
        } else {
            planners[id] = nil
            writeStatus(MarginOutputStatus("Margins stay in your Library. Nothing new is written here."), for: id)
            if !isEnabled { stop() }
        }
    }

    /// Removes a destination. Files already written stay where they are.
    func remove(_ id: String) {
        guard canSave, destination(id) != nil else { return }
        let before = destinations
        destinations.removeAll { $0.id == id }
        guard persist() else {
            // Still saved on disk, so it must stay on screen: it would come back on the next launch.
            destinations = before
            return
        }
        planners[id] = nil
        writeStatus(nil, for: id)
        folderNames[id] = nil
        accessLost.remove(id)
        if !isEnabled { stop() }
    }

    /// Runs one pass for every destination now (a folder page's Try Again, #5553). A grown folder whose notes folder went missing may
    /// make it again (#6004 rule 6, Try Again).
    func retry() async {
        for id in grownFolderMissing { grownRecreate.insert(id); grownPlanners[id] = nil }
        await pass()
    }

    /// Sends a sample note so the listener can check the folder before turning delivery on.
    func sendTestNote(to id: String) async {
        guard let destination = destination(id) else { return }
        var stamp: Int?
        do {
            let folder = try resolveFolder(of: destination)
            // After resolving, which can itself write a status: only a write after this point is newer than the note.
            stamp = statusStamps[id, default: 0]
            let summary = try await currentWriter().deliver(
                [.init(id: "sample-margin", markdown: "# Spoken Margins test\n\nYour thoughts will arrive here as Markdown, with the source around each one.\n")],
                to: folder, destinationID: destination.id
            )
            let file = "Margin-\(ListeningEdition.digest("sample-margin")).md"
            // A Try Again, a pause or a new folder while the note was writing said something newer: keep that.
            guard statusStamps[id, default: 0] == stamp else { return }
            setStatus(
                summary.keptEdits > 0
                    ? MarginOutputStatus("The test note \(file) is already in this folder and you edited it, so it was left as is.")
                    : MarginOutputStatus("Test note saved. Open \(file) in your notes app."),
                for: id
            )
        } catch is NeedsFolderAccess {
        } catch {
            if let stamp, statusStamps[id, default: 0] != stamp { return }
            setStatus(.failure(ListenerErrorText.message(for: error)), for: id)
        }
    }

    // MARK: - Bookkeeping

    func destination(_ id: String) -> MarginOutputDestination? { destinations.first { $0.id == id } }

    static func defaultStatus(for destination: MarginOutputDestination) -> MarginOutputStatus {
        destination.isEnabled
            ? MarginOutputStatus("The next check is within a minute.")
            : MarginOutputStatus("Nothing is written until you start delivery.")
    }

    private func setStatus(_ status: MarginOutputStatus, for id: String) {
        guard destination(id) != nil else { return }
        writeStatus(status, for: id)
    }

    /// Every write to a destination's status goes through here, so `statusStamps` counts them. An operation that
    /// awaits (the test note) keeps the count from before it waited and drops its result if the count moved: a late
    /// completion must not replace a status something newer wrote (#2137).
    private func writeStatus(_ status: MarginOutputStatus?, for id: String) {
        statusStamps[id, default: 0] += 1
        statuses[id] = status
    }

    /// Changes one destination in place. Nothing happens for an id that was removed meanwhile.
    private func update(_ id: String, save: Bool, _ change: (inout MarginOutputDestination) -> Void) {
        guard canSave, let index = destinations.firstIndex(where: { $0.id == id }) else { return }
        change(&destinations[index])
        if save { persist() }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try destinationStore.save(destinations)
            notice = nil
            return true
        } catch {
            notice = MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't save your Margin Output settings:", error: error))
            return false
        }
    }
}

// MARK: - Grown notes (#6004)

/// "Grow your notes": folders set up from the first-Margin sheet or Settings, written by `GrownNotesWriter` into their own
/// journal. Old destinations (`MarginOutputDestination`) keep their code and their bytes; nothing here touches them except
/// switching one over when the listener picks it again or picks one of the two pictures on its page.
extension MarginOutputCoordinator {
    /// One grown folder as Settings shows it.
    struct GrownRow: Identifiable, Equatable {
        var destination: GrownNotesDestination
        var folderName: String
        var status: MarginOutputStatus
        var needsAccess: Bool
        var folderMissing: Bool
        var id: String { destination.id }
    }

    /// A picked folder, ready for its first note.
    struct GrownPick: Equatable {
        let destinationID: String
        /// This pick made the destination, so a failed first write takes it away again.
        let created: Bool
        /// "It's in <name>": the picked folder, or the vault inside it.
        let name: String
        /// The folder the notes go in, by name ("Spoken Margins").
        let notesFolderName: String
        /// The folder already had notes from this destination (the same folder again, or an older folder switched over).
        let alreadyWriting: Bool

        /// Screen 2's "Already set up" variant (#5641): a folder that was set up before, picked again with no Margin to
        /// place (from Settings, or "Where should this go?" with none). A first Margin's pick keeps "It's in".
        func isAlreadySetUp(connectedFirst: Bool) -> Bool { connectedFirst && !created }
    }

    enum GrownPickOutcome: Equatable {
        case picked(GrownPick)
        case chooseVault([String])
        case failed(String)
    }

    /// Where Screen 2's button goes once the choice is applied.
    struct GrownOpenTarget: Equatable {
        var obsidian: URL?
        var file: URL?
    }

    var grownRows: [GrownRow] {
        grownDestinations.map { destination in
            GrownRow(
                destination: destination,
                folderName: folderNames[destination.id] ?? folders.folderName(destination.bookmark) ?? "Folder",
                status: statuses[destination.id] ?? Self.defaultGrownStatus(for: destination),
                needsAccess: accessLost.contains(destination.id),
                folderMissing: grownFolderMissing.contains(destination.id)
            )
        }
    }

    func grownDestination(_ id: String) -> GrownNotesDestination? { grownDestinations.first { $0.id == id } }

    static func defaultGrownStatus(for destination: GrownNotesDestination) -> MarginOutputStatus {
        destination.isEnabled
            ? MarginOutputStatus("Delivering. The next check is within a minute.")
            : MarginOutputStatus("Paused. Margins stay in your Library and nothing new is written here.")
    }

    /// Settings' Choose Notes Folder / Add Destination: the Settings sheet opens on the "Grow your notes" screens.
    func requestGrowNotes() { growNotesRequest += 1 }

    /// Whether Obsidian is on this phone (needs `obsidian` in LSApplicationQueriesSchemes).
    static var obsidianInstalled: Bool {
        #if canImport(UIKit)
        guard let url = URL(string: "obsidian://") else { return false }
        return UIApplication.shared.canOpenURL(url)
        #else
        return false
        #endif
    }

    // MARK: Screen 1's paper

    /// The item and Margin Screen 1's paper is drawn from: the same values the first note is written from. Read off the
    /// main thread.
    func grownPreview(itemID: String, marginKey: String) async -> (item: GrownItem, margin: GrownMargin)? {
        guard let store = store() else { return nil }
        let items = try? await Task.detached(priority: .userInitiated) {
            try GrownNotesComposer.items(store: store, onlyItemID: itemID)
        }.value
        guard let item = items?.first(where: { $0.id == itemID }), let margin = item.margins.first(where: { $0.key == marginKey }) else { return nil }
        return (item, margin)
    }

    /// How many Margins "Send my N earlier Margins too" would send. Read off the main thread.
    func grownEarlierMarginCount() async -> Int {
        guard let store = store() else { return 0 }
        let items = try? await Task.detached(priority: .utility) { try GrownNotesComposer.items(store: store) }.value
        return items?.reduce(0) { $0 + $1.margins.count } ?? 0
    }

    // MARK: Picking a folder

    /// The listener picked a folder on "Where are your notes?" (or a vault on "Which vault?"). Rules 1 to 3: where the
    /// notes go, whether they link, and the same folder again using its existing destination. A new destination is added
    /// paused; delivery starts once its first note is written (`writeFirstGrownNote`) or the choice screen is left.
    func pickGrownFolder(_ url: URL, route: NotesPlace.Route, chosenVault: String? = nil, marginsSince: Date? = nil) async -> GrownPickOutcome {
        guard canSaveGrown else {
            return .failed("Your notes folders couldn't be read, so none can be added. Your Margins remain safely in the Library.")
        }
        // Listing the picked folder (for `.obsidian` and vaults inside it) stays off the main thread.
        let resolved = await Task.detached(priority: .userInitiated) { () -> NotesPlace.Resolution in
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            return NotesPlace.resolve(picked: url, route: route, chosenVault: chosenVault)
        }.value
        let place: NotesPlace
        switch resolved {
        case .chooseVault(let vaults): return .chooseVault(vaults)
        case .place(let found): place = found
        }
        let probe = GrownNotesDestination(place: place, name: url.lastPathComponent, bookmark: Data())
        let notesFolder = probe.notesFolder(in: url)
        let name = (place.notesSubfolder?.contains("/") == true ? place.vaultName : nil) ?? url.lastPathComponent
        let notesFolderName = place.notesSubfolder.map { _ in NotesPlace.folderName } ?? url.lastPathComponent

        // Rule 3: the folder the notes go in, compared with every grown folder's and every old folder's, including one
        // whose bookmark no longer resolves (#5641 rule 5). Resolving and comparing folders stays off the main thread.
        // The lists can change while it compares (another pick), so it compares again until they held still: a folder
        // added meanwhile is found rather than added twice.
        let access = self.folders
        var match: RepickMatch?
        var compared: [String] = []
        repeat {
            let grownNow = grownDestinations, oldNow = destinations
            compared = grownNow.map(\.id) + oldNow.map(\.id)
            match = await Task.detached(priority: .userInitiated) {
                Self.repickMatch(picked: url, notesFolder: notesFolder, grown: grownNow, old: oldNow, folders: access)
            }.value
        } while compared != grownDestinations.map(\.id) + destinations.map(\.id)
        if let match, grownDestination(match.id) != nil || destination(match.id) != nil {
            // A project's folder takes only the Margins filed in it (#6061); Grow your notes would write every Margin
            // there, so it is refused and left as it was.
            if let project = grownDestination(match.id), project.filedOnly {
                return .failed(MarginFilingWords.folderTaken(by: project.name))
            }
            if let fresh = match.freshBookmark {
                // Saving an older folder's list is a small write on the main thread, as Reselect Folder's is.
                MainThreadOperationLabels.shared.scoped("marginOutputRepickBookmark") {
                    refreshBookmark(match.id, to: fresh, name: url.lastPathComponent)
                }
            }
            let existingName = grownDestination(match.id)?.name ?? destination(match.id)?.name ?? match.notesFolderName
            // An older folder picked again keeps writing where it did, with its own shape and writer. The next screen shows
            // the two pictures, neither ticked; only tapping one switches it over, for later Margins (rule 8).
            return .picked(GrownPick(destinationID: match.id, created: false, name: existingName,
                                     notesFolderName: match.notesFolderName, alreadyWriting: true))
        }
        do {
            var destination = GrownNotesDestination(
                place: place, name: name, bookmark: try folders.makeBookmark(url), marginsSince: marginsSince
            )
            destination.isEnabled = false
            destination.awaitingFirstNote = true
            grownDestinations.append(destination)
            guard persistGrown() else {
                grownDestinations.removeAll { $0.id == destination.id }
                return .failed(notice?.message ?? "Couldn't save your notes folder.")
            }
            folderNames[destination.id] = url.lastPathComponent
            // Rule 10: a reinstall or a lost record. The app's own notes already there are taken as closed, never copied.
            // Only in a "Spoken Margins" folder, which holds the app's notes alone: a folder of the listener's own notes
            // is never read through (rule 4), and the first note must not wait on it.
            if place.notesSubfolder != nil {
                try? await currentGrownWriter().adopt(notesFolder: notesFolder, access: url, destinationID: destination.id)
            }
            return .picked(GrownPick(destinationID: destination.id, created: true, name: name,
                                     notesFolderName: notesFolderName, alreadyWriting: false))
        } catch {
            return .failed(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error))
        }
    }

    /// What rule 3 found for a pick: the destination already using the folder, by the folder its notes go in or the folder
    /// it was picked as, and a fresh bookmark when the pick is the very folder its bookmark holds (#5641 rule 5).
    struct RepickMatch: Sendable {
        let id: String
        let notesFolderName: String
        let freshBookmark: Data?
    }

    nonisolated static func repickMatch(
        picked url: URL, notesFolder: URL, grown: [GrownNotesDestination], old: [MarginOutputDestination], folders: FolderAccess
    ) -> RepickMatch? {
        let pickedPath = comparablePath(url)
        let notesPath = comparablePath(notesFolder)
        func fresh(_ samePicked: Bool) -> Data? { samePicked ? try? folders.makeBookmark(url) : nil }
        for existing in grown {
            // The picked folder itself counts too: an empty folder set up "Another folder" takes notes directly, and once
            // it holds them, the same pick resolves to a "Spoken Margins" folder inside it.
            guard let folder = comparableFolder(existing.bookmark, folders: folders) else { continue }
            let samePicked = comparablePath(folder) == pickedPath
            guard samePicked || comparablePath(existing.notesFolder(in: folder)) == notesPath else { continue }
            return RepickMatch(id: existing.id, notesFolderName: existing.notesFolder(in: folder).lastPathComponent,
                               freshBookmark: fresh(samePicked))
        }
        for old in old {
            guard let folder = comparableFolder(old.bookmark, folders: folders) else { continue }
            let oldPath = comparablePath(folder)
            guard oldPath == notesPath || oldPath == pickedPath else { continue }
            return RepickMatch(id: old.id, notesFolderName: folder.lastPathComponent, freshBookmark: fresh(oldPath == pickedPath))
        }
        return nil
    }

    /// The same folder picked again: its fresh bookmark replaces the stored one, as Reselect Folder's does, which clears
    /// "Needs folder access" (#5641 rule 5). A folder that had lost access starts over as Reselect Folder's does; a
    /// healthy one keeps its pass state.
    private func refreshBookmark(_ id: String, to bookmark: Data, name: String) {
        if grownDestination(id) != nil {
            if grownDestination(id)?.bookmark != bookmark { updateGrown(id, save: true) { $0.bookmark = bookmark } }
            if accessLost.contains(id) { grownPlanners[id] = nil }
        } else {
            if destination(id)?.bookmark != bookmark { update(id, save: true) { $0.bookmark = bookmark } }
            if accessLost.contains(id) { planners[id] = nil }
        }
        folderNames[id] = name
        if accessLost.remove(id) != nil { writeStatus(nil, for: id) }
    }

    /// Asked only after a write failed, so a provider that answers wrongly can't block a folder that works.
    nonisolated static func isWritable(_ folder: URL) -> Bool {
        let granted = folder.startAccessingSecurityScopedResource()
        defer { if granted { folder.stopAccessingSecurityScopedResource() } }
        return FileManager.default.isWritableFile(atPath: folder.path)
    }

    /// "Couldn't write in My Vault: it's read-only. Choose another place."
    static func readOnlyLine(_ name: String) -> String {
        "Couldn't write in \(name): it's read-only. Choose another place."
    }

    /// Switches an older folder over: it keeps writing in the folder it wrote in, and Margins already written stay
    /// where they are (rules 3, 8 and 10).
    private func switchOver(
        _ old: MarginOutputDestination, writingIn folder: URL, samePicked: Bool, place: NotesPlace, earlierMargins: [String]? = nil
    ) async throws -> GrownNotesDestination {
        // The picked folder was the old one: its vault is known only when the old folder is the vault itself or lies in one.
        let inChildVault = place.notesSubfolder?.contains("/") == true
        let vaultName = samePicked && inChildVault ? nil : place.vaultName
        let pathInVault: String? = {
            guard vaultName != nil else { return nil }
            if !samePicked { return place.pathInVault }
            return place.notesSubfolder == nil ? place.pathInVault : ""
        }()
        let keep = NotesPlace(notesSubfolder: nil, linksNotes: old.linksNotes || place.linksNotes, vaultName: vaultName, pathInVault: pathInVault)
        // The old notes are adopted first, awaited, so the first pass can't write a copy of one beside it (rule 10).
        try? await currentGrownWriter().adopt(notesFolder: folder, access: folder, destinationID: old.id)
        let store = grownStore
        let oldStore = destinationStore
        let queue = grownFileQueue
        let (switched, loaded) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(GrownNotesDestination, [GrownNotesDestination]), Error>) in
            queue.async {
                continuation.resume(with: Result {
                    let switched = try store.switchOver(old, oldStore: oldStore, place: keep, earlierMargins: earlierMargins)
                    return (switched, try store.load())
                })
            }
        }
        grownDestinations = loaded
        destinations.removeAll { $0.id == old.id }
        planners[old.id] = nil
        linkCaches[old.id] = nil
        folderNames[switched.id] = folder.lastPathComponent
        return switched
    }

    /// Settings: one of the two pictures on an older folder's page. It switches over and the choice applies to later
    /// Margins only.
    /// The folder is resolved here, labelled (a stale bookmark is refreshed and saved), before the switch's own task
    /// starts, so that task holds no main-thread read.
    func switchOldToGrown(_ id: String, shape: GrownNotesShape) {
        guard let old = destination(id) else { return }
        do {
            let folder = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveFolder(of: old) }
            Task { [weak self] in await self?.completeSwitchToGrown(old, folder: folder, shape: shape) }
        } catch is NeedsFolderAccess {
        } catch {
            writeStatus(MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error)), for: id)
        }
    }

    private func completeSwitchToGrown(_ old: MarginOutputDestination, folder: URL, shape: GrownNotesShape) async {
        let id = old.id
        do {
            let linked = old.linksNotes
            // Looking for `.obsidian` (and up the folder's parents) stays off the main thread.
            let resolved = await Task.detached(priority: .userInitiated) { () -> NotesPlace in
                let granted = folder.startAccessingSecurityScopedResource()
                defer { if granted { folder.stopAccessingSecurityScopedResource() } }
                // Links stay as they were (#5551): the card shows only names and shape changing.
                if NotesPlace.isVault(folder) {
                    return NotesPlace(notesSubfolder: nil, linksNotes: linked, vaultName: folder.lastPathComponent, pathInVault: "")
                }
                if linked, case .place(let inVault) = NotesPlace.resolve(picked: folder, route: .obsidian), inVault.notesSubfolder == nil {
                    return inVault
                }
                return NotesPlace(notesSubfolder: nil, linksNotes: linked, vaultName: nil, pathInVault: nil)
            }.value
            // An older per-source folder wrote only finished sources: the Margins on the others are still owed (#5551),
            // except those it never meant to write or already wrote as per-Margin notes.
            var earlierMargins: [String]?
            if old.shape == .itemOnCompletion, let store = store() {
                let digests = Set(try await currentWriter().entries(forDestination: id).map(\.noteDigest))
                let since = old.itemNotesSince
                earlierMargins = try await Task.detached(priority: .userInitiated) {
                    try OlderNoteMargins.earlierMargins(store: store, journalDigests: digests, itemNotesSince: since)
                }.value
            }
            _ = try await switchOver(old, writingIn: folder, samePicked: true, place: resolved, earlierMargins: earlierMargins)
            setGrownShape(of: id, shape)
            grownPlanners[id] = nil
            deliverSoon()
        } catch {
            writeStatus(MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error)), for: id)
        }
    }

    // MARK: The first note

    /// Rule 4: the first note is composed from that one item and written before delivery is switched on. Delivery starts
    /// as soon as it is written, for a folder this pick made; a folder picked again keeps delivering or stays paused, as
    /// the listener left it (#5641: only Start Delivery starts a paused folder). On failure the line says why; the caller removes a destination this pick created.
    func writeFirstGrownNote(_ pick: GrownPick, itemID: String, marginKey: String) async -> Result<String?, GrownFirstWriteFailure> {
        // An older folder picked again: its own pass delivers the Margin, as it always did.
        if grownDestination(pick.destinationID) == nil, destination(pick.destinationID) != nil {
            deliverSoon()
            return .success(nil)
        }
        guard let store = store(), let destination = grownDestination(pick.destinationID) else {
            return .failure(GrownFirstWriteFailure(message: "Couldn't write the note. Your Margin is safe in the Library."))
        }
        // A project takes only the Margins the listener filed in it (#6061 rules 4 and 7). The first note is composed from
        // every Margin of the item, so it is never written to a project: the project's own pass writes what was filed
        // (audit on 6b28604: Show in Files wrote unfiled Margins into the project's folder for good).
        guard !destination.filedOnly else {
            deliverSoon()
            return .success(nil)
        }
        var accessURL: URL?
        do {
            let access = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveGrownFolder(of: destination) }
            accessURL = access
            let notesFolder = destination.notesFolder(in: access)
            let since = destination.marginsSince
            let earlier = destination.owedMargins
            // A folder picked again may hold this item's note already: its tags and "Filed in" line stay (#6062).
            guard let extras = try await grownExtras(for: destination) else {
                if pick.created { setGrownEnabled(destination.id, true) } // the normal pass writes it once it can
                deliverSoon()
                return .success(nil)
            }
            let composed = try await Task.detached(priority: .userInitiated) {
                try GrownNotesComposer.items(
                    store: store, marginsSince: since, onlyItemID: itemID, earlierMargins: earlier,
                    tagLines: extras.tagLines, filedElsewhere: extras.filed)
            }.value
            let items = try await keepingNoteTags(
                composed, vaultKey: extras.vaultKey, destinationID: destination.id, notesFolder: notesFolder, access: access)
            let writer = try currentGrownWriter()
            let report = try await writer.deliver(items: items, destination: destination, access: access, notesFolder: notesFolder)
            var fileName = report.fileByMargin[marginKey]
            if fileName == nil { fileName = try await writer.fileName(holding: marginKey, destinationID: destination.id) }
            if pick.created { setGrownEnabled(destination.id, true) }
            return .success(fileName)
        } catch {
            // The caller removes a destination this pick created, unless Screen 2 already showed "On its way".
            let message: String
            if error is NeedsFolderAccess {
                message = "Couldn't open \(pick.name). Choose it again."
            } else if let accessURL, !Self.isWritable(accessURL) {
                message = Self.readOnlyLine(pick.name)
            } else {
                message = "Couldn't write in \(pick.name): " + ListenerErrorText.message(for: error) + " Choose another place."
            }
            return .failure(GrownFirstWriteFailure(message: message))
        }
    }

    struct GrownFirstWriteFailure: Error, Equatable { let message: String }

    /// Leaving the choice screen (either button or a swipe down): the choice is applied, then delivery runs. With
    /// `firstWrite`, Screen 2's first choice may rewrite the seconds-old item note (rule 8's exception), and the current
    /// item is written again so Open lands on the note that results. `sendEarlier` is the "Send my N earlier Margins too"
    /// tick on the connected-first screen.
    @discardableResult
    func finishGrown(_ id: String, shape: GrownNotesShape?, firstWrite: Bool, sendEarlier: Bool? = nil,
                     itemID: String? = nil, marginKey: String? = nil) async -> GrownOpenTarget {
        guard let destination = grownDestination(id) else { return GrownOpenTarget() }
        // Never a project: its notes hold only filed Margins, and this writes the item's every Margin (#6061 rule 7).
        guard !destination.filedOnly else {
            deliverSoon()
            return GrownOpenTarget()
        }
        var target = GrownOpenTarget()
        let changed = shape.map { $0 != destination.shape } ?? false
        do {
            let access = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveGrownFolder(of: destination) }
            let notesFolder = destination.notesFolder(in: access)
            let writer = try currentGrownWriter()
            if firstWrite, changed, let shape {
                try await writer.applyFirstChoice(shape, destination: destination, access: access, notesFolder: notesFolder)
            }
            updateGrown(id, save: true) {
                if let shape { $0.shape = shape; $0.shapeChosen = true }
                if let sendEarlier { $0.marginsSince = sendEarlier ? nil : ($0.marginsSince ?? Date()) }
                $0.isEnabled = true
                $0.awaitingFirstNote = false
            }
            grownPlanners[id] = nil
            if let marginKey {
                var fileName: String?
                if firstWrite, changed, let itemID, let store = store(), let current = grownDestination(id),
                   let extras = try await grownExtras(for: current) {
                    let since = current.marginsSince
                    let earlier = current.owedMargins
                    let composed = try await Task.detached(priority: .userInitiated) {
                        try GrownNotesComposer.items(
                            store: store, marginsSince: since, onlyItemID: itemID, earlierMargins: earlier,
                            tagLines: extras.tagLines, filedElsewhere: extras.filed)
                    }.value
                    let items = try await keepingNoteTags(
                        composed, vaultKey: extras.vaultKey, destinationID: id, notesFolder: notesFolder, access: access)
                    fileName = try await writer.deliver(items: items, destination: current, access: access, notesFolder: notesFolder).fileByMargin[marginKey]
                }
                if fileName == nil { fileName = try await writer.fileName(holding: marginKey, destinationID: id) }
                if let fileName { target = Self.openTarget(grownDestination(id) ?? destination, notesFolder: notesFolder, fileName: fileName) }
            }
        } catch {
            // The choice still holds; the normal pass writes and reports.
            updateGrown(id, save: true) {
                if let shape { $0.shape = shape; $0.shapeChosen = true }
                $0.isEnabled = true
                $0.awaitingFirstNote = false
            }
        }
        writeStatus(nil, for: id)
        start()
        deliverSoon()
        // The first note is written; the vault's tags and names are read now, never before it (#6062).
        if grownDestination(id)?.linksNotes == true { MarginTagCenter.shared.readVaults() }
        return target
    }

    private static func openTarget(_ destination: GrownNotesDestination, notesFolder: URL, fileName: String) -> GrownOpenTarget {
        var target = GrownOpenTarget()
        if destination.linksNotes, obsidianInstalled { target.obsidian = destination.obsidianURL(fileName: fileName) }
        target.file = notesFolder.appendingPathComponent(fileName)
        return target
    }

    // MARK: The same folder picked again (#5641)

    /// Whether a picked folder delivers now: a grown folder's or an older folder's own switch. Nil when it is gone.
    func pickedFolderDelivers(_ id: String) -> Bool? {
        grownDestination(id)?.isEnabled ?? destination(id)?.isEnabled
    }

    /// Leaving Screen 2 (Done, Open or a swipe down) for a grown folder picked again: a tapped picture that differs from
    /// its saved choice applies to later Margins, and nothing else changes. A paused folder stays paused, and the Margins
    /// it covers (`marginsSince`, `earlierMargins`) and its status line stay as they were (rule 1).
    func keepGrown(_ id: String, shape: GrownNotesShape?) {
        guard let destination = grownDestination(id), let shape,
              shape != destination.shape || !destination.shapeChosen else { return }
        setGrownShape(of: id, shape)
    }

    /// Screen 2's Start Delivery on a paused folder picked again (rule 3): a tapped picture applies, then delivery starts.
    /// An older folder is switched on before a tapped picture switches it over, so the switch keeps it on.
    func startPickedAgain(_ id: String, shape: GrownNotesShape?) {
        if grownDestination(id) == nil, destination(id) != nil {
            setEnabled(id, true)
            if let shape { switchOldToGrown(id, shape: shape) }
            return
        }
        keepGrown(id, shape: shape)
        setGrownEnabled(id, true)
    }

    /// Open on Screen 2 for a folder picked again: the note holding `marginID`, already written by `writeFirstGrownNote`.
    func grownOpenTarget(_ id: String, marginKey: String) async -> GrownOpenTarget {
        guard let destination = grownDestination(id) else { return GrownOpenTarget() }
        do {
            let access = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveGrownFolder(of: destination) }
            guard let fileName = try await currentGrownWriter().fileName(holding: marginKey, destinationID: id) else { return GrownOpenTarget() }
            return Self.openTarget(grownDestination(id) ?? destination, notesFolder: destination.notesFolder(in: access), fileName: fileName)
        } catch {
            return GrownOpenTarget()
        }
    }

    /// Leaving Screen 2 for an older folder picked again: a tapped picture switches it over for later Margins; leaving
    /// without one changes nothing and its own pass delivers. False when `id` isn't an older folder (use `finishGrown`).
    func leaveOldFolder(_ id: String, shape: GrownNotesShape?) -> Bool {
        guard grownDestination(id) == nil, destination(id) != nil else { return false }
        if let shape { switchOldToGrown(id, shape: shape) } else { deliverSoon() }
        return true
    }

    /// Delivery for a folder whose first write is still going after 10 seconds: the normal pass finishes it.
    func startGrownDelivery(_ id: String) { setGrownEnabled(id, true) }

    // MARK: Settings

    func setGrownEnabled(_ id: String, _ enabled: Bool) {
        updateGrown(id, save: true) {
            $0.isEnabled = enabled
            if enabled { $0.awaitingFirstNote = false }
        }
        if enabled {
            writeStatus(nil, for: id)
            start()
            deliverSoon()
        } else {
            grownPlanners[id] = nil
            writeStatus(MarginOutputStatus("Paused. Margins stay in your Library and nothing new is written here."), for: id)
            if !isEnabled { stop() }
        }
    }

    /// Settings' pictures: changes only later Margins (rule 8). Margins already in a note stay there.
    func setGrownShape(of id: String, _ shape: GrownNotesShape) {
        updateGrown(id, save: true) { $0.shape = shape; $0.shapeChosen = true }
        grownPlanners[id] = nil
        deliverSoon()
    }

    /// "Link notes for Obsidian" on a grown folder's page (#6356). `linksNotes` is in the pass key, so the next pass
    /// rewrites the open notes the listener hasn't edited in the new form; edited and closed notes are never touched. In
    /// "a note per Margin", links off plans no source note, so the one already written stays as it was; nothing is deleted.
    /// Turning on with no vault known looks for the notes folder's vault off the main thread and takes only its name and
    /// path, never moving where the notes are written.
    func setGrownLinks(of id: String, linksNotes: Bool) {
        guard let current = grownDestination(id), current.linksNotes != linksNotes else { return }
        updateGrown(id, save: true) { $0 = $0.linking(linksNotes) }
        grownPlanners[id] = nil
        deliverSoon()
        guard linksNotes, current.vaultName == nil,
              let access = try? MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder", { try resolveGrownFolder(of: current) })
        else { return }
        // Read again: resolving may have refreshed a stale bookmark.
        guard let resolved = grownDestination(id) else { return }
        let notesFolder = resolved.notesFolder(in: access)
        Task { [weak self] in
            let vault = await Task.detached(priority: .userInitiated) { () -> (vaultName: String, pathInVault: String?)? in
                let granted = access.startAccessingSecurityScopedResource()
                defer { if granted { access.stopAccessingSecurityScopedResource() } }
                return GrownNotesDestination.vault(ofNotesFolder: notesFolder)
            }.value
            // The record may have been removed, switched off again or moved to another folder while the lookup ran.
            guard let self, let vault, let now = self.grownDestination(id), now.linksNotes, now.vaultName == nil,
                  now.notesSubfolder == resolved.notesSubfolder, now.bookmark == resolved.bookmark
            else { return }
            self.updateGrown(id, save: true) { $0 = $0.linking(true, vault: vault) }
            // A pass that started before the vault arrived sees a changed record and stops; this one runs with it.
            self.grownPlanners[id] = nil
            self.deliverSoon()
        }
    }

    func setGrownIncludesContext(of id: String, _ includes: Bool) {
        updateGrown(id, save: true) { $0.includesContext = includes }
        grownPlanners[id] = nil
        deliverSoon()
    }

    func renameGrown(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateGrown(id, save: true) { $0.name = trimmed }
    }

    /// Try Again: the notes folder went missing, so the next pass makes it again, for later Margins (rule 6).
    func retryGrown(_ id: String) {
        grownRecreate.insert(id)
        grownPlanners[id] = nil
        deliverSoon()
    }

    /// Change Folder (rule 9): a new folder holding any of the app's notes carries on; one holding none starts afresh,
    /// with its record forgotten, with the Margins this folder covers (`marginsSince` is kept).
    func replaceGrownFolder(of id: String, with url: URL) async {
        guard canSaveGrown, let current = grownDestination(id) else { return }
        do {
            let bookmark = try folders.makeBookmark(url)
            let writer = try currentGrownWriter()
            // This folder's own notes, by the names its record holds: no listing, no reading, off the main thread. Choose
            // It Again (#5551): while the notes folder is missing, the pick may be that folder itself, renamed or moved in
            // Files. The notes go straight into it and the place in the vault follows, so nothing is made beside it and
            // no note is copied. Only a file that is still one of the app's notes makes the pick that folder.
            let pick = try await current.pick(
                url, notesFolderMissing: grownFolderMissing.contains(id),
                holdsFiles: { try await writer.holdsFiles(of: id, in: $0, access: url) },
                holdsOwnFiles: { try await writer.holdsOwnFiles(of: id, in: $0, access: url) }
            )
            let isNotesFolder = pick == .chosenAgain
            // Forgotten before the new folder is saved, so no pass can see the old records against the new folder and
            // close them all as deleted.
            if pick == .startsAfresh { try await writer.forget(destinationID: id) }
            guard let current = grownDestination(id) else { return }
            var moved = current
            if isNotesFolder {
                // Looking for `.obsidian` up the folder's parents stays off the main thread.
                moved = await Task.detached(priority: .userInitiated) { () -> GrownNotesDestination in
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    return current.chosenAgain(picked: url)
                }.value
                grownRecreate.remove(id)
            }
            moved.bookmark = bookmark
            guard let index = grownDestinations.firstIndex(where: { $0.id == id }) else { return }
            grownDestinations[index] = moved
            guard persistGrown() else { grownDestinations[index] = current; return }
            folderNames[id] = nil
            folderNames[moved.id] = url.lastPathComponent
            accessLost.remove(id)
            grownFolderMissing.remove(id)
            grownPlanners[id] = nil
            writeStatus(MarginOutputStatus("Folder set to \(url.lastPathComponent)."), for: moved.id)
            deliverSoon()
        } catch {
            writeStatus(MarginOutputStatus.failure(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error)), for: id)
        }
    }

    /// Removes a grown folder. Files already written stay where they are.
    func removeGrown(_ id: String) {
        guard canSaveGrown, grownDestination(id) != nil else { return }
        let before = grownDestinations
        grownDestinations.removeAll { $0.id == id }
        guard persistGrown() else { grownDestinations = before; return }
        MarginFilingCenter.shared.setProjects(grownDestinations)
        if !everyMarginFolders.contains(where: \.linksNotes) { MarginTagCenter.shared.forgetVocabulary() }
        grownPlanners[id] = nil
        grownRecreate.remove(id)
        grownFolderMissing.remove(id)
        writeStatus(nil, for: id)
        folderNames[id] = nil
        accessLost.remove(id)
        if !isEnabled { stop() }
    }

    // MARK: Older folders (#5551)

    /// The switch card's example: the "Now" name this older folder gives notes today, and the name each picture would
    /// give the newest Margin. Read off the main thread; nil when the Library has no Margin with words.
    struct OlderFolderExample: Equatable {
        var now: String?
        var names: [GrownNotesShape: String]
    }

    func olderFolderExample(_ id: String) async -> OlderFolderExample? {
        guard let old = destination(id), let store = store(), let writer = try? currentWriter() else { return nil }
        guard let entries = try? await writer.entries(forDestination: id) else { return nil }
        let perSource = old.shape == .itemOnCompletion
        let digests = Set(entries.map(\.noteDigest))
        let read = Task.detached(priority: .userInitiated) {
            try OlderNoteMargins.example(store: store, journalDigests: digests, perSource: perSource)
        }
        guard let example = try? await read.value else { return nil }
        let now = example.oldNoteDigest.flatMap { digest in entries.first { $0.noteDigest == digest } }.map { entry in
            entry.fileName ?? OlderNoteName.short(marginNoteDigest: entry.noteDigest)
        }
        return OlderFolderExample(
            now: old.linksNotes ? nil : now,
            names: [
                .item: GrownNote.itemStem(title: example.item.title) + ".md",
                .margin: GrownNote.marginStem(title: example.item.title, margin: example.margin).stem + ".md",
            ]
        )
    }

    /// The older-notes card's count on a switched folder: its `Margin-<digest>.md` notes that can take readable names.
    /// Nil while the folder can't be reached.
    func olderNotesCount(_ id: String) async -> OlderNotesCount? {
        guard let renamer = try? await olderNotesRenamer(id) else { return nil }
        return try? await renamer.count()
    }

    /// "Rename N Notes": runs with delivery held, so no pass writes while files move, then delivers.
    func renameOlderNotes(_ id: String) async {
        guard !olderNotesRenaming.contains(id) else { return }
        olderNotesRenaming.insert(id)
        defer { olderNotesRenaming.remove(id) }
        let backgroundWork = BackgroundWork(name: "Rename older notes")
        defer { backgroundWork.end() }
        while isDelivering {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        isDelivering = true
        let result: OlderNotesRenameResult
        do {
            guard let renamer = try await olderNotesRenamer(id) else { isDelivering = false; return }
            result = try await renamer.rename()
        } catch {
            result = OlderNotesRenameResult(failed: [.init(name: "", message: ListenerErrorText.message(for: error))])
        }
        isDelivering = false
        olderNotesResults[id] = result
        deliverSoon()
    }

    /// Where a grown folder's notes folder sits, for its page's "In …" line: "My Vault", "iCloud Drive". Nil when the
    /// folder can't be reached or its path says nothing readable.
    func grownNotesPlace(_ id: String) -> String? {
        guard let destination = grownDestination(id),
              let access = try? MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder", { try resolveGrownFolder(of: destination) })
        else { return nil }
        return FolderLocationLabel.label(forPath: destination.notesFolder(in: access).deletingLastPathComponent().path)
    }

    /// The listener left the folder's page: the result shown in the card's place goes.
    func clearOlderNotesResult(_ id: String) { olderNotesResults[id] = nil }

    private func olderNotesRenamer(_ id: String) async throws -> OlderNotesRenamer? {
        guard let destination = grownDestination(id), let store = store() else { return nil }
        // A folder that was never an older one has no old notes: no Library walk for it.
        guard !(try await currentWriter().entries(forDestination: id)).isEmpty else { return nil }
        let access = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveGrownFolder(of: destination) }
        let margins = try await Task.detached(priority: .userInitiated) { try OlderNoteMargins.load(store: store) }.value
        return OlderNotesRenamer(
            journal: try currentWriter(), grownWriter: try currentGrownWriter(), destinationID: id,
            notesFolder: destination.notesFolder(in: access), access: access, margins: margins
        )
    }

    // MARK: The pass

    fileprivate func deliverGrown(to destination: GrownNotesDestination, store: SQLiteSessionStore, claimedFolders: inout [String: String]) async {
        do {
            let access = try MainThreadOperationLabels.shared.scoped("grownNotesResolveFolder") { try resolveGrownFolder(of: destination) }
            guard let destination = grownDestination(destination.id) else { return }
            let notesFolder = destination.notesFolder(in: access)
            let path = notesFolder.standardizedFileURL.path
            if let owner = claimedFolders[path] {
                setGrownStatus(.failure("\(owner) already delivers to this folder. Pick a different folder here so the two don't overwrite each other."), for: destination.id)
                return
            }
            claimedFolders[path] = destination.name
            // A project (#6061) writes only the Margins the listener filed in it. Until `MarginFilings.json` has been read
            // (a cold launch reaches here first), or for good when it can't be read, the book is empty: the pass waits and
            // commits nothing, so the listener's project notes are never rebuilt from an empty guess (audit on #6636).
            // `MarginFilingCenter.finishLoad` starts the pass once the filings are in.
            var projectOnly: Set<String>?
            if destination.filedOnly {
                let center = MarginFilingCenter.shared
                switch MarginProjectDelivery.decide(book: center.book, bookRead: center.isBookRead, projectID: destination.id) {
                case .wait: return
                case .write(let only): projectOnly = only
                }
            }
            // Its Margins' vault tags, and those filed elsewhere in the same vault. In the key, so a pick or a filing
            // rebuilds these notes; the writer leaves an unchanged one alone.
            guard let extras = try await grownExtras(for: destination) else {
                // Said, not silent: a filings file that can't be read keeps this folder waiting.
                setGrownStatus(.failure("Waiting to read where your Margins are filed."), for: destination.id)
                return
            }
            guard isCurrentGrown(destination) else { return }
            let key = [
                "grown", destination.id, path, extras.signature, destination.shape.rawValue, String(destination.linksNotes),
                String(destination.includesContext), String(destination.marginsSince?.timeIntervalSince1970 ?? 0),
                destination.owedMargins.sorted().joined(separator: ","), String(destination.filedOnly),
            ].joined(separator: "|")
            let planner = grownPlanners[destination.id] ?? MarginNotePassPlanner()
            let pass = try await Task.detached(priority: .utility) { try planner.plan(store: store, targetKey: key) }.value
            guard isCurrentGrown(destination) else { return }
            var deliveredFilings: Set<String>?
            if pass.scope != .nothing {
                var sessionIds: Set<String>?
                if case .sessions(let changed) = pass.scope { sessionIds = changed }
                let since = destination.marginsSince
                let earlier = destination.owedMargins
                let only = projectOnly
                deliveredFilings = only
                // Composed on a background task; the writer is an actor, so the writes stay off the main thread too.
                let composed = try await Task.detached(priority: .utility) {
                    try GrownNotesComposer.items(
                        store: store, sessionIds: sessionIds, marginsSince: since, earlierMargins: earlier, onlyMargins: only,
                        tagLines: extras.tagLines, filedElsewhere: extras.filed)
                }.value
                let items = try await keepingNoteTags(
                    composed, vaultKey: extras.vaultKey, destinationID: destination.id, notesFolder: notesFolder, access: access)
                guard isCurrentGrown(destination) else { return }
                let recreate = grownRecreate.remove(destination.id) != nil
                let report = try await currentGrownWriter().deliver(
                    items: items, destination: destination, access: access, notesFolder: notesFolder, recreateFolder: recreate
                )
                guard isCurrentGrown(destination) else { return }
                if report.folderMissing {
                    grownFolderMissing.insert(destination.id)
                    setGrownStatus(.failure(GrownNotesWriter.folderMissingLine(
                        folderName: destination.name, notesFolderName: destination.notesFolderName(pickedName: access.lastPathComponent)
                    )), for: destination.id)
                    return
                }
                grownFolderMissing.remove(destination.id)
                setGrownStatus(Self.grownStatus(report, name: destination.name), for: destination.id)
                // An item left for iCloud's download, or a note that failed, must come round on the next pass, not the
                // 30-minute repair pass: the pass is not committed.
                if report.waitingForDownload > 0 || !report.failures.isEmpty {
                    grownPlanners[destination.id] = nil
                    return
                }
                if report.needsFullPass {
                    grownPlanners[destination.id] = nil
                    deliverSoon()
                    return
                }
            } else if statuses[destination.id] == nil {
                setGrownStatus(Self.grownStatus(GrownNotesWriter.Report(), name: destination.name), for: destination.id)
            }
            grownPlanners[destination.id, default: MarginNotePassPlanner()].commit(pass, noteIDs: [], keptEditIDs: [])
            // A Margin filed or moved while this pass wrote: its change was cleared with the pass, so the next pass reads
            // every session again rather than leave that note wrong until the repair pass.
            if let deliveredFilings, MarginFilingCenter.shared.book.filedMarginIDs(project: destination.id) != deliveredFilings {
                grownPlanners[destination.id] = nil
                deliverSoon()
            }
        } catch is NeedsFolderAccess {
        } catch {
            setGrownStatus(.failure(ListenerErrorText.line(prefix: "Delivery needs attention:", error: error)), for: destination.id)
        }
    }

    static func grownStatus(_ report: GrownNotesWriter.Report, name: String) -> MarginOutputStatus {
        let checked = Date().formatted(date: .omitted, time: .shortened)
        if !report.failures.isEmpty {
            let count = report.failures.count
            return .failure("\(count) \(count == 1 ? "note" : "notes") couldn't be written in \(name). Try Again.")
        }
        var parts = ["Delivering to \(name). Checked at \(checked)."]
        let closed = GrownNotesWriter.closedSentence(report.closedTotal)
        if !closed.isEmpty { parts.append(closed) }
        if report.waitingForDownload > 0 {
            parts.append("\(report.waitingForDownload) waiting for iCloud to download.")
        }
        return MarginOutputStatus(parts.joined(separator: " "))
    }

    private func isCurrentGrown(_ started: GrownNotesDestination) -> Bool {
        guard let now = grownDestination(started.id) else { return false }
        return now.isEnabled && now == started
    }

    func resolveGrownFolder(of destination: GrownNotesDestination) throws -> URL {
        let url: URL
        do {
            let resolved = try folders.resolve(destination.bookmark)
            if let refreshed = resolved.refreshedBookmark { updateGrown(destination.id, save: true) { $0.bookmark = refreshed } }
            url = resolved.url
        } catch {
            markGrownNeedsAccess(destination)
            throw NeedsFolderAccess()
        }
        guard folders.isReachable(url) else {
            markGrownNeedsAccess(destination)
            throw NeedsFolderAccess()
        }
        folderNames[destination.id] = url.lastPathComponent
        if accessLost.remove(destination.id) != nil { writeStatus(nil, for: destination.id) }
        return url
    }

    private func markGrownNeedsAccess(_ destination: GrownNotesDestination) {
        accessLost.insert(destination.id)
        writeStatus(MarginOutputStatus.failure("Needs folder access. Reselect the folder to keep delivering to \(destination.name). Your Margins remain safely in the Library."), for: destination.id)
    }

    func currentGrownWriter() throws -> GrownNotesWriter {
        if let grownWriter { return grownWriter }
        let created = GrownNotesWriter(journalURL: try grownJournalURL())
        grownWriter = created
        return created
    }

    private func setGrownStatus(_ status: MarginOutputStatus, for id: String) {
        guard grownDestination(id) != nil else { return }
        writeStatus(status, for: id)
    }

    private func updateGrown(_ id: String, save: Bool, _ change: (inout GrownNotesDestination) -> Void) {
        guard canSaveGrown, let index = grownDestinations.firstIndex(where: { $0.id == id }) else { return }
        change(&grownDestinations[index])
        if save { persistGrown() }
    }

    /// Saves the grown folders on `grownFileQueue`, off the main thread. The list in memory is already the listener's;
    /// a failed write says so in Settings.
    @discardableResult
    private func persistGrown() -> Bool {
        guard canSaveGrown else { return false }
        let snapshot = grownDestinations
        let store = grownStore
        grownFileQueue.async {
            do { try store.save(snapshot) } catch {
                let line = ListenerErrorText.line(prefix: "Couldn't save your Margin Output settings:", error: error)
                Task { @MainActor [weak self] in self?.notice = MarginOutputStatus.failure(line) }
            }
        }
        return true
    }

    /// Runs `body` on `grownFileQueue`, after every save queued before it.
    private func onGrownFileQueue<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            grownFileQueue.async { continuation.resume(with: Result { try body() }) }
        }
    }

    /// Loads the grown folders just after launch. A folder whose first note never finished (the app ended between the
    /// pick and the write) was made by that pick, so it goes again rather than sit paused in Settings.
    private func loadGrown() async {
        let store = grownStore
        do {
            let loaded = try await onGrownFileQueue { () -> [GrownNotesDestination] in
                var loaded = try store.load()
                if loaded.contains(where: \.awaitingFirstNote) {
                    loaded.removeAll(where: \.awaitingFirstNote)
                    try store.save(loaded)
                }
                return loaded
            }
            grownDestinations = loaded
            MarginFilingCenter.shared.setProjects(loaded)
            // A folder switched over is in both files until the switch finishes: the new file wins, so it is never
            // delivered twice.
            destinations = GrownNotesDestinationStore.merged(old: destinations, grown: loaded)
            canSaveGrown = true
            if !loaded.isEmpty { start(); deliverSoon() }
        } catch {
            canSaveGrown = false
        }
    }
}

/// Asks iOS for time to finish after the app leaves the foreground, and gives it back when done or when time runs out.
@MainActor
private final class BackgroundWork {
    #if canImport(UIKit)
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(name: String) {
        #if canImport(UIKit)
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        #endif
    }

    func end() {
        #if canImport(UIKit)
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
        #endif
    }
}

// MARK: - Vault tags (#5552, #6062)

extension MarginOutputCoordinator {
    /// A vault a folder writes into, with its access, or why that folder can't be opened.
    struct VaultReadTarget {
        var name: String
        var vaultName: String?
        var access: URL?
        var notesFolder: URL?
        var failure: (any Error)?
    }

    func vaultReadTargets() -> [VaultReadTarget] {
        everyMarginFolders.filter(\.linksNotes).map { destination in
            do {
                let access = try resolveGrownFolder(of: destination)
                return VaultReadTarget(
                    name: destination.name, vaultName: destination.vaultName, access: access,
                    notesFolder: destination.notesFolder(in: access))
            } catch {
                return VaultReadTarget(name: destination.name, vaultName: destination.vaultName, failure: error)
            }
        }
    }

    func makeVaultBookmark(_ url: URL) -> Data? { try? folders.makeBookmark(url) }
    func resolveVaultBookmark(_ data: Data) -> URL? { (try? folders.resolve(data))?.url }

    /// What a grown folder's notes hold besides the Margins themselves.
    struct GrownExtras: Sendable {
        var tagLines: [String: String] = [:]
        var filed: [String: [GrownFiledLink]] = [:]
        var signature = ""
        /// The vault this folder writes into, when it takes tags.
        var vaultKey: String?
    }

    /// Nil when the pass must wait: a project in the same vault and the listener's filings not read yet, so a filed
    /// Margin's words would be written back. Filings that can't be read at all don't hold the folder: the words go in. Throws when the tags file can't be read, so no tag is taken out of a note.
    func grownExtras(for destination: GrownNotesDestination) async throws -> GrownExtras? {
        let folders: [GrownVaultPlace.Folder] = grownDestinations.filter { $0.isEnabled || $0.id == destination.id }.compactMap { each in
            guard let access = try? resolveGrownFolder(of: each) else { return nil }
            return GrownVaultPlace.Folder(destination: each, access: access, notesFolder: each.notesFolder(in: access))
        }
        let vocabularyKeys = Set(await vaultVocabularyStore.vaults().keys)
        let places = await Task.detached(priority: .utility) { () -> [String: GrownVaultPlace] in
            let granted = folders.map { $0.access.startAccessingSecurityScopedResource() }
            defer {
                for (folder, open) in zip(folders, granted) where open { folder.access.stopAccessingSecurityScopedResource() }
            }
            return GrownVaultPlace.places(folders, vocabularyKeys: vocabularyKeys)
        }.value
        var extras = GrownExtras()
        guard let place = places[destination.id] else { return extras }
        extras.vaultKey = place.key
        if let key = place.key { extras.tagLines = try await vaultTagsStore.load().lines(folderKey: key) }
        if !destination.filedOnly {
            let sameVault = folders.filter { folder in
                folder.destination.filedOnly
                    && places[folder.destination.id]?.linkPath(to: "x.md", notesFolder: folder.notesFolder, from: place) != nil
            }
            let center = MarginFilingCenter.shared
            if !sameVault.isEmpty, !center.isBookUnreadable {
                guard center.isBookRead else { return nil }
                let writer = try currentGrownWriter()
                var projects: [(id: String, name: String, place: GrownVaultPlace, notesFolder: URL, held: [GrownNotesWriter.Held])] = []
                for folder in sameVault {
                    let held = try await writer.held(
                        destinationID: folder.destination.id, notesFolder: folder.notesFolder, access: folder.access)
                    projects.append((
                        folder.destination.id, folder.destination.name, places[folder.destination.id] ?? GrownVaultPlace(),
                        folder.notesFolder, held))
                }
                extras.filed = GrownVaultPlace.filedElsewhere(for: place, filings: center.book, projects: projects)
            }
        }
        let tagPart = extras.tagLines.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }
        let filedPart = extras.filed.sorted { $0.key < $1.key }.map { $0.key + ">" + $0.value.map(\.path).joined(separator: ",") }
        if !tagPart.isEmpty || !filedPart.isEmpty {
            extras.signature = ListeningEdition.digest((tagPart + filedPart).joined(separator: "\n"))
        }
        return extras
    }

    /// The items with the tags lines last written in their notes put back where the picks file has nothing of the listener's
    /// (a restored phone: that file is in no backup). Run before every write, so a rewrite never drops a line.
    func keepingNoteTags(
        _ items: [GrownItem], vaultKey: String?, destinationID: String, notesFolder: URL, access: URL
    ) async throws -> [GrownItem] {
        guard let vaultKey else { return items }
        let book = try await vaultTagsStore.load()
        let open = items.flatMap(\.margins).filter {
            $0.tagsLine == nil && book.mayTakeBack(Interjection.sessionScopedId(sessionId: $0.sessionId, id: $0.id))
        }
        let lines = try await currentGrownWriter().tagLines(of: open, destinationID: destinationID, notesFolder: notesFolder, access: access)
        guard !lines.isEmpty else { return items }
        try await vaultTagsStore.update { tags in
            for (id, line) in lines { tags.takeBack(VaultPick.picks(fromLine: line, vaultKeys: [vaultKey]) ?? [], for: id) }
        }
        await MarginTagCenter.shared.reloadBook()
        return items.map { item in
            var item = item
            item.margins = item.margins.map { margin in
                var margin = margin
                if let line = lines[Interjection.sessionScopedId(sessionId: margin.sessionId, id: margin.id)] {
                    margin.tagsLine = line
                }
                return margin
            }
            return item
        }
    }

    /// A file of this feature beside the grown folders' own.
    private func besideGrownFile(_ name: String, suffix: String) -> URL {
        let file = grownStore.fileURL
        return file.lastPathComponent == "GrownNotesDestinations.json"
            ? file.deletingLastPathComponent().appendingPathComponent(name)
            : URL(fileURLWithPath: file.path + "." + suffix)
    }
}

// MARK: - Projects (#6061)

/// A project is a grown notes folder that writes only the Margins the listener filed in it (`MarginFilingCenter`). It is
/// saved in `ProjectFolders.json` (`GrownNotesDestinationStore`), so a build from before #6061 never sees it.
extension MarginOutputCoordinator {
    var projects: [GrownNotesDestination] { grownDestinations.filter(\.filedOnly) }
    /// The grown folders that take every Margin: all but the projects (#6061). Anything that asks "does the listener have
    /// a notes folder for their Margins?" reads this, never `grownDestinations`, since a project takes only what is filed.
    var everyMarginFolders: [GrownNotesDestination] { grownDestinations.filter { !$0.filedOnly } }

    enum ProjectAddOutcome: Equatable {
        case added(String)
        case failed(String)
    }

    /// New Project: a name, "What goes here", and the folder its notes go in. The folder may not be one another folder
    /// already writes into (#6004 rule 3), or the two would write over each other.
    func addProject(name: String, note: String?, folder url: URL) async -> ProjectAddOutcome {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failed("Give the project a name.") }
        guard canSaveGrown else {
            return .failed("Your notes folders couldn't be read, so no project can be added. Your Margins remain safely in the Library.")
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let pickedPath = url.standardizedFileURL.path
        for existing in grownDestinations {
            guard let picked = try? folders.resolve(existing.bookmark).url,
                  existing.notesFolder(in: picked).standardizedFileURL.path == pickedPath else { continue }
            return .failed(MarginFilingWords.folderTaken(by: existing.name))
        }
        for old in destinations {
            guard let oldFolder = try? folders.resolve(old.bookmark).url, oldFolder.standardizedFileURL.path == pickedPath else { continue }
            return .failed(MarginFilingWords.folderTaken(by: old.name))
        }
        do {
            var project = GrownNotesDestination(
                name: name, bookmark: try folders.makeBookmark(url), notesSubfolder: nil, linksNotes: false, shape: .item
            )
            project.filedOnly = true
            project.filingNote = Self.trimmedNote(note)
            grownDestinations.append(project)
            guard persistGrown() else {
                grownDestinations.removeAll { $0.id == project.id }
                return .failed(notice?.message ?? "Couldn't save the project.")
            }
            folderNames[project.id] = url.lastPathComponent
            MarginFilingCenter.shared.listenerAddedProject() // the listener's act: chips may show on open screens
            MarginFilingCenter.shared.setProjects(grownDestinations)
            start()
            deliverSoon()
            return .added(project.id)
        } catch {
            return .failed(ListenerErrorText.line(prefix: "Couldn't use that folder:", error: error))
        }
    }

    /// The project's page: its name and "What goes here". A change asks still-unanswered Margins again.
    func updateProject(_ id: String, name: String, note: String?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let project = grownDestination(id), project.filedOnly else { return }
        let trimmed = Self.trimmedNote(note)
        guard project.name != name || project.filingNote != trimmed else { return }
        updateGrown(id, save: true) { $0.name = name; $0.filingNote = trimmed }
        MarginFilingCenter.shared.setProjects(grownDestinations)
    }

    /// The listener's filings have been read (#6061): every project's pass, held until now, runs from a full read.
    func filingsRead() {
        for project in projects { grownPlanners[project.id] = nil }
        deliverSoon()
    }

    /// A Margin was filed, moved or un-filed: each project rebuilds those sessions on the next pass, within seconds.
    func noteFilingChange(sessions: Set<String>) {
        guard !sessions.isEmpty else { return }
        for project in projects { grownPlanners[project.id, default: MarginNotePassPlanner()].noteChanges(inSessions: sessions) }
        deliverSoon()
    }

    nonisolated static func trimmedNote(_ note: String?) -> String? {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
