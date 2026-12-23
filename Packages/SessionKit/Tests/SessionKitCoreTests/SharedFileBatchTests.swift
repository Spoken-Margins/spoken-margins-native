import Foundation
import XCTest
import ZIPFoundation
@testable import SessionKit
@testable import SessionKitPersistence
@testable import SessionKitEPUB

/// #6406: several files shared to Spoken Margins at once. Before, the share extension handed off the first file the walk
/// found and dropped the rest. Now `SharedFileShare` sees a several-file share, the extension copies each document into
/// one `SharedFileBatchFolder` batch, and the app imports the batch as a several-file pick from Files. Real temporary
/// folders and files throughout, and a real SQLite store for the pick import.
final class SharedFileBatchTests: XCTestCase {
    private var root: URL!
    private var folder: SharedFileBatchFolder!
    private var batchDirectory: URL {
        root.appendingPathComponent("group").appendingPathComponent(SharedFileBatchFolder.directoryName)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("shared-file-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = SharedFileBatchFolder(baseDirectory: root.appendingPathComponent("group"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A file as a provider hands it over: in its own temporary folder, often under a made-up name.
    private func provided(_ name: String, _ data: Data) throws -> URL {
        let directory = root.appendingPathComponent("provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func docx(_ name: String, paragraphs: [String]) throws -> URL {
        let body = paragraphs.map { "<w:p><w:r><w:t xml:space=\"preserve\">\($0)</w:t></w:r></w:p>" }.joined()
        let xml = Data("""
        <?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)</w:body></w:document>
        """.utf8)
        let directory = root.appendingPathComponent("provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        let archive = try Archive(url: url, accessMode: .create)
        try archive.addEntry(with: "word/document.xml", type: .file, uncompressedSize: Int64(xml.count)) { position, size in
            xml.subdata(in: Int(position)..<Int(position) + size)
        }
        return url
    }

    private let pdfBytes = Data("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n".utf8)

    // MARK: The issue's share: an assignment PDF and two Word readings from Files

    /// The share the issue names. Files hands each as its own attachment; the Word readings' suggested names have no
    /// extension, as Files often sends them. Every file must reach the app, in the order shared, under its own name, and
    /// the batch is what the app hands to the several-file pick import.
    func testThreeFilesSharedTogetherAllReachTheAppInOneBatch() async throws {
        let attachments = [
            SharedFileShare.Attachment(suggestedName: "Essay 2 assignment.pdf", typeExtensions: ["pdf"]),
            SharedFileShare.Attachment(suggestedName: "Week 3 reading", typeExtensions: ["docx"]),
            SharedFileShare.Attachment(suggestedName: "Week 4 reading", typeExtensions: ["docx"]),
        ]
        XCTAssertTrue(SharedFileShare.isSeveralFiles(attachments))
        let kinds = attachments.enumerated().map { SharedFileShare.kind(of: $0.element, index: $0.offset) }
        XCTAssertEqual(kinds, [
            .document(fileName: "Essay 2 assignment.pdf"),
            .document(fileName: "Week 3 reading.docx"),
            .document(fileName: "Week 4 reading.docx"),
        ])

        // The extension's side: each provider's temporary file, copied under the share's name.
        let sources = [
            try provided("tmp-1.pdf", pdfBytes),
            try docx("tmp-2.docx", paragraphs: ["Reading three.", "On the history of the margin note."]),
            try docx("tmp-3.docx", paragraphs: ["Reading four.", "On listening as reading."]),
        ]
        let writer = folder.begin()
        for (source, kind) in zip(sources, kinds) {
            guard case .document(let name) = kind else { return XCTFail("not a document") }
            try writer.add(from: source, fileName: name)
        }
        XCTAssertEqual(try folder.pending(), [], "nothing is visible to the app until the share commits")
        let id = try XCTUnwrap(try writer.commit())

        // The app's side.
        let pending = try folder.pending()
        XCTAssertEqual(pending.map(\.id), [id])
        let batch = try XCTUnwrap(pending.first)
        XCTAssertEqual(batch.fileURLs.map(\.lastPathComponent), ["Essay 2 assignment.pdf", "Week 3 reading.docx", "Week 4 reading.docx"])
        for (copy, source) in zip(batch.fileURLs, sources) {
            XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source), "the bytes are copied unread")
        }

        // The pick import the app runs on the batch: no file is a transcript, so all three go on, in order, to the document
        // import, as the same three picked in Files do.
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let picked = try await TranscriptPickImport.run(
            urls: batch.fileURLs, store: store, docxText: { try DocxPlainText.text(from: $0) })
        XCTAssertEqual(picked.passthrough, batch.fileURLs)
        XCTAssertTrue(picked.refusals.isEmpty)

        folder.delete(batch)
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: batchDirectory.path), [])
    }

    // MARK: Which shares are several files

    /// Neighbouring shares: only two or more files make a batch. A link with its page, text with a link, one file, or a
    /// file beside a picture keep today's one-item walk.
    func testOnlyTwoOrMoreFilesMakeASeveralFileShare() {
        typealias A = SharedFileShare.Attachment
        let cases: [(String, [A], Bool)] = [
            ("one PDF", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"])], false),
            ("Safari page", [A(suggestedName: nil, typeExtensions: ["plist"])], false),
            ("text and a link", [A(suggestedName: nil, typeExtensions: ["txt"]), A(suggestedName: nil, typeExtensions: [])], false),
            ("a PDF and its link", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"]), A(suggestedName: nil, typeExtensions: [])], false),
            ("a PDF and a photo", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"]), A(suggestedName: "IMG_1.jpeg", typeExtensions: ["jpeg"])], false),
            ("plain text with no name and a PDF", [A(suggestedName: nil, typeExtensions: ["txt"]), A(suggestedName: "a.pdf", typeExtensions: ["pdf"])], false),
            ("two PDFs", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"]), A(suggestedName: "b.pdf", typeExtensions: ["pdf"])], true),
            ("two named text files", [A(suggestedName: "a.txt", typeExtensions: ["txt"]), A(suggestedName: "notes.md", typeExtensions: [])], true),
            ("a PDF and an MP3", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"]), A(suggestedName: "talk", typeExtensions: ["m4a"], isAudioType: true)], true),
            ("a packet and a Word file", [A(suggestedName: "x.spokenmargins", typeExtensions: []), A(suggestedName: "b", typeExtensions: ["docx"])], true),
            ("two videos from Photos", [A(suggestedName: "IMG_1", typeExtensions: ["mp4"]), A(suggestedName: "IMG_2", typeExtensions: ["mov"])], false),
            ("two WAV recordings", [A(suggestedName: "a", typeExtensions: ["wav"], isAudioType: true), A(suggestedName: "b", typeExtensions: ["wav"], isAudioType: true)], false),
            ("a PDF and its link titled like the file", [A(suggestedName: "a.pdf", typeExtensions: ["pdf"]), A(suggestedName: "a.pdf", typeExtensions: [], hasFileData: false)], false),
            ("two files shared only by address", [A(suggestedName: "a.pdf", typeExtensions: [], hasFileData: false), A(suggestedName: "talk.m4a", typeExtensions: [], hasFileData: false)], false),
            ("two transcripts", [A(suggestedName: "a.vtt", typeExtensions: []), A(suggestedName: "b.SRT", typeExtensions: [])], true),
        ]
        for (label, attachments, expected) in cases {
            XCTAssertEqual(SharedFileShare.isSeveralFiles(attachments), expected, label)
        }
    }

    /// What each file is called, case, spaces, separators and lookalikes included.
    func testEachFileKeepsItsSharedNameAndItsType() {
        typealias A = SharedFileShare.Attachment
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "READING.PDF", typeExtensions: ["pdf"])), .document(fileName: "READING.PDF"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "  Week 3 / Part 2 ", typeExtensions: ["docx"])),
                       .document(fileName: "Week 3 - Part 2.docx"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "..hidden.pdf", typeExtensions: [])), .document(fileName: "hidden.pdf"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: nil, typeExtensions: ["pdf"]), index: 2), .document(fileName: "Shared file 3.pdf"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "Café notes", typeExtensions: ["pdf"])), .document(fileName: "Café notes.pdf"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "old.doc", typeExtensions: ["doc"])), .document(fileName: "old.doc"))
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "book.epub", typeExtensions: ["epub"])), .other)
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "pdf", typeExtensions: [])), .other, "a name that is only the word")
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "talk.m4b", typeExtensions: [])), .audio)
        XCTAssertEqual(SharedFileShare.kind(of: A(suggestedName: "x", typeExtensions: ["spokenmargins"])), .packet)
        let long = String(repeating: "a", count: 300)
        guard case .document(let name) = SharedFileShare.kind(of: A(suggestedName: long, typeExtensions: ["pdf"])) else {
            return XCTFail("a long name is still a document")
        }
        XCTAssertLessThanOrEqual(name.utf8.count, 200)
        XCTAssertTrue(name.hasSuffix(".pdf"))
        // The batch takes the files a pick from Files sends to its document import, less EPUB.
        XCTAssertEqual(SharedFileShare.audioExtensions, AddFromFilesPlan.audioExtensions)
        XCTAssertEqual(SharedFileShare.packetExtension, AddFromFilesPlan.packetExtension)
    }

    // MARK: The folder

    /// Files shares several files with no suggested name, so each was "Shared file N"; the loaded file's own name is kept
    /// (Test Desk on #6807: "Desk maps", "Desk rivers", "Desk bridges").
    func testSeveralFilesSharedWithoutSuggestedNamesKeepTheirOwnNames() throws {
        typealias A = SharedFileShare.Attachment
        let shared = [("Desk maps.pdf", ["pdf"]), ("Desk rivers.docx", ["docx"]), ("Desk bridges.docx", ["docx"])]
        let attachments = shared.map { A(suggestedName: nil, typeExtensions: $0.1) }
        XCTAssertTrue(SharedFileShare.isSeveralFiles(attachments))
        let writer = folder.begin()
        for (index, attachment) in attachments.enumerated() {
            guard case .document(let planned) = SharedFileShare.kind(of: attachment, index: index) else {
                return XCTFail("\(shared[index].0) is a document")
            }
            XCTAssertEqual(planned, "Shared file \(index + 1).\(shared[index].1[0])")
            let loaded = try provided(shared[index].0, pdfBytes)
            let name = SharedFileShare.documentFileName(planned: planned, attachment: attachment, loadedFileName: loaded.lastPathComponent)
            try writer.add(from: loaded, fileName: name)
        }
        _ = try writer.commit()
        XCTAssertEqual(try folder.pending().first?.fileURLs.map(\.lastPathComponent), shared.map(\.0))
    }

    /// The neighbours: a share that named its file keeps that name; a loaded name with no document extension takes the
    /// type's; a loaded name that is empty or only dots keeps the fallback.
    func testTheLoadedNameIsUsedOnlyWhenTheShareGaveNone() {
        typealias A = SharedFileShare.Attachment
        let unnamed = A(suggestedName: nil, typeExtensions: ["pdf"])
        func name(_ attachment: A, _ loaded: String?, planned: String = "Shared file 1.pdf") -> String {
            SharedFileShare.documentFileName(planned: planned, attachment: attachment, loadedFileName: loaded)
        }
        XCTAssertEqual(name(A(suggestedName: "Reading", typeExtensions: ["pdf"]), "tmp.pdf", planned: "Reading.pdf"), "Reading.pdf")
        XCTAssertEqual(name(A(suggestedName: "  ", typeExtensions: ["pdf"]), "Week 3.pdf"), "Week 3.pdf")
        XCTAssertEqual(name(unnamed, "Week 3"), "Week 3.pdf")
        XCTAssertEqual(name(unnamed, "Week 3.data"), "Week 3.pdf")
        XCTAssertEqual(name(unnamed, "Café notes.PDF"), "Café notes.PDF")
        XCTAssertEqual(name(unnamed, " ../Desk: maps.pdf "), "-Desk- maps.pdf")
        XCTAssertEqual(name(unnamed, nil), "Shared file 1.pdf")
        XCTAssertEqual(name(unnamed, ""), "Shared file 1.pdf")
        XCTAssertEqual(name(unnamed, "..."), "Shared file 1.pdf")
        XCTAssertEqual(name(unnamed, ".pdf"), "Shared file 1.pdf")
    }

    func testTwoFilesWithOneNameBothKeepIt() throws {
        let writer = folder.begin()
        try writer.add(from: try provided("1.pdf", pdfBytes), fileName: "Reading.pdf")
        try writer.add(from: try provided("2.pdf", pdfBytes + Data("x".utf8)), fileName: "Reading.pdf")
        try writer.commit()
        let batch = try XCTUnwrap(try folder.pending().first)
        XCTAssertEqual(batch.fileURLs.map(\.lastPathComponent), ["Reading.pdf", "Reading.pdf"])
        XCTAssertNotEqual(batch.fileURLs[0], batch.fileURLs[1])
    }

    func testAFileThatCantGoIsRefusedAndTheOthersStay() throws {
        let writer = folder.begin()
        XCTAssertThrowsError(try writer.add(from: try provided("e.pdf", Data()), fileName: "Empty.pdf")) {
            XCTAssertEqual($0 as? SharedFileBatchFolder.SaveError, .emptyFile)
        }
        XCTAssertThrowsError(try writer.add(from: try provided("p.jpeg", pdfBytes), fileName: "Photo.jpeg")) {
            XCTAssertEqual($0 as? SharedFileBatchFolder.SaveError, .unsupportedType)
        }
        XCTAssertThrowsError(try writer.add(from: root.appendingPathComponent("gone.pdf"), fileName: "Gone.pdf")) {
            XCTAssertEqual($0 as? SharedFileBatchFolder.SaveError, .couldNotCopy)
        }
        try writer.add(from: try provided("ok.pdf", pdfBytes), fileName: "Kept.pdf")
        try writer.commit()
        XCTAssertEqual(try folder.pending().first?.fileURLs.map(\.lastPathComponent), ["Kept.pdf"])
    }

    func testABatchWithNoFilesLeavesNothing() throws {
        XCTAssertNil(try folder.begin().commit())
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: batchDirectory.path)) ?? [], [])
    }

    /// A share killed mid-copy leaves a staged folder: never drained, swept after an hour, and a complete batch is kept.
    func testAKilledShareIsSweptAfterAnHourAndACompleteBatchIsKept() throws {
        let killed = folder.begin()
        try killed.add(from: try provided("a.pdf", pdfBytes), fileName: "a.pdf")
        let complete = folder.begin()
        try complete.add(from: try provided("b.pdf", pdfBytes), fileName: "b.pdf")
        try complete.commit()
        XCTAssertEqual(try folder.pending().count, 1)
        XCTAssertEqual(folder.sweepOrphans(now: Date().addingTimeInterval(60)), 0)
        XCTAssertEqual(folder.sweepOrphans(now: Date().addingTimeInterval(SharedFileBatchFolder.orphanLifetime + 60)), 1)
        XCTAssertEqual(try folder.pending().first?.fileURLs.map(\.lastPathComponent), ["b.pdf"])
    }

    func testABatchWhoseFilesAreGoneIsRemoved() throws {
        let writer = folder.begin()
        try writer.add(from: try provided("a.pdf", pdfBytes), fileName: "a.pdf")
        let id = try XCTUnwrap(try writer.commit())
        try FileManager.default.removeItem(at: batchDirectory.appendingPathComponent(id))
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: batchDirectory.appendingPathComponent("\(id).json").path))
    }

    // MARK: The share card's words

    func testTheShareCardSaysHowManyWentAndWhatDidnt() {
        XCTAssertEqual(SharedFileShare.sentText(sent: 3, failedNames: [], others: 0), "Sent 3 files to Spoken Margins.")
        XCTAssertEqual(SharedFileShare.sentText(sent: 1, failedNames: ["Week 4 reading"], others: 0),
                       "Sent 1 file to Spoken Margins. Week 4 reading couldn't be copied.")
        XCTAssertEqual(SharedFileShare.sentText(sent: 2, failedNames: ["a", "b"], others: 1),
                       "Sent 2 files to Spoken Margins. a and 1 more couldn't be copied. 1 other thing in the share wasn't added.")
        XCTAssertEqual(SharedFileShare.sentText(sent: 2, failedNames: [], others: 2),
                       "Sent 2 files to Spoken Margins. 2 other things in the share weren't added.")
        XCTAssertNil(SharedFileShare.sentText(sent: 0, failedNames: ["a", "b"], others: 0))
    }

    /// The import's banner after a shared batch lands offers Keep together for two or more (Design update on #6406).
    func testKeepTogetherIsOfferedForTwoOrMore() {
        XCTAssertFalse(SharedFileShare.offersKeepTogether(addedCount: 0))
        XCTAssertFalse(SharedFileShare.offersKeepTogether(addedCount: 1))
        XCTAssertTrue(SharedFileShare.offersKeepTogether(addedCount: 2))
    }

    /// The shared batch's banner says "Added N files you shared." and keeps the import's own news after it (audit on 90c40c5).
    func testTheBannerSaysTheFilesWereSharedAndKeepsWhatFailed() {
        let rows: [(String, String)] = [
            ("Imported 3 source files.", "Added 3 files you shared."),
            ("Imported 1 source file.", "Added 1 file you shared."),
            ("Imported 2 source files. 1 already in your Library.", "Added 2 files you shared. 1 already in your Library."),
            ("Imported 2 source files. 1 failed.", "Added 2 files you shared. 1 failed."),
            ("Imported 3 files.", "Added 3 files you shared."),
            ("Imported 2 files. 1 couldn't be added: Notes.", "Added 2 files you shared. 1 couldn't be added: Notes."),
            // Nothing added, all already here, or one file's own banner: unchanged.
            ("No files were added. 2 couldn't be added: A, B.", "No files were added. 2 couldn't be added: A, B."),
            ("3 already in your Library.", "3 already in your Library."),
            ("Added Desk maps to Library.", "Added Desk maps to Library."),
            ("", ""),
            // A title that merely contains the words is not an opening.
            ("Re-Imported 3 files.", "Re-Imported 3 files."),
        ]
        for (words, expected) in rows {
            XCTAssertEqual(SharedFileShare.bannerWords(importWords: words), expected, words)
        }
        // The transcript path's number counts files already in the Library; the banner counts only the new ones.
        XCTAssertEqual(SharedFileShare.bannerWords(importWords: "Imported 2 files.", addedCount: 1), "Added 1 file you shared.")
        XCTAssertEqual(SharedFileShare.bannerWords(importWords: "Imported 2 files.", addedCount: 0), "Imported 2 files.")
    }

    /// Keep together joins the import's own banner, so its words (counts, failures) stay and one banner shows. It never
    /// joins a banner that already has a button or Retry, nor an older banner that refused the import's report (review).
    func testKeepTogetherJoinsOnlyTheImportsOwnBanner() {
        let words = "Imported 3 source files."
        XCTAssertTrue(FeedbackBannerPolicy.mayTakeButton(
            kind: .success, message: words, offersRetry: false, offersAction: false, reported: (words, nil)))
        // Two added, one refused: the import's failure banner names it and still takes the button.
        let refused = "Added 2 files. Couldn't add Notes."
        XCTAssertTrue(FeedbackBannerPolicy.mayTakeButton(
            kind: .error, message: refused, offersRetry: false, offersAction: false, reported: ("Error", refused)))
        XCTAssertFalse(FeedbackBannerPolicy.mayTakeButton(
            kind: .success, message: words, offersRetry: false, offersAction: true, reported: (words, nil)))
        XCTAssertFalse(FeedbackBannerPolicy.mayTakeButton(
            kind: .error, message: "Download failed", offersRetry: true, offersAction: false, reported: ("Error", "Download failed")))
        // An older banner kept the screen: it says something else than the import reported.
        XCTAssertFalse(FeedbackBannerPolicy.mayTakeButton(
            kind: .success, message: "Saved to Margins.", offersRetry: false, offersAction: false, reported: (words, nil)))
        XCTAssertFalse(FeedbackBannerPolicy.mayTakeButton(
            kind: .error, message: "Old error", offersRetry: false, offersAction: false, reported: (words, "Something else")))
    }

    /// A file named by `kind` (with the extension the type gave it) is called by its title on the card, as the app titles
    /// the item; audit on 476d11e.
    func testAFileThatCouldntBeCopiedIsCalledByItsTitle() {
        guard case .document(let name) = SharedFileShare.kind(
            of: SharedFileShare.Attachment(suggestedName: "Week 4 reading", typeExtensions: ["docx"]), index: 2) else {
            return XCTFail("a Word reading is a document")
        }
        XCTAssertEqual(SharedFileShare.sentText(sent: 2, failedNames: [SharedFileShare.shownName(name)], others: 0),
                       "Sent 2 files to Spoken Margins. Week 4 reading couldn't be copied.")
        XCTAssertEqual(SharedFileShare.shownName("talk.m4a"), "talk")
        XCTAssertEqual(SharedFileShare.shownName(".pdf"), ".pdf")
        XCTAssertEqual(SharedFileShare.shownName("Notes v2.final.md"), "Notes v2.final")
    }
}
