@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#4688): the Design's real-use run, on a real podcast found by name over the network and a
/// real article pasted by its link, through the real model and the real item screen and Share Margins sheet. A headless
/// worker may not boot a simulator, so the screens are drawn into the test log as PNGs (`SMSHOT <name> <i>/<n> <data>`),
/// with `SMNODE` lines for the labelled controls and `SMSTEP` lines for what each step saw.
@MainActor
final class ItemShareRealUseLookTests: XCTestCase {
    func testPodcastEpisodeTwoPasses() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()

        // Add › Find a Podcast: search by name, follow the show, add its newest episode to the Library.
        let outcome = await CatalogDrawerModel.makeSearcher().search("Planet Money")
        guard case .results(let results)? = outcome else { return XCTFail("podcast search failed: \(String(describing: outcome))") }
        let shows = results.shows
        let show = try XCTUnwrap(shows.first { $0.isFollowable && $0.feed?.url != nil }, "no followable show")
        let feed = try XCTUnwrap(show.feed?.url)
        print("SMSTEP podcast search: \(shows.count) results, first followable \"\(show.title)\" feed \(feed)")
        let sourceId = try await model.followCatalogFeed(feed)
        let subscription = try XCTUnwrap(model.feedSubscriptions.first { $0.source.id == sourceId }, "no subscription")
        try await pollUntil(timeout: .seconds(90)) { model.followedSourceEntries.contains { $0.subscriptionId == subscription.id } }
        let entries = model.followedSourceEntries.filter { $0.subscriptionId == subscription.id && $0.audioURL != nil }
            .sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
        let entry = try XCTUnwrap(entries.first, "no episode")
        print("SMSTEP followed: \(entries.count) episodes; adding \"\(entry.title)\" published \(String(describing: entry.publishedAt))")
        let item = try await add(entry, to: model)

        try await twoPasses(model, itemId: item, seek: { model.seekMedia(toMediaTimeMs: $0 * 1000) }, places: [9, 30, 3])
        try await shareFromItemScreen(model, itemId: item, name: "episode")

        // A second episode with no Margins: Share says why instead of opening an empty sheet.
        let empty = try XCTUnwrap(entries.dropFirst().first, "no second episode")
        let emptyItem = try await add(empty, to: model)
        try await nothingToShare(model, itemId: emptyItem, name: "episode-empty")
    }

    func testArticleTwoPasses() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()

        // Add › Paste and go with a real article's link.
        let before = Set(model.libraryItems.map(\.id))
        let url = "https://en.wikipedia.org/wiki/Marginalia"
        XCTAssertEqual(model.pasteAndGo(url), .resolvingLink)
        try await pollUntil(timeout: .seconds(90)) { model.libraryItems.contains { !before.contains($0.id) } }
        let row = try XCTUnwrap(model.libraryItems.first { !before.contains($0.id) })
        print("SMSTEP article added: \"\(row.title)\" id \(row.id) from \(url)")

        try await twoPasses(model, itemId: row.id, seek: { model.seekText(toCharOffset: $0 * 40) }, places: [9, 30, 3])
        try await shareFromItemScreen(model, itemId: row.id, name: "article")
    }

    // MARK: - Steps

    private func add(_ entry: FeedEntry, to model: Gate1AppModel) async throws -> String {
        model.importFollowedSourceEntry(entry)
        try await pollUntil(timeout: .seconds(120)) { model.libraryItems.contains { $0.title == entry.title } }
        let row = try XCTUnwrap(model.libraryItems.first { $0.title == entry.title })
        print("SMSTEP in the Library: \"\(row.title)\" id \(row.id)")
        return row.id
    }

    /// Play, two written Margins, Mark complete, a new pass (Start over › Start New Session), one more Margin.
    private func twoPasses(_ model: Gate1AppModel, itemId: String, seek: (Int) -> Bool, places: [Int]) async throws {
        model.openItem(id: itemId)
        model.startItem(id: itemId)
        let first = try XCTUnwrap(model.snapshot.sessionId, "the first pass never started: \(model.statusMessage)")
        for (index, place) in places.prefix(2).enumerated() {
            print("SMSTEP seek to \(place): \(seek(place))")
            model.beginWrittenMargin()
            model.saveWrittenMargin(text: "First listen, Margin \(index + 1), at \(place)")
        }
        model.markItemCompleted(id: itemId)
        model.startNewSession(id: itemId)
        let second = try XCTUnwrap(model.snapshot.sessionId, "the new pass never started: \(model.statusMessage)")
        XCTAssertNotEqual(first, second, "Start New Session reused the first pass")
        print("SMSTEP seek to \(places[2]): \(seek(places[2]))")
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "Replay, Margin 1, at \(places[2])")
        model.refreshMarginRows()
        let own = model.ownMargins(itemId: itemId)
        print("SMSTEP passes \(first) then \(second); own Margins \(own.count): "
              + own.map { "\($0.sessionId)/\($0.id)" }.joined(separator: ", "))
    }

    /// Item screen › header Share › the review lists all three › Share 3 › the iOS share sheet; then ⋯ › Export.
    private func shareFromItemScreen(_ model: Gate1AppModel, itemId: String, name: String) async throws {
        model.openItem(id: itemId)
        for (sizeName, size) in [("default", UIContentSizeCategory.large), ("ax5", .accessibilityExtraExtraExtraLarge)] {
            let coordinator = Build23SharingCoordinator(model: model)
            let mounted = try mount(AnyView(ItemScreenHost(model: model, coordinator: coordinator)), size: size)
            defer { mounted.close() }
            let shotName = "\(name)-\(sizeName)"
            _ = try await mounted.waitForNode("\(shotName) header Share") { $0.identifier == "item.share.button" }
            try await settle(mounted.window)
            dumpNodes("\(shotName)-1-item", mounted, prefixes: ["item."])
            shot("\(shotName)-1-item", mounted.window)

            let opened = await press("\(shotName) header Share", mounted, model: model) { $0.identifier == "item.share.button" }
            XCTAssertTrue(opened, "\(shotName): header Share refused every way of pressing it")
            _ = try await mounted.waitForNode("\(shotName) review") { $0.identifier == "build23.sender.review.share" }
            try await settle(mounted.window)
            let margins = coordinator.snapshot.margins
            print("SMSTEP \(shotName) review: stage \(coordinator.snapshot.stage), \(margins.count) Margins listed, "
                  + "\(coordinator.snapshot.selectionSummary.packetCount) picked; drafts "
                  + model.sharingState.drafts.map { "\($0.interjection.sessionId)/\($0.interjection.id)" }.joined(separator: ", "))
            for margin in margins { print("SMCARD \(shotName) \(margin.id) included=\(margin.isIncluded)") }
            XCTAssertEqual(margins.count, 3, "\(shotName): the review should list both passes' Margins")
            dumpNodes("\(shotName)-2-review", mounted, prefixes: ["build23.sender."])
            shot("\(shotName)-2-review", mounted.window)

            if sizeName == "default" {
                coordinator.send(.setPrivateSharingRightsConfirmed(true))
                try await settle(mounted.window)
                let count = coordinator.snapshot.selectionSummary.packetCount
                XCTAssertTrue(mounted.activate { $0.identifier == "build23.sender.review.share" }, "\(shotName): Share \(count) refused the tap")
                let sendsFile: (AccessibilityNode) -> Bool = {
                    $0.identifier == "build23.sender.share.present" || ($0.identifier == nil && $0.label == "Share \(count)")
                }
                try await pollUntil(timeout: .seconds(60)) {
                    activityController(in: mounted.window) != nil || coordinator.snapshot.previewState == .ready
                }
                if activityController(in: mounted.window) == nil {
                    print("SMSTEP \(shotName) Share \(count) went to the preview first")
                    _ = try await mounted.waitForNode("\(shotName) preview send", sendsFile)
                    try await settle(mounted.window)
                    XCTAssertTrue(mounted.activate(sendsFile), "\(shotName): the preview's send refused the tap")
                    try await pollUntil(timeout: .seconds(60)) { activityController(in: mounted.window) != nil }
                }
                try await settle(mounted.window)
                let activity = try XCTUnwrap(activityController(in: mounted.window), "\(shotName): the iOS share sheet never came up")
                print("SMSTEP \(shotName) Share \(count): iOS share sheet up, stage \(coordinator.snapshot.stage), packets \(count)")
                shot("\(shotName)-3-system-share", mounted.window)
                activity.dismiss(animated: true)
                try await pollUntil(timeout: .seconds(20)) { activityController(in: mounted.window) == nil }
            }
            model.isSharingInterjectionsPresented = false
            try await pollUntil(timeout: .seconds(20)) { chain(mounted.window).count == 1 }
            try await settle(mounted.window)

            // ⋯: Share Margins above Export, and Export opens Export.
            let noun = model.selectedItem.sourceNoun.capitalized
            var menus = barMenus(mounted.window)
            if let button = menuButton(mounted, { $0.label == "\(noun) options" }) {
                print("SMSTEP \(shotName) options button \(type(of: button)) menu=\(button.menu != nil) primary=\(button.showsMenuAsPrimaryAction)")
                if let menu = button.menu { menus.append(("\(noun) options", menu)) }
                if let presented = await presentedMenu(button) { menus.append(("\(noun) options presented", presented)) }
            }
            for (label, menu) in menus {
                print("SMSTEP \(shotName) bar menu \"\(label)\": " + menuRows(menu).joined(separator: " | "))
            }
            XCTAssertTrue(mounted.activate { $0.label == "\(noun) options" } || tapControl(mounted, { $0.label == "\(noun) options" }),
                          "\(shotName): \(noun) options refused the tap")
            try await Task.sleep(for: .seconds(1.5))
            let rows = mounted.nodes().filter { ["Share Margins", "Export"].contains($0.label ?? "") }
            print("SMSTEP \(shotName) ⋯ rows on screen: " + rows.map { "\($0.label ?? "") id=\($0.identifier ?? "-") y=\(Int($0.frame.minY))" }.joined(separator: "; "))
            shot("\(shotName)-4-menu", mounted.window)
            if sizeName == "default" {
                let export = menus.lazy.compactMap { findAction("Export", in: $0.1) }.first
                if let export, runHandler(export) {
                    try? await pollUntil(timeout: .seconds(10)) { model.screen == .export }
                    print("SMSTEP \(shotName) Export row's own action: screen \(model.screen), export session \(model.exportSessionId ?? "nil")")
                } else {
                    print("SMSTEP \(shotName) Export row not reachable as a UIAction")
                }
                model.openItem(id: itemId)
            }
        }
    }

    /// An item with no Margins: header Share brings up the alert that says why, and no sheet.
    private func nothingToShare(_ model: Gate1AppModel, itemId: String, name: String) async throws {
        model.openItem(id: itemId)
        let coordinator = Build23SharingCoordinator(model: model)
        let mounted = try mount(AnyView(ItemScreenHost(model: model, coordinator: coordinator)), size: .large)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("\(name) header Share") { $0.identifier == "item.share.button" }
        try await settle(mounted.window)
        let pressed = await press("\(name) header Share", mounted, model: model) { $0.identifier == "item.share.button" }
        XCTAssertTrue(pressed, "\(name): header Share refused every way of pressing it")
        try await pollUntil(timeout: .seconds(20)) { alertController(in: mounted.window) != nil }
        try await settle(mounted.window)
        let alert = try XCTUnwrap(alertController(in: mounted.window))
        print("SMSTEP \(name) alert: \"\(alert.title ?? "")\" — \"\(alert.message ?? "")\"; buttons \(alert.actions.compactMap(\.title)); "
              + "sheet up: \(model.isSharingInterjectionsPresented)")
        XCTAssertFalse(model.isSharingInterjectionsPresented)
        shot("\(name)-alert", mounted.window)
    }


    // MARK: - Pressing toolbar buttons

    /// Presses a control the way the screen allows: its accessibility action, then the bar button's control, then its
    /// target and action. Stops at the first that starts Share (the sheet or the alert). Prints which worked.
    private func press(_ name: String, _ mounted: MountedTree, model: Gate1AppModel, _ matches: @escaping (AccessibilityNode) -> Bool) async -> Bool {
        let started: () -> Bool = { model.isSharingInterjectionsPresented || alertController(in: mounted.window) != nil }
        let ways: [(String, () -> Bool)] = [
            ("accessibilityActivate", { mounted.activate(matches) }),
            ("control touchUpInside", { tapControl(mounted, matches, event: .touchUpInside) }),
            ("control primaryActionTriggered", { tapControl(mounted, matches, event: .primaryActionTriggered) }),
            ("bar item action", { barItemAction(mounted, matches) }),
        ]
        for (way, run) in ways {
            let ran = run()
            if ran { try? await pollUntil(timeout: .seconds(5)) { started() } }
            print("SMSTEP \(name) by \(way): ran \(ran), started \(started())")
            if started() { return true }
        }
        return false
    }

    // MARK: - Fixtures and drawing

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        return model
    }

    private func mount(_ view: AnyView, size: UIContentSizeCategory) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIHostingController(rootView: view.environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func settle(_ window: UIWindow) async throws {
        try await pollUntil(timeout: .seconds(10)) {
            chain(window).allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed && $0.transitionCoordinator == nil }
        }
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
    }

    private func shot(_ name: String, _ window: UIWindow) {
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

    private func dumpNodes(_ name: String, _ mounted: MountedTree, prefixes: [String]) {
        for node in mounted.nodes() where prefixes.contains(where: { (node.identifier ?? "").hasPrefix($0) }) || node.label == "Share Margins" {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
    }
}

/// The item screen in its navigation stack, presenting Share Margins as the app's root does.
private struct ItemScreenHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
            .sheet(isPresented: $model.isSharingInterjectionsPresented) {
                Build23SenderSharingHost(coordinator: coordinator)
                    .environmentObject(model)
            }
    }
}

@MainActor
private func chain(_ window: UIWindow) -> [UIViewController] {
    var found: [UIViewController] = []
    var next = window.rootViewController
    while let controller = next {
        found.append(controller)
        next = controller.presentedViewController
    }
    return found
}

@MainActor
private func activityController(in window: UIWindow) -> UIActivityViewController? {
    func find(_ controller: UIViewController) -> UIActivityViewController? {
        if let activity = controller as? UIActivityViewController { return activity }
        return controller.children.lazy.compactMap(find).first
    }
    return chain(window).lazy.compactMap(find).first
}

@MainActor
private func alertController(in window: UIWindow) -> UIAlertController? {
    chain(window).lazy.compactMap { $0 as? UIAlertController }.first
}

/// The control under the matching element's centre, sent the event a finger's tap ends with.
@MainActor
private func tapControl(_ mounted: MountedTree, _ matches: (AccessibilityNode) -> Bool, event: UIControl.Event = .touchUpInside) -> Bool {
    guard let node = mounted.nodes().first(where: matches) else { return false }
    let point = CGPoint(x: node.frame.midX, y: node.frame.midY)
    var view = mounted.window.hitTest(mounted.window.convert(point, from: nil), with: nil)
    print("SMSTEP hit at \(point): \(view.map { String(describing: type(of: $0)) } ?? "nothing")")
    while let current = view {
        if let control = current as? UIControl {
            print("SMSTEP control \(type(of: control)) actions \(control.allTargets.count) targets")
            control.sendActions(for: event)
            return true
        }
        view = current.superview
    }
    return false
}

@MainActor
private func navigationBars(_ view: UIView) -> [UINavigationBar] {
    (view as? UINavigationBar).map { [$0] } ?? view.subviews.flatMap(navigationBars)
}

@MainActor
private func barItems(_ window: UIWindow) -> [UIBarButtonItem] {
    navigationBars(window).flatMap { bar in
        (bar.items ?? []).flatMap { ($0.leftBarButtonItems ?? []) + ($0.rightBarButtonItems ?? []) }
    }
}

@MainActor
private func barItemAction(_ mounted: MountedTree, _ matches: (AccessibilityNode) -> Bool) -> Bool {
    for item in barItems(mounted.window) {
        print("SMSTEP bar item title=\(item.title ?? "-") label=\(item.accessibilityLabel ?? "-") id=\(item.accessibilityIdentifier ?? "-") "
              + "action=\(item.action.map(NSStringFromSelector) ?? "-") primary=\(item.primaryAction?.title ?? "-") menu=\(item.menu != nil) "
              + "custom=\(item.customView.map { String(describing: type(of: $0)) } ?? "-")")
    }
    guard let node = mounted.nodes().first(where: matches) else { return false }
    for item in barItems(mounted.window) where item.accessibilityLabel == node.label || item.title == node.label
        || item.accessibilityIdentifier == node.identifier || item.primaryAction?.title == node.label {
        if let action = item.action {
            return UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
        }
        if let primary = item.primaryAction { return runHandler(primary) }
    }
    return false
}

@MainActor
private func barMenus(_ window: UIWindow) -> [(String, UIMenu)] {
    barItems(window).compactMap { item in item.menu.map { (item.accessibilityLabel ?? item.title ?? "-", $0) } }
}

private func menuRows(_ menu: UIMenu) -> [String] {
    menu.children.flatMap { element -> [String] in
        if let sub = element as? UIMenu { return ["[\(sub.title)]"] + menuRows(sub) }
        let attributes = (element as? UIAction).map { $0.attributes.contains(.disabled) ? " (disabled)" : "" } ?? ""
        return ["\(element.title)\(attributes) <\(type(of: element))>"]
    }
}

private func findAction(_ title: String, in menu: UIMenu) -> UIAction? {
    for element in menu.children {
        if let action = element as? UIAction, action.title == title { return action }
        if let sub = element as? UIMenu, let found = findAction(title, in: sub) { return found }
    }
    return nil
}

/// Runs a UIAction's own handler, as choosing it would.
private func runHandler(_ action: UIAction) -> Bool {
    typealias Handler = @convention(block) (UIAction) -> Void
    guard let block = action.value(forKey: "handler") as AnyObject? else { return false }
    unsafeBitCast(block, to: Handler.self)(action)
    return true
}

/// The menu the button would present when tapped: its context-menu configuration's action provider, with any
/// deferred rows (SwiftUI fills a toolbar `Menu` lazily) resolved through their own element providers.
@MainActor
private func presentedMenu(_ button: UIButton) async -> UIMenu? {
    guard let interaction = button.contextMenuInteraction,
          let configuration = button.contextMenuInteraction(interaction, configurationForMenuAtLocation: CGPoint(x: button.bounds.midX, y: button.bounds.midY))
    else {
        print("SMSTEP presentedMenu: no configuration")
        if let menu = button.menu { return await resolveDeferred(menu) } else { return nil }
    }
    typealias Provider = @convention(block) ([UIMenuElement]) -> UIMenu?
    guard hasKey(configuration, "actionProvider"), let block = configuration.value(forKey: "actionProvider") as AnyObject? else {
        print("SMSTEP presentedMenu: configuration has no action provider")
        if let menu = button.menu { return await resolveDeferred(menu) } else { return nil }
    }
    guard let menu = unsafeBitCast(block, to: Provider.self)([]) else { print("SMSTEP presentedMenu: provider gave nil"); return nil }
    print("SMSTEP presentedMenu raw: " + menu.children.map { "\($0.title) <\(type(of: $0))>" }.joined(separator: " | "))
    return await resolveDeferred(menu)
}

@MainActor
private func resolveDeferred(_ menu: UIMenu) async -> UIMenu {
    var children: [UIMenuElement] = []
    for element in menu.children {
        if let sub = element as? UIMenu {
            children.append(await resolveDeferred(sub))
        } else if let deferred = element as? UIDeferredMenuElement {
            typealias Completion = @convention(block) ([UIMenuElement]) -> Void
            typealias Provider = @convention(block) (Completion) -> Void
            guard hasKey(deferred, "elementProvider"), let block = deferred.value(forKey: "elementProvider") as AnyObject? else {
                print("SMSTEP deferred element has no provider"); continue
            }
            let box = DeferredRows()
            let completion: Completion = { if box.rows == nil { box.rows = $0 } }
            unsafeBitCast(block, to: Provider.self)(completion)
            try? await pollUntil(timeout: .seconds(5)) { box.rows != nil }
            print("SMSTEP deferred element gave " + (box.rows.map { "\($0.count) rows" } ?? "nothing in 5 s"))
            children.append(await resolveDeferred(UIMenu(title: "", options: .displayInline, children: box.rows ?? [])))
        } else {
            children.append(element)
        }
    }
    return menu.replacingChildren(children)
}

private final class DeferredRows: @unchecked Sendable { var rows: [UIMenuElement]? }

/// Whether KVC can read `key` without throwing: a property of that name or its `_key` ivar.
private func hasKey(_ object: NSObject, _ key: String) -> Bool {
    object.responds(to: NSSelectorFromString(key)) || class_getInstanceVariable(type(of: object), "_\(key)") != nil
}

/// The button under the matching element's centre that carries a menu.
@MainActor
private func menuButton(_ mounted: MountedTree, _ matches: (AccessibilityNode) -> Bool) -> UIButton? {
    guard let node = mounted.nodes().first(where: matches) else { return nil }
    var view = mounted.window.hitTest(mounted.window.convert(CGPoint(x: node.frame.midX, y: node.frame.midY), from: nil), with: nil)
    while let current = view {
        if let button = current as? UIButton, button.menu != nil { return button }
        view = current.superview
    }
    return nil
}
