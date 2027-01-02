import Foundation
public struct LocalizedStringResource: Hashable, Sendable, Codable, ExpressibleByStringInterpolation, CustomLocalizedStringResourceConvertible {
    public let key: String; public var locale = Locale.current
    public init(stringLiteral s: String) { key = s }
    public init(_ k: String, table: String? = nil, bundle: String? = nil, comment: StaticString? = nil) { key = k }
    public var localizedStringResource: LocalizedStringResource { self }
}
public protocol CustomLocalizedStringResourceConvertible { var localizedStringResource: LocalizedStringResource { get } }
extension String {
    public struct LocalizationValue: ExpressibleByStringInterpolation, Sendable, Equatable { let s: String; public init(stringLiteral v: String) { s = v }; public init(_ v: String) { s = v } }
    public init(localized r: LocalizedStringResource) { self = r.key }
    public init(localized v: LocalizationValue, table: String? = nil, bundle: Bundle? = nil, locale: Locale = .current, comment: StaticString? = nil) { self = v.s }
}
@discardableResult public func autoreleasepool<T, E: Error>(invoking body: () throws(E) -> T) throws(E) -> T { try body() }
extension ProcessInfo {
    public enum ThermalState: Int, Sendable { case nominal, fair, serious, critical }
    public var thermalState: ThermalState { .nominal }; public var isLowPowerModeEnabled: Bool { false }
    public static let thermalStateDidChangeNotification = Notification.Name("NSProcessInfoThermalStateDidChangeNotification")
}
extension Notification.Name { public static let NSProcessInfoPowerStateDidChange = Notification.Name("NSProcessInfoPowerStateDidChangeNotification") }
extension URLResourceKey { public static let volumeAvailableCapacityForImportantUsageKey = URLResourceKey.volumeAvailableCapacityKey }
public struct URLUbiquitousItemDownloadingStatus: Equatable, Sendable { public static let current = Self(), downloaded = Self(), notDownloaded = Self() }
extension URLResourceValues { public var volumeAvailableCapacityForImportantUsage: Int64? { volumeAvailableCapacity.map(Int64.init) }; public var ubiquitousItemDownloadingStatus: URLUbiquitousItemDownloadingStatus? { nil } }
extension URL { public static var cachesDirectory: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }; public static var documentsDirectory: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }; public static var applicationSupportDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }; public static var temporaryDirectory: URL { FileManager.default.temporaryDirectory } }
