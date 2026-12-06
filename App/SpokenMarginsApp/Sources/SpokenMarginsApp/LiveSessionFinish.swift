import Foundation
import SessionKit

/// The live session screen's view of `LiveSessionFinishFlow` (#4168): the rules are in SessionKit and host-tested,
/// this publishes the state so the screen redraws. It keeps the flow's calls, so the screen reads as before.
@MainActor
final class LiveSessionFinish: ObservableObject {
    typealias State = LiveSessionFinishFlow<Gate1AppModel.SavedLiveSession>.State

    @Published private(set) var state: State = .open
    private var flow = LiveSessionFinishFlow<Gate1AppModel.SavedLiveSession>()

    var showsSetup: Bool { flow.showsSetup }
    var isSaving: Bool { flow.isSaving }

    func beginSaving() -> Bool {
        defer { publish() }
        return flow.beginSaving()
    }

    func saveFailed() {
        flow.saveFailed()
        publish()
    }

    func saved(_ saved: Gate1AppModel.SavedLiveSession, dismiss: () -> Void, announce: (Gate1AppModel.SavedLiveSession) -> Void) {
        // On a copy, so a closure that reads `showsSetup` or `isSaving` meets no overlapping access to `flow`.
        var next = flow
        next.saved(saved, dismiss: dismiss, announce: announce)
        flow = next
        publish()
    }

    /// Back to open after a save that keeps the screen up: ending one book to start another (#1989).
    func reopen() {
        flow.saveFailed()
        publish()
    }

    func discarded() {
        flow.discarded()
        publish()
    }

    func screenAppeared() { flow.screenAppeared() }

    func screenGone(announce: (Gate1AppModel.SavedLiveSession) -> Void) {
        var next = flow
        next.screenGone(announce: announce)
        flow = next
        publish()
    }

    private func publish() {
        if state != flow.state { state = flow.state }
    }
}
