import Darwin
import Foundation

// `MainThreadStackSampler` itself is in SessionKit, over a C pause that can't freeze the app (#7120).

/// The main thread's handle, taken on the main thread, for a closure that runs elsewhere. Only `sample` reads it.
struct MainThreadHandle: @unchecked Sendable {
    let thread: pthread_t

    /// Call on the main thread.
    init() {
        dispatchPrecondition(condition: .onQueue(.main))
        thread = pthread_self()
    }
}
