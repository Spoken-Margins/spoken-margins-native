import Foundation

/// A link handed over by the Safari extension or the share sheet is downloaded by the app. Offline, that
/// download failed and the payload was quarantined for good, with no message and no retry (#1546). These
/// rules tell a network failure, which should wait and retry, from a failure that retrying won't fix.
public enum PendingHandoffRetryPolicy {
    /// URL loading codes that mean "no usable connection right now": retrying later can succeed.
    public static let transientURLErrorCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .timedOut,
        .networkConnectionLost,
        .cannotFindHost,
        .cannotConnectToHost,
        .dnsLookupFailed,
        .dataNotAllowed,
        .internationalRoamingOff,
        .callIsActive
    ]

    #if os(Linux) || os(Android)
    // swift-corelibs-foundation doesn't define the constant; nothing there fills it, so only tests use this.
    static let multipleUnderlyingErrorsKey = "NSMultipleUnderlyingErrorsKey"
    #else
    static let multipleUnderlyingErrorsKey = NSMultipleUnderlyingErrorsKey
    #endif

    /// True when `error`, or an error it wraps, is a connection failure. Follows `NSUnderlyingErrorKey`
    /// chains and the article extractor's wrapped error, a few levels deep.
    public static func isTransientNetworkFailure(_ error: any Error) -> Bool {
        transientCode(error, depth: 0) != nil
    }

    /// URL loading codes that mean the link's host doesn't exist: the name can't be looked up. Offline that is
    /// what a phone with no connection can say too, so it waits; with a working connection the link is wrong (#5640).
    public static let hostNotFoundURLErrorCodes: Set<URLError.Code> = [.cannotFindHost, .dnsLookupFailed]

    /// With a working connection, a link that fails with a connection error this many times goes to the
    /// Import Inbox instead of waiting for a connection it already has (#5640).
    public static let maxOnlineConnectionFailures = 3

    /// The connection failures that count toward `maxOnlineConnectionFailures`: the site didn't answer. The rest
    /// (no internet, mobile data off, roaming off, a call on a network without simultaneous data) are the phone's
    /// own limits, so they always wait, online or not.
    public static let siteDidNotAnswerURLErrorCodes: Set<URLError.Code> = [.timedOut, .cannotConnectToHost, .networkConnectionLost]

    /// True when `error`, or an error it wraps, says the link's host name can't be looked up.
    public static func isHostNotFound(_ error: any Error) -> Bool {
        transientCode(error, depth: 0).map(hostNotFoundURLErrorCodes.contains) ?? false
    }

    /// True when the device is online and `error` is a failure that counts toward failing the link (#5640).
    public static func countsAsOnlineFailure(_ error: any Error, network: PendingHandoffNetworkState) -> Bool {
        guard network == .online, let code = transientCode(error, depth: 0) else { return false }
        return siteDidNotAnswerURLErrorCodes.contains(code)
    }

    /// The transient URL loading code in `error` or an error it wraps, or nil when it isn't a connection failure.
    static func transientCode(_ error: any Error, depth: Int) -> URLError.Code? {
        urlCode(error, in: transientURLErrorCodes, depth: depth)
    }

    /// True when `error`, or an error it wraps, says the site can't be opened over https (#6533).
    public static func isNotSecure(_ error: any Error) -> Bool {
        if urlCode(error, in: SecureWebLink.notSecureURLErrorCodes, depth: 0) != nil { return true }
        // An https address that redirects to http: the article read stops it before any load, with its own error.
        let read = (error as? LinkArticleFallbackError)?.extractorError ?? error
        return (read as? any SiteNotSecureReporting)?.isSiteNotSecure == true
    }

    /// The Add sheet's Safari offer for a site that can't be opened over https (#6533), for an address as the listener
    /// gave it. A feed or an audio file gets none. A certificate or TLS failure offers for any page; a site that doesn't
    /// answer only when the page was given as plain `http`, which Safari can still open.
    public static func notSecureOffer(for error: any Error, sharedAs address: String) -> OpenInSafariOffer? {
        guard !SecureWebLink.isSubscription(address),
              let link = SecureWebLink(address), !SecureWebLink.isFeedOrAudio(link.url) else { return nil }
        let safari = link.safariAddress.flatMap { URL(string: $0) }
        let opens: URL? = if isNotSecure(error) {
            safari ?? link.url
        } else if urlCode(error, in: siteDidNotAnswerURLErrorCodes) != nil {
            safari
        } else {
            nil
        }
        return opens.map { OpenInSafariOffer(url: $0, reason: SecureWebLink.notSecureOfferReason) }
    }

    /// The one of `codes` in `error` or an error it wraps.
    public static func urlCode(_ error: any Error, in codes: Set<URLError.Code>) -> URLError.Code? {
        urlCode(error, in: codes, depth: 0)
    }

    private static func urlCode(_ error: any Error, in codes: Set<URLError.Code>, depth: Int) -> URLError.Code? {
        guard depth < 6 else { return nil }
        if let urlError = error as? URLError {
            return codes.contains(urlError.code) ? urlError.code : nil
        }
        if let wrapped = error as? LinkArticleFallbackError, let inner = wrapped.extractorError {
            return urlCode(inner, in: codes, depth: depth + 1)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return codes.first { $0.rawValue == nsError.code }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? any Error,
           let code = urlCode(underlying, in: codes, depth: depth + 1) {
            return code
        }
        if let many = nsError.userInfo[multipleUnderlyingErrorsKey] as? [any Error] {
            for inner in many {
                if let code = urlCode(inner, in: codes, depth: depth + 1) { return code }
            }
        }
        return nil
    }

    /// The Import Inbox's reason for a link whose host can't be found while the device is online.
    public static let hostNotFoundReason = "The link's website couldn't be found. Check the address, then Retry or remove it."

    /// The Import Inbox's reason for a link that kept failing to connect while the device was online.
    public static let keptFailingOnlineReason = "The link's website didn't answer, though the connection was working. Retry later or remove it."

    /// What to do with a payload whose import threw `error`. `storeOutcome` maps the handoff store's own
    /// errors (invalid or missing payload) first, so they keep their existing handling.
    ///
    /// A connection failure waits for the network unless the device is known to be online (#5640): then a host that
    /// can't be found fails at once, and a site that doesn't answer fails on its `maxOnlineConnectionFailures`th
    /// try while online (`onlineFailures` counts this one). Offline, or before the network has reported, it always waits.
    public static func outcome(
        for error: any Error,
        network: PendingHandoffNetworkState = .unknown,
        onlineFailures: Int = 1,
        storeOutcome: (any Error) -> PendingHandoffOutcome? = { _ in nil }
    ) -> PendingHandoffOutcome {
        if let mapped = storeOutcome(error) { return mapped }
        // No retry changes a site that can't be opened over https (#6533): fail at once, with words for it.
        if isNotSecure(error) { return .quarantined(reason: SecureWebLink.notSecureReason) }
        if let code = transientCode(error, depth: 0) {
            guard network == .online else { return .waitingForNetwork }
            if hostNotFoundURLErrorCodes.contains(code) { return .quarantined(reason: hostNotFoundReason) }
            if siteDidNotAnswerURLErrorCodes.contains(code), onlineFailures >= maxOnlineConnectionFailures {
                return .quarantined(reason: keptFailingOnlineReason)
            }
            return .waitingForNetwork
        }
        if let notPlayable = error as? SourceLinkNotPlayableError { return .notPlayable(reason: notPlayable.message) }
        if let privateDoc = error as? GoogleDocNeedsSignInError { return .needsSignIn(documentURL: privateDoc.documentURL) }
        return .quarantined(reason: readableReason(for: error))
    }

    /// The error's own words, without the internal `persistence_failed:` code a `SessionKitError` prints.
    public static func readableReason(for error: any Error) -> String {
        if case SessionKitError.persistenceFailed(let message)? = error as? SessionKitError { return message }
        return error.localizedDescription
    }

    /// The Library's one line while links wait, e.g. "1 link waiting for a connection". Nil when none wait.
    public static func waitingLine(count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) link\(count == 1 ? "" : "s") waiting for a connection"
    }
}

/// An error from outside this module that can say the site can't be opened over https (#6533).
public protocol SiteNotSecureReporting: Error {
    var isSiteNotSecure: Bool { get }
}

/// The link resolved, but to something Spoken Margins can't play (a Spotify-only episode, a page with no audio).
/// The share worked as designed, so it goes to the Import Inbox with `message` and raises no error.
public struct SourceLinkNotPlayableError: Error, Equatable, LocalizedError, Sendable {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}

/// A shared Google Doc link whose export wants a sign-in (#2998). Not a failure to keep: the payload is dropped, so the
/// app won't fetch it again, and the listener gets "That Google Doc is private" with Show how (the copy steps).
public struct GoogleDocNeedsSignInError: Error, Equatable, LocalizedError, Sendable {
    /// The Doc's own page, for Open in Google Docs.
    public let documentURL: String

    public init(documentURL: String) { self.documentURL = documentURL }

    public var errorDescription: String? { "That Google Doc is private, so it wasn't added." }
}

/// What the device's network looked like when a pending link failed (#5640). `unknown` is before the app's
/// connectivity monitor has reported: nothing is failed on a guess, so it is treated like offline.
public enum PendingHandoffNetworkState: Equatable, Sendable {
    case unknown
    case offline
    case online
}

/// How many times each pending link has failed to connect while the device was online (#5640). Kept for
/// the app's run by its model; a link's count clears when it imports or leaves the pending folder.
public final class PendingHandoffOnlineFailures {
    private var counts: [String: Int] = [:]

    public init() {}

    /// Adds one failure for `payloadID` and returns its new count.
    public func record(_ payloadID: String) -> Int {
        let count = (counts[payloadID] ?? 0) + 1
        counts[payloadID] = count
        return count
    }

    public func clear(_ payloadID: String) { counts[payloadID] = nil }

    public func count(for payloadID: String) -> Int { counts[payloadID] ?? 0 }
}

public enum PendingHandoffOutcome: Equatable, Sendable {
    case imported
    /// Left pending: the next activation, or the network coming back, retries it.
    case waitingForNetwork
    /// Moved to the failed inbox; the listener is told.
    case quarantined(reason: String)
    /// Moved to the failed inbox with a readable reason, and no error is raised: the link is simply unsupported.
    case notPlayable(reason: String)
    case deletedInvalidPayload
    case missing
    /// A private Google Doc (#2998): the payload is deleted, not quarantined, and the listener is shown the copy steps.
    case needsSignIn(documentURL: String)

    /// The value written to diagnostics under `pendingSourceLinkPayload:<id>`. The reason is readable text for the
    /// listener's failed inbox and can name a page or a file, so the export carries only which kind of stop it was (#3548).
    public var diagnosticValue: String {
        switch self {
        case .imported: return "imported"
        case .waitingForNetwork: return "waiting_for_network"
        case .quarantined: return "quarantined:import_failed"
        case .notPlayable: return "quarantined:link_not_playable"
        case .deletedInvalidPayload: return "deleted_invalid_payload"
        case .missing: return "missing"
        case .needsSignIn: return "deleted_private_google_doc"
        }
    }
}

/// One pass over the pending handoffs, in order. The store and the importer are closures so the app passes
/// its App Group store and a host test passes a temporary one. Runs on the caller's actor.
public enum PendingHandoffDrain {
    public struct Report: Equatable, Sendable {
        public var outcomes: [(id: String, outcome: PendingHandoffOutcome)]
        /// Links whose host couldn't be found, left waiting only because the network hadn't reported yet, so nobody
        /// knew if the phone was online (#5640). Online they would have failed.
        public var undecidedWaitingCount = 0
        /// A payload this pass read came from the share sheet (`ShareSetupRule`), whatever its outcome: "Save pages
        /// from Safari" counts as done even when the link waits for internet or fails (#5837).
        public var shareSetupSeen = false
        public var waitingCount: Int { outcomes.filter { $0.outcome == .waitingForNetwork }.count }
        public var quarantinedCount: Int {
            outcomes.filter {
                switch $0.outcome {
                case .quarantined, .notPlayable: return true
                default: return false
                }
            }.count
        }

        /// The reasons the listener is told about: links that failed for good, not ones that are simply unsupported.
        public var announcedFailures: [String] {
            outcomes.compactMap { entry -> String? in
                if case .quarantined(let reason) = entry.outcome { return reason } else { return nil }
            }
        }

        /// The private Google Docs this pass dropped, in order, for the "Show how" banner (#2998).
        public var privateGoogleDocs: [String] {
            outcomes.compactMap { entry -> String? in
                if case .needsSignIn(let documentURL) = entry.outcome { return documentURL } else { return nil }
            }
        }

        public init(outcomes: [(id: String, outcome: PendingHandoffOutcome)] = []) {
            self.outcomes = outcomes
        }

        public static func == (lhs: Report, rhs: Report) -> Bool {
            lhs.outcomes.map(\.id) == rhs.outcomes.map(\.id) && lhs.outcomes.map(\.outcome) == rhs.outcomes.map(\.outcome)
        }
    }

    public static func run(
        payloadIDs: [String],
        isolation: isolated (any Actor)? = #isolation,
        importPayload: (String) async throws -> Void,
        deletePayload: (String) async throws -> Void,
        quarantine: (String, String) async throws -> Void,
        storeOutcome: (any Error) -> PendingHandoffOutcome? = { _ in nil },
        network: () -> PendingHandoffNetworkState = { .unknown },
        onlineFailures: PendingHandoffOnlineFailures? = nil,
        record: (String, PendingHandoffOutcome) -> Void = { _, _ in },
        arrival: (String) async -> ShareArrival? = { _ in nil },
        onShareSetupSeen: (String) -> Void = { _ in }
    ) async -> Report {
        var report = Report()
        for payloadID in payloadIDs {
            // Read before the import, so the setup counts at once and whatever the import does (#5837).
            if let read = await arrival(payloadID), ShareSetupRule.counts(read) {
                onShareSetupSeen(payloadID)
                report.shareSetupSeen = true
            }
            let outcome: PendingHandoffOutcome
            do {
                try await importPayload(payloadID)
                try await deletePayload(payloadID)
                outcome = .imported
            } catch {
                // Read after the failure, so a phone that went offline during the download waits.
                let state = network()
                var failures = 1
                if PendingHandoffRetryPolicy.countsAsOnlineFailure(error, network: state), let onlineFailures {
                    failures = onlineFailures.record(payloadID)
                }
                let decided = PendingHandoffRetryPolicy.outcome(
                    for: error, network: state, onlineFailures: failures, storeOutcome: storeOutcome
                )
                switch decided {
                case .deletedInvalidPayload, .needsSignIn:
                    try? await deletePayload(payloadID)
                case .quarantined(let reason), .notPlayable(let reason):
                    try? await quarantine(payloadID, reason)
                case .imported, .waitingForNetwork, .missing:
                    break
                }
                if decided == .waitingForNetwork, state == .unknown,
                   PendingHandoffRetryPolicy.isHostNotFound(error) {
                    report.undecidedWaitingCount += 1
                }
                outcome = decided
            }
            if outcome != .waitingForNetwork { onlineFailures?.clear(payloadID) }
            record(payloadID, outcome)
            report.outcomes.append((payloadID, outcome))
        }
        return report
    }
}
