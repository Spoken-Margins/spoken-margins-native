import Foundation
import XCTest
@testable import SessionKit

/// #6562: a file shared to Spoken Margins that can't be handed off (a full phone, a failed copy, a sharing app that gave
/// nothing) ends the share with a sentence that is true for what happened, never the generic "could not read this
/// share… share an audio file (.mp3, .m4a or .m4b)" that names the very kind of file the listener just shared.
final class ShareAttemptFailureTests: XCTestCase {
    private static let genericLine = "could not read this share"

    // MARK: The sentence for each kind of file and each reason

    /// Every kind of file the extension copies, against every reason a copy can fail, with and without a name.
    func testEveryKindAndReasonGetsItsOwnTrueSentence() {
        let names: [String: ShareAttemptFailure.Kind] = [
            "Trip.spokenmargins": .packet, "Paper.pdf": .pdf, "Episode 12.m4b": .audio, "Standup.vtt": .transcript,
            "Notes.txt": .textFile
        ]
        XCTAssertEqual(Set(names.values), Set(ShareAttemptFailure.Kind.allCases), "every kind is in the table")
        for (name, kind) in names {
            for reason in ShareAttemptFailure.Reason.allCases {
                let named = ShareAttemptFailure(kind: kind, reason: reason, fileName: name)
                let unnamed = ShareAttemptFailure(kind: kind, reason: reason, fileName: nil)
                for failure in [named, unnamed] {
                    let log = ShareFailureLog()
                    // A packet's failure ends the share at once with its sentence; any other is kept and said at the end.
                    XCTAssertEqual(log.carriesOn(after: failure), kind != .packet, "\(kind) \(reason)")
                    let shown: Error = kind == .packet ? failure : (log.refusal ?? CocoaError(.featureUnsupported))
                    let sentence = ListenerErrorText.message(for: shown)
                    XCTAssertEqual(sentence, Self.expected(reason, name: failure.fileName), "\(kind) \(reason)")
                    XCTAssertFalse(sentence.contains(Self.genericLine), sentence)
                    XCTAssertFalse(sentence.contains(".mp3"), "never tells them to share a kind of file: \(sentence)")
                }
                if reason != .appGroupUnavailable {
                    XCTAssertTrue(ListenerErrorText.message(for: named).contains("\u{201C}\(name)\u{201D}"), "\(kind) \(reason)")
                }
            }
        }
    }

    private static func expected(_ reason: ShareAttemptFailure.Reason, name: String?) -> String {
        let quoted = name.map { "\u{201C}\($0)\u{201D}" }
        switch reason {
        case .noSpace:
            return "There isn't enough free storage to send \(quoted ?? "this file") to Spoken Margins, so nothing was added. Free up some space, then share it again."
        case .copyFailed:
            return "\(quoted ?? "This file") couldn't be copied to Spoken Margins, so nothing was added. Try sharing it again."
        case .providerGaveNothing:
            return "\(quoted ?? "This file") couldn't be read. If it's in iCloud Drive, open it in Files so it downloads, then try again."
        case .appGroupUnavailable:
            // No fault of the file, so no "try sharing it again": the generic failure line.
            return ListenerErrorText.fallback
        }
    }

    func testAFileTheSharingAppDidNotHandOverReusesTheTranscriptSentence() {
        let failure = ShareAttemptFailure(kind: .audio, reason: .providerGaveNothing, fileName: "Episode 12.m4b")
        XCTAssertEqual(failure.errorDescription, TranscriptImportMessage(.couldNotRead, fileName: "Episode 12.m4b").errorDescription)
    }

    func testALongOrMultiLineNameIsShownOnOneShortLine() {
        let name = "A\nvery long audiobook title that goes on and on and on and on and on and on.m4b"
        let sentence = ShareAttemptFailure(kind: .audio, reason: .noSpace, fileName: name).errorDescription ?? ""
        XCTAssertFalse(sentence.contains("\n"))
        XCTAssertTrue(sentence.contains("\u{201C}\(TranscriptImportMessage.displayName(for: name))\u{201D}"), sentence)
        let blank = ShareAttemptFailure(kind: .audio, reason: .copyFailed, fileName: "  ").errorDescription ?? ""
        XCTAssertTrue(blank.hasPrefix("This file couldn't be copied"), blank)
    }

    // MARK: A file the sharing app failed to hand over

    /// The sharing app's own error says why no file came. A full disk is said whatever the file is called; otherwise
    /// only a file the share named is said to be unreadable, and anything else is left as the wrong kind of thing.
    func testAHandOverThatFailedSaysWhy() {
        let full = NSError(domain: "NSItemProviderErrorDomain", code: -1000,
                           userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue))])
        let other = NSError(domain: "NSItemProviderErrorDomain", code: -1000)
        for kind in ShareAttemptFailure.Kind.allCases {
            let cases: [(error: Error?, name: String?, reason: ShareAttemptFailure.Reason?)] = [
                (full, "a.file", .noSpace), (full, nil, .noSpace),
                (other, "a.file", .providerGaveNothing), (nil, "a.file", .providerGaveNothing),
                (other, nil, nil), (nil, "  ", nil),
            ]
            for row in cases {
                XCTAssertEqual(
                    ShareAttemptFailure.handOver(row.error, kind: kind, fileName: row.name),
                    row.reason.map { ShareAttemptFailure(kind: kind, reason: $0, fileName: row.name) },
                    "\(kind) \(String(describing: row.name))")
            }
        }
    }

    // MARK: What the walk keeps, and which one it says

    func testTheWalkKeepsCopyFailuresAndRefusalsWithTheirOwnSentence() {
        let kept: [Error] = [
            ShareAttemptFailure(kind: .pdf, reason: .copyFailed, fileName: "a.pdf"),
            SharedPDFTooLarge(fileName: "big.pdf"),
            TranscriptImportMessage(.tooLarge, fileName: "long.vtt"),
            TranscriptImportMessage(.empty, fileName: "empty.mp3"),
        ]
        for error in kept { XCTAssertTrue(ShareFailureLog.isKept(error), "\(error)") }
        let ended: [Error] = [
            CocoaError(.fileWriteOutOfSpace), NSError(domain: "Other", code: 1), POSIXError(.ENOSPC),
            ShareAttemptFailure(kind: .packet, reason: .noSpace, fileName: "Trip.spokenmargins"),
            ShareAttemptFailure(kind: .packet, reason: .providerGaveNothing, fileName: nil),
        ]
        for error in ended {
            let log = ShareFailureLog()
            XCTAssertFalse(log.carriesOn(after: error), "\(error)")
            XCTAssertNil(log.refusal, "an error the walk doesn't keep is not said by the log")
        }
    }

    /// The all-fail case with nothing kept: every attempt was the wrong kind, so the generic line is still right.
    func testNothingKeptLeavesTheGenericLine() {
        XCTAssertNil(ShareFailureLog().refusal)
        XCTAssertNil(ShareFailureLog.refusal(for: []))
    }

    /// The all-fail case with several reasons: the one the listener can act on is said.
    func testAFullDiskIsSaidFirstThenARefusalThenAFailedCopyThenNothingHandedOver() {
        let gaveNothing = ShareAttemptFailure(kind: .audio, reason: .providerGaveNothing, fileName: "a.m4b")
        let copyFailed = ShareAttemptFailure(kind: .audio, reason: .copyFailed, fileName: "a.m4b")
        let noSpace = ShareAttemptFailure(kind: .audio, reason: .noSpace, fileName: "a.m4b")
        let tooLarge = SharedPDFTooLarge(fileName: "big.pdf")
        let cases: [(failures: [Error], said: String?)] = [
            ([gaveNothing, copyFailed, tooLarge, noSpace], noSpace.errorDescription),
            ([gaveNothing, copyFailed, tooLarge], tooLarge.errorDescription),
            ([gaveNothing, copyFailed], copyFailed.errorDescription),
            ([gaveNothing], gaveNothing.errorDescription),
            ([copyFailed, gaveNothing], copyFailed.errorDescription),
        ]
        for (failures, said) in cases {
            let chosen = ShareFailureLog.refusal(for: failures)
            XCTAssertEqual(chosen.map(ListenerErrorText.message(for:)), said)
        }
    }

    func testWithinARankTheFirstFailureMetIsSaid() {
        let first = ShareAttemptFailure(kind: .transcript, reason: .copyFailed, fileName: "first.vtt")
        let second = ShareAttemptFailure(kind: .pdf, reason: .copyFailed, fileName: "second.pdf")
        XCTAssertEqual(ShareFailureLog.refusal(for: [first, second]) as? ShareAttemptFailure, first)
        let log = ShareFailureLog()
        log.carriesOn(after: second)
        log.carriesOn(after: first)
        XCTAssertEqual(log.refusal as? ShareAttemptFailure, second)
        XCTAssertEqual(log.failures.count, 2)
    }

    // MARK: Reading a full disk from the file system's error

    func testAFullDiskIsReadFromEveryShapeTheErrorTakes() {
        let underFull = NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue,
                                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue))])
        let full: [Error] = [
            CocoaError(.fileWriteOutOfSpace),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteOutOfSpace.rawValue),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue)),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EDQUOT.rawValue)),
            POSIXError(.ENOSPC),
            POSIXError(.EDQUOT),
            underFull,
            ShareAttemptFailure(kind: .pdf, reason: .noSpace, fileName: nil),
        ]
        for error in full { XCTAssertTrue(ShareAttemptFailure.isOutOfSpace(error), "\(error)") }
        let notFull: [Error] = [
            CocoaError(.fileWriteNoPermission),
            CocoaError(.fileNoSuchFile),
            NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue)),
            NSError(domain: "Other", code: Int(POSIXErrorCode.ENOSPC.rawValue)),
            NSError(domain: "Other", code: CocoaError.Code.fileWriteOutOfSpace.rawValue),
            ShareAttemptFailure(kind: .pdf, reason: .copyFailed, fileName: nil),
        ]
        for error in notFull { XCTAssertFalse(ShareAttemptFailure.isOutOfSpace(error), "\(error)") }
        XCTAssertEqual(ShareAttemptFailure.copy(CocoaError(.fileWriteOutOfSpace), kind: .audio, fileName: "a.m4b").reason, .noSpace)
        XCTAssertEqual(ShareAttemptFailure.copy(CocoaError(.fileWriteNoPermission), kind: .audio, fileName: "a.m4b").reason, .copyFailed)
    }

    /// The share's diagnostics record `domain:code` only (#5338): the code says the kind and the reason, never the name.
    func testDiagnosticsCodeNamesKindAndReasonButNotTheFile() {
        var codes: Set<Int> = []
        for kind in ShareAttemptFailure.Kind.allCases {
            for reason in ShareAttemptFailure.Reason.allCases {
                let nsError = ShareAttemptFailure(kind: kind, reason: reason, fileName: "Secret title.m4b") as NSError
                XCTAssertEqual(nsError.domain, "SpokenMargins.ShareAttemptFailure")
                codes.insert(nsError.code)
                XCTAssertFalse("\(nsError.domain):\(nsError.code)".contains("Secret"))
            }
        }
        XCTAssertEqual(codes.count, ShareAttemptFailure.Kind.allCases.count * ShareAttemptFailure.Reason.allCases.count)
        XCTAssertEqual((ShareAttemptFailure(kind: .pdf, reason: .copyFailed, fileName: nil) as NSError).code, 21)
    }

    // MARK: The folders the extension copies into keep the reason

    func testTheAudioFolderSaysWhenTheDiskIsFull() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try sourceFile(in: root, name: "Book.m4b")
        let full = SharedAudioHandoffFolder(baseDirectory: root.appendingPathComponent("group"), fileManager: FailingCopy(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertThrowsError(try full.save(from: source, fileName: "Book.m4b")) {
            XCTAssertEqual($0 as? SharedAudioHandoffFolder.SaveError, .noSpace)
        }
        let denied = SharedAudioHandoffFolder(baseDirectory: root.appendingPathComponent("group"), fileManager: FailingCopy(CocoaError(.fileWriteNoPermission)))
        XCTAssertThrowsError(try denied.save(from: source, fileName: "Book.m4b")) {
            XCTAssertEqual($0 as? SharedAudioHandoffFolder.SaveError, .couldNotCopy)
        }
        XCTAssertEqual(try full.pending(), [])
    }

    func testTheTranscriptFolderSaysWhenTheDiskIsFull() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try sourceFile(in: root, name: "Standup.vtt")
        let full = TranscriptHandoffFolder(baseDirectory: root.appendingPathComponent("group"), fileManager: FailingCopy(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertThrowsError(try full.save(from: source, originalName: "Standup.vtt")) {
            XCTAssertEqual($0 as? ShareAttemptFailure, ShareAttemptFailure(kind: .transcript, reason: .noSpace, fileName: "Standup.vtt"))
        }
        let denied = TranscriptHandoffFolder(baseDirectory: root.appendingPathComponent("group"), fileManager: FailingCopy(CocoaError(.fileWriteNoPermission)))
        XCTAssertThrowsError(try denied.save(from: source, originalName: "Standup.vtt")) {
            XCTAssertEqual($0 as? TranscriptImportMessage, TranscriptImportMessage(.couldNotRead, fileName: "Standup.vtt"))
        }
        XCTAssertEqual(try full.pending().count, 0)
    }

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("share-attempt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func sourceFile(in root: URL, name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("WEBVTT\n\n00:00.000 --> 00:01.000\nhello\n".utf8).write(to: url)
        return url
    }
}

/// A full disk can't be made on demand in a test, so the copy itself is what fails here: the folder's own checks and
/// clean-up run on the real file system.
private final class FailingCopy: FileManager, @unchecked Sendable {
    private let error: Error

    init(_ error: Error) {
        self.error = error
        super.init()
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        throw error
    }
}
