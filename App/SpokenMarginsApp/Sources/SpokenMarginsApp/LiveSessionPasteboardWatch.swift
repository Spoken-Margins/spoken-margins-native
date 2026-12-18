import SessionKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What the live session needs to know about the clipboard to offer Paste for a copied picture (#6389), and nothing
/// more. It reads only `hasImages` and `changeCount`, which never bring up iOS's paste question; the picture itself is
/// read only through the system `PasteButton`, whose tap is the listener's permission.
///
/// The rule for when Paste shows is `LiveSessionPastedPicture.offers` in SessionKit; this type gathers its clipboard facts.
@MainActor
final class LiveSessionPasteboardWatch: ObservableObject {
    static let shared = LiveSessionPasteboardWatch()

    @Published private(set) var hasImages = false
    @Published private(set) var changeCount = 0
    /// The change count of the picture last pasted in a session, until its Margin is cancelled or a new copy is made.
    @Published private(set) var pastedChangeCount: Int?
    /// The pasted picture's Margin is the latest one begun: its cancel gives the picture back to Paste.
    private var pasteIsPending = false

    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        observer = NotificationCenter.default.addObserver(
            forName: UIPasteboard.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    /// Reads the two clipboard facts again: on a change seen inside the app, and when the app comes forward (a copy made
    /// in another app posts no notification here).
    func refresh() {
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        let images = pasteboard.hasImages
        if count != changeCount { changeCount = count }
        if images != hasImages { hasImages = images }
    }

    /// Notes the clipboard's change count the first time the screen sees a session, kept with the session's id so a
    /// session restored after the app was closed still offers a picture copied while it was away. Called from
    /// `onAppear` and when the session changes, never while a view is being drawn. Only the newest few sessions are
    /// kept.
    func noteBaseline(forSession id: String) {
        var stored = defaults.dictionary(forKey: Self.baselinesKey) as? [String: Int] ?? [:]
        guard stored[id] == nil else { return }
        stored[id] = UIPasteboard.general.changeCount
        var order = defaults.stringArray(forKey: Self.baselineOrderKey) ?? []
        order.append(id)
        while order.count > Self.keptBaselines {
            stored[order.removeFirst()] = nil
        }
        defaults.set(stored, forKey: Self.baselinesKey)
        defaults.set(order, forKey: Self.baselineOrderKey)
    }

    /// The change count `noteBaseline` kept for this session; nil before the screen has seen it (Paste is not offered).
    func baseline(forSession id: String) -> Int? {
        (defaults.dictionary(forKey: Self.baselinesKey) as? [String: Int])?[id]
    }

    /// The facts for `LiveSessionPastedPicture.offers`, with the screen's own state.
    func facts(
        session: LiveSession, isRunning: Bool, isRecording: Bool, isCapturingPhoto: Bool, hasPhotoWaiting: Bool
    ) -> LiveSessionPastedPicture.Facts {
        .init(
            kind: session.kind, isRunning: isRunning, isRecording: isRecording, isCapturingPhoto: isCapturingPhoto,
            hasPhotoWaiting: hasPhotoWaiting, clipboardHasImages: hasImages, clipboardChangeCount: changeCount,
            sessionBaselineChangeCount: baseline(forSession: session.id), pastedChangeCount: pastedChangeCount)
    }

    /// A picture was taken from the clipboard: the same copy is not offered again while its Margin is open or kept.
    func didPaste() {
        pastedChangeCount = changeCount
        pasteIsPending = true
    }

    /// Another Margin began, so the pasted picture's Margin is done with: the copy stays used.
    func anotherMarginBegan() {
        pasteIsPending = false
    }

    /// The Margin that took the pasted picture was cancelled or thrown away, or the picture couldn't be used: Paste
    /// offers the same copy again.
    func pastedMarginWasCancelled() {
        guard pasteIsPending else { return }
        pasteIsPending = false
        pastedChangeCount = nil
    }

    private static let baselinesKey = "liveSession.pasteBaselines"
    private static let baselineOrderKey = "liveSession.pasteBaselineOrder"
    private static let keptBaselines = 20

    /// The first image data among the pasted providers. Nil when none could be read or it is empty or oversized
    /// (`LiveSessionPastedPicture.mayRead`), before anything is decoded. On the main actor with its callers, so the
    /// providers (not Sendable) never cross an isolation boundary; the read itself runs in the provider's own queue
    /// and only its completion comes back here.
    static func pictureData(from providers: [NSItemProvider]) async -> Data? {
        for provider in providers {
            guard let type = provider.registeredTypeIdentifiers
                .compactMap(UTType.init)
                .first(where: { $0.conforms(to: .image) }) else { continue }
            let data: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, LiveSessionPastedPicture.mayRead(byteCount: data.count) { return data }
        }
        return nil
    }
}

/// The Paste key of a live session (#6389): the system paste control, icon only, the size and colour of the dock's
/// other add keys, with a small dot that marks it new without relying on colour. Its tap is the listener's permission
/// to read the clipboard, so iOS asks nothing.
struct LiveSessionPasteKey: View {
    let side: CGFloat
    let hint: String
    let identifier: String
    let onPaste: ([NSItemProvider]) -> Void

    var body: some View {
        PasteButton(supportedContentTypes: [.image]) { providers in
            // The paste may arrive off the main thread; the screens' work is the main actor's, as on the other paste keys.
            Task { @MainActor in onPaste(providers) }
        }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.roundedRectangle(radius: 8))
            .controlSize(.large)
            .tint(AppColors.captureBackground)
            .frame(minWidth: side, minHeight: side)
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(AppColors.listeningBackground)
                    .overlay(Circle().stroke(AppColors.captureBackground, lineWidth: 2))
                    .frame(width: 10, height: 10)
                    .padding(5)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(LiveSessionPastedPicture.accessibilityLabel)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

/// The empty picture slot of a Margin already open (the recorder, the writing sheet), with Paste beside it (#6389). It
/// shows where the picture will sit; a paste fills it, and the slot goes.
struct LiveSessionPastedPictureSlot: View {
    let onPaste: ([NSItemProvider]) -> Void
    /// The recorder is on the dark listening colour; the writing sheet is on the panel.
    let onDark: Bool
    let identifier: String

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .stroke(onDark ? AppColors.interjectText.opacity(0.35) : AppColors.border, lineWidth: 1)
                .frame(width: 52, height: 72)
                .overlay(
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(onDark ? AppColors.interjectText : AppColors.secondaryText))
                .accessibilityHidden(true)
            LiveSessionPasteKey(
                side: 52, hint: LiveSessionPastedPicture.openMarginAccessibilityHint, identifier: identifier, onPaste: onPaste)
            Spacer(minLength: 0)
        }
    }
}
