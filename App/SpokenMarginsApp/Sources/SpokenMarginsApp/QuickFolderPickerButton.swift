import SwiftUI
import UniformTypeIdentifiers

/// Chooses the Quick Folder from outside the Add sheet: the Your AI screen's "2 · Bring the list back" (#4683, Design 2b; #5472), and
/// Settings' Quick Folder row and screen (#3770). It has its own folder picker and makes the call it is given (the Add sheet's
/// `configureQuickAccessFolder`, or `reconnectQuickAccessFolder` for Choose Folder Again), so a folder chosen here is the one
/// Following and the Add sheet show. The Add sheet's own picker is unchanged.
///
/// Every place it sits is a `Form` row, so the picker opens from the screen's `ListRowPresenter`, not from the button: a
/// picker on the row closes when the Form re-hosts the row (#5615, the #5610 class).
struct QuickFolderPickerButton: View {
    /// True once a folder is chosen and can be opened: the button then reads **Change Folder**.
    let hasWorkingFolder: Bool
    /// Replaces the Choose/Change wording, for "Choose Folder Again".
    var title: String? = nil
    var accessibilityIdentifier = "yourAI.chooseFolder"
    let choose: @MainActor (URL) -> Void
    let failed: @MainActor (Error) -> Void
    @Environment(\.listRowPresenter) private var presenter

    var body: some View {
        Button(title ?? (hasWorkingFolder ? "Change Folder" : "Choose Folder")) {
            let choose = choose, failed = failed
            presenter?.pickFolder { result in
                switch result {
                case .success(let url): choose(url)
                case .failure(let error): failed(error)
                }
            }
        }
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
