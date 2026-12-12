import Foundation
import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5741: `NextMarginPill.body` read "All Margins" from `UserDefaults` on every draw, and one such read waited 993 ms on
/// the preferences daemon at a warm start. The cache reads once and follows every write to the key, `@AppStorage`'s
/// included, without reading again.
final class DefaultsCacheTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "DefaultsCacheTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testTheCacheFollowsEveryWriteToItsKeyAndARemovedKeyReadsFalse() {
        let cache = DefaultsCache(key: "includesHeard", defaults: defaults)
        XCTAssertFalse(cache.bool)
        defaults.set(true, forKey: "includesHeard")
        XCTAssertTrue(cache.bool, "a write after the first read reaches the cache")
        defaults.set(false, forKey: "includesHeard")
        XCTAssertFalse(cache.bool)
        defaults.set(true, forKey: "includesHeard")
        defaults.removeObject(forKey: "includesHeard")
        XCTAssertFalse(cache.bool)
        defaults.set(true, forKey: "other")
        XCTAssertFalse(cache.bool, "another key leaves it alone")
    }

    func testAValueWrittenBeforeTheFirstReadIsRead() {
        defaults.set(true, forKey: "includesHeard")
        XCTAssertTrue(DefaultsCache(key: "includesHeard", defaults: defaults).bool)
    }

    func testAPrimedCacheAnswersWithTheStoredValue() {
        defaults.set(true, forKey: "includesHeard")
        let cache = DefaultsCache(key: "includesHeard", defaults: defaults)
        cache.prime()
        XCTAssertTrue(cache.bool)
    }

    /// The model's "All Margins" reads the shared cache, and the Autoplay menu's write reaches it.
    @MainActor func testTheModelsAutoplayFollowsTheMenusWriteThroughTheCache() {
        let key = Gate1AppModel.marginsAutoplayIncludesHeardKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(DefaultsCache.standard(key).bool)
        UserDefaults.standard.set(true, forKey: key) // what the Margins tab's @AppStorage does
        XCTAssertTrue(DefaultsCache.standard(key).bool)
        XCTAssertTrue(Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient()).marginsAutoplayIncludesHeard)
    }

    func testStringsArraysAndDictionariesFollowWritesAndRemovals() {
        let text = DefaultsCache(key: "mode", defaults: defaults)
        XCTAssertNil(text.string)
        defaults.set("off", forKey: "mode")
        XCTAssertEqual(text.string, "off")
        defaults.removeObject(forKey: "mode")
        XCTAssertNil(text.string)
        let list = DefaultsCache(key: "rows", defaults: defaults)
        defaults.set(["a", "b"], forKey: "rows")
        XCTAssertEqual(list.stringArray, ["a", "b"])
        let map = DefaultsCache(key: "followed", defaults: defaults)
        defaults.set(["entry": "source"], forKey: "followed")
        XCTAssertEqual(map.object as? [String: String], ["entry": "source"])
    }

    /// Audit of 785f9b3: key-value observing reads a dot as a path, so a dotted key's writes never reach its cache.
    @MainActor func testNoCachedModelPreferenceKeyHoldsADot() {
        for key in DefaultsCache.modelPreferenceKeys { XCTAssertFalse(key.contains("."), key) }
    }
}
