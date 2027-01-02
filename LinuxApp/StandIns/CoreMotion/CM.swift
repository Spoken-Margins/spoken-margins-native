@_exported import Foundation
public enum CMAuthorizationStatus: Int, Sendable { case notDetermined, restricted, denied, authorized }
open class CMAttitude: NSObject, @unchecked Sendable { public var pitch: Double { 0 }; public var yaw: Double { 0 }; public var roll: Double { 0 } }
open class CMDeviceMotion: NSObject, @unchecked Sendable { public var attitude: CMAttitude { .init() }; public var timestamp: TimeInterval { 0 } }
open class CMHeadphoneMotionManager: NSObject { public var isDeviceMotionAvailable: Bool { false }; public static func authorizationStatus() -> CMAuthorizationStatus { .notDetermined }; public func startDeviceMotionUpdates(to: OperationQueue, withHandler: @escaping @Sendable (CMDeviceMotion?, Error?) -> Void) {}; public func stopDeviceMotionUpdates() {} }
