import XCTest
@testable import SessionKit

final class TypeTreeWarmupTests: XCTestCase {
    private protocol Shows { associatedtype Shown }
    private struct Leaf { var count: Int }
    private struct Pair<A, B> { var first: A; var second: B }
    private struct Screen: Shows { typealias Shown = Pair<Leaf, (Leaf, Bool)>; var title: String }
    private struct Wrapper<Content> { var content: Content }
    private final class Model {}

    /// What a caller hands back as `children`: the associated type, as the app does with a view's `Body`, and a
    /// container's content, as the app does for `ModifiedContent` and the stacks.
    private func children(_ type: Any.Type) -> [Any.Type] {
        func shown<S: Shows>(_: S.Type) -> Any.Type { S.Shown.self }
        if let shows = type as? any Shows.Type { return [shown(shows)] }
        if type == Pair<Leaf, (Leaf, Bool)>.self { return [Leaf.self, (Leaf, Bool).self] }
        return []
    }

    private func names(_ types: [Any.Type]) -> [String] { types.map { String(describing: $0) } }

    func testTupleElementTypesInOrder() {
        XCTAssertEqual(names(TypeTreeWarmup.tupleElementTypes(of: (Int, Leaf).self)), ["Int", "Leaf"])
        XCTAssertEqual(names(TypeTreeWarmup.tupleElementTypes(of: (a: String, b: Wrapper<Leaf>, Model, Bool?).self)),
                       ["String", "Wrapper<Leaf>", "Model", "Optional<Bool>"])
        XCTAssertEqual(names(TypeTreeWarmup.tupleElementTypes(of: (Leaf, (Int, Bool)).self)), ["Leaf", "(Int, Bool)"])
        let wide = TypeTreeWarmup.tupleElementTypes(of: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, String).self)
        XCTAssertEqual(wide.count, 11)
        XCTAssertTrue(wide.last == String.self)
    }

    func testEveryOtherKindGivesNoElements() {
        for other: Any.Type in [Leaf.self, Model.self, Leaf?.self, (any Shows).self, ((Int) -> Leaf).self, Any.self,
                                AnyObject.self, Leaf.Type.self, Never.self, Void.self, Pair<Int, Int>.self] {
            XCTAssertTrue(TypeTreeWarmup.tupleElementTypes(of: other).isEmpty, "\(other)")
        }
    }

    func testWalkFollowsTuplesAndChildrenEachTypeOnce() {
        var order: [String] = []
        let result = TypeTreeWarmup.walk(roots: [Screen.self, Screen.self], limit: 100, children: children) {
            order.append(String(describing: $0))
        }
        XCTAssertEqual(result, .init(types: 5, stoppedEarly: false))
        // Breadth first; the duplicate root, and the Leaf reached twice, are visited once.
        XCTAssertEqual(order, ["Screen", "Pair<Leaf, (Leaf, Bool)>", "Leaf", "(Leaf, Bool)", "Bool"])
    }

    func testWalkStopsAtTheLimitAndWhenAsked() {
        XCTAssertEqual(TypeTreeWarmup.walk(roots: [Screen.self], limit: 3, children: children),
                       .init(types: 3, stoppedEarly: true))
        var asked = 0
        let stopped = TypeTreeWarmup.walk(roots: [Screen.self], limit: 100, shouldStop: { asked += 1; return asked > 2 },
                                          children: children)
        XCTAssertEqual(stopped, .init(types: 2, stoppedEarly: true))
    }
}
