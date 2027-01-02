import AppleOnly
// MARK: Text
public struct LocalizedStringKey: ExpressibleByStringInterpolation, Equatable, Sendable {
    let text: String
    public init(_ s: String) { text = s }
    public init(stringLiteral s: String) { text = s }
    public struct StringInterpolation: StringInterpolationProtocol, Sendable {
        var t = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ s: String) { t += s }
        public mutating func appendInterpolation(_ s: String) { t += s }
        public mutating func appendInterpolation(_ s: AttributedString) { t += String(s.characters) }
        public mutating func appendInterpolation(_ s: Text) { t += s.string }
        public mutating func appendInterpolation(_ s: Image) { t += "\u{FFFC}" }
        public mutating func appendInterpolation(_ d: Date, style: Text.DateStyle) { t += "\(d)" }
        public mutating func appendInterpolation<T: BinaryInteger>(_ v: T) { t += "\(v)" }
        public mutating func appendInterpolation<T: BinaryFloatingPoint>(_ v: T) { t += "\(v)" }
        public mutating func appendInterpolation<T, F: FormatStyle>(_ v: T, format: F) where F.FormatInput == T, F.FormatOutput == String { t += format.format(v) }
    }
    public init(stringInterpolation s: StringInterpolation) { text = s.t }
}
public struct Text: PrimitiveView, Equatable, Sendable {
    public enum Case: Sendable { case uppercase, lowercase }
    public enum TruncationMode: Sendable { case head, tail, middle }
    public struct DateStyle: Sendable, Equatable { let n: Int; public static let time = Self(n: 0), date = Self(n: 1), relative = Self(n: 2), offset = Self(n: 3), timer = Self(n: 4) }
    public struct LineStyle: Sendable, Hashable { public struct Pattern: Sendable { public static let solid = Self(), dot = Self(), dash = Self() }; public static let single = Self(); public init(pattern: Pattern = .solid, color: Color? = nil) {} }
    public let string: String
    nonisolated public init(verbatim s: String) { string = s }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ s: S) { string = String(s) }
    nonisolated public init(_ k: LocalizedStringKey, tableName: String? = nil, bundle: Bundle? = nil, comment: StaticString? = nil) { string = k.text }
    nonisolated public init(_ s: AttributedString) { string = String(s.characters) }
    nonisolated public init(_ i: Image) { string = "\u{FFFC}" }
    nonisolated public init(_ d: Date, style: DateStyle) { string = "\(d)" }
    nonisolated public init(timerInterval: ClosedRange<Date>, pauseTime: Date? = nil, countsDown: Bool = true, showsHours: Bool = true) { string = "timer" }
    nonisolated public init<F: FormatStyle>(_ v: F.FormatInput, format: F) where F.FormatInput: Equatable, F.FormatOutput == String { string = format.format(v) }
    nonisolated public static func + (a: Text, b: Text) -> Text { Text(verbatim: a.string + b.string) }
    nonisolated public func font(_ f: Font?) -> Text { self }
    nonisolated public func fontWeight(_ w: Font.Weight?) -> Text { self }
    nonisolated public func fontDesign(_ d: Font.Design?) -> Text { self }
    nonisolated public func bold() -> Text { self }
    nonisolated public func bold(_ b: Bool) -> Text { self }
    nonisolated public func italic() -> Text { self }
    nonisolated public func italic(_ b: Bool) -> Text { self }
    nonisolated public func monospaced(_ b: Bool = true) -> Text { self }
    nonisolated public func monospacedDigit() -> Text { self }
    nonisolated public func foregroundStyle<S: ShapeStyle>(_ s: S) -> Text { self }
    nonisolated public func foregroundColor(_ c: Color?) -> Text { self }
    nonisolated public func strikethrough(_ b: Bool = true, pattern: LineStyle.Pattern = .solid, color: Color? = nil) -> Text { self }
    nonisolated public func underline(_ b: Bool = true, pattern: LineStyle.Pattern = .solid, color: Color? = nil) -> Text { self }
    nonisolated public func kerning(_ k: CGFloat) -> Text { self }
    nonisolated public func tracking(_ k: CGFloat) -> Text { self }
    nonisolated public func baselineOffset(_ k: CGFloat) -> Text { self }
    nonisolated public func textScale(_ s: Scale, isEnabled: Bool = true) -> Text { self }
    nonisolated public func accessibilityLabel(_ t: Text) -> Text { self }
    nonisolated public func accessibilityLabel(_ k: LocalizedStringKey) -> Text { self }
    @_disfavoredOverload nonisolated public func accessibilityLabel<S: StringProtocol>(_ s: S) -> Text { self }
    public struct Scale: Sendable { public static let `default` = Self(), secondary = Self() }
}
public struct Image: PrimitiveView, Equatable, Sendable {
    public enum Scale: Sendable { case small, medium, large }
    public enum TemplateRenderingMode: Sendable { case template, original }
    public enum Interpolation: Sendable { case none, low, medium, high }
    public enum ResizingMode: Sendable { case tile, stretch }
    public enum Orientation: Sendable { case up, down }
    nonisolated public init(systemName: String) {}
    nonisolated public init(systemName: String, variableValue: Double?) {}
    nonisolated public init(_ n: String, bundle: Bundle? = nil) {}
    nonisolated public init(decorative: String, bundle: Bundle? = nil) {}
    nonisolated public init(_ c: CGImage, scale: CGFloat, orientation: Orientation = .up, label: Text) {}
    nonisolated public init(decorative c: CGImage, scale: CGFloat, orientation: Orientation = .up) {}
    nonisolated init(standIn: Void) {}
    nonisolated public func resizable(capInsets: EdgeInsets = EdgeInsets(), resizingMode: ResizingMode = .stretch) -> Image { self }
    nonisolated public func renderingMode(_ m: TemplateRenderingMode?) -> Image { self }
    nonisolated public func interpolation(_ i: Interpolation) -> Image { self }
    nonisolated public func antialiased(_ b: Bool) -> Image { self }
    nonisolated public func symbolRenderingMode(_ m: SymbolRenderingMode?) -> Image { self }
}
public struct SymbolRenderingMode: Sendable { public static let monochrome = Self(), multicolor = Self(), hierarchical = Self(), palette = Self() }
public struct SymbolVariants: Hashable, Sendable { public static let none = Self(), fill = Self(), circle = Self(), slash = Self() }

public struct Label<T: View, I: View>: PrimitiveView {
    nonisolated public init(@ViewBuilder title: () -> T, @ViewBuilder icon: () -> I) {}
    nonisolated init(standIn: Void) {}
}
extension Label where T == Text, I == Image {
    nonisolated public init(_ k: LocalizedStringKey, systemImage: String) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, image: String) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ s: S, systemImage: String) { self.init(standIn: ()) }
}
extension Label where T == LabelStyleConfiguration.Title, I == LabelStyleConfiguration.Icon { nonisolated public init(_ c: LabelStyleConfiguration) { self.init(standIn: ()) } }

// MARK: Stacks and containers
public struct HStack<C: View>: PrimitiveView { nonisolated public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct VStack<C: View>: PrimitiveView { nonisolated public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct ZStack<C: View>: PrimitiveView { nonisolated public init(alignment: Alignment = .center, @ViewBuilder content: () -> C) {} }
public struct PinnedScrollableViews: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let sectionHeaders = Self(rawValue: 1), sectionFooters = Self(rawValue: 2) }
public struct LazyVStack<C: View>: PrimitiveView { nonisolated public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> C) {} }
public struct LazyHStack<C: View>: PrimitiveView { nonisolated public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> C) {} }
public struct GridItem: Sendable {
    public enum Size: Sendable { case fixed(CGFloat), flexible(minimum: CGFloat = 10, maximum: CGFloat = .infinity), adaptive(minimum: CGFloat, maximum: CGFloat = .infinity) }
    public init(_ s: Size = .flexible(), spacing: CGFloat? = nil, alignment: Alignment? = nil) {}
}
public struct LazyVGrid<C: View>: PrimitiveView { nonisolated public init(columns: [GridItem], alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> C) {} }
public struct LazyHGrid<C: View>: PrimitiveView { nonisolated public init(rows: [GridItem], alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, pinnedViews: PinnedScrollableViews = .init(), @ViewBuilder content: () -> C) {} }
public struct Grid<C: View>: PrimitiveView { nonisolated public init(alignment: Alignment = .center, horizontalSpacing: CGFloat? = nil, verticalSpacing: CGFloat? = nil, @ViewBuilder content: () -> C) {} }
public struct GridRow<C: View>: PrimitiveView { nonisolated public init(alignment: VerticalAlignment? = nil, @ViewBuilder content: () -> C) {} }
public struct ViewThatFits<C: View>: PrimitiveView { nonisolated public init(in: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: () -> C) {} }
public struct Spacer: PrimitiveView { nonisolated public init(minLength: CGFloat? = nil) {} }
public struct Divider: PrimitiveView { nonisolated public init() {} }
public struct GeometryReader<C: View>: PrimitiveView { nonisolated public init(@ViewBuilder content: @escaping (GeometryProxy) -> C) {} }
public struct ScrollView<C: View>: PrimitiveView { nonisolated public init(_ a: Axis.Set = .vertical, showsIndicators: Bool = true, @ViewBuilder content: () -> C) {} }
public struct ScrollViewProxy { public func scrollTo<ID: Hashable>(_ id: ID, anchor: UnitPoint? = nil) { AppleOnly.touch("scrollTo") } }
public struct ScrollViewReader<C: View>: PrimitiveView { nonisolated public init(@ViewBuilder content: @escaping (ScrollViewProxy) -> C) {} }
public struct ForEach<Data: RandomAccessCollection, ID: Hashable, Content> { nonisolated init(standIn: Void) {} }
public protocol DynamicViewContent: View { associatedtype Data: Collection }
extension ForEach: View where Content: View { public var body: Never { fatalError() } }
extension ForEach: DynamicViewContent where Content: View {}
extension ForEach where Content: View {
    nonisolated public init(_ d: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) { self.init(standIn: ()) }
    nonisolated public init<C>(_ d: Binding<C>, id: KeyPath<C.Element, ID>, @ViewBuilder content: @escaping (Binding<C.Element>) -> Content) where Data == LazyMapSequence<C.Indices, (C.Index, ID)>, C: MutableCollection & RandomAccessCollection, C.Index: Hashable { self.init(standIn: ()) }
}
extension ForEach where Content: View, Data.Element: Identifiable, ID == Data.Element.ID {
    nonisolated public init(_ d: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) { self.init(standIn: ()) }
}
extension ForEach where Content: View, Data == Range<Int>, ID == Int {
    nonisolated public init(_ d: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) { self.init(standIn: ()) }
}
extension DynamicViewContent {
    nonisolated public func onDelete(perform: ((IndexSet) -> Void)?) -> some DynamicViewContent { self }
    nonisolated public func onMove(perform: ((IndexSet, Int) -> Void)?) -> some DynamicViewContent { self }
}
public struct Section<P, C, F> { nonisolated init(standIn: Void) {} }
extension Section: View where P: View, C: View, F: View { public var body: Never { fatalError() } }
extension Section where P: View, C: View, F: View { nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder header: () -> P, @ViewBuilder footer: () -> F) { self.init(standIn: ()) } }
extension Section where P == EmptyView, C: View, F: View { nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder footer: () -> F) { self.init(standIn: ()) } }
extension Section where P: View, C: View, F == EmptyView {
    nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder header: () -> P) { self.init(standIn: ()) }
    nonisolated public init(header: P, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
}
extension Section where P == EmptyView, C: View, F == EmptyView { nonisolated public init(@ViewBuilder content: () -> C) { self.init(standIn: ()) } }
extension Section where P == Text, C: View, F == EmptyView {
    nonisolated public init(_ k: LocalizedStringKey, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ s: S, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
}
public struct List<Sel: Hashable, C: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(selection: Binding<Set<Sel>>?, @ViewBuilder content: () -> C) {}
    nonisolated public init(selection: Binding<Sel?>?, @ViewBuilder content: () -> C) {}
}
extension List where Sel == Never {
    nonisolated public init(@ViewBuilder content: () -> C) { self.init(standIn: ()) }
    nonisolated public init<D: RandomAccessCollection, R: View>(_ d: D, @ViewBuilder rowContent: @escaping (D.Element) -> R) where C == ForEach<D, D.Element.ID, R>, D.Element: Identifiable { self.init(standIn: ()) }
    nonisolated public init<D: RandomAccessCollection, ID: Hashable, R: View>(_ d: D, id: KeyPath<D.Element, ID>, @ViewBuilder rowContent: @escaping (D.Element) -> R) where C == ForEach<D, ID, R> { self.init(standIn: ()) }
}
public struct Form<C: View>: PrimitiveView { nonisolated public init(@ViewBuilder content: () -> C) {} }
public struct ControlGroup<C: View>: PrimitiveView { nonisolated public init(@ViewBuilder content: () -> C) {} }
public struct GroupBox<L: View, C: View>: PrimitiveView { nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L) {} }
extension GroupBox where L == EmptyView { nonisolated public init(@ViewBuilder content: () -> C) { self.init(content: content, label: { EmptyView() }) } }

// MARK: Navigation
public struct NavigationPath: Equatable { var items: [AnyHashable] = []; public init() {}; public var count: Int { items.count }; public var isEmpty: Bool { items.isEmpty }
    public mutating func append<V: Hashable>(_ v: V) { items.append(AnyHashable(v)) }; public mutating func removeLast(_ k: Int = 1) { items.removeLast(k) } }
public struct NavigationStack<D, R: View>: PrimitiveView {
    nonisolated public init(@ViewBuilder root: () -> R) where D == NavigationPath {}
    nonisolated public init(path: Binding<NavigationPath>, @ViewBuilder root: () -> R) where D == NavigationPath {}
    nonisolated public init(path: Binding<D>, @ViewBuilder root: () -> R) where D: MutableCollection & RandomAccessCollection & RangeReplaceableCollection, D.Element: Hashable {}
}
public struct NavigationLink<L: View, D: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(@ViewBuilder destination: () -> D, @ViewBuilder label: () -> L) {}
    nonisolated public init(destination: D, @ViewBuilder label: () -> L) {}
}
extension NavigationLink where D == Never {
    nonisolated public init<P: Hashable>(value: P?, @ViewBuilder label: () -> L) { self.init(standIn: ()) }
}
extension NavigationLink where D == Never, L == Text {
    nonisolated public init<P: Hashable>(_ k: LocalizedStringKey, value: P?) { self.init(standIn: ()) }
}
extension NavigationLink where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, @ViewBuilder destination: () -> D) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, destination: D) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, @ViewBuilder destination: () -> D) { self.init(standIn: ()) }
}
public struct TabView<S: Hashable, C>: PrimitiveView {
    nonisolated public init(selection: Binding<S>?, @ViewBuilder content: () -> C) where C: View {}
    nonisolated public init(selection: Binding<S>, @TabContentBuilder<S> content: () -> C) where C: TabContent, C.TabValue == S {}
    nonisolated public init(@ViewBuilder content: () -> C) where S == Int, C: View {}
}
public protocol TabContent { associatedtype TabValue }
@resultBuilder public struct TabContentBuilder<V: Hashable> {
    public static func buildExpression<C: TabContent>(_ c: C) -> C where C.TabValue == V { c }
    public static func buildBlock<each C: TabContent>(_ c: repeat each C) -> _Tabs<V> { .init() }
    public static func buildIf<C: TabContent>(_ c: C?) -> _Tabs<V> { .init() }
}
public struct _Tabs<V: Hashable>: TabContent { public typealias TabValue = V }
public struct TabRole: Hashable, Sendable { public static let search = Self() }
public struct Tab<V: Hashable, C: View, L: View>: TabContent { public typealias TabValue = V; nonisolated init(standIn: Void) {} }
extension Tab where L == DefaultTabLabel { nonisolated public init(_ k: LocalizedStringKey, systemImage: String, value: V, role: TabRole? = nil, @ViewBuilder content: () -> C) { self.init(standIn: ()) } }
public struct DefaultTabLabel: PrimitiveView {}

// MARK: Controls
public struct ButtonRole: Equatable, Sendable { let n: Int; public static let destructive = Self(n: 0), cancel = Self(n: 1), confirm = Self(n: 2), close = Self(n: 3) }
public struct Button<L: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    @preconcurrency nonisolated public init(action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> L) {}
    @preconcurrency nonisolated public init(role: ButtonRole?, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> L) {}
}
extension Button where L == Text {
    @preconcurrency nonisolated public init(_ k: LocalizedStringKey, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @_disfavoredOverload @preconcurrency nonisolated public init<S: StringProtocol>(_ k: S, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @preconcurrency nonisolated public init(_ k: LocalizedStringKey, role: ButtonRole?, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @_disfavoredOverload @preconcurrency nonisolated public init<S: StringProtocol>(_ k: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
}
extension Button where L == Label<Text, Image> {
    @preconcurrency nonisolated public init(_ k: LocalizedStringKey, systemImage: String, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @_disfavoredOverload @preconcurrency nonisolated public init<S: StringProtocol>(_ k: S, systemImage: String, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @preconcurrency nonisolated public init(_ k: LocalizedStringKey, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
    @_disfavoredOverload @preconcurrency nonisolated public init<S: StringProtocol>(_ k: S, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) { self.init(standIn: ()) }
}
extension Button where L == PrimitiveButtonStyleConfiguration.Label { nonisolated public init(_ c: PrimitiveButtonStyleConfiguration) { self.init(standIn: ()) } }
public struct Toggle<L: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(isOn: Binding<Bool>, @ViewBuilder label: () -> L) {}
}
extension Toggle where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, isOn: Binding<Bool>) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, isOn: Binding<Bool>) { self.init(standIn: ()) }
}
extension Toggle where L == Label<Text, Image> { nonisolated public init(_ k: LocalizedStringKey, systemImage: String, isOn: Binding<Bool>) { self.init(standIn: ()) } }
public struct Picker<L: View, V: Hashable, C: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(selection: Binding<V>, @ViewBuilder content: () -> C, @ViewBuilder label: () -> L) {}
}
extension Picker where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, selection: Binding<V>, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, selection: Binding<V>, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
}
public struct Stepper<L: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init<V: Strideable>(value: Binding<V>, in: ClosedRange<V>, step: V.Stride = 1, @ViewBuilder label: () -> L, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {}
    nonisolated public init(@ViewBuilder label: () -> L, onIncrement: (() -> Void)?, onDecrement: (() -> Void)?, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {}
}
extension Stepper where L == Text {
    nonisolated public init<V: Strideable>(_ k: LocalizedStringKey, value: Binding<V>, in: ClosedRange<V>, step: V.Stride = 1, onEditingChanged: @escaping (Bool) -> Void = { _ in }) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol, V: Strideable>(_ k: S, value: Binding<V>, in: ClosedRange<V>, step: V.Stride = 1, onEditingChanged: @escaping (Bool) -> Void = { _ in }) { self.init(standIn: ()) }
}
public struct Slider<L: View, VL: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init<V: BinaryFloatingPoint>(value: Binding<V>, in: ClosedRange<V> = 0...1, @ViewBuilder label: () -> L, @ViewBuilder minimumValueLabel: () -> VL, @ViewBuilder maximumValueLabel: () -> VL, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {}
}
extension Slider where VL == EmptyView {
    nonisolated public init<V: BinaryFloatingPoint>(value: Binding<V>, in: ClosedRange<V> = 0...1, @ViewBuilder label: () -> L, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint { self.init(standIn: ()) }
    nonisolated public init<V: BinaryFloatingPoint>(value: Binding<V>, in: ClosedRange<V>, step: V.Stride = 1, @ViewBuilder label: () -> L, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint { self.init(standIn: ()) }
}
extension Slider where L == EmptyView, VL == EmptyView {
    nonisolated public init<V: BinaryFloatingPoint>(value: Binding<V>, in: ClosedRange<V> = 0...1, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint { self.init(standIn: ()) }
    nonisolated public init<V: BinaryFloatingPoint>(value: Binding<V>, in: ClosedRange<V>, step: V.Stride = 1, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint { self.init(standIn: ()) }
}
public struct TextField<L: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal, @ViewBuilder label: () -> L) {}
}
extension TextField where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, text: Binding<String>) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, text: Binding<String>, prompt: Text?) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, text: Binding<String>, axis: Axis) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, text: Binding<String>, prompt: Text?, axis: Axis) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, text: Binding<String>) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, text: Binding<String>, axis: Axis) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, text: Binding<String>, prompt: Text?, axis: Axis = .horizontal) { self.init(standIn: ()) }
    nonisolated public init<F: ParseableFormatStyle>(_ k: LocalizedStringKey, value: Binding<F.FormatInput>, format: F, prompt: Text? = nil) where F.FormatOutput == String { self.init(standIn: ()) }
}
public struct SecureField<L: View>: PrimitiveView { nonisolated init(standIn: Void) {} }
extension SecureField { nonisolated public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> L) { self.init(standIn: ()) } }
public struct EditButton: PrimitiveView { nonisolated public init() {} }
extension SecureField where L == Text { nonisolated public init(_ k: LocalizedStringKey, text: Binding<String>) { self.init(standIn: ()) } }
public struct TextEditor: PrimitiveView { nonisolated public init(text: Binding<String>) {} }
public struct Link<L: View>: PrimitiveView { nonisolated init(standIn: Void) {}; nonisolated public init(destination: URL, @ViewBuilder label: () -> L) {} }
extension Link where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, destination: URL) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, destination: URL) { self.init(standIn: ()) }
}
public struct Menu<L: View, C: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L) {}
    nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L, primaryAction: @escaping () -> Void) {}
}
extension Menu where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
}
extension Menu where L == Label<Text, Image> {
    nonisolated public init(_ k: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, systemImage: String, @ViewBuilder content: () -> C) { self.init(standIn: ()) }
}
public struct DisclosureGroup<L: View, C: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(@ViewBuilder content: @escaping () -> C, @ViewBuilder label: () -> L) {}
    nonisolated public init(isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> C, @ViewBuilder label: () -> L) {}
}
extension DisclosureGroup where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, @ViewBuilder content: @escaping () -> C) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> C) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, @ViewBuilder content: @escaping () -> C) { self.init(standIn: ()) }
}
public struct ProgressView<L: View, V: View>: PrimitiveView { nonisolated init(standIn: Void) {} }
extension ProgressView where V == EmptyView {
    nonisolated public init() where L == EmptyView { self.init(standIn: ()) }
    nonisolated public init(@ViewBuilder label: () -> L) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey) where L == Text { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S) where L == Text { self.init(standIn: ()) }
    nonisolated public init<N: BinaryFloatingPoint>(value: N?, total: N = 1.0) where L == EmptyView { self.init(standIn: ()) }
    nonisolated public init<N: BinaryFloatingPoint>(value: N?, total: N = 1.0, @ViewBuilder label: () -> L) { self.init(standIn: ()) }
    nonisolated public init<N: BinaryFloatingPoint>(_ k: LocalizedStringKey, value: N?, total: N = 1.0) where L == Text { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol, N: BinaryFloatingPoint>(_ k: S, value: N?, total: N = 1.0) where L == Text { self.init(standIn: ()) }
}
extension ProgressView {
    nonisolated public init<N: BinaryFloatingPoint>(value: N?, total: N = 1.0, @ViewBuilder label: () -> L, @ViewBuilder currentValueLabel: () -> V) { self.init(standIn: ()) }
    nonisolated public init(timerInterval: ClosedRange<Date>, countsDown: Bool = true, @ViewBuilder label: () -> L, @ViewBuilder currentValueLabel: () -> V) { self.init(standIn: ()) }
}
public struct DatePickerComponents: OptionSet, Sendable { public let rawValue: Int; public init(rawValue: Int) { self.rawValue = rawValue }; public static let hourAndMinute = Self(rawValue: 1), date = Self(rawValue: 2) }
public struct DatePicker<L: View>: PrimitiveView { nonisolated init(standIn: Void) {} }
extension DatePicker where L == Text {
    nonisolated public init(_ k: LocalizedStringKey, selection: Binding<Date>, displayedComponents: DatePickerComponents = [.hourAndMinute, .date]) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, selection: Binding<Date>, in: PartialRangeThrough<Date>, displayedComponents: DatePickerComponents = [.hourAndMinute, .date]) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, selection: Binding<Date>, in: PartialRangeFrom<Date>, displayedComponents: DatePickerComponents = [.hourAndMinute, .date]) { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, selection: Binding<Date>, in: ClosedRange<Date>, displayedComponents: DatePickerComponents = [.hourAndMinute, .date]) { self.init(standIn: ()) }
}
public struct ContentUnavailableView<L: View, D: View, A: View>: PrimitiveView {
    nonisolated init(standIn: Void) {}
    nonisolated public init(@ViewBuilder label: () -> L, @ViewBuilder description: () -> D = { EmptyView() }, @ViewBuilder actions: () -> A = { EmptyView() }) {}
}
extension ContentUnavailableView where L == Label<Text, Image>, D == Text?, A == EmptyView {
    nonisolated public init(_ k: LocalizedStringKey, systemImage: String, description: Text? = nil) { self.init(standIn: ()) }
    @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, systemImage: String, description: Text? = nil) { self.init(standIn: ()) }
    nonisolated public static var search: Self { .init(standIn: ()) }
    nonisolated public static func search(text: String) -> Self { .init(standIn: ()) }
}
public enum AsyncImagePhase { case empty, success(Image), failure(Error); public var image: Image? { if case .success(let i) = self { return i }; return nil } }
public struct AsyncImage<C: View>: PrimitiveView {
    nonisolated public init<I: View, P: View>(url: URL?, scale: CGFloat = 1, @ViewBuilder content: @escaping (Image) -> I, @ViewBuilder placeholder: @escaping () -> P) where C == _ConditionalContent<I, P> {}
    nonisolated public init(url: URL?, scale: CGFloat = 1, transaction: Transaction = Transaction(), @ViewBuilder content: @escaping (AsyncImagePhase) -> C) {}
}
public protocol Transferable {}
extension URL: Transferable {}; extension String: Transferable {}; extension Data: Transferable {}; extension Image: Transferable {}
public struct SharePreview<I, K> { public init<S: StringProtocol>(_ s: S, image: I) where K == Never {}; public init<S: StringProtocol>(_ s: S) where I == Never, K == Never {} }
public struct DefaultShareLinkLabel: PrimitiveView {}
public struct ShareLink<D: RandomAccessCollection, PI, PK, L: View>: PrimitiveView { nonisolated init(standIn: Void) {} }
extension ShareLink where PI == Never, PK == Never {
    nonisolated public init(item: URL, subject: Text? = nil, message: Text? = nil, @ViewBuilder label: () -> L) where D == CollectionOfOne<URL> { self.init(standIn: ()) }
    nonisolated public init(item: String, subject: Text? = nil, message: Text? = nil, @ViewBuilder label: () -> L) where D == CollectionOfOne<String> { self.init(standIn: ()) }
    nonisolated public init(items: D, subject: Text? = nil, message: Text? = nil, @ViewBuilder label: () -> L) where D.Element == URL { self.init(standIn: ()) }
}
extension ShareLink where PK == Never {
    nonisolated public init<I: Transferable>(item: I, subject: Text? = nil, message: Text? = nil, preview: SharePreview<PI, PK>, @ViewBuilder label: () -> L) where D == CollectionOfOne<I> { self.init(standIn: ()) }
}
extension ShareLink where PI == Never, PK == Never, L == DefaultShareLinkLabel {
    nonisolated public init(item: URL, subject: Text? = nil, message: Text? = nil) where D == CollectionOfOne<URL> { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, item: URL, subject: Text? = nil, message: Text? = nil) where D == CollectionOfOne<URL> { self.init(standIn: ()) }
    nonisolated public init(_ k: LocalizedStringKey, item: String, subject: Text? = nil, message: Text? = nil) where D == CollectionOfOne<String> { self.init(standIn: ()) }
}

// MARK: Styles for controls
@MainActor @preconcurrency public protocol ButtonStyle { associatedtype Body: View; typealias Configuration = ButtonStyleConfiguration; @ViewBuilder func makeBody(configuration: Configuration) -> Body }
public struct ButtonStyleConfiguration { public struct Label: PrimitiveView {}; public let role: ButtonRole?; public let label: Label; public let isPressed: Bool }
@MainActor @preconcurrency public protocol PrimitiveButtonStyle { associatedtype Body: View; typealias Configuration = PrimitiveButtonStyleConfiguration; @ViewBuilder func makeBody(configuration: Configuration) -> Body }
public struct PrimitiveButtonStyleConfiguration { public struct Label: PrimitiveView {}; public let role: ButtonRole?; public let label: Label; public func trigger() {} }
public protocol _SimplePrimitiveStyle: PrimitiveButtonStyle {}
extension _SimplePrimitiveStyle { public func makeBody(configuration: Configuration) -> some View { configuration.label } }
public struct PlainButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
public struct BorderedButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
public struct BorderedProminentButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
public struct BorderlessButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
public struct DefaultButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
public struct GlassButtonStyle: _SimplePrimitiveStyle { nonisolated public init() {} }
extension PrimitiveButtonStyle where Self == PlainButtonStyle { nonisolated public static var plain: Self { .init() } }
extension PrimitiveButtonStyle where Self == BorderedButtonStyle { nonisolated public static var bordered: Self { .init() } }
extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle { nonisolated public static var borderedProminent: Self { .init() } }
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle { nonisolated public static var borderless: Self { .init() } }
extension PrimitiveButtonStyle where Self == DefaultButtonStyle { nonisolated public static var automatic: Self { .init() } }
extension PrimitiveButtonStyle where Self == GlassButtonStyle { nonisolated public static var glass: Self { .init() } }
@MainActor @preconcurrency public protocol LabelStyle { associatedtype Body: View; typealias Configuration = LabelStyleConfiguration; @ViewBuilder func makeBody(configuration: Configuration) -> Body }
public struct LabelStyleConfiguration { public struct Title: PrimitiveView {}; public struct Icon: PrimitiveView {}; public var title: Title { .init() }; public var icon: Icon { .init() } }
public struct TitleAndIconLabelStyle: LabelStyle { nonisolated public init() {}; public func makeBody(configuration: Configuration) -> some View { configuration.title } }
public struct IconOnlyLabelStyle: LabelStyle { nonisolated public init() {}; public func makeBody(configuration: Configuration) -> some View { configuration.icon } }
public struct TitleOnlyLabelStyle: LabelStyle { nonisolated public init() {}; public func makeBody(configuration: Configuration) -> some View { configuration.title } }
extension LabelStyle where Self == TitleAndIconLabelStyle { nonisolated public static var titleAndIcon: Self { .init() } }
extension LabelStyle where Self == IconOnlyLabelStyle { nonisolated public static var iconOnly: Self { .init() } }
extension LabelStyle where Self == TitleOnlyLabelStyle { nonisolated public static var titleOnly: Self { .init() } }
@MainActor @preconcurrency public protocol ToggleStyle { associatedtype Body: View; typealias Configuration = ToggleStyleConfiguration; @ViewBuilder func makeBody(configuration: Configuration) -> Body }
public struct ToggleStyleConfiguration { public struct Label: PrimitiveView {}; public let label: Label; @Binding public var isOn: Bool }
public struct SwitchToggleStyle: ToggleStyle { nonisolated public init() {}; public func makeBody(configuration: Configuration) -> some View { configuration.label } }
public struct ButtonToggleStyle: ToggleStyle { nonisolated public init() {}; public func makeBody(configuration: Configuration) -> some View { configuration.label } }
extension ToggleStyle where Self == SwitchToggleStyle { nonisolated public static var `switch`: Self { .init() } }
extension ToggleStyle where Self == ButtonToggleStyle { nonisolated public static var button: Self { .init() } }
public protocol ListStyle: Sendable {}
public struct PlainListStyle: ListStyle { public init() {} }
public struct InsetGroupedListStyle: ListStyle { public init() {} }
public struct GroupedListStyle: ListStyle { public init() {} }
public struct InsetListStyle: ListStyle { public init() {} }
public struct SidebarListStyle: ListStyle { public init() {} }
extension ListStyle where Self == PlainListStyle { public static var plain: Self { .init() } }
extension ListStyle where Self == InsetGroupedListStyle { public static var insetGrouped: Self { .init() } }
extension ListStyle where Self == GroupedListStyle { public static var grouped: Self { .init() } }
extension ListStyle where Self == InsetListStyle { public static var inset: Self { .init() } }
extension ListStyle where Self == SidebarListStyle { public static var sidebar: Self { .init() } }
public protocol PickerStyle: Sendable {}
public struct SegmentedPickerStyle: PickerStyle { public init() {} }
public struct MenuPickerStyle: PickerStyle { public init() {} }
public struct InlinePickerStyle: PickerStyle { public init() {} }
public struct WheelPickerStyle: PickerStyle { public init() {} }
public struct NavigationLinkPickerStyle: PickerStyle { public init() {} }
public struct DefaultPickerStyle: PickerStyle { public init() {} }
extension PickerStyle where Self == SegmentedPickerStyle { public static var segmented: Self { .init() } }
extension PickerStyle where Self == MenuPickerStyle { public static var menu: Self { .init() } }
extension PickerStyle where Self == InlinePickerStyle { public static var inline: Self { .init() } }
extension PickerStyle where Self == WheelPickerStyle { public static var wheel: Self { .init() } }
extension PickerStyle where Self == NavigationLinkPickerStyle { public static var navigationLink: Self { .init() } }
extension PickerStyle where Self == DefaultPickerStyle { public static var automatic: Self { .init() } }
public protocol TextFieldStyle {}
public struct RoundedBorderTextFieldStyle: TextFieldStyle { public init() {} }
public struct PlainTextFieldStyle: TextFieldStyle { public init() {} }
extension TextFieldStyle where Self == RoundedBorderTextFieldStyle { public static var roundedBorder: Self { .init() } }
extension TextFieldStyle where Self == PlainTextFieldStyle { public static var plain: Self { .init() } }
public protocol ProgressViewStyle {}
public struct CircularProgressViewStyle: ProgressViewStyle { public init() {} }
public struct LinearProgressViewStyle: ProgressViewStyle { public init() {} }
extension ProgressViewStyle where Self == CircularProgressViewStyle { public static var circular: Self { .init() } }
extension ProgressViewStyle where Self == LinearProgressViewStyle { public static var linear: Self { .init() } }
public protocol MenuStyle {}
public struct ButtonMenuStyle: MenuStyle { public init() {} }
public struct BorderlessButtonMenuStyle: MenuStyle { public init() {} }
extension MenuStyle where Self == ButtonMenuStyle { public static var button: Self { .init() } }
extension MenuStyle where Self == BorderlessButtonMenuStyle { public static var borderlessButton: Self { .init() } }
public protocol FormStyle {}
public struct GroupedFormStyle: FormStyle { public init() {} }
extension FormStyle where Self == GroupedFormStyle { public static var grouped: Self { .init() } }
public protocol TabViewStyle {}
public struct PageTabViewStyle: TabViewStyle { public enum IndexDisplayMode: Sendable { case automatic, always, never }; public init(indexDisplayMode: IndexDisplayMode = .automatic) {} }
public struct SidebarAdaptableTabViewStyle: TabViewStyle {}
extension TabViewStyle where Self == SidebarAdaptableTabViewStyle { public static var sidebarAdaptable: Self { .init() } }
public struct DefaultTabViewStyle: TabViewStyle { public init() {} }
extension TabViewStyle where Self == PageTabViewStyle { public static var page: Self { .init() }; public static func page(indexDisplayMode: PageTabViewStyle.IndexDisplayMode) -> Self { .init() } }
extension TabViewStyle where Self == DefaultTabViewStyle { public static var automatic: Self { .init() } }
public protocol DatePickerStyle {}
public struct CompactDatePickerStyle: DatePickerStyle {}
public struct WheelDatePickerStyle: DatePickerStyle {}
extension DatePickerStyle where Self == CompactDatePickerStyle { public static var compact: Self { .init() } }
extension DatePickerStyle where Self == WheelDatePickerStyle { public static var wheel: Self { .init() } }
public protocol DisclosureGroupStyle {}
public struct ButtonBorderShape: Equatable, Sendable { public static let automatic = Self(), capsule = Self(), roundedRectangle = Self(), circle = Self(); public static func roundedRectangle(radius: CGFloat) -> Self { .init() } }
public struct TextSelectability { }
public protocol TextSelectability_ {}
public struct EnabledTextSelectability: TextSelectability_ {}
public struct DisabledTextSelectability: TextSelectability_ {}
extension TextSelectability_ where Self == EnabledTextSelectability { public static var enabled: Self { .init() } }
extension TextSelectability_ where Self == DisabledTextSelectability { public static var disabled: Self { .init() } }

// MARK: Toolbars
@MainActor @preconcurrency public protocol ToolbarContent { associatedtype Body: ToolbarContent; @ToolbarContentBuilder var body: Body { get } }
extension Never: ToolbarContent {}
public protocol CustomizableToolbarContent: ToolbarContent where Body: CustomizableToolbarContent {}
@resultBuilder public struct ToolbarContentBuilder {
    public static func buildExpression<C: ToolbarContent>(_ c: C) -> C { c }
    public static func buildBlock<C: ToolbarContent>(_ c: C) -> C { c }
    @_disfavoredOverload public static func buildBlock<each C: ToolbarContent>(_ c: repeat each C) -> _AnyToolbar { .init() }
    public static func buildIf<C: ToolbarContent>(_ c: C?) -> C? { c }
    public static func buildEither<T: ToolbarContent, F: ToolbarContent>(first: T) -> _ConditionalContent<T, F> { .init(isTrue: true) }
    public static func buildEither<T: ToolbarContent, F: ToolbarContent>(second: F) -> _ConditionalContent<T, F> { .init(isTrue: false) }
    public static func buildLimitedAvailability<C: ToolbarContent>(_ c: C) -> _AnyToolbar { .init() }
}
extension Optional: ToolbarContent where Wrapped: ToolbarContent { @_implements(ToolbarContent, body) public var _toolbarBody: Never { fatalError() }; @_implements(ToolbarContent, Body) public typealias _ToolbarBody = Never }
extension _ConditionalContent: ToolbarContent where T: ToolbarContent, F: ToolbarContent { @_implements(ToolbarContent, body) public var _toolbarBody: Never { fatalError() }; @_implements(ToolbarContent, Body) public typealias _ToolbarBody = Never }
public struct _AnyToolbar: ToolbarContent { public var body: Never { fatalError() } }
public struct ToolbarItemPlacement: Sendable {
    public static let automatic = Self(), principal = Self(), navigation = Self(), primaryAction = Self(), status = Self(), confirmationAction = Self(), cancellationAction = Self()
    public static let destructiveAction = Self(), topBarLeading = Self(), topBarTrailing = Self(), navigationBarLeading = Self(), navigationBarTrailing = Self(), bottomBar = Self(), keyboard = Self(), secondaryAction = Self(), title = Self(), subtitle = Self()
}
public struct ToolbarItem<ID, C: View>: ToolbarContent { public var body: Never { fatalError() } }
extension ToolbarItem where ID == () { nonisolated public init(placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> C) {} }
extension ToolbarItem where ID == String { nonisolated public init(id: String, placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> C) {} }
public struct ToolbarItemGroup<C: View>: ToolbarContent { nonisolated public init(placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> C) {}; public var body: Never { fatalError() } }
public struct SpacerSizing: Sendable { public static let fixed = Self(), flexible = Self() }
public struct ToolbarSpacer: ToolbarContent { nonisolated public init(_ s: SpacerSizing = .flexible, placement: ToolbarItemPlacement = .automatic) {}; public var body: Never { fatalError() } }
extension ToolbarContent { nonisolated public func sharedBackgroundVisibility(_ v: Visibility) -> some ToolbarContent { self } }
public struct ToolbarPlacement: Sendable { public static let automatic = Self(), navigationBar = Self(), tabBar = Self(), bottomBar = Self() }
public struct ToolbarTitleDisplayMode: Sendable { public static let automatic = Self(), inline = Self(), large = Self(), inlineLarge = Self() }

// MARK: Gestures
@MainActor @preconcurrency public protocol Gesture<Value> { associatedtype Value; associatedtype Body: Gesture; var body: Body { get } }
extension Never: Gesture { public typealias Value = Never }
public protocol _PrimitiveGesture: Gesture where Body == Never {}
extension _PrimitiveGesture { public var body: Never { fatalError() } }
public struct _G<V>: _PrimitiveGesture { public typealias Value = V; nonisolated init() {} }
public struct TapGesture: _PrimitiveGesture { public typealias Value = Void; nonisolated public init(count: Int = 1) {} }
public struct SpatialTapGesture: _PrimitiveGesture { public struct Value: Equatable, Sendable { public var location: CGPoint }; nonisolated public init(count: Int = 1, coordinateSpace: some CoordinateSpaceProtocol = .local) {} }
public struct LongPressGesture: _PrimitiveGesture { public typealias Value = Bool; nonisolated public init(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10) {} }
public struct DragGesture: _PrimitiveGesture {
    public struct Value: Equatable, Sendable { public var time: Date, location: CGPoint, startLocation: CGPoint; public var translation: CGSize, velocity: CGSize, predictedEndTranslation: CGSize, predictedEndLocation: CGPoint }
    nonisolated public init(minimumDistance: CGFloat = 10, coordinateSpace: some CoordinateSpaceProtocol = .local) {}
}
public struct MagnifyGesture: _PrimitiveGesture { public struct Value: Equatable, Sendable { public var magnification: CGFloat }; nonisolated public init(minimumScaleDelta: CGFloat = 0.01) {} }
extension Gesture {
    nonisolated public func onEnded(_ a: @escaping (Value) -> Void) -> _G<Value> { .init() }
    nonisolated public func onChanged(_ a: @escaping (Value) -> Void) -> _G<Value> where Value: Equatable { .init() }
    nonisolated public func updating<S>(_ s: GestureState<S>, body: @escaping (Value, inout S, inout Transaction) -> Void) -> _G<Value> { .init() }
    nonisolated public func simultaneously<O: Gesture>(with: O) -> _G<(Value?, O.Value?)> { .init() }
    nonisolated public func exclusively<O: Gesture>(before: O) -> _G<(Value?, O.Value?)> { .init() }
    nonisolated public func sequenced<O: Gesture>(before: O) -> _G<(Value?, O.Value?)> { .init() }
}
public struct GestureMask: OptionSet, Sendable { public let rawValue: UInt32; public init(rawValue: UInt32) { self.rawValue = rawValue }; public static let none = Self([]), gesture = Self(rawValue: 1), subviews = Self(rawValue: 2), all = Self(rawValue: 3) }

// MARK: Animators
public struct PhaseAnimator<P: Equatable, C: View>: PrimitiveView {
    nonisolated public init<S: Sequence>(_ p: S, @ViewBuilder content: @escaping (P) -> C, animation: @escaping (P) -> Animation? = { _ in .default }) where S.Element == P {}
    nonisolated public init<S: Sequence>(_ p: S, trigger: some Equatable, @ViewBuilder content: @escaping (P) -> C, animation: @escaping (P) -> Animation? = { _ in .default }) where S.Element == P {}
}

public struct LabeledContent<L, C>: PrimitiveView { nonisolated init(standIn: Void) {} }
extension LabeledContent where L: View, C: View { nonisolated public init(@ViewBuilder content: () -> C, @ViewBuilder label: () -> L) { self.init(standIn: ()) } }
extension LabeledContent where L == Text, C: View { nonisolated public init(_ k: LocalizedStringKey, @ViewBuilder content: () -> C) { self.init(standIn: ()) }; @_disfavoredOverload nonisolated public init<S: StringProtocol>(_ k: S, @ViewBuilder content: () -> C) { self.init(standIn: ()) } }
extension LabeledContent where L == Text, C == Text { nonisolated public init<S: StringProtocol>(_ k: LocalizedStringKey, value: S) { self.init(standIn: ()) }; @_disfavoredOverload nonisolated public init<T: StringProtocol, S: StringProtocol>(_ k: T, value: S) { self.init(standIn: ()) }; nonisolated public init<F: FormatStyle>(_ k: LocalizedStringKey, value: F.FormatInput, format: F) where F.FormatInput: Equatable, F.FormatOutput == String { self.init(standIn: ()) } }
public struct PasteButton: PrimitiveView { nonisolated public init(supportedContentTypes: [UTType], payloadAction: @escaping ([NSItemProvider]) -> Void) {} }
extension RangeReplaceableCollection where Self: MutableCollection {
    public mutating func remove(atOffsets o: IndexSet) { var n = 0; self = Self(filter { _ in defer { n += 1 }; return !o.contains(n) }) }
}
extension MutableCollection where Self: RangeReplaceableCollection { public mutating func move(fromOffsets o: IndexSet, toOffset t: Int) { let a = Array(self); let moving = o.map { a[$0] }; var left: [Element] = []; for i in 0...a.count { if i == t { left += moving }; if i < a.count, !o.contains(i) { left.append(a[i]) } }; self = Self(left) } }
