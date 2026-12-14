import SwiftUI

/// The screen the root view shows in place of Library (#6276): a written Margin, the Recording screen, or the screen
/// `model.screen` names. Library itself is the tabs' layer under it (`EdgeSwipeBackLayers`), so a swipe back reveals
/// the same Library it lands on.
struct RootScreenContent: View {
    @EnvironmentObject private var model: Gate1AppModel
    let itemBackTitle: String

    var body: some View {
        if model.writtenMarginDraft != nil {
            ExperienceWrittenMarginScreen()
        } else if model.snapshot.isRecording || model.isRequestingRecordingPermission {
            ExperienceRecordingView()
        } else {
            switch model.screen {
            case .home:
                // Never drawn: with no recording or written Margin over it, Library is the tabs' layer, which announces itself.
                EmptyView()
            case .item:
                ExperienceItemDetailScreen(backTitle: itemBackTitle)
            case .playback:
                PlaybackScreenHost()
            case .timeline:
                ExperienceTimelineRailScreen().announcesScreenChange()
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            case .offlineStorage:
                ExperienceStorageScreen().announcesScreenChange()
            case .export:
                ExportScreen().announcesScreenChange()
            case .batchExport:
                BatchExportScreen().announcesScreenChange()
            }
        }
    }
}
