import Foundation
import XCTest
@testable import SessionKit

/// #5995: a simulator run holds the app's main thread to an iPhone's stack. These check where the guard goes; the
/// app-hosted `PlaybackPaneSwitchReachTests` checks that the test host has it, and the player tests crash past it.
final class IPhoneStackLimitTests: XCTestCase {
    private let page: UInt = 16 * 1024
    private let top: UInt = 0x1_6F00_0000

    func testTheGuardRunsFromTheIPhoneLimitToTheBottomOfASimulatorsEightMegabyteStack() throws {
        let size: UInt = 8 * 1024 * 1024
        let range = try XCTUnwrap(IPhoneStackLimit.guardRange(stackTop: top, stackSize: size, pageSize: page))
        XCTAssertEqual(top - range.upper, 1_008 * 1024, "the first unwritable byte is 1,008 KB below the top, as the Test Desk's repro on #5993")
        XCTAssertEqual(range.lower, top - size + page, "everything below the limit down to the kernel's guard page, so no frame can step over it")
    }

    func testAnUnalignedTopNeverMakesTheLimitLooser() throws {
        let unaligned = top + 1_000
        let range = try XCTUnwrap(IPhoneStackLimit.guardRange(stackTop: unaligned, stackSize: 8 * 1024 * 1024, pageSize: page))
        XCTAssertEqual(range.upper % page, 0)
        XCTAssertGreaterThanOrEqual(unaligned - range.upper, UInt(1_008 * 1024))
        XCTAssertLessThan(unaligned - range.upper, UInt(1_008 * 1024) + page)
    }

    func testALimitThatIsNotAWholeNumberOfPagesRoundsUp() throws {
        let range = try XCTUnwrap(IPhoneStackLimit.guardRange(stackTop: top, stackSize: 8 * 1024 * 1024, pageSize: page, usable: 1_000 * 1024))
        XCTAssertEqual(top - range.upper, 1_008 * 1024)
    }

    func testNoGuardOnAStackAlreadyNoBiggerThanAnIPhones() {
        XCTAssertNil(IPhoneStackLimit.guardRange(stackTop: top, stackSize: 1024 * 1024, pageSize: page))
        XCTAssertNil(IPhoneStackLimit.guardRange(stackTop: top, stackSize: 512 * 1024, pageSize: page))
    }

    func testNoGuardFromNonsense() {
        XCTAssertNil(IPhoneStackLimit.guardRange(stackTop: top, stackSize: 8 * 1024 * 1024, pageSize: 0))
        XCTAssertNil(IPhoneStackLimit.guardRange(stackTop: top, stackSize: 8 * 1024 * 1024, pageSize: 12_000))
        XCTAssertNil(IPhoneStackLimit.guardRange(stackTop: 4096, stackSize: 8 * 1024 * 1024, pageSize: page))
    }

    func testTheEnvironmentTurnsItOffOnlyWhenAskedPlainly() {
        let key = IPhoneStackLimit.environmentKey
        XCTAssertFalse(IPhoneStackLimit.isDisabled(environment: [:]))
        XCTAssertFalse(IPhoneStackLimit.isDisabled(environment: [key: "1"]))
        XCTAssertFalse(IPhoneStackLimit.isDisabled(environment: [key: "on"]))
        XCTAssertFalse(IPhoneStackLimit.isDisabled(environment: [key: ""]))
        for value in ["off", "OFF", " off ", "0", "false", "no"] {
            XCTAssertTrue(IPhoneStackLimit.isDisabled(environment: [key: value]), value)
        }
    }

    #if canImport(Darwin)
    /// The real `mprotect` on a real thread's stack: the guard lands at the limit and comes off again.
    func testInstallingOnAThreadsOwnStackSucceedsAndCanBeUndone() {
        final class Box: @unchecked Sendable { var range: IPhoneStackLimit.GuardRange?; var top: UInt = 0; var removed = false }
        let box = Box()
        let done = expectation(description: "thread finished")
        let thread = Thread {
            box.top = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
            box.range = IPhoneStackLimit.installOnCurrentThread()
            if let range = box.range {
                IPhoneStackLimit.remove(range)
                box.removed = true
            }
            done.fulfill()
        }
        thread.stackSize = 4 * 1024 * 1024
        thread.start()
        wait(for: [done], timeout: 30)
        let range = try? XCTUnwrap(box.range, "mprotect refused the guard on a 4 MB thread stack")
        XCTAssertTrue(box.removed)
        if let range {
            XCTAssertGreaterThanOrEqual(box.top - range.upper, UInt(IPhoneStackLimit.usableBytes))
            XCTAssertLessThan(box.top - range.upper, UInt(IPhoneStackLimit.usableBytes) + UInt(getpagesize()))
            XCTAssertLessThan(range.lower, box.top - 3 * 1024 * 1024, "the guard reaches down toward the thread's 4 MB bottom")
        }
    }
    #endif
}
