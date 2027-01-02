@_exported import Foundation
import AppleOnly
private func no() -> Error { AppleOnly.touch("onnxruntime"); return CocoaError(.featureUnsupported) }
public enum ORTLoggingLevel: Int, Sendable { case verbose, info, warning, error, fatal }
public enum ORTTensorElementDataType: Int, Sendable { case undefined, float, int8, uInt8, int32, uInt32, int64, uInt64, string }
public enum ORTGraphOptimizationLevel: Int, Sendable { case none, basic, extended, all }
open class ORTEnv: NSObject { public init(loggingLevel: ORTLoggingLevel) throws { super.init(); throw no() } }
open class ORTSessionOptions: NSObject { public override init() {}; open func setIntraOpNumThreads(_ n: Int32) throws {}; open func setGraphOptimizationLevel(_ l: ORTGraphOptimizationLevel) throws {}; open func addConfigEntry(withKey: String, value: String) throws {}; open func setLogSeverityLevel(_ l: ORTLoggingLevel) throws {}; open func appendCoreMLExecutionProvider(with: Any) throws {} }
open class ORTRunOptions: NSObject { public override init() {}; open func addConfigEntry(withKey: String, value: String) throws {} }
open class ORTTensorTypeAndShapeInfo: NSObject { public var shape: [NSNumber] { [] }; public var elementType: ORTTensorElementDataType { .float } }
open class ORTValue: NSObject { public init(tensorData: NSMutableData, elementType: ORTTensorElementDataType, shape: [NSNumber]?) throws { super.init(); throw no() }; open func tensorData() throws -> NSMutableData { throw no() }; open func tensorTypeAndShapeInfo() throws -> ORTTensorTypeAndShapeInfo { throw no() } }
open class ORTSession: NSObject { public init(env: ORTEnv, modelPath: String, sessionOptions: ORTSessionOptions?) throws { super.init(); throw no() }; open func run(withInputs: [String: ORTValue], outputNames: Set<String>, runOptions: ORTRunOptions?) throws -> [String: ORTValue] { throw no() }; open func inputNames() throws -> [String] { [] }; open func outputNames() throws -> [String] { [] } }
