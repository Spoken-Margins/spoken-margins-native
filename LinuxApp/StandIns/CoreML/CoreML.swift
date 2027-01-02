@_exported import Foundation
import AppleOnly
public enum MLComputeUnits: Int, Sendable { case cpuOnly, cpuAndGPU, all, cpuAndNeuralEngine }
open class MLModelConfiguration: NSObject { open var computeUnits = MLComputeUnits.all, allowLowPrecisionAccumulationOnGPU = false }
open class MLModel: NSObject, @unchecked Sendable {  public static func compileModel(at: URL) throws -> URL { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) }; public static func compileModel(at: URL) async throws -> URL { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) }; public static func load(contentsOf: URL, configuration: MLModelConfiguration) async throws -> MLModel { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) }; public init(contentsOf: URL, configuration: MLModelConfiguration) throws { super.init(); AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) } }
