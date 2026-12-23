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
    /// Set when only part of a vault can be read: the folder that is read, and the vault it is in.
    @Published private(set) var partialFolder: String?
    private var partialVault: String?
    /// The vault a folder that can't be opened writes into.
    private var lostVault: String?
    private var saving: Task<Void, Never>?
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

    /// Delivery took tags back from a note: show them.
    func reloadBook() async {
        await saving?.value
        guard isBookRead, let output, let read = try? await output.vaultTagsStore.load() else { return }
        book = read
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

    /// The vault "Choose …" asks for.
    var vaultToChoose: String? { partialVault ?? lostVault ?? vaultLabel }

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
        // Saved in the order tapped, so a quick tick and untick can't land the other way round.
        let previous = saving
        saving = Task {
            await previous?.value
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
        if lastRead == nil || output?.vaultReadTargets().contains(where: { $0.access == nil }) == true {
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
        var failure: String?
        var lost: String?
        var done: Set<String> = []
        for target in output.vaultReadTargets() {
            // A vault the listener chose: the one holding this folder's notes, or by name when the folder can't be opened.
            let chosen = saved.first { key, vault in
                guard vault.bookmark != nil else { return false }
                guard let notes = target.notesFolder else { return vault.name == target.vaultName }
                return (VaultVocabulary.key(for: notes) + "/").hasPrefix(key + "/")
            }
            var root = target.access
            var name = target.name
            var bookmark: Data?
            if let chosen, let data = chosen.value.bookmark {
                if let url = output.resolveVaultBookmark(data) {
                    root = url
                    name = chosen.value.name
                    bookmark = data
                } else {
                    failure = "Couldn't read \(chosen.value.name): the folder can't be opened."
                    lost = chosen.value.name
                }
            }
            guard let access = root else {
                let vault = target.vaultName ?? target.name
                failure = target.failure.map {
                    $0 is MarginOutputCoordinator.NeedsFolderAccess
                        ? "Couldn't read \(vault): the folder can't be opened."
                        : ListenerErrorText.line(prefix: "Couldn't read \(vault):", error: $0)
                }
                lost = vault
                continue
            }
            let notesFolder = target.notesFolder ?? access
            let insideVault = target.vaultName != nil && bookmark == nil
            let granted = access.startAccessingSecurityScopedResource()
            defer { if granted { access.stopAccessingSecurityScopedResource() } }
            // The vault's own top, when this folder's access can see it.
            let found = await Task.detached(priority: .utility) { () -> (root: URL, visible: Bool, error: (any Error)?) in
                let top = NotesPlace.vaultRoot(of: notesFolder)
                let visible = top.map { (VaultVocabulary.key(for: $0) + "/").hasPrefix(VaultVocabulary.key(for: access) + "/") } ?? false
                do {
                    _ = try FileManager.default.contentsOfDirectory(atPath: access.path)
                    return (visible ? top! : access, visible, nil)
                } catch {
                    return (access, visible, error)
                }
            }.value
            if let error = found.error {
                let vault = target.vaultName ?? name
                failure = ListenerErrorText.line(prefix: "Couldn't read \(vault):", error: error)
                lost = vault
                continue
            }
            var partOf: String?
            if found.visible {
                name = found.root.lastPathComponent
            } else if insideVault {
                // Named for the folder read: that is all a search finds.
                name = access.lastPathComponent
                partOf = target.vaultName
            }
            let key = VaultVocabulary.key(for: found.root)
            guard done.insert(key).inserted else { continue }
            let result = await scan(found.root, key: key, name: name, previous: saved[key])
            try? await store.set(
                .init(
                    name: name, bookmark: bookmark, readAt: result.finished ? Date() : saved[key]?.readAt,
                    partOf: partOf, files: result.files),
                key: key)
            await publishVocabulary()
        }
        // With every folder reached, a part-read none of them made is out of date.
        if lost == nil { try? await store.dropPartial(except: done) }
        lostVault = lost
        problem = failure
    }

    /// Reads one vault. During its first read the tags found so far are listed as it goes.
    private func scan(
        _ root: URL, key: String, name: String, previous: VaultVocabulary.Vault?
    ) async -> (files: [String: VaultVocabulary.FileRecord], finished: Bool) {
        reading = Reading(vaultName: name, read: 0, total: 0)
        let progress: @Sendable (Int, Int) -> Void = { [weak self] read, total in
            guard read % 25 == 0 || read == total else { return }
            Task { @MainActor [weak self] in
                guard self?.readTask != nil else { return }
                self?.reading = Reading(vaultName: name, read: read, total: total)
            }
        }
        let (handovers, continuation) = AsyncStream.makeStream(
            of: [String: VaultVocabulary.FileRecord].self, bufferingPolicy: .bufferingNewest(1))
        let files = previous?.files ?? [:]
        let scan = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return VaultVocabulary.scan(
                root: root, previous: files, shouldStop: { Task.isCancelled }, progress: progress,
                soFar: { continuation.yield($0) })
        }
        return await withTaskCancellationHandler {
            for await soFar in handovers where previous?.readAt == nil {
                guard let store = output?.vaultVocabularyStore else { break }
                var vaults = await store.vaults()
                vaults[key] = .init(name: name, files: soFar)
                let shown = vaults
                index = await Task.detached(priority: .userInitiated) { VaultVocabularyIndex(vaults: shown) }.value
            }
            return await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    private func publishVocabulary() async {
        guard let store = output?.vaultVocabularyStore else { return }
        let vaults = await store.vaults()
        lastRead = vaults.values.compactMap(\.readAt).max()
        let partial = vaults.values.first { $0.partOf != nil }
        partialFolder = partial?.name
        partialVault = partial?.partOf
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
        let holdsNotes = targets.contains { target in
            guard let notes = target.notesFolder else { return target.vaultName == picked.lastPathComponent }
            return (VaultVocabulary.key(for: notes) + "/").hasPrefix(pickedKey)
        }
        guard NotesPlace.isVault(picked), holdsNotes,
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
