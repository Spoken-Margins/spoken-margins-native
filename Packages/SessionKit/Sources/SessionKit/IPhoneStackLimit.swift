import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Holds a simulator run of the app to an iPhone's main-thread stack (#5995).
///
/// An iPhone gives the app's main thread 1 MB of stack; a simulator gives 8 MB. Build 39 crashed on the owner's
/// phone the first time the player opened, because building `PlaybackScreen`'s view took about 1,200 KB of main
/// stack (#5993), and no simulator or CI test could see it. The app calls ``installOnMainThreadIfSimulator(environment:)``
/// first thing at launch on a simulator: all of the main stack deeper than ``usableBytes`` below its top becomes
/// unwritable, so every existing app-hosted test, UI test, scripted journey and Test Desk run that goes deeper
/// crashes the way the phone does (EXC_BAD_ACCESS code 2), with a line on stderr that names the limit.
///
/// The limit is the one the Test Desk reproduced #5993 with: the page 1,008 KB below the top, one 16 KB page inside
/// the iPhone's 1,024 KB. Debug builds use more stack than Release (1,424 KB against 1,200 KB for the same screen),
/// so a Debug run is the stricter one, which is the safe direction.
public enum IPhoneStackLimit {
    /// Main-thread stack, from the top, that a simulator run may use.
    public static let usableBytes = 1_008 * 1024
    /// Set to `off` (or `0`) to measure stack beyond the limit, as the Test Desk's `vmmap` measurement does.
    public static let environmentKey = "SPOKEN_MARGINS_IPHONE_STACK_LIMIT"

    /// The unwritable range: `lower ..< upper`, addresses growing up, the stack growing down from `stackTop`.
    public struct GuardRange: Equatable, Sendable {
        public let lower: UInt
        public let upper: UInt
    }

    /// Where the guard goes for a stack whose top is `stackTop`, or nil when the stack is too small to need one
    /// (an iPhone's own 1 MB) or the numbers make no sense. `upper` is the page-aligned top less `usable`, so the limit
    /// is never looser than `usable`. The guard runs from there to one page above the stack's bottom (the kernel's own
    /// guard page), so no frame, however large, can step over it into writable stack.
    public static func guardRange(stackTop: UInt, stackSize: UInt, pageSize: UInt,
                                  usable: Int = usableBytes) -> GuardRange? {
        guard pageSize > 0, pageSize & (pageSize - 1) == 0, usable > 0, stackTop > stackSize else { return nil }
        let mask = ~(pageSize - 1)
        let alignedTop = stackTop & mask
        let usable = (UInt(usable) + pageSize - 1) & mask
        let bottom = ((stackTop - stackSize) + pageSize - 1) & mask
        guard alignedTop > bottom, alignedTop - bottom >= usable + 2 * pageSize else { return nil }
        let upper = alignedTop - usable
        let lower = bottom + pageSize
        return GuardRange(lower: lower, upper: upper)
    }

    /// Whether the environment turns the limit off.
    public static func isDisabled(environment: [String: String]) -> Bool {
        guard let value = environment[environmentKey]?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return value == "off" || value == "0" || value == "false" || value == "no"
    }

    #if canImport(Darwin)
    /// The range installed on the main thread this launch, nil when none is.
    public nonisolated(unsafe) private(set) static var installedMainThreadGuard: GuardRange?

    /// Called by the app at launch on a simulator only. Must run on the main thread, before any screen is built.
    @discardableResult
    public static func installOnMainThreadIfSimulator(environment: [String: String] = ProcessInfo.processInfo.environment) -> GuardRange? {
        guard pthread_main_np() != 0, installedMainThreadGuard == nil, !isDisabled(environment: environment) else {
            return installedMainThreadGuard
        }
        guard let range = installOnCurrentThread() else {
            note("iPhone stack limit (#5995): not installed, the main stack has no room for a guard")
            return nil
        }
        installedMainThreadGuard = range
        installFaultMessage(for: range)
        note("iPhone stack limit (#5995): main-thread stack deeper than \(usableBytes / 1024) KB faults, as on an iPhone")
        return range
    }

    private static func note(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// Makes the current thread's stack below ``usableBytes`` unwritable. Returns the range, or nil when it can't.
    public static func installOnCurrentThread(usable: Int = usableBytes) -> GuardRange? {
        let thread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let size = UInt(pthread_get_stacksize_np(thread))
        guard let range = guardRange(stackTop: top, stackSize: size, pageSize: UInt(getpagesize()), usable: usable),
              let start = UnsafeMutableRawPointer(bitPattern: range.lower),
              mprotect(start, Int(range.upper - range.lower), PROT_NONE) == 0 else { return nil }
        return range
    }

    /// Makes a range written by ``installOnCurrentThread(usable:)`` writable again (host tests only).
    public static func remove(_ range: GuardRange) {
        guard let start = UnsafeMutableRawPointer(bitPattern: range.lower) else { return }
        _ = mprotect(start, Int(range.upper - range.lower), PROT_READ | PROT_WRITE)
    }

    /// A fault inside the guard writes one line naming the limit, then the previous handler (the default crash)
    /// takes the same fault again. A stack overflow can't run a handler on the stack it overflowed, so the handler
    /// runs on its own small stack.
    private static func installFaultMessage(for range: GuardRange) {
        faultGuardLower = range.lower
        faultGuardUpper = range.upper
        let text = "\niPhone stack limit (#5995): the main thread used more than \(usableBytes / 1024) KB of stack. "
            + "An iPhone crashes here (#5993). Wrap the deep view in AnyView or split its body.\n"
        let bytes = Array(text.utf8)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count) // kept for the life of the process
        buffer.initialize(from: bytes, count: bytes.count)
        faultMessage = buffer
        faultMessageLength = bytes.count
        let altSize = 64 * 1024
        var alternate = stack_t()
        alternate.ss_sp = UnsafeMutableRawPointer.allocate(byteCount: altSize, alignment: 16)
        alternate.ss_size = altSize
        alternate.ss_flags = 0
        guard sigaltstack(&alternate, nil) == 0 else { return }
        var action = sigaction()
        action.__sigaction_u.__sa_sigaction = stackLimitFaultHandler
        action.sa_flags = SA_SIGINFO | SA_ONSTACK
        sigemptyset(&action.sa_mask)
        sigaction(SIGSEGV, &action, &previousSegvAction)
        sigaction(SIGBUS, &action, &previousBusAction)
    }
    #endif
}

#if canImport(Darwin)
// Read by the fault handler, so set before it is installed and never changed after.
nonisolated(unsafe) private var faultGuardLower: UInt = 0
nonisolated(unsafe) private var faultGuardUpper: UInt = 0
nonisolated(unsafe) private var faultMessage: UnsafeMutablePointer<UInt8>?
nonisolated(unsafe) private var faultMessageLength = 0
nonisolated(unsafe) private var previousSegvAction = sigaction()
nonisolated(unsafe) private var previousBusAction = sigaction()

private let stackLimitFaultHandler: @convention(c) (Int32, UnsafeMutablePointer<siginfo_t>?, UnsafeMutableRawPointer?) -> Void = { signal, info, _ in
    let address = UInt(bitPattern: info?.pointee.si_addr)
    if address >= faultGuardLower, address < faultGuardUpper, let message = faultMessage {
        _ = write(STDERR_FILENO, message, faultMessageLength)
    }
    // Returning re-runs the faulting instruction, which now reaches the previous handler: the ordinary crash.
    if signal == SIGBUS {
        sigaction(SIGBUS, &previousBusAction, nil)
    } else {
        sigaction(SIGSEGV, &previousSegvAction, nil)
    }
}
#endif
