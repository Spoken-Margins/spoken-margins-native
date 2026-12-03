import Foundation
import XCTest
@testable import SessionKit

/// The app's half of #1728: the DeviceCheck token only when the server asks, and what a paused or ended sender sees.
/// Answers are copied from `research/B4/server/internal/api/sender.go`.
final class ShareLinkDeviceCheckTests: XCTestCase {
    final class Tokens: DeviceCheckTokenProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let supported: Bool
        let token: Data?
        let hangs: Bool
        init(supported: Bool = true, token: Data? = Data("dc-token".utf8), hangs: Bool = false) {
            self.supported = supported; self.token = token; self.hangs = hangs
        }
        var isSupported: Bool { supported }
        var requests: Int { lock.withLock { count } }
        func generateToken() async throws -> Data {
            lock.withLock { count += 1 }
            if hangs {
                // Never answers in the test's time, and ignores cancellation, as a stuck system call would.
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            }
            guard let token else { throw URLError(.cannotConnectToHost) }
            return token
        }
    }

    private final class Provider: AppAttestKeyProvider, @unchecked Sendable {
        var isSupported: Bool { true }
        func generateKey() async throws -> String { Data(repeating: 7, count: 32).base64EncodedString() }
        func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("a".utf8) }
        func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data { Data("s".utf8) }
    }

    /// The bodies the sender endpoint received, in order.
    final class Bodies: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Data] = []
        var values: [Data] { lock.withLock { all } }
        func add(_ body: Data) { lock.withLock { all.append(body) } }
    }

    static let allowed = #"{"sharingAllowed":true,"sharingEnded":false,"permit":"p"}"#
    static let wanted = #"{"deviceCheckWanted":true}"#

    /// A real `AttestedServerClient` over a fake server whose sender endpoint gives `answers` in turn.
    private func check(
        tokens: Tokens?, answers: [(Int, String)], bodies: Bodies = Bodies(), offline: Bool = false,
        timeout: Duration = .seconds(10)
    ) async -> ShareLinkSenderCheckOutcome {
        let name = "ShareLinkDeviceCheckTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let client = AttestedServerClient(
            provider: Provider(), store: AppAttestKeyStore(defaults: defaults), consent: { true },
            server: { URL(string: "https://links.example.test\($0)")! }
        ) { url, _, body in
            if offline { throw URLError(.notConnectedToInternet) }
            switch url.path {
            case "/api/v1/attest/challenge": return (200, Data(#"{"challenge":"\#(Data(repeating: 1, count: 32).base64EncodedString())"}"#.utf8))
            case "/api/v1/attest/register": return (201, Data("{}".utf8))
            default:
                bodies.add(body)
                let (status, text) = answers[min(bodies.values.count, answers.count) - 1]
                return (status, Data(text.utf8))
            }
        }
        return await ShareLinkSenderCheck.check(using: client, deviceCheck: tokens, tokenTimeout: timeout)
    }

    /// A check body as its keys and typed values. `JSONDecoder` rather than `JSONSerialization`, which on Linux reads
    /// a JSON `true` back as the number 1.
    private struct Body: Decodable, Equatable {
        var deviceCheck: Bool?
        var deviceCheckToken: String?
        var keys: Set<String> = []
        private struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        init(deviceCheck: Bool? = nil, deviceCheckToken: String? = nil) {
            self.deviceCheck = deviceCheck
            self.deviceCheckToken = deviceCheckToken
            keys = Set([deviceCheck.map { _ in "deviceCheck" }, deviceCheckToken.map { _ in "deviceCheckToken" }].compactMap { $0 })
        }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            deviceCheck = try container.decodeIfPresent(Bool.self, forKey: Key(stringValue: "deviceCheck"))
            deviceCheckToken = try container.decodeIfPresent(String.self, forKey: Key(stringValue: "deviceCheckToken"))
            keys = Set(container.allKeys.map(\.stringValue))
        }
    }

    private func json(_ data: Data) -> Body? {
        try? JSONDecoder().decode(Body.self, from: data)
    }

    func testTheFirstCheckOffersATokenAndMakesNone() async {
        let tokens = Tokens()
        let bodies = Bodies()
        let result = await check(tokens: tokens, answers: [(200, Self.allowed)], bodies: bodies)
        XCTAssertEqual(result, .standing(ShareLinkSenderStanding(permit: "p", sharingPausedUntil: nil, sharingEnded: false, hasTakedownNotice: false)))
        XCTAssertEqual(bodies.values.map(json), [Body(deviceCheck: true)])
        XCTAssertEqual(tokens.requests, 0, "no token until the server asks for one")
    }

    func testWhenAskedTheTokenIsSentOnceAndTheAnswerIsTheStanding() async {
        let tokens = Tokens()
        let bodies = Bodies()
        let paused = #"{"sharingAllowed":false,"sharingEnded":false,"sharingPausedUntil":"2026-12-09T15:40:00Z"}"#
        let result = await check(tokens: tokens, answers: [(200, Self.wanted), (200, paused)], bodies: bodies)
        XCTAssertEqual(result, .standing(ShareLinkSenderStanding(
            permit: nil, sharingPausedUntil: ShareLinkSenderCheck.parseDate("2026-12-09T15:40:00Z"), sharingEnded: false, hasTakedownNotice: false)))
        XCTAssertEqual(tokens.requests, 1)
        XCTAssertEqual(bodies.values.map(json), [
            Body(deviceCheck: true),
            Body(deviceCheck: true, deviceCheckToken: Data("dc-token".utf8).base64EncodedString()),
        ])
    }

    /// A phone that can't make tokens (or a build with no provider) sends today's empty body, which the server answers
    /// from its record: the same bytes as the recorded contract fixture.
    func testWithoutDeviceCheckTheBodyIsEmptyAsBefore() async {
        for tokens in [nil, Tokens(supported: false)] {
            let bodies = Bodies()
            let result = await check(tokens: tokens, answers: [(200, Self.allowed)], bodies: bodies)
            guard case .standing = result else { return XCTFail("\(result)") }
            XCTAssertEqual(bodies.values, [Data()])
            XCTAssertEqual(tokens?.requests ?? 0, 0)
        }
    }

    /// Every way the ask can fail ends in no link, never in a link without a permit: a paused phone can't slip through.
    func testEveryFailureAfterTheAskMakesNoLink() async {
        let noToken = Tokens(token: nil)
        let askedTwice = Tokens()
        let refused = Tokens()
        let rows: [(String, Tokens, [(Int, String)])] = [
            ("no token", noToken, [(200, Self.wanted)]),
            ("asked twice", askedTwice, [(200, Self.wanted), (200, Self.wanted)]),
            ("Apple refused the token", refused, [(200, Self.wanted), (400, #"{"error":"bad_device_token"}"#)]),
        ]
        for (name, tokens, answers) in rows {
            let result = await check(tokens: tokens, answers: answers)
            XCTAssertEqual(result, .failed(.unavailable), name)
            XCTAssertEqual(tokens.requests, 1, "\(name): one token per check, never a second")
        }
        // A plain 400 is still the rejected request it was.
        let other = await check(tokens: Tokens(), answers: [(200, Self.wanted), (400, #"{"error":"bad_request"}"#)])
        XCTAssertEqual(other, .notChecked(.rejected))
    }

    func testATokenThatNeverComesIsGivenUpOn() async {
        let tokens = Tokens(hangs: true)
        let result = await check(tokens: tokens, answers: [(200, Self.wanted)], timeout: .milliseconds(50))
        XCTAssertEqual(result, .failed(.unavailable))
    }

    func testOfflineAtTheCheckIsOffline() async {
        let tokens = Tokens()
        let result = await check(tokens: tokens, answers: [(200, Self.allowed)], offline: true)
        XCTAssertEqual(result, .failed(.offline))
        XCTAssertEqual(tokens.requests, 0)
    }

    func testTheAskDecodesAndIsNeverAPermit() {
        XCTAssertEqual(ShareLinkSenderCheck.decodeAnswer(Data(Self.wanted.utf8)), .deviceCheckWanted)
        XCTAssertNil(ShareLinkSenderCheck.decode(Data(Self.wanted.utf8)))
        XCTAssertNil(ShareLinkSenderCheck.decodeAnswer(Data(#"{"deviceCheckWanted":false}"#.utf8)))
    }

    /// A Share tap whose check asks for the token makes one token request and one link (#1728 Device conditions, burst).
    func testOneShareTapMakesOneTokenRequest() async throws {
        let tokens = Tokens()
        let name = "ShareLinkDeviceCheckTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let bodies = Bodies()
        let attested = AttestedServerClient(
            provider: Provider(), store: AppAttestKeyStore(defaults: defaults), consent: { true },
            server: { URL(string: "https://links.example.test\($0)")! }
        ) { url, _, body in
            switch url.path {
            case "/api/v1/attest/challenge": return (200, Data(#"{"challenge":"\#(Data(repeating: 1, count: 32).base64EncodedString())"}"#.utf8))
            case "/api/v1/attest/register": return (201, Data("{}".utf8))
            default:
                bodies.add(body)
                return (200, Data((bodies.values.count == 1 ? Self.wanted : Self.allowed).utf8))
            }
        }
        let created = #"{"path":"/l/0123456789abcdef0123456789abcdef","expiresAt":"2026-12-03T00:00:00Z"}"#
        let client = ShareLinkClient(
            server: { URL(string: "https://links.example.test\($0)")! }, consent: { true },
            senderCheck: { await ShareLinkSenderCheck.check(using: attested, deviceCheck: tokens) },
            post: { _, _, _, _ in (201, Data(created.utf8)) }
        )
        let preview = try ShareLinkPreviewBuilder.make(title: "T", show: nil, pageURL: nil, enclosureURL: nil, marginTexts: ["Hello."])
        let result = await client.makeLink(packet: Data([1]), preview: preview, linksState: .on)
        guard case .link = result else { return XCTFail("\(result)") }
        XCTAssertEqual(tokens.requests, 1)
        XCTAssertEqual(bodies.values.count, 2)
    }
}

final class ShareLinkStandingTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "ShareLinkStandingTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    private let now = Date(timeIntervalSince1970: 1_796_000_000) // 2026-11-30
    private func standing(permit: String? = nil, until: Date? = nil, ended: Bool = false, notice: Bool = false) -> ShareLinkSenderStanding {
        ShareLinkSenderStanding(permit: permit, sharingPausedUntil: until, sharingEnded: ended, hasTakedownNotice: notice)
    }

    // MARK: Memory

    func testEachAnswerIsRememberedAndAllowedClearsIt() {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        XCTAssertEqual(memory.current(now: now), .open)
        let week = now.addingTimeInterval(7 * 86_400)
        memory.record(standing(until: week), now: now)
        XCTAssertEqual(memory.current(now: now), .paused(week))
        memory.record(standing(ended: true), now: now)
        XCTAssertEqual(memory.current(now: now), .ended)
        memory.record(standing(permit: "p"), now: now)
        XCTAssertEqual(memory.current(now: now), .open)
    }

    func testAPastDateAndAMonthOldRecordReadAsOpen() {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        let week = now.addingTimeInterval(7 * 86_400)
        memory.record(standing(until: week), now: now)
        XCTAssertEqual(memory.current(now: week.addingTimeInterval(-1)), .paused(week))
        XCTAssertEqual(memory.current(now: week), .open, "the date passed")
        memory.record(standing(ended: true), now: now)
        XCTAssertEqual(memory.current(now: now.addingTimeInterval(29 * 86_400)), .ended)
        XCTAssertEqual(memory.current(now: now.addingTimeInterval(30 * 86_400)), .open, "older than 30 days reads as open")
    }

    func testANewInstanceOverTheSameDefaultsReadsTheSameStanding() {
        let defaults = freshDefaults()
        let week = now.addingTimeInterval(7 * 86_400)
        ShareLinkStandingMemory(defaults: defaults).record(standing(until: week), now: now)
        XCTAssertEqual(ShareLinkStandingMemory(defaults: defaults).current(now: now), .paused(week), "a relaunch keeps it")
        XCTAssertEqual(ShareLinkStandingMemory(defaults: freshDefaults()).current(now: now), .open, "a reinstall starts clean")
    }

    func testAnUploadPauseNeverOverwritesADateOrAnEnd() {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        memory.recordUploadPaused(now: now)
        XCTAssertEqual(memory.current(now: now), .paused(nil))
        let week = now.addingTimeInterval(7 * 86_400)
        memory.record(standing(until: week), now: now)
        memory.recordUploadPaused(now: now)
        XCTAssertEqual(memory.current(now: now), .paused(week))
        memory.record(standing(ended: true), now: now)
        memory.recordUploadPaused(now: now)
        XCTAssertEqual(memory.current(now: now), .ended)
    }

    func testTheQuietCheckRunsOnlyForAStoppedPhoneOnceADayWithConsent() {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        let dayLater = now.addingTimeInterval(86_400)
        XCTAssertFalse(memory.needsQuietCheck(now: dayLater, hasConsent: true), "nothing remembered")
        memory.record(standing(until: now.addingTimeInterval(30 * 86_400 - 1)), now: now)
        XCTAssertFalse(memory.needsQuietCheck(now: now.addingTimeInterval(86_399), hasConsent: true), "under a day")
        XCTAssertTrue(memory.needsQuietCheck(now: dayLater, hasConsent: true))
        XCTAssertFalse(memory.needsQuietCheck(now: dayLater, hasConsent: false), "never without consent")
        memory.record(standing(ended: true), now: now)
        XCTAssertTrue(memory.needsQuietCheck(now: dayLater, hasConsent: true))
        memory.record(standing(permit: "p"), now: now)
        XCTAssertFalse(memory.needsQuietCheck(now: dayLater, hasConsent: true), "open phones don't check")
        memory.recordUploadPaused(now: now)
        XCTAssertTrue(memory.needsQuietCheck(now: now.addingTimeInterval(1), hasConsent: true), "a pause with no date checks at once")
        XCTAssertFalse(memory.needsQuietCheck(now: now.addingTimeInterval(1), hasConsent: false), "still never without consent")
    }

    // MARK: The client writes it

    private func client(memory: ShareLinkStandingMemory, check: ShareLinkSenderCheckOutcome, upload: (Int, String) = (201, #"{"path":"/l/0123456789abcdef0123456789abcdef"}"#), notice: @escaping @Sendable () -> Void = {}) -> ShareLinkClient {
        ShareLinkClient(
            server: { URL(string: "https://links.example.test\($0)")! }, consent: { true },
            senderCheck: { @Sendable in check }, takedownNotice: notice, standingMemory: memory,
            post: { _, _, _, _ in (upload.0, Data(upload.1.utf8)) }
        )
    }

    private func preview() throws -> ShareLinkPreview {
        try ShareLinkPreviewBuilder.make(title: "T", show: nil, pageURL: nil, enclosureURL: nil, marginTexts: ["Hello."])
    }

    func testAShareTapWritesTheStandingItWasGiven() async throws {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        let week = Date().addingTimeInterval(7 * 86_400)
        let paused = await client(memory: memory, check: .standing(standing(until: week))).makeLink(packet: Data([1]), preview: try preview(), linksState: .on)
        XCTAssertEqual(paused, .useFile(.sharingPaused))
        XCTAssertEqual(memory.current(), .paused(week))
        let allowed = await client(memory: memory, check: .standing(standing(permit: "p"))).makeLink(packet: Data([1]), preview: try preview(), linksState: .on)
        guard case .link = allowed else { return XCTFail("\(allowed)") }
        XCTAssertEqual(memory.current(), .open)
    }

    func testAFaultLeavesTheMemoryAsItWas() async throws {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        let week = Date().addingTimeInterval(7 * 86_400)
        memory.record(standing(until: week))
        for fault in [ShareLinkSenderCheckOutcome.failed(.offline), .failed(.busy), .failed(.unavailable), .notChecked(.attestFailed)] {
            _ = await client(memory: memory, check: fault).makeLink(packet: Data([1]), preview: try preview(), linksState: .on)
            XCTAssertEqual(memory.current(), .paused(week), "\(fault)")
        }
    }

    func testAnUploadRefusedAsPausedRemembersAPauseWithNoDate() async throws {
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        let result = await client(memory: memory, check: .standing(standing(permit: "p")), upload: (403, #"{"error":"sharing_paused"}"#))
            .makeLink(packet: Data([1]), preview: try preview(), linksState: .on)
        XCTAssertEqual(result, .useFile(.sharingPaused))
        XCTAssertEqual(memory.current(), .paused(nil))
    }

    func testTheQuietCheckWritesTheMemoryAndPassesTheNoticeOnWithNoUpload() async {
        final class Flag: @unchecked Sendable { var noticed = false }
        let flag = Flag()
        let memory = ShareLinkStandingMemory(defaults: freshDefaults())
        memory.record(standing(ended: true))
        let refresher = ShareLinkClient(
            consent: { true }, senderCheck: { @Sendable in .standing(ShareLinkSenderStanding(permit: "p", sharingPausedUntil: nil, sharingEnded: false, hasTakedownNotice: true)) },
            takedownNotice: { flag.noticed = true }, standingMemory: memory,
            post: { _, _, _, _ in XCTFail("the quiet check uploads nothing"); return (500, Data()) }
        )
        let off = await refresher.refreshStanding(linksState: .off(.switchedOff))
        XCTAssertFalse(off)
        XCTAssertEqual(memory.current(), .ended, "nothing is asked with the switch off")
        let on = await refresher.refreshStanding(linksState: .on)
        XCTAssertTrue(on)
        XCTAssertEqual(memory.current(), .open, "an end cleared on the server comes back")
        XCTAssertTrue(flag.noticed)
    }

    // MARK: Which bar

    func testTheBarStatePrecedence() {
        let date = now.addingTimeInterval(86_400)
        let rows: [(ShareLinkLinkStanding, ShareLinkButtonAfterFallback, Bool, Bool, ShareLinkBarState)] = [
            (.ended, .enabled, false, false, .today),            // links not offered: the bar as it was
            (.ended, .hidden, true, false, .today),              // update needed wins
            (.ended, .enabled, true, true, .ended),
            (.paused(date), .enabled, true, true, .paused(date)), // a notice with a pause draws the pause row
            (.paused(nil), .disabled, true, false, .paused(nil)),
            (.open, .enabled, true, true, .links(notice: true)),
            (.open, .disabledUntilReopened, true, false, .links(notice: false)),
        ]
        for (standing, afterwards, offered, notice, expected) in rows {
            XCTAssertEqual(ShareLinkBarState.resolve(standing: standing, afterwards: afterwards, isLinkOffered: offered, noticePending: notice), expected,
                           "\(standing) \(afterwards) offered=\(offered) notice=\(notice)")
        }
        XCTAssertTrue(ShareLinkBarState.paused(nil).linksStopped)
        XCTAssertTrue(ShareLinkBarState.ended.linksStopped)
        XCTAssertFalse(ShareLinkBarState.links(notice: true).linksStopped)
        XCTAssertFalse(ShareLinkLinkStanding.paused(date).allowsLinks)
        XCTAssertFalse(ShareLinkLinkStanding.ended.allowsLinks)
        XCTAssertTrue(ShareLinkLinkStanding.open.allowsLinks)
    }

    /// A paused or ended sender's every Share route sends the file; nothing stops the file (#1728 Done when: "file
    /// sharing unaffected"). The app's link sender and every Share button read this one rule.
    func testAStoppedSenderNeverMakesALinkAndTheFileIsLeft() {
        let afterwards: [ShareLinkButtonAfterFallback] = [.enabled, .disabledUntilReopened, .disabled, .hidden]
        for standing in [ShareLinkLinkStanding.paused(now), .paused(nil), .ended] {
            for after in afterwards {
                for offered in [true, false] {
                    XCTAssertFalse(standing.makesLink(offered: offered, afterwards: after), "\(standing) \(after) \(offered)")
                }
            }
        }
        XCTAssertTrue(ShareLinkLinkStanding.open.makesLink(offered: true, afterwards: .enabled))
        XCTAssertFalse(ShareLinkLinkStanding.open.makesLink(offered: false, afterwards: .enabled))
        XCTAssertFalse(ShareLinkLinkStanding.open.makesLink(offered: true, afterwards: .disabled))
    }

    // MARK: Words

    private func date(_ text: String) -> Date { ShareLinkSenderCheck.parseDate(text)! }

    /// The words follow FormatStyle for each locale, not a hand-written string, with the time on the pause's last day.
    func testTheWordsInEachLocale() {
        let utc = TimeZone(identifier: "UTC")!
        let until = date("2026-12-09T15:40:00Z")
        let monday = date("2026-12-07T09:00:00Z")
        for id in ["en_US", "en_GB", "de_DE"] {
            let locale = Locale(identifier: id)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = utc
            calendar.locale = locale
            let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: utc)
            let short = until.formatted(style.weekday(.abbreviated).day().month(.abbreviated))
            let wide = until.formatted(style.weekday(.wide).day().month(.wide))
            let time = until.formatted(style.hour().minute())
            XCTAssertEqual(ShareLinkStandingWords.title(.paused(until), now: monday, locale: locale, timeZone: utc), "Links paused until \(short)", id)
            XCTAssertEqual(ShareLinkStandingWords.title(.paused(until), now: date("2026-12-09T08:00:00Z"), locale: locale, timeZone: utc), "Links paused until \(time)", "\(id) same day")
            XCTAssertEqual(ShareLinkStandingWords.accessibilityLabel(.paused(until), now: monday, locale: locale, timeZone: utc),
                           "Links paused until \(wide). Links you shared were reported.", id)
            XCTAssertEqual(ShareLinkStandingWords.shareLinkHint(.paused(until), now: monday, locale: locale, timeZone: utc), "Paused until \(wide)", id)
        }
        // The mockup's en_GB shape ("Tue 9 Dec"); 9 December 2026 is a Wednesday.
        let gb = ShareLinkStandingWords.title(.paused(until), now: monday, locale: Locale(identifier: "en_GB"), timeZone: utc)!
        XCTAssertTrue(gb.contains("Wed") && gb.contains("9") && gb.contains("Dec"), gb)
        XCTAssertEqual(ShareLinkStandingWords.tile(until, locale: Locale(identifier: "en_GB"), timeZone: utc).day, "9")
        XCTAssertEqual(ShareLinkStandingWords.tile(until, locale: Locale(identifier: "en_GB"), timeZone: utc).month, "DEC")
    }

    func testTheWordsAcrossTheNewYearAndWithNoDate() {
        let utc = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let january = date("2027-01-04T10:00:00Z")
        let title = ShareLinkStandingWords.title(.paused(january), now: date("2026-12-28T10:00:00Z"), locale: locale, timeZone: utc)!
        XCTAssertTrue(title.contains("Jan") && title.contains("4"), title)
        XCTAssertEqual(ShareLinkStandingWords.tile(january, locale: locale, timeZone: utc).month, "JAN")
        XCTAssertEqual(ShareLinkStandingWords.title(.paused(nil), now: now, locale: locale, timeZone: utc), "Links are paused")
        XCTAssertEqual(ShareLinkStandingWords.title(.ended, now: now), "Links are off on this iPhone")
        XCTAssertEqual(ShareLinkStandingWords.accessibilityLabel(.ended, now: now), "Links are off on this iPhone. Links you shared were reported.")
        XCTAssertEqual(ShareLinkStandingWords.shareLinkHint(.ended, now: now), "Off on this iPhone")
        XCTAssertNil(ShareLinkStandingWords.title(.open, now: now))
    }

    /// One reason for every category, as the takedown line: no category, no button, no dispute (owner, 2026-10-20).
    func testTheWordsNameNoCategory() {
        let all = [ShareLinkStandingWords.reason, ShareLinkStandingWords.ended, ShareLinkStandingWords.pausedNoDate].joined(separator: " ").lowercased()
        for word in ["abuse", "copyright", "harass", "hate", "intimate", "csam", "child", "defam", "appeal", "dispute"] {
            XCTAssertFalse(all.contains(word), word)
        }
    }
}
