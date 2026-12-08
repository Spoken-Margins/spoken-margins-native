import Darwin
import MachO
@testable import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// No view in the app has a body whose static type alone takes a big bite of an iPhone's 1 MB main-thread stack (#5993).
///
/// The item page crashed Build 39 on the owner's phone inside `ExperienceItemDetailScreen.body`, with 116 Swift runtime
/// frames above it building the body's type: a `some View` body is one concrete type made of every modifier, stack and
/// `some View` helper it uses, and the runtime builds that type's metadata by recursing through it the first time the
/// screen is drawn. ``ScreenStackBudgetTests`` measures the screens a test can open; this covers every view the app has,
/// including screens no test opens. It finds each non-generic `View` the app declares (from the binary's own conformance
/// records, so a new view is covered with no list to keep), builds its `Body` type on a thread of its own, and measures the
/// stack that took. A view over ``budgetBytes`` must put its deep parts behind `AnyView` or in views of their own.
///
/// Types already built by the host app's own launch read near zero, so a screen on the launch path is measured by
/// ``ScreenStackBudgetTests`` instead.
final class ViewBodyTypeStackCostTests: XCTestCase {
    /// About an eighth of an iPhone's stack for one body's type. Measured before the fix, the item page's body took
    /// far more (see the PR for #5993); the deepest screens after it stay well under.
    static let budgetBytes = 128 * 1024

    func testNoViewsBodyTypeTakesMoreThanItsShareOfTheStack() throws {
        let types = AppViewTypes.nonGenericViews()
        XCTAssertGreaterThan(types.count, 300, "found only \(types.count) views in the app binary, so the conformance scan is broken")
        XCTAssertTrue(types.contains { ObjectIdentifier($0) == ObjectIdentifier(ExperienceItemDetailScreen.self) },
                      "the scan missed the item page, so it would miss others")

        let costs = BodyTypeCostMeter.measure(types)
        let ranked = costs.sorted { $0.bytes > $1.bytes }
        let report = ranked.prefix(25).map { "\($0.name): \($0.bytes / 1024) KB, \($0.nodes) generic nodes" }.joined(separator: "\n")
        print("View body type stack cost (#5993), \(costs.count) views, budget \(Self.budgetBytes / 1024) KB:\n\(report)")
        let attachment = XCTAttachment(string: report)
        attachment.name = "view-body-type-stack-cost"
        attachment.lifetime = .keepAlways
        add(attachment)
        let over = ranked.filter { $0.bytes > Self.budgetBytes }
        XCTAssertTrue(over.isEmpty,
            "\(over.count) views take more than \(Self.budgetBytes / 1024) KB of stack just to build their body's type: "
            + over.map { "\($0.name) \($0.bytes / 1024) KB" }.joined(separator: ", ")
            + ". Put the deep parts behind AnyView or in views of their own (#5993). Deepest 25:\n\(report)")
    }
}

/// Builds each type's `Body` on one thread with a large stack and measures what each took.
private enum BodyTypeCostMeter {
    struct Cost {
        let name: String
        let bytes: Int
        let nodes: Int
    }

    private final class Work: @unchecked Sendable {
        let types: [any View.Type]
        var costs: [Cost] = []
        let done = DispatchSemaphore(value: 0)
        init(types: [any View.Type]) { self.types = types }
    }

    static func measure(_ types: [any View.Type]) -> [Cost] {
        let work = Work(types: types)
        let thread = Thread {
            let window = 12 * 1024 * 1024
            let baseline = StackHighWater.measure(window: window) {}.deepestBytes
            for type in work.types {
                let reading = StackHighWater.measure(window: window) { buildBody(of: type) }
                work.costs.append(Cost(name: String(reflecting: type), bytes: max(0, reading.deepestBytes - baseline),
                                       nodes: genericNodes(of: type)))
            }
            work.done.signal()
        }
        thread.stackSize = 16 * 1024 * 1024
        thread.start()
        work.done.wait()
        return work.costs
    }

    /// Completes the body type's metadata, as drawing the view first does.
    @inline(never)
    private static func buildBody(of type: any View.Type) {
        func open<V: View>(_: V.Type) -> Int { MemoryLayout<V.Body>.size }
        blackHole(open(type))
    }

    /// How many generic types the body's type nests, from its name: a check of the number above that doesn't depend on
    /// what was built before.
    private static func genericNodes(of type: any View.Type) -> Int {
        func open<V: View>(_: V.Type) -> String { _typeName(V.Body.self, qualified: false) }
        return open(type).reduce(0) { $1 == "<" ? $0 + 1 : $0 }
    }

    @inline(never)
    private static func blackHole(_ value: Int) {
        if value == Int.min { print(value) }
    }
}

/// Every non-generic type the app binary declares as conforming to `SwiftUI.View`, read from its Swift conformance records.
enum AppViewTypes {
    private typealias MetadataAccessor = @convention(c) (Int) -> UnsafeRawPointer?

    static func nonGenericViews() -> [any View.Type] {
        guard let viewProtocol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s7SwiftUI4ViewMp") else { return [] }
        var found: [any View.Type] = []
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index).map({ String(cString: $0) }),
                  name.hasSuffix(".app/SpokenMarginsApp") || name.hasSuffix(".app/SpokenMarginsApp.debug.dylib"),
                  let header = _dyld_get_image_header(index) else { continue }
            var size: UInt = 0
            let machHeader = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
            guard let section = getsectiondata(machHeader, "__TEXT", "__swift5_proto", &size) else { continue }
            let records = UnsafeRawPointer(section)
            for offset in stride(from: 0, to: Int(size), by: 4) {
                let record = records + offset
                let conformance = record + Int(record.loadUnaligned(as: Int32.self))
                guard resolveIndirectable(conformance) == UnsafeRawPointer(viewProtocol),
                      let type = viewType(conformance: conformance) else { continue }
                found.append(type)
            }
        }
        return found
    }

    /// A relative pointer whose low bit says it points at a pointer to the target.
    private static func resolveIndirectable(_ field: UnsafeRawPointer) -> UnsafeRawPointer? {
        let relative = Int(field.loadUnaligned(as: Int32.self))
        let target = field + (relative & ~1)
        return relative & 1 == 0 ? target : target.load(as: UnsafeRawPointer?.self)
    }

    private static func viewType(conformance: UnsafeRawPointer) -> (any View.Type)? {
        let flags = conformance.load(fromByteOffset: 12, as: UInt32.self)
        let typeField = conformance + 4
        let descriptor: UnsafeRawPointer?
        switch (flags >> 3) & 0x7 {
        case 0: descriptor = typeField + Int(typeField.loadUnaligned(as: Int32.self))
        case 1: descriptor = (typeField + Int(typeField.loadUnaligned(as: Int32.self))).load(as: UnsafeRawPointer?.self)
        default: descriptor = nil // Objective-C classes
        }
        guard let descriptor else { return nil }
        let contextFlags = descriptor.load(as: UInt32.self)
        let kind = contextFlags & 0x1F
        let isGeneric = contextFlags & 0x80 != 0
        guard kind == 17 || kind == 18 || kind == 16, !isGeneric else { return nil } // struct, enum, class
        let accessorField = descriptor + 12
        let accessorAddress = accessorField + Int(accessorField.loadUnaligned(as: Int32.self))
        let accessor = unsafeBitCast(accessorAddress, to: MetadataAccessor.self)
        guard let metadata = accessor(0) else { return nil }
        return unsafeBitCast(metadata, to: Any.Type.self) as? any View.Type
    }
}
