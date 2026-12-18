import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The copy steps' pinned button in the app (#2998): "Open in Google Docs ↗" opens the Doc in Google Docs after closing
/// the sheet it sits in, so the listener comes back to where they were when the copy arrives. Without Google Docs it reads
/// "Get Google Docs ↗" and opens its App Store page: mobile Safari has no Send a copy, so the steps would be wrong there.
struct GoogleDocOpenButton: View {
    let documentURL: URL
    /// Closes the sheet the steps are in, before the Doc opens.
    let closeSheet: () -> Void

    @Environment(\.openURL) private var openURL

    /// Google Docs' App Store page (checked 2026-12-06: id 842842640 is "Google Docs", com.google.Docs).
    static let appStoreURL = URL(string: "https://apps.apple.com/app/google-docs/id842842640")!

    private var hasGoogleDocs: Bool {
        // `googledocs` is listed in LSApplicationQueriesSchemes, so this answers truthfully.
        UIApplication.shared.canOpenURL(URL(string: "googledocs://")!)
    }

    var body: some View {
        let installed = hasGoogleDocs
        Button {
            let target = installed ? documentURL : Self.appStoreURL
            closeSheet()
            // Opened after the sheet has started to close, so the return lands on the screen underneath.
            DispatchQueue.main.async { openURL(target) }
        } label: {
            Text(installed ? "Open in Google Docs \u{2197}" : "Get Google Docs \u{2197}")
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppColors.evergreen)
        .foregroundStyle(AppColors.onEvergreen)
        .accessibilityLabel(installed ? "Open in Google Docs" : "Get Google Docs")
        .accessibilityHint(installed ? "Opens the Doc in Google Docs." : "Opens Google Docs in the App Store.")
        .accessibilityIdentifier("googleDoc.steps.open")
    }
}

/// Show how, from the later banner (#2998): the copy steps as a sheet on the root view, the view that draws the banner.
struct GoogleDocStepsSheetPresentation: ViewModifier {
    @ObservedObject var model: Gate1AppModel

    func body(content: Content) -> some View {
        content.trackedSheet(isPresented: Binding(
            get: { model.googleDocStepsSheet != nil },
            set: { if !$0 { model.googleDocStepsSheet = nil } }
        )) {
            if let documentURL = model.googleDocStepsSheet {
                NavigationStack {
                    GoogleDocCopyStepsView(bottomAccessory: GoogleDocOpenButton(documentURL: documentURL) {
                        model.googleDocStepsSheet = nil
                    })
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Close") { model.googleDocStepsSheet = nil }
                        }
                    }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}
