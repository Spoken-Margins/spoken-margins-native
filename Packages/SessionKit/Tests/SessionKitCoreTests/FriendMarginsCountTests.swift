import Foundation
@testable import SessionKit
import XCTest

/// #5706: with Ada's 4 Margins and 2 of the listener's, the Margins tab read "Margins 4" and the pane's count "6
/// Margins", and nothing said why. The tab counted every imported Margin (AI stops too) and the pane counted everyone's.
/// Now the tab and the pane's "4 from Ada" count the same friend rows, and "6 Margins" stays the total. Built from a real
/// item through `MarginsControlCenter.rows(item:)`, the path both read.
final class FriendMarginsCountTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)
    private let itemId = "item-5706"
    private let adaDigest = String(repeating: "a", count: 64)

    private struct Friend {
        let layerId: String
        let digest: String
        let label: String
        let count: Int
    }

    private var ada: Friend { Friend(layerId: "layer-ada", digest: adaDigest, label: "Ada", count: 4) }

    private func item(
        friends: [Friend]? = nil, ownCount: Int = 2, stops: Int = 0, ownReplyToAda: Bool = false
    ) -> ItemDetailState {
        var item = ItemDetailState()
        item.id = itemId
        var own = (0..<ownCount).map { ownMargin(id: "own-\($0)", seconds: 60 + $0 * 180) }
        if ownReplyToAda {
            let parent = MarginPacketIdentity(packageDigest: adaDigest, packageScopedId: "layer-ada-1")
            own.append(ownMargin(
                id: "own-reply", seconds: 125,
                replyTo: MarginReplyLink.replying(to: parent, parentConversationId: MarginReplyLink.conversationId(rootedAt: parent))))
        }
        item.interjections = own
        var layers = (friends ?? [ada]).map { (layer($0.layerId, $0.digest, $0.label), $0.count) }
        if stops > 0 { layers.append((layer("layer-stops", "ai-stops:\(String(repeating: "c", count: 64))", "Stops"), stops)) }
        item.importedCommentaryLayers = layers.map(\.0)
        for (layer, count) in layers {
            item.importedCommentaryInterjections[layer.id] = (0..<count).map {
                friendMargin(id: "\(layer.id)-\($0)", layerId: layer.id, seconds: 30 + $0 * 150 + (layer.isStopLayer ? 7 : 0))
            }
        }
        return item
    }

    private func ownMargin(id: String, seconds: Int, replyTo: MarginReplyLink? = nil) -> Interjection {
        var anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "before \(id)", anchorAfter: "")
        anchor.mediaTimeMs = seconds * 1_000
        var margin = Interjection(
            id: id, itemId: itemId, sessionId: "session-5706", targetType: .item, targetId: itemId,
            createdAt: t0.addingTimeInterval(Double(seconds)), roughPercent: 1, anchor: anchor,
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
            transcript: "Mine \(id)", cleanedTranscript: nil, displayText: "Mine \(id)", status: "active",
            isStarredForSharing: nil, captureKind: .written)
        margin.replyTo = replyTo
        return margin
    }

    private func layer(_ id: String, _ digest: String, _ label: String) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: id, itemId: itemId, packageDigest: digest, packageId: "package-\(id)",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "HPR4737", durationMs: 1_500_000),
            displayLabel: label, importedAt: t0, sourceResolutionStatus: .resolved, isEnabled: true)
    }

    private func friendMargin(id: String, layerId: String, seconds: Int) -> ImportedCommentaryInterjection {
        let ms = seconds * 1_000
        return ImportedCommentaryInterjection(
            id: id, layerId: layerId, packageScopedId: id, createdAt: t0.addingTimeInterval(Double(seconds)),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, prefix: "before \(id)", mediaTimeMs: ms),
            approvedTranscript: "Friend \(id)", audioPath: nil, audioDurationMs: nil,
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: ms, confidence: 1),
            firstHeardAt: nil, replyLinks: nil)
    }

    /// What the playback screen draws for the item: the tab's words and the pane's count line under a filter, the way
    /// `PlaybackScreen` and `PlaybackMarginsView` compute them.
    private struct Labels {
        let tab: String
        let tabSpoken: String
        let tabCount: Int
        let rows: [MarginsControlCenter.Row]

        func pane(_ filter: PlaybackMarginsList.Filter) -> MarginsPaneHeader {
            let threads = MarginsTabList.threads(rows)
            return MarginsPaneHeader.decide(
                threads: threads, shown: MarginsTabList.filter(threads, filter), columnNamesItem: false, isAccessibilitySize: false)
        }
    }

    /// The tab reads `friendMargins(item:)`, which skips building threads; it must count what the rows would.
    private func labels(_ item: ItemDetailState, file: StaticString = #filePath, line: UInt = #line) -> Labels {
        let rows = MarginsControlCenter.rows(item: item)
        let friends = MarginsTabList.friendMargins(item: item)
        XCTAssertEqual(friends, MarginsTabList.friendMargins(rows), "the tab's shortcut and the rows disagree", file: file, line: line)
        return Labels(
            tab: PlaybackMarginsTabLabel.title(receivedCount: friends.count),
            tabSpoken: PlaybackMarginsTabLabel.accessibilityLabel(friends: friends), tabCount: friends.count, rows: rows)
    }

    /// Done when 3: for 4 received and 2 own, the tab says 4 and whose, and the pane says 6 with "4 from Ada" beside it.
    func testTheIssuesCaseFourFromAdaAndTwoOwn() {
        let labels = labels(item())
        XCTAssertEqual(labels.tab, "Margins 4")
        XCTAssertEqual(labels.tabSpoken, "Margins, 4 from Ada")
        XCTAssertEqual(labels.pane(.all).count, "6 Margins")
        XCTAssertEqual(labels.pane(.all).fromWords, "4 from Ada")
        XCTAssertEqual(labels.pane(.all).from?.spoken, "4 from Ada")
        XCTAssertEqual(labels.pane(.shared).count, "4 Margins")
        XCTAssertEqual(labels.pane(.shared).fromWords, "from Ada")
        XCTAssertEqual(labels.pane(.mine).count, "2 Margins")
        XCTAssertNil(labels.pane(.mine).from)
    }

    /// An AI stop set comes from the listener's AI, not a friend: it counts in the total and is never "from" anyone, and
    /// the tab no longer counts it (main's tab read "Margins 7" here).
    func testAStopSetCountsInTheTotalAndNeverAsAFriends() {
        let labels = labels(item(stops: 3))
        XCTAssertEqual(labels.tab, "Margins 4")
        XCTAssertEqual(labels.tabSpoken, "Margins, 4 from Ada")
        XCTAssertEqual(labels.pane(.all).count, "9 Margins")
        XCTAssertEqual(labels.pane(.all).fromWords, "4 from Ada")
    }

    /// A reply of yours in Ada's thread is yours: it counts in the total, and Shared shows it with her thread.
    func testYourReplyInAFriendsThreadIsYours() {
        let labels = labels(item(ownReplyToAda: true))
        XCTAssertEqual(labels.tab, "Margins 4")
        XCTAssertEqual(labels.pane(.all).count, "7 Margins")
        XCTAssertEqual(labels.pane(.all).fromWords, "4 from Ada")
        XCTAssertEqual(labels.pane(.shared).count, "5 Margins")
        XCTAssertEqual(labels.pane(.shared).fromWords, "4 from Ada")
    }

    /// The tab and the pane go through two paths (the tab counts the item's rows, the pane its filtered threads), so this
    /// guards the next drift: the tab's number is the friend rows Shared lists, and the line under All repeats it.
    func testTheTabsNumberIsTheFriendRowsSharedLists() {
        let labels = labels(item(stops: 3, ownReplyToAda: true))
        let shared = MarginsTabList.filter(MarginsTabList.threads(labels.rows), .shared).flatMap { $0.entries.map(\.row) }
        XCTAssertEqual(labels.tabCount, shared.filter { !$0.isYours && !$0.isStop }.count)
        XCTAssertEqual(labels.tabCount, 4)
        XCTAssertEqual(labels.pane(.all).fromWords, "\(labels.tabCount) from Ada")
    }

    /// The Margins tab fixture: Sam answers two of the listener's Margins, so Mine shows a friend's Margins too, and two
    /// friends are named.
    func testMineNamesAFriendsReplyInYourThreadAndTheShortcutMatchesTheSeed() {
        var item = ItemDetailState()
        item.id = UITestingLaunchSeed.podcastItemId
        item.interjections = MarginsTabUITestSeed.ownMargins(createdAt: t0) { "UITestMarginsTab/\($0).caf" }
        item.importedCommentaryLayers = MarginsTabUITestSeed.layers(importedAt: t0)
        for layer in item.importedCommentaryLayers {
            item.importedCommentaryInterjections[layer.id] = MarginsTabUITestSeed.friendMargins(
                layerId: layer.id, createdAt: t0) { "UITestMarginsTab/\($0).caf" }
        }
        let labels = labels(item)
        XCTAssertEqual(labels.tab, "Margins 7")
        XCTAssertEqual(labels.tabSpoken, "Margins, 7 from Sam and Rae")
        XCTAssertEqual(labels.pane(.all).count, "10 Margins")
        XCTAssertEqual(labels.pane(.all).fromWords, "7 from Sam and Rae")
        XCTAssertEqual(labels.pane(.mine).count, "5 Margins")
        XCTAssertEqual(labels.pane(.mine).fromWords, "2 from Sam")
    }

    /// A hidden sender is out of both counts, through the shortcut too.
    func testAHiddenSenderLeavesTheTabAndTheShortcut() {
        let samSender = String(repeating: "5a", count: 16)
        let sam = Friend(layerId: "layer-sam", digest: String(repeating: "5", count: 64), label: "Sam", count: 2)
        var item = item(friends: [ada, sam])
        item.importedCommentaryLayers = item.importedCommentaryLayers.map { layer in
            var layer = layer
            if layer.id == "layer-sam" { layer.senderId = samSender }
            return layer
        }
        var hidden = HiddenSenders()
        XCTAssertTrue(hidden.hide(samSender, displayLabel: "Sam"))
        let friends = MarginsTabList.friendMargins(item: item, hiddenSenders: hidden)
        XCTAssertEqual(friends, MarginsTabList.friendMargins(MarginsControlCenter.rows(item: item, hiddenSenders: hidden)))
        XCTAssertEqual(PlaybackMarginsTabLabel.accessibilityLabel(friends: friends), "Margins, 4 from Ada")
    }

    func testOnlyYourOwnMarginsAddNothing() {
        let labels = labels(item(friends: []))
        XCTAssertEqual(labels.tab, "Margins")
        XCTAssertEqual(labels.tabSpoken, "Margins")
        XCTAssertEqual(labels.pane(.all).count, "2 Margins")
        XCTAssertNil(labels.pane(.all).from)
    }

    func testOnlyAStopSetLeavesTheTabPlain() {
        let labels = labels(item(friends: [], ownCount: 0, stops: 3))
        XCTAssertEqual(labels.tab, "Margins")
        XCTAssertEqual(labels.pane(.all).count, "3 Margins")
        XCTAssertNil(labels.pane(.all).from)
    }

    func testNamesFollowTheLibraryRowsWords() {
        let sam = Friend(layerId: "layer-sam", digest: String(repeating: "5", count: 64), label: "Sam", count: 2)
        let rae = Friend(layerId: "layer-rae", digest: String(repeating: "7", count: 64), label: "Rae", count: 1)
        let unnamed = Friend(layerId: "layer-x", digest: String(repeating: "9", count: 64), label: "Unsigned sender", count: 2)
        let unnamed2 = Friend(layerId: "layer-y", digest: String(repeating: "8", count: 64), label: "", count: 1)

        let two = labels(item(friends: [ada, sam]))
        XCTAssertEqual(two.tabSpoken, "Margins, 6 from Ada and Sam")
        XCTAssertEqual(two.pane(.all).fromWords, "6 from Ada and Sam")
        XCTAssertEqual(two.pane(.all).from?.shortWords, "6 from 2 friends")
        XCTAssertEqual(two.pane(.all).from?.tightWords, "6")
        // Under Shared every row is a friend's, so the number alone would repeat the count: "6 Margins · 👥 6" (audit on
        // f7f8619). The Design drops the second number there; who sent them stays.
        XCTAssertEqual(two.pane(.shared).count, "6 Margins")
        XCTAssertEqual(two.pane(.shared).fromWords, "from Ada and Sam")
        XCTAssertEqual(two.pane(.shared).from?.tightWords, "2 friends")
        XCTAssertEqual(labels(item(friends: [ada, sam, rae])).pane(.shared).from?.tightWords, "3 friends")

        let three = labels(item(friends: [ada, sam, rae]))
        XCTAssertEqual(three.tabSpoken, "Margins, 7 from 3 friends")
        XCTAssertEqual(three.pane(.all).fromWords, "7 from 3 friends")

        let alone = labels(item(friends: [unnamed]))
        XCTAssertEqual(alone.tabSpoken, "Margins, 2 from a friend")
        XCTAssertEqual(alone.pane(.shared).fromWords, "from a friend")

        let mixed = labels(item(friends: [ada, unnamed]))
        XCTAssertEqual(mixed.pane(.all).fromWords, "6 from Ada and a friend")
        XCTAssertEqual(mixed.pane(.all).from?.shortWords, "6 from 2 friends")

        // Two unnamed senders read as one friend: rows carry no layer id, so they can't be told apart (Default 10).
        let twoUnnamed = labels(item(friends: [unnamed, unnamed2]))
        XCTAssertEqual(twoUnnamed.tabSpoken, "Margins, 3 from a friend")
    }

    func testALongNameIsCutOnScreenAndWholeWhenSpoken() {
        let long = "Bartholomew Fitzgerald-Montgomery"
        let labels = labels(item(friends: [Friend(layerId: "layer-long", digest: adaDigest, label: long, count: 4)]))
        XCTAssertEqual(labels.pane(.all).fromWords, "4 from Bartholomew Fitzgerald-…")
        XCTAssertEqual(labels.pane(.all).from?.spoken, "4 from \(long)")
        // One friend: the name is cut on a small phone rather than dropped.
        XCTAssertEqual(labels.pane(.all).from?.tightWords, "4 from Bartholomew Fitzgerald-…")
        XCTAssertEqual(labels.tabSpoken, "Margins, 4 from \(long)")
    }
}
