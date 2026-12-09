import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Measures how deep a piece of work goes into the current thread's stack (#5993).
///
/// The iPhone stack limit (``IPhoneStackLimit``) says only "over 1,008 KB or not": a screen at 1,000 KB passes, and the
/// next small change crashes a phone. This measures the real number, so a test can hold every screen open and transition
/// to a budget well under the limit. Before the work it fills the unused stack below the caller with a known pattern; after
/// it, the lowest word no longer holding the pattern is the deepest the work reached. The answer is counted from the
/// thread's stack top, so it reads directly against the iPhone's 1 MB.
public enum StackHighWater {
    /// What one measurement found.
    public struct Reading: Equatable, Sendable {
        /// Bytes of stack in use at the deepest point, counted from the thread's stack top.
        public let deepestBytes: Int
        /// True when the work reached the bottom of the painted window, so ``deepestBytes`` is only a lower bound.
        public let reachedWindowBottom: Bool
    }

    static let pattern: UInt64 = 0x5A17_C0DE_5A17_C0DE

    /// The deepest index in `words` (0 is the lowest address) that no longer holds `pattern`, counted from the bottom:
    /// the number of untouched words below the deepest write. Pure, so the scan is host-tested on any platform.
    static func untouchedWordsFromBottom(_ words: UnsafeBufferPointer<UInt64>, pattern: UInt64 = Self.pattern) -> Int {
        var index = 0
        while index < words.count, words[index] == pattern { index += 1 }
        return index
    }

    #if canImport(Darwin)
    /// Runs `work` on the current thread and returns how deep it went into this thread's stack.
    ///
    /// - Parameters:
    ///   - window: How much stack below the caller to watch. Work that goes deeper reports ``Reading/reachedWindowBottom``.
    ///     The window never reaches the kernel's guard page or a range ``IPhoneStackLimit`` made unwritable.
    ///   - sparing: Stack left unpainted right below the caller, for the frames this function and `work` start with.
    @inline(never)
    public static func measure(window: Int = 2 * 1024 * 1024, sparing: Int = 32 * 1024,
                               _ work: () throws -> Void) rethrows -> Reading {
        let thread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let size = UInt(pthread_get_stacksize_np(thread))
        let page = UInt(getpagesize())
        let here = currentStackAddress()
        var lower = max(top - size + 4 * page, here > UInt(window) + UInt(sparing) ? here - UInt(sparing) - UInt(window) : 0)
        if pthread_main_np() != 0, let guardRange = IPhoneStackLimit.installedMainThreadGuard {
            lower = max(lower, guardRange.upper)
        }
        lower = (lower + 7) & ~UInt(7)
        let upper = (here - UInt(sparing)) & ~UInt(7)
        guard upper > lower, let start = UnsafeMutablePointer<UInt64>(bitPattern: lower) else {
            try work()
            return Reading(deepestBytes: Int(top - here), reachedWindowBottom: false)
        }
        let count = Int(upper - lower) / 8
        paint(start, count: count)
        try work()
        let untouched = untouchedWordsFromBottom(UnsafeBufferPointer(start: start, count: count))
        if untouched == count {
            // The work never went below the caller's spared frames.
            return Reading(deepestBytes: Int(top - upper), reachedWindowBottom: false)
        }
        let deepest = lower + UInt(untouched) * 8
        return Reading(deepestBytes: Int(top - deepest), reachedWindowBottom: untouched == 0)
    }

    @inline(never)
    private static func paint(_ start: UnsafeMutablePointer<UInt64>, count: Int) {
        var value = pattern
        memset_pattern8(start, &value, count * 8)
    }

    @inline(never)
    static func currentStackAddress() -> UInt {
        var marker: UInt8 = 0
        return withUnsafeMutablePointer(to: &marker) { UInt(bitPattern: $0) }
    }
    #endif
}
