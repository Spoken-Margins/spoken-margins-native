@_exported import Foundation
open class MXMetricPayload: NSObject, @unchecked Sendable { public func jsonRepresentation() -> Data { Data() } }
open class MXDiagnosticPayload: NSObject, @unchecked Sendable { public func jsonRepresentation() -> Data { Data() } }
public protocol MXMetricManagerSubscriber: NSObjectProtocol {}
open class MXMetricManager: NSObject, @unchecked Sendable { public static let shared = MXMetricManager(); public func add(_ s: MXMetricManagerSubscriber) {}; public func remove(_ s: MXMetricManagerSubscriber) {}; public var pastPayloads: [MXMetricPayload] { [] }; public var pastDiagnosticPayloads: [MXDiagnosticPayload] { [] } }
