// Apple's on-device model is never there on Linux, and says so the way an unsupported phone does.
@_exported import Foundation
import AppleOnly
public protocol Generable: Sendable {}
extension String: Generable {}
public final class SystemLanguageModel: @unchecked Sendable {
    public enum Availability: Equatable, Sendable { public enum UnavailableReason: Equatable, Sendable { case deviceNotEligible, appleIntelligenceNotEnabled, modelNotReady }; case available, unavailable(UnavailableReason) }
    public struct UseCase: Sendable { public static let general = Self(), contentTagging = Self() }; public struct Guardrails: Sendable { public static let `default` = Self(), permissiveContentTransformations = Self() }
    public static let `default` = SystemLanguageModel(); public init(useCase: UseCase = .general, guardrails: Guardrails = .default) {}
    public var availability: Availability { AppleOnly.touch("FoundationModels"); return .unavailable(.deviceNotEligible) }; public var isAvailable: Bool { false }; public var contextSize: Int { 4096 }
}
public struct GenerationOptions: Sendable { public struct SamplingMode: Sendable { public static let greedy = Self(); public static func random(top: Int, seed: UInt64? = nil) -> Self { .init() } }; public init(sampling: SamplingMode? = nil, temperature: Double? = nil, maximumResponseTokens: Int? = nil) {} }
public struct Instructions { public init(_ s: String) {} }
public struct Prompt { public init(_ s: String) {} }
public final class LanguageModelSession: @unchecked Sendable {
    public struct Response<C> { public let content: C }
    public enum GenerationError: Error { public struct Context: Sendable { public var debugDescription: String { "" } }; public struct Refusal: Sendable {}; case exceededContextWindowSize(Context), assetsUnavailable(Context), guardrailViolation(Context), unsupportedGuide(Context), unsupportedLanguageOrLocale(Context), decodingFailure(Context), rateLimited(Context), concurrentRequests(Context), refusal(Refusal, Context) }
    public init(model: SystemLanguageModel = .default, instructions: String? = nil) {}
    public init(model: SystemLanguageModel = .default, instructions: () -> String) {}
    public func respond(to: String, options: GenerationOptions = .init()) async throws -> Response<String> { AppleOnly.touch("FoundationModels"); throw CocoaError(.featureUnsupported) }
    public func respond<G: Generable>(to: String, generating: G.Type, includeSchemaInPrompt: Bool = true, options: GenerationOptions = .init()) async throws -> Response<G> { AppleOnly.touch("FoundationModels"); throw CocoaError(.featureUnsupported) }
    public func prewarm() {}
}
