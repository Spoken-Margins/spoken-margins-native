import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// What "Save pages from Safari" (#5837) needs to know across the app: whether a coach is open (the drain holds back
/// its own "Added …" banner then, since the coach's Saved state is the confirmation), the share arrivals the drain has
/// read, and the items they added. A shared object, like `HelpScrollRequest`, so `Gate1AppModel` doesn't grow.
@MainActor
final class ShareSetupWatch: ObservableObject {
    static let shared = ShareSetupWatch()

    /// The Library's Getting started row opens the coach from the root, beside Help.
    @Published var isRootCoachPresented = false
    /// Share-extension payloads the drain has read (`ShareSetupRule`), by id, so a link re-read while it waits is
    /// not a new share; an open coach compares `arrivals` with its count at open.
    @Published private(set) var ledger = ShareArrivalLedger()
    var arrivals: Int { ledger.count }
    /// Items the drain added while a coach was open, in order.
    @Published private(set) var arrivedItemIds: [String] = []
    private var openCoaches = 0

    var isCoachOpen: Bool { openCoaches > 0 }

    func coachAppeared() { openCoaches += 1 }
    func coachDisappeared() { openCoaches = max(0, openCoaches - 1) }
    func arrivalSeen(payloadID: String) { ledger.note(payloadID) }
    func itemsArrived(_ itemIds: [String]) { arrivedItemIds.append(contentsOf: itemIds) }
}

/// The coach (#5837 Design, Screens 2 to 8): a looping picture of the share sheet beside four steps, and Try it, which
/// opens the real iOS share sheet on a sample page. Once the page reaches the app it turns to Saved, with Play it.
struct SaveFromSafariSheet: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var watch = ShareSetupWatch.shared
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Called with the saved item's id when the listener taps Play it. The caller closes what it must and plays.
    let onPlay: (String) -> Void

    @State private var arrivalsAtOpen = 0
    @State private var itemsAtOpen = 0
    @State private var sheetResult: SaveFromSafariCoachState.SheetResult?
    @State private var isSharing = false
    /// When the share sheet closed on Spoken Margins, or when an arrival was first seen: the coach's ceilings count from it.
    @State private var since: Date?
    @State private var now = Date()
    @State private var heldStep: Int?
    @State private var holdToken = 0
    /// A UIKit view behind Try it, so an iPad's share popover points at the button itself (Screens, 2).
    @State private var tryItAnchor = PopoverAnchor()
    /// The baseline is taken once: SwiftUI may run `onAppear` again when the share sheet over the coach closes.
    @State private var baselineTaken = false
    @State private var countedOpen = false
    @State private var loopStart = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPad: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    private var arrivalSeen: Bool { watch.arrivals > arrivalsAtOpen }

    private var isSaved: Bool {
        if case .saved = state { return true } else { return false }
    }

    /// The page the coach saved: an item the drain added since the coach opened. Only after this coach's own share
    /// went to Spoken Margins may the sample page already in the Library stand in (shared again from Help, it is
    /// "already here"); a share from elsewhere waits for its own item (#5837 audit).
    private var savedItem: LibraryItemRow? {
        let added = watch.arrivedItemIds.dropFirst(itemsAtOpen)
        if let item = added.lazy.compactMap({ id in model.libraryItems.first { $0.id == id } }).first { return item }
        guard sheetResult == .ours else { return nil }
        let sample = SaveFromSafariCoach.samplePageURL.absoluteString
        // A shared page keeps its address in the source reference, not the source URL (#5626, #6919).
        return model.libraryItems.first { $0.addresses.isPage(sample) }
    }

    private var state: SaveFromSafariCoachState {
        SaveFromSafariCoachState.reduce(
            sheetResult: sheetResult,
            arrivalSeen: arrivalSeen,
            itemFound: arrivalSeen && savedItem != nil,
            online: !model.connectivity.isOffline,
            elapsed: since.map { now.timeIntervalSince($0) } ?? 0
        )
    }

    var body: some View {
        Group {
            switch state {
            case .saved(let footnote): savedView(footnote)
            default: coachView
            }
        }
        // The check rises in when the coach turns to Saved; with Reduce Motion it just appears.
        .motionAnimation(.spring(duration: 0.45), value: isSaved)
        .background(AppColors.bone.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if !countedOpen { countedOpen = true; watch.coachAppeared() }
            guard !baselineTaken else { return }
            baselineTaken = true
            arrivalsAtOpen = watch.arrivals
            itemsAtOpen = watch.arrivedItemIds.count
        }
        .onDisappear { if countedOpen { countedOpen = false; watch.coachDisappeared() } }
        // The ceilings count from the first sighting: a link still waiting is read again by every drain.
        .onChange(of: watch.arrivals) { _, _ in if since == nil { since = Date() } }
        // Ticks only while a ceiling can still pass (Saving, Getting the article…).
        .task(id: state == .saving || state == .saved(.fetching)) {
            while !Task.isCancelled, state == .saving || state == .saved(.fetching) {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
        .accessibilityIdentifier("saveFromSafari.sheet")
    }

    // MARK: Coach

    private var isAccessibilitySize: Bool { dynamicTypeSize >= .accessibility1 }

    private var coachView: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isAccessibilitySize {
                // The picture goes, the steps scroll, and Try it stays pinned (Screens, 7).
                ScrollView {
                    steps(lit: SaveFromSafariCoach.litStep(tapped: heldStep, notSaved: notSaved, reduceMotion: reduceMotion, loop: nil))
                        .padding(.top, 12)
                }
                tryItBlock.padding(.vertical, 12)
            } else {
                // One clock for the picture and the lit row, so the two never disagree.
                TimelineView(AnimationTimelineSchedule(minimumInterval: 0.25, paused: reduceMotion || heldStep != nil)) { context in
                    let scene = SaveFromSafariCoach.litStep(
                        tapped: heldStep, notSaved: notSaved, reduceMotion: reduceMotion,
                        loop: SaveFromSafariCoach.scene(
                            elapsed: context.date.timeIntervalSince(loopStart), afterTryIt: isSharing || sheetResult != nil)
                    ) ?? 0
                    HStack(alignment: .top, spacing: 16) {
                        SaveFromSafariPicture(scene: scene, isPad: isPad)
                            .frame(width: 124, height: 216)
                        steps(lit: scene)
                    }
                }
                .padding(.top, 10)
                tryItBlock.padding(.top, 22)
                // The lower half stays free for iOS's own sheet (Default 6).
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var header: some View {
        Group {
            if isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Spacer(minLength: 0); skipButton }
                    titleText.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ZStack {
                    titleText.padding(.horizontal, 64)
                    HStack { Spacer(minLength: 0); skipButton }
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var titleText: some View {
        Text(SaveFromSafariCoach.title)
            .font(.headline)
            .foregroundStyle(AppColors.text)
            .multilineTextAlignment(isAccessibilitySize ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var skipButton: some View {
        Button(SaveFromSafariCoach.skip) { dismiss() }
            .font(.body.weight(.medium))
            .foregroundStyle(AppColors.evergreen)
            .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
            .accessibilityIdentifier("saveFromSafari.skip")
    }

    private var notSaved: Bool {
        if case .notSaved = state { return true } else { return false }
    }

    private func steps(lit: Int?) -> some View {
        let words = SaveFromSafariCoach.steps(isPad: isPad)
        let spoken = SaveFromSafariCoach.spokenSteps(isPad: isPad)
        return VStack(spacing: 6) {
            ForEach(words.indices, id: \.self) { index in
                SaveFromSafariStepRow(
                    number: index + 1, text: words[index], spoken: spoken[index],
                    isLit: lit == index
                ) { hold(step: index) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func hold(step: Int) {
        heldStep = step
        holdToken += 1
        let token = holdToken
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(SaveFromSafariCoach.heldSceneSeconds))
            // A later tap holds for its own 6 s. With Reduce Motion the picture changes only on a tap, so it stays.
            if holdToken == token, !reduceMotion { heldStep = nil }
        }
    }

    private var tryItBlock: some View {
        VStack(spacing: 10) {
            if case .notSaved(let reason) = state {
                Label(reason == .extensionFailed ? SaveFromSafariCoach.extensionFailed : SaveFromSafariCoach.notSavedYet,
                      systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(AppColors.ochreText)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("saveFromSafari.notSaved")
            }
            if state == .saving {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(SaveFromSafariCoach.saving)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("saveFromSafari.saving")
            } else {
                Button(action: tryIt) {
                    Text(sheetResult == nil ? SaveFromSafariCoach.tryIt : SaveFromSafariCoach.tryAgain)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isSharing)
                #if canImport(UIKit)
                .background { PopoverAnchorView(anchor: tryItAnchor) }
                #endif
                .accessibilityIdentifier("saveFromSafari.tryIt")
            }
        }
    }

    /// Opens the real share sheet on the sample page. Spoken Margins picked: the app is in front, so no activation
    /// drain comes, and the coach runs one itself.
    private func tryIt() {
        guard !isSharing else { return } // a double tap presents one sheet
        isSharing = true
        sheetResult = nil
        since = nil
        loopStart = Date()
        heldStep = nil // Not saved opens on step 2, whatever was tapped before (`SaveFromSafariCoach.litStep`)
        holdToken += 1
        #if canImport(UIKit)
        ShareFilePresenter.presentReportingActivity(items: [SaveFromSafariCoach.samplePageURL], anchor: tryItAnchor.view) { activityType, completed in
            isSharing = false
            if completed, activityType == SaveFromSafariCoach.shareExtensionActivityType {
                sheetResult = .ours
                since = Date()
                now = Date()
                model.importPendingSourceLinkHandoffs()
            } else {
                sheetResult = completed ? .otherApp : .cancelled
            }
        }
        #endif
    }

    // MARK: Saved

    private func savedView(_ footnote: SaveFromSafariCoachState.SavedFootnote) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "checkmark").accessibilityHidden(true)
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(AppColors.onEvergreen)
                    .frame(width: 84, height: 84)
                    .background(AppColors.evergreen, in: Circle())
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                    .padding(.top, 40)
                Text(SaveFromSafariCoach.savedTitle)
                    .font(.title2)
                    .fontDesign(.serif)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                savedRow(footnote)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                if footnote != .offline && footnote != .later {
                    Button {
                        if let item = savedItem { dismiss(); onPlay(item.id) }
                    } label: {
                        Label(SaveFromSafariCoach.playIt, systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!state.canPlay)
                    .accessibilityIdentifier("saveFromSafari.play")
                }
                Button { dismiss() } label: { Text(SaveFromSafariCoach.done).frame(maxWidth: .infinity) }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("saveFromSafari.done")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(AppColors.bone)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("saveFromSafari.saved")
    }

    private func savedRow(_ footnote: SaveFromSafariCoachState.SavedFootnote) -> some View {
        let title = savedItem?.title ?? SaveFromSafariCoach.sampleTitle
        let host = savedItem?.sourceURL.flatMap { URL(string: $0)?.host() }
            .map { $0.hasSuffix("wikipedia.org") ? SaveFromSafariCoach.sampleHost : $0 } ?? SaveFromSafariCoach.sampleHost
        let line: String
        switch footnote {
        case .ready:
            let length = savedItem.flatMap {
                ItemLengthWords.total(textCharacterCount: $0.textCharacterCount, mediaDurationMs: nil, playbackSpeed: 1)?.visible
            }
            line = [host, length, "Article"].compactMap { $0 }.joined(separator: " · ")
        case .fetching: line = SaveFromSafariCoach.fetching
        case .offline: line = SaveFromSafariCoach.offline
        case .later: line = SaveFromSafariCoach.later
        }
        return HStack(spacing: 12) {
            // The item's art as the Library draws it (a site icon for a page); the glyph while it loads or has none.
            ArtworkThumbnail(
                url: savedItem.flatMap { itemArtwork.url(forItem: $0.id, includingSiteIcon: true) },
                fallback: AnyView(Image(systemName: "doc.text")
                    .font(.title2)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 56, height: 56)
                    .background(AppColors.softGreen))
            )
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(AppColors.text)
                HStack(spacing: 6) {
                    if footnote == .fetching { ProgressView().controlSize(.small) }
                    if footnote == .offline {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(AppColors.ochreText)
                    }
                    Text(line).font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), from \(host). \(line)")
        .accessibilityIdentifier("saveFromSafari.savedRow")
    }
}

/// Holds the UIKit view behind a button, for a popover's `sourceView`. A class, so SwiftUI doesn't redraw on it.
final class PopoverAnchor {
    #if canImport(UIKit)
    weak var view: UIView?
    #else
    var view: AnyObject?
    #endif
}

#if canImport(UIKit)
/// An empty UIKit view the size of the view it sits behind; it hands itself to `anchor`.
struct PopoverAnchorView: UIViewRepresentable {
    let anchor: PopoverAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        anchor.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { anchor.view = uiView }
}
#endif

/// A step's number in its circle. The circle grows with the text: a fixed 26 pt circle let the number spill out of
/// it at the largest text sizes (#6145).
struct SaveFromSafariStepNumber: View {
    let number: Int
    let isLit: Bool
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 26

    var body: some View {
        Text("\(number)")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isLit ? AppColors.onEvergreen : AppColors.evergreen)
            .frame(width: side, height: side)
            .background(isLit ? AppColors.evergreen : Color.clear, in: Circle())
            .overlay { Circle().stroke(AppColors.evergreen, lineWidth: 1.5) }
    }
}

/// One numbered step. A tap shows its scene in the picture and holds it.
private struct SaveFromSafariStepRow: View {
    let number: Int
    let text: String
    let spoken: String
    let isLit: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                SaveFromSafariStepNumber(number: number, isLit: isLit)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isLit ? AppColors.softGreen : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityHint(SaveFromSafariCoach.stepHint)
        .accessibilityIdentifier("saveFromSafari.step.\(number)")
    }
}

/// The Library's Getting started row opens the coach from the root, beside Help (Screens, 9). Play it plays once the
/// coach has gone.
struct SaveFromSafariRootSheet: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @ObservedObject private var watch = ShareSetupWatch.shared
    @State private var itemToPlay: String?

    func body(content: Content) -> some View {
        content.trackedSheet(isPresented: $watch.isRootCoachPresented, onDismiss: {
            guard let itemId = itemToPlay else { return }
            itemToPlay = nil
            _ = model.startItem(id: itemId)
        }) {
            SaveFromSafariSheet { itemToPlay = $0 }
                .environmentObject(model)
        }
    }
}
