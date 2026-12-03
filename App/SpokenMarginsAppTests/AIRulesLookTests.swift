@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#4050): draws the Rules screen's AI round trip with seeded records, so a headless session can
/// look at it. Each picture is printed into the test log as base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE`
/// lines for the labels and identifiers on screen. A node that never shows is reported and the shot is still taken.
@MainActor
final class AIRulesLookTests: XCTestCase {
    private let subscription = FeedSubscription(
        id: "look-sub", source: SourceIdentity(id: "look-s", kind: .podcastFeed, canonicalURL: "https://example.com/look.xml", host: "example.com", title: "Hard Fork"),
        state: .active, createdAt: Date().addingTimeInterval(-90 * 86_400))

    func testRulesRoundTrip() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        for key in [AIRulesState.sentAtKey, AIRulesState.lastReplyAtKey, AIRulesState.includeMarginWordsKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try? Gate1AppModel.aiRuleProposalsFile()?.save(nil)
        let (model, marginLink) = try await makeModel()
        let subs = [subscription]

        // 1. The full Talk card above Suggested.
        try await shootRules(model, subs, "rules-talk", waitingFor: "rules.talk.talk")

        // 2. Send my listening, switch off and on, and the file view.
        for words in [false, true] {
            UserDefaults.standard.set(words, forKey: AIRulesState.includeMarginWordsKey)
            let mounted = try mount(SendMyListeningSheet(model: model), size: .large)
            defer { mounted.close() }
            await waitFor(mounted, "the picture") { $0.identifier == "sendListening.picture" }
            try await settle(mounted)
            shoot("send-sheet-\(words ? "words-on" : "words-off")", mounted)
            if words {
                _ = mounted.activate { $0.identifier == "sendListening.view" }
                await waitFor(mounted, "the file") { $0.identifier == "sendListening.file" }
                try await settle(mounted)
                shoot("send-sheet-file-view", mounted)
            }
        }
        UserDefaults.standard.set(false, forKey: AIRulesState.includeMarginWordsKey)

        // 3. Waiting, then a refused paste.
        AIRulesState.shared.noteSent()
        try await shootRules(model, subs, "rules-waiting", waitingFor: "rules.talk.waiting")
        UIPasteboard.general.string = "Just a chat with no block."
        do {
            let mounted = try mount(NavigationStack { RulesScreen(model: model, subscriptions: subs) }, size: .large)
            defer { mounted.close() }
            await waitFor(mounted, "paste") { $0.identifier == "rules.talk.paste" }
            _ = mounted.activate { $0.identifier == "rules.talk.paste" }
            await waitFor(mounted, "the refusal") { $0.identifier == "rules.talk.refusal" }
            try await settle(mounted)
            shoot("rules-waiting-refused", mounted)
        }

        // 4. A reply: two usable rules, two left out, and one Worth sending pick.
        let reply = """
        Here you go:
        ```json
        {"format": "spokenmargins.rules", "version": 1,
         "rules": [
          {"action": "skip", "words": ["crypto", "bitcoin*"], "show": "look-sub", "why": "You stopped early on all four"},
          {"action": "more", "words": ["interview"], "why": "You finish every interview"},
          {"action": "skip", "words": ["golf"], "show": "not-followed"},
          {"action": "louder", "words": ["music"]}
         ],
         "worthSending": [{"link": "\(marginLink)", "why": "It made you laugh"}]}
        ```
        """
        guard case .rules(let content) = AIRulesReply.read(reply) else { return XCTFail("reply not read") }
        let saved = await model.receiveAIRules(content, opensRules: false)
        print("SMNODE receive saved=\(saved) group=\(AIRulesState.shared.group?.proposals.count ?? -1) worth=\(AIRulesState.shared.group?.worthSending.count ?? -1)")
        for (size, name) in [(ContentSizeCategory.large, "default"), (.accessibilityExtraExtraExtraLarge, "ax5")] {
            try await shootRules(model, subs, "rules-from-ai-\(name)", waitingFor: "rules.ai.turnOn", size: size, tall: true)
        }

        // 5. Turn on the first card: it leaves and its rule is in On.
        do {
            let mounted = try mount(NavigationStack { RulesScreen(model: model, subscriptions: subs) }, size: .large, tall: true)
            defer { mounted.close() }
            await waitFor(mounted, "turn on") { $0.identifier == "rules.ai.turnOn" }
            try await settle(mounted)
            let tapped = mounted.activate { $0.identifier == "rules.ai.turnOn" }
            try await settle(mounted)
            try await settle(mounted)
            print("SMNODE turnOn tapped=\(tapped) rules=\(ListeningRulesState.shared.rules.map { "\($0.words)|\($0.isOn)|\($0.origin)" })")
            shoot("rules-after-turn-on", mounted)

            // 6. A Worth sending tap opens that Margin.
            let opened = mounted.activate { ($0.identifier ?? "").hasPrefix("rules.ai.worthSending.") && $0.identifier != "rules.ai.worthSending.done" }
            try await settle(mounted)
            print("SMNODE worthSending tapped=\(opened) loadedSession=\(model.snapshot.sessionId ?? "-") loadedItem=\(model.snapshot.itemId ?? "-") error=\(model.lastError ?? "-")")
        }

        // 7. Everything answered: Talk it over again.
        await model.dismissAIRuleProposals()
        await model.finishWorthSending()
        try await shootRules(model, subs, "rules-talk-again", waitingFor: "rules.talk.again")
    }

    // MARK: Seeding

    private func makeModel() async throws -> (Gate1AppModel, String) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        try store.saveFeedSubscription(subscription)
        let titles = ["Crypto winter is back", "Bitcoin ETFs, explained", "An interview with a robot maker", "Crypto and the election",
                      "The week in AI", "Crypto taxes", "A long interview about chips", "Phones are boring now"]
        for (index, title) in titles.enumerated() {
            try store.saveFeedEntry(FeedEntry(
                id: "look-e\(index)", subscriptionId: subscription.id, canonicalURL: "https://example.com/e\(index)", title: title,
                publishedAt: Date().addingTimeInterval(-Double(index) * 86_400), state: .unseen))
        }
        let itemId = "look-item"
        try store.saveItem(Item(id: itemId, title: "Planet Money: The jingle", mediaType: "podcast", text: nil, externalReference: nil,
                                status: "ready", createdAt: Date().addingTimeInterval(-2 * 86_400)))
        let session = Session(id: "look-session", itemId: itemId, updatedAt: Date().addingTimeInterval(-86_400), status: "in_progress",
                              phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: itemId, position: Position(),
                              completionPercent: 60, playbackRate: 1)
        try store.saveSession(session)
        try store.saveInterjection(Interjection(
            id: "look-margin", itemId: itemId, sessionId: session.id, targetType: .item, targetId: itemId, createdAt: Date().addingTimeInterval(-86_400),
            roughPercent: 30, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 1, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: nil, cleanedTranscript: nil,
            displayText: "The jingle was written in one afternoon and it still runs.", status: "active", captureKind: .written))
        await model.reloadFollowingShowEntries()
        await model.refreshMarginRowsAsync()
        print("SMNODE seeded entries=\(model.followingShowEntries.count) marginRows=\(model.marginRows.count)")
        return (model, MarginDeepLink(sessionId: session.id, marginId: "look-margin").url.absoluteString)
    }

    // MARK: Harness

    private func shootRules(
        _ model: Gate1AppModel, _ subs: [FeedSubscription], _ name: String, waitingFor id: String,
        size: ContentSizeCategory = .large, tall: Bool = false
    ) async throws {
        let mounted = try mount(NavigationStack { RulesScreen(model: model, subscriptions: subs) }, size: size, tall: tall)
        defer { mounted.close() }
        await waitFor(mounted, id) { $0.identifier == id }
        try await settle(mounted)
        shoot(name, mounted)
    }

    private func waitFor(_ mounted: MountedTree, _ description: String, _ matches: (AccessibilityNode) -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if mounted.nodes().contains(where: matches) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("SMNODE missing \(description)")
    }

    private func settle(_ mounted: MountedTree) async throws {
        try await Task.sleep(for: .milliseconds(1500))
        mounted.window.layoutIfNeeded()
    }

    private func mount(_ view: some View, size: ContentSizeCategory, tall: Bool = false) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if tall { frame.size.height = 2400 }
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        window.rootViewController = UIHostingController(rootView: view.environment(\.sizeCategory, size))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func shoot(_ name: String, _ mounted: MountedTree) {
        for node in mounted.nodes() where !(node.label ?? "").isEmpty || !(node.identifier ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        let window = mounted.window
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData()?.base64EncodedString() else { return XCTFail("\(name): no PNG") }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
    }
}
