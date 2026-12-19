import SessionKit
import SwiftUI

/// The file of pictures a screenshot shortcut asked to have checked (#5838), beside the live sessions. Every read and
/// write is on this actor, never the main thread.
actor ScreenshotChecksFile {
    static let shared = ScreenshotChecksFile()

    private var url: URL? {
        LiveSessionFileWorker.shared.root?
            .appendingPathComponent("SpokenMargins", isDirectory: true)
            .appendingPathComponent(ScreenshotPictureChecks.fileName)
    }

    /// Lists one picture; a write that fails loses only the question, never the Margin or its picture.
    static func add(_ check: ScreenshotPictureChecks.Check) async {
        await shared.append(check)
    }

    private func append(_ check: ScreenshotPictureChecks.Check) {
        guard let url else { return }
        var checks = ScreenshotPictureChecks.load(from: url)
        checks.add(check)
        try? checks.save(to: url)
    }

    func load() -> ScreenshotPictureChecks {
        url.map(ScreenshotPictureChecks.load(from:)) ?? .init()
    }

    /// Forgets checks by "session/margin" id: the ones shown, whatever the answer (each picture is asked about once),
    /// and the ones whose Margin is gone or no longer asks. A check added since the read is never among them.
    func forget(ids: Set<String>) {
        guard let url, !ids.isEmpty else { return }
        var checks = ScreenshotPictureChecks.load(from: url)
        checks.checks.removeAll { ids.contains($0.id) }
        try? checks.save(to: url)
    }
}

/// Asks once, the next time the app comes forward, about the pictures a screenshot shortcut put on Margins (#5838):
/// "Keep these screenshots?". The sheet is drawn by whichever screen is in front, the live session's or the root's,
/// so it is not lost under a full-screen cover.
@MainActor
final class ScreenshotChecksController: ObservableObject {
    static let shared = ScreenshotChecksController()

    enum Host { case root, liveSession }

    @Published private(set) var rows: [ScreenshotPictureChecks.Row] = []
    @Published var host: Host = .root
    /// The live session screen that is open, so a picture dropped from its session is removed through it: its copy in
    /// memory would otherwise write the picture (or a wordless Margin) back on its next save.
    weak var openSession: LiveSessionController?
    /// Rows the listener marked to lose their picture.
    @Published var removing: Set<String> = []
    private var isLooking = false

    func isShown(on host: Host) -> Bool { !rows.isEmpty && self.host == host }

    private var closedObserver: NSObjectProtocol?

    /// Looks for checks when the app comes forward. Nothing is read on the main thread. The sheet is asked only where it
    /// can show: from the live session screen when that is open (its own sheet waits until no Margin is being made), or
    /// from the root when nothing is presented. Otherwise it looks again once every presentation has closed.
    func look() {
        guard rows.isEmpty, !isLooking else { return }
        isLooking = true
        Task {
            let checks = await ScreenshotChecksFile.shared.load()
            var found: [ScreenshotPictureChecks.Row] = []
            if !checks.checks.isEmpty {
                found = checks.rows(in: await LiveSessionFileWorker.shared.allSessions())
                let asked = Set(found.map(\.id))
                await ScreenshotChecksFile.shared.forget(ids: Set(checks.checks.map(\.id)).subtracting(asked))
            }
            isLooking = false
            guard !found.isEmpty else { return }
            guard openSession != nil || !PresentationTracker.shared.isShowingAny else {
                waitForAllClosed()
                return
            }
            removing = []
            rows = found
        }
    }

    private func waitForAllClosed() {
        guard closedObserver == nil else { return }
        closedObserver = NotificationCenter.default.addObserver(
            forName: PresentationTracker.allClosed, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let observer = self.closedObserver { NotificationCenter.default.removeObserver(observer) }
                self.closedObserver = nil
                self.look()
            }
        }
    }

    func toggle(_ row: ScreenshotPictureChecks.Row) {
        if removing.contains(row.id) { removing.remove(row.id) } else { removing.insert(row.id) }
    }

    /// The button, or the sheet swiped away (which keeps every picture): pictures marked are removed, every shown check
    /// is forgotten, and the sheet goes.
    func finish(removingMarked: Bool) {
        let shown = rows
        let marked = removingMarked ? shown.filter { removing.contains($0.id) } : []
        rows = []
        removing = []
        Task {
            for row in marked {
                if let open = openSession, open.session?.id == row.sessionId {
                    _ = open.removeScreenshotPicture(marginId: row.margin.id)
                } else {
                    await Self.removePicture(of: row)
                }
            }
            await ScreenshotChecksFile.shared.forget(ids: Set(shown.map(\.id)))
            if !marked.isEmpty {
                // The open session screen takes the change in, as for any Margin filed or changed on disk.
                NotificationCenter.default.post(name: LiveSessionSpokenMargins.changedOnDisk, object: nil)
                LiveSessionBoard.shared.refresh()
            }
        }
    }

    /// Removes the picture from a session no screen has open; the Margin goes too only when it has neither words nor a
    /// voice.
    private static func removePicture(of row: ScreenshotPictureChecks.Row) async {
        let files = LiveSessionFileWorker.shared
        let marginId = row.margin.id
        var removedPhoto: LiveSessionPhoto?
        let saved = await files.update(marginId: marginId) { session in
            guard let index = session.margins.firstIndex(where: { $0.id == marginId }), session.margins[index].photo != nil
            else { return false }
            // Decided from the Margin as saved now, not the sheet's copy: words or a voice added since keep the Margin.
            switch ScreenshotPictureChecks.removal(for: session.margins[index]) {
            case .picture: session.margins[index].photo = nil
            case .margin: session.margins.remove(at: index)
            }
            return true
        }
        if saved != nil { removedPhoto = row.margin.photo }
        if let removedPhoto {
            LiveSessionPhotoImages.forget(removedPhoto)
            await files.removePhoto(removedPhoto)
        }
    }
}

/// "Keep these screenshots?" (#5838): each picture with what was said and its time, a round mark to keep (✓) or drop
/// (✕) it, and one button. Nothing is removed until the button; swiping the sheet away keeps them all.
struct ScreenshotChecksSheet: View {
    @ObservedObject var controller: ScreenshotChecksController

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(controller.rows) { row in rowView(row) }
                } header: {
                    Text(ScreenshotPictureChecks.subtitle(sessionTitles: controller.rows.map(\.sessionTitle)))
                        .textCase(nil)
                        .font(.footnote)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
            .navigationTitle(ScreenshotPictureChecks.title)
            .navigationBarTitleDisplayMode(.inline)
            .miniPlayerKeepOut()
            .safeAreaInset(edge: .bottom) {
                Button {
                    controller.finish(removingMarked: true)
                } label: {
                    Text(ScreenshotPictureChecks.buttonTitle(removing: controller.removing.count))
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.primaryAction)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityIdentifier("screenshotChecks.done")
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("screenshotChecks.sheet")
    }

    private func rowView(_ row: ScreenshotPictureChecks.Row) -> some View {
        let removed = controller.removing.contains(row.id)
        let words = row.margin.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let time = LiveSessionPositionMap.clock(row.margin.sessionOffsetMs)
        return Button {
            controller.toggle(row)
        } label: {
            HStack(spacing: 12) {
                if let photo = row.margin.photo {
                    LiveSessionPhotoThumbnail(source: .kept(photo), height: 68, isSquare: false, surface: .page)
                        .frame(width: 48, height: 68)
                        .opacity(removed ? 0.35 : 1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if !words.isEmpty {
                        Text("\u{201C}\(words)\u{201D}").font(.subheadline).foregroundStyle(AppColors.text).lineLimit(2)
                    }
                    Text(removed ? "\(time) · \(ScreenshotPictureChecks.willBeRemovedLine)" : time)
                        .font(.footnote).foregroundStyle(AppColors.secondaryText)
                }
                Spacer(minLength: 8)
                Image(systemName: removed ? "xmark.circle" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(removed ? AppColors.secondaryText : AppColors.evergreen)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.isEmpty ? "Screenshot at \(time)" : "\(words), \(time)")
        .accessibilityValue(removed ? "picture will be removed" : "picture kept")
        .accessibilityHint(removed ? "Keeps the picture" : "Removes the picture; the Margin stays")
        .accessibilityIdentifier("screenshotChecks.row")
    }
}

extension View {
    /// Shows "Keep these screenshots?" from this screen when it is the one in front (#5838).
    /// `isFree` is false while this screen is busy (a Margin being recorded or written, the camera up): the sheet waits.
    func screenshotChecksSheet(on host: ScreenshotChecksController.Host, isFree: Bool = true) -> some View {
        modifier(ScreenshotChecksPresenter(host: host, isFree: isFree))
    }
}

private struct ScreenshotChecksPresenter: ViewModifier {
    let host: ScreenshotChecksController.Host
    let isFree: Bool
    @ObservedObject private var controller = ScreenshotChecksController.shared
    /// A live session or quick recording asked for (Record a Margin, a link, the Live row) takes the screen: the root's
    /// sheet steps aside, keeping its rows, so the cover is never refused under it.
    @ObservedObject private var links = LiveSessionLinkRouter.shared

    private var shows: Bool {
        controller.isShown(on: host) && isFree && (host == .liveSession || links.cover == nil)
    }

    func body(content: Content) -> some View {
        content.trackedSheet(isPresented: Binding(
            get: { shows },
            // Swiped away: every picture is kept, and they are not asked about again. Stepping aside is not a swipe.
            set: { shown in if !shown, shows { controller.finish(removingMarked: false) } }
        )) {
            ScreenshotChecksSheet(controller: controller)
        }
    }
}

/// Help › Margins › "Margins from screenshots" (#5838): the no-setup way in three frames (#6389's Paste), then the
/// shortcut drawn block by block as Shortcuts shows it, and one button that opens Shortcuts.
struct ScreenshotMarginsHelp: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 6) {
                    frame(symbol: "camera.viewfinder", caption: ScreenshotShortcutRecipe.noSetupFrames[0])
                    arrow
                    frame(symbol: "doc.on.doc", caption: ScreenshotShortcutRecipe.noSetupFrames[1])
                    arrow
                    frame(symbol: "doc.on.clipboard", caption: ScreenshotShortcutRecipe.noSetupFrames[2])
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Take a screenshot, tap its preview, Done, then Copy and Delete. Then tap Paste in your live session.")
            }
            Section(ScreenshotShortcutRecipe.shortcutGroupTitle) {
                ForEach(Array(ScreenshotShortcutRecipe.steps.enumerated()), id: \.offset) { index, step in
                    Label {
                        Text(step.text).font(.subheadline)
                    } icon: {
                        Image(systemName: Self.symbol(step.glyph))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Self.tile(step.glyph), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .accessibilityLabel("Step \(index + 1): \(step.text)")
                    .accessibilityIdentifier("help.screenshots.step.\(index + 1)")
                }
            }
            Section {
                Button {
                    if let url = URL(string: "shortcuts://") { openURL(url) }
                } label: {
                    Text(ScreenshotShortcutRecipe.openShortcutsTitle).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.primaryAction)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("help.screenshots.openShortcuts")
            }
        }
        .navigationTitle(ScreenshotShortcutRecipe.title)
    }

    private var arrow: some View {
        Image(systemName: "chevron.right").foregroundStyle(AppColors.secondaryText).padding(.top, 22)
    }

    private func frame(symbol: String, caption: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(AppColors.evergreen)
                .frame(width: 56, height: 56)
                .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 10))
            Text(caption).font(.caption).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private static func symbol(_ glyph: ScreenshotShortcutRecipe.Glyph) -> String {
        switch glyph {
        case .trigger: "bolt.fill"
        case .check: "questionmark"
        case .screenshot: "camera.viewfinder"
        case .record: "waveform"
        case .add: "plus"
        }
    }

    private static func tile(_ glyph: ScreenshotShortcutRecipe.Glyph) -> Color {
        switch glyph {
        case .trigger: .gray
        case .check, .add: AppColors.evergreen
        case .screenshot: .blue
        case .record: AppColors.coral
        }
    }
}
