import Foundation
import XCTest
@testable import SessionKit
import SessionKitTestInputs

/// #3548: the export decides by the shape of a value, not only by a hand-kept list of keys, so a new key that
/// carries an item id, a title or a path can't leak it by being new.
final class DiagnosticsExportPrivacyTests: XCTestCase {
    private static let salt = Data("privacy-salt".utf8)

    private func fixed(playbackEvents: String? = "{\"events\":[]}", developerRecording: String? = nil) -> DiagnosticsExport.Fixed {
        DiagnosticsExport.Fixed(
            developerBuild: "0.1 (36) abc1234",
            developerRecording: developerRecording,
            playbackEvents: playbackEvents,
            exportedAt: Date(timeIntervalSince1970: 1_791_000_000),
            playbackStatus: "playing",
            sessionPhase: "item_playback",
            targetType: nil,
            pendingAIJobs: 0
        )
    }

    // MARK: Salt

    func testTokensDifferBetweenExportsAndMatchInsideOne() {
        let live = ["lastImport": "item-browser-my-secret-plans-https-example-com", "podcastDownload:Secret Title": "queued"]
        let first = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed(), salt: Data("one".utf8))
        let again = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed(), salt: Data("one".utf8))
        let other = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed(), salt: Data("two".utf8))
        XCTAssertEqual(first, again, "one salt, one export")
        XCTAssertNotEqual(first["lastImport"], other["lastImport"])
        XCTAssertNotEqual(first.keys.sorted(), other.keys.sorted(), "keys carry tokens too")
        XCTAssertNotEqual(
            first["lastImport"], DiagnosticsExport.token(live["lastImport"]!),
            "an unsalted hash of a guessed id must not match"
        )
    }

    func testEveryExportMakesItsOwnSalt() {
        XCTAssertNotEqual(DiagnosticsExport.newSalt(), DiagnosticsExport.newSalt())
        let live = ["lastImport": "item-browser-my-secret-plans"]
        let a = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed())
        let b = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed())
        XCTAssertNotEqual(a["lastImport"], b["lastImport"])
    }

    // MARK: Item ids under keys nobody listed

    private static let secretFragments = ["secret", "plans", "taxes", "diary", "zanzibar"]

    /// Every way an item id or session id reaches a value: alone, inside a longer line, and after `=`.
    private static let idValues = [
        "item-browser-my-secret-plans-https-example-com-a",
        "item-obsidian-1791000000-3-dear-diary-taxes",
        "session-item-browser-my-secret-plans-https-example-com-a-8F1C2D3E-0000-4000-8000-000000000000",
        "session-item-browser-zanzibar-diaries-gate1-001",
        "sessionId=session-item-browser-my-secret-plans-x-gate1-002 itemId=item-browser-my-secret-plans-x",
        "failed: item-browser-dear-diary-taxes, retrying",
        "ITEM-BROWSER-MY-SECRET-PLANS",
        "item-browser-caf\u{E9}-secret-plans-na\u{EF}vet\u{E9}-\u{65E5}\u{672C}\u{8A9E}-x",
        "line one\nitem-browser-secret-plans",
    ]

    func testAnItemIdUnderAnyKeyLeavesAsAToken() throws {
        let keys = ["sessionId", "restoredSession", "sharedLinkVoiceover", "followedPublisherAudio", "brandNewKey", "a.b", "x_y"]
        for key in keys {
            for value in Self.idValues {
                let entries = DiagnosticsExport.entries(live: [key: value], stored: [:], fixed: fixed(), salt: Self.salt)
                let text = try DiagnosticsExport.jsonText(entries).lowercased()
                for fragment in Self.secretFragments {
                    XCTAssertFalse(text.contains(fragment), "\(fragment) of \(value.prefix(40)) is under \(key)")
                }
                XCTAssertFalse(text.contains("item-"), "an item id survives under \(key): \(value.prefix(40))")
            }
        }
    }

    func testAnItemIdInAStoredEntryLeavesAsAToken() throws {
        let entries = DiagnosticsExport.entries(
            live: [:], stored: ["marginCapture-x": "reasons=none item=item-browser-my-secret-plans"], fixed: fixed(), salt: Self.salt
        )
        XCTAssertFalse(try DiagnosticsExport.jsonText(entries).contains("secret"))
    }

    func testTheSameIdGivesTheSameTokenInTwoValuesAndTheTokenIsNotScrubbedAgain() {
        let id = "item-browser-my-secret-plans"
        let once = DiagnosticsExport.redactedValue("a \(id) b", salt: Self.salt)
        XCTAssertEqual(once, "a <id:\(DiagnosticsExport.token(id, salt: Self.salt))> b")
        XCTAssertEqual(DiagnosticsExport.redactedValue(once, salt: Self.salt), once, "a second pass changes nothing")
    }

    func testAnIdBeforeAFullStopKeepsItsTokenAndTheStop() {
        let id = "item-browser-my-secret-plans"
        let token = DiagnosticsExport.token(id, salt: Self.salt)
        XCTAssertEqual(DiagnosticsExport.redactedValue("saved \(id).", salt: Self.salt), "saved <id:\(token)>.")
    }

    func testAKeyWithAnIdInItsPrefixOrNoColonIsScrubbedToo() throws {
        let entries = DiagnosticsExport.entries(
            live: ["foo-item-browser-my-secret-plans": "x"], stored: ["item-browser-my-secret-plans": "y"], fixed: fixed(), salt: Self.salt
        )
        XCTAssertFalse(try DiagnosticsExport.jsonText(entries).contains("secret"))
    }

    /// Neighbouring inputs: nothing that only looks like an id is damaged.
    func testWordsThatMerelyContainItemAreLeftAlone() {
        for text in ["item:abc", "items-2", "an item", "problem-item", "pending: 3 items", "", "item-", "digitem-x"] {
            XCTAssertEqual(DiagnosticsExport.redactedValue(text, salt: Self.salt), text, text)
        }
    }

    // MARK: Event logs

    func testRawIdsInTheEventLogsBecomeTokensAndTheLogStaysValidJSON() throws {
        let log = """
        {"events":[
          {"kind":"playback.markComplete.hidden","fields":{"item":"item-browser-my-secret-plans"}},
          {"kind":"position.backward","fields":{"sessionId":"session-item-browser-my-secret-plans-gate1-001","itemId":"item-browser-my-secret-plans","durationMs":1234}}
        ]}
        """
        let entries = DiagnosticsExport.entries(live: [:], stored: [:], fixed: fixed(playbackEvents: log, developerRecording: log), salt: Self.salt)
        for key in ["playbackEvents", "developerRecording"] {
            let text = try XCTUnwrap(entries[key])
            XCTAssertFalse(text.contains("secret"), key)
            let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            let events = try XCTUnwrap(parsed?["events"] as? [[String: Any]])
            XCTAssertEqual(events.count, 2)
            let fields = try XCTUnwrap(events[1]["fields"] as? [String: Any])
            XCTAssertEqual(fields["durationMs"] as? Int, 1234, "numbers are untouched")
            XCTAssertEqual(
                fields["itemId"] as? String,
                "<id:\(DiagnosticsExport.token("item-browser-my-secret-plans", salt: Self.salt))>"
            )
        }
    }

    func testRecordTimeTokensAreSaltedPerExportAndNumbersAndOtherWordsAreNot() throws {
        let unsalted = "0123456789abcdef" // 16 hex, as the recorder writes
        let toast = "0123456789ab" // 12 hex, as a toast's text token
        let log = "{\"events\":[{\"item\":\"\(unsalted)\",\"textToken\":\"\(toast)\",\"bytes\":123456789012345,\"n\":\"123456789012\",\"w\":\"abcdefabcdef0\"}]}"
        let one = DiagnosticsExport.entries(live: [:], stored: [:], fixed: fixed(playbackEvents: log), salt: Data("one".utf8))
        let two = DiagnosticsExport.entries(live: [:], stored: [:], fixed: fixed(playbackEvents: log), salt: Data("two".utf8))
        let a = try XCTUnwrap(one["playbackEvents"]), b = try XCTUnwrap(two["playbackEvents"])
        XCTAssertFalse(a.contains(unsalted))
        XCTAssertFalse(a.contains("\"\(toast)\""))
        XCTAssertNotEqual(a, b, "tokens differ between exports")
        XCTAssertTrue(a.contains("123456789012345") && a.contains("\"123456789012\""), "an all-digit run is a number")
        XCTAssertTrue(a.contains("abcdefabcdef0"), "a 13-digit run is not a token")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(a.utf8)))
    }

    func testTheResponsivenessLineStillReadsTheOriginalEvents() {
        let log = "{\"events\":[{\"kind\":\"main.hang\",\"fields\":{\"durationMs\":\"900\",\"screen\":\"playback\"}}]}"
        let entries = DiagnosticsExport.entries(live: [:], stored: [:], fixed: fixed(playbackEvents: log), salt: Self.salt)
        XCTAssertEqual(entries["responsiveness"], ResponsivenessSummary(playbackEventsJSON: log).text)
    }

    // MARK: Paths

    /// Neighbouring inputs for the path rule: spaces, iCloud Drive, a trailing sentence, two paths in one
    /// line, brackets, Unicode, lookalikes that are not paths.
    func testPathsWithSpacesAreRedactedWhole() {
        let table: [(String, String)] = [
            ("/var/mobile/Containers/Data/Application/EX/Library/Application Support/PreparedAudio/item-EXAMPLE.m4a", "<redacted-path>"),
            ("/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Family Taxes/2025 return.pdf", "<redacted-path>"),
            ("/tmp/Example File.pdf", "<redacted-path>"),
            ("/Volumes/Backup Drive/Old Notes/plan b.txt", "<redacted-path>"),
            ("Could not write /Users/cole/My Docs/Notes.txt: No space left on device", "Could not write <redacted-path>: No space left on device"),
            ("failed at /var/a/b.m4a then /var/c/d e.m4a", "failed at <redacted-path> then <redacted-path>"),
            ("(/var/a/b c.pdf)", "(<redacted-path>)"),
            ("path=/var/a b/c", "path=<redacted-path>"),
            ("/Users/josé/Café Notes/日本語 メモ.txt", "<redacted-path>"),
            ("/var/x/Family Taxes 2025.pdf", "<redacted-path>"),
            ("/var/x/My Secret Family Plans for 2025 final.pdf failed", "<redacted-path> failed"),
            ("/Library/Mobile Documents/Taxes/Return.pdf, retrying", "<redacted-path>, retrying"),
            ("/home/cole/a b.txt", "<redacted-path>"),
            ("/var/mobile/Containers/Data/Application/EX/Library/Caches", "<redacted-path>"),
            ("file:///var/mobile/My Folder/x.m4a", "file://<redacted-path>"),
            ("https://example.com/var/x/y z", "<redacted-url> z"),
            ("/variable/foo", "/variable/foo"),
            ("a/var/b", "a/var/b"),
            ("/", "/"),
            ("", ""),
            ("no path here, only words", "no path here, only words"),
        ]
        for (input, expected) in table {
            XCTAssertEqual(DiagnosticsExport.redactedValue(input, salt: Self.salt), expected, input)
        }
    }

    func testAQuotedFileNameInASystemErrorIsRedacted() {
        let table: [(String, String)] = [
            ("The file \u{201C}Family Taxes 2025.pdf\u{201D} couldn\u{2019}t be opened.", "The file \u{201C}<redacted-file>\u{201D} couldn\u{2019}t be opened."),
            ("The file \"My Secret Plans.docx\" doesn't exist", "The file \"<redacted-file>\" doesn't exist"),
            ("Expected \"playing\" or \"paused\"", "Expected \"playing\" or \"paused\""),
            ("state \"v2.1\" reached", "state \"<redacted-file>\" reached"),
        ]
        for (input, expected) in table {
            XCTAssertEqual(DiagnosticsExport.redactedValue(input, salt: Self.salt), expected, input)
        }
    }

    /// A web import's id is made from the title, and `CharacterSet.alphanumerics` keeps combining marks, so a
    /// title in Hindi, Thai or decomposed accents must leave whole (#7212).
    func testAnItemIdWithCombiningMarksLeavesWhole() {
        for id in ["item-browser-\u{939}\u{93F}\u{928}\u{94D}\u{926}\u{940}-secret", "item-browser-cafe\u{301}-secret",
                   "session-item-browser-\u{E01}\u{E34}\u{E19}-secret-gate1-001"] {
            XCTAssertEqual(
                DiagnosticsExport.redactedValue("a \(id) b", salt: Self.salt),
                "a <id:\(DiagnosticsExport.token(id, salt: Self.salt))> b", id
            )
        }
    }

    func testFreeTextFromASourceLeavesOnlyInItsExpectedShape() {
        for type in ["text/vtt", "application/srt", "application/x-subrip", "application/ld+json"] {
            XCTAssertEqual(DiagnosticsExport.mediaType(type), type)
        }
        for other in ["", "vtt", "My Secret Show", "text/vtt; title=secret", "a/b/c", "text/" + String(repeating: "a", count: 100)] {
            XCTAssertEqual(DiagnosticsExport.mediaType(other), "other", other)
        }
        XCTAssertEqual(DiagnosticsExport.footnoteLabel("12"), "12")
        for label in ["", "smith", "1a", "1234567"] {
            XCTAssertEqual(DiagnosticsExport.footnoteLabel(label), DiagnosticsExport.token(label), label)
        }
    }

    func testAFailureSentenceDoesNotReachTheLockScreenReportOrTheSummaryLine() {
        let report = LockedMarginIntentReport(
            action: .begin, appState: "active", protectedDataAvailable: true, liveActivitiesBefore: 0, liveActivitiesAfter: 0,
            audioCategoryBefore: "c", microphonePermission: "granted", wasRecording: false, isRecording: false,
            failure: "Could not open Secret Plans"
        )
        XCTAssertFalse(report.summary.contains("Secret"))
        XCTAssertEqual(report.fields["failure"], "reported")
        XCTAssertEqual(TextSceneSummaryOutcome.failed("Secret Plans.pdf").diagnostic, "failed")
    }

    // MARK: Addresses

    /// Neighbouring inputs for the address rules (#7212): case, schemes, bare hosts, whitespace, Unicode,
    /// punctuation, empty, very long, and lookalikes that are not addresses.
    private static let addresses: [(String, String)] = [
        ("HTTPS://Example.com/Secret", "<redacted-url>"),
        ("HtTp://example.com/secret next", "<redacted-url> next"),
        ("feed://example.com/secret", "<redacted-url>"),
        ("ftp://user:pw@example.com/secret", "<redacted-url>"),
        ("spokenmargins://browser-text?id=secret", "<redacted-url>"),
        ("x-apple.systempreferences://secret", "<redacted-url>"),
        ("https%3A%2F%2Fexample.com%2Fsecret", "<redacted-url>"),
        ("open?u=https%3a%2f%2fexample.com", "open?u=<redacted-url>"),
        ("mailto:secret@example.com", "<redacted-url>"),
        ("data:text/html,secret", "<redacted-url>"),
        ("tel:+15551234567", "<redacted-url>"),
        ("example.com/secret", "<redacted-url>"),
        ("Example.CO.UK:8080/a?b=c#d", "<redacted-url>"),
        ("sub-domain.my_site.example.org/", "<redacted-url>"),
        ("b\u{FC}cher.de/geheim", "<redacted-url>"),
        ("bu\u{308}cher.de/geheim", "<redacted-url>"),
        ("\u{4F8B}\u{3048}.\u{30C6}\u{30B9}\u{30C8}/x", "<redacted-url>"),
        ("xn--bcher-kva.xn--p1ai/x", "<redacted-url>"),
        ("192.168.1.20/secret", "<redacted-url>"),
        ("localhost:8787/s/secret", "<redacted-url>"),
        ("www.example.com", "<redacted-url>"),
        ("//cdn.example.com/a/secret.mp3", "<redacted-url>"),
        ("see //example.com/secret", "see <redacted-url>"),
        ("user:pw@example.com/x", "<redacted-url>"),
        ("example.com?q=secret", "<redacted-url>"),
        ("example.com#secret", "<redacted-url>"),
        ("secret@example.com", "<redacted-url>"),
        ("from secret.name+x@mail.example.org.", "from <redacted-url>."),
        ("1https://example.com/secret", "<redacted-url>"),
        ("-[NSURLSession connection:data:] + 4", "-[NSURLSession connection:data:] + 4"),
        ("is it done?", "is it done?"),
        ("resume_failed:com.apple.coreaudio.avfaudio#561015905", "resume_failed:com.apple.coreaudio.avfaudio#561015905"),
        ("failed:SessionKit.SomeError#1:invalidManifest < NSPOSIXErrorDomain#2", "failed:SessionKit.SomeError#1:invalidManifest < NSPOSIXErrorDomain#2"),
        ("AVFoundationErrorDomain#-11800 < NSOSStatusErrorDomain#-12842", "AVFoundationErrorDomain#-11800 < NSOSStatusErrorDomain#-12842"),
        ("com.apple.speech.localspeechrecognition#201", "com.apple.speech.localspeechrecognition#201"),
        ("(com.apple.x.y#7), com.apple.x.y#7:name.", "(com.apple.x.y#7), com.apple.x.y#7:name."),
        (#"{\"cut\":\"https:\/\/example.com\/secret"#, #"{\"cut\":\"<redacted-url>"#),
        (String(repeating: "a", count: 80_000), String(repeating: "a", count: 80_000)),
        ("(example.com/secret)", "(<redacted-url>"),
        ("failed:\texample.com/a\nexample.org/b", "failed:\t<redacted-url>\n<redacted-url>"),
        ("url=example.com/a", "url=<redacted-url>"),
        ("example.com/" + String(repeating: "a", count: 20_000), "<redacted-url>"),
        ("", ""),
        ("main.stuck", "main.stuck"),
        ("playback.markComplete.hidden", "playback.markComplete.hidden"),
        ("audio/mpeg", "audio/mpeg"),
        ("SpokenMarginsApp/Gate1RootView.swift:12", "SpokenMarginsApp/Gate1RootView.swift:12"),
        ("#3 SpokenMarginsApp 0x1a2b + 40 | #4 SwiftUI + 8", "#3 SpokenMarginsApp 0x1a2b + 40 | #4 SwiftUI + 8"),
        ("12.5/30 MB", "12.5/30 MB"),
        ("and/or", "and/or"),
        ("0.1 (36) abc1234", "0.1 (36) abc1234"),
        ("metadata: 3", "metadata: 3"),
        ("data: none", "data: none"),
    ]

    func testAddressesAreRedactedInAnyCaseAndForm() {
        for (input, expected) in Self.addresses {
            XCTAssertEqual(DiagnosticsExport.redactedValue(input, salt: Self.salt), expected, String(input.prefix(60)))
        }
    }

    func testTheEventLogsAreRedactedLikeEveryOtherValueAndStayJSON() throws {
        let fields: [String: Any] = [
            "url": "https://example.com/secret", "bare": "example.com/secret", "path": "/var/mobile/Family Taxes/secret.pdf",
            "error": "The file \"secret plans.pdf\" couldn't be opened", "kept": "main.stuck", "n": 3,
        ]
        // The default writer escapes every slash, as the recorder's does.
        let log = String(decoding: try JSONSerialization.data(withJSONObject: ["events": [fields]]), as: UTF8.self)
        let entries = DiagnosticsExport.entries(
            live: ["liveJSON": log], stored: ["voiceDownloads": log],
            fixed: fixed(playbackEvents: log, developerRecording: log), salt: Self.salt
        )
        for key in ["playbackEvents", "developerRecording", "voiceDownloads", "liveJSON"] {
            let text = try XCTUnwrap(entries[key])
            let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], key)
            let event = try XCTUnwrap((parsed["events"] as? [[String: Any]])?.first)
            XCTAssertFalse(event.values.contains { "\($0)".contains("secret") }, key)
            XCTAssertEqual(event["kept"] as? String, "main.stuck", key)
            XCTAssertEqual(event["n"] as? Int, 3, key)
        }
    }

    // MARK: Guard: the app's real keys

    /// Reads the app's own `diagnostics["…"]` key names from its sources, so a key added later is covered by the
    /// same check without anyone adding it to a list. A leak by a new key can only come from a value shape the
    /// scrubber doesn't know, and this fails when one of the shapes below gets through.
    func testNoRealDiagnosticKeyCanCarryAnItemIdATitleOrAPath() throws {
        let keys = try Self.appDiagnosticKeys()
        XCTAssertGreaterThan(keys.count, 100, "the key scan found too few keys: has the diagnostics code moved?")
        let values = Self.idValues + [
            "/var/mobile/Family Taxes/Secret Plans.pdf",
            "failed: The file \u{201C}Secret Plans.pdf\u{201D} couldn\u{2019}t be opened",
            "https://example.com/secret-plans",
        ]
        let fixedNames: Set<String> = [
            "developerBuild", "developerRecording", "playbackEvents", "schemaVersion", "exportedAt",
            "playbackStatus", "sessionPhase", "targetType", "pendingAIJobs", "responsiveness",
        ]
        var live: [String: String] = [:]
        for (index, key) in keys.enumerated() where !fixedNames.contains(key) {
            live[key] = values[index % values.count]
            live["\(key):item-browser-my-secret-plans"] = values[(index + 1) % values.count]
        }
        let entries = DiagnosticsExport.entries(live: live, stored: [:], fixed: fixed(), salt: Self.salt)
        let text = try DiagnosticsExport.jsonText(entries).lowercased()
        for fragment in Self.secretFragments + ["example.com", "/var/"] {
            XCTAssertFalse(text.contains(fragment), "\(fragment) reached the export through one of the app's keys")
        }
        XCTAssertFalse(text.contains("item-"))
    }

    private static func appDiagnosticKeys() throws -> [String] {
        // Through the helper, so a package checked out alone skips with the input named (#1851).
        let sources = try TestInputs.directory(.appSources)
        guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            XCTFail("The app sources are not at \(sources.path): this guard reads them.")
            return []
        }
        let pattern = try NSRegularExpression(pattern: #"diagnostics\["([A-Za-z0-9_.-]+)"\]"#)
        var found = Set<String>()
        for case let file as URL in walker where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { found.insert(String(text[range])) }
            }
        }
        return found.sorted()
    }
}
