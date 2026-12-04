import Foundation

/// Which window is in front when an iPad shows the app in more than one (#5402).
///
/// In Split View or Stage Manager every visible scene is foreground-active, and UIKit lists connected scenes as a set in
/// no fixed order. Taking the first foreground scene can land on a window the listener isn't using; if that one has a
/// sheet up, banner C was held in the window in front, where nothing covers it. The window in front is the one that is
/// key across every scene. Only when no window is key does the rule fall back to the first foreground scene's first
/// window. The app hands in its scenes and windows; this type knows nothing about UIKit, so a host test can lay out any
/// arrangement.
public enum FrontWindow {
    public struct Window<Root> {
        public let isKey: Bool
        public let root: Root?

        public init(isKey: Bool, root: Root?) {
            self.isKey = isKey
            self.root = root
        }
    }

    public struct Scene<Root> {
        public let isForegroundActive: Bool
        public let windows: [Window<Root>]

        public init(isForegroundActive: Bool, windows: [Window<Root>]) {
            self.isForegroundActive = isForegroundActive
            self.windows = windows
        }
    }

    /// The root of the window in front, or nil when there is no window.
    public static func root<Root>(of scenes: [Scene<Root>]) -> Root? {
        if let key = scenes.lazy.flatMap(\.windows).first(where: \.isKey) { return key.root }
        let scene = scenes.first { $0.isForegroundActive } ?? scenes.first
        return scene?.windows.first?.root
    }
}
