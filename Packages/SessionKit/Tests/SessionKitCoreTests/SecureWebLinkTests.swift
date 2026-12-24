import Foundation
import XCTest
import SessionKit

private struct LeftHTTPS: SiteNotSecureReporting {
    let isSiteNotSecure = true
}

/// An http or subscription link another app shares, as the https address the app opens (#6533, #6756).
final class SecureWebLinkTests: XCTestCase {
    func testEachNeighbouringAddress() {
        // shared, https address, "Open in Safari" address
        let rows: [(String, String, String?)] = [
            ("http://a.example/p", "https://a.example/p", "http://a.example/p"),
            ("HTTP://A.example/p", "https://A.example/p", "HTTP://A.example/p"),
            ("http://a.example:80/p", "https://a.example/p", "http://a.example:80/p"),
            ("http://a.example:8080/p", "https://a.example:8080/p", "http://a.example:8080/p"),
            ("  http://a.example/p \n", "https://a.example/p", "http://a.example/p"),
            ("http://a.example/feeding-birds", "https://a.example/feeding-birds", "http://a.example/feeding-birds"),
            ("https://a.example/p", "https://a.example/p", nil),
            ("feed://a.example/f.rss", "https://a.example/f.rss", nil),
            ("feed:a.example/f.rss", "https://a.example/f.rss", nil),
            ("feed:http://a.example/f.rss", "https://a.example/f.rss", nil),
            ("feed://http://a.example/f.rss", "https://a.example/f.rss", nil),
            ("feed://https://a.example/f.rss", "https://a.example/f.rss", nil),
            ("itpc://a.example/f", "https://a.example/f", nil),
            ("pcast://a.example/f", "https://a.example/f", nil),
            ("podcast://a.example/f", "https://a.example/f", nil),
            ("podcasts://podcasts.apple.com/us/podcast/id1", "https://podcasts.apple.com/us/podcast/id1", nil),
            // Safari can't hand a feed or an audio file back as a page, and a password is written nowhere new.
            ("http://a.example/feed", "https://a.example/feed", nil),
            ("http://a.example/rss", "https://a.example/rss", nil),
            ("http://a.example/show.xml", "https://a.example/show.xml", nil),
            ("http://feeds.example.com/Show", "https://feeds.example.com/Show", nil),
            ("http://a.example/?feed=rss2", "https://a.example/?feed=rss2", nil),
            ("http://a.example/ep.mp3", "https://a.example/ep.mp3", nil),
            ("http://user:pass@a.example/p", "https://user:pass@a.example/p", nil),
        ]
        for (shared, secure, safari) in rows {
            let link = SecureWebLink(shared)
            XCTAssertEqual(link?.url.absoluteString, secure, shared)
            XCTAssertEqual(link?.safariAddress, safari, shared)
        }
    }

    func testOtherSchemesAndEmptyAreRefused() {
        for address in ["ftp://a.example/f", "javascript:alert(1)", "mailto:a@example.com", "", "   ", "feed:", "example.com"] {
            XCTAssertNil(SecureWebLink(address), address)
        }
    }

    func testAUnicodeHostIsMadeSecure() {
        let link = URL(string: "http://bücher.example/p").flatMap { SecureWebLink($0) }
        XCTAssertEqual(link?.url.scheme, "https")
    }

    func testPlainHTTPIsRememberedForADirectAudioLink() {
        XCTAssertEqual(SecureWebLink("http://a.example/ep.mp3")?.wasPlainHTTP, true)
        XCTAssertEqual(SecureWebLink("https://a.example/ep.mp3")?.wasPlainHTTP, false)
    }

    func testTheSamePageIgnoresSchemeWWWAndATrailingSlash() {
        XCTAssertTrue(SecureWebLink.isSamePage("http://a.example/p/", "https://www.a.example/p"))
        for other in ["http://a.example:8080/p", "http://a.example/p?x=1", "http://a.example/q", "http://b.example/p", "about:blank"] {
            XCTAssertFalse(SecureWebLink.isSamePage("http://a.example/p", other), other)
        }
    }

    func testOnlyATappedRowIsAnsweredByThePageSafariShares() {
        var opened = SafariOpenedShares()
        opened.opened(payloadID: "one", address: "http://a.example/p")
        opened.opened(payloadID: "two", address: "http://a.example/q")
        XCTAssertEqual(opened.answered(byPageAt: "http://a.example/other"), [])
        XCTAssertEqual(opened.answered(byPageAt: "https://a.example/p"), ["one"])
        XCTAssertEqual(opened.answered(byPageAt: "https://a.example/p"), [])
    }

    // MARK: A site that can't be opened over https

    func testACertificateOrTLSFailureFailsAtOnce() {
        for code in SecureWebLink.notSecureURLErrorCodes {
            let wrapped = NSError(domain: "x", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(code)])
            for error in [URLError(code) as Error, wrapped] {
                for network in [PendingHandoffNetworkState.online, .unknown, .offline] {
                    XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: error, network: network),
                                   .quarantined(reason: SecureWebLink.notSecureReason), "\(code)")
                }
            }
        }
    }

    func testAnHTTPSAddressThatRedirectsToHTTPIsNotSecure() {
        let bare = LeftHTTPS()
        let wrapped = LinkArticleFallbackError(extractorFailure: "moved", extractorError: bare)
        for error in [bare as Error, wrapped] {
            XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: error, network: .online),
                           .quarantined(reason: SecureWebLink.notSecureReason))
            XCTAssertEqual(PendingHandoffRetryPolicy.notSecureOffer(for: error, sharedAs: "http://a.example/p")?.url.absoluteString,
                           "http://a.example/p")
            XCTAssertNil(PendingHandoffRetryPolicy.notSecureOffer(for: error, sharedAs: "http://a.example/feed"))
        }
    }

    func testAConnectionFailureKeepsItsRules() {
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: URLError(.timedOut), network: .online), .waitingForNetwork)
        XCTAssertEqual(PendingHandoffRetryPolicy.outcome(for: URLError(.cannotConnectToHost), network: .offline), .waitingForNetwork)
    }

    func testTheSafariOffer() {
        func offer(_ code: URLError.Code, _ address: String) -> String? {
            PendingHandoffRetryPolicy.notSecureOffer(for: URLError(code), sharedAs: address)?.url.absoluteString
        }
        XCTAssertEqual(offer(.serverCertificateHasBadDate, "http://a.example/p"), "http://a.example/p")
        XCTAssertEqual(offer(.secureConnectionFailed, "https://a.example/p"), "https://a.example/p")
        XCTAssertEqual(offer(.timedOut, "http://a.example/p"), "http://a.example/p")
        XCTAssertNil(offer(.timedOut, "https://a.example/p"))
        XCTAssertNil(offer(.secureConnectionFailed, "http://a.example/feed"))
        XCTAssertNil(offer(.secureConnectionFailed, "feed://a.example/f"))
        XCTAssertNil(offer(.secureConnectionFailed, "http://a.example/ep.mp3"))
        XCTAssertNil(offer(.badServerResponse, "http://a.example/p"))
    }

    // MARK: An empty page

    func testAnEmptyPageIsKeptAndAFullDiskOutranksIt() {
        let log = ShareFailureLog()
        XCTAssertTrue(log.carriesOn(after: EmptySafariPage()))
        XCTAssertEqual(log.refusal as? EmptySafariPage, EmptySafariPage())
        log.carriesOn(after: ShareAttemptFailure(kind: .pdf, reason: .noSpace, fileName: nil))
        XCTAssertTrue(log.refusal is ShareAttemptFailure)
        for typeName in ["com.", "public."] {
            XCTAssertFalse(PageNothingToHear.shareCard.contains(typeName))
        }
    }
}
