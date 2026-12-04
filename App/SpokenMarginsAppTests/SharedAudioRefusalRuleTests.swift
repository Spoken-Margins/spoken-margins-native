import Foundation
import XCTest
import SessionKit
@testable import SpokenMarginsApp

/// #5683 audit on #5684: only an answer about the file itself lets the drain remove a shared copy. A store, disk or
/// interrupted-copy failure keeps it for the next drain.
final class SharedAudioRefusalRuleTests: XCTestCase {
    func testRefusalsAreAnswersAboutTheFile() {
        for error in [LocalSourceImportError.unsupportedType, .unsupportedURL, .protectedContent, .zeroDuration, .duplicate] {
            XCTAssertTrue(Gate1AppModel.isSharedAudioRefusal(error), "\(error)")
        }
        XCTAssertTrue(Gate1AppModel.isSharedAudioRefusal(NSError(domain: "AVFoundationErrorDomain", code: -11828)))
        XCTAssertTrue(Gate1AppModel.isSharedAudioRefusal(
            OfflineStorageLedgerError.insufficientSpace(requiredBytes: 1_500_000_000, availableBytes: 200_000_000)))
    }

    func testFailuresOfTheMomentKeepTheFile() {
        let kept: [Error] = [
            LocalSourceImportError.interruptedCopy,
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError),
            NSError(domain: "SQLite", code: 5),
            CocoaError(.fileWriteNoPermission),
            OfflineStorageLedgerError.missingReservation,
        ]
        for error in kept { XCTAssertFalse(Gate1AppModel.isSharedAudioRefusal(error), "\(error)") }
    }
}
