@_exported import Foundation
open class BGTask: NSObject, @unchecked Sendable { public var identifier: String { "" }; open var expirationHandler: (() -> Void)?; open func setTaskCompleted(success: Bool) {} }
open class BGProcessingTask: BGTask, @unchecked Sendable {}
open class BGAppRefreshTask: BGTask, @unchecked Sendable {}
open class BGContinuedProcessingTask: BGTask, @unchecked Sendable { public let progress = Progress(totalUnitCount: 0); public var title: String { "" }; public func updateTitle(_ t: String, subtitle: String) {} }
open class BGTaskRequest: NSObject, @unchecked Sendable { public let identifier: String; open var earliestBeginDate: Date?; init(_ i: String) { identifier = i } }
open class BGAppRefreshTaskRequest: BGTaskRequest, @unchecked Sendable { public init(identifier: String) { super.init(identifier) } }
open class BGProcessingTaskRequest: BGTaskRequest, @unchecked Sendable { public init(identifier: String) { super.init(identifier) }; open var requiresExternalPower = false, requiresNetworkConnectivity = false }
open class BGContinuedProcessingTaskRequest: BGTaskRequest, @unchecked Sendable { public enum SubmissionStrategy: Int, Sendable { case fail, queue }; public init(identifier: String, title: String, subtitle: String) { super.init(identifier) }; open var strategy = SubmissionStrategy.queue }
open class BGTaskScheduler: NSObject, @unchecked Sendable { public static let shared = BGTaskScheduler(); @discardableResult public func register(forTaskWithIdentifier: String, using: DispatchQueue?, launchHandler: @escaping @Sendable (BGTask) -> Void) -> Bool { true }; public func submit(_ r: BGTaskRequest) throws {}; public func cancel(taskRequestWithIdentifier: String) {}; public func cancelAllTaskRequests() {} }
