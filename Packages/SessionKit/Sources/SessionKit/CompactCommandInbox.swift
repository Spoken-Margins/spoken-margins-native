import Foundation

/// Where a Lock Screen, Live Activity or widget tap waits for the app (#6535). Each command is its own key, as the
/// Mark inbox's are (#2485), so a tap written while the app reads the waiting ones is never lost: `drain` removes
/// only the keys it read, and a command written meanwhile, from this process or another, waits for the next read.
/// The previous build kept every command in one array under one key, read back and rewritten on each tap, and
/// `drain` removed that key after reading it, so a tap landing between the read and the remove vanished.
///
/// Foundation only: the app and the widget extension compile this file directly, as the widget doesn't link
/// SessionKit.
public protocol CompactCommandStore: AnyObject {
    func commandKeys(prefix: String) -> [String]
    func commandData(forKey key: String) -> Data?
    func setCommandData(_ data: Data, forKey key: String)
    func removeCommand(forKey key: String)
}

extension UserDefaults: CompactCommandStore {
    public func commandKeys(prefix: String) -> [String] {
        dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
    }

    public func commandData(forKey key: String) -> Data? {
        data(forKey: key)
    }

    public func setCommandData(_ data: Data, forKey key: String) {
        set(data, forKey: key)
    }

    public func removeCommand(forKey key: String) {
        removeObject(forKey: key)
    }
}

public struct CompactCommandInbox<Entry: Codable> {
    private let store: CompactCommandStore
    private let keyPrefix: String
    private let maximumBufferedCommands: Int
    private let legacyArrayKey: String?
    /// Set after each write, cleared by `drain` before it lists the keys, so a drain with nothing waiting reads one
    /// key rather than the whole store (the app drains every 400 ms on the main thread). A command written after
    /// the clear sets it again, so it is seen by the next drain.
    private var pendingFlagKey: String { keyPrefix + "pending" }

    /// - Parameters:
    ///   - keyPrefix: each waiting command is stored under this prefix and its id, in a key of its own below it.
    ///   - maximumBufferedCommands: past this many waiting commands, the oldest gives way.
    ///   - legacyArrayKey: where the previous build kept all its waiting commands as one JSON array. `drain` reads
    ///     and clears it once, ahead of the newer per-key commands, so a tap made before an update still runs.
    public init(
        store: CompactCommandStore,
        keyPrefix: String,
        maximumBufferedCommands: Int,
        legacyArrayKey: String? = nil
    ) {
        self.store = store
        self.keyPrefix = keyPrefix
        self.maximumBufferedCommands = max(1, maximumBufferedCommands)
        self.legacyArrayKey = legacyArrayKey
    }

    /// Notes `entry` under its own key. Returns false only when the entry can't be encoded.
    @discardableResult
    public func enqueue(_ entry: Entry, id: String) -> Bool {
        let envelope = Envelope(order: CompactCommandOrder.next(), entry: entry)
        guard let data = try? JSONEncoder().encode(envelope) else { return false }
        let waiting = waitingKeysOldestFirst()
        if waiting.count >= maximumBufferedCommands {
            for key in waiting.prefix(waiting.count - maximumBufferedCommands + 1).map(\.key) {
                store.removeCommand(forKey: key)
            }
        }
        store.setCommandData(data, forKey: commandKeyPrefix + id)
        store.setCommandData(Data([1]), forKey: pendingFlagKey)
        return true
    }

    /// Returns the waiting commands in the order they were noted, and removes exactly those.
    public func drain() -> [Entry] {
        var entries = drainLegacyArray()
        guard store.commandData(forKey: pendingFlagKey) != nil else { return entries }
        store.removeCommand(forKey: pendingFlagKey)
        for (key, envelope) in waitingKeysOldestFirst() {
            store.removeCommand(forKey: key)
            if let envelope { entries.append(envelope.entry) }
        }
        return entries
    }

    /// The waiting keys with what each holds (nil when it can't be read), oldest first. A key that can't be read
    /// sorts first, so the buffer's trim and `drain` clear it rather than leaving it forever.
    private func waitingKeysOldestFirst() -> [(key: String, envelope: Envelope?)] {
        store.commandKeys(prefix: commandKeyPrefix)
            .map { key in
                (key, store.commandData(forKey: key).flatMap { try? JSONDecoder().decode(Envelope.self, from: $0) })
            }
            .sorted { lhs, rhs in
                let left = lhs.1?.order ?? -.infinity
                let right = rhs.1?.order ?? -.infinity
                return left == right ? lhs.0 < rhs.0 : left < right
            }
            .map { (key: $0.0, envelope: $0.1) }
    }

    private var commandKeyPrefix: String { keyPrefix + "command." }

    private func drainLegacyArray() -> [Entry] {
        guard let legacyArrayKey, let data = store.commandData(forKey: legacyArrayKey) else { return [] }
        store.removeCommand(forKey: legacyArrayKey)
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private struct Envelope: Codable {
        let order: Double
        let entry: Entry
    }
}

/// The order a command was noted in: the wall clock, nudged forward so two taps in one process never tie.
private enum CompactCommandOrder {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: Double = 0

    static func next() -> Double {
        lock.lock()
        defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        last = max(now, last.nextUp)
        return last
    }
}
