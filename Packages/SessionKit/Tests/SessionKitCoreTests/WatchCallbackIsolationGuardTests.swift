import Foundation
import XCTest
import SessionKitTestInputs

/// #2964: the Watch app closed itself every time it was opened with the phone in reach. `WatchLink` is main-actor
/// code, and it handed `WCSession.sendMessage` a reply closure. Apple's header does not mark that closure `@Sendable`,
/// so under Swift 6 the closure quietly took on the main actor's isolation. WatchConnectivity calls it on its own
/// background queue, and the isolation check Swift puts at the top of the closure then stopped the app. The compiler
/// says nothing about this, and only a real phone answering a real Watch gets there.
///
/// So every closure handed to `sendMessage` must say `@Sendable`, which takes it off the main actor; it hops back
/// itself with `Task { @MainActor in ... }`. This scans the sources the Watch and the phone send from.
///
/// #6524: the same trap has two more doors. A key-value observation (`observe(\.hasContentPending) { ... }`) made in
/// main-actor code is called on whatever queue changed the value, so its closure must say `@Sendable` too. And a
/// `WCSessionDelegate` method in a main-actor class is called on WatchConnectivity's queue, so it must be `nonisolated`.
final class WatchCallbackIsolationGuardTests: XCTestCase {
    /// A closure given as `replyHandler:` or `errorHandler:`, or as the trailing closure of a `sendMessage` call,
    /// captured from its opening brace.
    private static let sendCallback = try! NSRegularExpression(
        pattern: #"(?:(?:replyHandler|errorHandler):\s*|sendMessage(?:Data)?\([^{}]*\)\s*)(\{\s*(?:@Sendable\b)?)"#
    )

    /// The closure handed to a key-value observation, `x.observe(\.path, ...) { ... }` or `changeHandler: { ... }`.
    private static let observeCallback = try! NSRegularExpression(
        pattern: #"(?:\.observe\(\s*\\[^{}]*\)\s*|changeHandler:\s*)(\{\s*(?:@Sendable\b)?)"#
    )

    /// A `WCSessionDelegate` method (its first argument is the `WCSession`), with the words before `func`.
    private static let delegateMethod = try! NSRegularExpression(
        pattern: #"(?m)^[ \t]*((?:[\w@]+[ \t]+)*)func[ \t]+session\w*\(\s*_\s+\w+\s*:\s*WCSession\b"#
    )

    private func unsafeClosures(_ pattern: NSRegularExpression, in source: String) -> Int {
        let whole = NSRange(source.startIndex..., in: source)
        return pattern.matches(in: source, range: whole).filter { match in
            guard let brace = Range(match.range(at: 1), in: source) else { return true }
            return !source[brace].contains("@Sendable")
        }.count
    }

    private func isolatedDelegateMethods(in source: String) -> Int {
        let whole = NSRange(source.startIndex..., in: source)
        return Self.delegateMethod.matches(in: source, range: whole).filter { match in
            guard let words = Range(match.range(at: 1), in: source) else { return true }
            return !source[words].split(whereSeparator: \.isWhitespace).contains("nonisolated")
        }.count
    }

    private func offences(in source: String) -> Int {
        unsafeClosures(Self.sendCallback, in: source)
            + unsafeClosures(Self.observeCallback, in: source)
            + isolatedDelegateMethods(in: source)
    }

    func testTheScanTellsASafeCallbackFromAnUnsafeOne() {
        let table: [(source: String, offences: Int)] = [
            ("send(m, replyHandler: { [weak self] d in x() }, errorHandler: nil)", 1),
            ("send(m, replyHandler: { d in x() }, errorHandler: nil)", 1),
            ("send(m, replyHandler: {\n    x($0)\n}, errorHandler: nil)", 1),
            ("send(m, replyHandler:\n    { d in x() }, errorHandler: nil)", 1),
            ("send(m, replyHandler: nil, errorHandler: { e in x() })", 1),
            ("send(m, replyHandler: { d in x() }, errorHandler: { e in x() })", 2),
            ("session.sendMessage(m, replyHandler: nil) { [weak self] error in x() }", 1),
            ("session.sendMessageData(d, replyHandler: nil) { error in x() }", 1),
            ("send(m, replyHandler: { @Sendable [weak self] d in x() }, errorHandler: nil)", 0),
            ("send(m, replyHandler: {  @Sendable d in x() }, errorHandler: nil)", 0),
            ("send(m, replyHandler: {\n    @Sendable d in x()\n}, errorHandler: nil)", 0),
            ("send(m, replyHandler: nil, errorHandler: { @Sendable e in x() })", 0),
            ("session.sendMessage(m, replyHandler: nil) { @Sendable [weak self] error in x() }", 0),
            ("session.sendMessage(m, replyHandler: nil, errorHandler: nil)", 0),
            // #6524: key-value observations. The first row is WatchLink's observation before the fix.
            ("o = session.observe(\\.hasContentPending, options: [.new]) { [weak self] _, _ in\n    x()\n}", 1),
            ("o = item.observe(\\.status) { [weak self] item, _ in x() }", 1),
            ("o = player.observe(\\.timeControlStatus, options: [.old, .new]) { _, change in x() }", 1),
            ("o = item.observe(\\.status, changeHandler: { item, _ in x() })", 1),
            ("o = session.observe(\\.hasContentPending, options: [.new]) { @Sendable [weak self] _, _ in x() }", 0),
            ("o = item.observe(\\.status) {\n    @Sendable item, _ in x()\n}", 0),
            ("o = item.observe(\\.status, changeHandler: { @Sendable item, _ in x() })", 0),
            ("list.observe(value)", 0),
            // #6524: WCSessionDelegate methods.
            ("func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {}", 1),
            ("    func sessionReachabilityDidChange(_ session: WCSession) {}", 1),
            ("    @objc func sessionDidDeactivate(_ s: WCSession) {}", 1),
            ("    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {}", 0),
            ("    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {}", 0),
            ("    public nonisolated func sessionDidDeactivate(_ session: WCSession) {}", 0),
            ("    func sessionTitle(_ session: Session) -> String { \"\" }", 0),
            ("", 0),
        ]
        for row in table {
            XCTAssertEqual(offences(in: row.source), row.offences, row.source)
        }
    }

    func testEveryCallbackHandedToSendMessageLeavesTheMainActor() throws {
        var found: [String] = []
        var scannedSends = 0
        var scannedObservations = 0
        var scannedDelegates = 0
        let inputs: [TestInputs.Input] = [.appWatchApp, .appWatch, .appSources, .appSharedSources]
        for input in inputs {
            let root = try TestInputs.directory(input).standardizedFileURL
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" {
                let source = try String(contentsOf: url, encoding: .utf8)
                if source.contains(".sendMessage(") { scannedSends += 1 }
                if source.contains(".observe(\\.") { scannedObservations += 1 }
                if source.contains("WCSessionDelegate") { scannedDelegates += 1 }
                if offences(in: source) > 0 { found.append(url.lastPathComponent) }
            }
        }
        XCTAssertGreaterThan(scannedSends, 0, "The scan found no sendMessage call, so it proves nothing")
        XCTAssertGreaterThan(scannedObservations, 0, "The scan found no key-value observation, so it proves nothing")
        XCTAssertGreaterThan(scannedDelegates, 0, "The scan found no WCSessionDelegate, so it proves nothing")
        XCTAssertEqual(
            found, [],
            "These hand sendMessage or a key-value observation a closure without @Sendable, or have a WCSessionDelegate method"
                + " that isn't nonisolated; WatchConnectivity would stop the app when it calls them (#2964, #6524)"
        )
    }
}
