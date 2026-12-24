import CJNIShim
import Foundation
#if canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Every reply is `{"ok": <value>}` or `{"error": {"code", "message"}}`, so a Swift error never crosses JNI as a crash.
struct CoreReplyError: Encodable {
    struct Detail: Encodable { let code: String; let message: String }
    let error: Detail
}

@_cdecl("sm_core_call")
public func sm_core_call(
    _ method: UnsafePointer<CChar>?, _ input: UnsafePointer<UInt8>?, _ inputLength: Int32, _ outLength: UnsafeMutablePointer<Int32>?
) -> UnsafeMutablePointer<UInt8>? {
    let name = method.map { String(cString: $0) } ?? ""
    let data = input.map { Data(bytes: $0, count: Int(inputLength)) } ?? Data()
    let reply = CoreDispatch.callBlocking(name, data)
    let buffer = malloc(max(reply.count, 1))!.assumingMemoryBound(to: UInt8.self)
    reply.copyBytes(to: buffer, count: reply.count)
    outLength?.pointee = Int32(reply.count)
    return buffer
}

enum CoreDispatch {
    /// Kotlin calls this on an IO thread of its own, never on a thread of Swift's pool, so blocking it can't starve the work.
    static func callBlocking(_ method: String, _ input: Data) -> Data {
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.data = await call(method, input)
            done.signal()
        }
        done.wait()
        return box.data
    }

    static func call(_ method: String, _ input: Data) async -> Data {
        do {
            guard let handler = CoreMethods.all[method] else { throw CoreFailure("unknown_method", "No method named \(method)") }
            var reply = Data(#"{"ok":"#.utf8)
            reply.append(try await handler(input))
            reply.append(UInt8(ascii: "}"))
            return reply
        } catch {
            let failure = error as? CoreFailure
            let detail = CoreReplyError.Detail(
                code: failure?.code ?? String(describing: type(of: error)),
                message: failure?.message ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            return (try? CoreJSON.encoder.encode(CoreReplyError(error: detail))) ?? Data(#"{"error":{"code":"encoding","message":""}}"#.utf8)
        }
    }
}
