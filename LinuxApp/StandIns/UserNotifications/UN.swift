@_exported import Foundation
public struct UNAuthorizationOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let badge = Self(rawValue: 1), sound = Self(rawValue: 2), alert = Self(rawValue: 4), provisional = Self(rawValue: 64) }
public struct UNNotificationPresentationOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let badge = Self(rawValue: 1), sound = Self(rawValue: 2), list = Self(rawValue: 8), banner = Self(rawValue: 16) }
public enum UNAuthorizationStatus: Int, Sendable { case notDetermined, denied, authorized, provisional, ephemeral }
open class UNNotificationSettings: NSObject, @unchecked Sendable { public var authorizationStatus: UNAuthorizationStatus { .notDetermined } }
open class UNNotificationSound: NSObject, @unchecked Sendable { public static let `default` = UNNotificationSound() }
open class UNNotificationContent: NSObject, @unchecked Sendable { open var title = "", body = "", subtitle = "", userInfo: [AnyHashable: Any] = [:], sound: UNNotificationSound?, threadIdentifier = "", categoryIdentifier = "" }
open class UNMutableNotificationContent: UNNotificationContent, @unchecked Sendable {}
open class UNNotificationTrigger: NSObject, @unchecked Sendable {}
open class UNTimeIntervalNotificationTrigger: UNNotificationTrigger, @unchecked Sendable { public init(timeInterval: TimeInterval, repeats: Bool) {} }
open class UNCalendarNotificationTrigger: UNNotificationTrigger, @unchecked Sendable { public init(dateMatching: DateComponents, repeats: Bool) {} }
open class UNNotificationRequest: NSObject, @unchecked Sendable { public let identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?; public init(identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?) { self.identifier = identifier; self.content = content; self.trigger = trigger } }
open class UNNotification: NSObject, @unchecked Sendable { public var request: UNNotificationRequest { .init(identifier: "", content: .init(), trigger: nil) } }
open class UNNotificationResponse: NSObject, @unchecked Sendable { public var notification: UNNotification { .init() }; public var actionIdentifier: String { "" } }
public protocol UNUserNotificationCenterDelegate: NSObjectProtocol {}
/// A notification centre nobody has allowed.
open class UNUserNotificationCenter: NSObject, @unchecked Sendable { private static let one = UNUserNotificationCenter(); public static func current() -> UNUserNotificationCenter { one }; open weak var delegate: UNUserNotificationCenterDelegate?; public func notificationSettings() async -> UNNotificationSettings { .init() }; public func requestAuthorization(options: UNAuthorizationOptions = []) async throws -> Bool { false }; public func add(_ r: UNNotificationRequest) async throws {}; public func removePendingNotificationRequests(withIdentifiers: [String]) {}; public func removeDeliveredNotifications(withIdentifiers: [String]) {}; public func pendingNotificationRequests() async -> [UNNotificationRequest] { [] } }
