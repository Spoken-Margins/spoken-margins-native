// A stand-in for SwiftUI: the same names and types, so the app's own code compiles and its models run. No view is ever
// laid out or drawn. Signatures follow Apple's documentation; where this file and Apple disagree, Apple is right.
@_exported import Combine
@_exported import CoreGraphics
@_exported import Observation
@_exported import AppleFoundation
import AppleOnly

// MARK: View
@MainActor @preconcurrency public protocol View {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency var body: Self.Body { get }
}
extension Never: View { public var body: Never { fatalError() } }

/// A view SwiftUI draws itself.
public protocol PrimitiveView: View where Body == Never {}
extension PrimitiveView { public var body: Never { fatalError("A stand-in view has no body") } }

@resultBuilder public struct ViewBuilder {
    public static func buildExpression<C: View>(_ c: C) -> C { c }
    public static func buildBlock() -> EmptyView { EmptyView() }
    public static func buildBlock<C: View>(_ c: C) -> C { c }
    @_disfavoredOverload
    public static func buildBlock<each C: View>(_ c: repeat each C) -> TupleView<(repeat each C)> { TupleView((repeat each c)) }
    public static func buildIf<C: View>(_ c: C?) -> C? { c }
    public static func buildEither<T: View, F: View>(first: T) -> _ConditionalContent<T, F> { .init(isTrue: true) }
    public static func buildEither<T: View, F: View>(second: F) -> _ConditionalContent<T, F> { .init(isTrue: false) }
    public static func buildLimitedAvailability<C: View>(_ c: C) -> AnyView { AnyView(c) }
}
public struct EmptyView: PrimitiveView, Sendable { nonisolated public init() {} }
public struct TupleView<T>: PrimitiveView { public var value: T; nonisolated public init(_ v: T) { value = v } }
public struct _ConditionalContent<T, F> { let isTrue: Bool }
extension _ConditionalContent: View where T: View, F: View { public var body: Never { fatalError() } }
extension Optional: View where Wrapped: View { public var body: Never { fatalError() } }
public struct AnyView: PrimitiveView {
    nonisolated public init<V: View>(_ v: V) {}
    nonisolated public init<V: View>(erasing v: V) {}
}
public struct Group<Content> { nonisolated init(standIn: Void) {} }
extension Group: View where Content: View {
    public var body: Never { fatalError() }
    nonisolated public init(@ViewBuilder content: () -> Content) { self.init(standIn: ()) }
}
extension Group: ToolbarContent where Content: ToolbarContent {
    @_implements(ToolbarContent, body) public var _toolbarBody: Never { fatalError() }
    @_implements(ToolbarContent, Body) public typealias _ToolbarBody = Never
    nonisolated public init(@ToolbarContentBuilder content: () -> Content) { self.init(standIn: ()) }
}

// MARK: ViewModifier
@MainActor @preconcurrency public protocol ViewModifier {
    associatedtype Body: View
    typealias Content = _ViewModifier_Content<Self>
    @ViewBuilder @MainActor @preconcurrency func body(content: Content) -> Body
}
extension ViewModifier {
    nonisolated public func concat<T>(_ m: T) -> ModifiedContent<Self, T> { ModifiedContent(content: self, modifier: m) }
}
public struct _ViewModifier_Content<M>: PrimitiveView { nonisolated init() {} }
public struct ModifiedContent<Content, Modifier> {
    public var content: Content, modifier: Modifier
    nonisolated public init(content: Content, modifier: Modifier) { self.content = content; self.modifier = modifier }
}
extension ModifiedContent: View where Content: View, Modifier: ViewModifier { public var body: Never { fatalError() } }
extension ModifiedContent: ViewModifier where Content: ViewModifier, Modifier: ViewModifier {
    public func body(content: _ViewModifier_Content<Self>) -> Never { fatalError() }
}
public struct EmptyModifier: ViewModifier {
    nonisolated public init() {}
    public static let identity = EmptyModifier()
    public func body(content: Content) -> some View { content }
}
extension View {
    nonisolated public func modifier<T>(_ m: T) -> ModifiedContent<Self, T> { ModifiedContent(content: self, modifier: m) }
}

// MARK: Scenes
@MainActor @preconcurrency public protocol App {
    associatedtype Body: Scene
    @SceneBuilder @MainActor @preconcurrency var body: Body { get }
    @MainActor @preconcurrency init()
}
extension App { public static func main() { AppleOnly.touch("App.main") } }
@MainActor @preconcurrency public protocol Scene {
    associatedtype Body: Scene
    @SceneBuilder @MainActor @preconcurrency var body: Body { get }
}
extension Never: Scene {}
@resultBuilder public struct SceneBuilder { public static func buildBlock<C: Scene>(_ c: C) -> C { c } }
public struct WindowGroup<Content: View>: Scene {
    nonisolated public init(@ViewBuilder content: () -> Content) {}
    public var body: Never { fatalError() }
}
extension Scene {
    nonisolated public func onChange<V: Equatable>(of: V, initial: Bool = false, _ action: @escaping (V, V) -> Void) -> some Scene { self }
    nonisolated public func onChange<V: Equatable>(of: V, initial: Bool = false, _ action: @escaping () -> Void) -> some Scene { self }
    nonisolated public func backgroundTask<D, R>(_ t: BackgroundTask<D, R>, action: @escaping @Sendable (D) async -> R) -> some Scene { self }
}
public struct BackgroundTask<Request, Response>: Sendable {
    public static func appRefresh(_ id: String) -> BackgroundTask<Void, Void> where Request == Void, Response == Void { .init() }
    public static func urlSession(_ id: String) -> BackgroundTask<Void, Void> where Request == Void, Response == Void { .init() }
}
public enum ScenePhase: Comparable, Hashable, Sendable { case background, inactive, active }

// MARK: State
public protocol DynamicProperty { mutating func update() }
extension DynamicProperty { public mutating func update() {} }

final class Box<V>: @unchecked Sendable { var value: V; init(_ v: V) { value = v } }

@propertyWrapper public struct State<Value>: DynamicProperty {
    let box: Box<Value>
    public init(wrappedValue: Value) { box = Box(wrappedValue) }
    public init(initialValue: Value) { box = Box(initialValue) }
    public var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    public var projectedValue: Binding<Value> { let b = box; return Binding(get: { b.value }, set: { b.value = $0 }) }
}
extension State: Sendable where Value: Sendable {}
extension State where Value: ExpressibleByNilLiteral { public init() { self.init(wrappedValue: nil) } }

@propertyWrapper @dynamicMemberLookup public struct Binding<Value>: DynamicProperty {
    let get: () -> Value, set: (Value, Transaction) -> Void
    public var transaction = Transaction()
    @preconcurrency public init(get: @escaping @isolated(any) @Sendable () -> Value, set: @escaping @isolated(any) @Sendable (Value) -> Void) {
        let g = unsafeBitCast(get, to: (@Sendable () -> Value).self), s = unsafeBitCast(set, to: (@Sendable (Value) -> Void).self)
        self.get = g; self.set = { v, _ in s(v) }
    }
    @preconcurrency public init(get: @escaping @isolated(any) @Sendable () -> Value, set: @escaping @isolated(any) @Sendable (Value, Transaction) -> Void) {
        let g = unsafeBitCast(get, to: (@Sendable () -> Value).self), s = unsafeBitCast(set, to: (@Sendable (Value, Transaction) -> Void).self)
        self.get = g; self.set = s
    }
    public init(projectedValue: Binding<Value>) { self = projectedValue }
    public static func constant(_ v: Value) -> Binding<Value> { Binding(get: { v }, set: { _ in }) }
    public var wrappedValue: Value { get { get() } nonmutating set { set(newValue, transaction) } }
    public var projectedValue: Binding<Value> { self }
    public subscript<S>(dynamicMember k: WritableKeyPath<Value, S>) -> Binding<S> {
        let base = self
        return Binding<S>(get: { base.wrappedValue[keyPath: k] }, set: { base.wrappedValue[keyPath: k] = $0 })
    }
    public init<V>(_ base: Binding<V>) where Value == V? { self.init(get: { base.wrappedValue }, set: { if let v = $0 { base.wrappedValue = v } }) }
    public init?(_ base: Binding<Value?>) {
        guard let first = base.wrappedValue else { return nil }
        self.init(get: { base.wrappedValue ?? first }, set: { base.wrappedValue = $0 })
    }
    public func animation(_ a: Animation? = .default) -> Binding<Value> { self }
    public func transaction(_ t: Transaction) -> Binding<Value> { self }
}
extension Binding: @unchecked Sendable where Value: Sendable {}
extension Binding: Identifiable where Value: Identifiable { public var id: Value.ID { wrappedValue.id } }
extension Binding: Sequence where Value: MutableCollection {
    public typealias Element = Binding<Value.Element>
    public typealias Iterator = IndexingIterator<Binding<Value>>
    public func makeIterator() -> IndexingIterator<Self> { .init(_elements: self) } }
extension Binding: Collection where Value: MutableCollection {
    public typealias Index = Value.Index
    public typealias SubSequence = Slice<Binding<Value>>
    public typealias Indices = DefaultIndices<Binding<Value>>
    public var startIndex: Index { wrappedValue.startIndex }
    public var endIndex: Index { wrappedValue.endIndex }
    public func index(after i: Index) -> Index { wrappedValue.index(after: i) }
    public subscript(i: Index) -> Binding<Value.Element> {
        let base = self
        return Binding<Value.Element>(get: { base.wrappedValue[i] }, set: { base.wrappedValue[i] = $0 })
    }
}
extension Binding: BidirectionalCollection where Value: MutableCollection & BidirectionalCollection {
    public func index(before i: Index) -> Index { wrappedValue.index(before: i) }
}
extension Binding: RandomAccessCollection where Value: MutableCollection & RandomAccessCollection {}

@dynamicMemberLookup @MainActor @preconcurrency public struct _ObservedWrapper<O: ObservableObject> {
    let object: O
    public subscript<S>(dynamicMember k: ReferenceWritableKeyPath<O, S>) -> Binding<S> {
        let o = object
        return Binding<S>(get: { o[keyPath: k] }, set: { o[keyPath: k] = $0 })
    }
}
@MainActor @preconcurrency @propertyWrapper public struct ObservedObject<O: ObservableObject>: DynamicProperty {
    public typealias Wrapper = _ObservedWrapper<O>
    public var wrappedValue: O
    public init(wrappedValue: O) { self.wrappedValue = wrappedValue }
    public init(initialValue: O) { self.wrappedValue = initialValue }
    public var projectedValue: _ObservedWrapper<O> { .init(object: wrappedValue) }
    nonisolated public mutating func update() {}
}
@MainActor @preconcurrency @propertyWrapper public struct StateObject<O: ObservableObject>: DynamicProperty {
    final class Lazy { let make: () -> O; lazy var value = make(); init(_ m: @escaping () -> O) { make = m } }
    let lazy: Lazy
    nonisolated public init(wrappedValue: @autoclosure @escaping () -> O) { lazy = Lazy(wrappedValue) }
    public var wrappedValue: O { lazy.value }
    public var projectedValue: _ObservedWrapper<O> { .init(object: wrappedValue) }
    nonisolated public mutating func update() {}
}
@MainActor @preconcurrency @propertyWrapper public struct EnvironmentObject<O: ObservableObject>: DynamicProperty {
    public typealias Wrapper = _ObservedWrapper<O>
    nonisolated public init() {}
    public var wrappedValue: O { fatalError("No @EnvironmentObject outside a mounted view") }
    public var projectedValue: _ObservedWrapper<O> { .init(object: wrappedValue) }
    nonisolated public mutating func update() {}
}
@dynamicMemberLookup @propertyWrapper public struct Bindable<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) where Value: AnyObject & Observable { self.wrappedValue = wrappedValue }
    public var projectedValue: Bindable<Value> { self }
}
extension Bindable where Value: AnyObject & Observable {
    public init(_ v: Value) { self.wrappedValue = v }
    public subscript<S>(dynamicMember k: ReferenceWritableKeyPath<Value, S>) -> Binding<S> {
        let o = wrappedValue
        return Binding<S>(get: { o[keyPath: k] }, set: { o[keyPath: k] = $0 })
    }
}

// Backed by the real UserDefaults.
@propertyWrapper public struct AppStorage<Value>: DynamicProperty {
    let read: () -> Value, write: (Value) -> Void
    public var wrappedValue: Value { get { read() } nonmutating set { write(newValue) } }
    public var projectedValue: Binding<Value> { Binding(get: read, set: write) }
}
extension AppStorage: @unchecked Sendable where Value: Sendable {}
public protocol _DefaultsScalar {}
extension Bool: _DefaultsScalar {}; extension Int: _DefaultsScalar {}; extension Double: _DefaultsScalar {}
extension String: _DefaultsScalar {}; extension URL: _DefaultsScalar {}; extension Data: _DefaultsScalar {}
extension AppStorage where Value: _DefaultsScalar {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        nonisolated(unsafe) let d = store ?? .standard
        read = { d.object(forKey: key) as? Value ?? wrappedValue }
        write = { d.set($0, forKey: key) }
    }
}
extension AppStorage where Value: RawRepresentable, Value.RawValue: _DefaultsScalar {
    public init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) {
        nonisolated(unsafe) let d = store ?? .standard
        read = { (d.object(forKey: key) as? Value.RawValue).flatMap(Value.init(rawValue:)) ?? wrappedValue }
        write = { d.set($0.rawValue, forKey: key) }
    }
}
extension AppStorage where Value: ExpressibleByNilLiteral {
    public init<W: _DefaultsScalar>(_ key: String, store: UserDefaults? = nil) where Value == W? {
        nonisolated(unsafe) let d = store ?? .standard
        read = { d.object(forKey: key) as? W }
        write = { if let v = $0 { d.set(v, forKey: key) } else { d.removeObject(forKey: key) } }
    }
}
@propertyWrapper public struct SceneStorage<Value>: DynamicProperty {
    let box: Box<Value>
    public init(wrappedValue: Value, _ key: String) { box = Box(wrappedValue) }
    public init<W>(_ key: String) where Value == W? { box = Box(nil) }
    public var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    public var projectedValue: Binding<Value> { let b = box; return Binding(get: { b.value }, set: { b.value = $0 }) }
}
@propertyWrapper public struct FocusState<Value: Hashable>: DynamicProperty {
    public typealias Binding = _FocusBinding<Value>
    let box: Box<Value>
    public init() where Value == Bool { box = Box(false) }
    public init<T: Hashable>() where Value == T? { box = Box(nil) }
    public var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    public var projectedValue: _FocusBinding<Value> { .init(box: box) }
}
@propertyWrapper public struct _FocusBinding<Value: Hashable> {
    let box: Box<Value>
    public var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    public var projectedValue: Self { self }
}
@propertyWrapper public struct AccessibilityFocusState<Value: Hashable>: DynamicProperty {
    public typealias Binding = _FocusBinding<Value>
    let box: Box<Value>
    public init() where Value == Bool { box = Box(false) }
    public init<T: Hashable>() where Value == T? { box = Box(nil) }
    public init(for: AccessibilityTechnologies) where Value == Bool { box = Box(false) }
    public init<T: Hashable>(for: AccessibilityTechnologies) where Value == T? { box = Box(nil) }
    public var wrappedValue: Value { get { box.value } nonmutating set { box.value = newValue } }
    public var projectedValue: _FocusBinding<Value> { .init(box: box) }
}
public struct AccessibilityTechnologies: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let voiceOver = Self(rawValue: 1), switchControl = Self(rawValue: 2)
}
@propertyWrapper public struct GestureState<Value>: DynamicProperty {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public var projectedValue: GestureState<Value> { self }
}
@propertyWrapper public struct ScaledMetric<Value: BinaryFloatingPoint>: DynamicProperty {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(wrappedValue: Value, relativeTo: Font.TextStyle) { self.wrappedValue = wrappedValue }
}
extension ScaledMetric: Sendable where Value: Sendable {}
@propertyWrapper public struct Namespace: DynamicProperty, Sendable {
    public struct ID: Hashable, Sendable { let id = UUID() }
    public init() {}
    public let wrappedValue = ID()
}

// MARK: Environment
public protocol EnvironmentKey { associatedtype Value; static var defaultValue: Value { get } }
public struct EnvironmentValues: CustomStringConvertible {
    var values: [ObjectIdentifier: Any] = [:]
    public init() {}
    public var description: String { "EnvironmentValues" }
    public subscript<K: EnvironmentKey>(key: K.Type) -> K.Value {
        get { values[ObjectIdentifier(key)] as? K.Value ?? K.defaultValue }
        set { values[ObjectIdentifier(key)] = newValue }
    }
}
struct _Builtin<T, Tag>: EnvironmentKey { static var defaultValue: T { fatalError() } }
@propertyWrapper public struct Environment<Value>: DynamicProperty {
    let read: () -> Value
    public init(_ k: KeyPath<EnvironmentValues, Value>) { read = { EnvironmentValues()[keyPath: k] } }
    public init(_ t: Value.Type) where Value: AnyObject & Observable { read = { fatalError("No @Environment object outside a mounted view") } }
    public var wrappedValue: Value { read() }
}
extension Environment: @unchecked Sendable where Value: Sendable {}

@MainActor @preconcurrency public struct DismissAction: Sendable { public func callAsFunction() {} }
@MainActor @preconcurrency public struct OpenURLAction: Sendable {
    public struct Result: Sendable {
        public static let handled = Result(), discarded = Result(), systemAction = Result()
        public static func systemAction(_ u: URL) -> Result { Result() }
    }
    nonisolated public init(handler: @escaping @MainActor (URL) -> Result) {}
    public func callAsFunction(_ u: URL) { AppleOnly.touch("openURL") }
    public func callAsFunction(_ u: URL, completion: @escaping (Bool) -> Void) { AppleOnly.touch("openURL") }
}
public struct RequestReviewAction: Sendable { public func callAsFunction() {} }
public struct RefreshAction: Sendable { public func callAsFunction() async {} }
public enum UserInterfaceSizeClass: Hashable, Sendable { case compact, regular }
public enum ColorScheme: CaseIterable, Hashable, Sendable { case light, dark }
public enum ColorSchemeContrast: CaseIterable, Hashable, Sendable { case standard, increased }
public enum LayoutDirection: CaseIterable, Hashable, Sendable { case leftToRight, rightToLeft }
public enum EditMode: Hashable, Sendable { case inactive, transient, active; public var isEditing: Bool { self != .inactive } }
public enum LegibilityWeight: Hashable, Sendable { case regular, bold }
public enum RedactionReasonsTag {}
public struct RedactionReasons: OptionSet, Sendable {
    public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }
    public static let placeholder = Self(rawValue: 1), privacy = Self(rawValue: 2)
}
public enum DynamicTypeSize: Int, Hashable, Comparable, CaseIterable, Sendable {
    case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
    case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
    public var isAccessibilitySize: Bool { self >= .accessibility1 }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
private enum EnvDefaults {
    struct Key<T>: EnvironmentKey { static var defaultValue: T? { nil } }
}
extension EnvironmentValues {
    private func builtin<T>(_ name: String, _ d: T) -> T { named[name] as? T ?? d }
    private var named: [String: Any] { values[ObjectIdentifier(EnvDefaults.self)] as? [String: Any] ?? [:] }
    private mutating func put(_ name: String, _ v: Any) { var n = named; n[name] = v; values[ObjectIdentifier(EnvDefaults.self)] = n }
    @MainActor @preconcurrency public var dismiss: DismissAction { DismissAction() }
    public var openURL: OpenURLAction { get { OpenURLAction { _ in .handled } } set {} }
    public var refresh: RefreshAction? { nil }
    public var dynamicTypeSize: DynamicTypeSize { get { builtin(#function, .large) } set { put(#function, newValue) } }
    public var horizontalSizeClass: UserInterfaceSizeClass? { get { builtin(#function, .compact) } set { put(#function, newValue as Any) } }
    public var verticalSizeClass: UserInterfaceSizeClass? { get { builtin(#function, .regular) } set { put(#function, newValue as Any) } }
    public var scenePhase: ScenePhase { get { builtin(#function, .active) } set { put(#function, newValue) } }
    public var isEnabled: Bool { get { builtin(#function, true) } set { put(#function, newValue) } }
    public var colorScheme: ColorScheme { get { builtin(#function, .light) } set { put(#function, newValue) } }
    public var colorSchemeContrast: ColorSchemeContrast { .standard }
    public var displayScale: CGFloat { get { builtin(#function, 3) } set { put(#function, newValue) } }
    public var pixelLength: CGFloat { 1 / displayScale }
    public var layoutDirection: LayoutDirection { get { builtin(#function, .leftToRight) } set { put(#function, newValue) } }
    public var legibilityWeight: LegibilityWeight? { get { nil } set {} }
    public var locale: Locale { get { builtin(#function, .current) } set { put(#function, newValue) } }
    public var calendar: Calendar { get { builtin(#function, .current) } set { put(#function, newValue) } }
    public var timeZone: TimeZone { get { builtin(#function, .current) } set { put(#function, newValue) } }
    public var font: Font? { get { nil } set {} }
    public var lineLimit: Int? { get { nil } set {} }
    public var editMode: Binding<EditMode>? { get { nil } set {} }
    public var redactionReasons: RedactionReasons { get { [] } set {} }
    public var isPresented: Bool { false }
    public var isSearching: Bool { false }
    public var dismissSearch: DismissAction { MainActor.assumeIsolated { DismissAction() } }
    public var defaultMinListRowHeight: CGFloat { get { builtin(#function, 0) } set { put(#function, newValue) } }
    public var accessibilityReduceMotion: Bool { false }
    public var accessibilityReduceTransparency: Bool { false }
    public var accessibilityDifferentiateWithoutColor: Bool { false }
    public var accessibilityInvertColors: Bool { false }
    public var accessibilityVoiceOverEnabled: Bool { false }
    public var accessibilitySwitchControlEnabled: Bool { false }
    public var accessibilityPlayAnimatedImages: Bool { true }
    public var accessibilityShowButtonShapes: Bool { false }
}

// MARK: Preferences
public protocol PreferenceKey {
    associatedtype Value
    static var defaultValue: Value { get }
    static func reduce(value: inout Value, nextValue: () -> Value)
}
extension PreferenceKey where Value: ExpressibleByNilLiteral { public static var defaultValue: Value { nil } }

// MARK: Animation
public struct Animation: Hashable, Sendable {
    public static let `default` = Animation(), linear = Animation(), easeIn = Animation(), easeOut = Animation(), easeInOut = Animation()
    public static let spring = Animation(), smooth = Animation(), snappy = Animation(), bouncy = Animation()
    public static func linear(duration: TimeInterval) -> Animation { .init() }
    public static func easeIn(duration: TimeInterval) -> Animation { .init() }
    public static func easeOut(duration: TimeInterval) -> Animation { .init() }
    public static func easeInOut(duration: TimeInterval) -> Animation { .init() }
    public static func timingCurve(_ a: Double, _ b: Double, _ c: Double, _ d: Double, duration: TimeInterval = 0.35) -> Animation { .init() }
    public static func spring(response: Double = 0.5, dampingFraction: Double = 0.825, blendDuration: TimeInterval = 0) -> Animation { .init() }
    public static func spring(duration: TimeInterval = 0.5, bounce: Double = 0, blendDuration: Double = 0) -> Animation { .init() }
    public static func interactiveSpring(response: Double = 0.15, dampingFraction: Double = 0.86, blendDuration: TimeInterval = 0.25) -> Animation { .init() }
    public static func smooth(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation { .init() }
    public static func snappy(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation { .init() }
    public static func bouncy(duration: TimeInterval = 0.5, extraBounce: Double = 0) -> Animation { .init() }
    public func delay(_ d: TimeInterval) -> Animation { self }
    public func speed(_ s: Double) -> Animation { self }
    public func repeatCount(_ n: Int, autoreverses: Bool = true) -> Animation { self }
    public func repeatForever(autoreverses: Bool = true) -> Animation { self }
}
public struct AnimationCompletionCriteria: Hashable, Sendable {
    public static let logicallyComplete = Self(), removed = Self()
}
public struct Transaction {
    public init() {}
    public init(animation: Animation?) { self.animation = animation }
    public var animation: Animation?
    public var disablesAnimations = false
    public var isContinuous = false
    public mutating func addAnimationCompletion(criteria: AnimationCompletionCriteria = .logicallyComplete, _ c: @escaping () -> Void) {}
}
// The change itself happens; only the motion is missing.
public func withAnimation<R>(_ a: Animation? = .default, _ body: () throws -> R) rethrows -> R { try body() }
public func withAnimation<R>(_ a: Animation? = .default, completionCriteria: AnimationCompletionCriteria = .logicallyComplete,
                             _ body: () throws -> R, completion: @escaping () -> Void) rethrows -> R {
    let r = try body(); completion(); return r
}
public func withTransaction<R>(_ t: Transaction, _ body: () throws -> R) rethrows -> R { try body() }
public func withTransaction<R, V>(_ k: WritableKeyPath<Transaction, V>, _ v: V, _ body: () throws -> R) rethrows -> R { try body() }

public protocol VectorArithmetic: AdditiveArithmetic { mutating func scale(by: Double); var magnitudeSquared: Double { get } }
extension Double: VectorArithmetic { public mutating func scale(by r: Double) { self *= r }; public var magnitudeSquared: Double { self * self } }
extension Float: VectorArithmetic { public mutating func scale(by r: Double) { self *= Float(r) }; public var magnitudeSquared: Double { Double(self * self) } }
extension CGFloat: VectorArithmetic { public mutating func scale(by r: Double) { self *= CGFloat(r) }; public var magnitudeSquared: Double { Double(self * self) } }
public struct EmptyAnimatableData: VectorArithmetic, Sendable {
    public init() {}
    public static var zero: Self { .init() }
    public static func + (a: Self, b: Self) -> Self { a }
    public static func - (a: Self, b: Self) -> Self { a }
    public mutating func scale(by: Double) {}
    public var magnitudeSquared: Double { 0 }
}
public struct AnimatablePair<A: VectorArithmetic, B: VectorArithmetic>: VectorArithmetic {
    public var first: A, second: B
    public init(_ a: A, _ b: B) { first = a; second = b }
    public static var zero: Self { .init(.zero, .zero) }
    public static func + (a: Self, b: Self) -> Self { .init(a.first + b.first, a.second + b.second) }
    public static func - (a: Self, b: Self) -> Self { .init(a.first - b.first, a.second - b.second) }
    public mutating func scale(by r: Double) { first.scale(by: r); second.scale(by: r) }
    public var magnitudeSquared: Double { first.magnitudeSquared + second.magnitudeSquared }
}
public protocol Animatable { associatedtype AnimatableData: VectorArithmetic; var animatableData: AnimatableData { get set } }
extension Animatable where AnimatableData == EmptyAnimatableData { public var animatableData: EmptyAnimatableData { get { .init() } set {} } }
extension Animatable where Self: VectorArithmetic { public var animatableData: Self { get { self } set { self = newValue } } }

public enum TransitionPhase: Hashable, Sendable {
    case willAppear, identity, didDisappear
    public var isIdentity: Bool { self == .identity }
    public var value: Double { self == .willAppear ? -1 : self == .identity ? 0 : 1 }
}
public struct AnyTransition {
    public static var opacity: Self { .init() }
    public static var identity: Self { .init() }
    public static var scale: Self { .init() }
    public static var slide: Self { .init() }
    public static func scale(scale: CGFloat, anchor: UnitPoint = .center) -> Self { .init() }
    public static func move(edge: Edge) -> Self { .init() }
    public static func push(from: Edge) -> Self { .init() }
    public static func offset(_ s: CGSize) -> Self { .init() }
    public static func offset(x: CGFloat = 0, y: CGFloat = 0) -> Self { .init() }
    public static func asymmetric(insertion: Self, removal: Self) -> Self { .init() }
    public static func modifier<E: ViewModifier>(active: E, identity: E) -> Self { .init() }
    public func combined(with: Self) -> Self { self }
    public func animation(_ a: Animation?) -> Self { self }
}
public struct ContentTransition: Equatable, Sendable {
    public static let identity = Self(), opacity = Self(), interpolate = Self(), symbolEffect = Self()
    public static func numericText(countsDown: Bool = false) -> Self { .init() }
    public static func numericText(value: Double) -> Self { .init() }
    public static func symbolEffect<E: SymbolEffect>(_ e: E, options: SymbolEffectOptions = .default) -> Self { .init() }
}
public protocol SymbolEffect: Sendable {}
public struct SymbolEffectOptions: Sendable {
    public static let `default` = Self(), repeating = Self(), nonRepeating = Self()
    public static func `repeat`(_ n: Int?) -> Self { .init() }
    public static func speed(_ s: Double) -> Self { .init() }
}
public struct BounceSymbolEffect: SymbolEffect { public var up: Self { self }; public var down: Self { self } }
public struct PulseSymbolEffect: SymbolEffect { public var byLayer: Self { self } }
public struct VariableColorSymbolEffect: SymbolEffect { public var iterative: Self { self }; public var cumulative: Self { self }; public var reversing: Self { self } }
public struct ReplaceSymbolEffect: SymbolEffect { public var downUp: Self { self }; public var offUp: Self { self }; public var byLayer: Self { self } }
extension SymbolEffect where Self == BounceSymbolEffect { public static var bounce: Self { .init() } }
extension SymbolEffect where Self == PulseSymbolEffect { public static var pulse: Self { .init() } }
extension SymbolEffect where Self == VariableColorSymbolEffect { public static var variableColor: Self { .init() } }
extension SymbolEffect where Self == ReplaceSymbolEffect { public static var replace: Self { .init() } }

public protocol TimelineSchedule { associatedtype Entries: Sequence where Entries.Element == Date; func entries(from: Date, mode: TimelineScheduleMode) -> Entries }
public enum TimelineScheduleMode: Hashable, Sendable { case normal, lowFrequency }
public struct PeriodicTimelineSchedule: TimelineSchedule, Sendable { public func entries(from: Date, mode: TimelineScheduleMode) -> [Date] { [from] } }
public struct AnimationTimelineSchedule: TimelineSchedule, Sendable {
    public init(minimumInterval: Double? = nil, paused: Bool = false) {}
    public func entries(from: Date, mode: TimelineScheduleMode) -> [Date] { [from] }
}
public struct EveryMinuteTimelineSchedule: TimelineSchedule, Sendable { public func entries(from: Date, mode: TimelineScheduleMode) -> [Date] { [from] } }
public struct ExplicitTimelineSchedule<E: Sequence>: TimelineSchedule where E.Element == Date { let e: E; public func entries(from: Date, mode: TimelineScheduleMode) -> E { e } }
extension TimelineSchedule where Self == PeriodicTimelineSchedule { public static func periodic(from: Date, by: TimeInterval) -> Self { .init() } }
extension TimelineSchedule where Self == EveryMinuteTimelineSchedule { public static var everyMinute: Self { .init() } }
extension TimelineSchedule where Self == AnimationTimelineSchedule {
    public static var animation: Self { .init() }
    public static func animation(minimumInterval: Double? = nil, paused: Bool = false) -> Self { .init() }
}
extension TimelineSchedule { public static func explicit<S>(_ d: S) -> Self where Self == ExplicitTimelineSchedule<S> { .init(e: d) } }
public enum ContentSizeCategory: Hashable, CaseIterable, Sendable { case extraSmall, small, medium, large, extraLarge, extraExtraLarge, extraExtraExtraLarge, accessibilityMedium, accessibilityLarge, accessibilityExtraLarge, accessibilityExtraExtraLarge, accessibilityExtraExtraExtraLarge }
extension EnvironmentValues { public var sizeCategory: ContentSizeCategory { get { .large } set {} } }
public typealias TimelineViewDefaultContext = TimelineView<EveryMinuteTimelineSchedule, Never>.Context
public struct TimelineView<S: TimelineSchedule, Content: View>: PrimitiveView {
    public struct Context { public enum Cadence: Comparable, Sendable { case live, seconds, minutes }; public let date: Date, cadence: Cadence }
    nonisolated public init(_ s: S, @ViewBuilder content: @escaping (TimelineViewDefaultContext) -> Content) {}
}
