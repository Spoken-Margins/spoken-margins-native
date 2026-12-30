import Foundation

/// Where a stall's time went, counted over the probe's ticks (#5741). A `main.hang` record kept one stack, read once, so a
/// start of playback made of many parts named a different view on each run, and `operation` named the last label seen
/// however small its share. Each tick's stack becomes one short name: the innermost frame of the app's own code and the
/// system call it was in, such as `SpokenMarginsApp+0x12 > MediaPlayer -[MPNowPlayingInfoCenter nowPlayingInfo]`. The
/// system call is readable without the build's symbols. Code names and offsets only, never anything of the listener's.
public struct HangProfile: Sendable, Equatable {
    /// At one read per 100 ms this covers the first 3 s of a stall.
    public static let maxSamples = 30
    static let maxNames = 6
    static let maxNameLength = 160

    public private(set) var samples = 0
    private var counts: [String: Int] = [:]

    public init() {}

    /// Counts one stack, innermost frame first, as `MainThreadStackSampler` writes it. An empty read is not counted.
    public mutating func note(_ frames: [String]) {
        guard !frames.isEmpty, samples < Self.maxSamples else { return }
        samples += 1
        counts[Self.name(of: frames), default: 0] += 1
    }

    /// `samples=11 | <name>=4 | <name>=3 | other=4`, the largest first.
    public var field: String {
        let ordered = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        var parts = ["samples=\(samples)"] + ordered.prefix(Self.maxNames).map { "\($0.key)=\($0.value)" }
        let rest = ordered.dropFirst(Self.maxNames).reduce(0) { $0 + $1.value }
        if rest > 0 { parts.append("other=\(rest)") }
        return parts.joined(separator: " | ")
    }

    static func name(of frames: [String]) -> String {
        // Every stack ends in the app's `main`, outside `UIApplicationMain`; it says nothing.
        let inside = frames.prefix { !$0.contains(" UIApplicationMain ") }
        guard let app = inside.firstIndex(where: HangStackField.isAppFrame) else {
            return "no app code > \(image(of: frames[0]))"
        }
        let own = withoutIndex(inside[app])
        if app > 0 { return String("\(own) > \(withoutOffset(withoutIndex(inside[app - 1])))".prefix(maxNameLength)) }
        // The app's own code was running, so its address is wherever the loop had got to and moves with every read.
        // The call that led there stays put when it is the app's too; otherwise the address is rounded to its page.
        let caller = inside.index(after: app)
        if caller < inside.endIndex, HangStackField.isAppFrame(inside[caller]) {
            return String("\(withoutIndex(inside[caller])) > app code".prefix(maxNameLength))
        }
        return String("\(page(of: own)) > itself".prefix(maxNameLength))
    }

    /// `SpokenMarginsApp+0x12f4a8` to `SpokenMarginsApp+0x12f000`; a named frame, `foo + 4`, to `foo`.
    private static func page(of frame: String) -> String {
        guard let plus = frame.range(of: "+0x", options: .backwards),
              let address = UInt64(frame[plus.upperBound...], radix: 16) else { return withoutOffset(frame) }
        return frame[..<plus.lowerBound] + "+0x" + String(address & ~0xfff, radix: 16)
    }

    /// `#3 SwiftUI foo + 4` to `SwiftUI foo + 4`: the same frame at another depth is the same place.
    private static func withoutIndex(_ frame: String) -> String {
        guard frame.hasPrefix("#"), let space = frame.firstIndex(of: " ") else { return frame }
        return String(frame[frame.index(after: space)...])
    }

    private static func withoutOffset(_ frame: String) -> String {
        guard let plus = frame.range(of: " + ", options: .backwards) else { return frame }
        return String(frame[..<plus.lowerBound])
    }

    private static func image(of frame: String) -> String {
        withoutIndex(frame).split(separator: " ").first.map(String.init) ?? "?"
    }
}
