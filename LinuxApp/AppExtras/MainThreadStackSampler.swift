import Foundation
/// The real one reads another thread's stack through a Mach C shim. Here it always finds nothing.
enum MainThreadStackSampler {
    static func sample(_ thread: pthread_t, maxFrames: Int = 40) -> [String] { [] }
}
