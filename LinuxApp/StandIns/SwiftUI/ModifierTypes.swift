@_exported import UniformTypeIdentifiers
import AppleOnly
public struct EquatableView<C: Equatable & View>: PrimitiveView { nonisolated public init(content: C) {} }
public struct PlaceholderContentView<V>: PrimitiveView {}
public struct SafeAreaRegions: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let container = Self(rawValue: 1), keyboard = Self(rawValue: 2), all = Self(rawValue: 3) }
public struct ContainerBackgroundPlacement: Sendable { public static let widget = Self(), navigation = Self() }
public struct ContentShapeKinds: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let interaction = Self(rawValue: 1), dragPreview = Self(rawValue: 2), contextMenuPreview = Self(rawValue: 4), hoverEffect = Self(rawValue: 8), accessibility = Self(rawValue: 16) }
public protocol VisualEffect: Sendable {}
public struct EmptyVisualEffect: VisualEffect {}
public struct _VE: VisualEffect {}
extension VisualEffect {
    nonisolated public func offset(_ s: CGSize) -> some VisualEffect { _VE() }
    nonisolated public func offset(x: CGFloat = 0, y: CGFloat = 0) -> some VisualEffect { _VE() }
    nonisolated public func opacity(_ o: Double) -> some VisualEffect { _VE() }
    nonisolated public func scaleEffect(_ s: CGFloat, anchor: UnitPoint = .center) -> some VisualEffect { _VE() }
    nonisolated public func scaleEffect(x: CGFloat = 1, y: CGFloat = 1, anchor: UnitPoint = .center) -> some VisualEffect { _VE() }
    nonisolated public func blur(radius: CGFloat) -> some VisualEffect { _VE() }
}
public struct ButtonRepeatBehavior: Hashable, Sendable { public static let automatic = Self(), enabled = Self(), disabled = Self() }
public struct MenuOrder: Sendable { public static let automatic = Self(), fixed = Self(), priority = Self() }
public struct MenuActionDismissBehavior: Sendable { public static let automatic = Self(), enabled = Self(), disabled = Self() }
public struct SubmitLabel: Sendable { public static let done = Self(), go = Self(), send = Self(), join = Self(), search = Self(), next = Self(), `return` = Self(), `continue` = Self() }
public struct SubmitTriggers: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let text = Self(rawValue: 1), search = Self(rawValue: 2) }
public struct TextInputAutocapitalization: Sendable { public static var never: Self { .init() }; public static var words: Self { .init() }; public static var sentences: Self { .init() }; public static var characters: Self { .init() } }
public struct KeyEquivalent: Hashable, Sendable, ExpressibleByExtendedGraphemeClusterLiteral { public var character: Character; public init(_ c: Character) { character = c }; public init(extendedGraphemeClusterLiteral c: Character) { character = c }
    public static let space = Self(" "), escape = Self("\u{1B}"), `return` = Self("\r"), leftArrow = Self("←"), rightArrow = Self("→"), upArrow = Self("↑"), downArrow = Self("↓"), delete = Self("\u{8}"), tab = Self("\t") }
public struct EventModifiers: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let command = Self(rawValue: 1), shift = Self(rawValue: 2), option = Self(rawValue: 4), control = Self(rawValue: 8) }
public struct KeyboardShortcut: Hashable, Sendable { public static let defaultAction = Self(), cancelAction = Self(); public static func == (a: Self, b: Self) -> Bool { true }; public func hash(into h: inout Hasher) {} }
public struct KeyPress: Sendable { public enum Result: Sendable { case handled, ignored }; public let key: KeyEquivalent }
public struct ListSectionSpacing: Sendable { public static let `default` = Self(), compact = Self(); public static func custom(_ s: CGFloat) -> Self { .init() } }
public enum Prominence: Hashable, Sendable { case standard, increased }
public struct ScrollIndicatorVisibility: Sendable { public static var automatic: Self { .init() }; public static var visible: Self { .init() }; public static var hidden: Self { .init() }; public static var never: Self { .init() } }
public struct ScrollBounceBehavior: Sendable { public static var automatic: Self { .init() }; public static var always: Self { .init() }; public static var basedOnSize: Self { .init() } }
public struct ScrollDismissesKeyboardMode: Sendable { public static var automatic: Self { .init() }; public static var immediately: Self { .init() }; public static var interactively: Self { .init() }; public static var never: Self { .init() } }
public struct ScrollTarget: Hashable { public var rect: CGRect, anchor: UnitPoint?
    public static func == (a: Self, b: Self) -> Bool { a.rect == b.rect && a.anchor == b.anchor }
    public func hash(into h: inout Hasher) { h.combine(rect.origin.x); h.combine(rect.origin.y) }
    public init(rect: CGRect, anchor: UnitPoint? = nil) { self.rect = rect; self.anchor = anchor } }
@dynamicMemberLookup public struct ScrollTargetBehaviorContext {
    public var originalTarget: ScrollTarget, velocity: CGVector, contentSize: CGSize, containerSize: CGSize, axes: Axis.Set
    public subscript<T>(dynamicMember k: KeyPath<EnvironmentValues, T>) -> T { EnvironmentValues()[keyPath: k] }
}
@MainActor @preconcurrency public protocol ScrollTargetBehavior { typealias TargetContext = ScrollTargetBehaviorContext; func updateTarget(_ t: inout ScrollTarget, context: TargetContext) }
public struct ViewAlignedScrollTargetBehavior: ScrollTargetBehavior { nonisolated public init() {}; public func updateTarget(_ t: inout ScrollTarget, context: TargetContext) {} }
public struct PagingScrollTargetBehavior: ScrollTargetBehavior { nonisolated public init() {}; public func updateTarget(_ t: inout ScrollTarget, context: TargetContext) {} }
extension ScrollTargetBehavior where Self == ViewAlignedScrollTargetBehavior { nonisolated public static var viewAligned: Self { .init() } }
extension ScrollTargetBehavior where Self == PagingScrollTargetBehavior { nonisolated public static var paging: Self { .init() } }
public struct ScrollPosition: Equatable, Sendable { public init(idType: (some Hashable & Sendable).Type = Never.self) {}; public init(edge: Edge) {}
    public mutating func scrollTo(edge: Edge) {}; public mutating func scrollTo(id: some Hashable & Sendable, anchor: UnitPoint? = nil) {}; public mutating func scrollTo(y: CGFloat) {} }
public struct ScrollTransitionConfiguration: Sendable { public static let interactive = Self(), identity = Self(), animated = Self() }
public enum ScrollTransitionPhase: Hashable, Sendable { case topLeading, identity, bottomTrailing; public var isIdentity: Bool { self == .identity }; public var value: Double { 0 } }
public struct ScrollEdgeEffectStyle: Hashable, Sendable { public static var automatic: Self { .init() }; public static var soft: Self { .init() }; public static var hard: Self { .init() } }
public struct ScrollAnchorRole: Hashable, Sendable { public static let initialOffset = Self(), sizeChanges = Self(), alignment = Self() }
public struct ContentMarginPlacement: Sendable { public static let automatic = Self(), scrollContent = Self(), scrollIndicators = Self() }
public struct NavigationBarItem: Sendable { public enum TitleDisplayMode: Sendable { case automatic, inline, large } }
public struct ToolbarDefaultItemKind: Sendable { public static let title = Self(), sidebarToggle = Self() }
public struct TabBarMinimizeBehavior: Hashable, Sendable { public static let automatic = Self(), onScrollDown = Self(), onScrollUp = Self(), never = Self() }
public enum PopoverAttachmentAnchor { case rect(Source), point(UnitPoint); public struct Source { public static let bounds = Self(); public static func rect(_ r: CGRect) -> Self { .init() } } }
public struct PresentationDetent: Hashable, Sendable { let k: String; public static let medium = Self(k: "m"), large = Self(k: "l"); public static func height(_ h: CGFloat) -> Self { .init(k: "h\(h)") }; public static func fraction(_ h: CGFloat) -> Self { .init(k: "f\(h)") } }
public struct PresentationBackgroundInteraction: Sendable { public static let automatic = Self(), enabled = Self(), disabled = Self(); public static func enabled(upThrough: PresentationDetent) -> Self { .init() } }
public struct PresentationContentInteraction: Equatable, Sendable { public static let automatic = Self(), resizes = Self(), scrolls = Self() }
public struct PresentationAdaptation: Sendable { public static var automatic: Self { .init() }; public static var none: Self { .init() }; public static var popover: Self { .init() }; public static var sheet: Self { .init() }; public static var fullScreenCover: Self { .init() } }
public struct PresentationSizingStandIn: Sendable { public static let automatic = Self(), page = Self(), form = Self(), fitted = Self() }
public struct SearchFieldPlacement: Sendable { public static let automatic = Self(), toolbar = Self(), sidebar = Self(), navigationBarDrawer = Self()
    public enum NavigationBarDrawerDisplayMode: Sendable { case automatic, always }
    public static func navigationBarDrawer(displayMode: NavigationBarDrawerDisplayMode) -> Self { .init() } }
public struct MatchedGeometryProperties: OptionSet, Sendable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }; public static let position = Self(rawValue: 1), size = Self(rawValue: 2), frame = Self(rawValue: 3) }
public struct NavigationTransitionStandIn { public static func zoom(sourceID: some Hashable, in: Namespace.ID) -> Self { .init() }; public static var automatic: Self { .init() } }
public struct SensoryFeedback: Equatable, Sendable {
    public struct Weight: Equatable, Sendable { public static let light = Self(), medium = Self(), heavy = Self() }
    public struct Flexibility: Equatable, Sendable { public static let rigid = Self(), solid = Self(), soft = Self() }
    public static let success = Self(), warning = Self(), error = Self(), selection = Self(), increase = Self(), decrease = Self(), start = Self(), stop = Self(), alignment = Self(), levelChange = Self(), impact = Self()
    public static func impact(weight: Weight = .medium, intensity: Double = 1) -> Self { .init() }
    public static func impact(flexibility: Flexibility, intensity: Double = 1) -> Self { .init() } }
public struct Glass: Equatable, Sendable { public static let regular = Self(), clear = Self(), identity = Self(); public func tint(_ c: Color?) -> Self { self }; public func interactive(_ b: Bool = true) -> Self { self } }
public struct GlassEffectContainer<C: View>: PrimitiveView { nonisolated public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct HoverEffect: Sendable { public static let automatic = Self(), highlight = Self(), lift = Self() }
public struct AccessibilityChildBehavior: Hashable, Sendable { let n: Int; public static let ignore = Self(n: 0), contain = Self(n: 1), combine = Self(n: 2) }
public struct AccessibilityTraits: SetAlgebra, Sendable {
    var s: Set<Int>
    public typealias Element = AccessibilityTraits
    public init() { s = [] }
    init(_ n: Int) { s = [n] }
    public func contains(_ m: Self) -> Bool { m.s.isSubset(of: s) }
    public func union(_ o: Self) -> Self { var r = self; r.s.formUnion(o.s); return r }
    public func intersection(_ o: Self) -> Self { var r = self; r.s.formIntersection(o.s); return r }
    public func symmetricDifference(_ o: Self) -> Self { var r = self; r.s.formSymmetricDifference(o.s); return r }
    public mutating func insert(_ n: Self) -> (inserted: Bool, memberAfterInsert: Self) { let had = contains(n); s.formUnion(n.s); return (!had, n) }
    public mutating func remove(_ m: Self) -> Self? { s.subtract(m.s); return m }
    public mutating func update(with m: Self) -> Self? { s.formUnion(m.s); return m }
    public mutating func formUnion(_ o: Self) { s.formUnion(o.s) }
    public mutating func formIntersection(_ o: Self) { s.formIntersection(o.s) }
    public mutating func formSymmetricDifference(_ o: Self) { s.formSymmetricDifference(o.s) }
    public static let isButton = Self(1), isHeader = Self(2), isSelected = Self(3), isLink = Self(4), isSearchField = Self(5), isImage = Self(6), playsSound = Self(7), isKeyboardKey = Self(8)
    public static let isStaticText = Self(9), isSummaryElement = Self(10), updatesFrequently = Self(11), startsMediaSession = Self(12), allowsDirectInteraction = Self(13), causesPageTurn = Self(14), isModal = Self(15), isToggle = Self(16), isTabBar = Self(17)
}
public enum AccessibilityHeadingLevel: UInt, Sendable { case unspecified, h1, h2, h3, h4, h5, h6 }
public struct AccessibilityTextContentType: Sendable { public static let plain = Self(), narrative = Self(), messaging = Self() }
public struct AccessibilityActionKind: Equatable, Sendable { public static let `default` = Self(), escape = Self(), magicTap = Self(), delete = Self(), showMenu = Self(); public init(named: Text) {}; init() {} }
public enum AccessibilityAdjustmentDirection: Hashable, Sendable { case increment, decrement }
public enum AccessibilityNotification {
    public struct Announcement: Sendable { public init(_ s: String) {}; public init(_ s: AttributedString) {}; public func post() {} }
    public struct ScreenChanged: Sendable { public init() {}; public init(_ s: String?) {}; public func post() {} }
    public struct LayoutChanged: Sendable { public init() {}; public init(_ s: String?) {}; public func post() {} }
}

// AttributedString attributes the app sets.
public enum SwiftUIAttributes: AttributeScope {}
public struct _FontKey: AttributedStringKey { public typealias Value = Font; public static let name = "SwiftUI.Font" }
public struct _FgKey: AttributedStringKey { public typealias Value = Color; public static let name = "SwiftUI.ForegroundColor" }
public struct _BgKey: AttributedStringKey { public typealias Value = Color; public static let name = "SwiftUI.BackgroundColor" }
public struct _UlKey: AttributedStringKey { public typealias Value = Text.LineStyle; public static let name = "SwiftUI.UnderlineStyle" }
public struct _StKey: AttributedStringKey { public typealias Value = Text.LineStyle; public static let name = "SwiftUI.StrikethroughStyle" }
extension AttributeScopes {
    public struct SwiftUIAttributes: AttributeScope {
        public let font: _FontKey, foregroundColor: _FgKey, backgroundColor: _BgKey, underlineStyle: _UlKey, strikethroughStyle: _StKey
        public let foundation: FoundationAttributes
    }
    public var swiftUI: SwiftUIAttributes.Type { SwiftUIAttributes.self }
}
extension AttributeDynamicLookup {
    public subscript<T: AttributedStringKey>(dynamicMember k: KeyPath<AttributeScopes.SwiftUIAttributes, T>) -> T { self[T.self] }
}
