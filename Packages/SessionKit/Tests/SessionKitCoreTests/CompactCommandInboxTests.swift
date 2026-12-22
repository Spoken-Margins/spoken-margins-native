import Foundation
import XCTest
@testable import SessionKit

/// #6535: a Lock Screen or Live Activity tap written while the app drains the command queue is never lost.
final class CompactCommandInboxTests: XCTestCase {
    private struct Command: Codable, Equatable {
        let id: String
        let command: String
    }

    /// A store that lets a test write a command at the worst moments: by default after the reader has listed the
    /// waiting commands and read the first, before it has cleared them; or, with `hookKey`, when one key is read.
    private final class RacingStore: CompactCommandStore {
        var values: [String: Data] = [:]
        var afterFirstRead: (() -> Void)?
        var hookKey: String?

        func commandKeys(prefix: String) -> [String] { values.keys.filter { $0.hasPrefix(prefix) }.sorted() }
        func commandData(forKey key: String) -> Data? {
            let hooked = hookKey.map { key == $0 } ?? key.hasPrefix(CompactCommandInboxTests.commandPrefix)
            guard hooked else { return values[key] }
            defer {
                let hook = afterFirstRead
                afterFirstRead = nil
                hook?()
            }
            return values[key]
        }
        func setCommandData(_ data: Data, forKey key: String) { values[key] = data }
        func removeCommand(forKey key: String) { values[key] = nil }
    }

    fileprivate static let prefix = "Test.v2."
    fileprivate static let commandPrefix = prefix + "command."
    private static let pendingKey = prefix + "pending"
    private static let legacyKey = "Test.v1"

    private func inbox(_ store: CompactCommandStore, limit: Int = 20) -> CompactCommandInbox<Command> {
        CompactCommandInbox(store: store, keyPrefix: Self.prefix, maximumBufferedCommands: limit, legacyArrayKey: Self.legacyKey)
    }

    private func enqueue(_ name: String, into inbox: CompactCommandInbox<Command>) {
        XCTAssertTrue(inbox.enqueue(Command(id: name, command: name), id: name))
    }

    func testACommandWrittenDuringADrainWaitsForTheNextOne() {
        let store = RacingStore()
        let inbox = inbox(store)
        enqueue("first", into: inbox)
        store.afterFirstRead = { self.enqueue("second", into: inbox) }

        XCTAssertEqual(inbox.drain().map(\.command), ["first"])
        XCTAssertEqual(inbox.drain().map(\.command), ["second"])
        XCTAssertEqual(inbox.drain(), [])
    }

    /// A command written while the drain checks whether anything waits is seen by this drain or the next, never lost.
    func testACommandWrittenAsTheDrainChecksForWorkIsNotLost() {
        let store = RacingStore()
        let inbox = inbox(store)
        enqueue("first", into: inbox)
        store.hookKey = Self.pendingKey
        store.afterFirstRead = { self.enqueue("second", into: inbox) }

        XCTAssertEqual(inbox.drain().map(\.command) + inbox.drain().map(\.command), ["first", "second"])
        XCTAssertTrue(store.values.isEmpty)
    }

    /// With nothing waiting, a drain reads one key and never lists the store.
    func testAnEmptyDrainDoesNotListTheStore() {
        final class CountingStore: CompactCommandStore {
            var listings = 0
            var values: [String: Data] = [:]
            func commandKeys(prefix: String) -> [String] {
                listings += 1
                return values.keys.filter { $0.hasPrefix(prefix) }
            }
            func commandData(forKey key: String) -> Data? { values[key] }
            func setCommandData(_ data: Data, forKey key: String) { values[key] = data }
            func removeCommand(forKey key: String) { values[key] = nil }
        }
        let store = CountingStore()
        let inbox = inbox(store)
        XCTAssertEqual(inbox.drain(), [])
        XCTAssertEqual(store.listings, 0)
        enqueue("one", into: inbox)
        let afterEnqueue = store.listings
        XCTAssertEqual(inbox.drain().map(\.command), ["one"])
        XCTAssertEqual(inbox.drain(), [])
        XCTAssertEqual(store.listings, afterEnqueue + 1)
    }

    func testCommandsComeBackInTheOrderTheyWereTappedWhateverTheirIds() {
        let store = RacingStore()
        let inbox = inbox(store)
        for name in ["zulu", "alpha", "mike", "bravo"] {
            enqueue(name, into: inbox)
        }

        XCTAssertEqual(inbox.drain().map(\.command), ["zulu", "alpha", "mike", "bravo"])
        XCTAssertTrue(store.values.isEmpty)
    }

    func testTheBufferDropsTheOldestCommand() {
        let store = RacingStore()
        let inbox = inbox(store, limit: 3)
        for name in ["one", "two", "three", "four", "five"] {
            enqueue(name, into: inbox)
        }

        XCTAssertEqual(inbox.drain().map(\.command), ["three", "four", "five"])
    }

    /// The previous build kept every waiting command in one array under one key. Its taps run first, once.
    func testCommandsLeftByThePreviousBuildRunFirstAndOnlyOnce() throws {
        let store = RacingStore()
        store.values[Self.legacyKey] = Data("""
        [{"id":"old-1","command":"togglePlayPause"},{"id":"old-2","command":"skipForward"}]
        """.utf8)
        let inbox = inbox(store)
        enqueue("new", into: inbox)

        XCTAssertEqual(inbox.drain().map(\.command), ["togglePlayPause", "skipForward", "new"])
        XCTAssertNil(store.values[Self.legacyKey])
        XCTAssertEqual(inbox.drain(), [])
    }

    func testAnUnreadableCommandIsClearedNotKeptForever() {
        let store = RacingStore()
        store.values[Self.commandPrefix + "garbage"] = Data("not json".utf8)
        store.values[Self.legacyKey] = Data("not json either".utf8)
        let inbox = inbox(store)
        enqueue("good", into: inbox)

        XCTAssertEqual(inbox.drain().map(\.command), ["good"])
        XCTAssertTrue(store.values.isEmpty)
    }

    func testKeysOutsideThePrefixAreLeftAlone() {
        let store = RacingStore()
        store.values["LiveSessionMark.v2.someone"] = Data("1".utf8)
        let inbox = inbox(store)
        enqueue("good", into: inbox)

        XCTAssertEqual(inbox.drain().map(\.command), ["good"])
        XCTAssertEqual(Array(store.values.keys), ["LiveSessionMark.v2.someone"])
    }

    func testUserDefaultsStoresEachCommandUnderItsOwnKey() throws {
        let suiteName = "CompactCommandInboxTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let inbox = inbox(defaults)
        enqueue("a", into: inbox)
        enqueue("b", into: inbox)

        XCTAssertEqual(
            defaults.commandKeys(prefix: Self.prefix).sorted(),
            [Self.commandPrefix + "a", Self.commandPrefix + "b", Self.pendingKey]
        )
        XCTAssertEqual(inbox.drain().map(\.command), ["a", "b"])
        XCTAssertEqual(defaults.commandKeys(prefix: Self.prefix), [])
    }
}
