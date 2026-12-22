import SwiftUI

/// The **Export Research Log** button (#4050), in Settings › Help & Diagnostics since #5872 (it was in Privacy & Legal,
/// and on the Your AI screen until #5472). It exports the raw listening-signals log for research and support; your AI
/// gets the readable what-I've-heard file from Your AI instead. It says "Export Research Log", or "Nothing Recorded Yet"
/// once an export found nothing, and is disabled while it exports.
struct ExportListeningSignalsButton: View {
    /// Builds the export file, or nil when nothing is recorded yet.
    let exportFileURL: @MainActor () async -> URL?
    let accessibilityIdentifier: String
    @State private var isExporting = false
    @State private var hasNoListeningSignals = false

    var body: some View {
        Button {
            isExporting = true
            Task {
                defer { isExporting = false }
                let url = await exportFileURL()
                #if canImport(UIKit)
                if let url { ShareFilePresenter.present(fileURL: url) }
                #endif
                hasNoListeningSignals = url == nil
            }
        } label: {
            Label(
                hasNoListeningSignals ? "Nothing Recorded Yet" : "Export Research Log",
                systemImage: "doc.text"
            )
            // A borderless button in a `Form` row only takes taps on its label's own size (#1436).
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(accessibilityIdentifier)
        .disabled(isExporting)
    }
}
