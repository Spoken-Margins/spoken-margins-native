@_spi(Reflection) import Swift

/// Walks a tree of types so the Swift runtime does its one-time work for each of them ahead of time, on whichever thread
/// calls it (#5741).
///
/// The first start of playback in each launch logged a 550–870 ms main-thread hang, Debug and Release alike. The stacks
/// sat in the runtime's first-use protocol-conformance lookup (`swift_conformsToProtocol…`, `_checkGenericRequirements`)
/// while SwiftUI built the player's views for the first time, under whichever view asked first. Each lookup that misses
/// the runtime's cache scans the app's conformance records, and its answer is then cached for the whole process. So
/// doing the same lookups earlier, off the main thread, leaves the player's first draw with cache hits.
///
/// This type knows nothing of SwiftUI. It visits each type once, starting from `roots`: every stored field's type
/// (structs and tuples; classes, enums, functions and existentials have none it reads), plus whatever `children` adds,
/// which is where the app hands back a view's `Body` type. Touching a generic type's metadata instantiates it and checks
/// its generic requirements, which is the lookup work; `visit` adds the app's own casts.
public enum TypeTreeWarmup {
    public struct Result: Equatable, Sendable {
        /// Types visited.
        public var types: Int
        /// The walk stopped at `limit` or because `shouldStop` said so, with types left unvisited.
        public var stoppedEarly: Bool

        public init(types: Int, stoppedEarly: Bool) {
            self.types = types
            self.stoppedEarly = stoppedEarly
        }
    }

    /// Breadth first from `roots`, each type at most once, at most `limit` types. `shouldStop` is asked before each type.
    public static func walk(
        roots: [Any.Type],
        limit: Int,
        shouldStop: () -> Bool = { false },
        children: (Any.Type) -> [Any.Type] = { _ in [] },
        visit: (Any.Type) -> Void = { _ in }
    ) -> Result {
        var seen = Set<ObjectIdentifier>()
        var queue: [Any.Type] = []
        var next = 0
        func enqueue(_ type: Any.Type) {
            if seen.insert(ObjectIdentifier(type)).inserted { queue.append(type) }
        }
        roots.forEach(enqueue)
        var visited = 0
        while next < queue.count {
            if visited >= limit || shouldStop() { return Result(types: visited, stoppedEarly: true) }
            let type = queue[next]
            next += 1
            visited += 1
            visit(type)
            fieldTypes(of: type).forEach(enqueue)
            children(type).forEach(enqueue)
        }
        return Result(types: visited, stoppedEarly: false)
    }

    /// The types of a struct's or a tuple's stored fields, in order. Empty for every other kind of type: classes are
    /// left out on purpose (a view tree holds its models by reference, and walking a model's fields warms nothing a
    /// view needs).
    public static func fieldTypes(of type: Any.Type) -> [Any.Type] {
        // `_forEachField` dereferences a value for an existential type and crashes, so only structs and tuples go in.
        guard isStructOrTuple(type) else { return [] }
        var types: [Any.Type] = []
        _ = _forEachField(of: type, options: []) { _, _, fieldType, kind in
            if kind != .class { types.append(fieldType) }
            return true
        }
        return types
    }

    /// The type metadata's kind word, which the Swift ABI fixes: 0x200 a struct, 0x301 a tuple. A class's first word is
    /// its isa pointer on Apple platforms, far above both.
    static func isStructOrTuple(_ type: Any.Type) -> Bool {
        let kind = unsafeBitCast(type, to: UnsafeRawPointer.self).load(as: UInt.self)
        return kind == 0x200 || kind == 0x301
    }
}
