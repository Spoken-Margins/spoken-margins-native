@_exported import Foundation
open class CXCall: NSObject { public var hasEnded: Bool { true }; public var uuid: UUID { .init() } }
open class CXCallObserver: NSObject { public var calls: [CXCall] { [] } }
