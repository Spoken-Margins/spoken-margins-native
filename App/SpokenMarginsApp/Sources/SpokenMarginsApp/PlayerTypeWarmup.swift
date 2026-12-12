import Foundation
import SwiftUI
import SessionKit

/// Warms the Swift runtime for the player's view types off the main thread, once per launch (#5741).
///
/// Every first start of playback in a launch hung the main thread for 550–870 ms (Test Desk on PR #6215, Debug and
/// Release): SwiftUI built the player's views for the first time, and the runtime's first-use conformance lookups for
/// them (`swift_conformsToProtocol…`, `_checkGenericRequirements`) scanned the app's conformance records under
/// whichever view asked first. Those answers are cached for the process, so this walks the same types on a utility
/// queue soon after launch: each view's `Body` type, each modifier's, their stored fields, and the `DynamicProperty`
/// check SwiftUI makes on every field. The player's first draw then finds them cached.
///
/// It reads only type metadata: no view is made, no body runs, nothing touches the model. What it did goes to
/// Diagnostics as `warmup.player` (types walked, milliseconds, whether it stopped early).
enum PlayerTypeWarmup {
    /// A ceiling, not a target: the player's tree is a few thousand types.
    static let typeLimit = 20_000
    /// Stop after this long whatever is left, so a slow device never spends more than this on it.
    static let timeLimit: Duration = .seconds(5)

    /// The player as the app opens it, and the views the desk's stacks named.
    nonisolated static var roots: [Any.Type] {
        [
            PlaybackScreenHost.self, PlaybackScreen.self, PlaybackSourceTitleView.self, NextMarginPill.self,
            FirstMarginPromptCard.self, FirstMarginRing.self, PlaybackMusicLine.self,
        ]
    }

    @MainActor private static var started = false

    /// Starts the walk on a utility queue and hands the result to `done` on the main actor. Only the first call in a
    /// launch does anything: the root's `onAppear`, which calls it, can run again.
    @MainActor static func start(done: @escaping @MainActor @Sendable ([String: String]) -> Void) {
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .utility).async {
            let fields = run()
            Task { @MainActor in done(fields) }
        }
    }

    /// The walk itself, on the calling thread. Returns the Diagnostics fields.
    nonisolated static func run() -> [String: String] {
        let clock = ContinuousClock()
        let began = clock.now
        let result = TypeTreeWarmup.walk(
            roots: roots,
            limit: typeLimit,
            shouldStop: { clock.now - began > timeLimit },
            children: children(of:),
            visit: { _ = $0 as? any DynamicProperty.Type }
        )
        let elapsed = clock.now - began
        let ms = elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
        return ["types": "\(result.types)", "ms": "\(ms)", "stoppedEarly": "\(result.stoppedEarly)"]
    }

    /// What a type adds beyond its stored fields: a view's or a modifier's `Body`, and the content types the
    /// containers below keep only inside a closure.
    nonisolated static func children(of type: Any.Type) -> [Any.Type] {
        var found: [Any.Type] = []
        if let view = type as? any View.Type { found.append(bodyType(of: view)) }
        if let modifier = type as? any ViewModifier.Type { found.append(bodyType(of: modifier)) }
        if let container = type as? any PlayerTypeWarmupContainer.Type { found += container.warmupContent }
        return found
    }

    private nonisolated static func bodyType<V: View>(of _: V.Type) -> Any.Type { V.Body.self }
    private nonisolated static func bodyType<M: ViewModifier>(of _: M.Type) -> Any.Type { M.Body.self }
}

/// A SwiftUI container whose content type a field walk can't reach: it keeps the content in a closure, or in an enum.
protocol PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { get }
}

extension Optional: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Wrapped.self] }
}

extension _ConditionalContent: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [TrueContent.self, FalseContent.self] }
}

extension GeometryReader: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension ForEach: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension ScrollViewReader: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

// The containers below also keep their content in stored fields, which the walk reads when the framework's types carry
// reflection metadata. Naming them as well keeps the walk going down the tree if they don't.

extension ModifiedContent: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self, Modifier.self] }
}

extension TupleView: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [T.self] }
}

extension VStack: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension HStack: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension ZStack: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension Group: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}

extension ScrollView: PlayerTypeWarmupContainer {
    static var warmupContent: [Any.Type] { [Content.self] }
}
