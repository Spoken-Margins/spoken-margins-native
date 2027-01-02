@_exported import SwiftUI
public protocol WidgetConfiguration { associatedtype Body: WidgetConfiguration; @MainActor @preconcurrency var body: Body { get } }
extension Never: WidgetConfiguration {}
public struct EmptyWidgetConfiguration: WidgetConfiguration { public init() {}; public var body: Never { fatalError() } }
public protocol Widget { associatedtype Body: WidgetConfiguration; init(); @MainActor @preconcurrency var body: Body { get } }
public protocol WidgetBundle { associatedtype Body: Widget; init(); @MainActor @preconcurrency var body: Body { get } }
public enum WidgetFamily: Sendable { case systemSmall, systemMedium, systemLarge, accessoryCircular, accessoryRectangular, accessoryInline }
public enum ActivityFamily: Sendable, Hashable { case small, medium }
extension WidgetConfiguration { public func supplementalActivityFamilies(_ f: [ActivityFamily]) -> some WidgetConfiguration { self }; public func supportedFamilies(_ f: [WidgetFamily]) -> some WidgetConfiguration { self } }
extension EnvironmentValues { public var activityFamily: ActivityFamily { .medium }; public var isLuminanceReduced: Bool { false }; public var isActivityFullscreen: Bool { false } }
public final class WidgetCenter: @unchecked Sendable { public static let shared = WidgetCenter(); public func reloadAllTimelines() {}; public func reloadTimelines(ofKind: String) {} }
extension View { public func widgetURL(_ u: URL?) -> some View { self }; public func activityBackgroundTint(_ c: Color?) -> some View { self }; public func activitySystemActionForegroundColor(_ c: Color?) -> some View { self }; public func dynamicIsland(verticalPlacement: Int) -> some View { self } }
