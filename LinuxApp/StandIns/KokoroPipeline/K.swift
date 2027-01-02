@_exported import Foundation
import AppleOnly
public enum PipelineConstants { public static let voiceEmbeddingDim = 256 }
public struct SynthesisResult: Sendable { public var audio: [Float], audioDurationSeconds: Double, bucketSeconds: Int }
public final class KokoroPipeline: @unchecked Sendable { public init(modelsDirectory: URL, buckets: [Int], linearWeights: [Float], linearBias: Float, compiledModelCache: URL?) throws { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) }; public func synthesize(inputIds: [Int32], attentionMask: [Int32], refS: [Float], speed: Float) throws -> SynthesisResult { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) } }
