#if SM_SHARE_LINK_CREATION
import DeviceCheck
import LinkPresentation
import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #487, #3750: what a build that makes links draws around its Share button. The pinned Share button makes the link;
/// under it, nothing while idle, one line after a failed upload, one line when the file goes with the link. The
/// recipient preview's own file share becomes the second choice, "Send as a file". Each rendering is attached so the
/// run's result bundle holds a picture of every state. These are renderings of the views, not screenshots of the flow.
@MainActor
final class ShareAsLinkRenderingTests: XCTestCase {
    /// The preview's width on a 375 pt-wide phone, the narrowest iOS 26 runs on, less 16 pt of padding on each side.
    private static let narrowestWidth: CGFloat = 343

    /// #4135: the one place Apple's `DCError.invalidKey` becomes `keyUnusable`, the only signing failure that replaces
    /// the key. Every other error, `DCError` or not, passes through and leaves the install's identity alone.
    func testOnlyAnInvalidKeyBecomesKeyUnusable() {
        XCTAssertEqual(
            AppAttestDeviceProvider.signingFailure(DCError(.invalidKey)) as? AppAttestFailure, .keyUnusable)
        for code in [DCError.Code.featureUnsupported, .invalidInput, .serverUnavailable] {
            let mapped = AppAttestDeviceProvider.signingFailure(DCError(code))
            XCTAssertNil(mapped as? AppAttestFailure, "a \(code) is not a lost key")
            XCTAssertEqual((mapped as? DCError)?.code, code)
        }
        XCTAssertNil(AppAttestDeviceProvider.signingFailure(URLError(.cancelled)) as? AppAttestFailure)
    }

    /// The Test Desk's offline seed (#6109, `-SMSeedBlockedShareLink`) stays out of every launch without its argument,
    /// a seeded link's outcome is there at once with nothing loaded, and an address that is no share link gets none.
    func testTheOfflineSeedIsOffWithoutItsArgumentAndASeededOutcomeIsKept() throws {
        XCTAssertFalse(ShareLinkUITestSeed.isOn)
        XCTAssertNil(ShareLinkUITestSeed.madeLink())
        XCTAssertNil(ShareLinkUITestSeed.repairLookup())

        let checker = ShareLinkPlayChecker.shared
        let link = try XCTUnwrap(URL(string: "https://seeded-link.invalid/l/\(UUID().uuidString.lowercased())"))
        let id = try XCTUnwrap(checker.seed(link: link, outcome: .problem(.noEpisodeAudio)))
        XCTAssertEqual(checker.outcomes[id], .problem(.noEpisodeAudio))
        XCTAssertNil(checker.seed(link: try XCTUnwrap(URL(string: "https://seeded-link.invalid/x")), outcome: .plays))
    }

    /// The sent-links seed (#6274, `-SMSeedSentLinks`) stays out of every launch without its argument: the app's own
    /// status is the real one, and a heading's seed call adds nothing.
    func testTheSentLinksSeedIsOffWithoutItsArgument() {
        XCTAssertNil(SentLinksUITestSeed.answer)
        XCTAssertNil(SentLinksUITestSeed.status())
        let before = SentLinkStatus.shared.records.count
        SentLinksUITestSeed.seedIfNeeded(itemID: "item")
        XCTAssertEqual(SentLinkStatus.shared.records.count, before)
    }

    /// #3751 audit: sharing by link recorded no share signal (#483), though the file sheet does. The link's sheet now
    /// reports a completed share, and only a completed one.
    func testTheLinkSheetReportsACompletedShareOnly() {
        var shared = 0
        let box = ShareLinkMessageBox(text: "https://example.test/l/abc#k")
        let sheet = ShareLinkActivityView(message: box, companionFile: nil) { shared += 1 }
        let controller = sheet.makeController()
        controller.completionWithItemsHandler?(nil, false, nil, nil)
        XCTAssertEqual(shared, 0, "a cancelled sheet is not a share")
        controller.completionWithItemsHandler?(nil, true, nil, nil)
        XCTAssertEqual(shared, 1)
    }

    /// #3787: a link goes out with a sentence, so the friend does not get a bare address. The sentence and the whole
    /// link, key included, are one text, so no app can keep one and drop the other. #5264: the text comes from an item
    /// source that reads the sender's box when asked, so a check that finished while the sheet was open reaches the send.
    func testTheLinkSheetCarriesTheSentenceAndTheWholeLinkAsOneText() throws {
        let link = URL(string: "https://example.test/l/abc#k")!
        let first = ShareLinkMessage.text(
            for: link, item: .episode, notes: .init(count: 1, allVoice: true), hasAudioOrPage: true, playability: .unknown
        )
        let box = ShareLinkMessageBox(text: first)
        let controller = UIActivityViewController(activityItems: [], applicationActivities: nil)

        let alone = ShareLinkActivityView.activityItems(message: box, companionFile: nil)
        XCTAssertEqual(alone.count, 1)
        let source = try XCTUnwrap(alone.first as? ShareLinkMessageItemSource)
        let placeholder = try XCTUnwrap(source.activityViewControllerPlaceholderItem(controller) as? String)
        XCTAssertEqual(placeholder, first)
        XCTAssertTrue(placeholder.hasPrefix(ShareLinkMessage.sentence))
        XCTAssertTrue(placeholder.hasSuffix("https://example.test/l/abc#k"))
        XCTAssertEqual(source.activityViewController(controller, itemForActivityType: .message) as? String, first)
        XCTAssertEqual(source.activityViewController(controller, itemForActivityType: .copyToPasteboard) as? String, first)

        // The check finds the browser can't play it after the sheet opened: the pick gets the newer text.
        let newer = ShareLinkMessage.text(
            for: link, item: .episode, notes: .init(count: 1, allVoice: true), hasAudioOrPage: true, playability: .cannot
        )
        box.text = newer
        XCTAssertEqual(source.activityViewController(controller, itemForActivityType: .message) as? String, newer)
        XCTAssertNotEqual(newer, first)

        let file = URL(fileURLWithPath: "/tmp/margins.spokenmargins")
        let withFile = ShareLinkActivityView.activityItems(message: box, companionFile: file)
        XCTAssertEqual(withFile.count, 2, "the file still goes in the same message as the link")
        let firstOfTwo = try XCTUnwrap(withFile.first as? ShareLinkMessageItemSource)
        XCTAssertEqual(firstOfTwo.activityViewController(controller, itemForActivityType: .mail) as? String, newer)
    }

    /// #5354 audit: a check that finished while the sheet was open never changed the text, because the sender read the
    /// checker's `@Published` property inside its own subscriber, which runs before the new value is stored. The writer
    /// must take the outcome its subscription delivers. Driven through a real `@Published`, as the checker publishes.
    func testACheckThatFinishesAfterTheLinkChangesTheTextAtOnce() throws {
        let source = PublishedOutcomes()
        let writer = ShareLinkMessageWriter(outcomes: source.$outcomes.eraseToAnyPublisher())
        let link = URL(string: "https://example.test/l/abc#k")!
        let facts = ShareLinkMessage.Facts(
            itemType: .text, notes: .init(count: 1, allVoice: true), hasAudioOrPage: true
        )
        func expected(_ playability: ShareLinkMessage.Playability) -> String {
            ShareLinkMessage.text(for: link, item: .article, notes: facts.notes, hasAudioOrPage: true, playability: playability)
        }

        writer.newLink(replacingLinkID: nil)
        writer.prepared(facts: facts, isSpokenNote: false)
        source.outcomes["abc"] = .checking
        writer.linkReady(link, linkID: "abc")
        XCTAssertEqual(writer.box.text, expected(.unknown))

        // The page answers while the sheet is open: an article page can play (a Substack post's voice, #4421).
        source.outcomes["abc"] = .plays
        XCTAssertEqual(writer.box.text, expected(.plays), "the text must follow the outcome just published, not the one before it")

        source.outcomes["abc"] = .problem(.article)
        XCTAssertEqual(writer.box.text, expected(.cannot))

        // A second link on the same selection: the first link's verdict carries while the new check is unknown.
        writer.newLink(replacingLinkID: "abc")
        source.outcomes["def"] = .checking
        writer.linkReady(URL(string: "https://example.test/l/def#k")!, linkID: "def")
        XCTAssertTrue(writer.box.text.contains("You'll need Spoken Margins on iPhone"), writer.box.text)

        // A new selection forgets it.
        writer.selectionChanged()
        writer.newLink(replacingLinkID: nil)
        writer.linkReady(URL(string: "https://example.test/l/ghi#k")!, linkID: "ghi")
        source.outcomes["ghi"] = .plays
        XCTAssertTrue(writer.box.text.contains("nothing to install"), writer.box.text)
    }

    func testTheStatusLinesAreEmptyUntilALinkFailsOrNeedsItsFile() throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let idle = try render(ShareLinkStatusLines(state: .idle, companionNote: nil), name: "status-idle", size: size)
            let failed = try render(
                ShareLinkStatusLines(state: .useFile(.unavailable), companionNote: nil),
                name: "status-failed", size: size
            )
            let companion = try render(
                ShareLinkStatusLines(state: .making, companionNote: "The file goes in the same message as the link."),
                name: "status-companion", size: size
            )

            XCTAssertLessThan(idle.height, 4, "\(size): an idle Share link drew a line under the button")
            XCTAssertGreaterThan(failed.height, 15, "\(size): a failed upload did not say to send the file")
            XCTAssertGreaterThan(companion.height, 15, "\(size): the companion-file note did not appear")
        }
    }

    /// #4134: each new line draws in the pinned bar and wraps on the narrowest phone. From AX1 it keeps to two lines with
    /// "More", so the longest (the clock line) is no taller there than at the default size plus the button.
    func testTheSenderCheckLinesDrawAndWrapAtEveryTextSize() throws {
        let cases: [ShareLinkFallback] = [.clockWrong, .notVerified, .cantVerify, .phoneCantMakeLinks, .updateNeeded]
        for size in [DynamicTypeSize.large, .accessibility5] {
            for fallback in cases {
                let lines = ShareLinkStatusLines(state: .useFile(fallback), companionNote: nil)
                XCTAssertTrue(lines.hasLines, "\(fallback)")
                let rendered = try render(lines, name: "status-\(fallback)", size: size)
                XCTAssertLessThanOrEqual(rendered.width, Self.narrowestWidth + 1, "\(size): \(fallback) ran off the screen")
                XCTAssertGreaterThan(rendered.height, 15, "\(size): \(fallback) drew no line")
            }
        }
        let clockAtLarge = try render(ShareLinkStatusLines(state: .useFile(.clockWrong), companionNote: nil), name: "clock-large", size: .large)
        let clockAtAX5 = try render(ShareLinkStatusLines(state: .useFile(.clockWrong), companionNote: nil), name: "clock-ax5", size: .accessibility5)
        let twoLinesAtAX5 = try render(
            ShareLinkStatusLines(state: .useFile(.phoneCantMakeLinks), companionNote: nil), name: "short-ax5", size: .accessibility5)
        XCTAssertLessThanOrEqual(clockAtAX5.height, twoLinesAtAX5.height + 1, "from AX1 the long line keeps to two lines and More")
        XCTAssertGreaterThan(clockAtLarge.height, 15)
    }

    /// #4454: the play check's line goes under Share link, wraps at every text size, and a problem is taller than a pass
    /// because it carries its remedy. A pass and a check that couldn't run each draw their one line.
    func testThePlayCheckLineWrapsAtEveryTextSizeAndNeverRunsOffTheScreen() throws {
        let lines: [(String, ShareLinkPlayCheck.Outcome)] = [
            ("plays", .plays),
            ("problem", .problem(.noPostVoice)),
            ("not-checked", .notChecked(.didNotFinish)),
        ]
        for size in [DynamicTypeSize.large, .accessibility5] {
            var heights: [String: CGFloat] = [:]
            for (name, outcome) in lines {
                let line = try XCTUnwrap(ShareLinkPlayCheck.line(for: outcome))
                let rendered = try render(
                    ShareLinkStatusLines(state: .idle, companionNote: nil, playCheckLine: line),
                    name: "playcheck-\(name)", size: size
                )
                XCTAssertLessThanOrEqual(rendered.width, Self.narrowestWidth + 1, "\(size): \(name) ran off the screen")
                XCTAssertGreaterThan(rendered.height, 15, "\(size): \(name) drew no line")
                heights[name] = rendered.height
            }
            XCTAssertGreaterThan(heights["problem"] ?? 0, heights["plays"] ?? .infinity, "\(size): a problem carries its remedy")
            XCTAssertTrue(ShareLinkStatusLines(state: .idle, companionNote: nil, playCheckLine: ShareLinkPlayCheck.line(for: .plays)).hasLines)
            XCTAssertFalse(ShareLinkStatusLines(state: .idle, companionNote: nil, playCheckLine: nil).hasLines)
        }
    }

    /// #4454, #4783: the hidden web view may load only the hosts it names (the link's, the web listener's, the link
    /// servers'), and the rule list that says so must be valid JSON with each host escaped, or WebKit refuses it and no
    /// check can run.
    /// #5625: Messages drew our generic page card for every link, so a friend couldn't tell what the episode was.
    /// With a card, Messages gets the sentence alone plus the link as its own URL item carrying the phone's metadata
    /// (episode and show, and a picture); every other destination still gets the one text with the sentence and link.
    func testMessagesGetsTheLinkWithTheEpisodesCardAndOthersGetTheOneText() throws {
        let link = URL(string: "https://example.test/l/abc#k")!
        let sentence = "I left you a voice note on a podcast. Tap the link, then Play. It works in your browser, nothing to install."
        let full = "\(sentence)\n\n\(link.absoluteString)"
        let card = ShareLinkMessageCard(
            card: ShareLinkCard(
                itemTitle: "Fixing the House with Proportional Representation with Lee Drutman", show: "The Ezra Klein Show",
                title: "Fixing the House with Proportional Representation with Lee Drutman · The Ezra Klein Show",
                pill: "5 Margins from Cole", hook: "Cole said:", promise: "Tap to read them and hear Cole’s voice."),
            link: link, artworkURL: nil)
        let box = ShareLinkMessageBox(text: full, sentence: sentence, card: card)
        let controller = UIActivityViewController(activityItems: [], applicationActivities: nil)

        let items = ShareLinkActivityView.activityItems(message: box, companionFile: nil)
        XCTAssertEqual(items.count, 2)
        let text = try XCTUnwrap(items[0] as? ShareLinkMessageItemSource)
        let linkItem = try XCTUnwrap(items[1] as? ShareLinkCardItemSource)

        XCTAssertEqual(text.activityViewController(controller, itemForActivityType: .message) as? String, sentence)
        XCTAssertEqual(linkItem.activityViewController(controller, itemForActivityType: .message) as? URL, link)
        for other: UIActivity.ActivityType in [.mail, .copyToPasteboard, UIActivity.ActivityType("net.whatsapp.WhatsApp.ShareExtension")] {
            XCTAssertEqual(text.activityViewController(controller, itemForActivityType: other) as? String, full, "\(other.rawValue)")
            XCTAssertNil(linkItem.activityViewController(controller, itemForActivityType: other), "\(other.rawValue)")
        }

        let metadata = try XCTUnwrap(linkItem.activityViewControllerLinkMetadata(controller))
        XCTAssertEqual(metadata.title, "Fixing the House with Proportional Representation with Lee Drutman · The Ezra Klein Show")
        XCTAssertEqual(metadata.url, link)
        XCTAssertEqual(metadata.originalURL, link)
        let provider = try XCTUnwrap(metadata.imageProvider)
        let loaded = expectation(description: "the card's picture loads")
        nonisolated(unsafe) var picture: UIImage?
        provider.loadObject(ofClass: UIImage.self) { image, _ in
            picture = image as? UIImage
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 30)
        let image = try XCTUnwrap(picture, "the card's picture provider gave no image")
        XCTAssertEqual(image.size, CGSize(width: ShareLinkCardPicture.side, height: ShareLinkCardPicture.side))
        let attachment = XCTAttachment(image: image)
        attachment.name = "share-link-messages-card-no-artwork"
        attachment.lifetime = .keepAlways
        add(attachment)

        let sheet = ShareLinkActivityView(message: box, companionFile: nil).makeController()
        XCTAssertEqual(sheet.excludedActivityTypes, [.addToReadingList], "a reading list would get the sentence without the link")
    }

    /// #5625: until a link's card exists, Messages gets today's one text, link included, and no second item.
    func testWithNoCardMessagesKeepsTheOneText() throws {
        let full = "Sentence.\n\nhttps://example.test/l/abc#k"
        let box = ShareLinkMessageBox(text: full, sentence: "Sentence.")
        let controller = UIActivityViewController(activityItems: [], applicationActivities: nil)
        let items = ShareLinkActivityView.activityItems(message: box, companionFile: nil)
        XCTAssertEqual(items.count, 1)
        let text = try XCTUnwrap(items.first as? ShareLinkMessageItemSource)
        XCTAssertEqual(text.activityViewController(controller, itemForActivityType: .message) as? String, full)
    }

    /// #5625: the picture with artwork at three shapes, attached for a look; the check is that drawing doesn't fail.
    func testTheCardPictureDrawsOnWideAndTallArtwork() {
        let card = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Bartholomew Wint…", hook: "Bartholomew Wint… said:", promise: "Tap to read what Bartholomew Wint… wrote.")
        for (name, size) in [("square", CGSize(width: 300, height: 300)), ("wide", CGSize(width: 640, height: 360)), ("tall", CGSize(width: 360, height: 640))] {
            let art = UIGraphicsImageRenderer(size: size).image { ctx in
                UIColor.systemTeal.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            }
            let image = ShareLinkCardPicture.draw(card: card, artwork: art)
            XCTAssertEqual(image.size, CGSize(width: ShareLinkCardPicture.side, height: ShareLinkCardPicture.side))
            let attachment = XCTAttachment(image: image)
            attachment.name = "share-link-messages-card-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// #5809: the hook "Cole said: “" runs on in dots past the right margin to the card's edge, as if the sentence goes on,
    /// with and without artwork and for the longest name, which still keeps "said:". Before, the strip past the margin
    /// was bare paper and the hook stopped at "“…”" halfway across.
    func testTheHookRunsOffTheCardsRightEdge() throws {
        let short = ShareLinkCard(
            itemTitle: "Fixing the House with Proportional Representation with Lee Drutman", show: "The Ezra Klein Show",
            title: "Fixing the House · The Ezra Klein Show", pill: "5 Margins from Cole", hook: "Cole said:",
            promise: "Tap to read them and hear Cole’s voice.")
        let long = ShareLinkCard(
            itemTitle: "Are mushroom supplements legit?", show: "Short Wave", title: "Are mushroom supplements legit? · Short Wave",
            pill: "12 Margins from Bartholomew Winterbott…", hook: "Bartholomew Winterbott… said:",
            promise: "Tap to read what Bartholomew Winterbott… wrote.")
        let art = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        let side = ShareLinkCardPicture.side
        let pillTop = side - 44 - 60
        for (name, card, artwork) in [("short", short, nil), ("short-artwork", short, art), ("long-artwork", long, art)] as [(String, ShareLinkCard, UIImage?)] {
            let image = ShareLinkCardPicture.draw(card: card, artwork: artwork)
            let rows = try Self.inkRows(in: image, columns: (side - 40)...(side - 1))
            XCTAssertFalse(rows.isEmpty, "\(name): nothing drawn between the right margin and the card's edge")
            XCTAssertTrue(rows.allSatisfy { $0 > side / 2 && $0 < pillTop }, "\(name): the ink past the margin is not the hook's row: \(rows)")
        }
        let fitted = ShareLinkCardPicture.fittedHook(long.hook, width: side - 2 * 44 - 26)
        XCTAssertTrue(fitted.text.string.hasSuffix("said: “"), fitted.text.string)
        XCTAssertLessThanOrEqual(ceil(fitted.text.size().width), side - 2 * 44 - 26, "the longest name's hook fits before the margin, \"said:\" and all")
        XCTAssertGreaterThanOrEqual(fitted.fontSize, 22)
    }

    /// Point rows of `image` with a pixel in `columns` (points) that isn't the card's paper.
    private static func inkRows(in image: UIImage, columns: ClosedRange<CGFloat>) throws -> [CGFloat] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        let scale = CGFloat(width) / image.size.width
        let paper: [Int] = [0xF5, 0xF0, 0xE6]
        var rows: Set<Int> = []
        for y in 0..<height {
            for x in Int(columns.lowerBound * scale)...min(Int(columns.upperBound * scale), width - 1) {
                let i = (y * width + x) * 4
                if (0..<3).contains(where: { abs(Int(pixels[i + $0]) - paper[$0]) > 12 }) {
                    rows.insert(Int(CGFloat(y) / scale))
                    break
                }
            }
        }
        return rows.sorted().map { CGFloat($0) }
    }

    func testThePlayCheckWebViewBlocksEverythingButItsOwnHosts() throws {
        let rules = ShareLinkPlayCheckRunner.contentRules(hosts: ["spokenmargins.com", "app.spokenmargins.com"])
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rules.utf8)) as? [[String: Any]])
        XCTAssertEqual(parsed.count, 3)
        let block = try XCTUnwrap(parsed.first)
        XCTAssertEqual((block["action"] as? [String: Any])?["type"] as? String, "block")
        XCTAssertEqual((block["trigger"] as? [String: Any])?["url-filter"] as? String, ".*")
        let filters = try parsed.dropFirst().map { allow -> String in
            XCTAssertEqual((allow["action"] as? [String: Any])?["type"] as? String, "ignore-previous-rules")
            return try XCTUnwrap((allow["trigger"] as? [String: Any])?["url-filter"] as? String)
        }
        XCTAssertEqual(filters, ["^https://spokenmargins\\.com/", "^https://app\\.spokenmargins\\.com/"])
        let expressions = try filters.map { try NSRegularExpression(pattern: $0) }
        func matches(_ url: String) -> Bool {
            expressions.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil }
        }
        XCTAssertTrue(matches("https://spokenmargins.com/l/abc/packet"))
        XCTAssertTrue(matches("https://app.spokenmargins.com/assets/index.js"))
        XCTAssertFalse(matches("https://spokenmarginsXcom/"), "the dot is escaped")
        XCTAssertFalse(matches("https://spokenmargins.com.evil.example/"), "the host ends at its slash")
        XCTAssertFalse(matches("https://itunes.apple.com/lookup"), "the page reads Apple only through the app")
        XCTAssertFalse(matches("http://spokenmargins.com/"))
    }

    func testTheReviewStepButtonsFitAtEveryTextSize() throws {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            let back = try render(
                Build23BackToSelectionButton(identifier: "back", action: {}), name: "back", size: size
            )
            let file = try render(
                Build23SendFileButton(isEnabled: true, identifier: "file", action: {}), name: "send-file", size: size
            )
            let preview = try render(Build23PreviewRow(action: {}), name: "preview-row", size: size)
            for (label, rendered) in [("Back to selection", back), ("Send as a file", file), ("Preview row", preview)] {
                XCTAssertLessThanOrEqual(rendered.width, Self.narrowestWidth + 1, "\(size): \(label) ran off the screen")
                XCTAssertAtLeastPoints(rendered.height, 44, "\(size): \(label) is under 44 points high")
            }
            // At ordinary sizes the preview label takes at most two lines, not the five it broke into in a shared row (#3896).
            if size != .accessibility5 {
                XCTAssertLessThan(preview.height, 70, "\(size): the preview row wrapped")
            }
        }
    }

    func testThePreviewStepDrawsShareYourMarginsOnlyWithoutLinks() throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let withoutLinks = try render(
                Build23VerifiedShareActions(isFileShareEnabled: true, onShareFile: {}),
                name: "file-first", size: size
            )
            let withLinks = try render(
                Build23VerifiedShareActions(isFileShareEnabled: true, fileIsSecondChoice: true, onShareFile: {}),
                name: "file-second", size: size
            )
            XCTAssertGreaterThan(withoutLinks.height, 20, "\(size): Share your Margins did not render")
            XCTAssertLessThan(withLinks.height, 4, "\(size): the pinned bar's Send as a file is drawn twice")
        }
    }

    private func render(_ view: some View, name: String, size: DynamicTypeSize) throws -> CGSize {
        let content = view
            .environment(\.dynamicTypeSize, size)
            .background(Color(uiColor: .systemBackground))

        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: Self.narrowestWidth, height: nil)
        renderer.scale = 2
        guard let image = renderer.uiImage else {
            // An empty view renders no image at all; that is a zero size, not a failure.
            return .zero
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "share-as-link-\(name)-\(size)-\(Int(image.size.width))x\(Int(image.size.height))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return CGSize(width: image.size.width, height: image.size.height)
    }
}

/// Publishes like `ShareLinkPlayChecker.outcomes`: a `@Published` property, whose subscribers run before it stores the
/// new value.
@MainActor
private final class PublishedOutcomes: ObservableObject {
    @Published var outcomes: [String: ShareLinkPlayCheck.Outcome] = [:]
}
#endif
