@_exported import CoreGraphics
public func CACurrentMediaTime() -> Double { ProcessInfo.processInfo.systemUptime }
public struct CACornerCurve: Hashable, Sendable { public static let circular = Self(), continuous = Self() }
public struct CACornerMask: OptionSet, Sendable { public let rawValue: UInt; public init(rawValue: UInt) { self.rawValue = rawValue }; public static let layerMinXMinYCorner = Self(rawValue: 1), layerMaxXMinYCorner = Self(rawValue: 2), layerMinXMaxYCorner = Self(rawValue: 4), layerMaxXMaxYCorner = Self(rawValue: 8) }
open class CALayer: NSObject {
    public override init() {}
    public init(layer: Any) {}
    open var frame = CGRect.zero, bounds = CGRect.zero, position = CGPoint.zero, anchorPoint = CGPoint(x: 0.5, y: 0.5), zPosition: CGFloat = 0
    open var opacity: Float = 1, isHidden = false, masksToBounds = false, cornerRadius: CGFloat = 0, cornerCurve = CACornerCurve.circular, maskedCorners: CACornerMask = []
    open var backgroundColor: CGColor?, borderColor: CGColor?, borderWidth: CGFloat = 0, shadowColor: CGColor?, shadowOpacity: Float = 0, shadowRadius: CGFloat = 0, shadowOffset = CGSize.zero
    open var contents: Any?, contentsScale: CGFloat = 1, contentsGravity = "", mask: CALayer?, transform = CATransform3DIdentity, name: String?, speed: Float = 1, timeOffset = 0.0, beginTime = 0.0
    open private(set) weak var superlayer: CALayer?
    open var sublayers: [CALayer]?
    open func addSublayer(_ l: CALayer) { sublayers = (sublayers ?? []) + [l]; l.superlayer = self }
    open func insertSublayer(_ l: CALayer, at: UInt32) { addSublayer(l) }
    open func removeFromSuperlayer() { superlayer?.sublayers?.removeAll { $0 === self }; superlayer = nil }
    open func setAffineTransform(_ t: CGAffineTransform) {}
    open func affineTransform() -> CGAffineTransform { .identity }
    open func add(_ a: CAAnimation, forKey: String?) {}
    open func removeAnimation(forKey: String) {}
    open func removeAllAnimations() {}
    open func animation(forKey: String) -> CAAnimation? { nil }
    open func animationKeys() -> [String]? { nil }
    open func presentation() -> Self? { nil }
    open func setNeedsDisplay() {}
    open func setNeedsLayout() {}
    open func layoutIfNeeded() {}
    open func layoutSublayers() {}
    open func render(in: CGContext) {}
    open func convert(_ r: CGRect, to: CALayer?) -> CGRect { r }
    open func convert(_ r: CGRect, from: CALayer?) -> CGRect { r }
    open func convertTime(_ t: Double, from: CALayer?) -> Double { t }
}
public struct CATransform3D: Equatable, Sendable { public init() {} }
public let CATransform3DIdentity = CATransform3D()
public struct CAShapeLayerLineCap: Hashable, Sendable { public static let round = Self(), butt = Self(), square = Self() }
public struct CAShapeLayerLineJoin: Hashable, Sendable { public static let round = Self(), bevel = Self(), miter = Self() }
public struct CAShapeLayerFillRule: Hashable, Sendable { public static let evenOdd = Self(), nonZero = Self() }
open class CAShapeLayer: CALayer { open var path: CGPath?, fillColor: CGColor?, strokeColor: CGColor?, lineWidth: CGFloat = 1, strokeStart: CGFloat = 0, strokeEnd: CGFloat = 1, lineCap = CAShapeLayerLineCap.butt, lineJoin = CAShapeLayerLineJoin.miter, fillRule = CAShapeLayerFillRule.nonZero, lineDashPattern: [NSNumber]?, lineDashPhase: CGFloat = 0, miterLimit: CGFloat = 10 }
public struct CATextLayerAlignmentMode: Hashable, Sendable { public static let left = Self(), center = Self(), right = Self() }
open class CATextLayer: CALayer { open var string: Any?, font: AnyObject?, fontSize: CGFloat = 12, foregroundColor: CGColor?, alignmentMode = CATextLayerAlignmentMode.left, isWrapped = false }
open class CAGradientLayer: CALayer { open var colors: [Any]?, locations: [NSNumber]? }
public struct CAMediaTimingFunctionName: Hashable, Sendable { public static let linear = Self(), easeIn = Self(), easeOut = Self(), easeInEaseOut = Self(), `default` = Self() }
public struct CAMediaTimingFillMode: Hashable, Sendable { public static let forwards = Self(), backwards = Self(), both = Self(), removed = Self() }
open class CAMediaTimingFunction: NSObject { public init(name: CAMediaTimingFunctionName) {}; public init(controlPoints: Float, _ b: Float, _ c: Float, _ d: Float) {} }
public protocol CAAnimationDelegate: AnyObject {}
open class CAAnimation: NSObject { open var duration = 0.0, beginTime = 0.0, repeatCount: Float = 0, autoreverses = false, isRemovedOnCompletion = true, fillMode = CAMediaTimingFillMode.removed, timingFunction: CAMediaTimingFunction?, delegate: CAAnimationDelegate?, timeOffset = 0.0, speed: Float = 1 }
open class CAPropertyAnimation: CAAnimation { public init(keyPath: String?) {} }
open class CABasicAnimation: CAPropertyAnimation { open var fromValue: Any?, toValue: Any?, byValue: Any? }
open class CAKeyframeAnimation: CAPropertyAnimation { open var values: [Any]?, keyTimes: [NSNumber]?, path: CGPath?, timingFunctions: [CAMediaTimingFunction]? }
open class CAAnimationGroup: CAAnimation { open var animations: [CAAnimation]? }
open class CATransaction: NSObject {
    public static func begin() {}; public static func commit() {}; public static func flush() {}
    public static func setDisableActions(_ b: Bool) {}; public static func setAnimationDuration(_ d: Double) {}
    public static func setCompletionBlock(_ b: (() -> Void)?) { b?() }
}
open class CADisplayLink: NSObject { open var isPaused = false, timestamp = 0.0, targetTimestamp = 0.0, duration = 0.0; open func invalidate() {}
    public init(target: Any, selector: Selector) {}
    open func add(to: RunLoop, forMode: RunLoop.Mode) {} }
public struct Selector: Hashable, ExpressibleByStringLiteral, Sendable { let n: String; public init(_ s: String) { n = s }; public init(stringLiteral s: String) { n = s } }
