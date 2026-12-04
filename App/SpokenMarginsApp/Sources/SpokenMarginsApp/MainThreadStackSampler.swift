import Darwin
import Foundation

/// The main thread's call stack, read from another thread while the main thread is stuck. Tests print it when a drain
/// runs long (#2195); the app writes it to Diagnostics when the main thread stops answering (#5611), since a freeze
/// that ends in a watchdog kill leaves no other trace of where it was.
enum MainThreadStackSampler {
    /// Pauses `mainThread` just long enough to walk its frame pointers, then names each return address.
    /// Nothing that allocates or takes a lock runs while it is paused: the main thread may hold that lock.
    /// iOS has no `pthread_main_thread_np`, so the caller takes `pthread_self()` on the main thread.
    static func sample(_ mainThread: pthread_t, maxFrames: Int = 40) -> [String] {
        #if arch(arm64)
        let maxFrames = max(2, maxFrames)
        let machThread = pthread_mach_thread_np(mainThread)
        let stackTop = UInt(bitPattern: pthread_get_stackaddr_np(mainThread))
        let stackBottom = stackTop - UInt(pthread_get_stacksize_np(mainThread))
        let addresses = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)
        defer { addresses.deallocate() }
        var found = 0
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        guard thread_suspend(machThread) == KERN_SUCCESS else { return [] }
        let read = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(machThread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count)
            }
        }
        if read == KERN_SUCCESS {
            addresses[0] = stripped(UInt(state.__pc))
            addresses[1] = stripped(UInt(state.__lr))
            found = 2
            var frame = stripped(UInt(state.__fp))
            while found < maxFrames, frame % 8 == 0, frame >= stackBottom, frame + 16 <= stackTop {
                let words = UnsafePointer<UInt>(bitPattern: frame)!
                let (next, returnAddress) = (stripped(words[0]), stripped(words[1]))
                guard returnAddress != 0 else { break }
                // The first saved return address is usually `lr` again; it is one frame, not two.
                if !(found == 2 && returnAddress == addresses[1]) {
                    addresses[found] = returnAddress
                    found += 1
                }
                guard next > frame else { break }
                frame = next
            }
        }
        thread_resume(machThread)
        return (0..<found).map { describe(addresses[$0], index: $0) }
        #else
        return []
        #endif
    }

    /// Takes the pointer-authentication bits off a saved address. On a phone, system code signs the return addresses it
    /// saves, and the signature sits in the bits above the address space.
    private static func stripped(_ address: UInt) -> UInt {
        #if os(iOS) && !targetEnvironment(simulator)
        return address & 0x0000_000F_FFFF_FFFF
        #else
        return address & 0x0000_7FFF_FFFF_FFFF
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

/// The main thread's handle, taken on the main thread, for a closure that runs elsewhere. Only `sample` reads it.
struct MainThreadHandle: @unchecked Sendable {
    let thread: pthread_t

    /// Call on the main thread.
    init() {
        dispatchPrecondition(condition: .onQueue(.main))
        thread = pthread_self()
    }
}
