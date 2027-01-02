import Foundation
import SessionKit
import SessionKitPersistence

/// Outside books on the model (#1989): an audiobook in another app or a paper book is one Library item, and each
/// session on it is appended when it ends. The rules and the writes are SessionKit's (`OutsideBookAppend`,
/// `LiveSessionWrites.appendToBook`); this hands them off the main thread and refreshes what shows them. Nothing here
/// grows the model's state: the Pick up list and the Library's "at …" live in `OutsideBookShelf`.
extension Gate1AppModel {
    /// Appends an ended session to its book, creating the book on its first session. The writes, the record and the
    /// index go off the main thread, in order with every other live-session save, so a double End appends once.
    @discardableResult
    func saveLiveSession(_ session: LiveSession, intoBook bookItemId: String) async throws -> SavedLiveSession {
        let store = try requireStore()
        if engine == nil { installEngine(try makeEngine(store: store)) }
        let directory = Self.liveSessionDirectory
        let newBook = OutsideBook.makeItem(
            id: bookItemId, kind: session.kind, title: session.title, author: session.bookAuthor, createdAt: Date()
        )
        let appended = try await StoreReader(store).readInOrder(LiveSessionWrites.orderKey, priority: .userInitiated) { store in
            if let directory { try? LiveSessionWrites.settleBookRecord(itemId: bookItemId, directory: directory, in: store) }
            let record = directory.flatMap { LiveSessionRecord.load(itemId: bookItemId, from: $0) }
            let appended = try LiveSessionWrites.appendToBook(session, bookItemId: bookItemId, newBook: newBook, record: record, in: store)
            if let directory {
                // A record that failed to save stays owed: the next book write, or the next launch, writes it (#7236).
                // Until then it shows no photo and no place lines, as for any session (#4180).
                try? LiveSessionWrites.settleBookRecord(itemId: bookItemId, directory: directory, in: store)
                OutsideBookShelf.saveEntry(OutsideBookIndex.entry(for: appended.item, record: appended.record), itemId: bookItemId, in: directory, store: store)
            }
            return appended
        }
        SavedMarginPhotoIndex.shared.add(appended.record)
        OutsideBookShelf.shared.apply(OutsideBookIndex.entry(for: appended.item, record: appended.record), itemId: bookItemId)
        // Kept as saved into the book, so Resume can still take it back off within its window.
        await LiveSessionFileWorker.shared.markSaved(sessionId: session.id, itemId: bookItemId)
        for margin in LiveSessionWrites.spokenAwaitingWords(appended.linked) { scheduleTranscription(for: margin) }
        try await reloadLibraryRowsOffMain(store: store)
        refreshMarginRowsInBackground(forItem: bookItemId)
        if activeItemId == bookItemId { refreshSelectedItemInBackground() }
        return SavedLiveSession(itemId: bookItemId, title: appended.item.title, marginCount: appended.linked.count)
    }

    /// Resume of a session End appended to its book: its block and Margins come back off the book while it runs again.
    /// The next End appends it again. Anything but the book's last session is left alone.
    func takeLiveSessionOffBook(_ session: LiveSession) {
        guard let bookItemId = session.bookItemId, let store else { return }
        let directory = Self.liveSessionDirectory
        // Its place in line is taken now, so a Resume and the next End stay in the order they were asked.
        let request = StoreReader(store).enqueueInOrder(LiveSessionWrites.orderKey, priority: .userInitiated) { store in
            if let directory { try? LiveSessionWrites.settleBookRecord(itemId: bookItemId, directory: directory, in: store) }
            let record = directory.flatMap { LiveSessionRecord.load(itemId: bookItemId, from: $0) }
            let off = try LiveSessionWrites.takeOffBook(sessionId: session.id, bookItemId: bookItemId, record: record, in: store)
            guard off.removedSession != nil, let directory else { return off }
            try? LiveSessionWrites.settleBookRecord(itemId: bookItemId, directory: directory, in: store)
            if let item = try? store.loadItem(id: bookItemId) {
                OutsideBookShelf.saveEntry(OutsideBookIndex.entry(for: item, record: off.record), itemId: bookItemId, in: directory, store: store)
            }
            return off
        }
        Task { [weak self] in
            let off = try? await request.value
            guard let self, let off, off.removedSession != nil else { return }
            if let kept = off.record { SavedMarginPhotoIndex.shared.add(kept) } else { SavedMarginPhotoIndex.shared.remove(itemId: bookItemId) }
            await OutsideBookShelf.shared.reload(itemId: bookItemId, store: store)
            hangTelemetry.labels.scoped("bookTakeOff") {
                refreshLibraryRowsInBackground(mustPublish: true)
                refreshMarginRowsInBackground(forItem: bookItemId)
                if activeItemId == bookItemId { refreshSelectedItemInBackground() }
            }
        }
    }

    /// Edit Title and Author… on the book page's ⋯ menu. A blank title keeps the old one; a blank author clears it.
    func editOutsideBook(itemId: String, title: String, author: String) {
        guard let store else { return }
        // In the book writes' order, so an End appending to this book can't interleave and lose either change.
        let edit = StoreReader(store).enqueueInOrder(LiveSessionWrites.orderKey, priority: .userInitiated) { store in
            var item = try store.loadItem(id: itemId)
            let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let newAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newTitle.isEmpty { item.title = newTitle }
            item.author = newAuthor.isEmpty ? nil : newAuthor
            try store.seed(item: item)
        }
        Task { [weak self] in
            do {
                try await edit.value
            } catch {
                self?.reportFailure(error, context: "Couldn't change the book", itemId: itemId)
                return
            }
            guard let self else { return }
            await OutsideBookShelf.shared.reload(itemId: itemId, store: store)
            hangTelemetry.labels.scoped("bookEdit") {
                refreshLibraryRowsInBackground(mustPublish: true)
                refreshMarginRowsInBackground(forItem: itemId)
                if activeItemId == itemId { refreshSelectedItemInBackground() }
            }
        }
    }

    /// "Change Where I Stopped…" on a book page's session header. Returns false, with a line saying why, when the
    /// answer can't be read or is before the start.
    @discardableResult
    func changeOutsideBookStop(itemId: String, sessionId: String, kind: ElsewhereKind, text: String) async -> Bool {
        guard let directory = Self.liveSessionDirectory, let store else { return false }
        let read = OutsideBookField.read(kind: kind, text: text)
        let changed = try? await StoreReader(store).readInOrder(LiveSessionWrites.orderKey, priority: .userInitiated) { store -> Bool in
            // A record still owed would be written over this change.
            try LiveSessionWrites.settleBookRecord(itemId: itemId, directory: directory, in: store)
            guard let record = LiveSessionRecord.load(itemId: itemId, from: directory),
                  let updated = OutsideBookAppend.changeStop(sessionId: sessionId, to: read, in: record) else { return false }
            try updated.save(in: directory)
            return true
        }
        guard changed == true else {
            reportFailure(kind == .paper ? "Type the page you stopped at, after the page you started at."
                          : "Type the time you stopped at, like 1:31:40, after the time you started at.")
            return false
        }
        await OutsideBookShelf.shared.reload(itemId: itemId, store: store)
        OutsideBookShelf.shared.recordChanged(itemId: itemId)
        refreshLibraryRowsInBackground(mustPublish: true)
        return true
    }

    /// Mark as Finished, and back: the item-level completion every item has, and the Pick up list follows.
    func setOutsideBookFinished(itemId: String, finished: Bool) {
        if finished { markItemCompleted(id: itemId) } else { markItemUnfinished(id: itemId) }
        guard let store else { return }
        Task { await OutsideBookShelf.shared.reload(itemId: itemId, store: store) }
    }

    /// Loads the Pick up index once the store is open, off the main thread (rebuilt from the items and records when its
    /// file is missing). Before it is loaded the start screen shows no Pick up group, never the first-run look.
    func loadOutsideBookShelf() {
        guard let store else { return }
        let directory = Self.liveSessionDirectory
        // First, in the book writes' order: a record a kill left owing is written before the shelf reads the files (#7236).
        let settle = StoreReader(store).enqueueInOrder(LiveSessionWrites.orderKey) { store -> [String] in
            guard let directory else { return [] }
            return try LiveSessionWrites.settleBookRecords(directory: directory, in: store)
        }
        Task {
            let settled = (try? await settle.value) ?? []
            await OutsideBookShelf.shared.loadIfNeeded(store: store)
            for itemId in settled {
                // The photo lookup loaded at launch, maybe from the file before this write.
                if let directory, let record = await Task.detached(priority: .utility, operation: {
                    LiveSessionRecord.load(itemId: itemId, from: directory)
                }).value {
                    SavedMarginPhotoIndex.shared.add(record)
                }
                await OutsideBookShelf.shared.reload(itemId: itemId, store: store)
            }
        }
    }
}

/// The Pick up list and the Library rows' "at …" (#1989), read from `LiveSessions/books.json` off the main thread. One
/// value for the app, like `SavedMarginPhotoIndex`.
@MainActor
final class OutsideBookShelf: ObservableObject {
    static let shared = OutsideBookShelf()

    /// Nil until loaded.
    @Published private(set) var index: OutsideBookIndex?
    private var loading: Task<Void, Never>?

    var pickUp: [OutsideBookIndex.Entry] { index?.pickUp() ?? [] }

    func entry(itemId: String) -> OutsideBookIndex.Entry? { index?.entry(itemId: itemId) }

    func loadIfNeeded(store: SQLiteSessionStore) async {
        if index != nil { return }
        if let loading { return await loading.value }
        let task = Task { [weak self] in
            let directory = Gate1AppModel.liveSessionDirectory
            let loaded = await Task.detached(priority: .utility) { () -> OutsideBookIndex in
                guard let directory else { return OutsideBookIndex() }
                if let saved = OutsideBookIndex.load(from: directory) { return saved }
                let items = (try? store.listItems()) ?? []
                let records = LiveSessionRecord.loadAll(from: directory)
                let rebuilt = OutsideBookIndex.rebuild(items: items, records: records)
                try? rebuilt.save(in: directory)
                return rebuilt
            }.value
            guard let self else { return }
            // An entry a save applied while this read is kept: it is newer than the file.
            var merged = loaded
            for entry in index?.books ?? [] { merged.update(itemId: entry.itemId, with: entry) }
            index = merged
        }
        loading = task
        await task.value
        loading = nil
    }

    /// One book's entry, from a save that already wrote the file.
    func apply(_ entry: OutsideBookIndex.Entry?, itemId: String) {
        var next = index ?? OutsideBookIndex()
        next.update(itemId: itemId, with: entry)
        index = next
        recordGeneration += 1
    }

    /// Reads one book back from the store and its record, and saves the index.
    func reload(itemId: String, store: SQLiteSessionStore) async {
        let directory = Gate1AppModel.liveSessionDirectory
        let entry = await Task.detached(priority: .utility) { () -> OutsideBookIndex.Entry? in
            // A book in Recently Deleted (or gone) leaves Pick up and the index; Restore reads it back in.
            let item = (try? store.loadItem(id: itemId)).flatMap { $0.deletedAt == nil ? $0 : nil }
            let record = item == nil ? nil : directory.flatMap { LiveSessionRecord.load(itemId: itemId, from: $0) }
            let entry = item.flatMap { OutsideBookIndex.entry(for: $0, record: record) }
            if let directory { OutsideBookShelf.saveEntry(entry, itemId: itemId, in: directory, store: store) }
            return entry
        }.value
        apply(entry, itemId: itemId)
    }

    /// A change made outside the book flow (Recently Deleted, Restore, the completion Undo): reads the book again.
    /// Only for an outside book; any other item leaves the index alone.
    func refresh(itemId: String, referenceType: String?, store: SQLiteSessionStore) {
        guard OutsideBook.kind(referenceType: referenceType) != nil else { return }
        Task { await reload(itemId: itemId, store: store) }
    }

    /// A completion change from anywhere (the row's Mark Complete, Select's bulk Mark, their Undo): a book already on
    /// the shelf is read again, so Pick up and the book page's ⋯ follow.
    func refreshIfListed(itemIds: [String], store: SQLiteSessionStore) {
        for itemId in itemIds where index?.entry(itemId: itemId) != nil {
            Task { await reload(itemId: itemId, store: store) }
        }
    }

    /// The file's read-modify-write, called off the main thread. A missing file is rebuilt from every book first, so one
    /// save never leaves an index that holds only that book.
    nonisolated static func saveEntry(_ entry: OutsideBookIndex.Entry?, itemId: String, in directory: URL, store: SQLiteSessionStore) {
        var index = OutsideBookIndex.load(from: directory)
            ?? OutsideBookIndex.rebuild(items: (try? store.listItems()) ?? [], records: LiveSessionRecord.loadAll(from: directory))
        index.update(itemId: itemId, with: entry)
        try? index.save(in: directory)
    }

    /// Bumped when a book's record changes, so its page reads the record again.
    @Published private(set) var recordGeneration = 0

    func recordChanged(itemId: String) { recordGeneration += 1 }

    /// A purged book leaves the list at once.
    func remove(itemId: String) {
        guard index?.entry(itemId: itemId) != nil else { return }
        apply(nil, itemId: itemId)
    }
}

/// How code that runs without the model reaches it for outside books (#1989): a Resume, applied by the live-session
/// file worker's callers, and a Library row that needs the books index loaded.
@MainActor
enum OutsideBookBridge {
    static weak var model: Gate1AppModel?

    /// A session that ran again and had been appended to its book comes back off it.
    static func resumed(_ session: LiveSession) {
        guard session.bookItemId != nil else { return }
        model?.takeLiveSessionOffBook(session)
    }
}
