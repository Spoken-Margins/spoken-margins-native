@_exported import Foundation
public enum WCSessionActivationState: Int, Sendable { case notActivated, inactive, activated }
public protocol WCSessionDelegate: NSObjectProtocol {}
open class WCSessionFile: NSObject, @unchecked Sendable { public var fileURL: URL { URL(fileURLWithPath: "/dev/null") }; public var metadata: [String: Any]? { nil } }
/// A phone with no watch support.
open class WCSession: NSObject, @unchecked Sendable { public static func isSupported() -> Bool { false }; public static let `default` = WCSession(); open weak var delegate: WCSessionDelegate?; open func activate() {}; public var activationState: WCSessionActivationState { .notActivated }; public var isPaired: Bool { false }; public var isWatchAppInstalled: Bool { false }; public var isReachable: Bool { false }; public func updateApplicationContext(_ c: [String: Any]) throws {}; @discardableResult public func transferUserInfo(_ i: [String: Any]) -> Any { 0 } }
