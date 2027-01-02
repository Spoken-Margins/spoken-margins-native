@_exported import AVFoundation
import AppleOnly
public enum SFSpeechRecognizerAuthorizationStatus: Int, Sendable { case notDetermined, denied, restricted, authorized }
public enum SFSpeechRecognitionTaskHint: Int, Sendable { case unspecified, dictation, search, confirmation }
open class SFTranscriptionSegment: NSObject, @unchecked Sendable { public var substring: String { "" }; public var timestamp: TimeInterval { 0 }; public var duration: TimeInterval { 0 }; public var confidence: Float { 0 }; public var substringRange: NSRange { .init() }; public var alternativeSubstrings: [String] { [] } }
open class SFTranscription: NSObject, @unchecked Sendable { public var formattedString: String { "" }; public var segments: [SFTranscriptionSegment] { [] } }
open class SFSpeechRecognitionResult: NSObject, @unchecked Sendable { public var bestTranscription: SFTranscription { .init() }; public var transcriptions: [SFTranscription] { [] }; public var isFinal: Bool { true } }
open class SFSpeechRecognitionRequest: NSObject { open var requiresOnDeviceRecognition = false, shouldReportPartialResults = true, contextualStrings: [String] = [], taskHint = SFSpeechRecognitionTaskHint.unspecified, addsPunctuation = false, customizedLanguageModelStandIn = 0 }
open class SFSpeechURLRecognitionRequest: SFSpeechRecognitionRequest { public init(url: URL) {} }
open class SFSpeechAudioBufferRecognitionRequest: SFSpeechRecognitionRequest { open func append(_ b: AVAudioPCMBuffer) {}; open func endAudio() {} }
open class SFSpeechRecognitionTask: NSObject { open func cancel() {}; open func finish() {}; open var isCancelled: Bool { false } }
open class SFSpeechRecognizer: @unchecked Sendable { public convenience init?() { self.init(locale: .current) }; public init?(locale: Locale) {}; open var isAvailable: Bool { false }; open var supportsOnDeviceRecognition: Bool { get { false } set {} }; open var defaultTaskHint = SFSpeechRecognitionTaskHint.unspecified, queue = OperationQueue.main; open var locale: Locale { .current }; public static func supportedLocales() -> Set<Locale> { [] }; public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus { .notDetermined }; public static func requestAuthorization(_ h: @escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void) { AppleOnly.touch("speech recognition"); h(.denied) }; @discardableResult open func recognitionTask(with: SFSpeechRecognitionRequest, resultHandler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void) -> SFSpeechRecognitionTask { AppleOnly.touch("speech recognition"); return .init() } }
// The iOS 26 transcriber: never available.
public protocol SpeechModule: AnyObject, Sendable {}
public final class SpeechTranscriber: SpeechModule, @unchecked Sendable {
    public struct TranscriptionOption: Hashable, Sendable {}; public enum ReportingOption: Hashable, Sendable { case volatileResults, alternativeTranscriptions, fastResults }; public enum ResultAttributeOption: Hashable, Sendable { case audioTimeRange, transcriptionConfidence }
    public struct Result: Sendable { public let text: AttributedString, range: CMTimeRange, isFinal: Bool; public var resultsFinalizationTime: CMTime { .zero }; public var alternatives: [AttributedString] { [] } }
    public static var isAvailable: Bool { AppleOnly.touch("speech recognition"); return false }; public static func supportedLocale(equivalentTo: Locale) async -> Locale? { nil }; public static var supportedLocales: [Locale] { get async { [] } }; public static var installedLocales: [Locale] { get async { [] } }
    public init(locale: Locale, transcriptionOptions: Set<TranscriptionOption>, reportingOptions: Set<ReportingOption>, attributeOptions: Set<ResultAttributeOption>) {}
    public var results: AsyncThrowingStream<Result, Error> { AsyncThrowingStream { $0.finish() } }
}
public struct AnalyzerInput: @unchecked Sendable { public init(buffer: AVAudioPCMBuffer) {} }
public actor SpeechAnalyzer { public init(modules: [any SpeechModule]) {}; public static func bestAvailableAudioFormat(compatibleWith: [any SpeechModule]) async -> AVAudioFormat? { nil }; public func start(inputSequence: AsyncStream<AnalyzerInput>) async throws {}; public func analyzeSequence(from: AVAudioFile) async throws -> CMTime? { nil }; public func finalizeAndFinish(through: CMTime) async throws {}; public func finalizeAndFinishThroughEndOfInput() async throws {}; public func cancelAndFinishNow() async {} }
public final class AssetInstallationRequest: @unchecked Sendable { public let progress = Progress(totalUnitCount: 1); public func downloadAndInstall() async throws {} }
public enum AssetInventory { public enum Status: Sendable, Comparable { case unsupported, supported, downloading, installed }; public static func status(forModules: [any SpeechModule]) async -> Status { .unsupported }; public static func assetInstallationRequest(supporting: [any SpeechModule]) async throws -> AssetInstallationRequest? { nil } }
extension AttributedString.Runs.Run { public var audioTimeRange: CMTimeRange? { nil } }
