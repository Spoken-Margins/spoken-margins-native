import Foundation
import SQLite3
import XCTest
@testable import SessionKit
import SessionKitEPUB
import SessionKitPersistence
import SessionKitTestInputs

/// #6407: a picked folder brings in its Word files, and a folder record holding one still opens in the last shipped build.
final class LibraryFolderWordMemberTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folder-word-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func copyFixture(_ fixture: String, as name: String) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try TestInputs.url(.contracts, "fixtures/word/\(fixture)"), to: url)
    }

    private func write(_ name: String, _ text: String = "x") throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
    }

    // MARK: The walk

    /// The course folder of the ask: a real .docx, beside a PDF and a picture.
    func testAWordFileInAFolderIsAMemberNotASkippedFile() throws {
        try copyFixture("plain-paragraphs.docx", as: "Week 2/Reading notes.docx")
        try copyFixture("headings-and-lists.docx", as: "Essay prompt.DOCX")
        try write("Syllabus.pdf")
        try write("photo.png")
        let result = LibraryFolderWalk.walk(root)
        XCTAssertEqual(result.members.map(\.key), ["Essay prompt.DOCX", "Syllabus.pdf", "Week 2/Reading notes.docx"])
        let kinds = Dictionary(uniqueKeysWithValues: result.members.map { ($0.key, $0.kind) })
        XCTAssertEqual(kinds["Week 2/Reading notes.docx"], .word)
        XCTAssertEqual(kinds["Essay prompt.DOCX"], .word, "the extension is read in any case")
        let word = try XCTUnwrap(result.members.first { $0.key == "Week 2/Reading notes.docx" })
        XCTAssertNotNil(word.sha256, "hashed like any file, so a changed copy is told from the same one")
        XCTAssertGreaterThan(word.size, 0)
        XCTAssertEqual(result.skippedOtherCount, 1, "only the picture is counted")
        XCTAssertTrue(result.notAdded.isEmpty)
    }

    func testAnOldWordFileIsNamedWithTheFixNotCountedWithThePictures() throws {
        try write("Old handout.doc")
        try write(".Older notes.doc.icloud", "stub")
        let result = LibraryFolderWalk.walk(root)
        XCTAssertTrue(result.members.isEmpty)
        XCTAssertEqual(result.skippedOtherCount, 0)
        XCTAssertEqual(Set(result.notAdded.map(\.name)), ["Old handout.doc", "Older notes.doc"])
        XCTAssertEqual(Set(result.notAdded.map(\.reason)), [LibraryFolderWalk.oldWordReason])
    }

    func testAWordFileNotYetDownloadedIsAMemberUnderItsRealName() throws {
        try write(".Reading.docx.icloud", "stub")
        let result = LibraryFolderWalk.walk(root)
        XCTAssertEqual(result.members.map(\.key), ["Reading.docx"])
        XCTAssertEqual(result.members.first?.kind, .word)
        XCTAssertEqual(result.members.first?.isNotDownloaded, true)
    }

    /// The walk and the importer a folder member goes through (`importCollectionDocument`, the same reader as a single
    /// pick) agree: every Word member is a file the Word reader takes and reads into an item with text, and the one Word
    /// extension the reader only refuses (`.doc`) never becomes a member.
    func testEveryWordMemberIsReadIntoAnItemTheWayASinglePickIs() throws {
        try copyFixture("plain-paragraphs.docx", as: "Reading.docx")
        try copyFixture("headings-and-lists.docx", as: "Unit 1/Essay prompt.docx")
        try write("Old.doc")
        let result = LibraryFolderWalk.walk(root)
        let words = result.members.filter { $0.kind == .word }
        XCTAssertEqual(words.count, 2)
        for member in words {
            let url = try XCTUnwrap(member.url)
            XCTAssertTrue(WordDocumentImport.handles(url), member.key)
            let read = try WordDocumentImport.read(url: url)
            let prepared = try SourceFileItemBuilder.prepare(read.imported, fileURL: url, itemId: "i-\(member.key)", createdAt: now)
            XCTAssertFalse((prepared.item.text ?? "").isEmpty, member.key)
        }
        for ext in WordDocumentImport.fileExtensions {
            try write("probe.\(ext)")
        }
        let probe = LibraryFolderWalk.walk(root)
        XCTAssertEqual(probe.members.filter { $0.key.hasPrefix("probe.") }.map(\.key), ["probe.docx"])
        XCTAssertEqual(probe.notAdded.filter { $0.key.hasPrefix("probe.") }.map(\.key), ["probe.doc"])
    }

    // MARK: The merge

    func testAWordMemberGetsItsItemIDBeforeItIsImported() {
        let walked = LibraryFolderWalk.Member(
            key: "a.docx", kind: .word, size: 10, sha256: "w", url: URL(fileURLWithPath: "/tmp/a.docx"), address: nil,
            title: nil, isNotDownloaded: false)
        let walk = LibraryFolderWalk.Result(members: [walked], notAdded: [], skippedOtherCount: 0, filesCapped: false,
                                            entriesCapped: false, hasDeeperFolders: false)
        let result = LibraryFolderMerge.merge(walk: walk, pickedPath: "/x", bookmark: nil, source: .files, existing: nil,
                                              folderID: "folder", now: now, makeItemID: { "item-1" })
        XCTAssertEqual(result.record.members.map(\.kind), [.word])
        XCTAssertEqual(result.record.members.map(\.itemID), ["item-1"])
        XCTAssertEqual(result.jobs.map(\.itemID), ["item-1"])
    }

    // MARK: The stored record

    private func record(_ members: [LibraryFolderRecord.Member]) -> LibraryFolderRecord {
        LibraryFolderRecord(id: "folder", sourcePath: "/x/Course", importedAt: now, skippedOtherCount: 1, members: members)
    }

    private var wordMember: LibraryFolderRecord.Member {
        .init(key: "Reading.docx", kind: .word, name: "Reading.docx", sha256: "w", itemID: "i-word", addedAt: now, state: .added)
    }

    private var pdfMember: LibraryFolderRecord.Member {
        .init(key: "Syllabus.pdf", kind: .pdf, name: "Syllabus.pdf", sha256: "p", itemID: "i-pdf", addedAt: now, state: .added)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func testAWordMemberIsWrittenAsTextWithItsKindBeside() throws {
        let data = try Self.encoder().encode(wordMember)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["kind"] as? String, "text")
        XCTAssertEqual(object["fileKind"] as? String, "word")
        let pdf = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.encoder().encode(pdfMember)) as? [String: Any])
        XCTAssertNil(pdf["fileKind"], "a kind every build knows is written as before")
        XCTAssertEqual(try Self.decoder().decode(LibraryFolderRecord.Member.self, from: data), wordMember)
    }

    /// Done when 2: the last shipped build opens a Library whose folder record holds a Word member. The record is saved by
    /// this build's store and its stored bytes decoded with the members as the shipped builds define them (`ShippedRecord`).
    func testTheLastShippedBuildDecodesAStoredRecordWithAWordMember() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "folder-word-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        try store.saveItemCollection(ItemCollection(id: "folder", name: "Course", itemIDs: ["i-pdf", "i-word"], createdAt: now))
        try store.saveLibraryFolder(record([pdfMember, wordMember]))
        let payload = try XCTUnwrap(Self.storedPayload(atPath: path, id: "folder"))

        let old = try Self.decoder().decode(ShippedRecord.self, from: Data(payload.utf8))
        XCTAssertEqual(old.members.map(\.key), ["Syllabus.pdf", "Reading.docx"])
        XCTAssertEqual(old.members.map(\.kind), [.pdf, .text])
        XCTAssertEqual(old.members.map(\.itemID), ["i-pdf", "i-word"], "it still knows which item stands for the file")

        XCTAssertEqual(try store.loadLibraryFolders().first?.members.map(\.kind), [.pdf, .word])
        XCTAssertEqual(try store.quarantinedRecordCount(), 0)
    }

    /// Why the kind is never written as "word": the shipped build's decode of the whole record would fail, and its store
    /// sets a record it can't decode aside as corrupt, losing the folder's states and hashes.
    func testAKindTheShippedBuildDoesNotKnowWouldFailItsDecode() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.encoder().encode(record([wordMember]))) as? [String: Any])
        var members = try XCTUnwrap(object["members"] as? [[String: Any]])
        members[0]["kind"] = "word"
        object["members"] = members
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try Self.decoder().decode(ShippedRecord.self, from: data))
    }

    /// The shipped build saves a record again without `fileKind`: the Word member reads back as text, and nothing else moves.
    func testARecordSavedAgainByTheShippedBuildReadsBackItsWordMemberAsText() throws {
        let stored = try Self.encoder().encode(record([wordMember]))
        let resaved = try Self.encoder().encode(try Self.decoder().decode(ShippedRecord.self, from: stored))
        let read = try Self.decoder().decode(LibraryFolderRecord.self, from: resaved)
        XCTAssertEqual(read.members.first?.kind, .text)
        XCTAssertEqual(read.members.first?.itemID, "i-word")
        XCTAssertEqual(read.members.first?.state, .added)
    }

    /// A kind from a build after this one is read as its stored kind and written back unchanged.
    func testAFileKindFromALaterBuildIsKeptOnASave() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.encoder().encode(pdfMember)) as? [String: Any])
        object["fileKind"] = "slides"
        let member = try Self.decoder().decode(LibraryFolderRecord.Member.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(member.kind, .pdf)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.encoder().encode(member)) as? [String: Any])
        XCTAssertEqual(again["fileKind"] as? String, "slides")
        XCTAssertEqual(again["kind"] as? String, "pdf")
    }

    func testARecordWrittenBeforeThisChangeReadsTheSame() throws {
        let stored = try Self.encoder().encode(ShippedRecord(
            id: "folder", sourcePath: "/x", bookmark: nil, source: .files, importedAt: now, trashedAt: nil, skippedOtherCount: 2,
            adoptedCount: 0, capped: false, notAdded: [],
            members: [.init(key: "a.md", kind: .markdown, name: "a.md", sha256: "m", address: nil, itemID: "i", addedAt: now,
                            state: .failed, reason: "Couldn't be opened", retryable: true, updatedCopyOf: nil)]))
        let read = try Self.decoder().decode(LibraryFolderRecord.self, from: stored)
        XCTAssertEqual(read.members, [LibraryFolderRecord.Member(
            key: "a.md", kind: .markdown, name: "a.md", sha256: "m", itemID: "i", addedAt: now, state: .failed,
            reason: "Couldn't be opened", retryable: true)])
        XCTAssertEqual(read.skippedOtherCount, 2)
    }

    private static func storedPayload(atPath path: String, id: String) throws -> String? {
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            throw NSError(domain: "LibraryFolderWordMemberTests", code: 1)
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let sql = "SELECT payload FROM records WHERE kind = 'library_folder' AND id = ?;"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw NSError(domain: "LibraryFolderWordMemberTests", code: 2)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }
}

/// `LibraryFolderRecord` as every build from #3769 to #6407 defined it, the owner's TestFlight builds included (checked
/// at `owner-testflight/0.1-build-38.11`), with the synthesized coding they used. Every part is pinned here, so a later
/// change to the current types can't make this test agree with them by accident.
private struct ShippedRecord: Codable {
    enum Kind: String, Codable { case pdf, text, markdown, epub, audio, edition, link }
    enum MemberState: String, Codable { case adding, added, failed, removed }
    enum Source: Codable {
        case files
        case quickFolder(name: String)
    }
    struct NotAdded: Codable {
        var key: String
        var name: String
        var reason: String
    }

    struct Member: Codable {
        var key: String
        var kind: Kind
        var name: String
        var sha256: String?
        var address: String?
        var itemID: String?
        var addedAt: Date
        var state: MemberState
        var reason: String?
        var retryable: Bool
        var updatedCopyOf: String?
    }

    let id: String
    var sourcePath: String
    var bookmark: Data?
    var source: Source
    var importedAt: Date
    var trashedAt: Date?
    var skippedOtherCount: Int
    var adoptedCount: Int
    var capped: Bool
    var notAdded: [NotAdded]
    var members: [Member]
}
