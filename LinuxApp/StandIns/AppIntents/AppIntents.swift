// Shapes only: what Siri and Shortcuts do with an intent is Apple's.
@_exported import AppleFoundation
import SwiftUI
@_exported import UniformTypeIdentifiers
public struct IntentDescription: Sendable, ExpressibleByStringLiteral { public init(_ s: LocalizedStringResource, categoryName: LocalizedStringResource? = nil, searchKeywords: [LocalizedStringResource] = []) {}; public init(stringLiteral s: String) {} }
public enum IntentAuthenticationPolicy: Sendable { case alwaysAllowed, requiresAuthentication, requiresLocalDeviceAuthentication }
public struct IntentModes: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public enum F: Sendable { case immediate, dynamic, deferred }; public static let background = Self(rawValue: 1); public static var foreground: Self { .init(rawValue: 2) }; public static func foreground(_ f: F) -> Self { .init(rawValue: 2) } }
public protocol PersistentlyIdentifiable {}
public protocol AppIntent: Sendable, PersistentlyIdentifiable { associatedtype R: IntentResult; associatedtype SummaryContent: ParameterSummary = EmptySummary; static var title: LocalizedStringResource { get }; static var description: IntentDescription? { get }; static var openAppWhenRun: Bool { get }; static var authenticationPolicy: IntentAuthenticationPolicy { get }; static var isDiscoverable: Bool { get }; static var supportedModes: IntentModes { get }; static var parameterSummary: SummaryContent { get }; init(); func perform() async throws -> R }
extension AppIntent { public static var description: IntentDescription? { nil }; public static var openAppWhenRun: Bool { false }; public static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }; public static var isDiscoverable: Bool { true }; public static var supportedModes: IntentModes { .background }; public func needsToContinueInForegroundError(_ d: IntentDialog? = nil, continuation: (@MainActor @Sendable () -> Void)? = nil) -> Error { CocoaError(.userCancelled) }; public func continueInForeground(_ d: IntentDialog? = nil, alwaysConfirm: Bool = true) async throws {}; public func requestConfirmation() async throws {} }
extension AppIntent where SummaryContent == EmptySummary { public static var parameterSummary: EmptySummary { .init() } }
public protocol SystemIntent: AppIntent {}; public protocol LiveActivityIntent: SystemIntent {}; public protocol AudioPlaybackIntent: SystemIntent {}; public protocol AudioRecordingIntent: SystemIntent {}; public protocol ForegroundContinuableIntent: AppIntent {}; public protocol OpenIntent: SystemIntent {}; public protocol SetFocusFilterIntent: AppIntent {}
public struct OpenURLIntent: AppIntent { public static let title: LocalizedStringResource = "Open"; public init() {}; public init(_ u: URL) {}; public func perform() async throws -> some IntentResult { .result() } }
public protocol IntentResult: Sendable { associatedtype Value = Never; var value: Value? { get } }
public protocol ReturnsValue<Value>: IntentResult {}
public protocol ProvidesDialog: IntentResult {}; public protocol ShowsSnippetView: IntentResult {}; public protocol OpensIntent: IntentResult {}
public struct IntentResultContainer<Value: Sendable, D: Sendable, O: Sendable>: IntentResult { public let value: Value?; public let dialog: IntentDialog? }
public struct YesD: Sendable {}; public struct YesO: Sendable {}
extension IntentResultContainer: ReturnsValue where Value: _Returnable {}
public protocol _Returnable {}; extension String: _Returnable {}; extension Bool: _Returnable {}; extension Int: _Returnable {}; extension IntentFile: _Returnable {}; extension Array: _Returnable where Element: _Returnable {}
extension IntentResultContainer: ProvidesDialog where D == YesD {}
extension IntentResultContainer: OpensIntent where O == YesO {}
extension IntentResult where Self == IntentResultContainer<Never, Never, Never> { public static func result() -> Self { .init(value: nil, dialog: nil) }; public static func result<I: AppIntent>(opensIntent: I) -> IntentResultContainer<Never, Never, YesO> { .init(value: nil, dialog: nil) }; public static func result(dialog: IntentDialog) -> IntentResultContainer<Never, YesD, Never> { .init(value: nil, dialog: dialog) }; public static func result<V: Sendable>(value: V) -> IntentResultContainer<V, Never, Never> { .init(value: value, dialog: nil) }; public static func result<V: Sendable>(value: V, dialog: IntentDialog) -> IntentResultContainer<V, YesD, Never> { .init(value: value, dialog: dialog) } }
public struct IntentDialog: Sendable, ExpressibleByStringInterpolation { public let text: String; public init(stringLiteral s: String) { text = s }; public init(_ s: LocalizedStringResource) { text = String(localized: s) } }
public struct IntentFile: Sendable, Hashable { public var data: Data { _d ?? (try? Data(contentsOf: fileURL!)) ?? Data() }; let _d: Data?; public var filename: String, fileURL: URL?, type: UTType?; public var removedOnCompletion = false; public init(data: Data, filename: String, type: UTType? = nil) { _d = data; self.filename = filename; self.type = type }; public init(fileURL: URL, filename: String? = nil, type: UTType? = nil) { _d = nil; self.fileURL = fileURL; self.filename = filename ?? fileURL.lastPathComponent; self.type = type }; public func data(contentType: UTType) async throws -> Data { data }; public var availableContentTypes: [UTType] { type.map { [$0] } ?? [] } }
public enum InputConnectionBehavior: Sendable { case `default`, never, connectToPreviousIntentResult }
public struct IntentInputOptions: Sendable { public init(keyboardType: Int = 0, capitalizationType: Int = 0, multiline: Bool = false, autocorrect: Bool = true, smartQuotes: Bool = true, smartDashes: Bool = true) {} }
extension String { public typealias IntentInputOptions = AppIntents.IntentInputOptions }
@propertyWrapper public final class IntentParameter<V: Sendable>: @unchecked Sendable {
    var v: V?; public var wrappedValue: V { get { if let v { return v }; if let n = Optional<Int>.none as? V { return n }; fatalError("parameter not set") } set { v = newValue } }; public var projectedValue: IntentParameter<V> { self }
    public init(title: LocalizedStringResource, description: LocalizedStringResource? = nil, default d: V? = nil, inputOptions: IntentInputOptions? = nil, supportedContentTypes: [UTType] = [], supportedTypeIdentifiers: [String] = [], requestValueDialog: IntentDialog? = nil, inputConnectionBehavior: InputConnectionBehavior = .default) { v = d }
    public func needsValueError(_ d: IntentDialog? = nil) -> Error { CocoaError(.userCancelled) }; public func requestValue(_ d: IntentDialog? = nil) async throws -> V { throw CocoaError(.userCancelled) }
}
extension AppIntent { public typealias Parameter = IntentParameter }
public protocol ParameterSummary {}
public struct EmptySummary: ParameterSummary {}
public struct ParameterSummaryString<I: AppIntent>: ExpressibleByStringInterpolation { public init(stringLiteral s: String) {}; public init(stringInterpolation: StringInterpolation) {}; public struct StringInterpolation: StringInterpolationProtocol { public init(literalCapacity: Int, interpolationCount: Int) {}; public mutating func appendLiteral(_ s: String) {}; public mutating func appendInterpolation<V>(_ k: KeyPath<I, IntentParameter<V>>) {} } }
@resultBuilder public enum ParameterSummaryListBuilder<I: AppIntent> { public static func buildExpression<V>(_ k: KeyPath<I, IntentParameter<V>>) -> Int { 0 }; public static func buildBlock(_ c: Int...) -> Int { 0 } }
public struct IntentParameterSummary<I: AppIntent>: ParameterSummary { public init(_ s: ParameterSummaryString<I>) {}; public init(_ s: ParameterSummaryString<I>, @ParameterSummaryListBuilder<I> _ l: () -> Int) {} }
extension AppIntent { public typealias Summary = IntentParameterSummary<Self> }
public struct TypeDisplayRepresentation: Sendable, ExpressibleByStringInterpolation { public init(name: LocalizedStringResource) {}; public init(stringLiteral s: String) {} }
public struct DisplayRepresentation: Sendable, ExpressibleByStringInterpolation { public struct Image: Sendable { public init(systemName: String) {} }; public let title: LocalizedStringResource; public init(title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, image: Image? = nil) { self.title = title }; public init(stringLiteral s: String) { title = LocalizedStringResource(stringLiteral: s) } }
public protocol AppValue: Sendable {}
public protocol AppEnum: AppValue, RawRepresentable, CaseIterable, Hashable where RawValue == String { static var typeDisplayRepresentation: TypeDisplayRepresentation { get }; static var caseDisplayRepresentations: [Self: DisplayRepresentation] { get } }
public protocol AppEntity: AppValue, Identifiable { associatedtype DefaultQuery: EntityQuery; static var typeDisplayRepresentation: TypeDisplayRepresentation { get }; static var defaultQuery: DefaultQuery { get }; var displayRepresentation: DisplayRepresentation { get } }
public protocol EntityQuery: Sendable { associatedtype Entity: AppEntity; init(); @MainActor func entities(for: [Entity.ID]) async throws -> [Entity]; func suggestedEntities() async throws -> [Entity] }
extension EntityQuery { public func suggestedEntities() async throws -> [Entity] { [] } }
public protocol EntityStringQuery: EntityQuery { func entities(matching: String) async throws -> [Entity] }
public struct AppShortcutPhrase<I>: ExpressibleByStringInterpolation, Sendable { public init(stringLiteral s: String) {}; public init(stringInterpolation: StringInterpolation) {}; public enum Token { case applicationName }; public struct StringInterpolation: StringInterpolationProtocol { public init(literalCapacity: Int, interpolationCount: Int) {}; public mutating func appendLiteral(_ s: String) {}; public mutating func appendInterpolation(_ t: Token) {} } }
public struct AppShortcut: Sendable { public init<I: AppIntent>(intent: I, phrases: [AppShortcutPhrase<I>], shortTitle: LocalizedStringResource, systemImageName: String) {} }
@resultBuilder public enum AppShortcutsBuilder { public static func buildBlock(_ c: AppShortcut...) -> [AppShortcut] { c } }
public protocol AppShortcutsProvider { @AppShortcutsBuilder static var appShortcuts: [AppShortcut] { get } }
extension AppShortcutsProvider { public static func updateAppShortcutParameters() {} }
extension Button { public init<I: AppIntent>(intent: I, @ViewBuilder label: @escaping () -> L) { self.init(action: {}, label: label) }; public init<I: AppIntent>(role: ButtonRole?, intent: I, @ViewBuilder label: @escaping () -> L) { self.init(action: {}, label: label) } }
