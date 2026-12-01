import Foundation

/// The introduction mark on the app side (#4784, Design 2026-11-21, Honest limit 2). A link made on the Mac with
/// `scripts/make-share-link --intro` carries `"answers": "none"` in its sealed preview: it introduces the app and
/// expects no answer, and nobody reads its opens. The mark decides words only, never a permission: an unknown value, a
/// wrong type, or a preview that can't be read all count as no mark, so the app says what it says for a conversation
/// link. It is never written into a packet. The web reads it the same way (`Web/src/app/logic/intro-link.ts`).
public enum ShareLinkIntroMark {
    /// A preview that hasn't answered in this long counts as no mark (#4784 Default 7, as on the web).
    public static let ceiling: TimeInterval = 5
    /// The preview's 16 KB limit plus sealing's header, nonce and tag.
    public static let maximumSealedBytes = ShareLinkPreviewBuilder.maximumPreviewBytes + 1024

    /// True only for a JSON object whose `answers` is exactly the string `"none"`.
    public static func isIntro(previewJSON: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: previewJSON) as? [String: Any] else { return false }
        return object["answers"] as? String == "none"
    }

    /// Opens a sealed preview under the link's key and reads the mark. False when it doesn't open or isn't JSON.
    public static func read(sealed: Data, key: ShareLinkSealing.Key) -> Bool {
        guard let preview = try? ShareLinkSealing.open(sealed, as: .preview, key: key) else { return false }
        return isIntro(previewJSON: preview)
    }
}

/// The share links this app opened that were introduction links (#4784), by link id. A friend's layer that came
/// through one (`ImportedCommentaryLayer.shareLinkId`) gets the introduction words: Share names no one to send to, and
/// nothing says the sender will hear an answer. Kept in UserDefaults under `shareLinkIntroLinks.v1` with no end date,
/// so the words last as long as the layer does; older builds never read the key. No database or packet change.
public struct ShareLinkIntroMarks: @unchecked Sendable {
    public static let defaultsKey = "shareLinkIntroLinks.v1"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func all() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    public func record(id: String) {
        var ids = all()
        guard ids.insert(id).inserted else { return }
        defaults.set(ids.sorted(), forKey: Self.defaultsKey)
    }

    /// Whether `link` is an introduction link, as the opener decides it: a link already kept as one stays one, with no
    /// second request, so a later open whose preview read fails (offline, slow, a fault) can't bring back the opened
    /// notice while Share still reads as an introduction (Claude audit on cfd9fc2, #5595). Otherwise the preview is read
    /// (`ShareLinkPacketDownloader.introMark`) and an introduction is kept. A mark is never taken back: the link's
    /// preview can't change.
    public func resolve(_ link: ShareLinkURL, using downloader: ShareLinkPacketDownloader,
                        ceiling: TimeInterval = ShareLinkIntroMark.ceiling) async -> Bool {
        if all().contains(link.id) { return true }
        let intro = await downloader.introMark(link, ceiling: ceiling)
        if intro { record(id: link.id) }
        return intro
    }
}

extension ImportedCommentaryLayer {
    /// Whether this layer came through an introduction link (`ShareLinkIntroMarks`).
    public func cameThroughIntroLink(_ introLinkIDs: Set<String>) -> Bool {
        shareLinkId.map(introLinkIDs.contains) ?? false
    }
}
