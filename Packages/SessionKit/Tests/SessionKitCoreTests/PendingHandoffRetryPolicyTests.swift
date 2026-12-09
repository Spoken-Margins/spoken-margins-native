import Foundation
import XCTest
@testable import SessionKit

/// #1546: a link sent from Safari while offline was quarantined for good, with no message and no retry.
final class PendingHandoffRetryPolicyTests: XCTestCase {
    private struct BadPDF: LocalizedError {
        var errorDescription: String? { "The shared link did not return a readable PDF." }
    }

    private enum StoreError: Error { case invalid, missing }

    func testConnectionFailuresAreTransientAndOthersAreNot() {
        let transient: [URLError.Code] = [
            .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost,
            .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff
        ]
        for code in transient {
            XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(URLError(code)), "\(code.rawValue)")
        }
        let permanent: [URLError.Code] = [
            .badServerResponse, .badURL, .unsupportedURL, .fileDoesNotExist, .cancelled,
            .secureConnectionFailed, .dataLengthExceedsMaximum, .userAuthenticationRequired, .unknown
        ]
        for code in permanent {
            XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(URLError(code)), "\(code.rawValue)")
        }
        XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(BadPDF()))
        XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(SessionKitError.persistenceFailed("x")))
        XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(CancellationError()))
    }

    func testWrappedConnectionFailuresAreTransient() {
        let offline = URLError(.notConnectedToInternet)
        // A bare NSError in the URL domain, as Objective-C APIs hand it over.
        XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        ))
        // Wrapped one and two levels deep under NSUnderlyingErrorKey.
        let once = NSError(domain: "SomeLoader", code: 1, userInfo: [NSUnderlyingErrorKey: offline as NSError])
        let twice = NSError(domain: "Outer", code: 2, userInfo: [NSUnderlyingErrorKey: once])
        XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(once))
        XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(twice))
        // Among several underlying errors.
        let several = NSError(domain: "Outer", code: 3, userInfo: [
            PendingHandoffRetryPolicy.multipleUnderlyingErrorsKey: [NSError(domain: "x", code: 1), URLError(.networkConnectionLost) as NSError]
        ])
        XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(several))
        // The article extractor's wrapper, which a shared article link throws.
        XCTAssertTrue(PendingHandoffRetryPolicy.isTransientNetworkFailure(
            LinkArticleFallbackError(extractorFailure: offline.localizedDescription, extractorError: offline)
        ))
        XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(
            LinkArticleFallbackError(extractorFailure: "no article", extractorError: BadPDF())
        ))
        XCTAssertFalse(PendingHandoffRetryPolicy.isTransientNetworkFailure(
            NSError(domain: "Outer", code: 4, userInfo: [NSUnderlyingErrorKey: URLError(.badServerResponse) as NSError])
        ))
    }

    func testOutcomeKeepsStoreErrorsAndDiagnosticValues() {
        let storeOutcome: (any Error) -> PendingHandoffOutcome? = {
            switch $0 as? StoreError {
            case .invalid: return .deletedInvalidPayload
            case .missing: return .missing
            case nil: return nil
            }
        }
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: StoreError.invalid, storeOutcome: storeOutcome), .deletedInvalidPayload)
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: StoreError.missing, storeOutcome: storeOutcome), .missing)
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: URLError(.notConnectedToInternet)).diagnosticValue, "waiting_for_network")
        XCTAssertEqual(
            PendingHandoffRetryPolicy.outcome(for: BadPDF()).diagnosticValue,
            "quarantined:import_failed"
        )
        XCTAssertNil(PendingHandoffRetryPolicy.waitingLine(count: 0))
        XCTAssertEqual(PendingHandoffRetryPolicy.waitingLine(count: 1), "1 link waiting for a connection")
        XCTAssertEqual(PendingHandoffRetryPolicy.waitingLine(count: 3), "3 links waiting for a connection")
    }

    /// The owner's case: offline, the link stays pending (today it was quarantined); back online, the
    /// next pass imports it and nothing lands in the failed inbox.
    @MainActor
    func testOfflineLinkWaitsThenImportsWhenOnline() async {
        let store = FakeHandoffStore(pending: ["source-link-A35C07CC"])
        var online = false
        var imported: [String] = []
        let importPayload: (String) async throws -> Void = { id in
            guard online else { throw URLError(.notConnectedToInternet) }
            imported.append(id)
        }

        let offlinePass = await store.drain(importPayload)
        XCTAssertEqual(offlinePass.outcomes.map(\.outcome), [.waitingForNetwork])
        XCTAssertEqual(offlinePass.waitingCount, 1)
        XCTAssertEqual(store.pending, ["source-link-A35C07CC"], "an offline link must stay pending for the next pass")
        XCTAssertTrue(store.quarantined.isEmpty, "an offline link must not be quarantined")

        online = true
        let onlinePass = await store.drain(importPayload)
        XCTAssertEqual(onlinePass.outcomes.map(\.outcome), [.imported])
        XCTAssertEqual(onlinePass.waitingCount, 0)
        XCTAssertEqual(imported, ["source-link-A35C07CC"])
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertTrue(store.quarantined.isEmpty)
    }

    @MainActor
    func testNonNetworkFailureQuarantinesWithItsReason() async {
        let store = FakeHandoffStore(pending: ["bad", "fine"])
        let report = await store.drain { id in
            if id == "bad" { throw BadPDF() }
        }
        XCTAssertEqual(report.outcomes.map(\.outcome), [
            .quarantined(reason: "The shared link did not return a readable PDF."), .imported
        ])
        XCTAssertEqual(report.quarantinedCount, 1)
        XCTAssertEqual(store.quarantined, ["bad": "The shared link did not return a readable PDF."])
        XCTAssertTrue(store.pending.isEmpty)
    }

    /// The integration run's failure: a Spotify share (the resolver says "unsupported") reached the listener as an
    /// error banner reading "persistence_failed:...". It goes to the inbox with the readable message and no banner.
    @MainActor
    func testUnplayableLinkIsQuarantinedWithItsMessageAndNoAnnouncement() async {
        let message = "Spoken Margins could not find a public audio file for this Spotify episode."
        let store = FakeHandoffStore(pending: ["spotify", "bad"])
        let report = await store.drain { id in
            if id == "spotify" { throw SourceLinkNotPlayableError(message) }
            throw BadPDF()
        }
        XCTAssertEqual(report.outcomes.map(\.outcome), [
            .notPlayable(reason: message), .quarantined(reason: "The shared link did not return a readable PDF.")
        ])
        XCTAssertEqual(report.quarantinedCount, 2)
        XCTAssertEqual(report.announcedFailures, ["The shared link did not return a readable PDF."])
        XCTAssertEqual(store.quarantined["spotify"], message)
        XCTAssertEqual(report.outcomes.first?.outcome.diagnosticValue, "quarantined:link_not_playable")
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testQuarantineReasonDropsTheInternalErrorCode() {
        let error = SessionKitError.persistenceFailed("This share does not contain a valid podcast, RSS, or audio URL.")
        XCTAssertEqual(error.localizedDescription, "persistence_failed:This share does not contain a valid podcast, RSS, or audio URL.")
        XCTAssertEqual(
            PendingHandoffRetryPolicy.outcome(for: error),
            .quarantined(reason: "This share does not contain a valid podcast, RSS, or audio URL.")
        )
        XCTAssertEqual(PendingHandoffRetryPolicy.readableReason(for: BadPDF()), "The shared link did not return a readable PDF.")
        XCTAssertEqual(PendingHandoffRetryPolicy.readableReason(for: URLError(.badURL)), URLError(.badURL).localizedDescription)
    }

    /// #5640: a link to a host that doesn't exist waited "for a connection" forever with the simulator online.
    /// With the device online it fails at once with a plain reason; offline, or before the network reports, it waits.
    @MainActor
    func testUnknownHostFailsOnlineAndWaitsOffline() async {
        let unknownHosts: [any Error] = [
            URLError(.cannotFindHost),
            URLError(.dnsLookupFailed),
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost),
            NSError(domain: "Loader", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.cannotFindHost) as NSError]),
            LinkArticleFallbackError(extractorFailure: "host", extractorError: URLError(.cannotFindHost))
        ]
        for error in unknownHosts {
            let online = FakeHandoffStore(pending: ["example-invalid"])
            let onlinePass = await online.drain(network: .online) { _ in throw error }
            XCTAssertEqual(
                onlinePass.outcomes.map(\.outcome),
                [.quarantined(reason: PendingHandoffRetryPolicy.hostNotFoundReason)], "\(error)"
            )
            XCTAssertEqual(onlinePass.announcedFailures, [PendingHandoffRetryPolicy.hostNotFoundReason])
            XCTAssertEqual(online.quarantined, ["example-invalid": PendingHandoffRetryPolicy.hostNotFoundReason])
            XCTAssertEqual(onlinePass.waitingCount, 0)

            for state in [PendingHandoffNetworkState.offline, .unknown] {
                let store = FakeHandoffStore(pending: ["example-invalid"])
                let pass = await store.drain(network: state) { _ in throw error }
                XCTAssertEqual(pass.outcomes.map(\.outcome), [.waitingForNetwork], "\(state) \(error)")
                XCTAssertEqual(store.pending, ["example-invalid"])
                XCTAssertTrue(store.quarantined.isEmpty)
                XCTAssertEqual(pass.undecidedWaitingCount, state == .unknown ? 1 : 0)
            }
        }

        // An offline error before the network reports waits as before and asks for no extra retry.
        let offline = FakeHandoffStore(pending: ["offline"])
        let pass = await offline.drain(network: .unknown) { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(pass.outcomes.map(\.outcome), [.waitingForNetwork])
        XCTAssertEqual(pass.undecidedWaitingCount, 0)
    }

    /// Offline sharing (#1546) still works with the network known: offline waits, and back online it imports.
    @MainActor
    func testOfflineLinkStillWaitsWithTheNetworkKnownThenImports() async {
        let store = FakeHandoffStore(pending: ["offline"])
        let failures = PendingHandoffOnlineFailures()
        var online = false
        let importPayload: (String) async throws -> Void = { _ in
            guard online else { throw URLError(.notConnectedToInternet) }
        }
        for _ in 0..<5 {
            let pass = await store.drain(network: .offline, failures: failures, importPayload)
            XCTAssertEqual(pass.outcomes.map(\.outcome), [.waitingForNetwork])
        }
        XCTAssertEqual(failures.count(for: "offline"), 0, "offline failures never count toward failing the link")
        online = true
        let pass = await store.drain(network: .online, failures: failures, importPayload)
        XCTAssertEqual(pass.outcomes.map(\.outcome), [.imported])
        XCTAssertTrue(store.quarantined.isEmpty)
    }

    /// Another connection failure with the device online waits twice, then fails on the third try.
    @MainActor
    func testRepeatedOnlineConnectionFailureFailsOnTheThirdTry() async {
        XCTAssertEqual(PendingHandoffRetryPolicy.maxOnlineConnectionFailures, 3)
        let store = FakeHandoffStore(pending: ["slow"])
        let failures = PendingHandoffOnlineFailures()
        let fail: (String) async throws -> Void = { _ in throw URLError(.timedOut) }

        let first = await store.drain(network: .online, failures: failures, fail)
        let offline = await store.drain(network: .offline, failures: failures, fail)
        let second = await store.drain(network: .online, failures: failures, fail)
        XCTAssertEqual([first, offline, second].flatMap { $0.outcomes.map(\.outcome) }, Array(repeating: .waitingForNetwork, count: 3))
        XCTAssertEqual(failures.count(for: "slow"), 2)

        let third = await store.drain(network: .online, failures: failures, fail)
        XCTAssertEqual(third.outcomes.map(\.outcome), [.quarantined(reason: PendingHandoffRetryPolicy.keptFailingOnlineReason)])
        XCTAssertEqual(store.quarantined, ["slow": PendingHandoffRetryPolicy.keptFailingOnlineReason])
        XCTAssertEqual(failures.count(for: "slow"), 0, "a Retry from the Import Inbox starts the count again")

        // The phone's own limits never count, online or not: they wait however often they happen.
        for code in [URLError.Code.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive] {
            let limited = FakeHandoffStore(pending: ["limited"])
            for _ in 0..<5 {
                let pass = await limited.drain(network: .online, failures: failures) { _ in throw URLError(code) }
                XCTAssertEqual(pass.outcomes.map(\.outcome), [.waitingForNetwork], "\(code.rawValue)")
            }
            XCTAssertEqual(failures.count(for: "limited"), 0, "\(code.rawValue)")
        }

        // Without a counter, an online timeout still waits: nothing fails on one try.
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: URLError(.timedOut), network: .online), .waitingForNetwork)
    }

    @MainActor
    func testStoreErrorsKeepTheirHandling() async {
        let store = FakeHandoffStore(pending: ["invalid", "missing"])
        let report = await store.drain(storeOutcome: {
            switch $0 as? StoreError {
            case .invalid: return .deletedInvalidPayload
            case .missing: return .missing
            case nil: return nil
            }
        }) { id in
            throw id == "invalid" ? StoreError.invalid : StoreError.missing
        }
        XCTAssertEqual(report.outcomes.map(\.outcome), [.deletedInvalidPayload, .missing])
        XCTAssertEqual(store.pending, ["missing"])
        XCTAssertTrue(store.quarantined.isEmpty)
    }
}

@MainActor
private final class FakeHandoffStore {
    var pending: [String]
    var quarantined: [String: String] = [:]

    init(pending: [String]) { self.pending = pending }

    func drain(
        storeOutcome: @escaping (any Error) -> PendingHandoffOutcome? = { _ in nil },
        network: PendingHandoffNetworkState = .unknown,
        failures: PendingHandoffOnlineFailures? = nil,
        _ importPayload: (String) async throws -> Void
    ) async -> PendingHandoffDrain.Report {
        await PendingHandoffDrain.run(
            payloadIDs: pending,
            importPayload: importPayload,
            deletePayload: { id in self.pending.removeAll { $0 == id } },
            quarantine: { id, reason in
                self.quarantined[id] = reason
                self.pending.removeAll { $0 == id }
            },
            storeOutcome: storeOutcome,
            network: { network },
            onlineFailures: failures
        )
    }
}
