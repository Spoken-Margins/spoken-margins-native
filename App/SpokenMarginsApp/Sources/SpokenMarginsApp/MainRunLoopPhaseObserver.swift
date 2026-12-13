import CoreFoundation
import Foundation
import SessionKit

/// Tells `MainThreadOperationLabels` which part of its pass the main run loop is in (#5741), so a hang in work no code
/// label covers (SwiftUI's and UIKit's layout and drawing, a main-queue block nobody named) reads `runloop.commit` or
/// `runloop.wake` instead of `none`. Four observers on the main run loop, in every common mode: one when it wakes, one
/// before its input sources, and two around the observers that run before it sleeps, the first ordered ahead of them all
/// and the last after them all, which clears the phase before the sleep. No observer on `exit`: a nested run loop leaving
/// (a scroll's tracking loop) would clear the outer pass's phase. Each sets one string under a lock: a few per pass, nothing else.
@MainActor
enum MainRunLoopPhaseObserver {
    private static var installed = false

    /// Adds the observers once; later calls do nothing. Call on the main thread.
    static func install(labels: MainThreadOperationLabels = .shared) {
        guard !installed else { return }
        installed = true
        let runLoop = CFRunLoopGetMain()
        for (activity, order, phase) in [
            (CFRunLoopActivity.afterWaiting, CFIndex.min, MainRunLoopPhase.afterWaiting),
            (.beforeSources, .min, .beforeSources),
            (.beforeWaiting, .min, .beforeWaitingFirst),
            (.beforeWaiting, .max, .beforeWaitingLast),
        ] {
            CFRunLoopAddObserver(runLoop, observer(activity, order: order, phase: phase, labels: labels), .commonModes)
        }
    }

    /// Not on the main actor: the run loop calls the handler itself, on the main thread, outside any task.
    private nonisolated static func observer(
        _ activity: CFRunLoopActivity, order: CFIndex, phase: MainRunLoopPhase, labels: MainThreadOperationLabels
    ) -> CFRunLoopObserver {
        let name = phase.phaseName
        return CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activity.rawValue, true, order) { _, _ in
            labels.setPhase(name)
        }
    }
}
