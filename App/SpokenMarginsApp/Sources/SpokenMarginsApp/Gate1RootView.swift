import SwiftUI
import SessionKit
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct Gate1RootView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @EnvironmentObject private var sharingCoordinator: Build23SharingCoordinator
    @EnvironmentObject private var catalogDrawer: CatalogDrawerModel
    @State private var navigation = AppNavigationState()
    @State private var keyboardIsPresented = false
    @StateObject private var supertonicNotice = SupertonicDownloadNotice()
    /// The edge swipe back to Library, shared by the moving screen and the Library under it (#106, #6276).
    @State private var edgeSwipe = EdgeSwipeBackState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The tabs and the Timeline place their own mini player.
    private var showsRootMiniPlayer: Bool {
        model.screen != .home && model.screen != .timeline && !model.recordingNavigationIsLocked
            && model.shouldShowMiniPlayer && !keyboardIsPresented
    }

    /// The tabs' pill: the session's, or while a cold launch reads the Library, the early one (#6181).
    private var tabsShowMiniPlayer: Bool {
        model.shouldShowMiniPlayer || model.launchResumePreview != nil
    }

    /// The tabs are the screen: no written Margin, recording or other screen is drawn over them.
    private var showsTabs: Bool {
        model.writtenMarginDraft == nil && !(model.snapshot.isRecording || model.isRequestingRecordingPermission)
            && model.screen == .home
    }

    var body: some View {
        ZStack {
            // One Library: under an edge swipe back, and the same view once the swipe lands, so nothing is built twice
            // (#6276). Under the swipe it sees the navigation as it will land, with no sheet or task over it.
            if showsTabs || edgeSwipe.showsUnderlay(reduceMotion: reduceMotion) {
                ExperienceRootTabs(
                    navigation: showsTabs ? $navigation : .constant(navigation.edgeSwipePreview),
                    supertonicNotice: supertonicNotice, showsMiniPlayer: !keyboardIsPresented && tabsShowMiniPlayer)
                    .announcesScreenChange()
                    .edgeSwipeUnderlay(edgeSwipe, isUnderlay: !showsTabs)
            }
            // Every other screen. Kept in the tree, empty, while the tabs show, so a screen's own transition still runs
            // when it opens from the tabs.
            MiniPlayerDock(showsMiniPlayer: showsRootMiniPlayer) {
                if model.writtenMarginDraft != nil {
                    ExperienceWrittenMarginScreen()
                } else if model.snapshot.isRecording || model.isRequestingRecordingPermission {
                    ExperienceRecordingView()
                } else {
                    switch model.screen {
                    case .home:
                        EmptyView()
                    case .item:
                        ExperienceItemDetailScreen(backTitle: navigation.selectedRoot.itemBackTitle)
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
            .background { if !showsTabs { AppColors.background.ignoresSafeArea() } }
            .allowsHitTesting(!showsTabs)
            .edgeSwipeBack(
                edgeSwipe,
                enabled: !model.recordingNavigationIsLocked && model.screen != .home,
                canCommit: { !model.recordingNavigationIsLocked },
                willReveal: model.notePlayingRowPlace, action: model.openHome
            )
        }
        .background(AppColors.background.ignoresSafeArea())
        .modifier(AppFeedbackPresentation())
        .modifier(MarginWayTipLeaves(model: model)) // #6809
        .onAppear {
            LaunchRecorder.shared?.markRootAppeared()
            // The Library read runs off the main thread (#3752); the first-run opening is set up once the Library is in.
            MainThreadOperationLabels.shared.scoped("launch.bootstrapLibrary") {
                model.bootstrapLibraryAtLaunch { catalogDrawer.noteLaunch(of: model) }
            }
        }
        // The sent-links file is read off the main thread at launch, not when Margins opens, so a group's "Sent to Ana"
        // line is there on the tab's first frame instead of arriving under its heading and moving the rows (#6512).
        .task { await SentLinkStatus.shared.load() }
        .firstLaunchWelcomeOrder(model: model, drawer: catalogDrawer).firstRunPick(model: model)
        .onChange(of: model.requestedExperienceRoot) { _, root in
            guard let root else { return }
            navigation.select(root, recordingIsLocked: model.recordingNavigationIsLocked)
            model.requestedExperienceRoot = nil
        }
        .tracksKeyboard($keyboardIsPresented).liveSessionLinkCover(model).timesLaunchUsable(model).marginDestinationQuestion(model, keyboardShowing: keyboardIsPresented).assignmentKeepTogether(model)
        .clubSheets(model) // book clubs: Start, Join, Continue and the invite share sheet (#1799)
        .trackedSheet(isPresented: $model.isTermsOfUsePresented) {
            NavigationStack {
                SpokenMarginsTermsView(allowsAcceptance: true)
                    .environmentObject(model)
            }
            .interactiveDismissDisabled(!model.hasAcceptedCurrentTerms)
        }
        .trackedSheet(isPresented: $catalogDrawer.isPresented, onDismiss: {
            catalogDrawer.didDismiss()
            model.refreshFollowedSources(force: false, trigger: .afterFollow)
        }) {
            CatalogDrawerView()
                .environmentObject(catalogDrawer)
        }
        .modifier(SupertonicDownloadNoticePresentation(notice: supertonicNotice)).modifier(WatchReturnToAppTipPresentation(supertonicNotice: supertonicNotice, keyboardIsPresented: keyboardIsPresented))
        .trackedSheet(isPresented: $model.isHelpPresented, onDismiss: { HelpScrollRequest.shared.runAfterHelpDismiss() }) { // Browse, Play it (#5836)
            HelpScreen().environmentObject(model).environmentObject(catalogDrawer)
        }
        .modifier(SaveFromSafariRootSheet(model: model)) // the Library's Getting started "Set up" (#5837)
        .modifier(GetTheRestRootSheet(model: model)) // one sheet from every "Get the rest" (#7148)
        .trackedSheet(isPresented: $model.isSharingInterjectionsPresented) {
            Build23SenderSharingHost(coordinator: sharingCoordinator)
                .environmentObject(model)
        }
        .modifier(FindGoodPartsPresentation(goodParts: model.goodParts, model: model)) // #5475
        .modifier(GoogleDocStepsSheetPresentation(model: model)) // #2998
        .modifier(SharedPacketImportSheet(model: model) {
            Build23RecipientSharingHost(coordinator: sharingCoordinator)
                .environmentObject(model)
                .interactiveDismissDisabled()
        })
    }
}

@MainActor
struct Build23SenderSharingHost: View {
    /// Watches the coordinator only, never the whole model (#5600): see `Build23SenderSharingExperience.coordinator`.
    @ObservedObject var coordinator: Build23SharingCoordinator
    #if DEBUG
    private static let showsRecipientTestTool = true
    #else
    private static let showsRecipientTestTool = false
    #endif

    var body: some View {
        Build23SenderSharingExperience(coordinator: coordinator)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // QA tool only: TestFlight and App Store builds use the Release configuration.
                if Self.showsRecipientTestTool, coordinator.verifiedShareFileURL != nil {
                    Build23RecipientTestToolBar {
                        coordinator.createRecipientTestSessionFromLastSharedPackage()
                    }
                }
            }
    }
}

/// The Debug-only "Create recipient test session" bar, pinned under the send bar. Its text stops where the send bar's
/// does (#5411): uncapped at AX5 its label wrapped to about 300 pt, and with the send bar above it the Share Margins
/// review and preview steps kept a scroll area about 30 pt high, with "Back to selection" out of reach.
struct Build23RecipientTestToolBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let action: () -> Void

    private var mode: ShareSheetBarLayout.Mode {
        ShareSheetBarLayout.mode(
            accessibilityTextSize: dynamicTypeSize.isAccessibilitySize,
            compactHeight: verticalSizeClass == .compact
        )
    }

    var body: some View {
        VStack(spacing: 10) {
            Divider()
            Button("Create recipient test session", systemImage: "person.2.badge.plus", action: action)
                .buttonStyle(.bordered)
                .modifier(CompactBarLargeContentViewer(isOn: mode != .standard))
                .accessibilityHint("Stages this exact verified package in the recipient import experience")
                .accessibilityIdentifier("build23.sender.recipient-test-session")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .dynamicTypeSize(...mode.barTypeSizeCap)
    }
}

@MainActor
private struct Build23RecipientSharingHost: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject var coordinator: Build23SharingCoordinator
    @State private var sourceRequest: Build23RecipientSourceRequest?

    var body: some View {
        Build23RecipientSharingExperience(coordinator: coordinator) { request in
            sourceRequest = request
        }
        .trackedSheet(item: $sourceRequest, onDismiss: resumePendingImport) { request in
            ExperienceAddSourceFlow(initialRoute: addSourceRoute(for: request.itemType))
                .environmentObject(model)
        }
        .accessibilityIdentifier("build23.recipient.experience")
    }

    private func resumePendingImport() {
        // A collection pasted from the listener's AI can't open its preview over this sheet: it waits on Following (#5474).
        if let key = model.aiFollowListsModel.pendingAIListReview {
            model.aiFollowListsModel.pendingAIListReview = nil
            if let waiting = model.aiFollowListsModel.list(key: key) {
                model.reportConfirmation(LinkListArrivalPlan.waitingCollectionMessage(waiting))
            }
        }
        coordinator.send(.resumeAfterAddingSource)
    }

    private func addSourceRoute(for itemType: SharedItemType) -> AddSourceRoute {
        switch itemType {
        case .podcast:
            .linkOrPodcast
        case .text:
            .pastedText
        case .pdf, .epub:
            .importFromFiles
        case .other:
            .linkOrPodcast
        }
    }
}

struct DiscretePlaybackRateSlider: View {
    @Binding var value: Double
    let accessibilityLabel: String
    let accessibilityValue: String
    let accessibilityIdentifier: String

    private let rates = Gate1AppModel.supportedPlaybackRates

    var body: some View {
        VStack(spacing: 3) {
            Slider(value: $value, in: 0.5...2.0, step: 0.25)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(accessibilityValue)
                .accessibilityIdentifier(accessibilityIdentifier)
            HStack(spacing: 0) {
                ForEach(Array(rates.enumerated()), id: \.offset) { index, rate in
                    Capsule()
                        .fill(rate == 1.0 ? AppColors.accent : Color.secondary.opacity(0.55))
                        .frame(width: 2, height: rate == 1.0 ? 8 : 5)
                    if index < rates.count - 1 {
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
        }
    }
}

struct ManualSourceFollowButton: View {
    @EnvironmentObject private var model: Gate1AppModel

    var body: some View {
        if model.canManuallyFollowSelectedSource {
            Button(action: model.followSelectedSource) {
                HStack {
                    if model.isFollowingSelectedSource {
                        ProgressView().accessibilityHidden(true)
                    } else {
                        Image(systemName: model.manualFollowButtonSymbol).accessibilityHidden(true)
                    }
                    Text(model.manualFollowButtonTitle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(model.isFollowingSelectedSource)
            .accessibilityIdentifier("source.followCurrent.button")
        }
    }
}

struct InterjectionDetailView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    let interjection: Interjection
    /// Called once the Margin is deleted, so the screen that opened this one can close too (#6882).
    var onDelete: () -> Void = {}
    @State private var deleted = false
    @State private var pendingDeletion: PendingInterjectionDeletion?
    @State private var copied = false
    @State private var privateSharingNoteDraft = ""

    private enum PendingInterjectionDeletion: Equatable {
        case transcript
        case interjection
    }

    private var currentInterjection: Interjection {
        model.selectedItem.interjections.first(where: { $0.id == interjection.id && $0.sessionId == interjection.sessionId && $0.itemId == interjection.itemId }) ?? interjection
    }

    var body: some View {
        let current = currentInterjection
        NavigationStack {
            List {
                Section("Context") {
                    if let session = model.selectedItem.sessions.first(where: { $0.id == current.sessionId }) {
                        LabeledContent("Listening session", value: sessionDateDescription(session))
                        LabeledContent("Session position", value: sessionProgressDescription(session))
                    }
                    LabeledContent("Attached to", value: interjectionTargetLabel(current))
                    LabeledContent(
                        "Position",
                        value: InterjectionPositionPresentation.detailDescription(
                            for: current,
                            durationMs: model.selectedItem.mediaDurationMs
                                ?? (model.snapshot.itemId == model.selectedItem.id ? model.snapshot.currentPlaybackDurationMs : nil)
                        )
                    )
                    if current.transcriptionStatus != "complete" {
                        LabeledContent("Transcript status", value: TranscriptionFailureWording.marginStatus(transcriptionStatus: current.transcriptionStatus, speechRecognitionOff: SpeechRecognitionAccess.isOff) ?? humanizedTurnStatus(current.transcriptionStatus))
                    }
                }
                Section("Transcript") {
                    Text(current.cleanedTranscript ?? current.transcript ?? "No transcript yet.")
                        .textSelection(.enabled)
                    if current.captureKind != .written {
                    Button {
                        model.toggleInterjectionAudioPlayback(current)
                    } label: {
                        Label(
                            model.isPlayingInterjectionAudio(current) ? "Stop playing" : "Hear my recording",
                            systemImage: model.isPlayingInterjectionAudio(current) ? "stop.fill" : "play.fill"
                        )
                    }
                    .disabled(current.audioPath == nil)
                    .accessibilityIdentifier("interjection.detail.playRecording")
                    }
                    Button {
                        model.copyInterjectionWithContext(current)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy with Context", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityIdentifier("interjection.detail.copy")
                    if current.captureKind != .written {
                    Button {
                        model.retryInterjectionTranscription(current)
                    } label: {
                        if model.isRetryingInterjectionTranscription(current) {
                            Label("Transcribing again", systemImage: "waveform.badge.magnifyingglass")
                        } else {
                            Label("Transcribe again", systemImage: "waveform")
                        }
                    }
                    .disabled(current.audioPath == nil || model.isRetryingInterjectionTranscription(current))
                    .accessibilityIdentifier("interjection.detail.retryTranscription")
                    Button("Delete Transcript") {
                        pendingDeletion = .transcript
                    }
                    .disabled(current.transcript == nil && current.cleanedTranscript == nil)
                    .accessibilityIdentifier("interjection.detail.deleteTranscript")
                    }
                }
                Section("Share later") {
                    Toggle(
                        "Star for sharing",
                        isOn: Binding(
                            get: { currentInterjection.isStarredForSharing == true },
                            set: {
                                model.setStarredForSharing(current, starred: $0, place: .manage)
                            }
                        )
                    )
                    .accessibilityIdentifier("interjection.detail.shareStar")
                    AppTextField("Private note for yourself", text: $privateSharingNoteDraft, axis: .vertical)
                        .lineLimit(2...5)
                        .onCompatibleChange(of: privateSharingNoteDraft) { value in
                            if value.count > Gate1AppModel.privateSharingNoteCharacterLimit {
                                privateSharingNoteDraft = String(value.prefix(Gate1AppModel.privateSharingNoteCharacterLimit))
                            }
                        }
                        .accessibilityIdentifier("interjection.detail.privateSharingNote")
                    HStack {
                        Text("\(privateSharingNoteDraft.count)/\(Gate1AppModel.privateSharingNoteCharacterLimit)")
                            .font(.caption2)
                            .foregroundStyle(AppColors.secondaryText)
                        Spacer()
                        Button("Save Note") {
                            model.setInterjectionPrivateSharingNote(current.id, sessionId: current.sessionId, note: privateSharingNoteDraft)
                        }
                        .disabled(privateSharingNoteDraft == (current.privateSharingNote ?? ""))
                        .accessibilityIdentifier("interjection.detail.savePrivateSharingNote")
                    }
                    Text("This note helps you choose what to send. It stays private and is never included in a shared package.")
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
                Section("Where in the source") {
                    LabeledContent("Nearby words", value: anchorContextStatusLabel(current))
                    Text("Before")
                        .font(.headline)
                    Text(anchorContextText(current.anchor.anchorBefore, status: current.captureKind == .written && current.keepsSourceWords != true ? .unavailable : current.anchorContextStatus))
                        .textSelection(.enabled)
                    Text("After")
                        .font(.headline)
                    Text(anchorContextText(current.anchor.anchorAfter, status: current.captureKind == .written && current.keepsSourceWords != true ? .unavailable : current.anchorContextStatus))
                        .textSelection(.enabled)
                    if current.captureKind != .written || current.keepsSourceWords == true, current.anchorContextStatus == .unavailable {
                        // Retry on a typed Margin asks here, beside the button the listener tapped (#6854).
                        SpeechAskCardInList(surface: .detail)
                        Button("Retry Finding Source Words") {
                            model.retryAnchorContext(current)
                        }
                        .accessibilityIdentifier("interjection.detail.retryContext")
                    }
                }
                Section {
                    Button(role: .destructive) {
                        pendingDeletion = .interjection
                    } label: {
                        Label("Delete Margin", systemImage: "trash")
                    }
                    .accessibilityIdentifier("interjection.detail.delete")
                }
            }
            .navigationTitle("Manage Margin")
            .onAppear {
                privateSharingNoteDraft = current.privateSharingNote ?? ""
            }
            .onDisappear {
                // The item is read again off the main thread, so it can still list a Margin just deleted.
                if !deleted, model.selectedItem.interjections.contains(where: { $0.id == current.id }),
                   privateSharingNoteDraft != (current.privateSharingNote ?? "") {
                    model.setInterjectionPrivateSharingNote(current.id, sessionId: current.sessionId, note: privateSharingNoteDraft)
                }
                model.stopInterjectionAudioPlayback()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("interjection.detail.close")
                }
            }
            .confirmationDialog(
                pendingDeletion == .transcript ? "Delete this transcript?" : "Delete this Margin?",
                isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                if pendingDeletion == .transcript {
                    Button("Delete Transcript", role: .destructive) {
                        model.deleteTranscript(interjection: current)
                        pendingDeletion = nil
                        dismiss()
                    }
                } else {
                    Button("Delete Margin", role: .destructive) {
                        if model.deleteInterjection(current) {
                            deleted = true
                            onDelete()
                        }
                        pendingDeletion = nil
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: { Text(pendingDeletion == .transcript ? "The transcript will be removed." : (current.captureKind == .written ? "Its words will be removed." : "Its voice recording and words will be removed.")) }
        }
    }
}

private func anchorContextStatusLabel(_ interjection: Interjection) -> String {
    if interjection.captureKind == .written, interjection.keepsSourceWords != true {
        return interjection.anchor.anchorBefore.isEmpty && interjection.anchor.anchorAfter.isEmpty ? "Unavailable" : "Ready"
    }
    // A typed Margin's audio may be right there; what it lacks is permission to read it (#6854).
    if interjection.keepsSourceWords == true, interjection.anchorContextStatus == .unavailable {
        switch SpeechRecognitionAccess.state {
        case .authorized: return "Not read yet. You can retry."
        case .notDetermined: return "Not read yet. Retry asks for Speech Recognition."
        case .denied, .restricted: return "Speech Recognition is off. Allow it in Settings, then retry."
        }
    }
    if let status = interjection.anchorContextStatus {
        switch status {
        case .pending: return "Pending"
        case .ready: return "Ready"
        case .unavailable: return "Unavailable — retry when audio is available"
        }
    }
    return interjection.anchor.anchorBefore.isEmpty && interjection.anchor.anchorAfter.isEmpty ? "Pending" : "Ready"
}

private func anchorContextText(_ value: String, status: AnchorContextStatus?) -> String {
    guard value.isEmpty else { return value }
    switch status {
    case .pending, .none: return "Preparing context…"
    case .unavailable: return "Context unavailable"
    case .ready: return "No nearby speech was recognized"
    }
}

struct ProductPanel<Content: View>: View {
    let isHighlighted: Bool
    @ViewBuilder let content: Content

    init(isHighlighted: Bool = false, @ViewBuilder content: () -> Content) {
        self.isHighlighted = isHighlighted
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(AppColors.text)
            .background(isHighlighted ? AppColors.softGreen : AppColors.panel)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isHighlighted ? AppColors.green : AppColors.border, lineWidth: isHighlighted ? 2 : 1))
    }
}

extension Interjection: @retroactive Identifiable {}

func humanizedItemStatus(_ status: String) -> String {
    switch status {
    case "needs_listening_map": return "Ready to listen"
    case "ready": return "Ready"
    case "in_progress": return "In progress"
    case "finished": return "Finished"
    case "map_needs_repair": return "Map needs attention"
    default: return status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

func humanizedTurnStatus(_ status: String) -> String {
    switch status {
    case "complete": return "Ready"
    case "streaming": return "Generating"
    case "failed_partial": return "Needs retry"
    case "pending": return "Waiting"
    default: return status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

private func interjectionTargetLabel(_ interjection: Interjection) -> String {
    switch interjection.targetType {
    case .item: return "Source"
    case .assistantTurn: return "AI response"
    case .summaryTurn: return "Margin summary"
    }
}

func formatPlaybackTime(_ milliseconds: Int) -> String {
    let totalSeconds = max(0, milliseconds / 1_000)
    let hours = totalSeconds / 3_600
    let minutes = (totalSeconds % 3_600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

func sessionDateDescription(_ session: Session) -> String {
    guard let date = session.createdAt ?? session.updatedAt else { return "Older session" }
    return date.formatted(date: .abbreviated, time: .shortened)
}

func sessionProgressDescription(_ session: Session) -> String {
    if let mediaTimeMs = session.position.mediaTimeMs, mediaTimeMs > 0 {
        return "\(formatPlaybackTime(mediaTimeMs)) · \(session.completionPercent)% complete"
    }
    return "\(session.completionPercent)% complete"
}

enum AppColors {
    static let listeningBackground = dynamicColor(AppSemanticColorRGB.listeningBackground)
    static let captureBackground = dynamicColor(AppSemanticColorRGB.captureBackground)
    static let listeningAccent = dynamicColor(AppSemanticColorRGB.listeningAccent)
    static let listeningEvergreen = dynamicColor(AppSemanticColorRGB.listeningEvergreen) // a quote link's marks (#6505)
    static let background = dynamicColor(AppSemanticColorRGB.background)
    static let panel = dynamicColor(AppSemanticColorRGB.panel)
    static let inputBackground = dynamicColor(AppSemanticColorRGB.inputBackground)
    static let border = contrastAware(AppSemanticColorRGB.border, increased: AppSemanticColorRGB.borderIncreased)
    static let text = dynamicColor(AppSemanticColorRGB.text)
    static let secondaryText = dynamicColor(AppSemanticColorRGB.secondaryText)
    static let green = dynamicColor(AppSemanticColorRGB.green)
    static let primaryAction = dynamicColor(AppSemanticColorRGB.primaryAction)
    static let softGreen = dynamicColor(AppSemanticColorRGB.softGreen)
    static let accent = dynamicColor(AppSemanticColorRGB.accent)
    static let accentSoft = dynamicColor(AppSemanticColorRGB.accentSoft)
    static let watchBackground = dynamicColor(AppSemanticColorRGB.watchBackground)
    static let watchControl = dynamicColor(AppSemanticColorRGB.watchControl)
    static let watchSecondary = dynamicColor(AppSemanticColorRGB.listeningSecondary)
    static let watchStar = dynamicColor(AppSemanticColorRGB.watchStar)
    static let dangerText = dynamicColor(AppSemanticColorRGB.dangerText)
    static let dangerBackground = dynamicColor(AppSemanticColorRGB.dangerBackground)
    static let interjectText = dynamicColor(AppSemanticColorRGB.captureText)
    static let bone = dynamicColor(AppSemanticColorRGB.bone)
    static let evergreen = dynamicColor(AppSemanticColorRGB.evergreen)
    static let onEvergreen = dynamicColor(AppSemanticColorRGB.onEvergreen)
    static let ochre = dynamicColor(AppSemanticColorRGB.ochre)
    static let coral = dynamicColor(AppSemanticColorRGB.coral)
    static let plum = dynamicColor(AppSemanticColorRGB.plum)
    static let star = dynamicColor(AppSemanticColorRGB.star)
    static let watchDanger = dynamicColor(AppSemanticColorRGB.watchDanger)

    static func dynamicColor(_ colors: AppDynamicRGB) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? colors.dark : colors.light
            return UIColor(red: value.red, green: value.green, blue: value.blue, alpha: 1)
        })
        #else
        return Color(red: colors.light.red, green: colors.light.green, blue: colors.light.blue)
        #endif
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(.white)
            // A spinner in the label draws in the tint, not the foreground, so give it the label's white (#6732).
            .tint(.white)
            .background(AppColors.primaryAction.opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .foregroundStyle(AppColors.text)
            .background(AppColors.softGreen.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8)).expandedHitArea(vertical: 1)
    }
}

struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(AppColors.text)
            .background(AppColors.softGreen.opacity(configuration.isPressed ? 0.7 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8)).expandedHitArea(horizontal: 5, vertical: 5)
    }
}

