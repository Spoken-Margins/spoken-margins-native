@_exported import CoreGraphics
public enum EKAuthorizationStatus: Int, Sendable { case notDetermined, restricted, denied, fullAccess, writeOnly }
public enum EKEntityType: UInt, Sendable { case event, reminder }
public enum EKCalendarType: Int, Sendable { case local, calDAV, exchange, subscription, birthday }
public enum EKEventStatus: Int, Sendable { case none, confirmed, tentative, canceled }
public enum EKParticipantStatus: Int, Sendable { case unknown, pending, accepted, declined, tentative, delegated, completed, inProcess }
public enum EKParticipantType: Int, Sendable { case unknown, person, room, resource, group }
public enum EKParticipantRole: Int, Sendable { case unknown, required, optional, chair, nonParticipant }
open class EKSource: NSObject, @unchecked Sendable { public var title: String { "" } }
open class EKCalendar: NSObject, @unchecked Sendable { public var type: EKCalendarType { .local }; public var calendarIdentifier: String { "" }; public var title: String { "" }; public var source: EKSource! { .init() }; public var cgColor: CGColor! { nil } }
open class EKParticipant: NSObject, @unchecked Sendable { public var isCurrentUser: Bool { false }; public var participantStatus: EKParticipantStatus { .unknown }; public var participantType: EKParticipantType { .person }; public var participantRole: EKParticipantRole { .unknown }; public var name: String? { nil }; public var url: URL { URL(string: "mailto:")! } }
open class EKEvent: NSObject, @unchecked Sendable { public var eventIdentifier: String! { "" }; public var calendarItemIdentifier: String { "" }; public var calendarItemExternalIdentifier: String! { "" }; public var status: EKEventStatus { .none }; public var attendees: [EKParticipant]? { nil }; public var organizer: EKParticipant? { nil }; open var calendar: EKCalendar!, title: String!, startDate: Date! = Date(), endDate: Date! = Date(), isAllDay = false, notes: String?, url: URL?, location: String?; public var hasRecurrenceRules: Bool { false }; public var occurrenceDate: Date! { nil } }
open class EKEventStore: NSObject, @unchecked Sendable { public static func authorizationStatus(for: EKEntityType) -> EKAuthorizationStatus { .notDetermined }; public func requestFullAccessToEvents() async throws -> Bool { false }; public func calendars(for: EKEntityType) -> [EKCalendar] { [] }; public func predicateForEvents(withStart: Date, end: Date, calendars: [EKCalendar]?) -> Int { 0 }; public func events(matching: Int) -> [EKEvent] { [] } }
extension Notification.Name { public static let EKEventStoreChanged = Notification.Name("EKEventStoreChangedNotification") }
