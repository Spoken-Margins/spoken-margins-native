import Foundation

// The sender check before a share link (#2239 step 3). `POST /api/v1/links/sender` is attested and carries no
// content (research/B4/server/internal/api/sender.go). The answer is the install's standing on the strike ladder and,
// when sharing is allowed, a one-use permit the upload then sends in `X-SM-Link-Permit`. The server ties the new link
// to a keyed hash of the install until the link expires, so a report of that link can count toward the ladder.
//
// What the sender is told is deliberately small and the same for every report category: one line when a link was
// taken down, and a plain pause or end message. No button, no category, no way to dispute (owner, 2026-10-20).

/// The one line shown when a link the sender made was taken down after a report. It never names a category: an
/// abuse-material report reads the same as any other. The words are the app's own; the server only says whether to
/// show them, so a changed server answer can't put anything else on the screen.
public enum ShareLinkTakedownNotice {
    public static let text = "A link you shared was taken down after a report"
}

/// What the server said about this install as a sender.
public struct ShareLinkSenderStanding: Equatable, Sendable {
    /// Present only when sharing is allowed; spent by one upload and good for about ten minutes.
    public var permit: String?
    public var sharingPausedUntil: Date?
    public var sharingEnded: Bool
    /// A link was taken down since the last check. Shown once, then the server forgets it.
    public var hasTakedownNotice: Bool

    public var sharingAllowed: Bool { permit != nil }

    public init(permit: String?, sharingPausedUntil: Date?, sharingEnded: Bool, hasTakedownNotice: Bool) {
        self.permit = permit
        self.sharingPausedUntil = sharingPausedUntil
        self.sharingEnded = sharingEnded
        self.hasTakedownNotice = hasTakedownNotice
    }
}

public enum ShareLinkSenderCheckOutcome: Equatable, Sendable {
    case standing(ShareLinkSenderStanding)
    /// The standing could not be established on this phone, so there is nothing to check: it can't attest (the
    /// Simulator, a few older devices), Apple's call failed (the app has no App Attest entitlement until the owner
    /// enables the capability), or the server did not accept the registration or the request. What happens next is the
    /// fault policy's call (`ShareLinkFaultPolicy`, #4134): with refuse mode off, as today, the link is made without a
    /// permit, because the server does not require one until a real phone has proven the path (#1593); with it on, the
    /// reason picks the line the sender sees.
    case notChecked(ShareLinkUncheckedReason)
    /// The check could not be made and no link should be: the reason, as the sender screen already says it.
    case failed(ShareLinkFallback)
}

/// Why the sender check has no standing (#4134). One case per fault in the Design's table, so each can be mapped on its
/// own in refuse mode and tested.
public enum ShareLinkUncheckedReason: Equatable, Sendable, CaseIterable {
    /// The phone can't attest (`AppAttestFailure.unsupported`).
    case cannotAttest
    /// Apple's attest call, the registration or the gate timed out or failed: may pass on a later try.
    case attestFailed
    /// A registration failed recently and the client is waiting before it tries again (up to 6 hours, in memory).
    case registrationWaiting
    /// 401 `clock_skew`: the phone's clock is more than five minutes from the server's.
    case clockSkew
    /// 401 `unknown_key` after the client's one key replacement.
    case unknownKey
    /// 401 `invalid_assertion` once, with the key's one replacement still to come on the next refusal: may pass on a retry.
    case invalidAssertionOnce
    /// 401 `invalid_assertion` past the bounded re-attest.
    case invalidAssertion
    /// 401 `missing_assertion`, or a 401 the app can't read.
    case missingAssertion
    /// 400, 404 or any other answer the sender endpoint shouldn't give.
    case rejected
    /// 503 `disabled`: the server operator turned the attest service or the sender ledger off, which means "make the
    /// link unattributed" (smserver: "without it links still work, unattributed").
    case operatorDisabled
    /// Any other 5xx.
    case serverError
}

/// Apple's DeviceCheck token for this phone (#1728): the app's `DCDevice.current`, a fake in tests. The token is short
/// lived and names no one; the server passes it to Apple to read or set the two bits that keep the strike ladder's step
/// across a reinstall, and keeps nothing.
public protocol DeviceCheckTokenProviding: Sendable {
    var isSupported: Bool { get }
    func generateToken() async throws -> Data
}

public enum ShareLinkSenderCheck {
    public static let path = "/api/v1/links/sender"
    /// How long the check waits for Apple's DeviceCheck token before giving up on the link (#1728 Design).
    public static let deviceCheckTokenTimeout: Duration = .seconds(10)

    /// Asks the server for the install's standing. Never throws: every failure is an outcome the screen handles.
    ///
    /// With a `deviceCheck` provider the phone supports, the body says the app can send a token
    /// (`{"deviceCheck": true}`); once the strike ladder is active the server answers `deviceCheckWanted`, and the check
    /// is sent once more with the token. Only then is a token made (#1728 Done when: "only when the server asks"). With
    /// none, the body is empty, as every build before the flag sent it, and the server answers from its own record.
    public static func check(
        using client: AttestedServerClient, deviceCheck: DeviceCheckTokenProviding? = nil,
        tokenTimeout: Duration = deviceCheckTokenTimeout
    ) async -> ShareLinkSenderCheckOutcome {
        let offersToken = deviceCheck?.isSupported == true
        let first = await send(offersToken ? body(token: nil) : Data(), using: client)
        guard case .answered(.deviceCheckWanted) = first else { return first.outcome }
        // No token means no link: the attest-fault path would let a paused phone skip its pause (Design, default 4).
        guard offersToken, let deviceCheck,
              let token = await token(from: deviceCheck, timeout: tokenTimeout) else { return .failed(.unavailable) }
        let second = await send(body(token: token), using: client)
        // Asked twice is not an answer this app can act on.
        if case .answered(.deviceCheckWanted) = second { return .failed(.unavailable) }
        return second.outcome
    }

    /// One attested send and what it came to.
    private enum Sent {
        case answered(SenderAnswer)
        case ended(ShareLinkSenderCheckOutcome)

        var outcome: ShareLinkSenderCheckOutcome {
            switch self {
            case .answered(.standing(let standing)): .standing(standing)
            // Only reached by a check that sent no flag: an older answer this build can't act on.
            case .answered(.deviceCheckWanted): .failed(.failed)
            case .ended(let outcome): outcome
            }
        }
    }

    private static func send(_ body: Data, using client: AttestedServerClient) async -> Sent {
        let answer: (status: Int, body: Data)
        do {
            answer = try await client.send(path: path, body: body)
        } catch AppAttestFailure.unsupported {
            return .ended(.notChecked(.cannotAttest))
        } catch AppAttestFailure.offline {
            return .ended(.failed(.offline))
        } catch AppAttestFailure.needsConsent {
            return .ended(.failed(.unavailable))
        } catch AppAttestFailure.refused {
            // This install is blocked. The server says nothing more, and neither does the app.
            return .ended(.failed(.unavailable))
        } catch AppAttestFailure.registrationWaiting {
            return .ended(.notChecked(.registrationWaiting))
        } catch {
            // Apple's call or the registration failed: no standing could be established, and none is assumed.
            return .ended(.notChecked(.attestFailed))
        }
        switch answer.status {
        case 200:
            guard let decoded = decodeAnswer(answer.body) else { return .ended(.failed(.failed)) }
            return .answered(decoded)
        case 429: return .ended(.failed(.busy))
        // Apple refused the token (sender.go `deviceCheckFailed`): no standing, and no link without one.
        case 400 where AttestedServerClient.errorCode(answer.body) == "bad_device_token": return .ended(.failed(.unavailable))
        default:
            let reason = uncheckedReason(status: answer.status, body: answer.body)
            // One refusal of the key is not yet past the bounded re-attest: the next tap replaces it (#4134).
            if reason == .invalidAssertion, client.nextInvalidAssertionReplacesKey { return .ended(.notChecked(.invalidAssertionOnce)) }
            return .ended(.notChecked(reason))
        }
    }

    /// The signed body: the flag, and the token when the server asked for it.
    static func body(token: Data?) -> Data {
        var fields: [String: Any] = ["deviceCheck": true]
        if let token { fields["deviceCheckToken"] = token.base64EncodedString() }
        return (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data()
    }

    /// Apple's token, or nil when it fails or takes longer than `timeout`. A provider that never answers is left behind,
    /// not waited on.
    static func token(from provider: DeviceCheckTokenProviding, timeout: Duration) async -> Data? {
        let once = ResumeOnce()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            once.set(continuation)
            let timer = Task {
                try? await Task.sleep(for: timeout)
                // Cancelled means the token came first; a cancelled sleep returns at once and must not answer nil.
                guard !Task.isCancelled else { return }
                once.resume(nil)
            }
            Task {
                let token = try? await provider.generateToken()
                // Answer before cancelling the timer, so its wake-up can't win the race and drop a good token.
                once.resume(token.flatMap { $0.isEmpty ? nil : $0 })
                timer.cancel()
            }
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data?, Never>?
        func set(_ continuation: CheckedContinuation<Data?, Never>) { lock.withLock { self.continuation = continuation } }
        func resume(_ value: Data?) {
            let waiting = lock.withLock { () -> CheckedContinuation<Data?, Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }

    /// The reason for an answer that is neither a standing nor a failure the screen already says (#4134). The error
    /// codes are the attested middleware's (`research/B4/server/internal/api/api.go`, `attested`).
    static func uncheckedReason(status: Int, body: Data) -> ShareLinkUncheckedReason {
        let code = AttestedServerClient.errorCode(body)
        switch status {
        case 401:
            switch code {
            case "clock_skew": return .clockSkew
            case "unknown_key": return .unknownKey
            case "invalid_assertion": return .invalidAssertion
            default: return .missingAssertion
            }
        // 503 `disabled` is the attest service or the sender ledger being off, which the server means as "make the link
        // unattributed". If links themselves are off, the upload's own 503 says so.
        case 503 where code == "disabled": return .operatorDisabled
        case 500...599: return .serverError
        default: return .rejected
        }
    }

    /// The standing in a 200 from the sender check, for an app that sends the attested request itself (Android).
    public static func standing(from body: Data) -> ShareLinkSenderStanding? { decode(body) }

    /// A 200 from the sender check: a standing, or the server asking for the DeviceCheck token (#1728).
    enum SenderAnswer: Equatable {
        case standing(ShareLinkSenderStanding)
        case deviceCheckWanted
    }

    static func decodeAnswer(_ body: Data) -> SenderAnswer? {
        struct Wanted: Decodable { var deviceCheckWanted: Bool }
        if let wanted = try? JSONDecoder().decode(Wanted.self, from: body), wanted.deviceCheckWanted { return .deviceCheckWanted }
        return decode(body).map(SenderAnswer.standing)
    }

    static func decode(_ body: Data) -> ShareLinkSenderStanding? {
        struct Answer: Decodable {
            var sharingAllowed: Bool
            var sharingEnded: Bool
            var notice: String?
            var sharingPausedUntil: String?
            var permit: String?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: body) else { return nil }
        // An allowed answer without a permit, or a permit on a refusal, is not an answer this app understands.
        let permit = answer.permit.flatMap { $0.isEmpty ? nil : $0 }
        guard answer.sharingAllowed == (permit != nil) else { return nil }
        return ShareLinkSenderStanding(
            permit: permit,
            sharingPausedUntil: answer.sharingPausedUntil.flatMap(parseDate),
            sharingEnded: answer.sharingEnded,
            hasTakedownNotice: !(answer.notice ?? "").isEmpty
        )
    }

    /// Go writes RFC 3339 with up to nanoseconds; accept it with or without a fraction.
    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        // Nanosecond fractions are longer than the formatter takes: cut the fraction to milliseconds.
        guard let dot = text.firstIndex(of: "."),
              let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) else { return nil }
        let fraction = text[text.index(after: dot)..<zone].prefix(3)
        return fractional.date(from: String(text[..<dot]) + "." + fraction + String(text[zone...]))
    }
}

/// The takedown line, kept until the sender's screen has shown it. The server marks a notice shown the moment it
/// sends it, so a notice the phone drops would be lost; the phone keeps it until a screen has had it on show.
public final class ShareLinkTakedownNoticeStore: @unchecked Sendable {
    public static let defaultsKey = "shareLinkTakedownNotice.pending"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isPending: Bool { defaults.bool(forKey: Self.defaultsKey) }
    public func setPending() { defaults.set(true, forKey: Self.defaultsKey) }
    public func clear() { defaults.removeObject(forKey: Self.defaultsKey) }
}
