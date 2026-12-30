#if canImport(CThreadStackSampler)
import CThreadStackSampler
import Darwin
import Foundation

/// The main thread's call stack, read from another thread while the main thread is stuck. Tests print it when a drain
/// runs long (#2195); the app writes it to Diagnostics when the main thread stops answering (#5611), since a freeze
/// that ends in a watchdog kill leaves no other trace of where it was.
public enum MainThreadStackSampler {
    /// Pauses `mainThread` just long enough to walk its frame pointers, then names each return address.
    ///
    /// The pause is in C (`sm_sample_thread_stack`, #7120): the paused thread may hold malloc's lock or the Swift
    /// runtime's, and Swift code there could ask the runtime for type metadata, which allocates. At `-Onone` it did, and
    /// the app froze for good. Naming the frames allocates, so it runs only after the thread is running again. One read
    /// runs at a time; a second waits its turn. iOS has no `pthread_main_thread_np`, so the caller takes `pthread_self()`
    /// on the main thread.
    /// TEMPORARY PROBE (#5741)
    public static func probeAddresses(_ mainThread: pthread_t, maxFrames: Int) -> [UInt] {
        var addresses = [UInt](repeating: 0, count: maxFrames)
        let found = addresses.withUnsafeMutableBufferPointer { buffer in
            Int(sm_sample_thread_stack(mainThread, buffer.baseAddress, Int32(maxFrames), addressMask))
        }
        return Array(addresses[0..<found])
    }

    public static func sample(_ mainThread: pthread_t, maxFrames: Int = 40) -> [String] {
        let maxFrames = max(2, maxFrames)
        var addresses = [UInt](repeating: 0, count: maxFrames)
        let found = addresses.withUnsafeMutableBufferPointer { buffer in
            Int(sm_sample_thread_stack(mainThread, buffer.baseAddress, Int32(maxFrames), addressMask))
        }
        return (0..<found).map { describe(addresses[$0], index: $0) }
    }

    /// Takes the pointer-authentication bits off a saved address. On a phone, system code signs the return addresses it
    /// saves, and the signature sits in the bits above the address space.
    private static var addressMask: UInt {
        #if os(iOS) && !targetEnvironment(simulator)
        return 0x0000_000F_FFFF_FFFF
        #else
        return 0x0000_7FFF_FFFF_FFFF
        #endif
    }

    /// A system library's frame by its exported symbol; the app's own frames by their offset into the app's image,
    /// which the build's dSYM turns into a function and a line. Nothing in a frame name comes from the listener.
    private static func describe(_ address: UInt, index: Int) -> String {
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else { return "#\(index) 0x\(String(address, radix: 16))" }
        let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
        if image == appImageName {
            let offset = address - UInt(bitPattern: info.dli_fbase)
            return "#\(index) \(image)+0x\(String(offset, radix: 16))"
        }
        let symbol = info.dli_sname.map { String(String(cString: $0).prefix(120)) } ?? "?"
        let offset = address - UInt(bitPattern: info.dli_saddr)
        return "#\(index) \(image) \(symbol) + \(offset)"
    }

    private static let appImageName = Bundle.main.executableURL?.lastPathComponent ?? ""
}
#endif
