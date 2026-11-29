import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
import SessionKit
@testable import SessionKitFeeds
import SessionKitTestInputs

/// #5415: a PubMed paper's "PDF" badge only after its open-access PDF answered. The two answers are the real ones the
/// Test Desk recorded on #5201 (main c7020f7): PMC13621986 answered 404 on the open-data bucket, PMC13622085 answered
/// 206. They are written here as (address, status) pairs; no test touches the network.
final class PubMedPDFAvailabilityTests: XCTestCase {
    static let missingPDF = URL(string: "https://pmc-oa-opendata.s3.amazonaws.com/PMC13621986.1/PMC13621986.1.pdf")!
    static let presentPDF = URL(string: "https://pmc-oa-opendata.s3.amazonaws.com/PMC13622085.1/PMC13622085.1.pdf")!
    static let recorded: [URL: Int] = [missingPDF: 404, presentPDF: 206]

    static let recordedProbe: PDFStatusProbe = { request in
        guard let url = request.url, let status = recorded[url] else { throw URLError(.badURL) }
        return status
    }

    private func pubmed(_ pmid: String, pdf: URL?, abstract: String? = "Spindles and memory.") -> PaperEntry {
        PaperEntry(id: "pubmed:\(pmid)", provider: .pubmed, title: "Paper \(pmid)", authors: ["Stokes"], journal: "eLife",
                   year: 2026, pmid: pmid, abstract: abstract, pdfURL: pdf,
                   pageURL: URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(pmid)/"))
    }

    private func record(_ entries: [PaperEntry]) -> PaperSourceRecord {
        PaperSourceRecord(source: .pubMedRSS(token: "TOKEN", limit: 15), link: "", title: "sleep spindles memory",
                          followedAt: Date(timeIntervalSince1970: 1_800_000_000), entries: entries)
    }

    private func rows(_ entries: [PaperEntry], answers: [String: PDFAvailability], pdfFailed: Set<String> = [])
        -> [PaperSourceScreen.Row] {
        PaperSourceScreen.rows(record: record(entries), index: PaperLibraryIndex(items: []), adding: [], pdfFailed: pdfFailed,
                               connectedUserID: nil, pdfAvailability: answers)
    }

    private func answer(_ url: URL) async -> PDFAvailability? {
        await PubMedPDFAvailability.check(url, probe: Self.recordedProbe, deadline: .seconds(600))
    }

    // MARK: 1. Recorded 404

    func testARecorded404IsAbstractOnlyAndAddsTheAbstract() async throws {
        let entry = pubmed("1", pdf: Self.missingPDF)
        let checked = await answer(Self.missingPDF)
        let answer = try XCTUnwrap(checked)
        XCTAssertEqual(answer, .missing)
        let row = try XCTUnwrap(rows([entry], answers: [Self.missingPDF.absoluteString: answer]).first)
        XCTAssertEqual(row.statusTitle, "Abstract only")
        XCTAssertEqual(row.statusSymbol, "text.alignleft")
        XCTAssertEqual(row.button, .add)
        XCTAssertTrue(row.accessibilityLabel.contains("Abstract only"))
        XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: answer), .abstract)
    }

    func testARecorded404WithNoAbstractIsLinkOnlyAndOpens() async throws {
        let entry = pubmed("2", pdf: Self.missingPDF, abstract: nil)
        let checked = await answer(Self.missingPDF)
        let answer = try XCTUnwrap(checked)
        let row = try XCTUnwrap(rows([entry], answers: [Self.missingPDF.absoluteString: answer]).first)
        XCTAssertEqual(row.statusTitle, "Link only")
        XCTAssertEqual(row.statusSymbol, "link")
        XCTAssertEqual(row.button, .open(URL(string: "https://pubmed.ncbi.nlm.nih.gov/2/")))
        XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: answer),
                       .open(URL(string: "https://pubmed.ncbi.nlm.nih.gov/2/")))
    }

    // MARK: 2. Recorded 206 (a guard: the check never demotes a present PDF)

    func testARecorded206IsPDFAndAddsThePDF() async throws {
        let entry = pubmed("3", pdf: Self.presentPDF)
        let checked = await answer(Self.presentPDF)
        let answer = try XCTUnwrap(checked)
        XCTAssertEqual(answer, .available)
        let row = try XCTUnwrap(rows([entry], answers: [Self.presentPDF.absoluteString: answer]).first)
        XCTAssertEqual(row.statusTitle, "PDF")
        XCTAssertEqual(row.statusSymbol, "doc.fill")
        XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: answer), .pdf(Self.presentPDF))
    }

    // MARK: 3. Checking, unsure and not yet checked

    func testStatusTable() {
        let table: [(Int, PDFAvailability)] = [
            (200, .available), (206, .available), (403, .missing), (404, .missing),
            (301, .unknown), (416, .unknown), (429, .unknown), (500, .unknown), (503, .unknown), (0, .unknown),
        ]
        for (status, expected) in table {
            XCTAssertEqual(PubMedPDFAvailability.availability(forStatus: status), expected, "\(status)")
        }
    }

    func testCheckingUnsureAndUndrawnRowsNeverPromiseAPDF() async throws {
        let entry = pubmed("4", pdf: Self.presentPDF)
        let key = Self.presentPDF.absoluteString

        let checking = try XCTUnwrap(rows([entry], answers: [key: .checking]).first)
        XCTAssertEqual(checking.statusTitle, "Checking for PDF…")
        XCTAssertEqual(checking.statusSymbol, "ellipsis.circle")
        XCTAssertEqual(checking.button, .add, "Add stays enabled while checking")

        let failures: [PDFStatusProbe] = [
            { _ in 500 },
            { _ in throw URLError(.timedOut) },
            { _ in throw URLError(.notConnectedToInternet) },
        ]
        for probe in failures {
            let answer = await PubMedPDFAvailability.check(Self.presentPDF, probe: probe, deadline: .seconds(600))
            XCTAssertEqual(answer, .unknown)
            let row = try XCTUnwrap(rows([entry], answers: [key: .unknown]).first)
            XCTAssertEqual(row.statusTitle, "PDF may be available")
            XCTAssertEqual(row.statusSymbol, "doc")
            XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: answer), .pdf(Self.presentPDF))
        }

        let undrawn = try XCTUnwrap(rows([entry], answers: [:]).first)
        XCTAssertEqual(undrawn.statusTitle, "PDF may be available", "no answer yet is not a PDF")
        XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: nil), .pdf(Self.presentPDF))
    }

    func testAStalledStoreGivesUnknownAtTheDeadline() async {
        // The probe can only end by being cancelled, so the deadline is the one way this check settles.
        let stalled: PDFStatusProbe = { _ in
            try await Task.sleep(for: .seconds(3_600))
            return 206
        }
        let answer = await PubMedPDFAvailability.check(Self.presentPDF, probe: stalled, deadline: .milliseconds(20))
        XCTAssertEqual(answer, .unknown)
    }

    func testTheRequestIsAOneByteRangedGET() {
        let request = PubMedPDFAvailability.request(for: Self.presentPDF)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-0")
        XCTAssertEqual(request.url, Self.presentPDF)
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    // MARK: 4. Add when the PDF disappears between the list and the tap

    func testAPDFThatFailsOnAddIsCheckedOnceAndTheMessageIsTrue() async throws {
        let entry = pubmed("5", pdf: Self.missingPDF)
        // The list said PDF (an earlier 206), then the PDF import failed on the tap.
        XCTAssertEqual(PaperEntryImportRoute.route(for: entry, existingItemId: nil, availability: .available), .pdf(Self.missingPDF))
        XCTAssertEqual(PaperEntryImportRoute.afterPDFFailed(for: entry), .abstract)

        let gone = await PubMedPDFAvailability.checkAfterFailedAdd(entry, probe: Self.recordedProbe)
        XCTAssertEqual(gone, .missing)
        XCTAssertEqual(PubMedPDFAvailability.answerToKeep(afterFailedAdd: gone), .missing, "the badge becomes Abstract only")
        XCTAssertEqual(PaperAddMessage.abstractAddedAfterPDFFailed(provider: .pubmed, probed: gone),
                       "No open-access PDF of this paper was found, so the abstract was added.")

        let unsure = await PubMedPDFAvailability.checkAfterFailedAdd(entry, probe: { _ in throw URLError(.networkConnectionLost) })
        XCTAssertEqual(unsure, .unknown)
        XCTAssertNil(PubMedPDFAvailability.answerToKeep(afterFailedAdd: unsure), "the badge stays as it was")
        XCTAssertEqual(PaperAddMessage.abstractAddedAfterPDFFailed(provider: .pubmed, probed: unsure),
                       "Couldn't get the PDF, so the abstract was added.")

        XCTAssertEqual(PaperAddMessage.abstractAddedAfterPDFFailed(provider: .zotero, probed: nil),
                       "The PDF needs a login, so the abstract was added.", "Zotero keeps today's words")
        var zotero = entry
        zotero.provider = .zotero
        let notChecked = await PubMedPDFAvailability.checkAfterFailedAdd(zotero, probe: { _ in
            XCTFail("a Zotero paper is never checked")
            return 404
        })
        XCTAssertNil(notChecked)

        // No abstract: today's "Couldn't get the PDF." and the button becomes Open.
        let bare = pubmed("6", pdf: Self.missingPDF, abstract: nil)
        XCTAssertEqual(PaperEntryImportRoute.afterPDFFailed(for: bare), .open(URL(string: "https://pubmed.ncbi.nlm.nih.gov/6/")))
        let bareRow = try XCTUnwrap(rows([bare], answers: [Self.missingPDF.absoluteString: .missing], pdfFailed: [bare.id]).first)
        XCTAssertEqual(bareRow.button, .open(URL(string: "https://pubmed.ncbi.nlm.nih.gov/6/")))
        XCTAssertEqual(bareRow.statusTitle, "Link only")
    }

    // MARK: 5. Queue limits and cancelling

    func testAtMostFourChecksRunAtOnceAndReleasingOneStartsTheNext() async {
        let gate = ProbeGate()
        let (stream, drawn) = AsyncStream.makeStream(of: PaperEntry.self)
        let queue = PDFCheckQueue(probe: { await gate.enter($0.url!) }, deadline: .seconds(600))
        let task = Task { await queue.run(drawn: stream) { _, _ in } }
        for n in 0..<10 { drawn.yield(pubmed("\(n)", pdf: pdfURL(n))) }

        await gate.waitForStarted(4)
        var started = await gate.started
        XCTAssertEqual(started.count, 4, "none released yet, so a 5th can't have started")
        // The queue sends them in draw order; the four run at once, so they may reach the store in any order.
        XCTAssertEqual(Set(started), Set((0..<4).map(pdfURL)), "the first four rows drawn")

        await gate.releaseOne()
        await gate.waitForStarted(5)
        started = await gate.started
        XCTAssertEqual(started.count, 5)
        XCTAssertEqual(Set(started), Set((0..<5).map(pdfURL)), "the 5th row drawn is the next one sent")

        drawn.finish()
        await gate.openAll()
        await task.value
        let total = await gate.started.count
        XCTAssertEqual(total, 10)
    }

    func testFiftyChecksPerOpeningAndTheRestHaveNoAnswer() async {
        let counter = AnswerLog()
        let (stream, drawn) = AsyncStream.makeStream(of: PaperEntry.self)
        let queue = PDFCheckQueue(probe: { _ in await counter.probed(); return 206 }, deadline: .seconds(600))
        for n in 0..<60 { drawn.yield(pubmed("\(n)", pdf: pdfURL(n))) }
        drawn.yield(pubmed("0-again", pdf: pdfURL(0)))
        drawn.yield(pubmed("55-again", pdf: pdfURL(55)))
        drawn.finish()
        await queue.run(drawn: stream) { key, answer in await counter.answered(key, answer) }

        let probes = await counter.probes
        let answers = await counter.answers
        XCTAssertEqual(probes, 50)
        XCTAssertEqual(answers.filter { $0.1 == .available }.count, 50)
        XCTAssertEqual(answers.filter { $0.1 == nil }.map(\.0), ((50..<60).map { $0 } + [55]).map { pdfURL($0).absoluteString },
                       "drawn after the cap: no answer, so a later opening checks them; drawn again, answered again; a paper already checked is never cleared")
    }

    func testCancellingTheOpeningStartsNoFurtherCheck() async {
        let gate = ProbeGate()
        let log = AnswerLog()
        let (stream, drawn) = AsyncStream.makeStream(of: PaperEntry.self)
        let queue = PDFCheckQueue(probe: { await gate.enter($0.url!) }, deadline: .seconds(600))
        let task = Task { await queue.run(drawn: stream) { key, answer in await log.answered(key, answer) } }
        for n in 0..<10 { drawn.yield(pubmed("\(n)", pdf: pdfURL(n))) }

        await gate.waitForStarted(4)
        task.cancel()
        await gate.openAll()
        await task.value

        let started = await gate.started.count
        let answers = await log.answers
        XCTAssertEqual(started, 4, "no 5th check after the screen closed")
        XCTAssertTrue(answers.isEmpty, "a cancelled check records nothing; the screen clears what it marked")
    }

    // MARK: 6. Zotero and PubMed papers with no PMC id are untouched

    func testZoteroAndNoPMCPapersAreNeverCheckedAndKeepTodaysRows() throws {
        let zoteroPDF = PaperEntry(id: "zotero:1:A", provider: .zotero, title: "Z", abstract: "x",
                                   pdfURL: URL(string: "https://example.org/z.pdf"), pageURL: URL(string: "https://example.org/z"))
        let zoteroOnBucket = PaperEntry(id: "zotero:1:B", provider: .zotero, title: "Z2", pdfURL: Self.presentPDF)
        let noPMC = pubmed("7", pdf: nil)
        for entry in [zoteroPDF, zoteroOnBucket, noPMC] {
            XCTAssertNil(PubMedPDFAvailability.checkKey(for: entry))
            XCTAssertFalse(PubMedPDFAvailability.needsCheck(entry, inLibrary: false, answers: [:]))
            let today = try XCTUnwrap(rows([entry], answers: [:]).first)
            let withAnswers = try XCTUnwrap(rows([entry], answers: [Self.presentPDF.absoluteString: .missing]).first)
            XCTAssertEqual(today, withAnswers)
            XCTAssertEqual(today.badge, PaperSourceScreen.Badge(entry.status))
        }
    }

    func testOnlyARowNotInTheLibraryAndWithNoAnswerIsChecked() {
        let entry = pubmed("8", pdf: Self.presentPDF)
        let key = Self.presentPDF.absoluteString
        XCTAssertTrue(PubMedPDFAvailability.needsCheck(entry, inLibrary: false, answers: [:]))
        XCTAssertFalse(PubMedPDFAvailability.needsCheck(entry, inLibrary: true, answers: [:]), "In Library is never checked")
        for answer in [PDFAvailability.checking, .available, .missing, .unknown] {
            XCTAssertFalse(PubMedPDFAvailability.needsCheck(entry, inLibrary: false, answers: [key: answer]),
                           "one answer per paper per app run: \(answer)")
        }
        let http = pubmed("9", pdf: URL(string: "http://pmc-oa-opendata.s3.amazonaws.com/PMC1.1/PMC1.1.pdf"))
        XCTAssertFalse(PubMedPDFAvailability.needsCheck(http, inLibrary: false, answers: [:]))
        let captcha = pubmed("10", pdf: URL(string: "https://pmc.ncbi.nlm.nih.gov/articles/PMC13621986/pdf/"))
        XCTAssertFalse(PubMedPDFAvailability.needsCheck(captcha, inLibrary: false, answers: [:]), "never the reCAPTCHA host")
    }

    // MARK: 7. A list followed before this build

    func testAListStoredByTodaysBuildGetsBadgesAndOnlyBucketRequests() throws {
        let fixture = try Data(contentsOf: TestInputs.url(.contracts, "fixtures/feeds/pubmed-rss/search-crispr-base-editing.xml"))
        let page = try PubMedPaperReader.read(fixture)
        let stored = try JSONEncoder().encode(record(page.entries))
        let decoded = try JSONDecoder().decode(PaperSourceRecord.self, from: stored)

        let checkable = decoded.entries.filter { PubMedPDFAvailability.checkKey(for: $0) != nil }
        XCTAssertFalse(checkable.isEmpty, "the real search has PMC papers")
        let shown = PaperSourceScreen.rows(record: decoded, index: nil, adding: [], pdfFailed: [], connectedUserID: nil)
        for row in shown where PubMedPDFAvailability.checkKey(for: row.entry) != nil {
            XCTAssertEqual(row.statusTitle, "PDF may be available", row.entry.title)
        }
        for entry in decoded.entries {
            guard let url = entry.pdfURL else { continue }
            let request = PubMedPDFAvailability.request(for: url)
            XCTAssertEqual(request.url?.host, "pmc-oa-opendata.s3.amazonaws.com")
            XCTAssertNotEqual(request.url?.host, "pmc.ncbi.nlm.nih.gov")
        }
    }

    private func pdfURL(_ n: Int) -> URL {
        URL(string: "https://pmc-oa-opendata.s3.amazonaws.com/PMC\(100 + n).1/PMC\(100 + n).1.pdf")!
    }
}

/// A probe the test opens by hand: each check waits until it is released, and the test waits for a number of checks to
/// have started, so nothing here depends on the clock.
private actor ProbeGate {
    private(set) var started: [URL] = []
    private var held: [CheckedContinuation<Int, Never>] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var open = false

    func enter(_ url: URL) async -> Int {
        started.append(url)
        let ready = waiters.filter { started.count >= $0.count }
        waiters.removeAll { started.count >= $0.count }
        ready.forEach { $0.continuation.resume() }
        if open { return 206 }
        return await withCheckedContinuation { held.append($0) }
    }

    func waitForStarted(_ count: Int) async {
        if started.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func releaseOne() {
        guard !held.isEmpty else { return }
        held.removeFirst().resume(returning: 206)
    }

    func openAll() {
        open = true
        held.forEach { $0.resume(returning: 206) }
        held = []
    }
}

private actor AnswerLog {
    private(set) var probes = 0
    private(set) var answers: [(String, PDFAvailability?)] = []
    func probed() { probes += 1 }
    func answered(_ key: String, _ answer: PDFAvailability?) { answers.append((key, answer)) }
}
