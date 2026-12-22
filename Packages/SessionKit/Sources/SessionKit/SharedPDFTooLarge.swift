import Foundation

/// A PDF shared to Spoken Margins from Files or another app that is over the share's size limit (#6446).
///
/// The share extension copies a shared PDF into the App Group for the app to read. That copy has refused files over
/// 50 MB since the first build (2026-09-04, no recorded reason); the same 50 MB applies to a PDF the app downloads,
/// which is read whole into memory. The limit is unchanged here. What changed is that the listener reads why: before,
/// the refusal was swallowed and the share ended in the generic "could not read this share", which tells them a PDF
/// is accepted. Add, then Files, in the app has no such limit, so the sentence names it.
///
/// Foundation-only: the share extension compiles this file itself, like `TranscriptImportMessage`.
public struct SharedPDFTooLarge: Error, LocalizedError, Equatable, Sendable {
    /// 50 MiB, the bound in `SourceLinkHandoffStore.savePDF` (App/Gate2Shared), which keeps it as a backstop.
    public static let maximumBytes = 50 * 1_024 * 1_024

    /// The name as shown: one line, at most 60 characters, or nil for "This PDF".
    public let shownName: String?

    public init(fileName: String?) {
        let cleaned = (fileName ?? "").unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        shownName = cleaned.isEmpty ? nil : (cleaned.count > 60 ? String(cleaned.prefix(59)) + "\u{2026}" : cleaned)
    }

    /// The refusal when `byteCount` is over the limit, else nil. An unknown size goes on: the copy itself still refuses it.
    public static func refusal(byteCount: Int?, fileName: String?) -> SharedPDFTooLarge? {
        guard let byteCount, byteCount > maximumBytes else { return nil }
        return SharedPDFTooLarge(fileName: fileName)
    }

    public var errorDescription: String? {
        let name = shownName.map { "\u{201C}\($0)\u{201D}" } ?? "This PDF"
        return "\(name) is larger than 50 MB, so it can't be shared to Spoken Margins. Open Spoken Margins and add it with Add, then Files."
    }
}
