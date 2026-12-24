import Foundation

public enum SourceLinkShareRepresentation {
    public static func url(from item: Any?) -> URL? {
        if let url = item as? URL { return url }
        if let url = item as? NSURL { return url as URL }
        return nil
    }

    /// The web link a PDF representation loaded as, instead of a file or bytes. The share
    /// keeps it only as the last fallback, after every file, PDF and page result (#271).
    public static func pdfFallbackLink(from item: Any?) -> URL? {
        guard let url = url(from: item), !url.isFileURL, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    public static func isPDFData(_ data: Data) -> Bool {
        data.prefix(1_024).range(of: Data("%PDF-".utf8)) != nil
    }

    /// The key under which Safari's share preprocessor puts the bytes of the PDF the page
    /// has open, base64-encoded (#271).
    public static let pagePDFKey = "pdfBase64"

    /// The PDF the page sent, with a file name taken from its URL. Nil when the page sent
    /// none or the bytes aren't a PDF, so the share falls back to the link.
    public static func pagePDF(fromPageResults results: [String: Any]) -> (data: Data, suggestedFilename: String?)? {
        guard let encoded = results[pagePDFKey] as? String,
              let data = Data(base64Encoded: encoded),
              isPDFData(data) else {
            return nil
        }
        let fileName = ["documentURL", "url"]
            .compactMap { results[$0] as? String }
            .compactMap(URL.init(string:))
            .map(\.lastPathComponent)
            .first { !$0.isEmpty && $0 != "/" }
        return (data, fileName)
    }
}

public struct SourceLinkHandoff: Codable, Equatable, Sendable {
    /// A PDF sent from the Safari extension's toolbar button (#658).
    public static let safariExtensionPDFSurface = "safari_extension_pdf"

    public var id: String
    public var schemaVersion: String
    public var inputURL: String
    public var sourceSurface: String
    public var startSession: Bool
    /// For a PDF handed over as a file from a Safari page (#6520): the page's https address, which the item records as
    /// its source, as the link route did. Optional and left out when nil, so a build that doesn't know it ignores it and
    /// still imports the file.
    public var sourceAddress: String?
    /// For a link shared as plain `http` and opened over https (#6533): the page as shared, which the Import Inbox's
    /// "Open in Safari" opens. Optional and left out when nil.
    public var safariAddress: String?
    /// The link was shared as plain `http` (#6533), so the app asks before adding a direct audio file it never fetches
    /// otherwise. Optional and left out when nil.
    public var sharedAsPlainHTTP: Bool?

    public init(
        id: String,
        schemaVersion: String = "source-link-handoff.v1",
        inputURL: String,
        sourceSurface: String,
        startSession: Bool = true,
        sourceAddress: String? = nil,
        safariAddress: String? = nil,
        sharedAsPlainHTTP: Bool? = nil
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.inputURL = inputURL
        self.sourceSurface = sourceSurface
        self.startSession = startSession
        self.sourceAddress = sourceAddress
        self.safariAddress = safariAddress
        self.sharedAsPlainHTTP = sharedAsPlainHTTP
    }

    /// A web PDF for the app's remote-PDF import: sent as a PDF by the share
    /// sheet or the Safari extension, or an http(s) address ending in .pdf.
    public var isRemotePDF: Bool {
        if sourceSurface == "share_sheet_pdf" || sourceSurface == Self.safariExtensionPDFSurface {
            return true
        }
        guard let url = URL(string: inputURL), !url.isFileURL else { return false }
        return url.pathExtension.lowercased() == "pdf"
    }
}

public struct FailedSourceLinkHandoff: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var handoff: SourceLinkHandoff
    public var reason: String
    public var failedAt: Date

    public init(id: String, handoff: SourceLinkHandoff, reason: String, failedAt: Date = Date()) {
        self.id = id
        self.handoff = handoff
        self.reason = reason
        self.failedAt = failedAt
    }
}

public enum SourceLinkHandoffStoreError: Error, Equatable, LocalizedError {
    case appGroupUnavailable(String)
    case invalidPayload(String)
    case missingPayload(String)

    public var errorDescription: String? {
        switch self {
        case .appGroupUnavailable(let identifier):
            return "App Group unavailable: \(identifier)"
        case .invalidPayload(let message):
            return "Invalid source link payload: \(message)"
        case .missingPayload(let id):
            return "Missing source link payload: \(id)"
        }
    }
}

/// Holds a folder URL and `FileManager.default`, which is safe to use from any thread; the app drains handoffs off
/// the main thread (#2510).
public struct SourceLinkHandoffStore: @unchecked Sendable {
    #if SPOKEN_MARGINS_LEGACY
    public static let appGroupIdentifier = "group.com.spokenmargins.native.legacy"
    #else
    public static let appGroupIdentifier = "group.com.spokenmargins.native"
    #endif

    private static let payloadDirectoryName = "SourceLinkHandoffs"
    private static let failedPayloadDirectoryName = "FailedSourceLinkHandoffs"
    private static let pdfDirectoryName = "SharedPDFHandoffs"
    private let baseDirectory: URL
    private let fileManager: FileManager

    public init(baseDirectory: URL, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.fileManager = fileManager
    }

    /// The folder this store sits in. The other handoff folders (`TranscriptHandoffs`, #2997) sit beside its own, so a
    /// test that injects a store with a temporary folder moves them all.
    public var rootDirectory: URL { baseDirectory }

    /// The folder each shared PDF is copied into, one `<uuid>/` folder per share, and the folders of the pending and
    /// failed records that name them: what the app's leftover sweep reads (#6530).
    public var pdfHandoffsDirectory: URL { baseDirectory.appendingPathComponent(Self.pdfDirectoryName, isDirectory: true) }
    public var handoffRecordDirectories: [URL] {
        [Self.payloadDirectoryName, Self.failedPayloadDirectoryName].map {
            baseDirectory.appendingPathComponent($0, isDirectory: true)
        }
    }

    public static func appGroup(fileManager: FileManager = .default) throws -> SourceLinkHandoffStore {
        guard let containerURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw SourceLinkHandoffStoreError.appGroupUnavailable(appGroupIdentifier)
        }
        return SourceLinkHandoffStore(baseDirectory: containerURL, fileManager: fileManager)
    }

    @discardableResult
    public func save(_ handoff: SourceLinkHandoff) throws -> String {
        let cleaned = try validated(handoff)
        let directory = baseDirectory.appendingPathComponent(Self.payloadDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(cleaned.id).appendingPathExtension("json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(cleaned).write(to: url, options: [.atomic])
        return cleaned.id
    }

    public func handoff(payloadID: String) throws -> SourceLinkHandoff {
        let id = payloadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw SourceLinkHandoffStoreError.invalidPayload("payloadId is empty")
        }
        guard let url = payloadURL(payloadID: id) else {
            throw SourceLinkHandoffStoreError.invalidPayload("payloadId is not a hand-off id")
        }
        guard fileManager.fileExists(atPath: url.path) else {
            throw SourceLinkHandoffStoreError.missingPayload(id)
        }
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(SourceLinkHandoff.self, from: data)
        guard decoded.id == id else {
            throw SourceLinkHandoffStoreError.invalidPayload("payload id does not match payloadId")
        }
        return try validated(decoded)
    }

    public func pendingPayloadIDs() throws -> [String] {
        try pendingPayloads().map(\.id)
    }

    /// The pending payloads oldest first, each with its file date: the first-run arrival's card is the newest (#5626).
    public func pendingPayloads() throws -> [(id: String, fileDate: Date)] {
        let directory = baseDirectory.appendingPathComponent(Self.payloadDirectoryName, isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        let dated: [(url: URL, date: Date)] = urls.filter { $0.pathExtension == "json" }.map { url in
            let date: Date? = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (url, date ?? .distantPast)
        }
        let sorted = dated.sorted { lhs, rhs in
            lhs.date == rhs.date ? lhs.url.lastPathComponent < rhs.url.lastPathComponent : lhs.date < rhs.date
        }
        // A file whose name the id rule refuses was never written by a hand-off writer and can't be read or deleted
        // by id, so it is left out rather than retried on every drain (#6536).
        return sorted.map { (id: $0.url.deletingPathExtension().lastPathComponent, fileDate: $0.date) }
            .filter { HandoffPayloadID.validated($0.id) == $0.id }
    }

    /// Nothing to delete for an id `save` would refuse (#6536).
    public func deletePayload(payloadID: String) throws {
        guard let url = payloadURL(payloadID: payloadID) else { return }
        try? fileManager.removeItem(at: url)
    }

    /// Copies a share-extension file representation into the App Group while
    /// the provider URL is still valid. The main app performs all PDF parsing.
    /// The 50 MB bound is a backstop: the share extension checks
    /// `SharedPDFTooLarge` first, so the listener reads why (#6446).
    public func savePDF(from sourceURL: URL, suggestedFilename: String? = nil) throws -> URL {
        let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
        if let fileSize = values.fileSize, fileSize > 50 * 1_024 * 1_024 {
            throw SourceLinkHandoffStoreError.invalidPayload("PDF is larger than the 50 MB import limit")
        }
        let destination = try makePDFDestination(
            suggestedFilename: suggestedFilename ?? sourceURL.lastPathComponent
        )
        let handoffDirectory = destination.deletingLastPathComponent()
        do {
            try fileManager.copyItem(at: sourceURL, to: destination)
        } catch {
            try? fileManager.removeItem(at: handoffDirectory)
            throw error
        }
        return destination
    }

    /// Persists providers that vend a PDF as bytes instead of a temporary file.
    public func savePDF(data: Data, suggestedFilename: String? = nil) throws -> URL {
        guard data.count <= 50 * 1_024 * 1_024 else {
            throw SourceLinkHandoffStoreError.invalidPayload("PDF is larger than the 50 MB import limit")
        }
        guard SourceLinkShareRepresentation.isPDFData(data) else {
            throw SourceLinkHandoffStoreError.invalidPayload("Shared data is not a PDF")
        }
        let destination = try makePDFDestination(suggestedFilename: suggestedFilename ?? "Shared PDF.pdf")
        let handoffDirectory = destination.deletingLastPathComponent()
        do {
            try data.write(to: destination, options: [.atomic])
        } catch {
            try? fileManager.removeItem(at: handoffDirectory)
            throw error
        }
        return destination
    }

    private func makePDFDestination(suggestedFilename: String) throws -> URL {
        let directory = baseDirectory.appendingPathComponent(Self.pdfDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let rawName = suggestedFilename as NSString
        let stem = rawName.deletingPathExtension
            .replacingOccurrences(of: #"[^A-Za-z0-9._ -]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeStem = stem.isEmpty ? "Shared PDF" : stem
        let handoffDirectory = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: handoffDirectory, withIntermediateDirectories: true)
        return handoffDirectory.appendingPathComponent(safeStem).appendingPathExtension("pdf")
    }

    public func isManagedPDFURL(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "pdf" else { return false }
        let directory = baseDirectory
            .appendingPathComponent(Self.pdfDirectoryName, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath()
        return candidate.path.hasPrefix(directory.path + "/")
    }

    public func deleteManagedPDF(at url: URL) {
        guard isManagedPDFURL(url) else { return }
        try? fileManager.removeItem(at: url.deletingLastPathComponent())
    }

    public func quarantine(payloadID: String, reason: String) throws {
        let handoff = try handoff(payloadID: payloadID)
        let failed = FailedSourceLinkHandoff(
            id: handoff.id,
            handoff: handoff,
            reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
            failedAt: Date()
        )
        let directory = baseDirectory.appendingPathComponent(Self.failedPayloadDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(failed.id).appendingPathExtension("json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(failed).write(to: url, options: [.atomic])
        try deletePayload(payloadID: payloadID)
    }

    public func failedHandoffs() throws -> [FailedSourceLinkHandoff] {
        let directory = baseDirectory.appendingPathComponent(Self.failedPayloadDirectoryName, isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                try? JSONDecoder().decode(FailedSourceLinkHandoff.self, from: Data(contentsOf: url))
            }
            .sorted { $0.failedAt < $1.failedAt }
    }

    public func retryFailed(payloadID: String) throws {
        let failed = try failedHandoff(payloadID: payloadID)
        try save(failed.handoff)
        if let url = failedPayloadURL(payloadID: payloadID) { try? fileManager.removeItem(at: url) }
    }

    public func deleteFailed(payloadID: String) throws {
        if let failed = try? failedHandoff(payloadID: payloadID),
           failed.handoff.sourceSurface == "share_sheet_pdf_file",
           let fileURL = URL(string: failed.handoff.inputURL) {
            deleteManagedPDF(at: fileURL)
        }
        if let url = failedPayloadURL(payloadID: payloadID) { try? fileManager.removeItem(at: url) }
    }

    private func failedHandoff(payloadID: String) throws -> FailedSourceLinkHandoff {
        let id = payloadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = failedPayloadURL(payloadID: id) else {
            throw SourceLinkHandoffStoreError.invalidPayload("payloadId is not a hand-off id")
        }
        guard fileManager.fileExists(atPath: url.path) else {
            throw SourceLinkHandoffStoreError.missingPayload(id)
        }
        return try JSONDecoder().decode(FailedSourceLinkHandoff.self, from: Data(contentsOf: url))
    }

    /// The file a pending or failed payload id names, or nil when the id fails `HandoffPayloadID` and so could
    /// name a path outside its folder: every path built from an id goes through these two (#6536).
    private func payloadURL(payloadID: String) -> URL? {
        payloadFileURL(folder: Self.payloadDirectoryName, payloadID: payloadID)
    }

    private func failedPayloadURL(payloadID: String) -> URL? {
        payloadFileURL(folder: Self.failedPayloadDirectoryName, payloadID: payloadID)
    }

    private func payloadFileURL(folder: String, payloadID: String) -> URL? {
        guard let id = HandoffPayloadID.validated(payloadID) else { return nil }
        return baseDirectory
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(id)
            .appendingPathExtension("json")
    }

    private func validated(_ handoff: SourceLinkHandoff) throws -> SourceLinkHandoff {
        let id = handoff.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let inputURL = handoff.inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceSurface = handoff.sourceSurface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw SourceLinkHandoffStoreError.invalidPayload("id is required")
        }
        guard HandoffPayloadID.validated(id) != nil else {
            throw SourceLinkHandoffStoreError.invalidPayload("id is not a hand-off id")
        }
        guard !inputURL.isEmpty, URL(string: inputURL) != nil else {
            throw SourceLinkHandoffStoreError.invalidPayload("inputURL is required")
        }
        guard !sourceSurface.isEmpty else {
            throw SourceLinkHandoffStoreError.invalidPayload("sourceSurface is required")
        }
        return SourceLinkHandoff(
            id: id,
            schemaVersion: handoff.schemaVersion,
            inputURL: inputURL,
            sourceSurface: sourceSurface,
            startSession: handoff.startSession,
            sourceAddress: handoff.sourceAddress,
            safariAddress: handoff.safariAddress,
            sharedAsPlainHTTP: handoff.sharedAsPlainHTTP
        )
    }
}

public enum SourceLinkHandoffURL {
    #if SPOKEN_MARGINS_LEGACY
    public static let scheme = "spokenmargins-legacy"
    #else
    public static let scheme = "spokenmargins"
    #endif
    public static let host = "source-link"

    public static func isSourceLinkURL(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host
    }

    public static func url(forPayloadID payloadID: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "payloadId", value: payloadID)]
        return components.url ?? URL(string: "\(scheme)://\(host)")!
    }

    public static func url(for handoff: SourceLinkHandoff) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [
            URLQueryItem(name: "inputURL", value: handoff.inputURL),
            URLQueryItem(name: "sourceSurface", value: handoff.sourceSurface),
            URLQueryItem(name: "startSession", value: handoff.startSession ? "1" : "0")
        ]
        return components.url ?? URL(string: "\(scheme)://\(host)")!
    }

    public static func payloadID(from url: URL) -> String? {
        guard isSourceLinkURL(url) else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "payloadId" })?
            .value
    }

    public static func handoff(from url: URL) -> SourceLinkHandoff? {
        guard isSourceLinkURL(url) else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let inputURL = items.first(where: { $0.name == "inputURL" })?.value,
              !inputURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let sourceSurface = items.first(where: { $0.name == "sourceSurface" })?.value ?? "url"
        let startSession = items.first(where: { $0.name == "startSession" })?.value != "0"
        return SourceLinkHandoff(
            id: "source-link-\(Int(Date().timeIntervalSince1970))",
            inputURL: inputURL,
            sourceSurface: sourceSurface,
            startSession: startSession
        )
    }

    public static func handoff(from url: URL, store: SourceLinkHandoffStore) throws -> SourceLinkHandoff {
        guard let payloadID = payloadID(from: url) else {
            guard let handoff = handoff(from: url) else {
                throw SourceLinkHandoffStoreError.invalidPayload("unsupported source link URL")
            }
            return handoff
        }
        return try store.handoff(payloadID: payloadID)
    }
}

/// What the share extension did with the last share, kept in the App Group for Diagnostics (#271, #5338). It holds
/// type identifiers, what each tried representation yielded, the route taken, the random id of the handoff it wrote
/// and, on a failure, the error's domain and code: never a URL, title or text. The app reads it on each drain, so a
/// share that never reached the app, or reached it as a link instead of the page Safari read, shows in an export,
/// and the handoff id ties it to the app's own `pending…Payload:<id>` result.
public struct ShareExtensionShareRecord: Codable, Equatable, Sendable {
    public struct Candidate: Codable, Equatable, Sendable {
        /// The representation's type identifier.
        public var type: String
        /// `content`, `link`, `shared_text`, `nothing` or `failed`.
        public var outcome: String
        /// For Safari's page property list: `results_missing` (the preprocessor's results never arrived), `no_text`
        /// or `text`. Nil for other representations.
        public var detail: String?

        public init(type: String, outcome: String, detail: String? = nil) {
            self.type = type
            self.outcome = outcome
            self.detail = detail
        }
    }

    public static let folderName = "ShareExtensionDiagnostics"
    public static let fileName = "last-share.json"

    public var recordedAt: String
    public var attachmentTypes: [[String]]
    public var route: String
    /// The representations tried, in order. Nil in a record from a build before #5338.
    public var candidates: [Candidate]?
    public var handoffId: String?
    /// An error's `domain:code` (`failureCode`), never its message.
    public var errorCode: String?

    public init(
        recordedAt: Date = Date(),
        attachmentTypes: [[String]],
        route: String,
        candidates: [Candidate]? = nil,
        handoffId: String? = nil,
        errorCode: String? = nil
    ) {
        self.recordedAt = ISO8601DateFormatter().string(from: recordedAt)
        self.attachmentTypes = attachmentTypes
        self.route = route
        self.candidates = candidates
        self.handoffId = handoffId
        self.errorCode = errorCode
    }

    /// An error as its domain and code only, so no message text (which can name a page or file) is kept.
    public static func failureCode(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain):\(nsError.code)"
    }

    public func save(inAppGroupRoot root: URL, fileManager: FileManager = .default) throws {
        let directory = root.appendingPathComponent(Self.folderName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: [.atomic])
    }

    /// The last record, or nil when there is none or it can't be read.
    public static func load(fromAppGroupRoot root: URL) -> ShareExtensionShareRecord? {
        let url = root.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ShareExtensionShareRecord.self, from: data)
    }

    /// One Diagnostics line, such as
    /// `at=2026-11-25T11:40:00Z; route=share_sheet; handoff=source-link-…; tried=com.apple.property-list:nothing(results_missing), public.url:link`.
    public var diagnosticValue: String {
        var parts = ["at=\(recordedAt)", "route=\(route)"]
        if let handoffId { parts.append("handoff=\(handoffId)") }
        if let errorCode { parts.append("error=\(errorCode)") }
        if let candidates {
            let tried = candidates.map { candidate in
                "\(candidate.type):\(candidate.outcome)" + (candidate.detail.map { "(\($0))" } ?? "")
            }
            parts.append("tried=\(tried.isEmpty ? "none" : tried.joined(separator: ", "))")
        } else {
            parts.append("offered=\(attachmentTypes.map { $0.joined(separator: "+") }.joined(separator: ", "))")
        }
        return parts.joined(separator: "; ")
    }
}
