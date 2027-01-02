@_exported import Foundation
import AppleOnly

public typealias CGFloat = Foundation.CGFloat

// MARK: Geometry. Real arithmetic.
public struct CGVector: Hashable, Sendable {
    public var dx: CGFloat, dy: CGFloat
    public init(dx: CGFloat, dy: CGFloat) { self.dx = dx; self.dy = dy }
    public static let zero = CGVector(dx: 0, dy: 0)
}

public struct CGAffineTransform: Hashable, Sendable {
    public var a, b, c, d, tx, ty: CGFloat
    public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    public init() { self.init(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0) }
    public static let identity = CGAffineTransform()
    public init(scaleX: CGFloat, y: CGFloat) { self.init(a: scaleX, b: 0, c: 0, d: y, tx: 0, ty: 0) }
    public init(translationX: CGFloat, y: CGFloat) { self.init(a: 1, b: 0, c: 0, d: 1, tx: translationX, ty: y) }
    public init(rotationAngle r: CGFloat) { self.init(a: cos(r), b: sin(r), c: -sin(r), d: cos(r), tx: 0, ty: 0) }
    /// self, then `t2`.
    public func concatenating(_ t: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: a * t.a + b * t.c, b: a * t.b + b * t.d, c: c * t.a + d * t.c, d: c * t.b + d * t.d,
                          tx: tx * t.a + ty * t.c + t.tx, ty: tx * t.b + ty * t.d + t.ty)
    }
    public func translatedBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { CGAffineTransform(translationX: x, y: y).concatenating(self) }
    public func scaledBy(x: CGFloat, y: CGFloat) -> CGAffineTransform { CGAffineTransform(scaleX: x, y: y).concatenating(self) }
    public func rotated(by r: CGFloat) -> CGAffineTransform { CGAffineTransform(rotationAngle: r).concatenating(self) }
    public func inverted() -> CGAffineTransform {
        let det = a * d - b * c
        guard det != 0 else { return self }
        return CGAffineTransform(a: d / det, b: -b / det, c: -c / det, d: a / det,
                                 tx: (c * ty - d * tx) / det, ty: (b * tx - a * ty) / det)
    }
    public var isIdentity: Bool { self == .identity }
}
extension CGPoint {
    public func applying(_ t: CGAffineTransform) -> CGPoint { CGPoint(x: t.a * x + t.c * y + t.tx, y: t.b * x + t.d * y + t.ty) }
}
extension CGSize {
    public func applying(_ t: CGAffineTransform) -> CGSize { CGSize(width: t.a * width + t.c * height, height: t.b * width + t.d * height) }
}
extension CGRect {
    public func applying(_ t: CGAffineTransform) -> CGRect {
        let p = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY), CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY)].map { $0.applying(t) }
        let xs = p.map(\.x), ys = p.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

// MARK: Drawing. Nothing is drawn.
public final class CGColorSpace: Hashable, @unchecked Sendable {
    public static let sRGB: CFString = "sRGB", linearSRGB: CFString = "linearSRGB", extendedSRGB: CFString = "extendedSRGB"
    public init?(name: CFString) {}
    init(_ n: Int) {}
    public static func == (a: CGColorSpace, b: CGColorSpace) -> Bool { a === b }
    public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}
public typealias CFString = NSString
public typealias CFData = NSData
public typealias CFDictionary = NSDictionary
public typealias CFURL = NSURL
public typealias CFTypeRef = AnyObject
public typealias CFTimeInterval = Double
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace(0) }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace(1) }

public final class CGColor: Hashable, @unchecked Sendable {
    public let components: [CGFloat]?
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) { components = [red, green, blue, alpha] }
    public init(gray: CGFloat, alpha: CGFloat) { components = [gray, gray, gray, alpha] }
    public var alpha: CGFloat { components?.last ?? 1 }
    public static func == (a: CGColor, b: CGColor) -> Bool { a.components == b.components }
    public func hash(into h: inout Hasher) { h.combine(components) }
}
public enum CGImageAlphaInfo: UInt32, Sendable { case none, premultipliedLast, premultipliedFirst, last, first, noneSkipLast, noneSkipFirst, alphaOnly }
public struct CGBitmapInfo: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let byteOrder32Little = CGBitmapInfo(rawValue: 2 << 12), byteOrder32Big = CGBitmapInfo(rawValue: 4 << 12)
}
public enum CGInterpolationQuality: Int32, Sendable { case `default`, none, low, medium, high }
public enum CGBlendMode: Int32, Sendable { case normal, multiply, screen, overlay, clear, copy, sourceIn, destinationOut }
public enum CGLineCap: Int32, Sendable { case butt, round, square }
public enum CGLineJoin: Int32, Sendable { case miter, round, bevel }
public enum CGPathFillRule: Int, Sendable { case winding, evenOdd }

public final class CGDataProvider: @unchecked Sendable {
    public let data: CFData?
    public init?(data: CFData) { self.data = data }
}
public final class CGImage: @unchecked Sendable {
    public let width: Int, height: Int
    public var bitsPerPixel: Int { 32 }
    public var bytesPerRow: Int { width * 4 }
    public var bitsPerComponent: Int { 8 }
    public var alphaInfo: CGImageAlphaInfo { .premultipliedLast }
    public var bitmapInfo: CGBitmapInfo { [] }
    public var colorSpace: CGColorSpace? { CGColorSpaceCreateDeviceRGB() }
    public var dataProvider: CGDataProvider? { AppleOnly.touch("CGImage pixels"); return nil }
    public init(standInWidth: Int, height: Int) { width = standInWidth; self.height = height }
    public func cropping(to r: CGRect) -> CGImage? { AppleOnly.touch("CGImage pixels"); return CGImage(standInWidth: Int(r.width), height: Int(r.height)) }
}
public class CGPath: @unchecked Sendable {
    public var boundingBox: CGRect { AppleOnly.touch("CGPath"); return .zero }
    public var boundingBoxOfPath: CGRect { boundingBox }
    public init() {}
    public init(rect: CGRect, transform: UnsafePointer<CGAffineTransform>?) {}
    public init(roundedRect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat, transform: UnsafePointer<CGAffineTransform>?) {}
    public func contains(_ p: CGPoint) -> Bool { AppleOnly.touch("CGPath"); return false }
}
public final class CGMutablePath: CGPath, @unchecked Sendable {
    public func move(to: CGPoint) {}
    public func addLine(to: CGPoint) {}
    public func addRect(_ r: CGRect) {}
    public func closeSubpath() {}
}
public final class CGContext: @unchecked Sendable {
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
                 space: CGColorSpace, bitmapInfo: UInt32) { AppleOnly.touch("CGContext") }
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int, bytesPerRow: Int,
                 space: CGColorSpace?, bitmapInfo: CGBitmapInfo) { AppleOnly.touch("CGContext") }
    public init() { AppleOnly.touch("CGContext") }
    public var data: UnsafeMutableRawPointer? { nil }
    public var interpolationQuality: CGInterpolationQuality = .default
    public func draw(_ image: CGImage, in r: CGRect) {}
    public func drawPDFPage(_ page: CGPDFPage) {}
    public func makeImage() -> CGImage? { nil }
    public func setFillColor(_ c: CGColor) {}
    public func setFillColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
    public func setStrokeColor(_ c: CGColor) {}
    public func setLineWidth(_ w: CGFloat) {}
    public func fill(_ r: CGRect) {}
    public func fillEllipse(in r: CGRect) {}
    public func stroke(_ r: CGRect) {}
    public func clear(_ r: CGRect) {}
    public func clip(to r: CGRect) {}
    public func translateBy(x: CGFloat, y: CGFloat) {}
    public func scaleBy(x: CGFloat, y: CGFloat) {}
    public func rotate(by: CGFloat) {}
    public func concatenate(_ t: CGAffineTransform) {}
    public func saveGState() {}
    public func restoreGState() {}
    public func move(to: CGPoint) {}
    public func addLine(to: CGPoint) {}
    public func strokePath() {}
    public func fillPath() {}
    public func beginPath() {}
    public func addPath(_ p: CGPath) {}
    public func setBlendMode(_ m: CGBlendMode) {}
    public func setAlpha(_ a: CGFloat) {}
    public func flush() {}
}

// MARK: PDF. Nothing is parsed.
public final class CGPDFDocument: @unchecked Sendable {
    public init?(_ provider: CGDataProvider) { AppleOnly.touch("CGPDFDocument"); return nil }
    public init?(_ url: CFURL) { AppleOnly.touch("CGPDFDocument"); return nil }
    public var numberOfPages: Int { 0 }
    public var catalog: CGPDFDictionaryRef? { nil }
    public var isEncrypted: Bool { false }
    public var isUnlocked: Bool { true }
    public func page(at: Int) -> CGPDFPage? { nil }
}
public enum CGPDFBox: Int32, Sendable { case mediaBox, cropBox, bleedBox, trimBox, artBox }
public final class CGPDFPage: @unchecked Sendable {
    init() {}
    public var dictionary: CGPDFDictionaryRef? { nil }
    public var rotationAngle: Int32 { 0 }
    public var pageNumber: Int { 1 }
    public var document: CGPDFDocument? { nil }
    public func getBoxRect(_ b: CGPDFBox) -> CGRect { .zero }
}
public typealias CGPDFDictionaryRef = OpaquePointer
public typealias CGPDFStreamRef = OpaquePointer
public typealias CGPDFObjectRef = OpaquePointer
public typealias CGPDFArrayRef = OpaquePointer
public typealias CGPDFStringRef = OpaquePointer
public typealias CGPDFInteger = Int
public typealias CGPDFReal = CGFloat
public enum CGPDFObjectType: Int32, Sendable { case null = 1, boolean, integer, real, name, string, array, dictionary, stream }
public enum CGPDFDataFormat: Int32, Sendable { case raw, jpegEncoded, JPEG2000 }
public func CGPDFDictionaryGetDictionary(_ d: CGPDFDictionaryRef, _ k: UnsafePointer<CChar>, _ v: UnsafeMutablePointer<CGPDFDictionaryRef?>?) -> Bool { false }
public func CGPDFDictionaryGetStream(_ d: CGPDFDictionaryRef, _ k: UnsafePointer<CChar>, _ v: UnsafeMutablePointer<CGPDFStreamRef?>?) -> Bool { false }
public func CGPDFDictionaryGetArray(_ d: CGPDFDictionaryRef, _ k: UnsafePointer<CChar>, _ v: UnsafeMutablePointer<CGPDFArrayRef?>?) -> Bool { false }
public func CGPDFDictionaryGetName(_ d: CGPDFDictionaryRef, _ k: UnsafePointer<CChar>, _ v: UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Bool { false }
public func CGPDFDictionaryGetInteger(_ d: CGPDFDictionaryRef, _ k: UnsafePointer<CChar>, _ v: UnsafeMutablePointer<CGPDFInteger>?) -> Bool { false }
public func CGPDFObjectGetValue(_ o: CGPDFObjectRef, _ t: CGPDFObjectType, _ v: UnsafeMutableRawPointer?) -> Bool { false }
public func CGPDFObjectGetType(_ o: CGPDFObjectRef) -> CGPDFObjectType { .null }
public func CGPDFStreamGetDictionary(_ s: CGPDFStreamRef) -> CGPDFDictionaryRef? { nil }
public func CGPDFStreamCopyData(_ s: CGPDFStreamRef, _ f: UnsafeMutablePointer<CGPDFDataFormat>?) -> CFData? { nil }
public func CGPDFDictionaryApplyBlock(_ d: CGPDFDictionaryRef, _ b: (UnsafePointer<CChar>, CGPDFObjectRef, UnsafeMutableRawPointer?) -> Bool, _ i: UnsafeMutableRawPointer?) {}
