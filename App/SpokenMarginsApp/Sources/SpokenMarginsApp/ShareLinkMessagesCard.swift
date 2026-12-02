import LinkPresentation
import SessionKit
import UIKit

// The card Messages draws for a share link (#5625). A link is sealed (#805), so the server's preview is one generic card
// for every link (#5271). Messages takes a card from the sender's phone instead when the link goes to it as a URL with
// `LPLinkMetadata` (#805 default 4): the episode's picture with a "3 Margins from Cole" pill, and "<episode> · <show>"
// under it. The card travels only inside the sender's message; nothing here reaches our server.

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

/// The card's square picture: the item's artwork with the pill along its foot, or, with no artwork, the paper tile of
/// the server's card (#5271) with the item's title. The pill is white on near-black, so it reads on any artwork and
/// carries no meaning by colour.
enum ShareLinkCardPicture {
    static let side: CGFloat = 600

    private static let paper = UIColor(red: 0xF5 / 255, green: 0xF0 / 255, blue: 0xE6 / 255, alpha: 1)
    private static let ink = UIColor(red: 0x17 / 255, green: 0x37 / 255, blue: 0x2F / 255, alpha: 1)
    private static let rule = UIColor(red: 0xD9 / 255, green: 0x75 / 255, blue: 0x4B / 255, alpha: 1)
    private static let muted = UIColor(red: 0x4F / 255, green: 0x5F / 255, blue: 0x58 / 255, alpha: 1)

    static func draw(card: ShareLinkCard, artwork: UIImage?) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            if let artwork, artwork.size.width > 0, artwork.size.height > 0 {
                drawFilling(artwork, in: bounds)
            } else {
                drawTile(title: card.itemTitle, in: bounds)
            }
            drawPill(card.pill, in: bounds, context: context.cgContext)
        }
    }

    /// The artwork scaled to cover the square, centred, cropped at the long side.
    private static func drawFilling(_ image: UIImage, in bounds: CGRect) {
        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
    }

    private static func drawTile(title: String, in bounds: CGRect) {
        paper.setFill()
        UIRectFill(bounds)
        rule.setFill()
        UIRectFill(CGRect(x: 56, y: 96, width: 6, height: 300))
        let label = NSAttributedString(string: "Spoken Margins", attributes: [
            .font: UIFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: muted,
        ])
        label.draw(at: CGPoint(x: 92, y: 96))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let titleText = NSAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 50, weight: .bold), .foregroundColor: ink, .paragraphStyle: paragraph,
        ])
        // Four lines at most; the rest is cut with "…".
        titleText.draw(with: CGRect(x: 92, y: 150, width: bounds.width - 92 - 56, height: 246),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    private static func drawPill(_ words: String, in bounds: CGRect, context: CGContext) {
        let font = UIFont.systemFont(ofSize: 30, weight: .semibold)
        let measured = NSAttributedString(string: words, attributes: [.font: font])
        let mark = UIImage(systemName: "waveform", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold))?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let inset: CGFloat = 28
        let gap: CGFloat = 12
        let height: CGFloat = 64
        let markWidth = mark.map { $0.size.width + gap } ?? 0
        let maxTextWidth = bounds.width - 2 * inset - 2 * 24 - markWidth
        let textWidth = min(ceil(measured.size().width), maxTextWidth)
        let pill = CGRect(x: inset, y: bounds.maxY - inset - height, width: textWidth + markWidth + 48, height: height)
        UIColor.black.withAlphaComponent(0.78).setFill()
        UIBezierPath(roundedRect: pill, cornerRadius: height / 2).fill()
        var x = pill.minX + 24
        if let mark {
            mark.draw(at: CGPoint(x: x, y: pill.midY - mark.size.height / 2))
            x += markWidth
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let lineHeight = font.lineHeight
        NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: paragraph])
            .draw(with: CGRect(x: x, y: pill.midY - lineHeight / 2, width: textWidth, height: lineHeight),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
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
