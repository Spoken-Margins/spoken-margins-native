import Foundation

/// Where a Lock Screen Mark waits for the live session screen (#2481). Each Mark is its own key, so writing a
/// Mark and reading the waiting ones never race: `remove` takes only the keys it is given, and a Mark written
/// meanwhile, from this process or another, waits for the next read (#2485 audit).
///
/// Foundation only: the app and the widget extension compile this file directly, as the widget doesn't link
/// SessionKit.
public protocol LiveSessionMarkStore: AnyObject {
    func markKeys(prefix: String) -> [String]
    func markTime(forKey key: String) -> Double?
    func setMarkTime(_ time: Double, forKey key: String)
    func removeMark(forKey key: String)
}

extension UserDefaults: LiveSessionMarkStore {
    public func markKeys(prefix: String) -> [String] {
        dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
    }

    public func markTime(forKey key: String) -> Double? {
        object(forKey: key) as? Double
    }

    public func setMarkTime(_ time: Double, forKey key: String) {
        set(time, forKey: key)
    }

    public func removeMark(forKey key: String) {
        removeObject(forKey: key)
    }
}

public struct LiveSessionMarkInbox {
    public static let keyPrefix = "LiveSessionMark.v2."
    public static let maximumBufferedMarks = 500

    private let store: LiveSessionMarkStore

    public init(store: LiveSessionMarkStore) {
        self.store = store
    }

    /// Notes a Mark at `date`. Past the buffer's limit the oldest waiting Mark gives way.
    public func enqueue(_ date: Date, id: UUID = UUID()) {
        let waiting = store.markKeys(prefix: Self.keyPrefix)
        if waiting.count >= Self.maximumBufferedMarks,
           let oldest = waiting.min(by: { (store.markTime(forKey: $0) ?? 0) < (store.markTime(forKey: $1) ?? 0) }) {
            store.removeMark(forKey: oldest)
        }
        store.setMarkTime(date.timeIntervalSince1970, forKey: Self.keyPrefix + id.uuidString)
    }

    /// The waiting Marks by key. Reading removes nothing: a Mark leaves the queue only through `remove`, once it is
    /// saved or the filing rule has refused it (#7237). It holds nothing else, so a Mark taken out before its save is
    /// lost when the save fails or the app is ended first.
    public func waiting() -> [String: Date] {
        var marks: [String: Date] = [:]
        for key in store.markKeys(prefix: Self.keyPrefix) {
            guard let time = store.markTime(forKey: key) else { continue }
            marks[key] = Date(timeIntervalSince1970: time)
        }
        return marks
    }

    public func remove(_ keys: [String]) {
        for key in keys { store.removeMark(forKey: key) }
    }
}

/// Where a Resume tapped on the Lock Screen card waits for the app (#2883), one key per session so a second tap
/// doesn't move the first. The tap time is kept because the Resume window is judged at the tap, not at the later
/// moment the app reads it. Shares `LiveSessionMarkStore` and this file's reason to exist: the widget extension
/// compiles it directly and doesn't link SessionKit.
public struct LiveSessionResumeInbox {
    public static let keyPrefix = "LiveSessionResume.v1."

    private let store: LiveSessionMarkStore

    public init(store: LiveSessionMarkStore) {
        self.store = store
    }

    public func request(sessionId: String, at date: Date) {
        let key = Self.keyPrefix + sessionId
        guard store.markTime(forKey: key) == nil else { return }
        store.setMarkTime(date.timeIntervalSince1970, forKey: key)
    }

    /// Returns the waiting requests, oldest first, and removes exactly those.
    public func drain() -> [(sessionId: String, at: Date)] {
        var requests: [(sessionId: String, at: Date)] = []
        for key in store.markKeys(prefix: Self.keyPrefix) {
            guard let time = store.markTime(forKey: key) else { continue }
            requests.append((String(key.dropFirst(Self.keyPrefix.count)), Date(timeIntervalSince1970: time)))
            store.removeMark(forKey: key)
        }
        return requests.sorted { ($0.at, $0.sessionId) < ($1.at, $1.sessionId) }
    }
}
