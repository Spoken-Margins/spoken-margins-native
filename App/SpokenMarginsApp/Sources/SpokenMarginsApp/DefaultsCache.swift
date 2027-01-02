import Foundation
import SessionKit

/// A preference read once and kept in memory, so the model's getters, which screens read from their bodies and the
/// playback tick reads twice a second, never wait on the preferences daemon (#5741). `UserDefaults` answers from the
/// process's own copy until some write marks that copy stale; the next read then asks `cfprefsd` over a synchronous XPC
/// round trip. On the desk's warm start that round trip, made from `NextMarginPill.body` through
/// `marginsAutoplayIncludesHeard`, held the main thread 993 ms.
///
/// The cached value follows every write to the key in this process, `@AppStorage` included, through key-value
/// observing of the key, which hands over the new value with no second read. `prime()` makes the first read on a
/// background queue. `scripts/tests/test_model_defaults_getters.py` keeps the model's getters on it.
final class DefaultsCache: NSObject, @unchecked Sendable {
    let key: String
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var loaded = false
    private var cached: Any?

    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedCaches: [String: DefaultsCache] = [:]

    /// The one cache of `key` in `UserDefaults.standard`.
    static func standard(_ key: String) -> DefaultsCache {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let cache = sharedCaches[key] { return cache }
        let cache = DefaultsCache(key: key)
        sharedCaches[key] = cache
        return cache
    }

    /// `key` holds no dot: key-value observing reads a dot as a path, so a dotted key's writes would never reach the
    /// cache (audit of 785f9b3). Such a key is read from `UserDefaults` directly, and the getter scan lists it.
    init(key: String, defaults: UserDefaults = .standard) {
        precondition(!key.contains("."), "DefaultsCache can't observe a dotted key: \(key)")
        self.key = key
        self.defaults = defaults
        super.init()
        defaults.addObserver(self, forKeyPath: key, options: [.new], context: nil)
    }

    deinit { defaults.removeObserver(self, forKeyPath: key) }

    /// The stored object; read from the defaults only the first time, if `prime()` hasn't already.
    var object: Any? {
        lock.lock()
        if loaded { defer { lock.unlock() }; return cached }
        lock.unlock()
        let read = defaults.object(forKey: key) // outside the lock: a write's observer may be waiting on it
        lock.lock()
        defer { lock.unlock() }
        if !loaded { cached = read; loaded = true }
        return cached
    }

    /// As `UserDefaults.bool(forKey:)`: false when missing.
    var bool: Bool { (object as? NSNumber)?.boolValue ?? false }
    var string: String? { object as? String }
    var stringArray: [String]? { object as? [String] }

    /// The preferences the model's getters read (#5741), read off the main thread once the model exists. A key left out
    /// is still cached; its first read is then on whichever thread asks.
    @MainActor static func primeModelPreferences() {
        for key in modelPreferenceKeys { standard(key).prime() }
    }

    @MainActor static var modelPreferenceKeys: [String] {
        [
            Gate1AppModel.marginsAutoplayIncludesHeardKey, Gate1AppModel.firstRunEntryKey, FirstSession.eligibleKey,
            FootnoteMode.storageKey, CatalogDrawerModel.followedSourcesKey,
            GettingStarted.heardPausesKey, ShareAutoCleanPreference.decisionRecordedKey,
        ]
    }

    /// Makes the first read off the main thread.
    func prime() {
        DispatchQueue.global(qos: .utility).async { [self] in _ = object }
    }

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        guard keyPath == key else { return super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context) }
        let new = change?[.newKey]
        lock.lock()
        cached = new is NSNull ? nil : new // a removed key arrives as NSNull
        loaded = true
        lock.unlock()
    }
}
