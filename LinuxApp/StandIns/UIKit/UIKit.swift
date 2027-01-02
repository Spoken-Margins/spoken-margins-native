// A stand-in for UIKit. Values that are only stored behave; anything that is laid out, drawn or shown says so.
@_exported import Foundation
@_exported import CoreGraphics
@_exported import QuartzCore
@_exported import UniformTypeIdentifiers
@_exported import SwiftUI
import AppleOnly

// MARK: Application
@MainActor open class UIResponder: NSObject {
    // Read by view tests only: nothing fills the tree in, so a read says so.
    open var accessibilityLabel: String? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityValue: String? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityHint: String? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityTraits: UIAccessibilityTraits { get { AppleOnly.touch("accessibility tree"); return [] } set {} }
    open var isAccessibilityElement: Bool { get { AppleOnly.touch("accessibility tree"); return false } set {} }
    open var accessibilityElementsHidden: Bool { get { false } set {} }
    open var accessibilityViewIsModal: Bool { get { false } set {} }
    open var accessibilityElements: [Any]? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityFrame: CGRect { get { AppleOnly.touch("accessibility tree"); return .zero } set {} }
    open var accessibilityActivationPoint: CGPoint { get { AppleOnly.touch("accessibility tree"); return .zero } set {} }
    open var accessibilityIdentifier: String? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityCustomActions: [UIAccessibilityCustomAction]? { get { AppleOnly.touch("accessibility tree"); return nil } set {} }
    open var accessibilityUserInputLabels: [String]! { get { AppleOnly.touch("accessibility tree"); return [] } set {} }
    open func accessibilityElementCount() -> Int { AppleOnly.touch("accessibility tree"); return 0 }
    open func accessibilityElement(at: Int) -> Any? { AppleOnly.touch("accessibility tree"); return nil }
    open func accessibilityActivate() -> Bool { AppleOnly.touch("accessibility tree"); return false }
    open func accessibilityIncrement() { AppleOnly.touch("accessibility tree") }
    open func accessibilityDecrement() { AppleOnly.touch("accessibility tree") }

    @MainActor public override init() {}
    @MainActor open var next: UIResponder? { nil }
    @MainActor open var isFirstResponder: Bool { false }
    @MainActor open var canBecomeFirstResponder: Bool { false }
    @MainActor @discardableResult open func becomeFirstResponder() -> Bool { AppleOnly.touch("first responder"); return false }
    @MainActor @discardableResult open func resignFirstResponder() -> Bool { true }
    @MainActor open func touchesBegan(_ t: Set<UITouch>, with: UIEvent?) {}
    @MainActor open func touchesMoved(_ t: Set<UITouch>, with: UIEvent?) {}
    @MainActor open func touchesEnded(_ t: Set<UITouch>, with: UIEvent?) {}
    @MainActor open func touchesCancelled(_ t: Set<UITouch>, with: UIEvent?) {}
    @MainActor open func accessibilityPerformEscape() -> Bool { false }
    public static let keyboardWillShowNotification = Notification.Name("UIKeyboardWillShow"), keyboardDidShowNotification = Notification.Name("UIKeyboardDidShow")
    public static let keyboardWillHideNotification = Notification.Name("UIKeyboardWillHide"), keyboardDidHideNotification = Notification.Name("UIKeyboardDidHide"), keyboardWillChangeFrameNotification = Notification.Name("UIKeyboardWillChangeFrame")
    public static let keyboardFrameEndUserInfoKey = "UIKeyboardFrameEndUserInfoKey"
    public static let keyboardResignStandIn = Selector("resignFirstResponder")
}
public struct UIBackgroundTaskIdentifier: RawRepresentable, Hashable, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let invalid = Self(rawValue: 0) }
public enum UIBackgroundRefreshStatus: Int, Sendable { case restricted, denied, available }
public enum UIInterfaceOrientation: Int, Sendable { case unknown, portrait, portraitUpsideDown, landscapeLeft, landscapeRight; public var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }; public var isPortrait: Bool { self == .portrait } }
public struct UIInterfaceOrientationMask: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let portrait = Self(rawValue: 2), landscape = Self(rawValue: 24), all = Self(rawValue: 30), allButUpsideDown = Self(rawValue: 26), landscapeRight = Self(rawValue: 8), landscapeLeft = Self(rawValue: 16) }
@MainActor open class UIApplication: UIResponder {
    public static let shared = UIApplication()
    public enum State: Int, Sendable { case active, inactive, background }
    public struct LaunchOptionsKey: Hashable, Sendable {}
    public struct OpenExternalURLOptionsKey: Hashable, Sendable {}
    public struct OpenURLOptionsKey: Hashable, Sendable {}
    open var applicationState: State { .active }
    open var connectedScenes: Set<UIScene> { [] }
    open var delegate: UIApplicationDelegate?
    open var isProtectedDataAvailable: Bool { true }
    open var isIdleTimerDisabled = false
    open var applicationIconBadgeNumber = 0
    open var backgroundRefreshStatus: UIBackgroundRefreshStatus { .available }
    open var backgroundTimeRemaining: TimeInterval { .greatestFiniteMagnitude }
    open var preferredContentSizeCategory: UIContentSizeCategory { .large }
    private var task = 0
    open func beginBackgroundTask(withName: String? = nil, expirationHandler: (@MainActor @Sendable () -> Void)? = nil) -> UIBackgroundTaskIdentifier { task += 1; return .init(rawValue: task) }
    open func endBackgroundTask(_ i: UIBackgroundTaskIdentifier) {}
    open func canOpenURL(_ u: URL) -> Bool { AppleOnly.touch("UIApplication.canOpenURL"); return false }
    open func open(_ u: URL, options: [OpenExternalURLOptionsKey: Any] = [:], completionHandler: (@MainActor @Sendable (Bool) -> Void)? = nil) { AppleOnly.touch("UIApplication.open"); completionHandler?(false) }
    @discardableResult open func open(_ u: URL, options: [OpenExternalURLOptionsKey: Any] = [:]) async -> Bool { AppleOnly.touch("UIApplication.open"); return false }
    @discardableResult open func sendAction(_ a: Selector, to: Any?, from: Any?, for: UIEvent?) -> Bool { false }
    open func beginReceivingRemoteControlEvents() {}
    open func endReceivingRemoteControlEvents() {}
    open func registerForRemoteNotifications() {}
    nonisolated public static let openSettingsURLString = "app-settings:"
    nonisolated public static let didEnterBackgroundNotification = Notification.Name("UIApplicationDidEnterBackground"), willEnterForegroundNotification = Notification.Name("UIApplicationWillEnterForeground")
    nonisolated public static let didBecomeActiveNotification = Notification.Name("UIApplicationDidBecomeActive"), willResignActiveNotification = Notification.Name("UIApplicationWillResignActive")
    nonisolated public static let willTerminateNotification = Notification.Name("UIApplicationWillTerminate"), didReceiveMemoryWarningNotification = Notification.Name("UIApplicationDidReceiveMemoryWarning")
    nonisolated public static let significantTimeChangeNotification = Notification.Name("UIApplicationSignificantTimeChange"), userDidTakeScreenshotNotification = Notification.Name("UIApplicationUserDidTakeScreenshot")
    nonisolated public static let protectedDataDidBecomeAvailableNotification = Notification.Name("UIApplicationProtectedDataDidBecomeAvailable"), protectedDataWillBecomeUnavailableNotification = Notification.Name("UIApplicationProtectedDataWillBecomeUnavailable")
}
@MainActor public protocol UIApplicationDelegate: NSObjectProtocol {}
@MainActor @preconcurrency @propertyWrapper public struct UIApplicationDelegateAdaptor<D: NSObject & UIApplicationDelegate>: DynamicProperty { public init(_ t: D.Type = D.self) {}; public var wrappedValue: D { fatalError() }; nonisolated public mutating func update() {} }
public struct UISceneSessionRole: Hashable, Sendable {}
@MainActor open class UISceneSession: NSObject { open var persistentIdentifier: String { "stand-in" } }
@MainActor open class UIScene: UIResponder { public enum ActivationState: Int, Sendable { case unattached = -1, foregroundActive, foregroundInactive, background }; open var activationState: ActivationState { .foregroundActive }
    nonisolated public static let didActivateNotification = Notification.Name("UISceneDidActivate"), willDeactivateNotification = Notification.Name("UISceneWillDeactivate"), didEnterBackgroundNotification = Notification.Name("UISceneDidEnterBackground"), willEnterForegroundNotification = Notification.Name("UISceneWillEnterForeground") }
@MainActor open class UIWindowScene: UIScene {
    open var windows: [UIWindow] { [] }; open var session: UISceneSession { .init() }
    open var keyWindow: UIWindow? { nil }
    open var screen: UIScreen { .main }
    open var interfaceOrientation: UIInterfaceOrientation { .portrait }
    open var traitCollection: UITraitCollection { .current }
    open var coordinateSpace: UICoordinateSpace { UIScreen.main }
    open class GeometryPreferences: NSObject { public final class iOS: GeometryPreferences { public init(interfaceOrientations: UIInterfaceOrientationMask) {} } }
    open func requestGeometryUpdate(_ g: GeometryPreferences, errorHandler: ((Error) -> Void)? = nil) {}
}
@MainActor public protocol UICoordinateSpace: AnyObject { var bounds: CGRect { get } }
@MainActor open class UIScreen: NSObject, UICoordinateSpace { public static let main = UIScreen(); open var bounds: CGRect { AppleOnly.touch("UIScreen"); return CGRect(x: 0, y: 0, width: 393, height: 852) }; open var scale: CGFloat { 3 }; open var maximumFramesPerSecond: Int { 60 }; open var brightness: CGFloat = 0.5; open var isCaptured: Bool { false }; open var traitCollection: UITraitCollection { .current }
    nonisolated public static let capturedDidChangeNotification = Notification.Name("UIScreenCapturedDidChange") }
public enum UIUserInterfaceIdiom: Int, Sendable { case unspecified = -1, phone, pad, tv, carPlay, mac = 5, vision }
@MainActor open class UIDevice: NSObject {
    public static let current = UIDevice()
    public enum BatteryState: Int, Sendable { case unknown, unplugged, charging, full }
    open var userInterfaceIdiom: UIUserInterfaceIdiom { .phone }
    open var model: String { "iPhone" }; open var systemName: String { "iOS" }; open var systemVersion: String { "26.0" }; open var name: String { "iPhone" }
    open var identifierForVendor: UUID? { nil }
    open var batteryLevel: Float { -1 }; open var batteryState: BatteryState { .unknown }; open var isBatteryMonitoringEnabled = false
    nonisolated public static let batteryStateDidChangeNotification = Notification.Name("UIDeviceBatteryStateDidChange"), batteryLevelDidChangeNotification = Notification.Name("UIDeviceBatteryLevelDidChange"), orientationDidChangeNotification = Notification.Name("UIDeviceOrientationDidChange")
}
public struct UIPasteboardDetection {}
/// A real in-memory pasteboard.
open class UIPasteboard: NSObject, @unchecked Sendable {
    public static let general = UIPasteboard()
    open var numberOfItems: Int { hasStrings || hasURLs || hasImages ? 1 : 0 }; open var types: [String] { (hasURLs ? ["public.url"] : []) + (hasStrings ? ["public.utf8-plain-text"] : []) }
    public static let changedNotification = Notification.Name("UIPasteboardChanged")
    public struct OptionsKey: Hashable, Sendable { public static let expirationDate = Self(), localOnly = Self() }
    public struct DetectionPattern: Hashable, Sendable { public static let probableWebURL = Self(), probableWebSearch = Self() }
    public struct DetectedValues: Sendable { public var probableWebURL: String { "" }; public var patterns: Set<PartialKeyPath<DetectedValues>> { [] }; public var links: [URL] { [] } }
    public private(set) var changeCount = 0
    public var items: [[String: Any]] = [] { didSet { changeCount += 1; NotificationCenter.default.post(name: Self.changedNotification, object: self) } }
    public var string: String? { get { items.first?["public.utf8-plain-text"] as? String } set { items = newValue.map { [["public.utf8-plain-text": $0]] } ?? [] } }
    public var url: URL? { get { items.first?["public.url"] as? URL } set { items = newValue.map { [["public.url": $0]] } ?? [] } }
    public var image: UIImage? { get { items.first?["public.image"] as? UIImage } set { items = newValue.map { [["public.image": $0]] } ?? [] } }
    public var hasStrings: Bool { string != nil }; public var hasURLs: Bool { url != nil }; public var hasImages: Bool { image != nil }
    public var itemProviders: [NSItemProvider] { [] }
    public func setItems(_ i: [[String: Any]], options: [OptionsKey: Any] = [:]) { items = i }
    public func setValue(_ v: Any, forPasteboardType t: String) { items = [[t: v]] }
    public func data(forPasteboardType t: String) -> Data? { items.first?[t] as? Data }
    public func setData(_ d: Data, forPasteboardType t: String) { items = [[t: d]] }
    public func contains(pasteboardTypes t: [String]) -> Bool { items.first.map { i in t.contains { i[$0] != nil } } ?? false }
    public func detectedPatterns(for: Set<PartialKeyPath<DetectedValues>>) async throws -> Set<PartialKeyPath<DetectedValues>> { AppleOnly.touch("UIPasteboard detection"); return [] }
    public func detectedValues(for: Set<PartialKeyPath<DetectedValues>>) async throws -> DetectedValues { AppleOnly.touch("UIPasteboard detection"); return .init() }
}

// MARK: Accessibility
public enum UIAccessibility {
    public struct Notification: Hashable, Sendable { let n: Int; public static let announcement = Self(n: 0), screenChanged = Self(n: 1), layoutChanged = Self(n: 2), pageScrolled = Self(n: 3) }
    public static func post(notification: Notification, argument: Any?) {}
    public static var isReduceMotionEnabled: Bool { false }
    public static var isVoiceOverRunning: Bool { false }
    public static var isSwitchControlRunning: Bool { false }
    public static var isSpeakSelectionEnabled: Bool { false }
    public static var isSpeakScreenEnabled: Bool { false }
    public static var isAssistiveTouchRunning: Bool { false }
    public static var isBoldTextEnabled: Bool { false }
    public static var isReduceTransparencyEnabled: Bool { false }
    public static var isDarkerSystemColorsEnabled: Bool { false }
    public static let reduceMotionStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilityReduceMotion"), voiceOverStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilityVoiceOver")
    public static let switchControlStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilitySwitchControl"), speakSelectionStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilitySpeakSelection")
    public static let speakScreenStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilitySpeakScreen"), assistiveTouchStatusDidChangeNotification = Foundation.Notification.Name("UIAccessibilityAssistiveTouch")
    public static let announcementDidFinishNotification = Foundation.Notification.Name("UIAccessibilityAnnouncementDidFinish"), announcementStringValueUserInfoKey = "s", announcementWasSuccessfulUserInfoKey = "w"
}
public struct UIAccessibilityTraits: OptionSet, Sendable { public let rawValue: UInt64; public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let none = Self([]), button = Self(rawValue: 1), link = Self(rawValue: 2), header = Self(rawValue: 4), selected = Self(rawValue: 8), staticText = Self(rawValue: 16), notEnabled = Self(rawValue: 32), adjustable = Self(rawValue: 64), image = Self(rawValue: 128), updatesFrequently = Self(rawValue: 256), searchField = Self(rawValue: 512), allowsDirectInteraction = Self(rawValue: 1024), startsMediaSession = Self(rawValue: 2048), playsSound = Self(rawValue: 4096), summaryElement = Self(rawValue: 8192), keyboardKey = Self(rawValue: 16384), tabBar = Self(rawValue: 32768), causesPageTurn = Self(rawValue: 65536) }
@MainActor open class UIAccessibilityCustomAction: NSObject { public let name: String; public init(name: String, actionHandler: ((UIAccessibilityCustomAction) -> Bool)?) { self.name = name } }
@MainActor open class UIAccessibilityElement: UIResponder { public init(accessibilityContainer: Any) { super.init() }; open var accessibilityFrameInContainerSpace = CGRect.zero }
@MainActor private final class AX { var label: String?, value: String?, hint: String?, id: String?, traits: UIAccessibilityTraits = [], isElement = false, hidden = false }
// MARK: Traits, colors, fonts, images
public struct UIContentSizeCategory: RawRepresentable, Hashable, Sendable {
    public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }
    public static let unspecified = Self(rawValue: "U"), extraSmall = Self(rawValue: "XS"), small = Self(rawValue: "S"), medium = Self(rawValue: "M"), large = Self(rawValue: "L"), extraLarge = Self(rawValue: "XL"), extraExtraLarge = Self(rawValue: "XXL"), extraExtraExtraLarge = Self(rawValue: "XXXL")
    public static let accessibilityMedium = Self(rawValue: "AXM"), accessibilityLarge = Self(rawValue: "AXL"), accessibilityExtraLarge = Self(rawValue: "AXXL"), accessibilityExtraExtraLarge = Self(rawValue: "AXXXL"), accessibilityExtraExtraExtraLarge = Self(rawValue: "AXXXXL")
    public var isAccessibilityCategory: Bool { rawValue.hasPrefix("AX") }
    public init(_ d: DynamicTypeSize?) { self = .large }
    public static let didChangeNotification = Notification.Name("UIContentSizeCategoryDidChange")
}
public enum UIUserInterfaceStyle: Int, Sendable { case unspecified, light, dark }
public enum UIUserInterfaceSizeClass: Int, Sendable { case unspecified, compact, regular }
public enum UIAccessibilityContrast: Int, Sendable { case unspecified = -1, normal, high }
public protocol UIMutableTraits {
    var userInterfaceStyle: UIUserInterfaceStyle { get set }; var preferredContentSizeCategory: UIContentSizeCategory { get set }; var horizontalSizeClass: UIUserInterfaceSizeClass { get set }; var verticalSizeClass: UIUserInterfaceSizeClass { get set }; var displayScale: CGFloat { get set }; var accessibilityContrast: UIAccessibilityContrast { get set }
}
struct Traits: UIMutableTraits { var userInterfaceStyle = UIUserInterfaceStyle.light, preferredContentSizeCategory = UIContentSizeCategory.large, horizontalSizeClass = UIUserInterfaceSizeClass.compact, verticalSizeClass = UIUserInterfaceSizeClass.regular, displayScale: CGFloat = 3, accessibilityContrast = UIAccessibilityContrast.normal }
open class UITraitCollection: NSObject, @unchecked Sendable {
    var t = Traits()
    public static let current = UITraitCollection()
    public override init() {}
    public init(userInterfaceStyle: UIUserInterfaceStyle) { t.userInterfaceStyle = userInterfaceStyle }
    public init(preferredContentSizeCategory: UIContentSizeCategory) { t.preferredContentSizeCategory = preferredContentSizeCategory }
    public init(accessibilityContrast: UIAccessibilityContrast) { t.accessibilityContrast = accessibilityContrast }
    public init(horizontalSizeClass: UIUserInterfaceSizeClass) { t.horizontalSizeClass = horizontalSizeClass }
    public init(verticalSizeClass: UIUserInterfaceSizeClass) { t.verticalSizeClass = verticalSizeClass }
    public convenience init(mutations: (inout any UIMutableTraits) -> Void) { self.init(); var m: any UIMutableTraits = t; mutations(&m); t = m as! Traits }
    public init(traitsFrom: [UITraitCollection]) {}
    public var userInterfaceStyle: UIUserInterfaceStyle { t.userInterfaceStyle }; public var preferredContentSizeCategory: UIContentSizeCategory { t.preferredContentSizeCategory }; public var accessibilityContrast: UIAccessibilityContrast { t.accessibilityContrast }
    public var horizontalSizeClass: UIUserInterfaceSizeClass { t.horizontalSizeClass }; public var verticalSizeClass: UIUserInterfaceSizeClass { t.verticalSizeClass }; public var displayScale: CGFloat { t.displayScale }; public var userInterfaceIdiom: UIUserInterfaceIdiom { .phone }
    public func performAsCurrent(_ a: () -> Void) { a() }
}
public protocol UITraitDefinitionStandIn {}
public struct UITraitPreferredContentSizeCategory: UITraitDefinitionStandIn {}; public struct UITraitUserInterfaceStyle: UITraitDefinitionStandIn {}; public struct UITraitHorizontalSizeClass: UITraitDefinitionStandIn {}; public struct UITraitVerticalSizeClass: UITraitDefinitionStandIn {}
public typealias UITrait = any UITraitDefinitionStandIn.Type
open class UIColor: NSObject, NSSecureCoding, @unchecked Sendable {
    let c: [CGFloat]?, dyn: ((UITraitCollection) -> UIColor)?
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { c = [red, green, blue, alpha]; dyn = nil }
    public init(displayP3Red red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { c = [red, green, blue, alpha]; dyn = nil }
    public init(white: CGFloat, alpha: CGFloat) { c = [white, white, white, alpha]; dyn = nil }
    public init(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) { c = nil; dyn = nil }
    public init(cgColor: CGColor) { c = cgColor.components; dyn = nil }
    public init(_ s: Color) { c = nil; dyn = nil }
    public init(dynamicProvider: @escaping (UITraitCollection) -> UIColor) { c = nil; dyn = dynamicProvider }
    public init?(named: String, in: Bundle? = nil, compatibleWith: UITraitCollection? = nil) { c = nil; dyn = nil }
    init(system: Void) { c = nil; dyn = nil }
    public required init?(coder: NSCoder) { return nil }
    public func encode(with: NSCoder) {}
    public static var supportsSecureCoding: Bool { true }
    public var cgColor: CGColor { CGColor(red: c?[0] ?? 0, green: c?[1] ?? 0, blue: c?[2] ?? 0, alpha: c?[3] ?? 1) }
    public func resolvedColor(with t: UITraitCollection) -> UIColor { dyn.map { $0(t).resolvedColor(with: t) } ?? self }
    @discardableResult public func getRed(_ r: UnsafeMutablePointer<CGFloat>?, green g: UnsafeMutablePointer<CGFloat>?, blue b: UnsafeMutablePointer<CGFloat>?, alpha a: UnsafeMutablePointer<CGFloat>?) -> Bool {
        let v = dyn.map { $0(.current).c } ?? c
        guard let v else { AppleOnly.touch("system color values"); return false }
        r?.pointee = v[0]; g?.pointee = v[1]; b?.pointee = v[2]; a?.pointee = v[3]; return true
    }
    @discardableResult public func getWhite(_ w: UnsafeMutablePointer<CGFloat>?, alpha a: UnsafeMutablePointer<CGFloat>?) -> Bool { AppleOnly.touch("system color values"); return false }
    public func withAlphaComponent(_ a: CGFloat) -> UIColor { c.map { UIColor(red: $0[0], green: $0[1], blue: $0[2], alpha: a) } ?? self }
    public func setFill() {}; public func setStroke() {}; public func set() {}
    static func sys() -> UIColor { UIColor(system: ()) }
    public static let white = UIColor(white: 1, alpha: 1), black = UIColor(white: 0, alpha: 1), clear = UIColor(white: 0, alpha: 0), red = UIColor(red: 1, green: 0, blue: 0, alpha: 1), green = UIColor(red: 0, green: 1, blue: 0, alpha: 1), blue = UIColor(red: 0, green: 0, blue: 1, alpha: 1)
    public static let gray = UIColor(white: 0.5, alpha: 1), darkGray = UIColor(white: 1 / 3, alpha: 1), lightGray = UIColor(white: 2 / 3, alpha: 1), orange = UIColor(red: 1, green: 0.5, blue: 0, alpha: 1), yellow = UIColor(red: 1, green: 1, blue: 0, alpha: 1), purple = UIColor(red: 0.5, green: 0, blue: 0.5, alpha: 1), brown = UIColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1), cyan = UIColor(red: 0, green: 1, blue: 1, alpha: 1), magenta = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
    public static let label = sys(), secondaryLabel = sys(), tertiaryLabel = sys(), quaternaryLabel = sys(), placeholderText = sys(), link = sys(), separator = sys(), opaqueSeparator = sys(), tintColor = sys()
    public static let systemBackground = sys(), secondarySystemBackground = sys(), tertiarySystemBackground = sys(), systemGroupedBackground = sys(), secondarySystemGroupedBackground = sys(), tertiarySystemGroupedBackground = sys(), systemFill = sys(), secondarySystemFill = sys(), tertiarySystemFill = sys(), quaternarySystemFill = sys()
    public static let systemRed = sys(), systemOrange = sys(), systemYellow = sys(), systemGreen = sys(), systemMint = sys(), systemTeal = sys(), systemCyan = sys(), systemBlue = sys(), systemIndigo = sys(), systemPurple = sys(), systemPink = sys(), systemBrown = sys(), systemGray = sys(), systemGray2 = sys(), systemGray3 = sys(), systemGray4 = sys(), systemGray5 = sys(), systemGray6 = sys()
}
extension Color { nonisolated public init(uiColor: UIColor) { self.init(cgColor: uiColor.cgColor) }; nonisolated public init(_ u: UIColor) { self.init(cgColor: u.cgColor) } }
open class UIFontDescriptor: NSObject, @unchecked Sendable {
    public struct SymbolicTraits: OptionSet, Sendable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }; public static let traitBold = Self(rawValue: 2), traitItalic = Self(rawValue: 1), traitMonoSpace = Self(rawValue: 1024) }
    public enum SystemDesign: Sendable { case `default`, rounded, serif, monospaced }
    public struct AttributeName: Hashable, Sendable { public static let traits = Self(), size = Self(), featureSettings = Self() }
    public struct TraitKey: Hashable, Sendable { public static let weight = Self() }
    public func withSymbolicTraits(_ t: SymbolicTraits) -> UIFontDescriptor? { self }
    public func withDesign(_ d: SystemDesign) -> UIFontDescriptor? { self }
    public func addingAttributes(_ a: [AttributeName: Any] = [:]) -> UIFontDescriptor { self }
    public static func preferredFontDescriptor(withTextStyle: UIFont.TextStyle, compatibleWith: UITraitCollection? = nil) -> UIFontDescriptor { .init() }
    public var pointSize: CGFloat { AppleOnly.touch("UIFont metrics"); return 17 }
    public var symbolicTraits: SymbolicTraits { [] }
}
open class UIFont: NSObject, @unchecked Sendable {
    public struct TextStyle: Hashable, Sendable { let n: Int; public static let largeTitle = Self(n: 0), title1 = Self(n: 1), title2 = Self(n: 2), title3 = Self(n: 3), headline = Self(n: 4), subheadline = Self(n: 5), body = Self(n: 6), callout = Self(n: 7), footnote = Self(n: 8), caption1 = Self(n: 9), caption2 = Self(n: 10) }
    public struct Weight: Hashable, Sendable { let n: Int; public static let ultraLight = Self(n: 0), light = Self(n: 1), regular = Self(n: 2), medium = Self(n: 3), semibold = Self(n: 4), bold = Self(n: 5), heavy = Self(n: 6), black = Self(n: 7), thin = Self(n: 8) }
    let size: CGFloat?
    init(_ s: CGFloat?) { size = s }
    public init(descriptor: UIFontDescriptor, size s: CGFloat) { size = s }
    public init?(name: String, size s: CGFloat) { size = s }
    public static func systemFont(ofSize s: CGFloat) -> UIFont { .init(s) }
    public static func systemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { .init(s) }
    public static func boldSystemFont(ofSize s: CGFloat) -> UIFont { .init(s) }
    public static func italicSystemFont(ofSize s: CGFloat) -> UIFont { .init(s) }
    public static func monospacedSystemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { .init(s) }
    public static func monospacedDigitSystemFont(ofSize s: CGFloat, weight: Weight) -> UIFont { .init(s) }
    public static func preferredFont(forTextStyle: TextStyle) -> UIFont { .init(nil) }
    public static func preferredFont(forTextStyle: TextStyle, compatibleWith: UITraitCollection?) -> UIFont { .init(nil) }
    private func metric() -> CGFloat { AppleOnly.touch("UIFont metrics"); return size ?? 17 }
    public var pointSize: CGFloat { size ?? metric() }
    public var lineHeight: CGFloat { metric() }; public var ascender: CGFloat { metric() }; public var descender: CGFloat { -metric() }; public var capHeight: CGFloat { metric() }; public var xHeight: CGFloat { metric() }; public var leading: CGFloat { 0 }
    public var fontName: String { "System" }; public var familyName: String { "System" }
    public var fontDescriptor: UIFontDescriptor { .init() }
    public func withSize(_ s: CGFloat) -> UIFont { .init(s) }
}
open class UIFontMetrics: NSObject, @unchecked Sendable { public static let `default` = UIFontMetrics(forTextStyle: .body); public init(forTextStyle: UIFont.TextStyle) {}
    public func scaledValue(for v: CGFloat) -> CGFloat { AppleOnly.touch("UIFontMetrics"); return v }; public func scaledValue(for v: CGFloat, compatibleWith: UITraitCollection?) -> CGFloat { AppleOnly.touch("UIFontMetrics"); return v }; public func scaledFont(for f: UIFont) -> UIFont { f }; public func scaledFont(for f: UIFont, compatibleWith: UITraitCollection?) -> UIFont { f }; public func scaledFont(for f: UIFont, maximumPointSize: CGFloat) -> UIFont { f } }
open class UIImage: NSObject, @unchecked Sendable {
    public enum RenderingMode: Int, Sendable { case automatic, alwaysOriginal, alwaysTemplate }
    public enum Orientation: Int, Sendable { case up, down, left, right, upMirrored, downMirrored, leftMirrored, rightMirrored }
    public enum SymbolScale: Int, Sendable { case `default` = -1, unspecified, small, medium, large }
    open class Configuration: NSObject, @unchecked Sendable {}
    public enum SymbolWeight: Int, Sendable { case unspecified, ultraLight, thin, light, regular, medium, semibold, bold, heavy, black }
    public final class SymbolConfiguration: Configuration, @unchecked Sendable { public init(pointSize: CGFloat) {}; public init(pointSize: CGFloat, weight: SymbolWeight) {}; public init(pointSize: CGFloat, weight: SymbolWeight, scale: SymbolScale) {}; public init(textStyle: UIFont.TextStyle) {}; public init(font: UIFont) {}; public init(font: UIFont, scale: SymbolScale) {}; public init(paletteColors: [UIColor]) {}; public func applying(_ c: Configuration) -> Self { self } }
    public override init() { super.init() }
    public init?(data: Data) { AppleOnly.touch("UIImage decoding"); return nil }
    public init?(data: Data, scale: CGFloat) { AppleOnly.touch("UIImage decoding"); return nil }
    public init?(contentsOfFile: String) { AppleOnly.touch("UIImage decoding"); return nil }
    public init?(named: String) { AppleOnly.touch("UIImage asset"); return nil }
    public init?(named: String, in: Bundle?, compatibleWith: UITraitCollection?) { AppleOnly.touch("UIImage asset"); return nil }
    public init?(systemName: String) { AppleOnly.touch("UIImage symbol"); return nil }
    public init?(systemName: String, withConfiguration: Configuration?) { AppleOnly.touch("UIImage symbol"); return nil }
    public init(cgImage: CGImage) {}
    public init(cgImage: CGImage, scale: CGFloat, orientation: Orientation) {}
    public var size: CGSize { AppleOnly.touch("UIImage"); return .zero }; public var scale: CGFloat { 1 }; public var cgImage: CGImage? { AppleOnly.touch("UIImage"); return nil }; public var imageOrientation: Orientation { .up }; public var images: [UIImage]? { nil }; public var duration: TimeInterval { 0 }
    public func pngData() -> Data? { AppleOnly.touch("UIImage encoding"); return nil }
    public func jpegData(compressionQuality: CGFloat) -> Data? { AppleOnly.touch("UIImage encoding"); return nil }
    public func draw(in: CGRect) {}; public func draw(at: CGPoint) {}
    public func withTintColor(_ c: UIColor) -> UIImage { self }; public func withTintColor(_ c: UIColor, renderingMode: RenderingMode) -> UIImage { self }; public func withRenderingMode(_ m: RenderingMode) -> UIImage { self }; public func withConfiguration(_ c: Configuration) -> UIImage { self }
    public func preparingThumbnail(of: CGSize) -> UIImage? { AppleOnly.touch("UIImage"); return nil }; public func byPreparingThumbnail(ofSize: CGSize) async -> UIImage? { AppleOnly.touch("UIImage"); return nil }; public func preparingForDisplay() -> UIImage? { self }; public func byPreparingForDisplay() async -> UIImage? { self }
}
extension Image { nonisolated public init(uiImage: UIImage) { self.init(systemName: "photo") } }
public func UIRectFill(_ r: CGRect) {}
public func UIGraphicsGetCurrentContext() -> CGContext? { AppleOnly.touch("UIGraphics"); return nil }
public func UIGraphicsPushContext(_ c: CGContext) {}
public func UIGraphicsPopContext() {}
public func UIGraphicsBeginPDFContextToData(_ d: NSMutableData, _ r: CGRect, _ i: [AnyHashable: Any]?) { AppleOnly.touch("UIGraphicsPDF") }
public func UIGraphicsBeginPDFPage() {}; public func UIGraphicsBeginPDFPageWithInfo(_ r: CGRect, _ i: [AnyHashable: Any]?) {}; public func UIGraphicsEndPDFContext() {}
open class UIGraphicsRendererFormat: NSObject { public override required init() {} }
open class UIGraphicsImageRendererFormat: UIGraphicsRendererFormat { public enum Range: Sendable { case standard, extended, automatic }; open var scale: CGFloat = 1, opaque = false, preferredRange = Range.standard; public static func `default`() -> Self { .init() }; public static func preferred() -> Self { .init() } }
open class UIGraphicsImageRendererContext: NSObject { public var cgContext: CGContext { CGContext() }; public var currentImage: UIImage { UIImage() }; public func fill(_ r: CGRect) {}; public func clip(to: CGRect) {} }
open class UIGraphicsImageRenderer: NSObject { public init(size: CGSize) {}; public init(size: CGSize, format: UIGraphicsImageRendererFormat) {}; public init(bounds: CGRect) {}; public init(bounds: CGRect, format: UIGraphicsImageRendererFormat) {}
    public func image(actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage { AppleOnly.touch("UIGraphicsImageRenderer"); return UIImage() }; public func pngData(actions: (UIGraphicsImageRendererContext) -> Void) -> Data { AppleOnly.touch("UIGraphicsImageRenderer"); return Data() }; public func jpegData(withCompressionQuality: CGFloat, actions: (UIGraphicsImageRendererContext) -> Void) -> Data { AppleOnly.touch("UIGraphicsImageRenderer"); return Data() } }
open class UIGraphicsPDFRendererFormat: UIGraphicsRendererFormat { open var documentInfo: [String: Any] = [:] }
open class UIGraphicsPDFRendererContext: NSObject { public var cgContext: CGContext { CGContext() }; public var pdfContextBounds: CGRect { .zero }; public func beginPage() {}; public func beginPage(withBounds: CGRect, pageInfo: [String: Any]) {}; public func setURL(_ u: URL, for: CGRect) {}; public func addDestination(withName: String, at: CGPoint) {} }
open class UIGraphicsPDFRenderer: NSObject { public init(bounds: CGRect) {}; public init(bounds: CGRect, format: UIGraphicsPDFRendererFormat) {}
    public func pdfData(actions: (UIGraphicsPDFRendererContext) -> Void) -> Data { AppleOnly.touch("UIGraphicsPDFRenderer"); return Data() }; public func writePDF(to: URL, withActions: (UIGraphicsPDFRendererContext) -> Void) throws { AppleOnly.touch("UIGraphicsPDFRenderer") } }
open class UIBezierPath: NSObject { open var bounds: CGRect { AppleOnly.touch("UIBezierPath"); return .zero };  public override init() {}; public init(rect: CGRect) {}; public init(roundedRect: CGRect, cornerRadius: CGFloat) {}; public init(ovalIn: CGRect) {}; public init(cgPath: CGPath) {}; open var lineWidth: CGFloat = 1, lineCapStyle = CGLineCap.butt, lineJoinStyle = CGLineJoin.miter, usesEvenOddFillRule = false; open var cgPath: CGPath { CGPath() }; open func move(to: CGPoint) {}; open func addLine(to: CGPoint) {}; open func addQuadCurve(to: CGPoint, controlPoint: CGPoint) {}; open func addCurve(to: CGPoint, controlPoint1: CGPoint, controlPoint2: CGPoint) {}; open func close() {}; open func fill() {}; open func stroke() {}; open func addClip() {}; open func append(_ p: UIBezierPath) {} }

// MARK: Text
public enum NSTextAlignment: Int, Sendable { case left, center, right, justified, natural }
public enum NSLineBreakMode: Int, Sendable { case byWordWrapping, byCharWrapping, byClipping, byTruncatingHead, byTruncatingTail, byTruncatingMiddle }
public struct NSUnderlineStyle: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let single = Self(rawValue: 1), thick = Self(rawValue: 2) }
open class NSParagraphStyle: NSObject { public struct LineBreakStrategy: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let standard = Self(rawValue: 0xFFFF), pushOut = Self(rawValue: 1) }; open var lineBreakStrategy: LineBreakStrategy { get { [] } set {} }; open var alignment: NSTextAlignment { get { .natural } set {} }; open var lineSpacing: CGFloat { get { 0 } set {} }; open var paragraphSpacing: CGFloat { get { 0 } set {} }; open var lineBreakMode: NSLineBreakMode { get { .byWordWrapping } set {} }; open var headIndent: CGFloat { get { 0 } set {} }; open var firstLineHeadIndent: CGFloat { get { 0 } set {} }; open var lineHeightMultiple: CGFloat { get { 0 } set {} }; open var paragraphSpacingBefore: CGFloat { get { 0 } set {} }; open var minimumLineHeight: CGFloat { get { 0 } set {} }; open var maximumLineHeight: CGFloat { get { 0 } set {} }; open var hyphenationFactor: Float { get { 0 } set {} } }
open class NSMutableParagraphStyle: NSParagraphStyle {}
extension NSAttributedString.Key { public static let font = Self("NSFont"), foregroundColor = Self("NSColor"), backgroundColor = Self("NSBackgroundColor"), paragraphStyle = Self("NSParagraphStyle"), underlineStyle = Self("NSUnderline"), strikethroughStyle = Self("NSStrikethrough"), link = Self("NSLink"), kern = Self("NSKern"), attachment = Self("NSAttachment"), baselineOffset = Self("NSBaselineOffset"), accessibilitySpeechPunctuation = Self("p"), accessibilitySpeechQueueAnnouncement = Self("UIAccessibilitySpeechAttributeQueueAnnouncement"), accessibilitySpeechAnnouncementPriority = Self("pr") }
public struct NSStringDrawingOptions: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let usesLineFragmentOrigin = Self(rawValue: 1), usesFontLeading = Self(rawValue: 2), truncatesLastVisibleLine = Self(rawValue: 32) }
open class NSStringDrawingContext: NSObject { open var minimumScaleFactor: CGFloat = 0 }
extension NSAttributedString {
    public func size() -> CGSize { AppleOnly.touch("text measuring"); return .zero }
    public func draw(in: CGRect) {}; public func draw(at: CGPoint) {}; public func draw(with: CGRect, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) {}
    public func boundingRect(with: CGSize, options: NSStringDrawingOptions = [], context: NSStringDrawingContext?) -> CGRect { AppleOnly.touch("text measuring"); return .zero }
    public struct DocumentType: Hashable, Sendable { public static let html = Self(), rtf = Self(), plain = Self() }
    public struct DocumentReadingOptionKey: Hashable, Sendable { public static let documentType = Self(), characterEncoding = Self() }
    public struct DocumentAttributeKey: Hashable, Sendable { public static let documentType = Self() }
    public convenience init(data: Data, options: [DocumentReadingOptionKey: Any], documentAttributes: Any?) throws { AppleOnly.touch("NSAttributedString documents"); throw CocoaError(.fileReadCorruptFile) }
}
extension NSString {
    public func size(withAttributes: [NSAttributedString.Key: Any]? = nil) -> CGSize { AppleOnly.touch("text measuring"); return .zero }
    public func draw(in: CGRect, withAttributes: [NSAttributedString.Key: Any]? = nil) {}; public func draw(at: CGPoint, withAttributes: [NSAttributedString.Key: Any]? = nil) {}
    public func boundingRect(with: CGSize, options: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?) -> CGRect { AppleOnly.touch("text measuring"); return .zero }
}
extension String {
    public func size(withAttributes a: [NSAttributedString.Key: Any]? = nil) -> CGSize { (self as NSString).size(withAttributes: a) }
    public func draw(in r: CGRect, withAttributes: [NSAttributedString.Key: Any]? = nil) {}; public func draw(at: CGPoint, withAttributes: [NSAttributedString.Key: Any]? = nil) {}
    public func boundingRect(with s: CGSize, options o: NSStringDrawingOptions = [], attributes: [NSAttributedString.Key: Any]? = nil, context: NSStringDrawingContext?) -> CGRect { AppleOnly.touch("text measuring"); return .zero }
}
open class NSTextContainer: NSObject { public init(size: CGSize) {}; open var lineFragmentPadding: CGFloat = 5, maximumNumberOfLines = 0, lineBreakMode = NSLineBreakMode.byWordWrapping, size = CGSize.zero }
open class NSTextRangeStandIn: NSObject {}
open class NSTextLayoutManager: NSObject { open var documentRange: NSTextRangeStandIn { .init() }; open func ensureLayout(for: NSTextRangeStandIn) {} }
open class NSLayoutManager: NSObject { open func drawBackground(forGlyphRange: NSRange, at: CGPoint) {}; open func drawGlyphs(forGlyphRange: NSRange, at: CGPoint) {}; open func lineFragmentRect(forGlyphAt: Int, effectiveRange: UnsafeMutablePointer<NSRange>?) -> CGRect { AppleOnly.touch("NSLayoutManager"); return .zero }; open func location(forGlyphAt: Int) -> CGPoint { .zero }; open func addTextContainer(_ c: NSTextContainer) {}; open func glyphRange(for: NSTextContainer) -> NSRange { AppleOnly.touch("NSLayoutManager"); return NSRange() }; open func ensureLayout(for: NSTextContainer) {}; open func usedRect(for: NSTextContainer) -> CGRect { AppleOnly.touch("NSLayoutManager"); return .zero }; open var numberOfGlyphs: Int { 0 }
    open func lineFragmentUsedRect(forGlyphAt: Int, effectiveRange: UnsafeMutablePointer<NSRange>?) -> CGRect { .zero }; open func enumerateLineFragments(forGlyphRange: NSRange, using: (CGRect, CGRect, NSTextContainer, NSRange, UnsafeMutablePointer<Bool>) -> Void) { AppleOnly.touch("NSLayoutManager") } }
open class NSTextStorage: NSMutableAttributedString, @unchecked Sendable { open func addLayoutManager(_ m: NSLayoutManager) {} }
public let noErr: Int32 = 0
open class UITextChecker: NSObject { public static var availableLanguages: [String] { [] }; open func rangeOfMisspelledWord(in: String, range: NSRange, startingAt: Int, wrap: Bool, language: String) -> NSRange { AppleOnly.touch("UITextChecker"); return NSRange(location: NSNotFound, length: 0) }; open func guesses(forWordRange: NSRange, in: String, language: String) -> [String]? { AppleOnly.touch("UITextChecker"); return nil } }

// MARK: Views and controllers
public struct UIEdgeInsets: Equatable, Sendable { public var top, left, bottom, right: CGFloat; public init(top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) { self.top = top; self.left = left; self.bottom = bottom; self.right = right }; public init() { self.init(top: 0, left: 0, bottom: 0, right: 0) }; public static let zero = Self() }
extension CGRect { public func inset(by i: UIEdgeInsets) -> CGRect { CGRect(x: minX + i.left, y: minY + i.top, width: width - i.left - i.right, height: height - i.top - i.bottom) } }
public struct NSDirectionalEdgeInsets: Equatable, Sendable { public var top, leading, bottom, trailing: CGFloat; public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) { self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing } }
open class UITouch: NSObject { @MainActor open func location(in: UIView?) -> CGPoint { .zero } }
open class UIEvent: NSObject {}
open class NSLayoutConstraint: NSObject { @MainActor open var isActive = false; @MainActor open var constant: CGFloat = 0; @MainActor public static func activate(_ c: [NSLayoutConstraint]) {} }
@MainActor open class NSLayoutAnchorStandIn: NSObject { public func constraint(equalTo: NSLayoutAnchorStandIn, constant: CGFloat = 0) -> NSLayoutConstraint { .init() }; public func constraint(equalToConstant: CGFloat) -> NSLayoutConstraint { .init() }; public func constraint(lessThanOrEqualTo: NSLayoutAnchorStandIn, constant: CGFloat = 0) -> NSLayoutConstraint { .init() }; public func constraint(greaterThanOrEqualToConstant: CGFloat) -> NSLayoutConstraint { .init() } }
public struct UILayoutPriority: Sendable { public static let required = Self(), defaultHigh = Self(), defaultLow = Self(), fittingSizeLevel = Self() }
public protocol UITraitEnvironment {}
@MainActor open class UIView: UIResponder, UICoordinateSpace {
    public static let noIntrinsicMetric: CGFloat = -1
    public enum ContentMode: Int, Sendable { case scaleToFill, scaleAspectFit, scaleAspectFill, redraw, center, top, bottom, left, right }
    public struct AutoresizingMask: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let flexibleWidth = Self(rawValue: 2), flexibleHeight = Self(rawValue: 16) }
    public struct AnimationOptions: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let curveEaseInOut = Self([]), allowUserInteraction = Self(rawValue: 2), curveEaseOut = Self(rawValue: 4), beginFromCurrentState = Self(rawValue: 8), curveLinear = Self(rawValue: 16) }
    public enum TintAdjustmentMode: Int, Sendable { case automatic, normal, dimmed }
    public init(frame: CGRect) { self.frame = frame; super.init() }
    public convenience override init() { self.init(frame: .zero) }
    public required init?(coder: NSCoder) { frame = .zero; super.init() }
    open class var layerClass: AnyClass { CALayer.self }
    public let layer = CALayer()
    open var frame: CGRect
    open var bounds: CGRect { get { CGRect(origin: .zero, size: frame.size) } set { frame.size = newValue.size } }
    open var center = CGPoint.zero, transform = CGAffineTransform.identity, alpha: CGFloat = 1, isHidden = false, isOpaque = false, clipsToBounds = false, tag = 0, isUserInteractionEnabled = true, isMultipleTouchEnabled = false, isExclusiveTouch = false
    open var backgroundColor: UIColor?, tintColor: UIColor! = .systemBlue, contentMode = ContentMode.scaleToFill, autoresizingMask = AutoresizingMask([]), translatesAutoresizingMaskIntoConstraints = true, tintAdjustmentMode = TintAdjustmentMode.automatic, overrideUserInterfaceStyle = UIUserInterfaceStyle.unspecified, mask: UIView?, contentScaleFactor: CGFloat = 3, semanticContentAttributeStandIn = 0
    open var maximumContentSizeCategory: UIContentSizeCategory?, minimumContentSizeCategory: UIContentSizeCategory?
    open var layoutMargins = UIEdgeInsets.zero
    open private(set) var subviews: [UIView] = []
    open private(set) weak var superview: UIView?
    open var window: UIWindow? { (self as? UIWindow) ?? superview?.window }
    open var gestureRecognizers: [UIGestureRecognizer]?
    open var traitCollection: UITraitCollection { .current }
    open var traitOverrides: any UIMutableTraits { get { Traits() } set {} }
    open var safeAreaInsets: UIEdgeInsets { AppleOnly.touch("UIView layout"); return .zero }
    open var safeAreaLayoutGuide: UIView { self }
    open var intrinsicContentSize: CGSize { AppleOnly.touch("UIView layout"); return .zero }
    open var topAnchor: NSLayoutAnchorStandIn { .init() }; open var bottomAnchor: NSLayoutAnchorStandIn { .init() }; open var leadingAnchor: NSLayoutAnchorStandIn { .init() }; open var trailingAnchor: NSLayoutAnchorStandIn { .init() }; open var leftAnchor: NSLayoutAnchorStandIn { .init() }; open var rightAnchor: NSLayoutAnchorStandIn { .init() }; open var widthAnchor: NSLayoutAnchorStandIn { .init() }; open var heightAnchor: NSLayoutAnchorStandIn { .init() }; open var centerXAnchor: NSLayoutAnchorStandIn { .init() }; open var centerYAnchor: NSLayoutAnchorStandIn { .init() }
    open func addSubview(_ v: UIView) { v.removeFromSuperview(); subviews.append(v); v.superview = self; v.didMoveToSuperview(); v.didMoveToWindow() }
    open func insertSubview(_ v: UIView, at: Int) { addSubview(v) }
    open func bringSubviewToFront(_ v: UIView) {}; open func sendSubviewToBack(_ v: UIView) {}
    open func removeFromSuperview() { superview?.subviews.removeAll { $0 === self }; superview = nil }
    open func isDescendant(of v: UIView) -> Bool { self === v || (superview?.isDescendant(of: v) ?? false) }
    open func viewWithTag(_ t: Int) -> UIView? { tag == t ? self : subviews.lazy.compactMap { $0.viewWithTag(t) }.first }
    open func didMoveToWindow() {}; open func willMove(toWindow: UIWindow?) {}; open func didMoveToSuperview() {}; open func willMove(toSuperview: UIView?) {}
    open func layoutSubviews() {}; open func setNeedsLayout() {}; open func setNeedsDisplay() {}; open func setNeedsUpdateConstraints() {}; open func updateConstraints() {}; open func invalidateIntrinsicContentSize() {}; open func draw(_ r: CGRect) {}; open func safeAreaInsetsDidChange() {}; open func tintColorDidChange() {}; open func traitCollectionDidChange(_ t: UITraitCollection?) {}
    open func layoutIfNeeded() { AppleOnly.touch("UIView layout") }
    open func sizeThatFits(_ s: CGSize) -> CGSize { AppleOnly.touch("UIView layout"); return .zero }
    open func sizeToFit() { AppleOnly.touch("UIView layout") }
    open func systemLayoutSizeFitting(_ s: CGSize) -> CGSize { AppleOnly.touch("UIView layout"); return .zero }
    open func hitTest(_ p: CGPoint, with: UIEvent?) -> UIView? { AppleOnly.touch("UIView hit test"); return nil }
    open func point(inside p: CGPoint, with: UIEvent?) -> Bool { bounds.contains(p) }
    open func convert(_ r: CGRect, to: UICoordinateSpace?) -> CGRect { AppleOnly.touch("UIView layout"); return r }; open func convert(_ r: CGRect, from: UICoordinateSpace?) -> CGRect { AppleOnly.touch("UIView layout"); return r }; open func convert(_ r: CGPoint, to: UICoordinateSpace?) -> CGPoint { AppleOnly.touch("UIView layout"); return r }; open func convert(_ r: CGPoint, from: UICoordinateSpace?) -> CGPoint { AppleOnly.touch("UIView layout"); return r }
    open func addGestureRecognizer(_ g: UIGestureRecognizer) { gestureRecognizers = (gestureRecognizers ?? []) + [g] }; open func removeGestureRecognizer(_ g: UIGestureRecognizer) {}
    open func drawHierarchy(in: CGRect, afterScreenUpdates: Bool) -> Bool { AppleOnly.touch("UIView drawing"); return false }
    open func snapshotView(afterScreenUpdates: Bool) -> UIView? { AppleOnly.touch("UIView drawing"); return nil }
    open func endEditing(_ f: Bool) -> Bool { true }
    open func setContentHuggingPriority(_ p: UILayoutPriority, for: Axis) {}; open func setContentCompressionResistancePriority(_ p: UILayoutPriority, for: Axis) {}
    @discardableResult public func registerForTraitChanges<T>(_ t: [UITrait], handler: @escaping @MainActor (T, UITraitCollection) -> Void) -> AnyObject { NSObject() }
    public static func animate(withDuration: TimeInterval, animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) { animations(); completion?(true) }
    public static func animate(withDuration: TimeInterval, delay: TimeInterval, options: AnimationOptions = [], animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) { animations(); completion?(true) }
    public static func performWithoutAnimation(_ a: () -> Void) { a() }
    public static func setAnimationsEnabled(_ b: Bool) {}; public static var areAnimationsEnabled: Bool { true }
}
@MainActor open class UIWindow: UIView { public static let didBecomeKeyNotification = Notification.Name("UIWindowDidBecomeKeyNotification"); public struct Level: Hashable, Sendable { public static let normal = Self(), alert = Self(), statusBar = Self(); public static func + (a: Self, b: CGFloat) -> Self { a } }
    public init(windowScene: UIWindowScene) { super.init(frame: .zero) }; public override init(frame: CGRect) { super.init(frame: frame) }; public required init?(coder: NSCoder) { super.init(coder: coder) }
    open var rootViewController: UIViewController? { didSet { AppleOnly.touch("UIWindow") } }; open var windowScene: UIWindowScene?; open var isKeyWindow: Bool { false }; open var windowLevel = Level.normal; open func makeKeyAndVisible() { AppleOnly.touch("UIWindow") }; open func makeKey() {}; open var screen: UIScreen { .main } }
@MainActor open class UIImageView: UIView { open var image: UIImage?; public init(image: UIImage?) { self.image = image; super.init(frame: .zero) }; public override init(frame: CGRect) { super.init(frame: frame) }; public required init?(coder: NSCoder) { super.init(coder: coder) }; open var animationImages: [UIImage]?, animationDuration = 0.0, animationRepeatCount = 0, preferredSymbolConfiguration: UIImage.SymbolConfiguration?; open func startAnimating() {}; open func stopAnimating() {}; open var isAnimating: Bool { false } }
@MainActor open class UILabel: UIView { open var text: String?, attributedText: NSAttributedString?, font: UIFont! = .systemFont(ofSize: 17), textColor: UIColor! = .label, textAlignment = NSTextAlignment.natural, numberOfLines = 1, lineBreakMode = NSLineBreakMode.byTruncatingTail, adjustsFontForContentSizeCategory = false, adjustsFontSizeToFitWidth = false, minimumScaleFactor: CGFloat = 0 }
public struct UIControlEventsStandIn {}
@MainActor open class UIAction: NSObject { public init(title: String = "", image: UIImage? = nil, handler: @escaping (UIAction) -> Void) {} }
@MainActor open class UIControl: UIView { public struct State: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let normal = Self([]), highlighted = Self(rawValue: 1), disabled = Self(rawValue: 2), selected = Self(rawValue: 4) }
    public struct Event: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let touchDown = Self(rawValue: 1), touchUpInside = Self(rawValue: 64), touchUpOutside = Self(rawValue: 128), touchCancel = Self(rawValue: 256), valueChanged = Self(rawValue: 4096), editingChanged = Self(rawValue: 131072), primaryActionTriggered = Self(rawValue: 8192) }
    open var isEnabled = true, isSelected = false, isHighlighted = false; open func addTarget(_ t: Any?, action: Selector, for: Event) {}; open func addAction(_ a: UIAction, for: Event) {}; open func sendActions(for: Event) { AppleOnly.touch("UIControl") }; open func removeTarget(_ t: Any?, action: Selector?, for: Event) {} }
@MainActor open class UIButton: UIControl { public enum ButtonType: Int, Sendable { case custom, system }; public convenience init(type: ButtonType) { self.init(frame: .zero) }; open func setTitle(_ t: String?, for: State) {}; open func setImage(_ i: UIImage?, for: State) {}; open var titleLabel: UILabel? { nil }; open var currentTitle: String? { nil } }
@MainActor open class UISwitch: UIControl { open var isOn = false }
@MainActor open class UISlider: UIControl { open func setMinimumTrackImage(_ i: UIImage?, for: State) {}; open func setMaximumTrackImage(_ i: UIImage?, for: State) {}; open var value: Float = 0, minimumValue: Float = 0, maximumValue: Float = 1, isContinuous = true, minimumTrackTintColor: UIColor?, maximumTrackTintColor: UIColor?; open func setValue(_ v: Float, animated: Bool) { value = v }; open func setThumbImage(_ i: UIImage?, for: State) {}; open func thumbImage(for: State) -> UIImage? { nil }; open var isTracking: Bool { false }
    open func beginTracking(_ t: UITouch, with: UIEvent?) -> Bool { true }; open func continueTracking(_ t: UITouch, with: UIEvent?) -> Bool { true }; open func endTracking(_ t: UITouch?, with: UIEvent?) {}; open func cancelTracking(with: UIEvent?) {}; open func trackRect(forBounds: CGRect) -> CGRect { .zero }; open func thumbRect(forBounds: CGRect, trackRect: CGRect, value: Float) -> CGRect { .zero } }
@MainActor public protocol UIScrollViewDelegate: NSObjectProtocol {}
@MainActor open class UIScrollView: UIView { public enum ContentInsetAdjustmentBehavior: Int, Sendable { case automatic, scrollableAxes, never, always }
    open var contentOffset = CGPoint.zero, contentSize = CGSize.zero, contentInset = UIEdgeInsets.zero, minimumZoomScale: CGFloat = 1, maximumZoomScale: CGFloat = 1, zoomScale: CGFloat = 1, isScrollEnabled = true, bounces = true, alwaysBounceVertical = false, showsVerticalScrollIndicator = true, showsHorizontalScrollIndicator = true, bouncesZoom = true, isPagingEnabled = false, scrollsToTop = true, contentInsetAdjustmentBehavior = ContentInsetAdjustmentBehavior.automatic, delaysContentTouches = true, decelerationRateStandIn = 0
    open weak var delegate: UIScrollViewDelegate?; open var adjustedContentInset: UIEdgeInsets { AppleOnly.touch("UIScrollView"); return .zero }; open var isTracking: Bool { false }; open var isDragging: Bool { false }; open var isDecelerating: Bool { false }; public let panGestureRecognizer = UIPanGestureRecognizer(), pinchGestureRecognizer: UIPinchGestureRecognizer? = nil
    open func setContentOffset(_ p: CGPoint, animated: Bool) { contentOffset = p }; open func setZoomScale(_ s: CGFloat, animated: Bool) { zoomScale = s }; open func zoom(to: CGRect, animated: Bool) {}; open func scrollRectToVisible(_ r: CGRect, animated: Bool) {} }
@MainActor open class UITextView: UIScrollView { public init(frame: CGRect, textContainer: NSTextContainer?) { super.init(frame: frame) }; public override convenience init(frame: CGRect) { self.init(frame: frame, textContainer: nil) }; public required init?(coder: NSCoder) { super.init(coder: coder) }; open var textLayoutManager: NSTextLayoutManager? { nil }; open func scrollRangeToVisible(_ r: NSRange) {}; open var text: String! = "", attributedText: NSAttributedString!, font: UIFont?, textColor: UIColor?, isEditable = true, isSelectable = true, selectedRange = NSRange(), textContainerInset = UIEdgeInsets.zero, adjustsFontForContentSizeCategory = false; public let textContainer = NSTextContainer(size: .zero), layoutManager = NSLayoutManager() }
@MainActor open class UITextField: UIControl { open var attributedPlaceholder: NSAttributedString?; open var text: String?, placeholder: String?, font: UIFont? }
open class UICollectionViewLayout: NSObject {}
@MainActor open class UICollectionViewCell: UIView { open var configurationState: UICellConfigurationState { .init() }; public let contentView = UIView() }
public struct UICellConfigurationState: Sendable { public var isSwiped = false, isSelected = false, isHighlighted = false, isEditing = false }
@MainActor open class UICollectionView: UIScrollView { open var visibleCells: [UICollectionViewCell] { AppleOnly.touch("UICollectionView"); return [] }; open var numberOfSections: Int { 0 }; open func numberOfItems(inSection: Int) -> Int { 0 }; open var indexPathsForVisibleItems: [IndexPath] { [] }; open func cellForItem(at: IndexPath) -> UICollectionViewCell? { nil } }
@MainActor open class UITableView: UIScrollView { open var visibleCells: [UIView] { [] } }
@MainActor open class UIStackView: UIView { open func addArrangedSubview(_ v: UIView) { addSubview(v) } }
@MainActor open class UINavigationBar: UIView {}
@MainActor open class UITabBar: UIView { open var items: [UITabBarItem]? }
@MainActor open class UITabBarItem: NSObject { open var title: String?, image: UIImage? }
public enum UIModalPresentationStyle: Int, Sendable { case automatic = -2, none, fullScreen, pageSheet, formSheet, currentContext, custom, overFullScreen, overCurrentContext, popover }
public enum UIModalTransitionStyle: Int, Sendable { case coverVertical, flipHorizontal, crossDissolve }
open class UINavigationItem: NSObject { @MainActor open var title: String? }
@MainActor open class UIViewController: UIResponder {
    public init(nibName: String?, bundle: Bundle?) { super.init() }; public convenience override init() { self.init(nibName: nil, bundle: nil) }; public required init?(coder: NSCoder) { super.init() }
    private var v: UIView?
    open var view: UIView! { get { if v == nil { loadView(); viewDidLoad() }; return v } set { v = newValue } }
    open var viewIfLoaded: UIView? { v }; open var isViewLoaded: Bool { v != nil }
    open func loadView() { v = UIView(frame: .zero) }; open func viewDidLoad() {}; open func viewWillAppear(_ a: Bool) {}; open func viewDidAppear(_ a: Bool) {}; open func viewWillDisappear(_ a: Bool) {}; open func viewDidDisappear(_ a: Bool) {}; open func viewDidLayoutSubviews() {}; open func viewWillLayoutSubviews() {}; open func viewSafeAreaInsetsDidChange() {}; open func didReceiveMemoryWarning() {}
    open func loadViewIfNeeded() { _ = view }; open func beginAppearanceTransition(_ a: Bool, animated: Bool) {}; open func endAppearanceTransition() {}
    open var navigationItem: UINavigationItem { .init() }; open var title: String?, preferredContentSize = CGSize.zero, modalPresentationStyle = UIModalPresentationStyle.automatic, modalTransitionStyle = UIModalTransitionStyle.coverVertical, isModalInPresentation = false, overrideUserInterfaceStyle = UIUserInterfaceStyle.unspecified, additionalSafeAreaInsets = UIEdgeInsets.zero, edgesForExtendedLayout = 15
    open private(set) var children: [UIViewController] = []; open private(set) weak var parent: UIViewController?
    open private(set) var presentedViewController: UIViewController?; open private(set) weak var presentingViewController: UIViewController?
    open var presentationController: UIPresentationController? { nil }; open var popoverPresentationController: UIPopoverPresentationController? { nil }; open var sheetPresentationController: UISheetPresentationController? { nil }; open var navigationController: UINavigationController? { parent as? UINavigationController }; open var tabBarController: UITabBarController? { nil }
    open var traitCollection: UITraitCollection { .current }; open var traitOverrides: any UIMutableTraits { get { Traits() } set {} }; open var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }; open var prefersStatusBarHidden: Bool { false }; open var isBeingDismissed: Bool { false }; open var isBeingPresented: Bool { false }
    open func addChild(_ c: UIViewController) { children.append(c); c.parent = self }; open func didMove(toParent: UIViewController?) {}; open func willMove(toParent: UIViewController?) {}; open func removeFromParent() { parent?.children.removeAll { $0 === self }; parent = nil }
    open func present(_ c: UIViewController, animated: Bool, completion: (() -> Void)? = nil) { AppleOnly.touch("presenting"); presentedViewController = c; c.presentingViewController = self; completion?() }; open func dismiss(animated: Bool, completion: (() -> Void)? = nil) { AppleOnly.touch("presenting"); presentedViewController = nil; completion?() }
    open func setNeedsUpdateOfSupportedInterfaceOrientations() {}; open func setOverrideTraitCollection(_ t: UITraitCollection?, forChild: UIViewController) {}
}
@MainActor open class UINavigationController: UIViewController { public init(rootViewController: UIViewController) { super.init(nibName: nil, bundle: nil); viewControllers = [rootViewController] }; public override init(nibName: String?, bundle: Bundle?) { super.init(nibName: nibName, bundle: bundle) }; public required init?(coder: NSCoder) { super.init(coder: coder) }; open var viewControllers: [UIViewController] = []; public let navigationBar = UINavigationBar(); open var topViewController: UIViewController? { viewControllers.last }; open var interactivePopGestureRecognizer: UIGestureRecognizer? { nil }; open func pushViewController(_ v: UIViewController, animated: Bool) { viewControllers.append(v) }; open func popViewController(animated: Bool) -> UIViewController? { viewControllers.popLast() } }
@MainActor public protocol UINavigationControllerDelegate: NSObjectProtocol {}
@MainActor open class UITabBarController: UIViewController { open var selectedIndex = 0, viewControllers: [UIViewController]?; public let tabBar = UITabBar() }
@MainActor open class UIPresentationController: NSObject { open weak var delegate: UIAdaptivePresentationControllerDelegate?; open var presentedViewController: UIViewController { .init() }; open var presentingViewController: UIViewController { .init() }; open var containerView: UIView? { nil } }
@MainActor public protocol UIAdaptivePresentationControllerDelegate: NSObjectProtocol {}
@MainActor open class UIPopoverPresentationController: UIPresentationController { open var sourceView: UIView?, sourceRect = CGRect.zero, permittedArrowDirections = UIPopoverArrowDirection.any, sourceItem: Any? }
public struct UIPopoverArrowDirection: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let any = Self(rawValue: 15), up = Self(rawValue: 1), down = Self(rawValue: 2) }
@MainActor open class UISheetPresentationController: UIPresentationController { public struct Detent { @MainActor public static func medium() -> Self { .init() }; @MainActor public static func large() -> Self { .init() } }; open var detents: [Detent] = [], prefersGrabberVisible = false }
public enum UIAlertActionStyleStandIn {}
@MainActor open class UIAlertAction: NSObject { public enum Style: Int, Sendable { case `default`, cancel, destructive }; public let title: String?; public init(title: String?, style: Style, handler: ((UIAlertAction) -> Void)? = nil) { self.title = title } }
@MainActor open class UIAlertController: UIViewController { public enum Style: Int, Sendable { case actionSheet, alert }; public convenience init(title: String?, message: String?, preferredStyle: Style) { self.init(nibName: nil, bundle: nil); self.message = message }; open var message: String?; open private(set) var actions: [UIAlertAction] = []; open func addAction(_ a: UIAlertAction) { actions.append(a) } }
@MainActor public protocol UIGestureRecognizerDelegate: NSObjectProtocol {}
@MainActor open class UIGestureRecognizer: NSObject { public enum State: Int, Sendable { case possible, began, changed, ended, cancelled, failed; public static let recognized = State.ended }; public init(target: Any?, action: Selector?) {}; public convenience override init() { self.init(target: nil, action: nil) }; open weak var delegate: UIGestureRecognizerDelegate?; open var state = State.possible, isEnabled = true, cancelsTouchesInView = true, delaysTouchesBegan = false, delaysTouchesEnded = true, name: String?; open weak var view: UIView?; open func location(in: UIView?) -> CGPoint { AppleOnly.touch("gestures"); return .zero }; open func require(toFail: UIGestureRecognizer) {}; open func addTarget(_ t: Any, action: Selector) {}; open var numberOfTouches: Int { 0 }; open func reset() {}
    open func touchesBegan(_ t: Set<UITouch>, with: UIEvent) {}; open func touchesMoved(_ t: Set<UITouch>, with: UIEvent) {}; open func touchesEnded(_ t: Set<UITouch>, with: UIEvent) {}; open func touchesCancelled(_ t: Set<UITouch>, with: UIEvent) {} }
@MainActor open class UITapGestureRecognizer: UIGestureRecognizer { open var numberOfTapsRequired = 1, numberOfTouchesRequired = 1 }
@MainActor open class UIPanGestureRecognizer: UIGestureRecognizer { open func translation(in: UIView?) -> CGPoint { .zero }; open func velocity(in: UIView?) -> CGPoint { .zero }; open var maximumNumberOfTouches = 1, minimumNumberOfTouches = 1 }
@MainActor open class UIScreenEdgePanGestureRecognizer: UIPanGestureRecognizer { open var edges = 0 }
@MainActor open class UIPinchGestureRecognizer: UIGestureRecognizer { open var scale: CGFloat = 1 }
@MainActor open class UILongPressGestureRecognizer: UIGestureRecognizer { open var minimumPressDuration = 0.5, allowableMovement: CGFloat = 10 }
@MainActor open class UIFeedbackGenerator: NSObject { open func prepare() {} }
@MainActor open class UINotificationFeedbackGenerator: UIFeedbackGenerator { public enum FeedbackType: Int, Sendable { case success, warning, error }; open func notificationOccurred(_ t: FeedbackType) {} }
@MainActor open class UIImpactFeedbackGenerator: UIFeedbackGenerator { public enum FeedbackStyle: Int, Sendable { case light, medium, heavy, soft, rigid }; public init(style: FeedbackStyle) {}; public override init() {}; open func impactOccurred() {}; open func impactOccurred(intensity: CGFloat) {} }
@MainActor open class UISelectionFeedbackGenerator: UIFeedbackGenerator { open func selectionChanged() {} }

// MARK: Sharing and pickers
open class UIActivity: NSObject { public struct ActivityType: RawRepresentable, Hashable, Sendable { public let rawValue: String; public init(rawValue: String) { self.rawValue = rawValue }; public init(_ s: String) { rawValue = s }; public static let copyToPasteboard = Self("com.apple.UIKit.activity.CopyToPasteboard"), message = Self("com.apple.UIKit.activity.Message"), mail = Self("com.apple.UIKit.activity.Mail"), airDrop = Self("com.apple.UIKit.activity.AirDrop"), saveToCameraRoll = Self("save"), print = Self("print"), assignToContact = Self("assign"), addToReadingList = Self("rl"), markupAsPDF = Self("markup"), openInIBooks = Self("ibooks"), postToFacebook = Self("fb"), postToTwitter = Self("tw") }
    public enum Category: Int, Sendable { case action, share }
    @MainActor open class var activityCategory: Category { .action }; @MainActor open var activityType: ActivityType? { nil }; @MainActor open var activityTitle: String? { nil }; @MainActor open var activityImage: UIImage? { nil }; @MainActor open func canPerform(withActivityItems: [Any]) -> Bool { false }; @MainActor open func prepare(withActivityItems: [Any]) {}; @MainActor open func perform() {}; @MainActor open func activityDidFinish(_ b: Bool) {}; @MainActor open var activityViewController: UIViewController? { nil } }
@MainActor public protocol UIActivityItemSource: NSObjectProtocol { func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any; func activityViewController(_ c: UIActivityViewController, itemForActivityType: UIActivity.ActivityType?) -> Any? }
open class UIActivityItemProvider: Operation, @unchecked Sendable { public let placeholderItem: Any?; public init(placeholderItem: Any) { self.placeholderItem = placeholderItem }; open var item: Any { placeholderItem! }; open var activityType: UIActivity.ActivityType? { nil } }
@MainActor open class UIActivityViewController: UIViewController { public init(activityItems: [Any], applicationActivities: [UIActivity]?) { super.init(nibName: nil, bundle: nil) }; public required init?(coder: NSCoder) { super.init(coder: coder) }; open var excludedActivityTypes: [UIActivity.ActivityType]?; public typealias CompletionWithItemsHandler = (UIActivity.ActivityType?, Bool, [Any]?, Error?) -> Void; open var completionWithItemsHandler: CompletionWithItemsHandler?, allowsProminentActivity = true }
@MainActor public protocol UIImagePickerControllerDelegate: NSObjectProtocol {}
@MainActor open class UIImagePickerController: UINavigationController { public enum SourceType: Int, Sendable { case photoLibrary, camera, savedPhotosAlbum }; public struct InfoKey: Hashable, Sendable { public static let originalImage = Self(), mediaMetadata = Self() }; public static func isSourceTypeAvailable(_ s: SourceType) -> Bool { false }; open var sourceType = SourceType.photoLibrary, mediaTypes: [String] = [], allowsEditing = false; open weak var delegate: (UIImagePickerControllerDelegate & UINavigationControllerDelegate)?; public enum CameraCaptureMode: Int, Sendable { case photo, video }; open var cameraCaptureMode = CameraCaptureMode.photo }
@MainActor public protocol UIDocumentPickerDelegate: NSObjectProtocol {}
@MainActor open class UIDocumentPickerViewController: UIViewController { public init(forOpeningContentTypes: [UTType], asCopy: Bool = false) { super.init(nibName: nil, bundle: nil) }; public init(forExporting: [URL], asCopy: Bool = false) { super.init(nibName: nil, bundle: nil) }; public required init?(coder: NSCoder) { super.init(coder: coder) }; open weak var delegate: UIDocumentPickerDelegate?; open var allowsMultipleSelection = false, directoryURL: URL?, shouldShowFileExtensions = false }
@MainActor public protocol UIDocumentInteractionControllerDelegate: NSObjectProtocol {}
@MainActor open class UIDocumentInteractionController: NSObject { public init(url: URL) {}; open weak var delegate: UIDocumentInteractionControllerDelegate?; open func presentOptionsMenu(from: CGRect, in: UIView, animated: Bool) -> Bool { false } }

extension UIImage: NSItemProviderWriting, NSItemProviderReading {}
// MARK: SwiftUI bridging
@MainActor @preconcurrency public struct UIViewRepresentableContext<R: UIViewRepresentable> { public let coordinator: R.Coordinator; public var transaction = Transaction(), environment = EnvironmentValues() }
@MainActor @preconcurrency public protocol UIViewRepresentable: View where Body == Never { associatedtype UIViewType: UIView; associatedtype Coordinator = Void; typealias Context = UIViewRepresentableContext<Self>; func makeUIView(context: Context) -> UIViewType; func updateUIView(_ v: UIViewType, context: Context); static func dismantleUIView(_ v: UIViewType, coordinator: Coordinator); func makeCoordinator() -> Coordinator; func sizeThatFits(_ p: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize? }
extension UIViewRepresentable { public var body: Never { fatalError() }; public static func dismantleUIView(_ v: UIViewType, coordinator: Coordinator) {}; public func sizeThatFits(_ p: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize? { nil } }
extension UIViewRepresentable where Coordinator == Void { public func makeCoordinator() {} }
@MainActor @preconcurrency public struct UIViewControllerRepresentableContext<R: UIViewControllerRepresentable> { public let coordinator: R.Coordinator; public var transaction = Transaction(), environment = EnvironmentValues() }
@MainActor @preconcurrency public protocol UIViewControllerRepresentable: View where Body == Never { associatedtype UIViewControllerType: UIViewController; associatedtype Coordinator = Void; typealias Context = UIViewControllerRepresentableContext<Self>; func makeUIViewController(context: Context) -> UIViewControllerType; func updateUIViewController(_ v: UIViewControllerType, context: Context); static func dismantleUIViewController(_ v: UIViewControllerType, coordinator: Coordinator); func makeCoordinator() -> Coordinator; func sizeThatFits(_ p: ProposedViewSize, uiViewController: UIViewControllerType, context: Context) -> CGSize? }
extension UIViewControllerRepresentable { public var body: Never { fatalError() }; public static func dismantleUIViewController(_ v: UIViewControllerType, coordinator: Coordinator) {}; public func sizeThatFits(_ p: ProposedViewSize, uiViewController: UIViewControllerType, context: Context) -> CGSize? { nil } }
extension UIViewControllerRepresentable where Coordinator == Void { public func makeCoordinator() {} }
@MainActor @preconcurrency public struct UIGestureRecognizerRepresentableContext<R: UIGestureRecognizerRepresentable> { public let coordinator: R.Coordinator; public struct Converter { public var localLocation: CGPoint { .zero }; public func location(in: some CoordinateSpaceProtocol) -> CGPoint { .zero }; public func localTranslation() -> CGPoint? { nil } ; public var localVelocity: CGPoint? { nil } }; public var converter: Converter { .init() } }
@MainActor @preconcurrency public protocol UIGestureRecognizerRepresentable: Gesture where Body == Never, Value == Never { associatedtype UIGestureRecognizerType: UIGestureRecognizer; associatedtype Coordinator = Void; typealias Context = UIGestureRecognizerRepresentableContext<Self>; typealias CoordinateSpaceConverter = Context.Converter; func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizerType; func updateUIGestureRecognizer(_ g: UIGestureRecognizerType, context: Context); func handleUIGestureRecognizerAction(_ g: UIGestureRecognizerType, context: Context); func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator }
extension UIGestureRecognizerRepresentable { public var body: Never { fatalError() }; public func updateUIGestureRecognizer(_ g: UIGestureRecognizerType, context: Context) {}; public func handleUIGestureRecognizerAction(_ g: UIGestureRecognizerType, context: Context) {} }
extension UIGestureRecognizerRepresentable where Coordinator == Void { public func makeCoordinator(converter: CoordinateSpaceConverter) {} }
public struct UIHostingControllerSizingOptions: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let intrinsicContentSize = Self(rawValue: 2), preferredContentSize = Self(rawValue: 1) }
@MainActor open class UIHostingController<C: View>: UIViewController { public init(rootView: C) { AppleOnly.touch("UIHostingController"); self.rootView = rootView; super.init(nibName: nil, bundle: nil) }; public required init?(coder: NSCoder) { return nil }; public var rootView: C; public var sizingOptions: UIHostingControllerSizingOptions = []; public var safeAreaRegions = SafeAreaRegions.all; public func sizeThatFits(in: CGSize) -> CGSize { AppleOnly.touch("UIHostingController"); return .zero } }
@MainActor public final class ImageRenderer<C: View>: ObservableObject { public var content: C; public var proposedSize = ProposedViewSize.unspecified, scale: CGFloat = 1, isOpaque = false; public init(content: C) { AppleOnly.touch("ImageRenderer"); self.content = content }; public var uiImage: UIImage? { nil }; public var cgImage: CGImage? { nil }; public func render(rasterizationScale: CGFloat = 1, renderer: (CGSize, (CGContext) -> Void) -> Void) {} }
public enum UIKeyboardType: Int, Sendable { case `default`, asciiCapable, numbersAndPunctuation, URL, numberPad, phonePad, namePhonePad, emailAddress, decimalPad, twitter, webSearch }
public struct UITextContentType: Hashable, Sendable { public static let name = Self(), organizationName = Self(), familyName = Self(), telephoneNumber = Self(), newPassword = Self(), URL = Self(), emailAddress = Self(), username = Self(), password = Self(), oneTimeCode = Self(), givenName = Self(), nickname = Self() }
extension View {
    nonisolated public func keyboardType(_ t: UIKeyboardType) -> some View { self }
    nonisolated public func textContentType(_ t: UITextContentType?) -> some View { self }
    nonisolated public func autocapitalization(_ t: Int) -> some View { self }
}
extension DynamicTypeSize { public init?(_ c: UIContentSizeCategory) { self = .large } }
public enum UIStandIn { }
public protocol UIGuidedAccessRestrictionDelegate {}
extension NSValue { public convenience init(cgPoint: CGPoint) { self.init(point: cgPoint) }; public var cgPointValue: CGPoint { pointValue }; public convenience init(cgRect: CGRect) { self.init(rect: cgRect) }; public var cgRectValue: CGRect { rectValue }; public convenience init(cgSize: CGSize) { self.init(size: cgSize) }; public var cgSizeValue: CGSize { sizeValue } }
extension NotificationCenter { /// Selectors need Objective-C, so the call never arrives and any test that relies on it says so.
    public func addObserver(_ o: AnyObject, selector: Selector, name: Notification.Name?, object: Any?) { AppleOnly.touch("selector observers") } }

/// The same reads on a plain NSObject.
extension NSObjectProtocol {
    @MainActor public var accessibilityLabel: String? { get { (self as! UIResponder).accessibilityLabel } set { (self as! UIResponder).accessibilityLabel = newValue } }
    @MainActor public var accessibilityValue: String? { get { (self as! UIResponder).accessibilityValue } set { (self as! UIResponder).accessibilityValue = newValue } }
    @MainActor public var accessibilityHint: String? { get { (self as! UIResponder).accessibilityHint } set { (self as! UIResponder).accessibilityHint = newValue } }
    @MainActor public var accessibilityTraits: UIAccessibilityTraits { get { (self as! UIResponder).accessibilityTraits } set { (self as! UIResponder).accessibilityTraits = newValue } }
    @MainActor public var isAccessibilityElement: Bool { get { (self as! UIResponder).isAccessibilityElement } set { (self as! UIResponder).isAccessibilityElement = newValue } }
    @MainActor public var accessibilityElementsHidden: Bool { get { (self as! UIResponder).accessibilityElementsHidden } set { (self as! UIResponder).accessibilityElementsHidden = newValue } }
    @MainActor public var accessibilityViewIsModal: Bool { get { (self as! UIResponder).accessibilityViewIsModal } set { (self as! UIResponder).accessibilityViewIsModal = newValue } }
    @MainActor public var accessibilityElements: [Any]? { get { (self as! UIResponder).accessibilityElements } set { (self as! UIResponder).accessibilityElements = newValue } }
    @MainActor public var accessibilityFrame: CGRect { get { (self as! UIResponder).accessibilityFrame } set { (self as! UIResponder).accessibilityFrame = newValue } }
    @MainActor public var accessibilityActivationPoint: CGPoint { get { (self as! UIResponder).accessibilityActivationPoint } set { (self as! UIResponder).accessibilityActivationPoint = newValue } }
    @MainActor public var accessibilityIdentifier: String? { get { (self as! UIResponder).accessibilityIdentifier } set { (self as! UIResponder).accessibilityIdentifier = newValue } }
    @MainActor public var accessibilityCustomActions: [UIAccessibilityCustomAction]? { get { (self as! UIResponder).accessibilityCustomActions } set { (self as! UIResponder).accessibilityCustomActions = newValue } }
    @MainActor public var accessibilityUserInputLabels: [String]! { get { (self as! UIResponder).accessibilityUserInputLabels } set { (self as! UIResponder).accessibilityUserInputLabels = newValue } }
    @MainActor public func accessibilityElementCount() -> Int { (self as! UIResponder).accessibilityElementCount() }
    @MainActor public func accessibilityElement(at i: Int) -> Any? { (self as! UIResponder).accessibilityElement(at: i) }
    @MainActor @discardableResult public func accessibilityActivate() -> Bool { (self as! UIResponder).accessibilityActivate() }
    @MainActor public func accessibilityIncrement() { (self as! UIResponder).accessibilityIncrement() }
    @MainActor public func accessibilityDecrement() { (self as! UIResponder).accessibilityDecrement() }
    public func responds(to s: Selector?) -> Bool { AppleOnly.touch("Objective-C selectors"); return false }
}
