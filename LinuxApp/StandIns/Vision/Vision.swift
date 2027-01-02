@_exported import CoreGraphics
import AppleOnly
public enum VNRequestTextRecognitionLevel: Int, Sendable { case accurate, fast }
open class VNRequest: NSObject {}
open class VNRecognizedText: NSObject { public var string: String { "" }; public var confidence: Float { 0 } }
open class VNRecognizedTextObservation: NSObject { public var boundingBox: CGRect { .zero }; public func topCandidates(_ n: Int) -> [VNRecognizedText] { [] } }
open class VNRecognizeTextRequest: VNRequest { public override init() {}; open var recognitionLevel = VNRequestTextRecognitionLevel.accurate, usesLanguageCorrection = true, automaticallyDetectsLanguage = false, minimumTextHeight: Float = 0, recognitionLanguages: [String] = []; open var results: [VNRecognizedTextObservation]? { nil } }
open class VNImageRequestHandler: NSObject { public init(cgImage: CGImage, options: [String: Any] = [:]) {}; public init(url: URL, options: [String: Any] = [:]) {}; public init(data: Data, options: [String: Any] = [:]) {}; open func perform(_ r: [VNRequest]) throws { AppleOnly.touch("Vision"); throw CocoaError(.featureUnsupported) } }

public struct NormalizedRect: Sendable { public var cgRect: CGRect { .zero } }
public struct NormalizedRegion: Sendable { public var boundingBox: NormalizedRect { .init() } }
public struct DocumentObservation: Sendable {
    public struct Container: Sendable {
        public struct Text: Sendable { public var transcript: String { "" }; public var boundingRegion: NormalizedRegion { .init() } }
        public struct Table: Sendable { public struct Cell: Sendable { public var content: Container { .init() }; public var rowRange: ClosedRange<Int> { 0...0 }; public var columnRange: ClosedRange<Int> { 0...0 } }; public var rows: [[Cell]] { [] }; public var columns: [[Cell]] { [] }; public var boundingRegion: NormalizedRegion { .init() } }
        public var text: Text { .init() }; public var title: Text? { nil }; public var paragraphs: [Text] { [] }; public var tables: [Table] { [] }; public var boundingRegion: NormalizedRegion { .init() }
    }
    public var confidence: Float { 0 }; public var document: Container { .init() }
}
public struct RecognizeDocumentsRequest: Sendable { public struct Barcode: Sendable { public var enabled = true }; public struct TextOptions: Sendable { public var automaticallyDetectLanguage = true, useLanguageCorrection = true }; public var barcodeDetectionOptions = Barcode(), textRecognitionOptions = TextOptions(); public init() {}; public func perform(on: CGImage) async throws -> [DocumentObservation] { AppleOnly.touch("Vision"); return [] } }
