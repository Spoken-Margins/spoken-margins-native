import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// The listener's Zotero user ID, key and library name, in the Keychain (service `com.spokenmargins.zotero`, the Read
/// Later pattern). Tests pass an in-memory store so they never touch it. The key leaves the Keychain only for a request
/// to api.zotero.org (`ZoteroPaperAPI.request`), and is never written to a log or to Diagnostics.
struct ZoteroCredentialStore: Sendable {
    static let service = "com.spokenmargins.zotero"
    var load: @Sendable (_ account: String) -> String?
    var save: @Sendable (_ value: String, _ account: String) -> Void

    static let keychain = ZoteroCredentialStore(
        load: { KeychainStore.load(service: ZoteroCredentialStore.service, account: $0) },
        save: { KeychainStore.save($0, service: ZoteroCredentialStore.service, account: $1) }
    )

    func apiKey() -> String? {
        guard let key = load("apiKey"), !key.isEmpty else { return nil }
        return key
    }

    func connection() -> ZoteroConnection? {
        guard apiKey() != nil, let id = load("userID").flatMap(Int.init) else { return nil }
        return ZoteroConnection(userID: id, libraryName: load("libraryName"))
    }

    /// Keeps a new key, or puts the previous one back when the new one doesn't read back (`ZoteroKeySwap.keep`).
    func keep(_ new: ZoteroKeptCredentials, replacing previous: ZoteroKeptCredentials?) -> ZoteroKeySwap.Outcome {
        ZoteroKeySwap.keep(new, replacing: previous, load: load, save: save)
    }

    /// An empty value deletes the Keychain entry.
    func clear() {
        ZoteroKeySwap.clear(save: save)
    }
}

/// The session paper sources fetch through: no cookies, no cache, no shared credentials, and a redirect keeps the key
/// only on Zotero's own API host (a stored file is served from another host).
final class PaperSourceSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(ZoteroPaperAPI.redirectRequest(request))
    }
}

enum PaperSourceSession {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: PaperSourceSessionDelegate(), delegateQueue: nil)
    }()

    static let transport: PaperTransport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard data.count <= 50 * 1_024 * 1_024 else { throw URLError(.dataLengthExceedsMaximum) }
        return PaperFetchReply(
            status: http.statusCode, data: data,
            totalResults: http.value(forHTTPHeaderField: "Total-Results").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        )
    }

    /// The Zotero notes API's transport for the key check (#4342): the same cookie-less session, the reply as Zotero
    /// gave it. In Debug, `-ZoteroFakeServer YES` answers from the fake.
    static let keyTransport: ZoteroNotesAPI.Transport = {
        #if DEBUG
        if let fake = ZoteroFakeServerLaunch.server { return fake.transport }
        #endif
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }()

    /// #5415: one PubMed PDF check on the same cookie-less session. It reads the response's status and cancels the
    /// download before any of the body is read, so a store that ignores Range never costs a whole PDF.
    static let pdfProbe: PDFStatusProbe = { request in
        let (bytes, response) = try await session.bytes(for: request)
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http.statusCode
    }
}

/// Followed reading lists (#4341): what Following, Follow papers, the paper screen and Settings › Zotero read. The rules
/// are `PaperSourceFollowing`, `PaperSourceScreen` and `PaperEntryImportRoute` in SessionKitFeeds, host-tested; this
/// object runs them off the main thread, publishes the records, and adds papers through the model's existing imports.
/// It lives apart from `Gate1AppModel`, which only lends it its store, banners and imports.
@MainActor
final class PaperSourcesState: ObservableObject {
    /// Tells `ZoteroNoteSync.shared` of every connection change, and lends it the quiet key check (#4342).
    static let shared = PaperSourcesState(notesSync: ZoteroNoteSync.shared)

    @Published private(set) var records: [PaperSourceRecord] = []
    @Published private(set) var loaded = false
    @Published private(set) var isRefreshing = false
    /// Papers whose Add is under way, by entry id.
    @Published private(set) var adding: Set<String> = []
    /// Papers whose PDF couldn't be fetched this run.
    @Published private(set) var pdfFailed: Set<String> = []
    /// Papers added this run, entry id to item id, before a fresh Library index knows them.
    @Published private(set) var added: [String: String] = [:]
    @Published private(set) var connection: ZoteroConnection?
    @Published private(set) var collections: [ZoteroCollection] = []
    @Published private(set) var collectionsProblem: String?
    @Published private(set) var isLoadingCollections = false
    /// Why a list's last read failed, by list id, until a read succeeds: its screen says so above the papers.
    @Published private(set) var refreshProblems: [String: PaperFetchProblem] = [:]
    /// #5415: this app run's answers for PubMed papers' open-access PDFs, keyed by `PubMedPDFAvailability.checkKey`.
    /// Kept in memory only; no task is held here (the checks run in the list screen's own task).
    @Published private(set) var pdfAvailability: [String: PDFAvailability] = [:]
    /// What the connected key may do (#4342), from Zotero's key check, kept in `UserDefaults` as `zoteroKeyAccess`.
    /// Nil for a key kept from before #4342 until its quiet check answers.
    @Published private(set) var keyAccess: ZoteroKeyAccess?
    /// The quiet check of a kept key is running.
    @Published private(set) var isCheckingKey = false
    /// Why the quiet check didn't answer ("Can't check the key while offline."), or, after Zotero refused a kept key and
    /// it was removed, the line Not connected shows.
    @Published private(set) var keyCheckLine: String?

    private let credentials: ZoteroCredentialStore
    private let transport: PaperTransport
    private let keyTransport: ZoteroNotesAPI.Transport
    private let defaults: UserDefaults
    private let notesSync: ZoteroNoteSync?
    private let pdfProbe: PDFStatusProbe
    /// Bumped by each opening's checks; only the newest run clears the marks it leaves, so a closed visit whose last
    /// checks drain late never wipes a newer visit's.
    private var pdfCheckRun = 0
    private var storeForRecords: SQLiteSessionStore?
    /// Bumped by each read of the stored lists; only the newest read publishes, so a slow older read never wins.
    private var readGeneration = 0
    /// The key, read from the Keychain once, off the main thread (`loadCredentials`), and kept in step with Connect and
    /// Disconnect, so a refresh or an Add never reads the Keychain on the main thread.
    private var apiKey: String?
    /// That one Keychain read, started by `init`; every entry point that needs the key awaits it.
    private var credentialsLoad: Task<Void, Never>?
    /// Bumped by Connect, the quiet check and Disconnect, so a Keychain read that finishes after one of them never
    /// overwrites its answer.
    private var connectionGeneration = 0

    /// - Parameters:
    ///   - keyTransport: the key check's transport; nil uses `transport`'s replies when a test passes one, else the
    ///     live session.
    ///   - notesSync: told of every connection change; nil in tests that don't send notes.
    init(
        credentials: ZoteroCredentialStore = .keychain, transport: PaperTransport? = nil, pdfProbe: PDFStatusProbe? = nil,
        keyTransport: ZoteroNotesAPI.Transport? = nil, defaults: UserDefaults = .standard, notesSync: ZoteroNoteSync? = nil
    ) {
        self.credentials = credentials
        self.transport = transport ?? PaperSourceSession.transport
        self.pdfProbe = pdfProbe ?? PaperSourceSession.pdfProbe
        self.keyTransport = keyTransport ?? transport.map(Self.notesTransport(from:)) ?? PaperSourceSession.keyTransport
        self.defaults = defaults
        self.notesSync = notesSync
        notesSync?.checkKeyIfUnknown = { [weak self] in await self?.checkKeyIfUnknown() }
        // No Keychain read on the main thread: the kept connection is read off it and published when it arrives.
        credentialsLoad = Task { [weak self] in await self?.readKeptConnection() }
    }

    /// The connection kept from the last run, once it has been read from the Keychain (off the main thread).
    func loadCredentials() async {
        await credentialsLoad?.value
    }

    private func readKeptConnection() async {
        let credentials = credentials, generation = connectionGeneration
        let kept = await Task.detached(priority: .userInitiated) { () -> (connection: ZoteroConnection, key: String)? in
            guard let connection = credentials.connection(), let key = credentials.apiKey() else { return nil }
            return (connection, key)
        }.value
        guard generation == connectionGeneration, let kept else { return }
        connection = kept.connection
        apiKey = kept.key
        keyAccess = ZoteroNoteSync.storedAccess(in: defaults)
    }

    /// A paper transport's replies as the notes API reads them, so a test's one set of replies answers the key check.
    private nonisolated static func notesTransport(from transport: @escaping PaperTransport) -> ZoteroNotesAPI.Transport {
        { request in
            let reply = try await transport(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)
            else { throw URLError(.badServerResponse) }
            return (reply.data, response)
        }
    }

    var visibleRows: [PaperSourceRow] { PaperSourceRow.visible(records) }
    var quietRows: [PaperSourceRow] { PaperSourceRow.quiet(records) }

    func record(id: String) -> PaperSourceRecord? { records.first { $0.id == id } }

    private func following(_ store: SQLiteSessionStore) -> PaperSourceFollowing {
        PaperSourceFollowing(store: store, fetcher: PaperSourceFetcher(transport: transport))
    }

    private var fetcher: PaperSourceFetcher { PaperSourceFetcher(transport: transport) }

    // MARK: Reading the stored lists

    /// Reads the stored lists once per store, off the main thread.
    func load(model: Gate1AppModel) async {
        await loadCredentials()
        // No store: there are no lists to read, and Following mustn't wait for them.
        guard let store = model.store else { loaded = true; return }
        if loaded, storeForRecords === store { return }
        await reload(store: store)
    }

    private func reload(store: SQLiteSessionStore) async {
        readGeneration += 1
        let generation = readGeneration
        let read = await Task.detached(priority: .userInitiated) { (try? store.loadPaperSources()) ?? [] }.value
        guard generation == readGeneration else { return }
        storeForRecords = store
        if read != records { records = read }
        loaded = true
    }

    /// Following opened or was pulled: read the lists that are due, one at a time (Zotero asks for no more than four
    /// requests at once). A failure keeps the last snapshot; Following stays quiet about it, and the list's own screen
    /// says why (offline, a key Zotero no longer accepts). `only` limits a pull on one list's screen to that list.
    func refresh(model: Gate1AppModel, pulled: Bool, only id: String? = nil) async {
        await load(model: model)
        guard let store = model.store, !isRefreshing else { return }
        let candidates = id.map { id in records.filter { $0.id == id } } ?? records
        let due = PaperSourceFollowing.due(candidates, connectedUserID: connection?.userID, now: Date(), pulled: pulled)
        guard !due.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let following = following(store)
        let key = apiKey
        for record in due {
            let result = await Task.detached(priority: .utility) {
                await following.refresh(record, apiKey: record.source.needsZoteroKey ? key : nil, now: Date())
            }.value
            switch result {
            case .success: refreshProblems[record.id] = nil
            case .failure(let problem): refreshProblems[record.id] = problem
            }
        }
        await reload(store: store)
    }

    /// The line a list's screen shows above its papers when its last read failed: the Design's offline line, or the
    /// fetch problem's own words ("Zotero didn't accept that key." after a key is revoked).
    func refreshProblemLine(id: String) -> String? {
        guard let problem = refreshProblems[id] else { return nil }
        if problem == .offline { return PaperSourceScreen.offlineSnapshotLine }
        return problem.message(zoteroConnected: connection != nil, provider: record(id: id)?.source.provider ?? .zotero)
    }

    // MARK: Follow

    /// The line under the field when a pasted link is a list of shows rather than a reading list.
    static let showListLinkLine = "That's a list of shows. Paste it on Following's + to add it."

    enum FollowResult: Equatable {
        case followed
        /// The line under the field (none when the app already said why); the field keeps the text.
        case problem(String?)
    }

    /// Follow on the Follow papers screen. A link that is not a reading list goes to today's feed follow unchanged.
    func follow(pasted: String, model: Gate1AppModel) async -> FollowResult {
        await loadCredentials()
        guard let store = model.store else { return .problem("Couldn't save that. Try again.") }
        let following = following(store)
        let key = apiKey
        let connected = connection != nil
        let outcome = await Task.detached(priority: .userInitiated) {
            await following.follow(pasted: pasted, apiKey: key, zoteroConnected: connected, now: Date())
        }.value
        switch outcome {
        case .notAPaperLink:
            model.followedSourceURL = pasted
            switch await model.followTypedLink() {
            case .followed: return .followed
            case .needsChoice: return .problem(Gate1AppModel.chooseFeedMessage)
            case .stopped(let line): return .problem(line)
            // A link to a list of shows (#4046) opens its "Add <list>" preview from Following's plus, not here.
            case .list: return .problem(Self.showListLinkLine)
            // A club invite opened Join (#1799); the papers screen has nothing left to do.
            case .club: return .problem(nil)
            }
        case .rejected(let line):
            return .problem(line)
        case .alreadyFollowing(let record):
            await reload(store: store)
            model.reportConfirmation("You already follow \(record.title).", naming: record.title)
            return .followed
        case .followed(let record):
            await reload(store: store)
            announceFollowed(record, model: model)
            return .followed
        }
    }

    /// A collection picked from Your collections, or the whole library.
    func follow(collection: ZoteroCollection?, model: Gate1AppModel) async -> FollowResult {
        await loadCredentials()
        guard let connection, let store = model.store else { return .problem(PaperFetchProblem.keyRefused.message(zoteroConnected: false)) }
        let source = PaperSource.zoteroUser(userID: connection.userID, collectionKey: collection?.key)
        let following = following(store)
        let key = apiKey
        let outcome = await Task.detached(priority: .userInitiated) {
            await following.follow(source: source, link: source.pageURL().absoluteString, apiKey: key, zoteroConnected: true, now: Date())
        }.value
        switch outcome {
        case .followed(let record):
            await reload(store: store)
            announceFollowed(record, model: model)
            return .followed
        case .alreadyFollowing:
            return .followed
        case .rejected(let line):
            return .problem(line)
        case .notAPaperLink:
            return .problem(PaperFetchProblem.unreachable.message(zoteroConnected: true))
        }
    }

    /// "Following PHIL 330 readings." with Undo, as following a show does.
    private func announceFollowed(_ record: PaperSourceRecord, model: Gate1AppModel) {
        let id = record.id
        model.presentFeedback(UserFeedbackEvent(
            kind: .success,
            message: "Following \(record.title).",
            action: UserFeedbackEvent.Action(
                title: FollowingDismissMessages.undoTitle,
                accessibilityLabel: "Undo following \(record.title)",
                identifier: "papers.follow.undo",
                perform: { [weak self, weak model] in
                    guard let self, let model else { return }
                    Task { await self.unfollow(id: id, model: model, offerUndo: false) }
                }
            )
        ).naming(record.title))
    }

    // MARK: The list's own screen

    func markOpened(id: String, model: Gate1AppModel) async {
        guard let store = model.store else { return }
        let following = following(store)
        _ = await Task.detached(priority: .utility) { try? following.markOpened(id: id, now: Date()) }.value
        await reload(store: store)
    }

    func setQuiet(id: String, _ quiet: Bool, model: Gate1AppModel) async {
        guard let store = model.store else { return }
        let following = following(store)
        _ = await Task.detached(priority: .userInitiated) { try? following.setQuiet(id: id, quiet) }.value
        await reload(store: store)
    }

    /// Unfollow leaves every added paper in the Library; the banner offers Undo.
    func unfollow(id: String, model: Gate1AppModel, offerUndo: Bool = true) async {
        guard let store = model.store else { return }
        let following = following(store)
        let removed = await Task.detached(priority: .userInitiated) { try? following.unfollow(id: id) }.value
        await reload(store: store)
        guard offerUndo, let removed else { return }
        model.presentFeedback(UserFeedbackEvent(
            kind: .success,
            message: FollowListWords.unfollowedBanner(showTitle: removed.title, wasInAList: false),
            action: UserFeedbackEvent.Action(
                title: FollowingDismissMessages.undoTitle,
                accessibilityLabel: FollowingRowActions.undoUnfollowAccessibilityLabel(showTitle: removed.title),
                identifier: "papers.unfollow.undo",
                perform: { [weak self, weak model] in
                    guard let self, let model, let store = model.store else { return }
                    let following = self.following(store)
                    Task {
                        _ = await Task.detached(priority: .userInitiated) { try? following.restore(removed) }.value
                        await self.reload(store: store)
                    }
                }
            )
        ).naming(removed.title))
    }

    /// The Library's DOI and address index, built off the main thread when a list's screen opens.
    func libraryIndex(model: Gate1AppModel) async -> PaperLibraryIndex? {
        guard let store = model.store else { return nil }
        return await Task.detached(priority: .userInitiated) {
            PaperLibraryIndex(items: (try? store.listItems()) ?? [])
        }.value
    }

    func rows(for record: PaperSourceRecord, index: PaperLibraryIndex?) -> [PaperSourceScreen.Row] {
        PaperSourceScreen.rows(record: record, index: index, added: added, adding: adding, pdfFailed: pdfFailed,
                               connectedUserID: connection?.userID, pdfAvailability: pdfAvailability)
    }

    // MARK: PubMed PDF checks (#5415)

    /// A drawn row joins this opening's check queue: its badge reads "Checking for PDF…" from now on. False when the
    /// row doesn't need a check (not PubMed's open-data bucket, in the Library, or already answered this run).
    func markChecking(_ row: PaperSourceScreen.Row) -> Bool {
        guard PubMedPDFAvailability.needsCheck(row.entry, inLibrary: row.isInLibrary, answers: pdfAvailability),
              let key = PubMedPDFAvailability.checkKey(for: row.entry) else { return false }
        pdfAvailability[key] = .checking
        return true
    }

    /// Runs one opening's checks until the screen's task ends: 4 at a time, 50 per opening, off the main actor. When
    /// it ends, papers still marked checking go back to having no answer, so a later opening checks them again.
    func runPDFChecks(drawn: AsyncStream<PaperEntry>) async {
        pdfCheckRun += 1
        let run = pdfCheckRun
        let queue = PDFCheckQueue(probe: pdfProbe)
        await queue.run(drawn: drawn) { [weak self] key, answer in
            await self?.settle(key, answer)
        }
        guard run == pdfCheckRun else { return }
        pdfAvailability = pdfAvailability.filter { $0.value != .checking }
    }

    private func settle(_ key: String, _ answer: PDFAvailability?) {
        pdfAvailability[key] = answer
    }

    // MARK: Add

    /// Add on one paper: its PDF, else its abstract as a short text item; never playback, never a second copy. Two taps
    /// import once.
    func add(_ entry: PaperEntry, model: Gate1AppModel) async {
        await loadCredentials()
        guard !adding.contains(entry.id), added[entry.id] == nil else { return }
        var entry = entry
        if entry.zoteroUserID == nil || entry.zoteroUserID != connection?.userID { entry.storedPDFReachable = false }
        adding.insert(entry.id)
        defer { adding.remove(entry.id) }
        let citation: @Sendable (PDFBibliography?) -> PDFBibliography? = { [entry] extracted in
            PaperCitation.merged(extracted: extracted, entry: entry)
        }
        let checkKey = PubMedPDFAvailability.checkKey(for: entry)
        var route = PaperEntryImportRoute.route(for: entry, existingItemId: nil,
                                                availability: checkKey.flatMap { pdfAvailability[$0] })
        var pdfFailedFirst = false
        /// A PubMed PDF that failed is checked once, on this tap, so the message says why (#5415).
        var probed: PDFAvailability?
        while true {
            switch route {
            case .inLibrary(let itemId):
                added[entry.id] = itemId
                return
            case .pdf(let url):
                if let itemId = try? await model.importRemotePDFInBackground(url: url, onboardingSteps: [.addedOwnSource], fallbackTitle: entry.title, bibliography: citation) {
                    added[entry.id] = itemId
                    model.reportConfirmation(PaperAddMessage.added(title: entry.title), naming: entry.title)
                    return
                }
                pdfFailedFirst = true
                if let checkKey {
                    probed = await PubMedPDFAvailability.checkAfterFailedAdd(entry, probe: pdfProbe)
                    if let keep = PubMedPDFAvailability.answerToKeep(afterFailedAdd: probed) { pdfAvailability[checkKey] = keep }
                }
                route = PaperEntryImportRoute.afterPDFFailed(for: entry, failed: route)
            case .storedPDF(let attachmentKey):
                if let itemId = await addStoredPDF(entry: entry, attachmentKey: attachmentKey, citation: citation, model: model) {
                    added[entry.id] = itemId
                    model.reportConfirmation(PaperAddMessage.added(title: entry.title), naming: entry.title)
                    return
                }
                pdfFailedFirst = true
                route = PaperEntryImportRoute.afterPDFFailed(for: entry)
            case .abstract:
                guard let itemId = await addAbstract(entry, model: model) else {
                    model.reportFailure("Couldn't add “\(entry.title)”.")
                    return
                }
                added[entry.id] = itemId
                model.reportConfirmation(pdfFailedFirst
                    ? PaperAddMessage.abstractAddedAfterPDFFailed(provider: entry.provider, probed: probed)
                    : PaperAddMessage.added(title: entry.title), naming: entry.title)
                return
            case .open:
                if pdfFailedFirst {
                    pdfFailed.insert(entry.id)
                    model.reportFailure(PaperAddMessage.couldNotGetPDF)
                }
                return
            }
        }
    }

    /// A PDF stored in the listener's own library, fetched with their key (only for a paper of that same user's
    /// library), then imported like any PDF. It is kept under the paper's own address, never the API's, which names
    /// the user ID (#853), and titled with the paper when the PDF names no title.
    private func addStoredPDF(entry: PaperEntry, attachmentKey: String,
                              citation: @escaping @Sendable (PDFBibliography?) -> PDFBibliography?,
                              model: Gate1AppModel) async -> String? {
        guard let connection, connection.userID == entry.zoteroUserID, let key = apiKey,
              let keptAs = entry.storedPDFSourceURL else { return nil }
        let url = ZoteroPaperAPI.fileURL(userID: connection.userID, attachmentKey: attachmentKey)
        let request = ZoteroPaperAPI.request(url, apiKey: key)
        guard let reply = try? await transport(request), (200..<300).contains(reply.status) else { return nil }
        return try? await model.importDownloadedPDF(reply.data, sourceURL: keptAs, fallbackTitle: entry.title,
                                                    onboardingSteps: [.addedOwnSource], bibliography: citation)
    }

    /// The abstract as a short text item titled with the paper, whose source line says "Abstract".
    private func addAbstract(_ entry: PaperEntry, model: Gate1AppModel) async -> String? {
        guard let store = model.store,
              let item = AbstractItemBuilder.item(for: entry, itemId: "paper-\(UUID().uuidString.lowercased())", createdAt: Date())
        else { return nil }
        let saved = await Task.detached(priority: .userInitiated) { () -> Bool in
            do { try store.saveItem(item); return true } catch { return false }
        }.value
        guard saved else { return nil }
        _ = try? await model.reloadLibraryRowsOffMain(store: store)
        model.hangTelemetry.labels.scoped("paperSource.addAbstract") {
            model.scheduleTextAudioPrewarmIfNeeded(itemId: item.id)
            model.markOnboardingSteps([.addedOwnSource])
        }
        return item.id
    }

    // MARK: Settings › Zotero

    /// Connect takes the key alone (#4342): Zotero's key check says whose it is and what it may do, so a wrong key is
    /// never stored. Collections load after it; if they fail, the connection stays and Follow papers says why. Returns
    /// the line the page shows under the key panel, or nil when connected.
    func connect(apiKey typed: String) async -> String? {
        await checkAndKeep(apiKey: typed)
    }

    /// "Use a key that can write" and "Use another key": the same check. A key that can add notes turns sending on,
    /// through the first-send question (Design, Build decision 6). A different account gets its own ledger.
    func replaceKey(_ typed: String) async -> String? {
        if let problem = await checkAndKeep(apiKey: typed) { return problem }
        if keyAccess?.canSendNotes == true { notesSync?.setEnabled(true) }
        return nil
    }

    private func checkAndKeep(apiKey typed: String) async -> String? {
        await loadCredentials()
        let key: String
        switch ZoteroConnectionInput.validate(apiKey: typed) {
        case .failure(let problem): return problem.message
        case .success(let value): key = value
        }
        let transport = keyTransport
        let checked = await Task.detached(priority: .userInitiated) { () -> Result<ZoteroKeyAccess, ZoteroAPIError> in
            do { return .success(try await ZoteroNotesAPI.checkKey(key, transport: transport)) } catch {
                return .failure(error as? ZoteroAPIError ?? .unreadableReply)
            }
        }.value
        let access: ZoteroKeyAccess
        switch checked {
        case .failure(let error): return Self.connectProblem(error)
        case .success(let value): access = value
        }
        // Kept and read back off the main thread. An empty value deletes the entry, so reading the key back is how a
        // failed Keychain write shows. A replacement that doesn't read back puts the working key back (its user ID and
        // name with it), so the page, the sync and the Keychain go on agreeing on it.
        let credentials = credentials
        let new = ZoteroKeptCredentials(userID: access.userID, apiKey: key, libraryName: access.username)
        let previous = connection.flatMap { connection in
            apiKey.map { ZoteroKeptCredentials(userID: connection.userID, apiKey: $0, libraryName: connection.libraryName) }
        }
        let kept = await Task.detached(priority: .userInitiated) {
            credentials.keep(new, replacing: previous)
        }.value
        switch kept {
        case .kept:
            break
        case .restoredPrevious:
            // In-memory state already matches the key that went back.
            return Self.keychainProblem
        case .cleared:
            // Nothing is in the Keychain (cleared off the main thread): the page and the sync say not connected too.
            if previous != nil { forgetConnection() }
            return Self.keychainProblem
        }
        connectionGeneration += 1
        let accountChanged = connection?.userID != access.userID
        self.apiKey = key
        refreshProblems = [:]
        keyCheckLine = nil
        connection = ZoteroConnection(userID: access.userID, libraryName: access.username)
        keyAccess = access
        ZoteroNoteSync.store(access: access, in: defaults)
        notesSync?.connectionChanged(apiKey: key, userID: access.userID, access: access)
        if accountChanged { collections = [] }
        collectionsProblem = nil
        await loadCollections()
        return nil
    }

    static let keychainProblem = "The key couldn\u{2019}t be saved securely."
    static let refusedKeyLine = "Zotero didn\u{2019}t accept that key. Check that you copied all of it."

    /// The line under Connect's key panel for a key check that failed.
    static func connectProblem(_ error: ZoteroAPIError) -> String {
        switch error {
        case .keyRefused: return refusedKeyLine
        case .offline: return "You\u{2019}re offline. Connect when you\u{2019}re back online."
        case .http(let code): return "Zotero returned an error (HTTP \(code)). Try again in a moment."
        case .rateLimited: return "Zotero returned an error (HTTP 429). Try again in a moment."
        case .preconditionFailed: return "Zotero returned an error (HTTP 412). Try again in a moment."
        case .notFound: return "Zotero returned an error (HTTP 404). Try again in a moment."
        case .unreadableReply: return "Zotero returned an error. Try again in a moment."
        }
    }

    /// A key kept from before #4342 has no known access: it is checked once, quietly, when the Zotero page opens or the
    /// sync starts. 403 removes the key; offline or another error leaves it for the next open or start.
    func checkKeyIfUnknown() async {
        await loadCredentials()
        guard let key = apiKey, connection != nil, keyAccess == nil, !isCheckingKey else { return }
        isCheckingKey = true
        defer { isCheckingKey = false }
        let transport = keyTransport
        let checked = await Task.detached(priority: .utility) { () -> Result<ZoteroKeyAccess, ZoteroAPIError> in
            do { return .success(try await ZoteroNotesAPI.checkKey(key, transport: transport)) } catch {
                return .failure(error as? ZoteroAPIError ?? .unreadableReply)
            }
        }.value
        // A Connect or Disconnect that finished first has the newer answer.
        guard apiKey == key, keyAccess == nil else { return }
        switch checked {
        case .success(let access):
            keyCheckLine = nil
            keyAccess = access
            ZoteroNoteSync.store(access: access, in: defaults)
            connectionGeneration += 1
            // The Keychain writes go off the main thread; the published connection is the answer meanwhile.
            let credentials = credentials
            let name = access.username.flatMap { $0 != connection?.libraryName ? $0 : nil }
            let movedUserID = access.userID != connection?.userID ? access.userID : nil
            if name != nil || movedUserID != nil {
                Task.detached(priority: .utility) {
                    if let name { credentials.save(name, "libraryName") }
                    if let movedUserID { credentials.save(String(movedUserID), "userID") }
                }
            }
            connection = ZoteroConnection(userID: access.userID, libraryName: access.username ?? connection?.libraryName)
            notesSync?.connectionChanged(apiKey: key, userID: access.userID, access: access)
        case .failure(.keyRefused):
            disconnect()
            keyCheckLine = Self.refusedKeyLine
        case .failure(.offline):
            keyCheckLine = "Can\u{2019}t check the key while offline."
        case .failure(.http(let code)):
            keyCheckLine = "Couldn\u{2019}t check the key (HTTP \(code)). Try again in a moment."
        case .failure(.rateLimited):
            keyCheckLine = "Couldn\u{2019}t check the key (HTTP 429). Try again in a moment."
        case .failure:
            keyCheckLine = "Couldn\u{2019}t check the key. Try again in a moment."
        }
    }

    /// Disconnect forgets the key and its access, and turns sending off. Lists already followed from the library stay,
    /// with their last papers, and are read again once it is connected again; notes already in Zotero stay, and so
    /// does the ledger of what was sent (one per user ID).
    func disconnect() {
        credentials.clear()
        forgetConnection()
    }

    /// Disconnect's state, sync and defaults, for a Keychain already cleared.
    private func forgetConnection() {
        connectionGeneration += 1
        apiKey = nil
        connection = nil
        collections = []
        collectionsProblem = nil
        keyAccess = nil
        keyCheckLine = nil
        ZoteroNoteSync.store(access: nil, in: defaults)
        defaults.removeObject(forKey: ZoteroNoteSync.refusedKeyDigestKey)
        defaults.set(false, forKey: ZoteroNoteSync.enabledKey)
        notesSync?.connectionChanged(apiKey: nil, userID: nil, access: nil)
    }

    /// "Your collections" on Follow papers.
    func loadCollections() async {
        await loadCredentials()
        guard let connection, let key = apiKey, !isLoadingCollections else { return }
        isLoadingCollections = true
        defer { isLoadingCollections = false }
        let fetcher = fetcher
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(String?, [ZoteroCollection]), PaperFetchProblem> in
            do { return .success(try await fetcher.collections(userID: connection.userID, apiKey: key)) } catch { return .failure(error as? PaperFetchProblem ?? .unreachable) }
        }.value
        switch result {
        case .success(let (_, found)):
            collections = found
            collectionsProblem = nil
        case .failure(let problem):
            collectionsProblem = problem.message(zoteroConnected: true)
        }
    }
}
