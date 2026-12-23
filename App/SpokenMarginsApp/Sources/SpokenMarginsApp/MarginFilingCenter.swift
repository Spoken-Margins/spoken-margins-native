import Foundation
import SessionKit

/// Files each of the listener's Margins in a project (#6061).
///
/// It asks the on-device model which project fits each Margin as its words arrive, keeps the answers and the listener's
/// filings in `MarginFilings.json`, and tells delivery which project notes to rebuild. A suggestion delivers nothing:
/// only File all or a pick in a chip's menu files a Margin. Nothing here touches the network; the only model it can reach
/// is the `LocalFoundationModelClient` it is given.
///
/// It is its own object, not part of `Gate1AppModel` (AGENTS.md, "Don't grow Gate1AppModel"): the model only hands it
/// the Margin rows it already builds, and the views observe it directly.
@MainActor
final class MarginFilingCenter: ObservableObject {
    static let shared = MarginFilingCenter()

    @Published private(set) var book = MarginFilingBook()
    /// The listener's projects, in their order: grown notes folders with "only Margins filed here".
    @Published private(set) var projects: [GrownNotesDestination] = []

    private var store: MarginFilingStore?
    /// False until `MarginFilings.json` has been read, and for good when it exists but can't be read: nothing is filed or
    /// saved until then, so the listener's filings are never replaced by an empty book.
    private var canSave = false
    private var client: (any LocalFoundationModelClient)?
    private(set) weak var output: MarginOutputCoordinator?
    private var confirm: ((String, (@MainActor () -> Void)?) -> Void)?
    var conditions: () -> MarginTidyConditions = { MarginTidyConditions.currentDevice() }

    /// Every one of the listener's own Margins, as the model last built them.
    private var rows: [String: MarginRow] = [:]
    /// The model has handed over its Margin rows at least once, so `rows` is every Margin, not none yet.
    private var rowsRead = false
    private var rowOrder: [String] = []
    /// Older Margins shown on screen: asked about even though they predate the first project.
    private var shown: Set<String> = []
    private var asking: Task<Void, Never>?
    /// The projects told before `configure`: held, so a test library never saves into the listener's file.
    private var pendingProjects: [GrownNotesDestination]?
    /// Whether the phone's model can answer now. Saved suggestions show only while it can (#6061: "On a phone without
    /// it, nothing breaks and no suggestion appears"), so turning Apple Intelligence off hides them.
    @Published private(set) var modelReady = false
    /// Saves run one after another, so an older snapshot never lands after a newer one.
    private static let saveQueue = DispatchQueue(label: "MarginFilingCenter.save", qos: .utility)

    private(set) var isConfigured = false
    /// Thermal and Low Power Mode changes, which can let the phone ask again (`configure`).
    private var systemObservers: [NSObjectProtocol] = []
    /// The file has been read: projects told before then wait, so a removal is never applied to an empty book.
    private var isLoaded = false

    /// Called once the app model exists. `storeURL` is a test library's own file, so a test never reads or writes the
    /// listener's filings.
    func configure(
        client: any LocalFoundationModelClient, output: MarginOutputCoordinator, storeURL: URL? = nil,
        confirm: @escaping (String, (@MainActor () -> Void)?) -> Void
    ) {
        isConfigured = true
        let store = storeURL.map { MarginFilingStore(fileURL: $0) }
            ?? (try? MarginFilingStore(fileURL: MarginFilingStore.defaultFileURL()))
        self.store = store
        self.client = client
        self.output = output
        self.confirm = confirm
        // Low Power Mode off, or the phone cooled: Margins counted as waiting are asked about now (audit on 19c0792).
        for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            systemObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.askSoon() }
            })
        }
        guard let store else {
            // No Application Support: nothing can be read or saved. Projects show, but nothing is filed and their
            // delivery keeps waiting (`isBookRead` stays false), so no note is ever rebuilt from an empty book.
            isLoaded = true
            if let pending = pendingProjects { pendingProjects = nil; setProjects(pending) }
            output?.deliverSoon() // the every-Margin folders don't wait for filings that can never be read
            return
        }
        // Read off the main thread (scripts/main_thread_reads.py); filing and asking start once it is in.
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { () -> MarginFilingBook? in try? store.load() }.value
            self?.finishLoad(read)
        }
    }

    private func finishLoad(_ read: MarginFilingBook?) {
        isLoaded = true
        if let read {
            book = read
            canSave = true
        }
        if let pending = pendingProjects {
            pendingProjects = nil
            setProjects(pending)
        }
        // Project delivery waited for this read (`MarginProjectDelivery`); it runs now. A file that couldn't be read
        // keeps it waiting, so the project notes stay as they are.
        if isBookRead { output?.filingsRead() } else { output?.deliverSoon() }
        askSoon()
    }

    /// The listener's filings are in memory: `MarginFilings.json` was read, or there was none yet. False on a cold launch
    /// until then, and for good when the file exists but can't be read. Project delivery waits while it is false.
    var isBookRead: Bool { isLoaded && canSave }
    /// The read is over and gave nothing to go by, for good: only project notes keep waiting on it.
    var isBookUnreadable: Bool { isLoaded && !canSave }

    private func save() {
        guard canSave, let store else { return }
        let snapshot = book
        Self.saveQueue.async { try? store.save(snapshot) }
    }

    // MARK: - What the views read

    var hasProjects: Bool { !projects.isEmpty }

    func projectName(_ id: String) -> String? { projects.first { $0.id == id }?.name }

    /// The chip's state for one of the listener's own Margins, with a removed project read as none.
    func chipState(_ marginID: String) -> MarginFiling.ChipState {
        switch book.chipState(marginID) {
        case .suggested(let id) where !modelReady || projectName(id) == nil: return .none
        case .filed(let id) where projectName(id) == nil: return .none
        case let state: return state
        }
    }

    func bar(for marginIDs: [String]) -> MarginFilingBar? {
        guard hasProjects, modelReady else { return nil }
        return MarginFilingBar.decide(book: book, shown: marginIDs, projects: projects.map { (id: $0.id, name: $0.name) })
    }

    /// Each open screen's File all bar hold (#6478), by screen. Kept here, not in the bar's own `@State`, because the
    /// bar sits in a `LazyVStack` that drops its views' state when they scroll far away: a hold made again on the way
    /// back would let a bar arrive or leave on its own. A screen forgets its holds when it closes (`screenLeft`).
    /// Not published: a change to it alone needs no redraw.
    private var barHolds: [String: MarginFilingBarHold] = [:]
    /// Each open screen's chips: whether they show this visit, decided when the screen first draws one. On a cold launch
    /// the projects arrive after the Margins tab is drawn; chips appearing then would push every row down (audit on
    /// 6b28604). A project the listener adds shows chips at once (`listenerAddedProject`): the listener caused it.
    private var chipHolds: [String: Bool] = [:]

    /// What the bar on `screen` draws now. The first call for a screen decides whether its bar has room this visit.
    func barDisplay(screen: String, marginIDs: [String]) -> MarginFilingBarHold.Display {
        let current = bar(for: marginIDs)
        let waiting = waitingCount(marginIDs)
        let hold = barHolds[screen] ?? MarginFilingBarHold(appearing: current, waiting: waiting)
        barHolds[screen] = hold
        return hold.display(current: current, waiting: waiting)
    }

    /// Shown Margins still waiting for the phone's suggestion: none while the model can't run, since none will come.
    private func waitingCount(_ marginIDs: [String]) -> Int {
        // The model's availability is read here, not `modelReady`, which is set only once asking starts: on a cold launch
        // the screen draws first. Before the filings file is read every Margin counts as waiting; a file that can't be
        // read never gets asks, so nothing waits. Once it is read, only Margins the phone will ask about count
        // (`willAsk`): an older Margin whose chip never drew in the lazy list is never asked, so it never waits.
        guard hasProjects, client?.availability().isAvailable == true, !isLoaded || canSave, conditions().allowsModel
        else { return 0 }
        let key = MarginProjectSuggestion.projectsKey(projects.map {
            MarginProjectSuggestion.Candidate(id: $0.id, name: $0.name, note: $0.filingNote)
        })
        let askable = Set(marginIDs.filter { id in
            guard let row = rows[id], MarginProjectSuggestion.usableWords(Self.words(of: row)) != nil else { return false }
            return !isLoaded || book.willAsk(createdAt: row.interjection.createdAt, shown: shown.contains(id))
        })
        return book.waitingForSuggestion(marginIDs, askable: askable, projectsKey: key)
    }

    /// Whether chips show on `screen` this visit, decided by the first chip the screen draws: a screen that drew with no
    /// projects yet keeps its chips off this visit, even if projects load later. Without a screen (a view not in a list)
    /// they follow the projects.
    func chipsShown(screen: String?) -> Bool {
        guard let screen else { return hasProjects }
        if let held = chipHolds[screen] { return held && hasProjects }
        chipHolds[screen] = hasProjects
        return hasProjects
    }

    /// The listener made a project (New Project in Settings or a chip's menu): chips show on every open screen.
    func listenerAddedProject() {
        for screen in chipHolds.keys { chipHolds[screen] = true }
        objectWillChange.send()
    }

    /// The listener tapped File all on `screen`: its bar and room go.
    func barFiledAll(screen: String, _ bar: MarginFilingBar) {
        barHolds[screen]?.listenerFiledAll()
        fileAll(bar)
    }

    /// The screen closed: its next visit decides again.
    func screenLeft(_ screen: String) {
        barHolds[screen] = nil
        chipHolds[screen] = nil
    }

    /// "Project · N filed": only Margins still in the Library count (audit on 6b28604: a deleted Margin was counted).
    func filedCount(_ projectID: String) -> Int {
        book.filedCount(project: projectID, live: rowsRead ? Set(rows.keys) : nil)
    }

    // MARK: - What the app tells it

    /// The projects changed (loaded, added, renamed, removed).
    func setProjects(_ all: [GrownNotesDestination]) {
        guard isConfigured, isLoaded else {
            pendingProjects = all
            return
        }
        let next = all.filter(\.filedOnly)
        let removed = Set(projects.map(\.id)).subtracting(next.map(\.id))
        if next != projects { projects = next }
        var changed = false
        if !next.isEmpty, book.startedAt == nil { book.startedAt = Date(); changed = true }
        for id in removed {
            let sessions = book.removeProject(id)
            output?.noteFilingChange(sessions: sessions)
            changed = true
        }
        if changed { save() }
        askSoon()
    }

    /// The listener's own Margin rows, rebuilt (a Margin saved, its words arrived, one deleted).
    func consider(_ marginRows: [MarginRow]) {
        var byID: [String: MarginRow] = [:]
        var order: [String] = []
        // Keyed by `MarginRow.id`, the session-scoped id: a Margin id alone repeats across listening passes.
        for row in marginRows where byID[row.id] == nil {
            byID[row.id] = row
            order.append(row.id)
        }
        rows = byID
        rowOrder = order
        rowsRead = true
        askSoon()
    }

    /// A chip appeared on screen: an older Margin is asked about too.
    func noteShown(_ marginID: String) {
        guard hasProjects, book.startedAt.map({ startedAt in (rows[marginID]?.interjection.createdAt ?? .distantFuture) < startedAt }) == true
        else { return }
        if shown.insert(marginID).inserted { askSoon() }
    }

    // MARK: - Filing

    /// A pick in a chip's menu: a project, or nil for "Not filed".
    func file(_ marginID: String, in projectID: String?) {
        guard canSave, let row = rows[marginID] else { return }
        let before = book.filing(marginID) ?? MarginFiling(marginID: marginID, sessionID: row.interjection.sessionId, itemID: row.interjection.itemId)
        let sessions = book.file(marginID: marginID, sessionID: row.interjection.sessionId, itemID: row.interjection.itemId, in: projectID)
        save()
        output?.noteFilingChange(sessions: sessions)
        let line = projectID.flatMap(projectName).map(MarginFilingWords.filedIn) ?? MarginFilingWords.unfiled
        confirm?(line) { [weak self] in self?.undo([before]) }
    }

    /// File all: every shown Margin with a suggestion the listener hasn't answered goes to its suggested project.
    func fileAll(_ bar: MarginFilingBar) {
        guard canSave else { return }
        let result = book.fileAllSuggested(bar.marginIDs)
        guard !result.undo.isEmpty else { return }
        save()
        output?.noteFilingChange(sessions: result.sessions)
        confirm?(MarginFilingWords.filedAll(result.undo.count)) { [weak self] in self?.undo(result.undo) }
    }

    private func undo(_ before: [MarginFiling]) {
        let sessions = book.restore(before)
        save()
        output?.noteFilingChange(sessions: sessions)
    }

    // MARK: - Asking the model

    private var candidates: [MarginProjectSuggestion.Candidate] {
        MarginProjectSuggestion.shown(projects.map { project in
            let examples = book.recentlyFiled(project: project.id, limit: MarginProjectSuggestion.examplesPerProject)
                .compactMap { rows[$0.marginID].flatMap { MarginProjectSuggestion.usableWords(Self.words(of: $0)) } }
            return MarginProjectSuggestion.Candidate(id: project.id, name: project.name, note: project.filingNote, examples: examples)
        })
    }

    static func words(of row: MarginRow) -> String? {
        let interjection = row.interjection
        return interjection.cleanedTranscript ?? interjection.transcript ?? interjection.displayText
    }

    /// The next Margins to ask about, oldest first: words the model can read, not asked against these projects, and
    /// made since the first project or shown on screen.
    private func nextToAsk(key: String) -> [MarginRow] {
        let due = rowOrder.compactMap { rows[$0] }.filter { row in
            let id = row.id
            guard book.needsAsk(id, projectsKey: key), MarginProjectSuggestion.usableWords(Self.words(of: row)) != nil else { return false }
            return book.willAsk(createdAt: row.interjection.createdAt, shown: shown.contains(id))
        }
        return Array(due.sorted { $0.interjection.createdAt < $1.interjection.createdAt }.prefix(MarginProjectSuggestion.asksPerPass))
    }

    /// Momentary ask failures in a row, for the wait before the next retry (`MarginProjectSuggestion.retryDelay`). Any
    /// answer resets it.
    private var failuresInARow = 0
    /// The retry after a momentary failure, waiting out its backoff. Kept apart from `asking`, so a Margin shown or
    /// added meanwhile is asked about at once, as before; only the self-scheduled retry waits.
    private var retry: Task<Void, Never>?

    private func askSoon() {
        let ready = client?.availability().isAvailable == true
        if ready != modelReady { modelReady = ready }
        guard asking == nil, hasProjects, canSave, let client else { return }
        guard client.availability().isAvailable else { return lookAgainWhileUnable() }
        retry?.cancel()
        retry = nil
        asking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let end = await self?.askPass() else { return }
            self?.asking = nil
            self?.passEnded(end)
        }
    }

    private func passEnded(_ end: MarginProjectSuggestion.PassEnd) {
        switch end {
        case .nothingDue:
            // Nothing left, or the phone can't ask now: then it looks again, so a Margin counted as waiting once it can
            // always has a pass coming (audit on 19c0792).
            lookAgainWhileUnable()
        case .capReached:
            // Margins may still be due: the next pass starts after the usual pause.
            askSoon()
        case .momentaryFailure:
            // Busy or rate limited: asked again after a backoff, not only when the rows next change (audit on d885302).
            failuresInARow += 1
            let delay = MarginProjectSuggestion.retryDelay(failuresInARow: failuresInARow)
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.retry = nil
                self?.askSoon()
            }
        }
    }

    /// Looks again in a row while the phone couldn't ask, for their slowing wait. An answer resets it: a pass that starts
    /// but can't ask (Low Power Mode, heat) leaves it, so the wait keeps slowing (audit on bc3f94d).
    private var unableLooksInARow = 0

    /// Whether the phone can ask the model now: the model ready, not in Low Power Mode, not hot.
    private var phoneCanAsk: Bool { client?.availability().isAvailable == true && conditions().allowsModel }

    /// Margins are due but the phone can't ask: a look again after a wait (`MarginProjectSuggestion.recheckWhileUnable`),
    /// since nothing says when the model becomes ready. A thermal or Low Power Mode change asks sooner (`configure`).
    private func lookAgainWhileUnable() {
        guard retry == nil, rowsRead, hasProjects, canSave else { return }
        let due = !nextToAsk(key: MarginProjectSuggestion.projectsKey(candidates)).isEmpty
        guard let wait = MarginProjectSuggestion.recheckWhileUnable(
            somethingDue: due, phoneCanAsk: phoneCanAsk, looksInARow: unableLooksInARow + 1)
        else { unableLooksInARow = 0; return }
        unableLooksInARow += 1
        retry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.retry = nil
            self?.askSoon()
        }
    }

    private struct Due {
        let row: MarginRow
        let words: String
        let projects: [MarginProjectSuggestion.Candidate]
        let key: String
    }

    private func nextDue() -> Due? {
        guard !Task.isCancelled, let client, conditions().allowsModel, client.availability().isAvailable else { return nil }
        let projects = candidates
        let key = MarginProjectSuggestion.projectsKey(projects)
        guard !projects.isEmpty, let row = nextToAsk(key: key).first,
              let words = MarginProjectSuggestion.usableWords(Self.words(of: row))
        else { return nil }
        return Due(row: row, words: words, projects: projects, key: key)
    }

    private func askPass() async -> MarginProjectSuggestion.PassEnd {
        guard let client else { return .nothingDue }
        return await MarginProjectSuggestion.runPass(
            next: { nextDue() },
            ask: { due in
                let title = due.row.itemTitle
                let words = due.words
                let projects = due.projects
                let prompt = await Task.detached(priority: .utility) {
                    MarginProjectSuggestion.prompt(itemTitle: title, words: words, projects: projects)
                }.value
                let outcome: MarginProjectSuggestion.Ask
                do {
                    outcome = .answered(MarginProjectSuggestion.parse(try await client.suggestMarginProject(prompt: prompt), projects: projects))
                } catch {
                    // An error the same words cause every time (an unsupported language, a reply that can't be decoded)
                    // is kept as none, so one such Margin never stops the asks after it (audit on d885302). Anything else
                    // (busy, rate limited, cancelled) keeps nothing, and the pass tries again later.
                    outcome = SceneSummaryLabeler.repeatsForTheSameText(error) ? .unanswerable : .momentaryFailure
                }
                // The projects may have changed while the model answered: the answer counts only against the list it saw.
                if outcome != .momentaryFailure, MarginProjectSuggestion.projectsKey(candidates) != due.key { return .projectsChanged }
                return outcome
            },
            record: { due, projectID in
                book.recordSuggestion(
                    marginID: due.row.id, sessionID: due.row.interjection.sessionId, itemID: due.row.interjection.itemId,
                    projectID: projectID, projectsKey: due.key)
                save()
                failuresInARow = 0
                unableLooksInARow = 0
            })
    }
}
