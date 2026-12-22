import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// A sender withdraws a share link (#6274): the secret and its hash, the request and its answers, the secrets' file,
/// the sheet's rows, and the friend's words.
final class ShareLinkWithdrawalTests: XCTestCase {
    private struct Vector: Decodable {
        let secretHex: String
        let hashHex: String
        let otherSecretHex: String
    }

    private func vector() throws -> Vector {
        try JSONDecoder().decode(Vector.self, from: TestInputs.data(.research, "B4/contracts/fixtures/share-link-manage-secret.json"))
    }

    private let id = "5e2d0c4b7a8f41e39c6b2d18f0a7e4c1"
    private let otherID = "0123456789abcdef0123456789abcdef"
    private let day: TimeInterval = 24 * 60 * 60

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private let locale = Locale(identifier: "en_US")

    /// Newer ICU puts a narrow no-break space before AM/PM; the words are the same.
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        var answer: (Int, Data)?
        var requests: [URLRequest] { lock.withLock { _requests } }

        func transport() -> ShareLinkWithdrawClient.Transport {
            { [self] request in
                lock.withLock { _requests.append(request) }
                guard let answer else { throw URLError(.notConnectedToInternet) }
                return (answer.0, answer.1)
            }
        }
    }

    // MARK: The secret

    func testTheSecretAndHashMatchTheSharedVector() throws {
        let v = try vector()
        let secret = try XCTUnwrap(ShareLinkManageSecret(hex: v.secretHex))
        XCTAssertEqual(secret.hash, v.hashHex)
        XCTAssertNotEqual(ShareLinkManageSecret(hex: v.otherSecretHex)?.hash, v.hashHex)
        for bad in ["", String(v.secretHex.dropLast()), v.secretHex + "0", v.secretHex.uppercased(), "z" + v.secretHex.dropFirst()] {
            XCTAssertNil(ShareLinkManageSecret(hex: bad), bad)
        }
    }

    func testARandomSecretIsFreshAndNeverPrinted() throws {
        let a = ShareLinkManageSecret.random(), b = ShareLinkManageSecret.random()
        XCTAssertNotEqual(a.secret, b.secret)
        XCTAssertEqual(a.secret.count, 64)
        XCTAssertEqual(ShareLinkManageSecret(hex: a.secret), a)
        XCTAssertFalse("\(a)".contains(a.secret))
        XCTAssertFalse(String(reflecting: a).contains(a.secret))
    }

    // MARK: The request and its answers

    func testTheRequestCarriesTheSecretAsABearerToTheWithdrawRoute() async throws {
        let v = try vector()
        let recorder = Recorder()
        recorder.answer = (200, Data(#"{"withdrawn":true}"#.utf8))
        let client = ShareLinkWithdrawClient(host: "h.example", transport: recorder.transport())
        let outcome = await client.withdraw(id: id, secret: try XCTUnwrap(ShareLinkManageSecret(hex: v.secretHex)))
        XCTAssertEqual(outcome, .withdrawn)
        let request = try XCTUnwrap(recorder.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://h.example/api/v1/links/\(id)/withdraw")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(v.secretHex)")
        XCTAssertNil(request.httpBody)
        XCTAssertFalse(request.url!.absoluteString.contains(v.secretHex), "the secret never goes in the address")
    }

    func testOnlyTheServersOwnWithdrawnSaysItNoLongerOpens() async {
        let table: [(Int, String, ShareLinkWithdrawal.Outcome)] = [
            (200, #"{"withdrawn":true}"#, .withdrawn),
            (200, #"{"withdrawn":false}"#, .couldNotConnect),
            (200, "<html>Sign in to Wi-Fi</html>", .couldNotConnect),
            (200, "", .couldNotConnect),
            (404, #"{"error":"not_found"}"#, .cantWithdraw),
            (404, "404 page not found\n", .noRoute),
            (405, "Method Not Allowed", .noRoute),
            (429, #"{"error":"rate_limited"}"#, .tooManyTries),
            (500, #"{"error":"internal"}"#, .couldNotConnect),
            (503, #"{"error":"disabled"}"#, .switchedOff),
            (502, "Bad Gateway", .couldNotConnect),
            (410, #"{"error":"withdrawn"}"#, .couldNotConnect),
        ]
        for (status, body, expected) in table {
            XCTAssertEqual(ShareLinkWithdrawal.outcome(status: status, body: Data(body.utf8)), expected, "\(status) \(body)")
        }
        let recorder = Recorder()
        let client = ShareLinkWithdrawClient(host: "h.example", transport: recorder.transport())
        let offline = await client.withdraw(id: id, secret: .random())
        XCTAssertEqual(offline, .couldNotConnect, "no answer is never done")
        let badID = await client.withdraw(id: "../x", secret: .random())
        XCTAssertEqual(badID, .cantWithdraw)
        XCTAssertEqual(recorder.requests.count, 1, "a bad id never leaves the phone")
    }

    func testTheClientDefaultsToTheProductServerHost() {
        let client = ShareLinkWithdrawClient(transport: { _ in (200, Data()) })
        XCTAssertEqual(client.url(id: id).host, ProductServer.host)
    }

    // MARK: The upload

    func testTheHashRidesTheUploadOnlyWhenASecretIsGiven() async throws {
        let v = try vector()
        let secret = try XCTUnwrap(ShareLinkManageSecret(hex: v.secretHex))
        final class Sent: @unchecked Sendable { var headers: [[String: String]] = []; var oldServer = false }
        let sent = Sent()
        let linkID = id
        let client = ShareLinkClient(server: { URL(string: "https://links.example.test\($0)")! }, consent: { true }) {
            (_: URL, _: String, headers: [String: String], _: Data) in
            sent.headers.append(headers)
            // A server with #6274 says `withdrawable` only when it stored the hash; one from before never does.
            let says = !sent.oldServer && headers[ShareLinkManageSecret.header] != nil ? #","withdrawable":true"# : ""
            return (201, Data(#"{"id":"\#(linkID)","path":"/l/\#(linkID)","expiresAt":"2027-01-21T12:00:00Z"\#(says)}"#.utf8))
        }
        let preview = try ShareLinkPreviewBuilder.make(title: "Harbour", show: nil, pageURL: nil, enclosureURL: nil, marginTexts: ["Listen."])
        let with = await client.makeLink(packet: Data("p".utf8), preview: preview, linksState: .on, replyBox: nil, manageSecret: secret)
        let without = await client.makeLink(packet: Data("p".utf8), preview: preview, linksState: .on, replyBox: nil)
        sent.oldServer = true
        let onOldServer = await client.makeLink(packet: Data("p".utf8), preview: preview, linksState: .on, replyBox: nil, manageSecret: secret)
        XCTAssertNil(onOldServer.manageSecret, "a server that didn't say withdrawable stored no hash: no secret, so no Withdraw button")
        if case .link = onOldServer.result {} else { XCTFail("the link is still made on an older server") }
        XCTAssertEqual(sent.headers.count, 3)
        XCTAssertEqual(sent.headers.first, [ShareLinkManageSecret.header: v.hashHex])
        XCTAssertEqual(sent.headers[1], [:], "no secret, no header: the request is today's")
        XCTAssertEqual(with.manageSecret, secret)
        XCTAssertNil(without.manageSecret)
        XCTAssertFalse(sent.headers.description.contains(v.secretHex), "the secret itself never rides the upload")
        if case .link(let url, _) = with.result {
            XCTAssertFalse(url.absoluteString.contains(v.secretHex), "the secret is never in the link")
            XCTAssertFalse(url.absoluteString.contains(v.hashHex))
        } else {
            XCTFail("no link: \(with.result)")
        }
    }

    // MARK: The secrets' file

    func testTheSecretsFileRoundTripsBesideTheRecordsAndDropsJunk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let records = SentShareLinkFile(url: dir.appendingPathComponent("sent-share-links.json"))
        let file = SentShareLinkSecretFile(besideRecords: records)
        XCTAssertEqual(file.url.lastPathComponent, "sent-share-link-secrets.json")
        XCTAssertEqual(file.url.deletingLastPathComponent(), records.url.deletingLastPathComponent())
        XCTAssertEqual(file.load(), [:], "no file reads as none")
        let secret = ShareLinkManageSecret.random()
        try file.save([id: secret])
        XCTAssertEqual(file.load(), [id: secret])
        try Data(#"{"\#(id)":"\#(secret.secret)","nope":"\#(secret.secret)","\#(otherID)":"short"}"#.utf8).write(to: file.url)
        XCTAssertEqual(file.load(), [id: secret])
        try Data("not json".utf8).write(to: file.url)
        XCTAssertEqual(file.load(), [:])
    }

    /// The records file the previous build writes has no secrets, and still loads; the secrets live in their own file, so
    /// the previous build rewriting the records drops nothing.
    func testAnOlderRecordsFileStillLoadsAndItsLinksCantBeWithdrawn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let records = SentShareLinkFile(url: dir.appendingPathComponent("sent-share-links.json"))
        let now = date(2026, 12, 22)
        let old = #"[{"createdAt":\#(now.timeIntervalSince1970 - 3600),"expiresAt":\#(now.timeIntervalSince1970 + 29 * day),"id":"\#(id)","itemID":"item","opened":false,"token":"\#(String(repeating: "ab", count: 32))"}]"#
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: records.url)
        XCTAssertEqual(records.load(now: now).map(\.id), [id])
        XCTAssertEqual(SentShareLinkSecretFile(besideRecords: records).load(), [:])
        let rows = SentLinksSheetRow.rows(records: records.load(now: now), itemID: "item", withdrawable: [], steps: [:],
                                          receiptsOn: true, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(rows.map(\.offersWithdraw), [false])
        XCTAssertEqual(rows.first?.detail, "ends Jan 20", "no Withdraw and no words about withdrawing")
    }

    // MARK: The sheet's rows

    private func record(_ id: String, sent: Date, ends: Date, opened: Bool = false, item: String = "item") -> SentShareLink {
        SentShareLink(id: id, token: String(repeating: "ab", count: 32), itemID: item, createdAt: sent, expiresAt: ends, opened: opened)
    }

    func testRowsAreTheItemsLiveLinksNewestFirstNamedByDayAndTime() {
        let now = date(2026, 12, 22, 21, 30)
        let records = [
            record(otherID, sent: date(2026, 12, 21, 8, 50), ends: date(2027, 1, 20, 8, 50)),
            record(id, sent: date(2026, 12, 21, 21, 14), ends: date(2027, 1, 20, 21, 14), opened: true),
            record("cccccccccccccccccccccccccccccccc", sent: date(2026, 12, 2, 18, 5), ends: date(2027, 1, 1, 18, 5)),
            record("dddddddddddddddddddddddddddddddd", sent: date(2026, 11, 1), ends: date(2026, 12, 1)), // expired
            record("eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", sent: now, ends: date(2027, 1, 21), item: "other"),
        ]
        let rows = SentLinksSheetRow.rows(records: records, itemID: "item", withdrawable: [id, otherID], steps: [:],
                                          receiptsOn: true, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(rows.map(\.id), [id, otherID, "cccccccccccccccccccccccccccccccc"])
        XCTAssertEqual(rows.map { plain($0.headline)! }, ["Yesterday, 9:14 PM", "Yesterday, 8:50 AM", "Dec 2, 6:05 PM"])
        XCTAssertEqual(rows.map(\.detail), ["Opened · ends Jan 20", "ends Jan 20", "ends Jan 1"])
        XCTAssertEqual(rows.map(\.showsOpenedIcon), [true, false, false])
        XCTAssertEqual(rows.map(\.offersWithdraw), [true, true, false])
        XCTAssertEqual(plain(rows.first?.withdrawAccessibilityLabel), "Withdraw the link sent yesterday at 9:14 PM")
        let receiptsOff = SentLinksSheetRow.rows(records: records, itemID: "item", withdrawable: [id], steps: [:],
                                                 receiptsOn: false, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(receiptsOff.first?.detail, "ends Jan 20", "Opened only while the switch is on")
        XCTAssertEqual(SentLinksSheetRow.rows(records: [record(id, sent: now, ends: date(2027, 1, 21))], itemID: "item",
                                              withdrawable: [id], steps: [:], receiptsOn: true, now: now, calendar: calendar,
                                              locale: locale).first.flatMap { plain($0.headline) }, "Today, 9:30 PM")
    }

    func testEachStepSaysWhatHappenedAndOnlyWithdrawnSaysItNoLongerOpens() {
        let now = date(2026, 12, 22, 21, 30)
        let rec = record(id, sent: date(2026, 12, 21, 21, 14), ends: date(2027, 1, 20, 21, 14), opened: true)
        XCTAssertTrue(SentLinksSheetRow.confirmMessage.contains("deleted from the server for good"), "said before the tap")
        func row(_ step: SentLinksSheetRow.Step) -> SentLinksSheetRow {
            SentLinksSheetRow.make(record: rec, canWithdraw: true, step: step, receiptsOn: true, now: now, calendar: calendar, locale: locale)
        }
        let table: [(SentLinksSheetRow.Step, String, SentLinksSheetRow.Tone, Bool, Bool)] = [
            (.ready, "Opened · ends Jan 20", .plain, true, false),
            (.working, "Opened · ends Jan 20", .plain, true, true),
            (.done(.withdrawn), "Withdrawn · no longer opens", .withdrawn, false, false),
            (.done(.couldNotConnect), "Couldn't connect. Try again.", .warning, true, false),
            (.done(.tooManyTries), "Too many tries. Try again in an hour.", .warning, true, false),
            (.done(.switchedOff), "Links are switched off for now. Try again later.", .warning, true, false),
            (.done(.cantWithdraw), "Can't be withdrawn · ends Jan 20", .plain, false, false),
            (.done(.noRoute), "Couldn't connect. Try again.", .warning, true, false),
        ]
        for (step, detail, tone, offers, working) in table {
            let r = row(step)
            XCTAssertEqual(r.detail, detail, "\(step)")
            XCTAssertEqual(r.tone, tone, "\(step)")
            XCTAssertEqual(r.offersWithdraw, offers, "\(step)")
            XCTAssertEqual(r.isWorking, working, "\(step)")
            XCTAssertEqual(plain(r.headline), "Yesterday, 9:14 PM", "the headline never changes: \(step)")
            if step != .done(.withdrawn) { XCTAssertFalse(r.detail.contains("no longer opens"), "\(step)") }
        }
    }

    // MARK: The friend's side

    func testAWithdrawn410ReadsAsWithdrawnAndEveryOther410AsExpired() async throws {
        let key = ShareLinkSealing.Key.random()
        let link = try XCTUnwrap(ShareLinkURL(url: ShareLinkSealing.linkURL(base: URL(string: "https://\(ShareLinkURL.shareHosts[0])/l/\(id)")!, key: key)!))
        let table: [(Int, String, ShareLinkPacketDownloader.Failure)] = [
            (410, #"{"error":"withdrawn"}"#, .withdrawn),
            (410, #"{"error":"expired_or_removed"}"#, .expired),
            (410, "", .expired),
            (404, #"{"error":"withdrawn"}"#, .expired),
        ]
        for (status, body, expected) in table {
            let downloader = ShareLinkPacketDownloader { _, _ in (status, Data(body.utf8)) }
            do {
                _ = try await downloader.download(link, into: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
                XCTFail("opened: \(status) \(body)")
            } catch let failure as ShareLinkPacketDownloader.Failure {
                XCTAssertEqual(failure, expected, "\(status) \(body)")
            }
        }
        let content = PacketOpenFailureSheetContent(.withdrawn, linkID: id)
        XCTAssertEqual(content.headline, "Your friend withdrew this link.")
        XCTAssertEqual(content.line, "It no longer opens. If you'd still like it, ask them to send it again.")
        XCTAssertFalse(content.isRetryable, "OK only, no Try Again")
        XCTAssertFalse(content.offersReport)
    }
}

#if canImport(Combine)
/// The sender's status object: a withdrawal forgets the record and secret only on the server's own "withdrawn".
@MainActor
final class SentLinkStatusWithdrawTests: XCTestCase {
    private let id = "5e2d0c4b7a8f41e39c6b2d18f0a7e4c1"
    private let otherID = "0123456789abcdef0123456789abcdef"

    private final class Answer: @unchecked Sendable { var next: (Int, Data)? }

    private func status(_ answer: Answer, dir: URL) -> (SentLinkStatus, SentShareLinkFile) {
        let file = SentShareLinkFile(url: dir.appendingPathComponent("sent-share-links.json"))
        let opened = ShareLinkOpenedClient(host: "h.example", transport: { _ in (404, Data()) })
        let withdraw = ShareLinkWithdrawClient(host: "h.example", transport: { _ in
            guard let next = answer.next else { throw URLError(.notConnectedToInternet) }
            return next
        })
        return (SentLinkStatus(file: file, client: opened, withdrawClient: withdraw), file)
    }

    private func record(_ id: String) -> SentShareLink {
        SentShareLink(id: id, token: String(repeating: "ab", count: 32), itemID: "item", createdAt: Date(), expiresAt: Date().addingTimeInterval(86_400))
    }

    func testAFailureKeepsTheLinkAndOnlyWithdrawnForgetsIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let answer = Answer()
        let (status, file) = status(answer, dir: dir)
        await status.load()
        status.add(record(id), secret: .random())
        status.add(record(otherID), secret: .random())
        XCTAssertEqual(status.withdrawableIDs, [id, otherID])

        let offline = await status.withdraw(id)
        XCTAssertEqual(offline, .couldNotConnect)
        XCTAssertEqual(status.withdrawSteps[id], .done(.couldNotConnect))
        XCTAssertTrue(status.records.contains { $0.id == id }, "offline never ends it")

        answer.next = (429, Data())
        let busy = await status.withdraw(id)
        XCTAssertEqual(busy, .tooManyTries)
        XCTAssertTrue(status.withdrawableIDs.contains(id))

        answer.next = (200, Data(#"{"withdrawn":true}"#.utf8))
        let done = await status.withdraw(id)
        XCTAssertEqual(done, .withdrawn)
        XCTAssertFalse(status.records.contains { $0.id == id })
        XCTAssertFalse(status.withdrawableIDs.contains(id))
        XCTAssertTrue(status.records.contains { $0.id == otherID }, "withdrawing one never touches another")
        XCTAssertTrue(status.withdrawableIDs.contains(otherID))
        await status.waitForSaves()
        XCTAssertEqual(file.load(now: Date()).map(\.id), [otherID])
        XCTAssertEqual(Set(SentShareLinkSecretFile(besideRecords: file).load().keys), [otherID])
        let again = await status.withdraw(id)
        XCTAssertNil(again, "nothing left to withdraw")
    }

    func testTheServersNotFoundForgetsTheSecretButKeepsTheLiveLink() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let answer = Answer()
        let (status, file) = status(answer, dir: dir)
        status.add(record(id), secret: .random())
        status.add(record(otherID), secret: .random())
        answer.next = (404, Data("404 page not found\n".utf8))
        let noRoute = await status.withdraw(otherID)
        XCTAssertEqual(noRoute, .noRoute)
        XCTAssertTrue(status.withdrawableIDs.contains(otherID), "a server without the route keeps the secret for later")
        answer.next = (404, Data(#"{"error":"not_found"}"#.utf8))
        let cant = await status.withdraw(id)
        XCTAssertEqual(cant, .cantWithdraw)
        XCTAssertTrue(status.records.contains { $0.id == id }, "the link still opens, so its line stays")
        XCTAssertFalse(status.withdrawableIDs.contains(id))
        await status.waitForSaves()
        XCTAssertEqual(Set(file.load(now: Date()).map(\.id)), [id, otherID])
        // A relaunch reads the same.
        let (relaunched, _) = self.status(answer, dir: dir)
        await relaunched.load()
        XCTAssertEqual(relaunched.withdrawableIDs, [otherID])
    }
}
#endif
