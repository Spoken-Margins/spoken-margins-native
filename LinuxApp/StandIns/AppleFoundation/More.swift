import Foundation
import FoundationNetworking
import AppleOnly
// A file grant always stands, and a bookmark is the path: a moved file isn't followed.
extension URL {
    public func startAccessingSecurityScopedResource() -> Bool { true }; public func stopAccessingSecurityScopedResource() {}
    public struct BookmarkCreationOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let minimalBookmark = Self(rawValue: 512), withSecurityScope = Self(rawValue: 2048), suitableForBookmarkFile = Self(rawValue: 1024) }
    public struct BookmarkResolutionOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let withoutUI = Self(rawValue: 256), withSecurityScope = Self(rawValue: 1024), withoutImplicitStartAccessing = Self(rawValue: 32768) }
    public func bookmarkData(options: BookmarkCreationOptions = [], includingResourceValuesForKeys: Set<URLResourceKey>? = nil, relativeTo: URL? = nil) throws -> Data { guard FileManager.default.fileExists(atPath: path) else { throw CocoaError(.fileNoSuchFile) }; return Data("bookmark:\(absoluteString)".utf8) }
    public init(resolvingBookmarkData d: Data, options: BookmarkResolutionOptions = [], relativeTo: URL? = nil, bookmarkDataIsStale: inout Bool) throws { guard let s = String(data: d, encoding: .utf8), s.hasPrefix("bookmark:"), let u = URL(string: String(s.dropFirst(9))) else { throw CocoaError(.fileReadCorruptFile) }; guard FileManager.default.fileExists(atPath: u.path) else { throw CocoaError(.fileNoSuchFile) }; bookmarkDataIsStale = false; self = u }
}
// Darwin notifications, inside this process.
private final class Taps: @unchecked Sendable { let lock = NSLock(); var next: Int32 = 1; var all: [Int32: (String, DispatchQueue, @Sendable (Int32) -> Void)] = [:]; static let shared = Taps() }
@discardableResult public func notify_post(_ n: String) -> UInt32 { let t = Taps.shared; let hit = t.lock.withLock { t.all.filter { $0.value.0 == n } }; for (k, v) in hit { v.1.async { v.2(k) } }; return 0 }
public func notify_register_dispatch(_ n: String, _ token: UnsafeMutablePointer<Int32>, _ q: DispatchQueue, _ h: @escaping @Sendable (Int32) -> Void) -> UInt32 { let t = Taps.shared; t.lock.withLock { token.pointee = t.next; t.all[t.next] = (n, q, h); t.next += 1 }; return 0 }
@discardableResult public func notify_cancel(_ token: Int32) -> UInt32 { let t = Taps.shared; t.lock.withLock { t.all[token] = nil }; return 0 }
// Key-value observing of UserDefaults, which the app uses for one class.
public struct NSKeyValueChangeKey: Hashable, Sendable { let n: Int; public static let newKey = Self(n: 0), oldKey = Self(n: 1) }
public struct NSKeyValueObservingOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let new = Self(rawValue: 1), old = Self(rawValue: 2), initial = Self(rawValue: 4), prior = Self(rawValue: 8) }
open class KeyValueObserver: NSObject { open func observeValue(forKeyPath: String?, of: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {} }
private final class Watches: @unchecked Sendable { let lock = NSLock(); var tokens: [String: NSObjectProtocol] = [:]; static let shared = Watches() }
extension UserDefaults {
    private func name(_ o: KeyValueObserver, _ k: String) -> String { "\(ObjectIdentifier(self)) \(ObjectIdentifier(o)) \(k)" }
    public func addObserver(_ o: KeyValueObserver, forKeyPath k: String, options: NSKeyValueObservingOptions, context: UnsafeMutableRawPointer?) {
        nonisolated(unsafe) weak var watcher = o
        let t = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: self, queue: nil) { n in watcher?.observeValue(forKeyPath: k, of: n.object, change: [.newKey: (n.object as? UserDefaults)?.object(forKey: k) ?? NSNull()], context: nil) }
        Watches.shared.lock.withLock { Watches.shared.tokens[name(o, k)] = t }
    }
    public func removeObserver(_ o: KeyValueObserver, forKeyPath k: String) { if let t = Watches.shared.lock.withLock({ Watches.shared.tokens.removeValue(forKey: name(o, k)) }) { NotificationCenter.default.removeObserver(t) } }
}
open class NSDataDetector: NSRegularExpression, @unchecked Sendable { public init(types: UInt64) throws { AppleOnly.touch("NSDataDetector"); try super.init(pattern: #"https?://[^\s<>"]+"#, options: []) }; public required init?(coder: NSCoder) { fatalError() } }
extension NSTextCheckingResult { public var url: URL? { nil } }
open class RelativeDateTimeFormatter: NSObject, @unchecked Sendable { public enum UnitsStyle: Sendable { case full, spellOut, short, abbreviated }; public enum DateTimeStyle: Sendable { case numeric, named }; open var unitsStyle = UnitsStyle.full, dateTimeStyle = DateTimeStyle.numeric, locale: Locale! = .current, calendar: Calendar! = .current; public override init() {}; open func localizedString(for d: Date, relativeTo: Date) -> String { AppleOnly.touch("RelativeDateTimeFormatter"); return "" }; open func localizedString(fromTimeInterval: TimeInterval) -> String { AppleOnly.touch("RelativeDateTimeFormatter"); return "" } }
open class DateComponentsFormatter: NSObject { public enum UnitsStyle: Sendable { case positional, abbreviated, short, full, spellOut, brief }; public struct ZeroFormattingBehavior: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let pad = Self(rawValue: 1), dropAll = Self(rawValue: 2) }; open var unitsStyle = UnitsStyle.positional, allowedUnits: NSCalendar.Unit = [], zeroFormattingBehavior: ZeroFormattingBehavior = []; public override init() {}; open func string(from: TimeInterval) -> String? { AppleOnly.touch("DateComponentsFormatter"); return nil } }
extension URLError { public enum NetworkUnavailableReason: Int, Sendable { case cellular, expensive, constrained }; public var networkUnavailableReason: NetworkUnavailableReason? { nil } }
extension ProcessInfo { public var isiOSAppOnMac: Bool { false }; public var isMacCatalystApp: Bool { false } }
extension NSAttributedString.Key { public static let underlineColor = NSAttributedString.Key("NSUnderlineColor") }
extension StringProtocol { public func standInEnumerateSentences(in r: some RangeExpression<String.Index>, _ body: (String?, Range<String.Index>, Range<String.Index>, inout Bool) -> Void) { AppleOnly.touch("sentence breaks") } }

extension URL { public static func resourceValues(forKeys: Set<URLResourceKey>, fromBookmarkData d: Data) throws -> StandInBookmarkValues { guard let s = String(data: d, encoding: .utf8), s.hasPrefix("bookmark:"), let u = URL(string: String(s.dropFirst(9))) else { throw CocoaError(.fileReadCorruptFile) }; return .init(name: u.lastPathComponent, path: u.path) } }
public struct StandInBookmarkValues: Sendable { public var name: String?, path: String? }
open class ListFormatter: NSObject { public static func localizedString(byJoining s: [String]) -> String { AppleOnly.touch("ListFormatter"); return s.joined(separator: ", ") } }
public let NSExtensionJavaScriptPreprocessingResultsKey = "NSExtensionJavaScriptPreprocessingResultsKey"
