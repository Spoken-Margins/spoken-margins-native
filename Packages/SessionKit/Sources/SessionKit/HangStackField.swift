import Foundation

/// The `stack` field of a `main.hang` record (#5741). A start-of-playback hang's stack runs 64 frames and more deep in
/// Swift's runtime, AttributeGraph, CoreText and SwiftUI before it reaches a frame of the app's own, so keeping the two
/// ends of it (as `main.stuck` does) never named the view: the desk's run on PR #6215 kept 26 of 64 frames and no app
/// frame. This keeps the innermost frames, then every app frame in order, then the outermost frames, within one size.
public enum HangStackField {
    /// The image names of the app's own code: the app executable, and in a Debug build its `.debug.dylib`.
    public static let appImagePrefix = "SpokenMargins"
    public static let innermostKept = 8
    public static let outermostKept = 3
    public static let maxLength = 3_000

    /// Whether a frame, as `MainThreadStackSampler` writes it (`#<n> <image> …`), is in the app's own code.
    public static func isAppFrame(_ frame: String) -> Bool {
        let parts = frame.split(separator: " ", maxSplits: 2)
        return parts.count >= 2 && parts[1].hasPrefix(appImagePrefix)
    }

    /// Frames are innermost first. A run of frames left out reads `…<count>`, so the reader knows how deep it was.
    public static func field(_ frames: [String]) -> String {
        guard !frames.isEmpty else { return "none" }
        let separator = " | "
        var keep = Set<Int>()
        for index in 0..<min(innermostKept, frames.count) { keep.insert(index) }
        for index in max(0, frames.count - outermostKept)..<frames.count { keep.insert(index) }
        let required = keep
        for (index, frame) in frames.enumerated() where isAppFrame(frame) { keep.insert(index) }
        // Over the size: drop app frames from the outermost end first; the innermost ones are nearest the stall.
        func render(_ kept: Set<Int>) -> String {
            var parts: [String] = []
            var skipped = 0
            for index in frames.indices {
                if kept.contains(index) {
                    if skipped > 0 { parts.append("…\(skipped)"); skipped = 0 }
                    parts.append(frames[index])
                } else {
                    skipped += 1
                }
            }
            if skipped > 0 { parts.append("…\(skipped)") }
            return parts.joined(separator: separator)
        }
        var text = render(keep)
        while text.count > maxLength, let drop = keep.subtracting(required).max() {
            keep.remove(drop)
            text = render(keep)
        }
        if text.count > maxLength { text = String(text.prefix(maxLength)) }
        return text
    }
}
