import SessionKitSharing
import SwiftUI

/// Whose the unnamed Margins in an opened backup are (#7233). The web's backup leaves the listener's own Margins unsigned,
/// but any `.zip` can hold unsigned packets, and one a stranger sent must not pass as the listener's own. So they are
/// added as theirs only when the listener says so, as the web asks before it restores one (#4226).
@MainActor
final class MarginsBackupOwnerAsk: ObservableObject {
    @Published private(set) var isAsking = false
    private var waiting: CheckedContinuation<MarginsBackupOwner, Never>?

    /// Shows the question and returns the answer. Backups are opened one at a time, so one question waits at once.
    func ask() async -> MarginsBackupOwner {
        answer(.leaveOut)
        return await withCheckedContinuation { continuation in
            waiting = continuation
            isAsking = true
        }
    }

    func answer(_ owner: MarginsBackupOwner) {
        guard let waiting else { return }
        self.waiting = nil
        isAsking = false
        waiting.resume(returning: owner)
    }
}

struct MarginsBackupOwnerAskPresentation: ViewModifier {
    @ObservedObject var ask: MarginsBackupOwnerAsk

    func body(content: Content) -> some View {
        // Only a button closes an alert, and each button answers, so the binding's setter has nothing to do.
        content.alert("Are these your Margins?", isPresented: Binding(get: { ask.isAsking }, set: { _ in })) {
            Button("Add as Mine") { ask.answer(.mine) }
            Button("Add as a Friend’s") { ask.answer(.friends) }
            Button("Don’t Add", role: .cancel) { ask.answer(.leaveOut) }
        } message: {
            Text("This backup has Margins with no name on them. Add them as yours only if you made the backup.")
        }
    }
}
