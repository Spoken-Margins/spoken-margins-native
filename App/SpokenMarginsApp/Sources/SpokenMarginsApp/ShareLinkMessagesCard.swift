import LinkPresentation
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

// The card Messages draws for a share link (#5625). A link is sealed (#805), so the server's preview is one generic card
// for every link (#5271). Messages takes a card from the sender's phone instead when the link goes to it as a URL with
// `LPLinkMetadata` (#805 default 4): a picture with the episode's title, show and artwork, "Cole said: “" with dots
// running off its edge (#5809), and a "3 Margins from Cole" pill, and "<episode> · <show>" under it. The card travels only inside the sender's message; nothing here reaches our server.

#if SM_SHARE_LINK_CREATION

/// What the card needs, fixed when the link is made: the words, the link, and where the item's picture is.
struct ShareLinkMessageCard: Equatable, Sendable {
    let card: ShareLinkCard
    let link: URL
    /// The picture the Library shows for the item (`ItemArtworkModel`), or nil for the plain tile.
    let artworkURL: URL?

    /// The card as Messages reads it. The picture is drawn only when Messages asks for it.
    func metadata(loadArtwork: @escaping @Sendable (URL) async -> UIImage? = ShareLinkMessageCard.loadArtwork) -> LPLinkMetadata {
        let metadata = LPLinkMetadata()
        metadata.originalURL = link
        metadata.url = link
        metadata.title = card.title
        let card = self.card
        let artworkURL = self.artworkURL
        let provider = NSItemProvider()
        provider.registerObject(ofClass: UIImage.self, visibility: .all) { completion in
            let done = PictureCompletion(completion)
            Task.detached(priority: .userInitiated) {
                var artwork: UIImage?
                if let artworkURL { artwork = await loadArtwork(artworkURL) }
                done.call(ShareLinkCardPicture.draw(card: card, artwork: artwork), nil)
            }
            return nil
        }
        metadata.imageProvider = provider
        return metadata
    }

    /// How long Messages waits for the artwork before the card falls back to the plain tile.
    static let artworkWait: Duration = .seconds(4)

    /// The Library's loader at the Now Playing card's size. It is on disk when the item was played; otherwise it comes
    /// from the publisher's image address now, on the sender's share tap, and the tile is used if it takes too long.
    @Sendable static func loadArtwork(_ url: URL) async -> UIImage? {
        await withTaskGroup(of: UIImage?.self) { group in
            group.addTask {
                await ArtworkThumbnailLoader.shared.thumbnail(for: url, maxPixelSize: ArtworkThumbnailLoader.nowPlayingPixelSize)
            }
            group.addTask {
                try? await Task.sleep(for: artworkWait)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// Carries the item provider's completion into the task that draws the picture. It is called once, from that task.
private final class PictureCompletion: @unchecked Sendable {
    let call: (NSItemProviderWriting?, Error?) -> Void

    init(_ call: @escaping (NSItemProviderWriting?, Error?) -> Void) {
        self.call = call
    }
}

/// The card's square picture (owner, 2026-12-04: "make a friend want to tap"). Always the paper card of the server's
/// page (#5271), laid out top to bottom:
/// 1. The item's artwork as a small square, when it has one, beside "Spoken Margins" and the show's name.
/// 2. The item's full title, wrapped (up to five lines, shrinking before it cuts), so the friend knows what it is.
/// 3. The hook, "Cole said: “" and dots that run off the right edge, and what tapping gets: "Tap to read it and hear Cole's voice."
/// 4. The pill, "5 Margins from Cole", white on near-black.
/// No Margin is quoted. Text is dark on light paper or white on near-black, so nothing carries meaning by colour.
enum ShareLinkCardPicture {
    static let side: CGFloat = 600

    private static let paper = UIColor(red: 0xF5 / 255, green: 0xF0 / 255, blue: 0xE6 / 255, alpha: 1)
    private static let ink = UIColor(red: 0x17 / 255, green: 0x37 / 255, blue: 0x2F / 255, alpha: 1)
    private static let rule = UIColor(red: 0xD9 / 255, green: 0x75 / 255, blue: 0x4B / 255, alpha: 1)
    private static let muted = UIColor(red: 0x4F / 255, green: 0x5F / 255, blue: 0x58 / 255, alpha: 1)

    private static let margin: CGFloat = 44
    private static let artSide: CGFloat = 128
    private static let pillHeight: CGFloat = 60
    private static let hookFont = UIFont.systemFont(ofSize: 34, weight: .bold)
    private static let quoteFont = UIFont(name: "Georgia-Bold", size: 40) ?? UIFont.systemFont(ofSize: 40, weight: .bold)

    static func draw(card: ShareLinkCard, artwork: UIImage?) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            paper.setFill()
            UIRectFill(bounds)
            let width = bounds.width - 2 * margin

            // 4. The pill along the foot.
            let pillTop = bounds.maxY - margin - pillHeight
            drawPill(card.pill, origin: CGPoint(x: margin, y: pillTop), maxWidth: width)

            // 3. The hook above it: the promise, and "Cole said: “" over it, with the rule beside both.
            let promiseFont = UIFont.systemFont(ofSize: 25, weight: .medium)
            let promiseHeight = height(of: card.promise, font: promiseFont, width: width - 26, lines: 2)
            let promiseTop = pillTop - 22 - promiseHeight
            let hookTop = promiseTop - 8 - quoteFont.lineHeight
            rule.setFill()
            UIRectFill(CGRect(x: margin, y: hookTop + 4, width: 6, height: promiseTop + promiseHeight - hookTop - 4))
            // A long name shrinks the hook rather than cutting its "said:" off; the dots after it run off the edge.
            let hook = fittedHook(card.hook, width: width - 26)
            let line = draw(hook.text, in: CGRect(x: margin + 26, y: hookTop, width: width - 26, height: quoteFont.lineHeight + 4), lines: 1)
            drawTrailingDots(from: line.end, baseline: line.baseline, size: hook.fontSize, to: bounds.maxX, in: context.cgContext)
            draw(NSAttributedString(string: card.promise, attributes: [.font: promiseFont, .foregroundColor: muted]),
                 in: CGRect(x: margin + 26, y: promiseTop, width: width - 26, height: promiseHeight), lines: 2)

            // 1. The header: artwork, "Spoken Margins" and the show.
            var headerLeft = margin
            var headerBottom = margin
            if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
                let art = CGRect(x: margin, y: margin, width: artSide, height: artSide)
                context.cgContext.saveGState()
                UIBezierPath(roundedRect: art, cornerRadius: 18).addClip()
                drawFilling(artwork, in: art)
                context.cgContext.restoreGState()
                headerLeft = art.maxX + 22
                headerBottom = art.maxY
            }
            let headerWidth = bounds.maxX - margin - headerLeft
            let labelFont = UIFont.systemFont(ofSize: 22, weight: .semibold)
            draw(NSAttributedString(string: "Spoken Margins", attributes: [.font: labelFont, .foregroundColor: muted]),
                 in: CGRect(x: headerLeft, y: margin, width: headerWidth, height: labelFont.lineHeight), lines: 1)
            var textBottom = margin + labelFont.lineHeight
            if let show = card.show {
                let showFont = UIFont.systemFont(ofSize: 27, weight: .semibold)
                let showLines = artwork == nil ? 1 : 3
                let showHeight = height(of: show, font: showFont, width: headerWidth, lines: showLines)
                draw(NSAttributedString(string: show, attributes: [.font: showFont, .foregroundColor: ink]),
                     in: CGRect(x: headerLeft, y: textBottom + 4, width: headerWidth, height: showHeight), lines: showLines)
                textBottom += 4 + showHeight
            }
            headerBottom = max(headerBottom, textBottom)

            // 2. The full title in the room left, at the largest size that fits it whole, cut only at the smallest.
            let titleTop = headerBottom + 22
            let room = CGRect(x: margin, y: titleTop, width: width, height: max(hookTop - 24 - titleTop, 0))
            var titleFont = UIFont.systemFont(ofSize: 42, weight: .bold)
            for size in stride(from: 42, through: 26, by: -2) {
                titleFont = UIFont.systemFont(ofSize: CGFloat(size), weight: .bold)
                if height(of: card.itemTitle, font: titleFont, width: width, lines: 0) <= room.height { break }
            }
            let titleLines = max(Int(room.height / titleFont.lineHeight), 1)
            draw(NSAttributedString(string: card.itemTitle, attributes: [.font: titleFont, .foregroundColor: ink]),
                 in: room, lines: titleLines)
        }
    }

    /// The hook as drawn: "Cole said: “" and the size it was set at.
    struct Hook {
        let text: NSAttributedString
        let fontSize: CGFloat
    }

    /// "Cole said: “" at the largest size from 34 down to 22 that leaves room for three dots before the right margin, so
    /// a long name shrinks the line rather than losing "said:". The quote never closes: the dots carry it off the card.
    static func fittedHook(_ hook: String, width: CGFloat) -> Hook {
        var fitted = Hook(text: NSAttributedString(), fontSize: 22)
        for size in stride(from: CGFloat(34), through: 22, by: -2) {
            let text = NSMutableAttributedString(string: hook + " ", attributes: [.font: hookFont.withSize(size), .foregroundColor: ink])
            text.append(NSAttributedString(string: "“", attributes: [.font: quoteFont.withSize(size + 6), .foregroundColor: rule]))
            fitted = Hook(text: text, fontSize: size)
            if ceil(text.size().width) + dotGap(size) + 3 * dotStep(size) <= width { break }
        }
        return fitted
    }

    /// The dots are the size and rhythm of the old "“…”" ellipsis, so the row reads as the quote going on.
    private static func dotDiameter(_ size: CGFloat) -> CGFloat { (size * 0.22).rounded() }
    private static func dotStep(_ size: CGFloat) -> CGFloat { dotDiameter(size) * 2.4 }
    private static func dotGap(_ size: CGFloat) -> CGFloat { dotDiameter(size) * 0.6 }

    /// The quote's words as dots on the hook's baseline, from just after the "“" to `edge`, where the last one is cut
    /// in half. They fade over the last stretch, so the sentence reads as going on past the card (#5809). The spacing
    /// stretches a little so both ends are the same for every name: the same gap after the "“", the same cut.
    private static func drawTrailingDots(from start: CGFloat, baseline: CGFloat, size: CGFloat, to edge: CGFloat, in context: CGContext) {
        let diameter = dotDiameter(size)
        let first = start + dotGap(size) + diameter / 2
        guard edge - first >= dotStep(size) else { return }
        let gaps = ((edge - first) / dotStep(size)).rounded(.down)
        let step = (edge - first) / gaps
        let fade: CGFloat = 160
        for index in 0...Int(gaps) {
            let centre = first + CGFloat(index) * step
            let alpha = centre < edge - fade ? 1 : 0.3 + 0.7 * (edge - centre) / fade
            context.setFillColor(rule.withAlphaComponent(alpha).cgColor)
            context.fillEllipse(in: CGRect(x: centre - diameter / 2, y: baseline - diameter, width: diameter, height: diameter))
        }
    }

    /// Height of `text` wrapped at `width`, at most `lines` lines (0: no limit).
    private static func height(of text: String, font: UIFont, width: CGFloat, lines: Int) -> CGFloat {
        let full = ceil(NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
            .height)
        return lines > 0 ? min(full, ceil(font.lineHeight * CGFloat(lines))) : full
    }

    /// Draws wrapped text, at most `lines` lines, the last cut with "…". Word wrapping, never a truncating line break
    /// mode: that one draws a single line however tall the box (the cause of the one-line "Fixing the House…").
    /// Returns where the text ends on the right and the first line's baseline.
    @discardableResult
    private static func draw(_ text: NSAttributedString, in rect: CGRect, lines: Int) -> (end: CGFloat, baseline: CGFloat) {
        let container = NSTextContainer(size: rect.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = lines
        container.lineBreakMode = .byTruncatingTail
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        let storage = NSTextStorage(attributedString: text)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: glyphs, at: rect.origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: rect.origin)
        guard glyphs.length > 0 else { return (rect.minX, rect.minY) }
        let firstLine = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        return (rect.minX + layout.usedRect(for: container).maxX, rect.minY + firstLine.minY + layout.location(forGlyphAt: glyphs.location).y)
    }

    /// The artwork scaled to cover the square, centred, cropped at the long side.
    private static func drawFilling(_ image: UIImage, in bounds: CGRect) {
        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }

    private static func drawPill(_ words: String, origin: CGPoint, maxWidth: CGFloat) {
        let font = UIFont.systemFont(ofSize: 27, weight: .semibold)
        let measured = NSAttributedString(string: words, attributes: [.font: font])
        let mark = UIImage(systemName: "waveform", withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .semibold))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let gap: CGFloat = 12
        let markWidth = mark.map { $0.size.width + gap } ?? 0
        let textWidth = min(ceil(measured.size().width), maxWidth - 2 * 22 - markWidth)
        let pill = CGRect(x: origin.x, y: origin.y, width: textWidth + markWidth + 44, height: pillHeight)
        UIColor.black.withAlphaComponent(0.82).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: pillHeight / 2).fill()
        var x = pill.minX + 22
        if let mark {
            mark.draw(at: CGPoint(x: x, y: pill.midY - mark.size.height / 2))
            x += markWidth
        }
        draw(NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: UIColor.white]),
             in: CGRect(x: x, y: pill.midY - font.lineHeight / 2, width: textWidth, height: font.lineHeight + 2), lines: 1)
    }
}

/// The link as its own share item, for Messages only (#5625). Messages draws a URL item's card from the metadata the
/// app gives it instead of fetching our page; every other destination gets nothing from this item and keeps the one
/// text with the sentence and the link (#3787).
final class ShareLinkCardItemSource: NSObject, UIActivityItemSource {
    let box: ShareLinkMessageBox
    let card: ShareLinkMessageCard

    init(box: ShareLinkMessageBox, card: ShareLinkMessageCard) {
        self.box = box
        self.card = card
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        card.link
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        ShareLinkMessageBox.splitsLink(for: activityType) ? card.link : nil
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        card.metadata()
    }
}

#endif
