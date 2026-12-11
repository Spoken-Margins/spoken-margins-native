import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

enum Build23ExperiencePolishLayout {
    static let addSourceBottomClearance: CGFloat = 32
}

struct ExperienceRootTabs: View {
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @Binding var navigation: AppNavigationState
    let supertonicNotice: SupertonicDownloadNotice
    var showsMiniPlayer = false

    private var rootSelection: Binding<AppRoot> {
        Binding(
            get: { navigation.selectedRoot },
            // SwiftUI sets the selection on every tab tap, the selected tab's included: that tap returns the tab to its
            // root (#5619).
            set: { navigation.tapTab($0, recordingIsLocked: model.recordingNavigationIsLocked) }
        )
    }

    var body: some View {
        TabView(selection: rootSelection) {
            MiniPlayerDock(showsMiniPlayer: showsMiniPlayer) { ExperienceLibraryScreen(addSourceRoute: addSourceRoute, scrollMemory: $navigation.libraryScroll, openCollection: $navigation.libraryCollection) }
                .tabItem {
                    Label("Library", systemImage: AppRoot.library.systemImage)
                        .accessibilityIdentifier("navigation.tab.library")
                }
                .tag(AppRoot.library)

            MiniPlayerDock(showsMiniPlayer: showsMiniPlayer) { ExperienceSourcesScreen(model: model).equatable() }
                .tabItem {
                    Label("Following", systemImage: AppRoot.sources.systemImage)
                        .accessibilityIdentifier("navigation.tab.sources")
                }
                .tag(AppRoot.sources)

            MiniPlayerDock(showsMiniPlayer: showsMiniPlayer) { ExperienceMarginsScreen(model: model).equatable() }
                .tabItem {
                    Label("Margins", systemImage: AppRoot.margins.systemImage)
                        .accessibilityIdentifier("navigation.tab.margins")
                }
                .tag(AppRoot.margins)

            MiniPlayerDock(showsMiniPlayer: showsMiniPlayer) { SettingsScreen(model: model, supertonicNotice: supertonicNotice).equatable() }
                .tabItem {
                    Label("Settings", systemImage: AppRoot.settings.systemImage)
                        .accessibilityIdentifier("navigation.tab.settings")
                }
                .tag(AppRoot.settings)
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(AppColors.evergreen)
        .trackedSheet(item: addSourceRoute, onDismiss: {
            if navigation.takeCatalogRequest() { catalogDrawer.present() }
            // A collection pasted from the listener's AI opens its preview now that the Add sheet is gone (#5474).
            if let key = model.aiFollowListsModel.pendingAIListReview {
                model.aiFollowListsModel.pendingAIListReview = nil
                model.openAIFollowList(key, in: catalogDrawer)
            }
        }) { route in
            ExperienceAddSourceFlow(initialRoute: route, onSearchPodcasts: {
                navigation.searchPodcastsFromAddSheet()
            })
            .environmentObject(model)
        }
        // A tab, a pushed screen or a sheet chosen while a tapped item is read: that item must not land over it (#2505).
        .onChange(of: navigation.place) { model.listenerMovedOnFromTap() }
    }

    private var addSourceRoute: Binding<AddSourceRoute?> {
        Binding(
            get: { navigation.addSourceRoute },
            set: { navigation.addSourceRoute = $0 }
        )
    }
}
