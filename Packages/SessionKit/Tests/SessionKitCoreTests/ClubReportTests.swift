import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// A book club's Report sheet (#1799, Design on the issue, "Report sheet"): the request for one friend's post and for the
/// whole club on the reply box's report route, the answers, the post a Margin's row reports, and the sheet's banners. The
/// shapes are the server's (`research/B4/server/internal/api/club_reports.go`, `docs/design/club-mailbox.md` section 7).
final class ClubReportTests: XCTestCase {
    private let host = "spokenmargins.com"

    private func fields(_ request: ClubClient.Request) -> [String: String] {
        var result: [String: String] = [:]
        for pair in String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            result[parts[0].removingPercentEncoding!] = (parts.count > 1 ? parts[1] : "").removingPercentEncoding!
        }
        return result
    }

    // MARK: Requests

    func testAMarginReportNamesItsPostAndCarriesTheReadProof() throws {
        let invite = ClubInvite.random()
        let request = try ReplyBoxRequests.report(invite: invite, post: 4, category: .harassment, reason: " Rude ", host: host)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/v1/clubs/\(invite.id)/report")
        XCTAssertEqual(request.bearer, invite.credentials.readProof, "the server disables a post only with the read proof")
        XCTAssertEqual(request.contentType, "application/x-www-form-urlencoded")
        XCTAssertEqual(fields(request), ["category": "harassment", "post": "4", "reason": "Rude"])
        XCTAssertFalse(String(decoding: request.body!, as: UTF8.self).contains(invite.key.fragment), "K stays home")
        XCTAssertThrowsError(try ReplyBoxRequests.report(invite: invite, post: 0, category: .other, reason: nil, host: host)) {
            XCTAssertEqual($0 as? ReplyBoxRequests.Failure, .badPost)
        }
    }

    func testAClubReportNamesNoPostAndSendsNoBearer() throws {
        let invite = ClubInvite.random()
        let request = try ReplyBoxRequests.report(invite: invite, post: nil, category: .hatefulConduct, reason: "   ", host: host)
        XCTAssertEqual(request.path, "/api/v1/clubs/\(invite.id)/report")
        XCTAssertNil(request.bearer, "a whole-club report needs only the id, as a link report does")
        XCTAssertEqual(fields(request), ["category": "hateful_conduct"])
    }

    func testAbuseMaterialCarriesTheInviteLinkOnTheHostEitherWay() throws {
        let invite = ClubInvite.random()
        let link = "https://\(host)/c/\(invite.id)#\(invite.key.fragment)"
        let post = try ReplyBoxRequests.report(invite: invite, post: 2, category: .abuseMaterial, reason: nil, host: host)
        XCTAssertEqual(fields(post), ["category": "abuse_material", "post": "2", "link": link])
        XCTAssertEqual(post.bearer, invite.credentials.readProof)
        let club = try ReplyBoxRequests.report(invite: invite, post: nil, category: .abuseMaterial, reason: nil, host: host)
        XCTAssertEqual(fields(club), ["category": "abuse_material", "link": link])
        XCTAssertNil(club.bearer)
        for category in ReplyReportCategory.allCases where category != .abuseMaterial {
            let other = try ReplyBoxRequests.report(invite: invite, post: nil, category: category, reason: nil, host: host)
            XCTAssertNil(fields(other)["link"], "\(category) never carries the key")
        }
    }

    func testTheReasonSendsTheProofOnlyAfterAPostReport() {
        let invite = ClubInvite.random()
        let afterPost = ReplyBoxRequests.reportReason(invite: invite, reference: "R-1", reason: " Spam. ", sendsReadProof: true)
        XCTAssertEqual(afterPost.path, "/api/v1/clubs/\(invite.id)/report/reason")
        XCTAssertEqual(afterPost.bearer, invite.credentials.readProof)
        XCTAssertEqual(fields(afterPost), ["ref": "R-1", "reason": "Spam."])
        XCTAssertNil(ReplyBoxRequests.reportReason(invite: invite, reference: "R-1", reason: "x", sendsReadProof: false).bearer)
    }

    // MARK: Sends and answers

    func testClubReportAnswers() async {
        let invite = ClubInvite.random()
        func outcome(_ status: Int, _ body: String = "{}", offline: Bool = false) async -> ReplyBoxActions.ReportResult {
            let actions = ClubReportActions(send: { _, _ in
                if offline { throw URLError(.notConnectedToInternet) }
                return (status, Data(body.utf8))
            }, host: host)
            return await actions.report(invite, post: nil, category: .other, reason: nil)
        }
        let filed = await outcome(200, #"{"filed":true,"reasonOutstanding":false,"ref":"R-9"}"#)
        XCTAssertEqual(filed, .filed(reference: "R-9", reasonOutstanding: false, closeFailed: false))
        let owed = await outcome(200, #"{"filed":true,"reasonOutstanding":true,"ref":"R-9"}"#)
        XCTAssertEqual(owed, .filed(reference: "R-9", reasonOutstanding: true, closeFailed: false))
        let gone = await outcome(404)
        XCTAssertEqual(gone, .boxEnded)
        let takenDown = await outcome(410)
        XCTAssertEqual(takenDown, .boxEnded, "a club already taken down has nothing left to report")
        let limited = await outcome(429)
        XCTAssertEqual(limited, .failed)
        let offline = await outcome(200, offline: true)
        XCTAssertEqual(offline, .failed)
        XCTAssertEqual(ReplyBoxRequests.reportOutcome(status: 410, body: Data()), .failed, "a reply box's 410 stays a failure")
    }

    func testTheSendsGoOutAsBuilt() async {
        let invite = ClubInvite.random()
        let sent = Sent()
        let actions = ClubReportActions(send: { request, _ in sent.append(request); return (200, Data(#"{"ok":true}"#.utf8)) }, host: host)
        _ = await actions.report(invite, post: 7, category: .copyright, reason: nil)
        let reasonWent = await actions.sendReason(invite, post: nil, reference: "R-2", reason: "Mine.")
        XCTAssertTrue(reasonWent)
        XCTAssertEqual(sent.requests.map(\.path), ["/api/v1/clubs/\(invite.id)/report", "/api/v1/clubs/\(invite.id)/report/reason"])
        XCTAssertEqual(sent.requests.map(\.bearer), [invite.credentials.readProof, nil])
    }

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ClubClient.Request] = []
        var requests: [ClubClient.Request] { lock.withLock { list } }
        func append(_ request: ClubClient.Request) { lock.withLock { list.append(request) } }
    }

    // MARK: The post a Margin reports

    /// Post 5 only carried post 3's Margins again, so it names layer b without having made it. Reporting a Margin on b
    /// reports post 3, the packet that made b, and once 3 is reported nothing more is reported or hidden by 5.
    func testAMarginReportsThePostWhosePacketMadeItsLayer() {
        func post(_ seq: Int, digest: String, layer: String?, own: Bool = false) -> ClubRecord.Post {
            ClubRecord.Post(seq: seq, packageDigest: digest, layerId: layer, senderId: nil, senderLabel: nil, itemId: "i",
                            receivedAt: Date(timeIntervalSince1970: Double(seq)), isOwn: own)
        }
        func layer(_ id: String, digest: String) -> ImportedCommentaryLayer {
            ImportedCommentaryLayer(
                id: id, itemId: "i", packageDigest: digest, packageId: "package-\(id)",
                itemIdentity: SharedItemIdentity(itemType: .text, title: "Chapter one"),
                displayLabel: "Ana", importedAt: Date(timeIntervalSince1970: 0), sourceResolutionStatus: .resolved, isEnabled: true)
        }
        let a = layer("a", digest: "d2"), b = layer("b", digest: "d3"), stranger = layer("zzz", digest: "d9")
        var record = ClubRecord(invite: .random(), name: "Thursday Readers", creatorLabel: nil, role: .joined,
                                joinedAt: Date(timeIntervalSince1970: 0),
                                posts: [post(1, digest: "d1", layer: nil, own: true), post(2, digest: "d2", layer: "a"),
                                        post(3, digest: "d3", layer: "b"), post(5, digest: "d5", layer: "b")])
        XCTAssertEqual(ClubReportActions.post(carrying: a, in: record), 2)
        XCTAssertEqual(ClubReportActions.post(carrying: b, in: record), 3)
        XCTAssertNil(ClubReportActions.post(carrying: stranger, in: record))
        XCTAssertFalse(record.hidesReported(b))
        record.reportedPostNumbers = [3]
        XCTAssertNil(ClubReportActions.post(carrying: b, in: record), "post 5 made no layer, so it is never the one reported")
        XCTAssertTrue(record.hidesReported(b))
        XCTAssertFalse(record.hidesReported(a))
        record.reportedPostNumbers = [5]
        XCTAssertFalse(record.hidesReported(b), "a repeat post's report hides nobody's Margins")
    }

    // MARK: Sheet

    func testTheClubSheetHasNoToggleAndSaysReported() {
        XCTAssertTrue(ReplyReportForm().alsoStop, "a reply box keeps its toggle on by default")
        var margin = ReplyReportForm(purpose: .clubMargin)
        XCTAssertFalse(margin.alsoStop)
        margin.category = .harassment
        _ = margin.beginSending()
        XCTAssertEqual(margin.finishReport(.filed(reference: " R-3 ", reasonOutstanding: false, closeFailed: false)),
                       .init(banner: "Reported. Reference R-3.", hidesAnswer: true))

        var club = ReplyReportForm(purpose: .club)
        club.category = .other
        _ = club.beginSending()
        XCTAssertEqual(club.finishReport(.filed(reference: nil, reasonOutstanding: false, closeFailed: false))?.banner, "Reported.")
        _ = club.beginSending()
        XCTAssertEqual(club.finishReport(.boxEnded)?.banner, "This club has already ended.")

        var ended = ReplyReportForm(purpose: .clubMargin)
        ended.category = .other
        _ = ended.beginSending()
        XCTAssertEqual(ended.finishReport(.boxEnded)?.banner, ReplyReportForm.clubMarginEnded)

        var owed = ReplyReportForm(purpose: .club)
        owed.category = .other
        _ = owed.beginSending()
        XCTAssertNil(owed.finishReport(.filed(reference: "R-4", reasonOutstanding: true, closeFailed: false)))
        XCTAssertEqual(owed.cancelled()?.banner, "Reported. Reference R-4.")
        owed.reason = "Spam"
        _ = owed.beginSending()
        XCTAssertEqual(owed.finishReason(succeeded: true, reference: "R-4", closeFailed: false)?.banner, "Reported. Reference R-4.")

        var reply = ReplyReportForm()
        reply.category = .other
        _ = reply.beginSending()
        XCTAssertEqual(reply.finishReport(.filed(reference: "R-5", reasonOutstanding: false, closeFailed: false))?.banner,
                       "Report sent. Reference R-5.", "a reply box's words are unchanged")

        XCTAssertEqual(ClubWords.reportMarginTitle, "Report this Margin")
        XCTAssertEqual(ClubWords.reportClubTitle, "Report this club")
        XCTAssertEqual(ClubWords.reportMarginFootnote, "This Margin is removed for everyone in the club at once.")
        XCTAssertEqual(ClubWords.reportClubFootnote, "Reporting ends this club for everyone in it.")
    }

    // MARK: Hiding what was reported

    /// Audit of #5790 on b8d4804: a club Margin's report only marked the post in the club's record, which only the club
    /// screen reads, so the Margin kept playing in the book and came back after Leave. Every app report that closes with
    /// `hidesAnswer` must hide the reported layer's Margins through the Hide-this-Margin store
    /// (`Gate1AppModel.hideMargins(ofReportedLayer:)`); a file that reads `hidesAnswer` and never calls it is the bug.
    /// The app-hosted `ReplyBoxCoordinatorTests` drives the club path on a real model; this is the host check.
    func testEveryAppReportThatHidesItsAnswerHidesTheLayerEverywhere() throws {
        let directory = try TestInputs.directory(.appSources)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        var readers: [String] = []
        var missing: [String] = []
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains(".hidesAnswer") else { continue }
            readers.append(file.lastPathComponent)
            let hides = text.contains("hideMargins(ofReportedLayer:") || text.contains(".finishMarginReport(")
            if !hides { missing.append(file.lastPathComponent) }
        }
        XCTAssertTrue(readers.contains("ClubReportSheet.swift"), "the club report sheet moved: point this check at it")
        XCTAssertEqual(missing, [], "these report sheets read hidesAnswer but never hide the reported Margins everywhere")
        let club = try String(contentsOf: directory.appendingPathComponent("ClubCoordinator.swift"), encoding: .utf8)
        XCTAssertTrue(club.contains("hideMargins(ofReportedLayer:"), "a club Margin's report hides its layer's Margins")
    }
}
