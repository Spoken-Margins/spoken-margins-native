/// Walks a tree of types so the Swift runtime does its one-time work for each of them ahead of time, on whichever thread
/// calls it (#5741).
///
/// The first start of playback in each launch logged a 550–870 ms main-thread hang, Debug and Release alike. The stacks
/// sat in the runtime's first-use protocol-conformance lookup (`swift_conformsToProtocol…`, `_checkGenericRequirements`)
/// while SwiftUI built the player's views for the first time, under whichever view asked first. Each lookup that misses
/// the runtime's cache scans the app's conformance records, and its answer is then cached for the whole process. So
/// doing the same lookups earlier, off the main thread, leaves the player's first draw with cache hits.
///
/// This type knows nothing of SwiftUI. It visits each type once, starting from `roots`: a tuple's element types, plus
/// whatever `children` adds, which is where the app hands back a view's `Body` type and a container's content types.
/// Touching a generic type's metadata instantiates it and checks its generic requirements, which is the lookup work;
/// `visit` adds the app's own casts. It reads no struct's fields: the stdlib's field walk (`_forEachField`) is not in
/// Apple's SDK, and the runtime's field records need its private name demangler.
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
            tupleElementTypes(of: type).forEach(enqueue)
            children(type).forEach(enqueue)
        }
        return Result(types: visited, stoppedEarly: false)
    }

    /// A tuple type's element types, in order; empty for any other type. A `ViewBuilder` block of several views is a
    /// `TupleView` of a tuple, so this is how the walk reaches each of them.
    ///
    /// Read from the tuple's metadata, whose layout the Swift ABI fixes (`TargetTupleTypeMetadata`): the kind word
    /// (0x301), the element count, the labels pointer, then one (type metadata, offset) pair per element, all
    /// pointer-sized. Only a tuple's metadata is read this way: the kind word is checked first.
    public static func tupleElementTypes(of type: Any.Type) -> [Any.Type] {
        guard isTuple(type) else { return [] }
        let base = unsafeBitCast(type, to: UnsafeRawPointer.self)
        let word = MemoryLayout<UInt>.size
        let count = base.load(fromByteOffset: word, as: Int.self)
        guard count >= 0, count < 1_000 else { return [] }
        return (0..<count).map { index in
            base.load(fromByteOffset: 3 * word + index * 2 * word, as: Any.Type.self)
        }
    }

    /// The type metadata's kind word, which the Swift ABI fixes: 0x301 for a tuple. A class's first word is its isa
    /// pointer on Apple platforms, far above it.
    static func isTuple(_ type: Any.Type) -> Bool {
        unsafeBitCast(type, to: UnsafeRawPointer.self).load(as: UInt.self) == 0x301
    }
}
