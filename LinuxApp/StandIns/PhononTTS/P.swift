@_exported import Foundation
import AppleOnly
public enum PhononLanguage: Sendable { case english }
public final class Phonon: @unchecked Sendable { public static func load(models: URL, language: PhononLanguage) async throws -> Phonon { AppleOnly.touch("Core ML"); throw CocoaError(.featureUnsupported) }; public var voice: String { "" }; public func setVoice(_ n: String) async throws {}; public func synthesize(_ t: String) async throws -> [Float] { [] } }
