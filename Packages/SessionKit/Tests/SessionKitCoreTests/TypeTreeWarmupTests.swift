import XCTest
@testable import SessionKit

final class TypeTreeWarmupTests: XCTestCase {
    private protocol Shows { associatedtype Shown }
    private struct Leaf { var count: Int }
    private struct Pair<A, B> { var first: A; var second: B }
    private struct Screen: Shows { typealias Shown = Pair<Leaf, String>; var title: String; var rows: (Leaf, Bool) }
    private final class Model { var screen = Screen(title: "", rows: (Leaf(count: 0), false)) }
    private struct Holder { var model: Model; var make: (Int) -> Leaf; var maybe: Leaf? }

    /// What a caller hands back as `children`: the associated type, as the app does with a view's `Body`.
    private func shown(_ type: Any.Type) -> [Any.Type] {
        func open<S: Shows>(_: S.Type) -> Any.Type { S.Shown.self }
        guard let shows = type as? any Shows.Type else { return [] }
        return [open(shows)]
    }

    private func names(_ types: [Any.Type]) -> [String] { types.map { String(describing: $0) } }

    func testFieldTypesOfStructsAndTuplesInOrder() {
        XCTAssertEqual(names(TypeTreeWarmup.fieldTypes(of: Screen.self)), ["String", "(Leaf, Bool)"])
        XCTAssertEqual(names(TypeTreeWarmup.fieldTypes(of: (Int, Leaf).self)), ["Int", "Leaf"])
        XCTAssertEqual(names(TypeTreeWarmup.fieldTypes(of: Pair<Leaf, Int>.self)), ["Leaf", "Int"])
    }

    func testClassesFunctionsEnumsAndClassFieldsGiveNoFieldTypes() {
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: Model.self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: ((Int) -> Leaf).self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: Leaf?.self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: (any Shows).self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: Any.self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: AnyObject.self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: Leaf.Type.self).isEmpty)
        XCTAssertTrue(TypeTreeWarmup.fieldTypes(of: Never.self).isEmpty)
        // The class field is left out; the function and the optional are kept as types, with nothing inside.
        XCTAssertEqual(names(TypeTreeWarmup.fieldTypes(of: Holder.self)), ["(Int) -> Leaf", "Optional<Leaf>"])
    }

    func testKindsSortedByTheMetadataWord() {
        XCTAssertTrue(TypeTreeWarmup.isStructOrTuple(Leaf.self))
        XCTAssertTrue(TypeTreeWarmup.isStructOrTuple((Int, Leaf).self))
        XCTAssertTrue(TypeTreeWarmup.isStructOrTuple(Pair<Model, Int>.self))
        for other: Any.Type in [Model.self, Leaf?.self, (any Shows).self, ((Int) -> Leaf).self, Any.self, Leaf.Type.self] {
            XCTAssertFalse(TypeTreeWarmup.isStructOrTuple(other), "\(other)")
        }
    }

    /// A struct with an existential field: the walk reaches the existential type and must not read inside it.
    func testAWalkThroughExistentialFieldsDoesNotCrash() {
        struct Boxed { var any: Any; var shows: any Shows; var error: (any Error)? }
        let result = TypeTreeWarmup.walk(roots: [Boxed.self], limit: 100)
        XCTAssertFalse(result.stoppedEarly)
        XCTAssertGreaterThanOrEqual(result.types, 4)
    }

    func testWalkFollowsFieldsAndChildrenEachTypeOnce() {
        var order: [String] = []
        let result = TypeTreeWarmup.walk(roots: [Screen.self, Screen.self], limit: 100, children: shown) {
            order.append(String(describing: $0))
        }
        XCTAssertFalse(result.stoppedEarly)
        XCTAssertEqual(result.types, order.count)
        // Breadth first: the root, its fields in order, then what `children` added; the duplicate root is dropped.
        XCTAssertEqual(Array(order.prefix(4)), ["Screen", "String", "(Leaf, Bool)", "Pair<Leaf, String>"])
        XCTAssertTrue(order.contains("Leaf") && order.contains("Int") && order.contains("Bool"))
        // Every type once, the associated type reached only through `children`.
        XCTAssertEqual(Set(order).count, order.count)
        XCTAssertTrue(order.contains("Pair<Leaf, String>"))
    }

    func testWalkStopsAtTheLimitAndWhenAsked() {
        XCTAssertEqual(TypeTreeWarmup.walk(roots: [Screen.self], limit: 3, children: shown),
                       .init(types: 3, stoppedEarly: true))
        var asked = 0
        let stopped = TypeTreeWarmup.walk(roots: [Screen.self], limit: 100, shouldStop: { asked += 1; return asked > 2 },
                                          children: shown)
        XCTAssertEqual(stopped, .init(types: 2, stoppedEarly: true))
    }

    func testARecursiveFieldTypeEndsTheWalk() {
        struct Node { var next: [Node]; var value: Int }
        let result = TypeTreeWarmup.walk(roots: [Node.self], limit: 1_000)
        XCTAssertFalse(result.stoppedEarly)
        XCTAssertLessThan(result.types, 50)
    }
}
