import XCTest
import SessionKit
import SessionKitFeeds
import SessionKitPersistence
@testable import SpokenMarginsApp

/// #4342, app-hosted: `ZoteroNoteSync` and `PaperSourcesState` together against `FakeZoteroServer`, a real temporary
/// SQLite Library, a real ledger file, an in-memory Keychain and a private `UserDefaults` suite. The pass's own rules
/// are host-tested in SessionKit (`ZoteroNoteSyncPassTests`); these check what only the app's objects do: relaunch,
/// burst, Disconnect during a pass, the key's access, the first-send question, the refusal, and that the key is never
/// in Diagnostics, a caption, `UserDefaults` or the ledger.
@MainActor
final class ZoteroNoteSyncTests: XCTestCase {
    private final class Credentials: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        subscript(account: String) -> String? {
            get { lock.withLock { values[account] } }
            set { lock.withLock { values[account] = newValue } }
        }
        var store: ZoteroCredentialStore {
            ZoteroCredentialStore(load: { [self] in self[$0] }, save: { [self] value, account in self[account] = value.isEmpty ? nil : value })
        }
    }

    /// A Boolean read from the pass's thread.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        /// True the first time only.
        func takeFirst() -> Bool { lock.withLock { defer { value = true }; return !value } }
    }

    /// Papers with the listener's Margins, in a real SQLite store in a temporary folder.
    private final class Library {
        let directory: URL
        let store: SQLiteSessionStore
        let created = Date(timeIntervalSince1970: 1_795_000_000)

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("zotero-sync-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        var ledgerURL: URL { ZoteroSentLedger.fileURL(applicationSupport: directory.appendingPathComponent("Application Support")) }

        func addPDF(id: String, title: String, doi: String) throws {
            var structure = PDFDocumentStructure(extractionEngine: .pdfKit, analysisStatus: .complete, pageCount: 2, analyzedPageCount: 2)
            structure.bibliography = PDFBibliography(doi: doi, arxivId: nil, authors: ["John F. Cryan", "Ted Dinan"], year: 2019, title: title)
            try store.saveItem(Item(
                id: id, title: title, mediaType: "pdf", text: "Page one text.\nPage two text.", externalReference: nil,
                status: "ready", createdAt: created, documentStructure: structure
            ))
            try store.saveSession(Session(
                id: "session-" + id, itemId: id, createdAt: created, status: "in_progress", phase: .itemPlayback,
                currentTargetType: .itemTextTTS, currentTargetId: id, position: Position(), completionPercent: 0, playbackRate: 1
            ))
        }

        func addMargin(itemId: String, id: String, words: String) throws {
            try store.saveInterjection(Interjection(
                id: id, itemId: itemId, sessionId: "session-" + itemId, targetType: .item, targetId: itemId,
                createdAt: created.addingTimeInterval(60), roughPercent: 10,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 4, anchorBefore: "The vagus route", anchorAfter: "is the strongest evidence here."),
                audioPath: nil, audioStatus: "discarded", transcriptionStatus: "transcribed", transcript: words, cleanedTranscript: nil,
                displayText: words, status: "active", captureKind: .written
            ))
        }
    }

    private let doi = "10.1038/s41593-019-0001"
    private static let sentinelKey = "ZTESTKEY7f3a"

    private struct Rig {
        let library: Library
        let server: FakeZoteroServer
        let parent: String
        let credentials: Credentials
        let defaults: UserDefaults
        let transport: ZoteroNotesAPI.Transport

        @MainActor
        func makeSync() -> ZoteroNoteSync {
            ZoteroNoteSync(transport: transport, credentials: credentials.store, ledgerURL: library.ledgerURL, defaults: defaults)
        }

        @MainActor
        func makePapers(_ sync: ZoteroNoteSync) -> PaperSourcesState {
            // Collections aren't this test's concern: they fail, and the connection stays.
            PaperSourcesState(
                credentials: credentials.store, transport: { _ in PaperFetchReply(status: 404, data: Data()) },
                keyTransport: transport, defaults: defaults, notesSync: sync
            )
        }
    }

    /// One paper in the fake's My Library, with `margins` written Margins on it.
    private func makeRig(margins: Int = 2, transport: ((FakeZoteroServer) -> ZoteroNotesAPI.Transport)? = nil) throws -> Rig {
        let library = try Library()
        try library.addPDF(id: "gut", title: "Gut feelings", doi: doi)
        for index in stride(from: 1, through: margins, by: 1) { try library.addMargin(itemId: "gut", id: "m\(index)", words: "Margin number \(index).") }
        let server = FakeZoteroServer()
        let parent = server.addPaper(doi: doi, title: "Gut feelings")
        let suite = "ZoteroNoteSyncTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return Rig(library: library, server: server, parent: parent, credentials: Credentials(), defaults: defaults,
                   transport: transport?(server) ?? server.transport)
    }

    /// Lends the sync its store without its 60 s loop, so each pass below is one the test runs.
    private func attach(_ sync: ZoteroNoteSync, _ rig: Rig) {
        let store = rig.library.store
        sync.start(store: { store })
        sync.stop()
    }

    private func turnOnWithoutLoop(_ sync: ZoteroNoteSync) {
        sync.setEnabled(true)
        sync.stop()
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out waiting for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func keyChecks(_ server: FakeZoteroServer) -> Int { server.requests.filter { $0.path == "/keys/current" }.count }

    // MARK: Connect, the first send, relaunch

    func testFirstSendAsksOnceThenSendsAndARelaunchSendsNothingAgain() async throws {
        let rig = try makeRig()
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        let problem = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        XCTAssertNil(problem)
        XCTAssertEqual(sync.snapshot.pageState, .sending)
        XCTAssertFalse(sync.snapshot.enabled, "Connected Apps' Connect never turns sending on")

        turnOnWithoutLoop(sync)
        await sync.sendPass()
        let question = try XCTUnwrap(sync.snapshot.firstSend, "Margins already sit on a paper: the first-send question")
        XCTAssertEqual(question.title, "Send 2 Margins to 1 paper in Zotero?")
        XCTAssertEqual(rig.server.writeRequests, [], "nothing is sent before the answer")

        sync.answerFirstSend(send: true)
        try await waitUntil("two notes on the paper") { rig.server.notes(parent: rig.parent).count == 2 && !sync.isSending }
        XCTAssertEqual(sync.snapshot.report?.noteCount, 2)
        XCTAssertTrue(sync.snapshot.caption.text()?.hasPrefix("2 notes on 1 paper · sent ") == true, "\(sync.snapshot.caption)")
        XCTAssertNotNil(sync.snapshot.preview)

        // Relaunch: a new sync over the same ledger, Keychain and UserDefaults sends nothing again and asks nothing.
        sync.stop()
        rig.server.resetRequests()
        let relaunched = rig.makeSync()
        attach(relaunched, rig)
        await relaunched.reloadLedger()
        XCTAssertTrue(relaunched.snapshot.enabled)
        XCTAssertEqual(relaunched.snapshot.pageState, .sending, "the key's access survived the relaunch")
        XCTAssertEqual(relaunched.snapshot.report?.noteCount, 2)
        await relaunched.sendPass()
        XCTAssertNil(relaunched.snapshot.firstSend)
        XCTAssertEqual(rig.server.writeRequests, [])
        XCTAssertEqual(rig.server.notes(parent: rig.parent).count, 2)
    }

    func testCancelOnTheFirstSendQuestionTurnsSendingOff() async throws {
        let rig = try makeRig()
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        await sync.sendPass()
        XCTAssertNotNil(sync.snapshot.firstSend)
        sync.answerFirstSend(send: false)
        XCTAssertFalse(sync.snapshot.enabled)
        XCTAssertNil(sync.snapshot.firstSend)
        XCTAssertFalse(rig.defaults.bool(forKey: ZoteroNoteSync.enabledKey))
        XCTAssertEqual(rig.server.writeRequests, [])
    }

    /// Audit on 0b2ddba (#4342): switched on before any Margin sat on a paper, the first pass found nothing and asked
    /// nothing, so a Margin added later raised the question on a loop pass and every pass after waited on a dialog
    /// only Settings › Zotero shows. The empty pass now settles the question; the later Margin is just sent.
    func testSwitchedOnWithNothingToSendThenALaterMarginIsSentWithoutAsking() async throws {
        let rig = try makeRig(margins: 0)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        await sync.sendPass()
        XCTAssertNil(sync.snapshot.firstSend, "nothing to send: no dialog")
        XCTAssertEqual(rig.server.writeRequests, [])

        try rig.library.addMargin(itemId: "gut", id: "m1", words: "A later Margin.")
        await sync.sendPass()
        XCTAssertNil(sync.snapshot.firstSend, "the question was settled by the empty pass")
        XCTAssertEqual(rig.server.notes(parent: rig.parent).count, 1)
    }

    /// Audit on 7be33ef (#4342): the empty pass's settle lasts only while the switch stays on. Off, Margins added,
    /// on again: the account has never been sent to, so it asks before sending anything.
    func testAnEmptyPassSettlesOnlyWhileTheSwitchStaysOn() async throws {
        let rig = try makeRig(margins: 0)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        await sync.sendPass()
        XCTAssertNil(sync.snapshot.firstSend)

        sync.setEnabled(false)
        try rig.library.addMargin(itemId: "gut", id: "m1", words: "A later Margin.")
        try rig.library.addMargin(itemId: "gut", id: "m2", words: "Another one.")
        turnOnWithoutLoop(sync)
        await sync.sendPass()
        XCTAssertEqual(sync.snapshot.firstSend?.title, "Send 2 Margins to 1 paper in Zotero?")
        XCTAssertEqual(rig.server.writeRequests, [], "nothing is sent before the answer")
    }

    // MARK: Burst

    func testTurningOnTwiceAndBecomingActiveTwiceRunOnePass() async throws {
        let rig = try makeRig()
        try ZoteroSentLedger(fileURL: rig.library.ledgerURL).recordFirstSendAnswered(userID: rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        let store = rig.library.store
        sync.start(store: { store })
        sync.setEnabled(true)
        sync.setEnabled(true)
        sync.start(store: { store })
        try await waitUntil("the pass sent both notes") { rig.server.notes(parent: rig.parent).count == 2 && !sync.isSending }
        sync.stop()
        XCTAssertEqual(rig.server.writeRequests.count, 1, "one batch: one pass, never two side by side")
    }

    // MARK: Disconnect

    func testDisconnectDuringAPassStopsItBeforeItsNextBatch() async throws {
        // 60 Margins: two batches of 50 and 10.
        let first = Flag()
        let gate = DispatchSemaphore(value: 0)
        let rig = try makeRig(margins: 60)
        try ZoteroSentLedger(fileURL: rig.library.ledgerURL).recordFirstSendAnswered(userID: rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        rig.server.beforeEachRequest = { request in
            guard request.httpMethod == "POST", first.takeFirst() else { return }
            // The listener taps Disconnect while the first batch is on its way.
            Task { @MainActor in papers.disconnect(); gate.signal() }
            gate.wait()
        }
        await sync.sendPass()
        rig.server.beforeEachRequest = nil
        XCTAssertEqual(rig.server.writeRequests.count, 1, "the batch in flight lands; no further batch goes out")
        XCTAssertEqual(sync.snapshot.pageState, .notConnected)
        XCTAssertFalse(sync.snapshot.enabled)
        XCTAssertNil(rig.credentials["apiKey"])
        XCTAssertNil(rig.defaults.data(forKey: ZoteroNoteSync.keyAccessKey))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.library.ledgerURL.path), "the ledger stays")
        let kept = try ZoteroSentLedger(fileURL: rig.library.ledgerURL).account(userID: rig.server.userID)
        XCTAssertEqual(kept.notes.values.filter { $0.noteKey != nil }.count, 50, "the landed batch is recorded, so it is never sent twice")
    }

    // MARK: The key's access

    func testAReadOnlyKeySendsNothingAndShowsReadOnly() async throws {
        let rig = try makeRig()
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        let problem = await papers.connect(apiKey: FakeZoteroServer.readKey)
        XCTAssertNil(problem, "a read-only key still connects: papers come in")
        XCTAssertEqual(sync.snapshot.pageState, .readOnly)
        turnOnWithoutLoop(sync)
        rig.server.resetRequests()
        await sync.sendPass()
        XCTAssertEqual(rig.server.requests, [], "nothing is sent, not even a search")
        XCTAssertTrue(sync.snapshot.isPaused)
        XCTAssertEqual(sync.snapshot.destinationSummary.text, "Paused: this key can\u{2019}t add notes")
    }

    func testAKeyKeptFromBeforeIsCheckedOnceQuietly() async throws {
        let rig = try makeRig()
        // A #4341 listener: key and user ID in the Keychain, no access known.
        rig.credentials["apiKey"] = FakeZoteroServer.writeKey
        rig.credentials["userID"] = String(rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        XCTAssertEqual(sync.snapshot.pageState, .notConnected, "init reads no Keychain: the kept key arrives off the main thread")
        await sync.loadCredentials()
        XCTAssertEqual(sync.snapshot.pageState, .checking)
        await papers.checkKeyIfUnknown()
        await papers.checkKeyIfUnknown()
        XCTAssertEqual(keyChecks(rig.server), 1, "checked once")
        XCTAssertEqual(papers.keyAccess?.canSendNotes, true)
        XCTAssertEqual(sync.snapshot.pageState, .sending)
        XCTAssertEqual(papers.connection?.statusLine, "Connected as fake-listener")
        XCTAssertNotNil(rig.defaults.data(forKey: ZoteroNoteSync.keyAccessKey), "kept for the next launch")
    }

    func testAKeptKeyZoteroRefusesIsRemoved() async throws {
        let rig = try makeRig()
        rig.credentials["apiKey"] = "OldKeyNoLongerValid"
        rig.credentials["userID"] = String(rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        await papers.checkKeyIfUnknown()
        XCTAssertNil(papers.connection)
        XCTAssertNil(rig.credentials["apiKey"])
        XCTAssertEqual(papers.keyCheckLine, "Zotero didn\u{2019}t accept that key. Check that you copied all of it.")
        XCTAssertEqual(sync.snapshot.pageState, .notConnected)
    }

    func testReplacingAReadOnlyKeyWithOneThatCanWriteTurnsSendingOnThroughTheQuestion() async throws {
        let rig = try makeRig()
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        let store = rig.library.store
        sync.start(store: { store })
        _ = await papers.connect(apiKey: FakeZoteroServer.readKey)
        XCTAssertEqual(sync.snapshot.pageState, .readOnly)
        let problem = await papers.replaceKey(FakeZoteroServer.writeKey)
        XCTAssertNil(problem)
        XCTAssertTrue(sync.snapshot.enabled)
        try await waitUntil("the first-send question") { sync.snapshot.firstSend != nil }
        sync.stop()
        XCTAssertEqual(sync.snapshot.pageState, .sending)
        XCTAssertEqual(rig.server.writeRequests, [])
    }

    // MARK: Passes

    func testAPassWithNoChangeMakesNoRequestAndAnEditUpdatesItsNote() async throws {
        let rig = try makeRig(margins: 1)
        try ZoteroSentLedger(fileURL: rig.library.ledgerURL).recordFirstSendAnswered(userID: rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        await sync.sendPass()
        XCTAssertEqual(rig.server.notes(parent: rig.parent).count, 1)

        rig.server.resetRequests()
        await sync.sendPass()
        XCTAssertEqual(rig.server.requests, [], "no change and no search due: no request")

        try rig.library.addMargin(itemId: "gut", id: "m1", words: "Margin number 1, said better.")
        await sync.sendPass()
        XCTAssertTrue(rig.server.notes(parent: rig.parent).first?.html.contains("Margin number 1, said better.") == true)
        XCTAssertEqual(rig.server.notes(parent: rig.parent).count, 1, "updated, never a second note")
    }

    func testARefusalSurvivesARelaunch() async throws {
        let rig = try makeRig()
        try ZoteroSentLedger(fileURL: rig.library.ledgerURL).recordFirstSendAnswered(userID: rig.server.userID)
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        _ = await papers.connect(apiKey: FakeZoteroServer.writeKey)
        turnOnWithoutLoop(sync)
        rig.server.refuseKey = true
        await sync.sendPass()
        XCTAssertEqual(sync.snapshot.pageState, .refused)
        XCTAssertTrue(sync.snapshot.enabled, "a working key resumes sending at once")

        rig.server.refuseKey = false
        rig.server.resetRequests()
        let relaunched = rig.makeSync()
        attach(relaunched, rig)
        await relaunched.loadCredentials()
        XCTAssertEqual(relaunched.snapshot.pageState, .refused)
        await relaunched.sendPass()
        XCTAssertEqual(rig.server.requests, [], "nothing more goes out with a refused key")
        XCTAssertEqual(relaunched.snapshot.destinationSummary.text, "Paused: Zotero stopped taking the key")
    }

    // MARK: Key absence

    /// The key goes through Connect, a pass, offline, a rate limit and a refusal, and then is in none of Diagnostics
    /// (its export file, event log included, and `model.diagnostics`), the captions, `UserDefaults` or the ledger file.
    /// The Design's sentinel is `ZTEST-KEY-7f3a`; Connect refuses a hyphen before any request, so this one has none.
    func testTheKeyIsNeverInDiagnosticsCaptionsDefaultsOrTheLedger() async throws {
        let sentinel = Self.sentinelKey
        let rig = try makeRig { server in
            let inner = server.transport
            return { request in
                var request = request
                // Only ever in its header, and only to api.zotero.org.
                XCTAssertEqual(request.url?.host, "api.zotero.org")
                XCTAssertFalse(request.url?.absoluteString.contains(sentinel) ?? true)
                if request.value(forHTTPHeaderField: "Zotero-API-Key") == sentinel {
                    request.setValue(FakeZoteroServer.writeKey, forHTTPHeaderField: "Zotero-API-Key")
                }
                return try await inner(request)
            }
        }
        try ZoteroSentLedger(fileURL: rig.library.ledgerURL).recordFirstSendAnswered(userID: rig.server.userID)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let sync = rig.makeSync()
        let papers = rig.makePapers(sync)
        attach(sync, rig)
        var captions: [String] = []
        func note() { if let text = sync.snapshot.caption.text() { captions.append(text) } }

        let problem = await papers.connect(apiKey: sentinel)
        XCTAssertNil(problem)
        turnOnWithoutLoop(sync)
        rig.server.offline = true
        await sync.sendPass(); note()
        XCTAssertEqual(sync.snapshot.caption.showsOfflineGlyph, true)
        rig.server.offline = false
        rig.server.rateLimitRetryAfter = 0
        await sync.sendPass(); note()
        rig.server.rateLimitRetryAfter = nil
        await sync.sendPass(); note()
        try await waitUntil("the notes are sent") { rig.server.notes(parent: rig.parent).count == 2 }
        try rig.library.addMargin(itemId: "gut", id: "m3", words: "One more.")
        rig.server.refuseKey = true
        await sync.sendPass(); note()
        XCTAssertEqual(sync.snapshot.pageState, .refused)
        captions.append(sync.snapshot.destinationSummary.text)

        let file = try XCTUnwrap(model.diagnosticsExportFileURL())
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(sentinel), "Diagnostics export")
        XCTAssertFalse(model.diagnostics.values.contains { $0.contains(sentinel) }, "model.diagnostics")
        XCTAssertFalse(captions.isEmpty)
        XCTAssertFalse(captions.contains { $0.contains(sentinel) }, "captions")
        XCTAssertFalse(try String(contentsOf: rig.library.ledgerURL, encoding: .utf8).contains(sentinel), "ledger file")
        for (name, value) in rig.defaults.dictionaryRepresentation() where name.hasPrefix("zotero") {
            let text = (value as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? "\(value)"
            XCTAssertFalse(text.contains(sentinel), "UserDefaults \(name)")
        }
    }
}
