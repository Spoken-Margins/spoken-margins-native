import AppleOnly
// MARK: Layout values
public enum Axis: Int8, CaseIterable, Hashable, Sendable {
    case horizontal, vertical
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8; public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let horizontal = Set(rawValue: 1), vertical = Set(rawValue: 2)
    }
}
public enum Edge: Int8, CaseIterable, Hashable, Sendable {
    case top, leading, bottom, trailing
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8; public init(rawValue: Int8) { self.rawValue = rawValue }
        public init(_ e: Edge) { rawValue = 1 << e.rawValue }
        public static let top = Set(.top), leading = Set(.leading), bottom = Set(.bottom), trailing = Set(.trailing)
        public static let all: Set = [.top, .leading, .bottom, .trailing], horizontal: Set = [.leading, .trailing], vertical: Set = [.top, .bottom]
    }
}
public enum HorizontalEdge: Int8, CaseIterable, Hashable, Sendable {
    case leading, trailing
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8; public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let leading = Set(rawValue: 1), trailing = Set(rawValue: 2), all = Set(rawValue: 3)
    }
}
public enum VerticalEdge: Int8, CaseIterable, Hashable, Sendable {
    case top, bottom
    public struct Set: OptionSet, Sendable {
        public let rawValue: Int8; public init(rawValue: Int8) { self.rawValue = rawValue }
        public static let top = Set(rawValue: 1), bottom = Set(rawValue: 2), all = Set(rawValue: 3)
    }
}
public struct EdgeInsets: Equatable, Sendable {
    public var top, leading, bottom, trailing: CGFloat
    public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) { self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing }
    public init() { self.init(top: 0, leading: 0, bottom: 0, trailing: 0) }
}
public protocol AlignmentID { static func defaultValue(in: ViewDimensions) -> CGFloat }
private enum A: AlignmentID { static func defaultValue(in: ViewDimensions) -> CGFloat { 0 } }
public struct HorizontalAlignment: Equatable, Sendable {
    let n: String
    public init(_ id: any AlignmentID.Type) { n = String(describing: id) }
    init(n: String) { self.n = n }
    public static let leading = Self(n: "l"), center = Self(n: "c"), trailing = Self(n: "t")
    public static let listRowSeparatorLeading = Self(n: "sl"), listRowSeparatorTrailing = Self(n: "st")
}
public struct VerticalAlignment: Equatable, Sendable {
    let n: String
    public init(_ id: any AlignmentID.Type) { n = String(describing: id) }
    init(n: String) { self.n = n }
    public static let top = Self(n: "t"), center = Self(n: "c"), bottom = Self(n: "b"), firstTextBaseline = Self(n: "f"), lastTextBaseline = Self(n: "l")
}
public struct Alignment: Equatable, Sendable {
    public var horizontal: HorizontalAlignment, vertical: VerticalAlignment
    public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) { self.horizontal = horizontal; self.vertical = vertical }
    public static let center = Self(horizontal: .center, vertical: .center), leading = Self(horizontal: .leading, vertical: .center)
    public static let trailing = Self(horizontal: .trailing, vertical: .center), top = Self(horizontal: .center, vertical: .top)
    public static let bottom = Self(horizontal: .center, vertical: .bottom), topLeading = Self(horizontal: .leading, vertical: .top)
    public static let topTrailing = Self(horizontal: .trailing, vertical: .top), bottomLeading = Self(horizontal: .leading, vertical: .bottom)
    public static let bottomTrailing = Self(horizontal: .trailing, vertical: .bottom)
    public static let leadingFirstTextBaseline = Self(horizontal: .leading, vertical: .firstTextBaseline)
    public static let centerFirstTextBaseline = Self(horizontal: .center, vertical: .firstTextBaseline)
}
public struct ViewDimensions: Equatable {
    public var width: CGFloat, height: CGFloat
    public subscript(g: HorizontalAlignment) -> CGFloat { AppleOnly.touch("ViewDimensions"); return 0 }
    public subscript(g: VerticalAlignment) -> CGFloat { AppleOnly.touch("ViewDimensions"); return 0 }
    public subscript(explicit g: HorizontalAlignment) -> CGFloat? { nil }
    public subscript(explicit g: VerticalAlignment) -> CGFloat? { nil }
}
public struct UnitPoint: Hashable, Sendable {
    public var x: CGFloat, y: CGFloat
    public init(x: CGFloat, y: CGFloat) { self.x = x; self.y = y }
    public init() { x = 0; y = 0 }
    public static let zero = Self(x: 0, y: 0), center = Self(x: 0.5, y: 0.5), leading = Self(x: 0, y: 0.5), trailing = Self(x: 1, y: 0.5)
    public static let top = Self(x: 0.5, y: 0), bottom = Self(x: 0.5, y: 1), topLeading = Self(x: 0, y: 0), topTrailing = Self(x: 1, y: 0)
    public static let bottomLeading = Self(x: 0, y: 1), bottomTrailing = Self(x: 1, y: 1)
}
public struct Angle: Hashable, Comparable, Sendable {
    public var radians: Double
    public var degrees: Double { get { radians * 180 / .pi } set { radians = newValue * .pi / 180 } }
    public init() { radians = 0 }
    public init(radians: Double) { self.radians = radians }
    public init(degrees: Double) { radians = degrees * .pi / 180 }
    public static let zero = Angle()
    public static func degrees(_ d: Double) -> Angle { .init(degrees: d) }
    public static func radians(_ r: Double) -> Angle { .init(radians: r) }
    public static func < (a: Angle, b: Angle) -> Bool { a.radians < b.radians }
}
public enum TextAlignment: Hashable, CaseIterable, Sendable { case leading, center, trailing }
public enum ContentMode: Hashable, CaseIterable, Sendable { case fit, fill }
public enum ControlSize: Hashable, CaseIterable, Sendable { case mini, small, regular, large, extraLarge }
public enum Visibility: Hashable, CaseIterable, Sendable { case automatic, visible, hidden }
public enum RoundedCornerStyle: Hashable, Sendable { case circular, continuous }
public enum BlendMode: Hashable, Sendable { case normal, multiply, screen, overlay, plusLighter, destinationOut }

public struct ProposedViewSize: Equatable, Sendable {
    public var width: CGFloat?, height: CGFloat?
    public init(width: CGFloat?, height: CGFloat?) { self.width = width; self.height = height }
    public init(_ s: CGSize) { width = s.width; height = s.height }
    public static let zero = Self(width: 0, height: 0), unspecified = Self(width: nil, height: nil), infinity = Self(width: .infinity, height: .infinity)
    public func replacingUnspecifiedDimensions(by s: CGSize = CGSize(width: 10, height: 10)) -> CGSize { CGSize(width: width ?? s.width, height: height ?? s.height) }
}
public struct ViewSpacing: Sendable { public init() {}; public func distance(to: ViewSpacing, along: Axis) -> CGFloat { AppleOnly.touch("ViewSpacing"); return 8 } }
public protocol LayoutValueKey { associatedtype Value; static var defaultValue: Value { get } }
public struct LayoutSubview: Equatable {
    public static func == (a: Self, b: Self) -> Bool { true }
    public var priority: Double { 0 }
    public var spacing: ViewSpacing { .init() }
    public subscript<K: LayoutValueKey>(k: K.Type) -> K.Value { K.defaultValue }
    public func sizeThatFits(_ p: ProposedViewSize) -> CGSize { AppleOnly.touch("Layout"); return .zero }
    public func dimensions(in p: ProposedViewSize) -> ViewDimensions { AppleOnly.touch("Layout"); return .init(width: 0, height: 0) }
    public func place(at: CGPoint, anchor: UnitPoint = .topLeading, proposal: ProposedViewSize) { AppleOnly.touch("Layout") }
}
public struct LayoutSubviews: RandomAccessCollection, Equatable {
    public typealias SubSequence = Slice<Self>
    public var startIndex: Int { 0 }
    public var endIndex: Int { 0 }
    public subscript(i: Int) -> LayoutSubview { LayoutSubview() }
}
@MainActor @preconcurrency public protocol _LayoutIsolation {}
public protocol Layout: Animatable, Sendable {
    associatedtype Cache = Void
    typealias Subviews = LayoutSubviews
    nonisolated func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize
    nonisolated func placeSubviews(in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache)
    nonisolated func makeCache(subviews: Subviews) -> Cache
    nonisolated func updateCache(_ c: inout Cache, subviews: Subviews)
    nonisolated func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing
    nonisolated func explicitAlignment(of: HorizontalAlignment, in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat?
    nonisolated func explicitAlignment(of: VerticalAlignment, in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat?
}
extension Layout where Cache == Void { public func makeCache(subviews: Subviews) {} }
extension Layout {
    public func updateCache(_ c: inout Cache, subviews: Subviews) { c = makeCache(subviews: subviews) }
    public func spacing(subviews: Subviews, cache: inout Cache) -> ViewSpacing { .init() }
    public func explicitAlignment(of: HorizontalAlignment, in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }
    public func explicitAlignment(of: VerticalAlignment, in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? { nil }
    nonisolated public func callAsFunction<V: View>(@ViewBuilder _ c: () -> V) -> some View { EmptyView() }
}
public protocol _StandInLayout: Layout where Cache == Void {}
extension _StandInLayout {
    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize { AppleOnly.touch("Layout"); return .zero }
    public func placeSubviews(in: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) { AppleOnly.touch("Layout") }
}
public struct AnyLayout: _StandInLayout { public init<L: Layout>(_ l: L) {} }
public struct HStackLayout: _StandInLayout {
    public var alignment: VerticalAlignment, spacing: CGFloat?
    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) { self.alignment = alignment; self.spacing = spacing }
}
public struct VStackLayout: _StandInLayout {
    public var alignment: HorizontalAlignment, spacing: CGFloat?
    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil) { self.alignment = alignment; self.spacing = spacing }
}
public struct ZStackLayout: _StandInLayout { public init(alignment: Alignment = .center) {} }

// MARK: Coordinate spaces and geometry
public protocol CoordinateSpaceProtocol { var coordinateSpace: CoordinateSpace { get } }
public enum CoordinateSpace: Hashable { case global, local; case named(AnyHashable) }
public struct NamedCoordinateSpace: CoordinateSpaceProtocol, Equatable { let n: AnyHashable; public var coordinateSpace: CoordinateSpace { .named(n) } }
public struct GlobalCoordinateSpace: CoordinateSpaceProtocol { public init() {}; public var coordinateSpace: CoordinateSpace { .global } }
public struct LocalCoordinateSpace: CoordinateSpaceProtocol { public init() {}; public var coordinateSpace: CoordinateSpace { .local } }
extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    public static func named(_ n: some Hashable) -> Self { .init(n: AnyHashable(n)) }
    public static func scrollView(axis: Axis) -> Self { .init(n: "scrollView") }
    public static var scrollView: Self { .init(n: "scrollView") }
}
extension CoordinateSpaceProtocol where Self == GlobalCoordinateSpace { public static var global: Self { .init() } }
extension CoordinateSpaceProtocol where Self == LocalCoordinateSpace { public static var local: Self { .init() } }
public struct Anchor<V> {}
public struct GeometryProxy: Sendable {
    public var size: CGSize { AppleOnly.touch("GeometryProxy"); return .zero }
    public var safeAreaInsets: EdgeInsets { .init() }
    public subscript<T>(a: Anchor<T>) -> T { fatalError() }
    public func frame(in: some CoordinateSpaceProtocol) -> CGRect { AppleOnly.touch("GeometryProxy"); return .zero }
    public func bounds(of: NamedCoordinateSpace) -> CGRect? { nil }
}
public struct ScrollGeometry: Equatable, Sendable {
    public var contentOffset: CGPoint, contentSize: CGSize, contentInsets: EdgeInsets, containerSize: CGSize
    public init(contentOffset: CGPoint, contentSize: CGSize, contentInsets: EdgeInsets, containerSize: CGSize) {
        self.contentOffset = contentOffset; self.contentSize = contentSize; self.contentInsets = contentInsets; self.containerSize = containerSize
    }
    public var bounds: CGRect { CGRect(origin: contentOffset, size: containerSize) }
    public var visibleRect: CGRect { bounds }
}
public enum ScrollPhase: Equatable, Sendable { case idle, tracking, interacting, decelerating, animating; public var isScrolling: Bool { self != .idle } }
public struct ScrollPhaseChangeContext { public let geometry: ScrollGeometry; public let velocity: CGVector? }

// MARK: Color and shape styles
public protocol ShapeStyle: Sendable { associatedtype Resolved = Never }
public struct Color: ShapeStyle, PrimitiveView, Hashable, Sendable {
    public enum RGBColorSpace: Hashable, Sendable { case sRGB, sRGBLinear, displayP3 }
    public struct Resolved: Hashable, Sendable { public var red, green, blue, opacity: Float }
    let key: String
    nonisolated init(key: String) { self.key = key }
    nonisolated public init(_ s: RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) { key = "\(red),\(green),\(blue),\(opacity)" }
    nonisolated public init(_ s: RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) { key = "\(white),\(white),\(white),\(opacity)" }
    nonisolated public init(hue: Double, saturation: Double, brightness: Double, opacity: Double = 1) { key = "hsb\(hue),\(saturation),\(brightness),\(opacity)" }
    nonisolated public init(_ name: String, bundle: Bundle? = nil) { key = "asset:\(name)" }
    nonisolated public init(cgColor: CGColor) { key = "cg:\(cgColor.components ?? [])" }
    nonisolated public static var accentColor: Color { .init(key: "accent") }
    nonisolated public static func named(_ n: String) -> Color { .init(key: n) }
    nonisolated public static var red: Color { named("red") }
    nonisolated public static var orange: Color { named("orange") }
    nonisolated public static var yellow: Color { named("yellow") }
    nonisolated public static var green: Color { named("green") }
    nonisolated public static var mint: Color { named("mint") }
    nonisolated public static var teal: Color { named("teal") }
    nonisolated public static var cyan: Color { named("cyan") }
    nonisolated public static var blue: Color { named("blue") }
    nonisolated public static var indigo: Color { named("indigo") }
    nonisolated public static var purple: Color { named("purple") }
    nonisolated public static var pink: Color { named("pink") }
    nonisolated public static var brown: Color { named("brown") }
    nonisolated public static var white: Color { named("white") }
    nonisolated public static var gray: Color { named("gray") }
    nonisolated public static var black: Color { named("black") }
    nonisolated public static var clear: Color { named("clear") }
    nonisolated public static var primary: Color { named("primary") }
    nonisolated public static var secondary: Color { named("secondary") }
    nonisolated public func opacity(_ o: Double) -> Color { .init(key: "\(key)@\(o)") }
    nonisolated public func mix(with c: Color, by f: Double) -> Color { .init(key: "\(key)~\(c.key)*\(f)") }
    nonisolated public var gradient: AnyGradient { .init() }
    nonisolated public var cgColor: CGColor? { nil }
    nonisolated public func resolve(in e: EnvironmentValues) -> Resolved { AppleOnly.touch("Color.resolve"); return .init(red: 0, green: 0, blue: 0, opacity: 1) }
}
public struct AnyGradient: ShapeStyle {}
public struct Gradient: ShapeStyle, Equatable {
    public struct Stop: Equatable, Sendable { public var color: Color, location: CGFloat; public init(color: Color, location: CGFloat) { self.color = color; self.location = location } }
    public var stops: [Stop]
    public init(colors: [Color]) { stops = colors.map { .init(color: $0, location: 0) } }
    public init(stops: [Stop]) { self.stops = stops }
}
public struct LinearGradient: ShapeStyle, PrimitiveView {
    nonisolated public init(colors: [Color], startPoint: UnitPoint, endPoint: UnitPoint) {}
    nonisolated public init(stops: [Gradient.Stop], startPoint: UnitPoint, endPoint: UnitPoint) {}
    nonisolated public init(gradient: Gradient, startPoint: UnitPoint, endPoint: UnitPoint) {}
}
public struct RadialGradient: ShapeStyle, PrimitiveView {
    nonisolated public init(colors: [Color], center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {}
    nonisolated public init(gradient: Gradient, center: UnitPoint, startRadius: CGFloat, endRadius: CGFloat) {}
}
public struct AngularGradient: ShapeStyle, PrimitiveView { nonisolated public init(colors: [Color], center: UnitPoint, startAngle: Angle = .zero, endAngle: Angle = .zero) {} }
public struct Material: ShapeStyle { public static let regular = Self(), thick = Self(), thin = Self(), ultraThin = Self(), ultraThick = Self(), bar = Self() }
public struct HierarchicalShapeStyle: ShapeStyle { public static let primary = Self(), secondary = Self(), tertiary = Self(), quaternary = Self(), quinary = Self() }
public struct TintShapeStyle: ShapeStyle { public init() {} }
public struct BackgroundStyle: ShapeStyle { public init() {} }
public struct ForegroundStyle: ShapeStyle { public init() {} }
public struct SelectionShapeStyle: ShapeStyle { public init() {} }
public struct SeparatorShapeStyle: ShapeStyle { public init() {} }
public struct PlaceholderTextShapeStyle: ShapeStyle { public init() {} }
public struct FillShapeStyle: ShapeStyle { public init() {} }
public struct AnyShapeStyle: ShapeStyle { public init<S: ShapeStyle>(_ s: S) {} }
public struct _OpacityStyle<S: ShapeStyle>: ShapeStyle {}
extension ShapeStyle where Self == Color {
    public static var red: Color { .named("red") }
    public static var orange: Color { .named("orange") }
    public static var yellow: Color { .named("yellow") }
    public static var green: Color { .named("green") }
    public static var mint: Color { .named("mint") }
    public static var teal: Color { .named("teal") }
    public static var cyan: Color { .named("cyan") }
    public static var blue: Color { .named("blue") }
    public static var indigo: Color { .named("indigo") }
    public static var purple: Color { .named("purple") }
    public static var pink: Color { .named("pink") }
    public static var brown: Color { .named("brown") }
    public static var white: Color { .named("white") }
    public static var gray: Color { .named("gray") }
    public static var black: Color { .named("black") }
    public static var clear: Color { .named("clear") }
}
extension ShapeStyle where Self == HierarchicalShapeStyle {
    public static var primary: Self { .primary }
    public static var secondary: Self { .secondary }
    public static var tertiary: Self { .tertiary }
    public static var quaternary: Self { .quaternary }
    public static var quinary: Self { .quinary }
}
extension ShapeStyle where Self == Material {
    public static var regularMaterial: Self { .regular }
    public static var thickMaterial: Self { .thick }
    public static var thinMaterial: Self { .thin }
    public static var ultraThinMaterial: Self { .ultraThin }
    public static var ultraThickMaterial: Self { .ultraThick }
    public static var bar: Self { .bar }
}
extension ShapeStyle where Self == TintShapeStyle { public static var tint: Self { .init() } }
extension ShapeStyle where Self == BackgroundStyle { public static var background: Self { .init() } }
extension ShapeStyle where Self == ForegroundStyle { public static var foreground: Self { .init() } }
extension ShapeStyle where Self == SelectionShapeStyle { public static var selection: Self { .init() } }
extension ShapeStyle where Self == SeparatorShapeStyle { public static var separator: Self { .init() } }
extension ShapeStyle where Self == PlaceholderTextShapeStyle { public static var placeholder: Self { .init() } }
extension ShapeStyle where Self == FillShapeStyle { public static var fill: Self { .init() } }
extension ShapeStyle where Self == LinearGradient {
    public static func linearGradient(colors: [Color], startPoint: UnitPoint, endPoint: UnitPoint) -> Self { .init(colors: colors, startPoint: startPoint, endPoint: endPoint) }
}
extension ShapeStyle {
    @_disfavoredOverload public func opacity(_ o: Double) -> some ShapeStyle { _OpacityStyle<Self>() }
    public var secondary: some ShapeStyle { _OpacityStyle<Self>() }
    public var tertiary: some ShapeStyle { _OpacityStyle<Self>() }
    public func shadow(_ s: ShadowStyle) -> some ShapeStyle { _OpacityStyle<Self>() }
}
public struct ShadowStyle: Sendable { public static func drop(color: Color = .black, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> Self { .init() } }

// MARK: Font
public struct Font: Hashable, Sendable {
    let key: String
    init(_ k: String) { key = k }
    public enum TextStyle: CaseIterable, Hashable, Sendable { case largeTitle, title, title2, title3, headline, subheadline, body, callout, footnote, caption, caption2 }
    public enum Design: Hashable, Sendable { case `default`, serif, rounded, monospaced }
    public enum Leading: Hashable, Sendable { case standard, tight, loose }
    public struct Width: Hashable, Sendable { public var value: CGFloat; public init(_ v: CGFloat) { value = v }; public static let compressed = Self(-1), condensed = Self(-0.5), standard = Self(0), expanded = Self(1) }
    public struct Weight: Hashable, Sendable {
        let v: Int
        public static let ultraLight = Self(v: 1), thin = Self(v: 2), light = Self(v: 3), regular = Self(v: 4), medium = Self(v: 5)
        public static let semibold = Self(v: 6), bold = Self(v: 7), heavy = Self(v: 8), black = Self(v: 9)
    }
    public static let largeTitle = Font("largeTitle"), title = Font("title"), title2 = Font("title2"), title3 = Font("title3"), headline = Font("headline")
    public static let subheadline = Font("subheadline"), body = Font("body"), callout = Font("callout"), footnote = Font("footnote")
    public static let caption = Font("caption"), caption2 = Font("caption2")
    public static func system(_ s: TextStyle, design: Design? = nil, weight: Weight? = nil) -> Font { .init("\(s)\(design as Any)\(weight as Any)") }
    public static func system(size: CGFloat, weight: Weight? = nil, design: Design? = nil) -> Font { .init("\(size)\(design as Any)\(weight as Any)") }
    public static func custom(_ n: String, size: CGFloat) -> Font { .init("\(n)\(size)") }
    public static func custom(_ n: String, size: CGFloat, relativeTo: TextStyle) -> Font { .init("\(n)\(size)\(relativeTo)") }
    public static func custom(_ n: String, fixedSize: CGFloat) -> Font { .init("\(n)\(fixedSize)") }
    public func weight(_ w: Weight) -> Font { .init("\(key)w\(w.v)") }
    public func bold() -> Font { .init(key + "b") }
    public func italic() -> Font { .init(key + "i") }
    public func monospaced() -> Font { .init(key + "m") }
    public func monospacedDigit() -> Font { .init(key + "d") }
    public func leading(_ l: Leading) -> Font { .init("\(key)l\(l)") }
    public func width(_ w: Width) -> Font { .init("\(key)w\(w)") }
    public func smallCaps() -> Font { self }
    public func scaled(by f: CGFloat) -> Font { .init("\(key)*\(f)") }
}

// MARK: Shapes
public struct StrokeStyle: Equatable, Sendable {
    public var lineWidth: CGFloat, dash: [CGFloat]
    public init(lineWidth: CGFloat = 1, lineCap: CGLineCap = .butt, lineJoin: CGLineJoin = .miter, miterLimit: CGFloat = 10, dash: [CGFloat] = [], dashPhase: CGFloat = 0) { self.lineWidth = lineWidth; self.dash = dash }
}
public struct FillStyle: Equatable, Sendable { public init(eoFill: Bool = false, antialiased: Bool = true) {} }
public struct Path: Equatable, Sendable {
    public init() {}
    public init(_ r: CGRect) {}
    public init(_ p: CGPath) {}
    public init(roundedRect: CGRect, cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {}
    public init(roundedRect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {}
    public init(ellipseIn: CGRect) {}
    public init(_ b: (inout Path) -> Void) { b(&self) }
    public var boundingRect: CGRect { AppleOnly.touch("Path"); return .zero }
    public var isEmpty: Bool { AppleOnly.touch("Path"); return true }
    public var cgPath: CGPath { CGPath() }
    public var currentPoint: CGPoint? { nil }
    public func contains(_ p: CGPoint, eoFill: Bool = false) -> Bool { AppleOnly.touch("Path"); return false }
    public mutating func move(to: CGPoint) {}
    public mutating func addLine(to: CGPoint) {}
    public mutating func addLines(_ p: [CGPoint]) {}
    public mutating func addQuadCurve(to: CGPoint, control: CGPoint) {}
    public mutating func addCurve(to: CGPoint, control1: CGPoint, control2: CGPoint) {}
    public mutating func addRect(_ r: CGRect, transform: CGAffineTransform = .identity) {}
    public mutating func addRects(_ r: [CGRect]) {}
    public mutating func addRoundedRect(in r: CGRect, cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {}
    public mutating func addEllipse(in r: CGRect) {}
    public mutating func addArc(center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle, clockwise: Bool) {}
    public mutating func addPath(_ p: Path) {}
    public mutating func closeSubpath() {}
    public func applying(_ t: CGAffineTransform) -> Path { self }
    public func offsetBy(dx: CGFloat, dy: CGFloat) -> Path { self }
    public func trimmedPath(from: CGFloat, to: CGFloat) -> Path { self }
    public func strokedPath(_ s: StrokeStyle) -> Path { self }
}
extension Path: Shape { public func path(in: CGRect) -> Path { self } }
public protocol Shape: Animatable, View, Sendable { nonisolated func path(in: CGRect) -> Path }
extension Shape { public var body: some View { EmptyView() } }
public protocol InsettableShape: Shape { associatedtype InsetShape: InsettableShape; nonisolated func inset(by: CGFloat) -> InsetShape }
public protocol _SimpleShape: InsettableShape where InsetShape == Self {}
extension _SimpleShape { nonisolated public func inset(by: CGFloat) -> Self { self }; nonisolated public func path(in r: CGRect) -> Path { Path(r) } }
public struct Rectangle: _SimpleShape { nonisolated public init() {} }
public struct Circle: _SimpleShape { nonisolated public init() {} }
public struct Ellipse: _SimpleShape { nonisolated public init() {} }
public struct Capsule: _SimpleShape { nonisolated public init(style: RoundedCornerStyle = .continuous) {} }
public struct RoundedRectangle: _SimpleShape {
    nonisolated public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {}
    nonisolated public init(cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {}
}
public struct UnevenRoundedRectangle: _SimpleShape {
    nonisolated public init(topLeadingRadius: CGFloat = 0, bottomLeadingRadius: CGFloat = 0, bottomTrailingRadius: CGFloat = 0, topTrailingRadius: CGFloat = 0, style: RoundedCornerStyle = .continuous) {}
}
public struct ContainerRelativeShape: _SimpleShape { nonisolated public init() {} }
public struct AnyShape: Shape { nonisolated public init<S: Shape>(_ s: S) {}; nonisolated public func path(in r: CGRect) -> Path { Path(r) } }
public struct _DerivedShape: _SimpleShape {}
extension Shape where Self == Rectangle { nonisolated public static var rect: Self { .init() } }
extension Shape where Self == Circle { nonisolated public static var circle: Self { .init() } }
extension Shape where Self == Capsule { nonisolated public static var capsule: Self { .init() } }
extension Shape where Self == RoundedRectangle { nonisolated public static func rect(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) -> Self { .init(cornerRadius: cornerRadius) } }
extension Shape {
    nonisolated public func fill<S: ShapeStyle>(_ s: S, style: FillStyle = FillStyle()) -> some View { _ShapeView() }
    nonisolated public func fill(style: FillStyle = FillStyle()) -> some View { _ShapeView() }
    nonisolated public func stroke<S: ShapeStyle>(_ s: S, style: StrokeStyle, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
    nonisolated public func stroke<S: ShapeStyle>(_ s: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
    nonisolated public func stroke(style: StrokeStyle) -> _DerivedShape { .init() }
    nonisolated public func stroke(lineWidth: CGFloat = 1) -> _DerivedShape { .init() }
    nonisolated public func trim(from: CGFloat = 0, to: CGFloat = 1) -> _DerivedShape { .init() }
    nonisolated public func rotation(_ a: Angle, anchor: UnitPoint = .center) -> _DerivedShape { .init() }
    nonisolated public func scale(_ s: CGFloat, anchor: UnitPoint = .center) -> _DerivedShape { .init() }
    nonisolated public func size(_ s: CGSize) -> _DerivedShape { .init() }
    nonisolated public func size(width: CGFloat, height: CGFloat) -> _DerivedShape { .init() }
    nonisolated public func offset(x: CGFloat = 0, y: CGFloat = 0) -> _DerivedShape { .init() }
}
extension InsettableShape {
    nonisolated public func strokeBorder<S: ShapeStyle>(_ s: S, style: StrokeStyle, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
    nonisolated public func strokeBorder<S: ShapeStyle>(_ s: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
    nonisolated public func strokeBorder(style: StrokeStyle, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
    nonisolated public func strokeBorder(lineWidth: CGFloat = 1, antialiased: Bool = true) -> _ShapeView { _ShapeView() }
}
public struct _ShapeView: PrimitiveView {
    nonisolated init() {}
    nonisolated public func fill<S: ShapeStyle>(_ s: S, style: FillStyle = FillStyle()) -> _ShapeView { self }
    nonisolated public func stroke<S: ShapeStyle>(_ s: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> _ShapeView { self }
    nonisolated public func strokeBorder<S: ShapeStyle>(_ s: S, lineWidth: CGFloat = 1, antialiased: Bool = true) -> _ShapeView { self }
}

// MARK: Canvas
public struct GraphicsContext {
    public struct Shading { public static func color(_ c: Color) -> Self { .init() }; public static func style<S: ShapeStyle>(_ s: S) -> Self { .init() } }
    public struct ResolvedText { public func measure(in: CGSize) -> CGSize { AppleOnly.touch("Canvas"); return .zero } }
    public struct ResolvedImage { public var size: CGSize { .zero }; public var shading: Shading? }
    public var opacity = 1.0, blendMode = BlendMode.normal, environment = EnvironmentValues()
    public func fill(_ p: Path, with: Shading, style: FillStyle = FillStyle()) {}
    public func stroke(_ p: Path, with: Shading, style: StrokeStyle) {}
    public func stroke(_ p: Path, with: Shading, lineWidth: CGFloat = 1) {}
    public func resolve(_ t: Text) -> ResolvedText { .init() }
    public func resolve(_ t: Image) -> ResolvedImage { .init() }
    public func draw(_ t: Text, at: CGPoint, anchor: UnitPoint = .center) {}
    public func draw(_ t: ResolvedText, at: CGPoint, anchor: UnitPoint = .center) {}
    public func draw(_ t: Image, in: CGRect) {}
    public func draw(_ t: ResolvedImage, in: CGRect) {}; public func draw(_ t: ResolvedImage, at: CGPoint, anchor: UnitPoint = .center) {}
    public mutating func translateBy(x: CGFloat, y: CGFloat) {}
    public mutating func scaleBy(x: CGFloat, y: CGFloat) {}
    public mutating func rotate(by: Angle) {}
    public mutating func clip(to: Path) {}
    public func drawLayer(content: (inout GraphicsContext) throws -> Void) rethrows { var c = self; try content(&c) }
}
public struct Canvas: PrimitiveView {
    nonisolated public init(opaque: Bool = false, rendersAsynchronously: Bool = false, renderer: @escaping (inout GraphicsContext, CGSize) -> Void) {}
}
