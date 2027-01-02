@_exported import XCTest
import AppleOnly
import Foundation
/// The real XCTest for Linux, plus what Apple's has and this one lacks.
open class AppTestCase: XCTestCase {
    open var executionTimeAllowance: TimeInterval = 600
    open func add(_ a: XCTAttachment) {}
}
public struct XCTIssue { public enum Kind: Sendable { case assertionFailure }; public var type: Kind, compactDescription: String; public init(type: Kind, compactDescription: String) { self.type = type; self.compactDescription = compactDescription } }
extension XCTestCase { public func record(_ i: XCTIssue) { recordFailure(withDescription: i.compactDescription, inFile: #filePath, atLine: #line, expected: true) } }
open class XCTAttachment: NSObject { public enum Lifetime: Sendable { case keepAlways, deleteOnSuccess }; public enum ImageQuality: Sendable { case original, medium, low }; open var name: String?, lifetime = Lifetime.deleteOnSuccess
    public init(string: String) {}; public init(data: Data) {}; public init(data: Data, uniformTypeIdentifier: String) {}; public init(image: Any) {}; public init(image: Any, quality: ImageQuality) {}; public init(contentsOfFile: URL) {} }
public protocol XCTActivity { var name: String { get } }
extension XCTActivity { public func add(_ a: XCTAttachment) {} }
public enum XCTContext { struct A: XCTActivity { let name: String }; @MainActor public static func runActivity<T>(named n: String, block: (XCTActivity) throws -> T) rethrows -> T { try block(A(name: n)) } }
