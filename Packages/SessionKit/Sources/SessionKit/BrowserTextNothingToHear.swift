import Foundation

/// A share with no text in it (#6750): a page whose address was `about:blank` or that hadn't loaded yet, a selection of
/// nothing, or a file with nothing but space. The import refused it with `invalid_command_for_state:importBrowserText`,
/// which the Import Inbox could only show as "It couldn't be read.". Its description is the Import Inbox reason, a
/// sentence that says there was nothing to listen to and, for a page, what to try.
public struct BrowserTextNothingToHear: Error, LocalizedError, Equatable, Sendable {
    public static let pageReason = "There was no text on this page to listen to. Open it in Safari, wait until it has loaded, then share it again."
    public static let selectionReason = "The text you shared was empty, so there was nothing to listen to. Select the text again, then share it."
    public static let fileReason = "This file had no text in it to listen to."

    public let captureMode: BrowserTextCaptureMode

    public init(captureMode: BrowserTextCaptureMode) {
        self.captureMode = captureMode
    }

    public var reason: String {
        switch captureMode {
        case .readablePage: Self.pageReason
        case .selectedText: Self.selectionReason
        case .markdownFile, .plainTextFile: Self.fileReason
        }
    }

    public var errorDescription: String? { reason }
}
