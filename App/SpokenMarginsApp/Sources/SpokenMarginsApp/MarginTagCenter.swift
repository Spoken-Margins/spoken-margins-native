import Foundation
import SessionKit
import UIKit

/// The vault's tags and note links on the listener's Margins (#6062).
///
/// It reads the vault's names and tags when the listener asks (never on a timer or in the background), keeps the
/// listener's picks in `MarginVaultTags.json`, asks the on-phone model for suggestions, and tells delivery to write.
/// Nothing here touches the network. Like `MarginFilingCenter`, it is its own object, not part of `Gate1AppModel`.
@MainActor
final class MarginTagCenter: ObservableObject {
    static let shared = MarginTagCenter()

    /// A read of a vault under way.
    struct Reading: Equatable {
        var vaultName: String
        var read: Int
        var total: Int
    }

    @Published private(set) var book = MarginVaultTags()
    @Published private(set) var index = VaultVocabularyIndex()
    @Published private(set) var reading: Reading?
    @Published private(set) var lastRead: Date?
    /// Set when only part of a vault can be read: the folder that is read.
    @Published private(set) var partialFolder: String?
    /// Why the vault couldn't be read, or why a chosen folder isn't the vault.
    @Published private(set) var problem: String?

    private(set) weak var output: MarginOutputCoordinator?
    private var client: (any LocalFoundationModelClient)?
    private var confirm: ((String, (@MainActor () -> Void)?) -> Void)?
    var conditions: () -> MarginTidyConditions = { MarginTidyConditions.currentDevice() }
    private(set) var isConfigured = false
    /// False until the tags file has been read, and for good when it can't be: nothing is changed or saved until then.
    private var isBookRead = false
    private var rows: [String: MarginRow] = [:]
    private var rowOrder: [String] = []
    private var readTask: Task<Void, Never>?
    private var asking: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    /// Whether chips show on a screen, decided once per visit (#6478).
    private var chipHolds: [String: Bool] = [:]

    func configure(
        client: any LocalFoundationModelClient, output: MarginOutputCoordinator,
        confirm: @escaping (String, (@MainActor () -> Void)?) -> Void
    ) {
        isConfigured = true
        self.client = client
        self.output = output
        self.confirm = confirm
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // A read stops when the app leaves the foreground and carries on the next time the picker opens.
            MainActor.assumeIsolated { self?.readTask?.cancel() }
        }
        Task { [weak self] in
            if let read = try? await output.vaultTagsStore.load() {
                self?.book = read
                self?.isBookRead = true
            }
            await self?.publishVocabulary()
            self?.askSoon()
        }
    }

    // MARK: - What the views read

    /// At least one folder writes into an Obsidian vault.
    var hasVault: Bool { output?.everyMarginFolders.contains(where: \.linksNotes) == true }

    func chipsShown(screen: String?) -> Bool {
        guard let screen else { return hasVault }
        if let held = chipHolds[screen] { return held && hasVault }
        chipHolds[screen] = hasVault
        return hasVault
    }

    func screenLeft(_ screen: String) { chipHolds[screen] = nil }

    func chipState(_ marginID: String) -> MarginVaultTags.ChipState {
        switch book.chipState(marginID) {
        case .suggested where client?.availability().isAvailable != true: return .none
        case let state: return state
        }
    }

    func words(_ marginID: String) -> String {
        rows[marginID].flatMap { MarginFilingCenter.words(of: $0) } ?? ""
    }

    /// The vault's name, for the search field and the read card.
    var vaultLabel: String? {
        let names = Set(index.vaultNames.values)
        return names.count == 1 ? names.first : nil
    }

    // MARK: - What the app tells it

    /// The listener's own Margin rows, rebuilt.
    func consider(_ marginRows: [MarginRow]) {
        var byID: [String: MarginRow] = [:]
        var order: [String] = []
        for row in marginRows where byID[row.id] == nil {
            byID[row.id] = row
            order.append(row.id)
        }
        rows = byID
        rowOrder = order
        askSoon()
    }

    // MARK: - Picking

    func add(_ picks: [VaultPick], to marginID: String, confirmed: Bool = true) {
        change(marginID, line: confirmed ? "Added to this Margin." : nil) { $0.add(picks, to: marginID) }
    }

    func remove(_ pick: VaultPick, from marginID: String, confirmed: Bool = true) {
        change(marginID, line: confirmed ? "Taken off." : nil) { $0.remove(pick.id, from: marginID) }
    }

    func notThese(_ marginID: String) {
        change(marginID, line: nil) { $0.notThese(marginID) }
    }

    private func change(_ marginID: String, line: String?, _ edit: @escaping @Sendable (inout MarginVaultTags) -> Void) {
        guard isBookRead, let output else { return }
        let before = book.margins[marginID]
        edit(&book)
        let store = output.vaultTagsStore
        Task {
            try? await store.update(edit)
            output.deliverSoon()
        }
        if let line {
            confirm?(line) { [weak self] in
                self?.change(marginID, line: nil) { $0.restore(before, for: marginID) }
            }
        }
    }

    // MARK: - Reading the vault

    /// The picker opened: the first time, the vault is read now; after that a list older than an hour is read again for
    /// next time, when the phone is up to it.
    func pickerOpened() {
        if lastRead == nil {
            readVaults()
        } else if let lastRead, Date().timeIntervalSince(lastRead) > 3_600, conditions().allowsModel {
            readVaults()
        }
    }

    /// Reads every vault a folder writes into, only the notes that changed since the last read.
    func readVaults() {
        guard readTask == nil, let output, hasVault else { return }
        readTask = Task { [weak self] in
            await self?.read(output)
            self?.reading = nil
            self?.readTask = nil
            await self?.publishVocabulary()
            self?.askSoon()
        }
    }

    private func read(_ output: MarginOutputCoordinator) async {
        let store = output.vaultVocabularyStore
        let saved = await store.vaults()
        var partial: String?
        var failure: String?
        var done: Set<String> = []
        for target in output.vaultReadTargets() {
            let chosen = saved.first { key, vault in
                vault.bookmark != nil && (VaultVocabulary.key(for: target.notesFolder) + "/").hasPrefix(key + "/")
            }
            var root = target.access
            var name = target.name
            var bookmark: Data?
            if let chosen, let data = chosen.value.bookmark, let url = output.resolveVaultBookmark(data) {
                root = url
                name = chosen.value.name
                bookmark = data
            }
            let access = root
            let notesFolder = target.notesFolder
            let insideVault = target.vaultName != nil && bookmark == nil
            let granted = access.startAccessingSecurityScopedResource()
            defer { if granted { access.stopAccessingSecurityScopedResource() } }
            // The vault's own top, when this folder's access can see it.
            let found = await Task.detached(priority: .utility) { () -> (root: URL, visible: Bool, readable: Bool) in
                let top = NotesPlace.vaultRoot(of: notesFolder)
                let visible = top.map { (VaultVocabulary.key(for: $0) + "/").hasPrefix(VaultVocabulary.key(for: access) + "/") } ?? false
                let readable = (try? FileManager.default.contentsOfDirectory(atPath: access.path)) != nil
                return (visible ? top! : access, visible, readable)
            }.value
            guard found.readable else {
                failure = "Couldn't read \(target.vaultName ?? name): the folder can't be opened."
                continue
            }
            if found.visible {
                name = found.root.lastPathComponent
            } else if insideVault {
                partial = access.lastPathComponent
                name = target.vaultName ?? name
            }
            let key = VaultVocabulary.key(for: found.root)
            guard done.insert(key).inserted else { continue }
            let previous = saved[key]?.files ?? [:]
            reading = Reading(vaultName: name, read: 0, total: 0)
            let readName = name
            let scanRoot = found.root
            let progress: @Sendable (Int, Int) -> Void = { [weak self] read, total in
                guard read % 25 == 0 || read == total else { return }
                Task { @MainActor [weak self] in
                    guard self?.readTask != nil else { return }
                    self?.reading = Reading(vaultName: readName, read: read, total: total)
                }
            }
            let scan = Task.detached(priority: .userInitiated) {
                VaultVocabulary.scan(root: scanRoot, previous: previous, shouldStop: { Task.isCancelled }, progress: progress)
            }
            let result = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            try? await store.set(
                .init(name: name, bookmark: bookmark, readAt: result.finished ? Date() : saved[key]?.readAt, files: result.files),
                key: key)
            await publishVocabulary()
        }
        partialFolder = partial
        problem = failure
    }

    private func publishVocabulary() async {
        guard let store = output?.vaultVocabularyStore else { return }
        let vaults = await store.vaults()
        lastRead = vaults.values.compactMap(\.readAt).max()
        index = await Task.detached(priority: .userInitiated) { VaultVocabularyIndex(vaults: vaults) }.value
    }

    /// The last vault folder was removed: the saved names and tags go with it.
    func forgetVocabulary() {
        readTask?.cancel()
        guard let store = output?.vaultVocabularyStore else { return }
        Task {
            try? await store.deleteAll()
            await publishVocabulary()
        }
    }

    /// "Choose My Vault": the listener picked a folder. It must be a vault holding a folder the notes go in.
    func chooseVault(_ picked: URL) {
        guard let output else { return }
        let granted = picked.startAccessingSecurityScopedResource()
        defer { if granted { picked.stopAccessingSecurityScopedResource() } }
        let targets = output.vaultReadTargets()
        let pickedKey = VaultVocabulary.key(for: picked) + "/"
        guard NotesPlace.isVault(picked),
              targets.contains(where: { (VaultVocabulary.key(for: $0.notesFolder) + "/").hasPrefix(pickedKey) }),
              let bookmark = output.makeVaultBookmark(picked) else {
            problem = "That isn't the vault \(partialFolder ?? "your notes folder") is in."
            return
        }
        problem = nil
        readTask?.cancel()
        let store = output.vaultVocabularyStore
        let name = picked.lastPathComponent
        Task {
            await readTask?.value
            try? await store.set(.init(name: name, bookmark: bookmark), key: VaultVocabulary.key(for: picked))
            readVaults()
        }
    }

    // MARK: - Suggestions

    private func nextToAsk() -> [MarginRow] {
        let due = rowOrder.compactMap { rows[$0] }.filter { row in
            book.neverAsked(row.id) && book.picks(row.id).isEmpty
                && MarginProjectSuggestion.usableWords(MarginFilingCenter.words(of: row)) != nil
        }
        return due.sorted { $0.interjection.createdAt < $1.interjection.createdAt }
    }

    /// Asks about Margins never asked, oldest first, after the project asks (#6061). A suggestion writes nothing.
    private func askSoon() {
        guard asking == nil, isBookRead, hasVault, !(index.tags.isEmpty && index.notes.isEmpty),
              client?.availability().isAvailable == true, conditions().allowsModel, !nextToAsk().isEmpty else { return }
        asking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await self?.askPass()
            self?.asking = nil
        }
    }

    private func askPass() async {
        guard let client, let output else { return }
        // The limit counts asks: Margins with nothing to ask about never hold up newer ones.
        var asked = 0
        for row in nextToAsk() where asked < MarginTagSuggestion.asksPerPass {
            guard !Task.isCancelled, conditions().allowsModel, client.availability().isAvailable,
                  let words = MarginProjectSuggestion.usableWords(MarginFilingCenter.words(of: row)) else { return }
            let index = index
            let mostPicked = book.mostPicked(limit: MarginTagSuggestion.maxMostPicked)
            let title = row.itemTitle
            let (candidates, prompt) = await Task.detached(priority: .utility) {
                let candidates = MarginTagSuggestion.candidates(words: words, itemTitle: title, index: index, mostPicked: mostPicked)
                return (candidates, MarginTagSuggestion.prompt(itemTitle: title, words: words, candidates: candidates))
            }.value
            var suggestions: [VaultPick] = []
            // Nothing in the vault matches: there is nothing to ask, so it isn't marked and a fresh read may match.
            guard !candidates.isEmpty else { continue }
            asked += 1
            do {
                suggestions = MarginTagSuggestion.parse(try await client.suggestMarginTags(prompt: prompt), candidates: candidates)
            } catch {
                // An error the same words cause every time is kept as none; anything else is tried again later.
                guard SceneSummaryLabeler.repeatsForTheSameText(error) else { return }
            }
            let id = row.id
            let answer = suggestions
            book.record(suggestions: answer, for: id)
            try? await output.vaultTagsStore.update { $0.record(suggestions: answer, for: id) }
        }
    }
}
