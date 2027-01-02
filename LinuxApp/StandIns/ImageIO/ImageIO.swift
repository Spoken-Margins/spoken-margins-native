@_exported import CoreGraphics
import AppleOnly
public final class CGImageSource: @unchecked Sendable {}
public final class CGImageDestination: @unchecked Sendable {}
public enum CGImageSourceStatus: Int32, Sendable { case statusUnexpectedEOF = -5, statusInvalidData, statusUnknownType, statusReadingHeader, statusIncomplete, statusComplete }
public let kCGImageSourceShouldCache: NSString = "kCGImageSourceShouldCache", kCGImageSourceShouldCacheImmediately: NSString = "kCGImageSourceShouldCacheImmediately", kCGImageSourceCreateThumbnailFromImageAlways: NSString = "kCGImageSourceCreateThumbnailFromImageAlways", kCGImageSourceCreateThumbnailFromImageIfAbsent: NSString = "a", kCGImageSourceCreateThumbnailWithTransform: NSString = "kCGImageSourceCreateThumbnailWithTransform", kCGImageSourceThumbnailMaxPixelSize: NSString = "kCGImageSourceThumbnailMaxPixelSize", kCGImageSourceTypeIdentifierHint: NSString = "h"
public let kCGImagePropertyPixelWidth: NSString = "PixelWidth", kCGImagePropertyPixelHeight: NSString = "PixelHeight", kCGImagePropertyOrientation: NSString = "Orientation", kCGImageDestinationLossyCompressionQuality: NSString = "kCGImageDestinationLossyCompressionQuality", kCGImagePropertyGIFDictionary: NSString = "{GIF}", kCGImagePropertyGIFDelayTime: NSString = "DelayTime", kCGImagePropertyGIFUnclampedDelayTime: NSString = "UnclampedDelayTime"
public let kCGImageAnimationStartIndex: NSString = "s", kCGImageAnimationLoopCount: NSString = "l", kCGImageAnimationDelayTime: NSString = "d"
public func CGImageSourceCreateWithData(_ d: NSData, _ o: NSDictionary?) -> CGImageSource? { AppleOnly.touch("ImageIO"); return nil }
public func CGImageSourceCreateWithURL(_ d: NSURL, _ o: NSDictionary?) -> CGImageSource? { AppleOnly.touch("ImageIO"); return nil }
public func CGImageSourceCreateIncremental(_ o: NSDictionary?) -> CGImageSource { AppleOnly.touch("ImageIO"); return .init() }
public func CGImageSourceGetCount(_ s: CGImageSource) -> Int { 0 }
public func CGImageSourceGetType(_ s: CGImageSource) -> NSString? { nil }
public func CGImageSourceGetStatus(_ s: CGImageSource) -> CGImageSourceStatus { .statusInvalidData }
public func CGImageSourceCreateImageAtIndex(_ s: CGImageSource, _ i: Int, _ o: NSDictionary?) -> CGImage? { nil }
public func CGImageSourceCreateThumbnailAtIndex(_ s: CGImageSource, _ i: Int, _ o: NSDictionary?) -> CGImage? { nil }
public func CGImageSourceCopyPropertiesAtIndex(_ s: CGImageSource, _ i: Int, _ o: NSDictionary?) -> NSDictionary? { nil }
public func CGImageDestinationCreateWithData(_ d: NSMutableData, _ t: NSString, _ n: Int, _ o: NSDictionary?) -> CGImageDestination? { AppleOnly.touch("ImageIO"); return nil }
public func CGImageDestinationAddImage(_ d: CGImageDestination, _ i: CGImage, _ o: NSDictionary?) {}
public func CGImageDestinationFinalize(_ d: CGImageDestination) -> Bool { false }
public func CGAnimateImageDataWithBlock(_ d: NSData, _ o: NSDictionary?, _ b: @escaping (Int, CGImage, UnsafeMutablePointer<Bool>) -> Void) -> Int32 { AppleOnly.touch("ImageIO"); return -1 }
