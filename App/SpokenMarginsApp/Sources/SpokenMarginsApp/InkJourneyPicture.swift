import Combine
import SessionKit
import SwiftUI
import UIKit
import WebKit

/// #6008: the four ink pictures of the first screen. Each rests on a still of its last moment (made from the drawing by
/// scripts/ink_stills.mjs); one web view per screen plays the drawing itself over the picture whose turn it is.
///
/// Make one stage per screen (`@StateObject`). The pictures stop it when they all leave the screen and when the app
/// goes to the background; a screen that is covered by a sheet calls `stop()` itself.
@MainActor
final class InkJourneyStage: ObservableObject {
    /// One drawn picture: which drawing, and upright (480 by 700) or wide (900 by 480).
    struct Slot: Equatable {
        var path: FirstRunPath
        var tall: Bool
    }

    /// The picture the web view is over, or nil when all rest on their stills.
    @Published private(set) var slot: Slot?
    /// The web view has had a moment to draw, so the still under it is hidden.
    @Published private(set) var covering = false

    private(set) var webView: WKWebView?
    private var page: InkJourneyPage?
    private var turn: Task<Void, Never>?
    /// The path `stop()` cut off, so `playOnce` can carry on from the same second.
    private var interrupted: FirstRunPath?
    private var playTag = 0
    private var endedTag = 0
    private var unusable = false
    private var picturesOnScreen = 0

    /// iOS's "Auto-Play Animated Images", told by the pictures, which read it from the environment.
    var playsAnimatedImages = true

    private var motionAllowed: Bool {
        !UIAccessibility.isReduceMotionEnabled
            && playsAnimatedImages
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// The first screen: one at a time in reading order, starting 0.6 s from now, each to its end at 1.5 times the
    /// drawing's speed, 0.4 s apart, once round. Then all rest.
    func playRound(tall: Bool) {
        stop()
        interrupted = nil
        turn = Task { [weak self] in
            var pause = Duration.seconds(0.6)
            for path in FirstRunPath.allCases {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                guard await self?.play(Slot(path: path, tall: tall), speed: 1.5, resume: false) == true else { return }
                pause = .seconds(0.4)
            }
        }
    }

    /// One picture at the drawing's own speed (the band on the second screen). If that path was just playing, it
    /// carries on from the same second.
    func playOnce(_ path: FirstRunPath, tall: Bool) {
        let resume = slot?.path == path || interrupted == path
        interrupted = nil
        halt()
        turn = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            _ = await self?.play(Slot(path: path, tall: tall), speed: 1, resume: resume)
        }
    }

    /// Every picture rests on its still.
    func stop() {
        if let slot { interrupted = slot.path }
        halt()
    }

    private func halt() {
        turn?.cancel()
        turn = nil
        rest()
        // Only once the page is in: before that, window.stop is the browser's own and would stop the load.
        if page?.loaded == true { webView?.evaluateJavaScript("window.stop()", completionHandler: nil) }
    }

    private func rest() {
        covering = false
        slot = nil
    }

    /// Plays one picture to its end. False when it was stopped or the page can't be used.
    private func play(_ next: Slot, speed: Double, resume: Bool) async -> Bool {
        // Asked here, after the pictures are on screen and have said what the listener's settings are.
        guard motionAllowed, let view = await loadedView(), !Task.isCancelled,
              let index = FirstRunPath.allCases.firstIndex(of: next.path) else { return false }
        playTag += 1
        let tag = playTag
        let start = resume ? "null" : "0"
        let seconds: Double? = await withCheckedContinuation { continuation in
            view.evaluateJavaScript("window.play(\(index),\(start),\(next.tall),\(speed),\(tag))") { value, _ in
                continuation.resume(returning: value as? Double)
            }
        }
        guard !Task.isCancelled else { return false }
        guard let seconds else {
            giveUp()
            return false
        }
        slot = next
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled else { return false }
        covering = true
        // The deadline is only a ceiling: a picture scrolled off the screen draws no frames and never says it ended.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds + 3))
        while endedTag < tag, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return false }
        }
        rest()
        return true
    }

    /// The one web view, made the first time something is to move. Nil when the bundled page never loads.
    private func loadedView() async -> WKWebView? {
        guard !unusable else { return nil }
        if webView == nil { makeView() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while let page, !page.loaded, !page.failed, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return nil }
        }
        guard page?.loaded == true else {
            giveUp()
            return nil
        }
        return webView
    }

    private func makeView() {
        guard let file = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "InkJourneys"),
              var address = URLComponents(url: file, resolvingAgainstBaseURL: false) else {
            unusable = true
            return
        }
        address.fragment = "tile"
        guard let tile = address.url else {
            unusable = true
            return
        }
        let page = InkJourneyPage(file: file)
        page.ended = { [weak self] tag in self?.endedTag = max(self?.endedTag ?? 0, tag) }
        page.died = { [weak self] in self?.giveUp() }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(page, name: "ink")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 350), configuration: configuration)
        view.navigationDelegate = page
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        self.page = page
        webView = view
        view.loadFileURL(tile, allowingReadAccessTo: file)
    }

    /// The page can't be shown: the stills stay for the rest of this screen.
    private func giveUp() {
        unusable = true
        rest()
        webView = nil
        page = nil
    }

    fileprivate func pictureAppeared() {
        picturesOnScreen += 1
    }

    fileprivate func pictureDisappeared() {
        picturesOnScreen -= 1
        // One turn later, so a change of screen that brings another picture in doesn't count as leaving.
        Task { [weak self] in
            await Task.yield()
            guard let self, self.picturesOnScreen <= 0 else { return }
            self.stop()
        }
    }
}

/// The bundled drawing's only visitor: it may load that one file and nothing else.
@MainActor
private final class InkJourneyPage: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let file: URL
    var loaded = false
    var failed = false
    var ended: (Int) -> Void = { _ in }
    var died: () -> Void = {}

    init(file: URL) {
        self.file = file
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, url.isFileURL,
              url.standardizedFileURL.path == file.standardizedFileURL.path else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        died()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], body["type"] as? String == "ended",
              let tag = body["tag"] as? Int else { return }
        ended(tag)
    }
}

/// One picture: its still, with the stage's web view over it while it plays. Silent, and hidden from VoiceOver (the
/// button around it says what it shows).
struct InkJourneyPicture: View {
    let path: FirstRunPath
    let tall: Bool
    @ObservedObject var stage: InkJourneyStage
    @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages

    init(path: FirstRunPath, tall: Bool, stage: InkJourneyStage) {
        self.path = path
        self.tall = tall
        self.stage = stage
    }

    private var isPlaying: Bool { stage.slot == InkJourneyStage.Slot(path: path, tall: tall) }

    var body: some View {
        Image("InkStill-\(path.rawValue)-\(tall ? "upright" : "wide")")
            .resizable()
            .aspectRatio(tall ? CGSize(width: 480, height: 700) : CGSize(width: 900, height: 480), contentMode: .fit)
            .opacity(isPlaying && stage.covering ? 0 : 1)
            .overlay {
                if isPlaying, let webView = stage.webView {
                    InkJourneyWebHost(webView: webView)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
            .onAppear {
                stage.playsAnimatedImages = playsAnimatedImages
                stage.pictureAppeared()
            }
            .onChange(of: playsAnimatedImages) { _, plays in
                stage.playsAnimatedImages = plays
                if !plays { stage.stop() }
            }
            .onDisappear { stage.pictureDisappeared() }
            .onReceive(Self.stopSignals) { _ in stage.stop() }
    }

    /// The app leaving the front, or the listener or the phone asking for no motion.
    private static var stopSignals: AnyPublisher<Notification, Never> {
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            .NSProcessInfoPowerStateDidChange,
        ]
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) })
            // First: the power state is posted off the main thread, and the filter below runs on it.
            .receive(on: DispatchQueue.main)
            .filter { notification in
                notification.name == UIApplication.didEnterBackgroundNotification
                    || UIAccessibility.isReduceMotionEnabled
                    || ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .eraseToAnyPublisher()
    }
}

/// Holds the one web view; adding it here takes it from the picture it was on before.
private struct InkJourneyWebHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        guard webView.superview !== host else { return }
        webView.frame = host.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(webView)
    }
}
