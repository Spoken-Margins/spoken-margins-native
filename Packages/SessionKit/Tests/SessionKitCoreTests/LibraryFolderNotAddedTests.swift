import Foundation
import XCTest
@testable import SessionKit

/// #6518: a folder import names every file it didn't add. A file with a fix gets a "Not added" row with the fix; a
/// picture or another file with nothing to fix is named in a folded "left out" line. Real temporary folders.
final class LibraryFolderNotAddedTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var counter = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folder-not-added-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ text: String = "x") throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// The student's course folder from the Design's test 1.
    private func writeCourseFolder() throws {
        try write("Syllabus.pdf", "syllabus")
        try write("Reading notes.docx", "notes")
        try write("Old handout.doc", "old")
        try write("Week 3 slides.pages", "slides")
        try write("notes.rtf", "rtf")
        try write("diagram.png", "png")
        try write("IMG_0412.HEIC", "heic")
        try write("budget.xlsx", "xlsx")
        try write(".DS_Store", "ds")
    }

    private func start(_ walk: LibraryFolderWalk.Result, folders: [LibraryFolderRecord] = [],
                       collections: [ItemCollection] = []) -> LibraryCollectionImport.Start {
        LibraryCollectionImport.start(
            walk: walk, pickedPath: LibraryFolderRecord.standardizedPath(of: root), bookmark: nil, name: "Course",
            folders: folders, collections: collections, otherNames: [], now: now, collectionID: "collection-course",
            makeItemID: { self.counter += 1; return "item-\(self.counter)" })
    }

    // MARK: 1. The walk sorts every skipped file

    func testACourseFolderNamesEveryFileItSkippedWithItsFixOrItsGroup() throws {
        try writeCourseFolder()
        let walk = LibraryFolderWalk.walk(root)

        XCTAssertEqual(walk.members.map(\.key), ["Reading notes.docx", "Syllabus.pdf"])
        XCTAssertEqual(Set(walk.notAdded.map(\.name)), ["Old handout.doc", "Week 3 slides.pages", "notes.rtf"],
                       "a file with a fix is a Not added row (the .pages was only counted before #6518)")
        let reasons = Dictionary(uniqueKeysWithValues: walk.notAdded.map { ($0.name, $0.reason) })
        XCTAssertEqual(reasons["Old handout.doc"], LibraryFolderWalk.oldWordReason)
        XCTAssertEqual(reasons["Week 3 slides.pages"], "Pages file: in Pages, export it as PDF or Word (.docx)")
        XCTAssertEqual(reasons["notes.rtf"], "Rich text file: save it as Word (.docx) or PDF")
        XCTAssertEqual(Set(walk.leftOut.map(\.name)), ["diagram.png", "IMG_0412.HEIC", "budget.xlsx"],
                       "pictures and other files are named, not only counted")
        XCTAssertEqual(walk.skippedOtherCount, walk.leftOut.count, "an older build reads the same count as before")
        XCTAssertFalse((walk.notAdded + walk.leftOut).contains { $0.name == ".DS_Store" }, "hidden files stay silent")
    }

    // MARK: 2. The reasons table

    func testEveryRowOfTheReasonsTableInAnyCase() throws {
        let table: [(String, String?)] = [
            ("doc", LibraryFolderWalk.oldWordReason),
            ("pages", LibraryFolderSkip.pagesReason),
            ("rtf", LibraryFolderSkip.richTextReason), ("rtfd", LibraryFolderSkip.richTextReason), ("odt", LibraryFolderSkip.richTextReason),
            ("key", LibraryFolderSkip.slidesReason), ("ppt", LibraryFolderSkip.slidesReason),
            ("pptx", LibraryFolderSkip.slidesReason), ("odp", LibraryFolderSkip.slidesReason),
            ("vtt", LibraryFolderSkip.transcriptReason), ("srt", LibraryFolderSkip.transcriptReason),
            ("html", LibraryFolderSkip.webPageReason), ("htm", LibraryFolderSkip.webPageReason),
            ("webarchive", LibraryFolderSkip.webPageReason),
            ("wav", LibraryFolderSkip.audioReason), ("aif", LibraryFolderSkip.audioReason), ("aiff", LibraryFolderSkip.audioReason),
            ("aac", LibraryFolderSkip.audioReason), ("flac", LibraryFolderSkip.audioReason), ("ogg", LibraryFolderSkip.audioReason),
            ("opus", LibraryFolderSkip.audioReason), ("caf", LibraryFolderSkip.audioReason),
            // Added, or left out: no fix.
            ("pdf", nil), ("docx", nil), ("mp3", nil), ("json", nil), ("png", nil), ("xlsx", nil), ("", nil),
        ]
        for (ext, reason) in table {
            XCTAssertEqual(LibraryFolderSkip.reason(forExtension: ext), reason, ext)
            XCTAssertEqual(LibraryFolderSkip.reason(forExtension: ext.uppercased()), reason, ext.uppercased())
        }
        for picture in ["a.jpg", "a.JPEG", "a.png", "a.heic", "a.HEIF", "a.gif", "a.tif", "a.tiff", "a.webp", "a.bmp", "a.svg"] {
            XCTAssertEqual(LibraryFolderSkip.leftOutGroup(ofName: picture), .pictures, picture)
        }
        for other in ["budget.xlsx", "sheet.numbers", "data.csv", "movie.mov", "archive.zip", "README", "v1.2.png.bak"] {
            XCTAssertEqual(LibraryFolderSkip.leftOutGroup(ofName: other), .others, other)
        }
    }

    func testNamesInMixedCaseWithTwoDotsWithNoExtensionAndDecomposedAreSortedByTheirLastExtension() throws {
        try write("Handout.DOC")
        try write("x.Pages")
        try write("v1.2.pages")
        try write("README")
        try write("Re\u{0301}sume\u{0301}.pages")
        let walk = LibraryFolderWalk.walk(root)
        XCTAssertEqual(Set(walk.notAdded.map(\.name)), ["Handout.DOC", "x.Pages", "v1.2.pages", "Re\u{0301}sume\u{0301}.pages"])
        XCTAssertTrue(walk.notAdded.contains { $0.key == "Résumé.pages" }, "the key is the composed name, as for members")
        XCTAssertEqual(walk.leftOut.map(\.name), ["README"], "no extension: left out with the other files")
        XCTAssertEqual(LibraryFolderSkip.leftOutGroup(ofName: "README"), .others)
    }

    // MARK: 3. Saving and the banner

    func testANewFolderWithOnlyFilesToFixIsSavedAndOneOfOnlyPicturesIsNot() throws {
        try write("Week 3 slides.pages")
        let pagesOnly = start(LibraryFolderWalk.walk(root))
        XCTAssertTrue(pagesOnly.jobs.isEmpty)
        XCTAssertTrue(LibraryCollectionImport.savesCollection(pagesOnly), "its collection is where the row is read")

        try FileManager.default.removeItem(at: root.appendingPathComponent("Week 3 slides.pages"))
        try write("diagram.png")
        let picturesOnly = start(LibraryFolderWalk.walk(root))
        XCTAssertEqual(picturesOnly.record.leftOut.map(\.name), ["diagram.png"])
        XCTAssertFalse(LibraryCollectionImport.savesCollection(picturesOnly), "nothing to fix, nothing to listen to: no collection")
        XCTAssertEqual(LibraryCollectionImport.summary(name: "Course", isNew: true, added: 0, failed: 0, notAdded: 0).message,
                       "There's nothing in “Course” the app can add.")
    }

    func testAFileWithAHashInItsNameOrFolderStillSavesItsCollection() throws {
        try write("Unit #2/Lecture #3.pptx")
        let begun = start(LibraryFolderWalk.walk(root))
        XCTAssertEqual(begun.record.notAdded.map(\.key), ["Unit #2/Lecture #3.pptx"])
        XCTAssertTrue(LibraryCollectionImport.savesCollection(begun), "a # in a name is not a link list's entry")
    }

    func testTheBannerSaysNotAddedLikeTheHeader() {
        XCTAssertEqual(LibraryCollectionImport.summary(name: "Course", isNew: true, added: 2, failed: 0, notAdded: 2),
                       .init(message: "Made “Course” with 2 items. 2 not added.", kind: .warning))
    }

    // MARK: 4. The screen's group

    func testTheCollectionShowsEachFileToFixCountedAndTheLeftOutGroupsNamed() throws {
        try writeCourseFolder()
        var begun = start(LibraryFolderWalk.walk(root))
        // The .docx fails on import: a failed member comes first in the group.
        let docx = try XCTUnwrap(begun.jobs.first { $0.memberKey == "Reading notes.docx" })
        LibraryCollectionImport.settle(docx, outcome: .failed(reason: "The file is damaged.", retryable: true),
                                       record: &begun.record, collection: &begun.collection, now: now)
        let pdf = try XCTUnwrap(begun.jobs.first { $0.memberKey == "Syllabus.pdf" })
        LibraryCollectionImport.settle(pdf, outcome: .added(itemID: try XCTUnwrap(pdf.itemID)),
                                       record: &begun.record, collection: &begun.collection, now: now)

        let progress = LibraryCollectionProgress(collection: begun.collection, imported: begun.record, rows: [:])
        XCTAssertEqual(progress.notAddedRows.map(\.name), ["Reading notes.docx"] + begun.record.notAdded.map(\.name),
                       "failed members first, then the walk's rows in its order")
        XCTAssertEqual(progress.notAddedRows.first?.reason, "The file is damaged.")
        XCTAssertEqual(progress.notAddedCount, 4, "the header's count is the group's warning rows")
        XCTAssertEqual(progress.notAddedCount, progress.notAddedRows.count)
        XCTAssertEqual(progress.leftOutGroups.map(\.title), ["2 pictures left out", "1 other file left out"])
        XCTAssertEqual(progress.leftOutGroups.first?.names.sorted(), ["IMG_0412.HEIC", "diagram.png"])
        XCTAssertEqual(progress.leftOutGroups.first?.detail, "Nothing to listen to in a picture.")
        XCTAssertEqual(progress.leftOutGroups.last?.detail, "Not a kind of file the app reads.")
        XCTAssertTrue(progress.leftOutGroups.allSatisfy(\.canOpen))
        XCTAssertEqual(progress.notAddedFooter, .chooseFolderAgain)
        XCTAssertTrue(progress.showsNotAddedGroup)
        XCTAssertTrue(progress.detailLine.hasSuffix(LibraryCollectionProgress.notAddedWords(4)),
                      "the count ends the header line, where the screen makes it the way to the group")
        let old = try XCTUnwrap(progress.notAddedRows.first { $0.name == "Old handout.doc" })
        XCTAssertEqual(old.accessibilityLabel, "Old handout.doc, not added. Older Word file: save it as .docx in Word or Pages.")
    }

    /// Done when 3: a skipped file with no row in the group fails here.
    func testEveryFileTheWalkDidNotAddHasARowOrANameInAGroup() throws {
        try writeCourseFolder()
        try write("Sub/talk.wav")
        try write("Sub/page.html")
        try write("Sub/photo.webp")
        let begun = start(LibraryFolderWalk.walk(root))
        let progress = LibraryCollectionProgress(collection: begun.collection, imported: begun.record, rows: [:])
        let shown = Set(progress.notAddedRows.map(\.name) + progress.leftOutGroups.flatMap(\.names))
        let onDisk = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .filter { !$0.hasPrefix(".") && !$0.contains("/.") }
            .map { ($0 as NSString).lastPathComponent }
            .filter { !["Sub"].contains($0) }
        let added = Set(begun.jobs.map { ($0.memberKey as NSString).lastPathComponent })
        for name in onDisk where !added.contains(name) {
            XCTAssertTrue(shown.contains(name), "\(name) was skipped but has no row")
        }
    }

    func testWhileImportingAndWithNothingSkippedThereIsNoGroup() throws {
        try write("Syllabus.pdf")
        let begun = start(LibraryFolderWalk.walk(root))
        let importing = LibraryCollectionProgress(collection: begun.collection, imported: begun.record, rows: [:])
        XCTAssertFalse(importing.showsNotAddedGroup, "nothing skipped")
        try write("Old handout.doc")
        let withSkip = start(LibraryFolderWalk.walk(root))
        let stillAdding = LibraryCollectionProgress(collection: withSkip.collection, imported: withSkip.record, rows: [:])
        XCTAssertTrue(stillAdding.isImporting)
        XCTAssertFalse(stillAdding.showsNotAddedGroup, "hidden while the import runs")
    }

    func testALinkListAndAQuickFolderSayHowToFixWithoutTheButton() {
        let list = LinkListFile(title: "Week", entries: [.init(url: "https://example.com/a", title: "A")],
                                skipped: [.init(position: 2, text: "nope", reason: "Not a link")])
        let walk = LibraryFolderWalk.linkList(list, named: "week.json")
        let listStart = LibraryCollectionImport.start(
            walk: walk, pickedPath: "/tmp/In/week.json", bookmark: nil, name: "Week", folders: [], collections: [],
            otherNames: [], now: now, collectionID: "c-list", makeItemID: { "x" })
        let listProgress = LibraryCollectionProgress(
            collection: listStart.collection, imported: settledAll(listStart), rows: [:])
        XCTAssertEqual(listProgress.notAddedFooter, .linkList)
        XCTAssertFalse(listProgress.notAddedFooter?.offersChooseAgain ?? true)
        XCTAssertEqual(listProgress.notAddedFooter?.note, "Fix the list and add it again.")

        var quick = LibraryFolderRecord(id: "c-q", sourcePath: "/q/Sub", source: .quickFolder(name: "Inbox"), importedAt: now,
                                        notAdded: [.init(key: "a.doc", name: "a.doc", reason: LibraryFolderWalk.oldWordReason)])
        quick.members = []
        let quickProgress = LibraryCollectionProgress(
            collection: ItemCollection(id: "c-q", name: "Sub", createdAt: now), imported: quick, rows: [:])
        XCTAssertEqual(quickProgress.notAddedFooter, .quickFolder)
        XCTAssertEqual(quickProgress.notAddedFooter?.note, "Fixed a file? Save it in the Quick Folder again.")
    }

    private func settledAll(_ begun: LibraryCollectionImport.Start) -> LibraryFolderRecord {
        var record = begun.record
        var collection = begun.collection
        for job in begun.jobs {
            LibraryCollectionImport.settle(job, outcome: .added(itemID: "i-\(job.memberKey)"), record: &record, collection: &collection, now: now)
        }
        return record
    }

    // MARK: 5. The stored record

    func testARecordFromBeforeThisBuildDecodesAndShowsOneCountedLine() throws {
        let json = """
        {"id":"c1","sourcePath":"/Course","source":{"files":{}},"importedAt":0,"skippedOtherCount":3,"adoptedCount":0,
         "capped":false,"notAdded":[{"key":"Old handout.doc","name":"Old handout.doc","reason":"Older Word file: save it as .docx in Word or Pages"}],
         "members":[]}
        """
        let record = try JSONDecoder().decode(LibraryFolderRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.leftOut, [])
        let progress = LibraryCollectionProgress(
            collection: ItemCollection(id: "c1", name: "Course", createdAt: now), imported: record, rows: [:])
        XCTAssertEqual(progress.notAddedRows.map(\.name), ["Old handout.doc"])
        XCTAssertEqual(progress.leftOutGroups.map(\.title), ["3 other files left out"])
        XCTAssertEqual(progress.leftOutGroups.first?.canOpen, false, "no names to open")
        XCTAssertNil(progress.leftOutGroups.first?.detail)

        var one = record
        one.skippedOtherCount = 1
        XCTAssertEqual(LibraryCollectionProgress(
            collection: ItemCollection(id: "c1", name: "Course", createdAt: now), imported: one, rows: [:]).leftOutGroups.map(\.title),
                       ["1 other file left out"])
    }

    func testLeftOutRoundTripsAndIsNotWrittenWhenEmpty() throws {
        try writeCourseFolder()
        let record = start(LibraryFolderWalk.walk(root)).record
        XCTAssertEqual(record.leftOut.count, 3)
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(LibraryFolderRecord.self, from: data), record)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((object["leftOut"] as? [Any])?.count, 3)
        XCTAssertEqual(object["skippedOtherCount"] as? Int, 3, "an older build still reads the count")

        var empty = record
        empty.leftOut = []
        let emptyObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(empty)) as? [String: Any])
        XCTAssertNil(emptyObject["leftOut"], "no key when there is nothing left out")
    }

    /// The shape a build before #6518 decodes: every key it requires is there, and it ignores `leftOut`.
    func testAnOlderBuildsDecoderReadsTheNewRecord() throws {
        struct ShippedRecord: Decodable {
            struct NotAdded: Decodable { var key: String; var name: String; var reason: String }
            var id: String
            var sourcePath: String
            var importedAt: Date
            var skippedOtherCount: Int
            var adoptedCount: Int
            var capped: Bool
            var notAdded: [NotAdded]
        }
        try writeCourseFolder()
        let record = start(LibraryFolderWalk.walk(root)).record
        let shipped = try JSONDecoder().decode(ShippedRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(shipped.skippedOtherCount, 3)
        XCTAssertEqual(shipped.notAdded.count, 3)
    }

    // MARK: 6. Fixing a file and picking the folder again

    func testAFixedFileJoinsOnTheNextPickAndItsRowGoes() throws {
        try writeCourseFolder()
        var first = start(LibraryFolderWalk.walk(root))
        for job in first.jobs {
            LibraryCollectionImport.settle(job, outcome: .added(itemID: try XCTUnwrap(job.itemID)),
                                           record: &first.record, collection: &first.collection, now: now)
        }
        XCTAssertTrue(first.record.notAdded.contains { $0.name == "Week 3 slides.pages" })

        try FileManager.default.removeItem(at: root.appendingPathComponent("Week 3 slides.pages"))
        try write("Week 3 slides.pdf", "slides as pdf")
        let again = start(LibraryFolderWalk.walk(root), folders: [first.record], collections: [first.collection])
        XCTAssertFalse(again.isNew)
        XCTAssertEqual(again.jobs.map(\.memberKey), ["Week 3 slides.pdf"], "only the fixed file is new")
        XCTAssertFalse(again.record.notAdded.contains { $0.name == "Week 3 slides.pages" }, "its row goes")
        XCTAssertEqual(Set(again.record.notAdded.map(\.name)), ["Old handout.doc", "notes.rtf"])
        XCTAssertEqual(again.record.leftOut.count, 3, "the left-out names are read again")
    }
}
