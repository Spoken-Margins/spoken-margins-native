import Foundation
import SessionKit
import XCTest

/// #6308: the week's sweep of earlier renders kept the new file only when the folder listing spelled its URL the same
/// way the render did. On a phone the listing reads `/private/var/…` for `/var/…`, so the new file was deleted and the
/// week opened with no audio. The sweep compares names; these spell the folder another way and the new file must stay.
final class ListenBackRenderFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("listen-back-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: folder.appendingPathComponent(name))
    }

    private func names(in folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// What a phone does: Application Support is named `/var/mobile/…` and its listing reads `/private/var/mobile/…`. The
    /// new render, spelled the listing's way, is not an earlier render.
    func testTheNewRenderIsKeptWhenTheListingSpellsTheFolderAnotherWay() {
        let folder = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/A1/Library/Application Support/ListenBack",
                         isDirectory: true)
        let listedFolder = URL(fileURLWithPath: "/private" + folder.path, isDirectory: true)
        let listed = ["week-2026-12-02-aaaa1111.m4a", "week-2026-12-09-cccc3333.m4a", "history.json"]
            .map { listedFolder.appendingPathComponent($0) }

        let earlier = ListenBackItem.earlierRenders(listed: listed, in: folder, keeping: "week-2026-12-09-cccc3333.m4a")

        XCTAssertEqual(earlier.map(\.lastPathComponent), ["week-2026-12-02-aaaa1111.m4a"])
    }

    /// The folder reached through a symbolic link, as `/var` is on a phone.
    func testTheNewRenderStaysWhenTheFolderIsReachedThroughALink() throws {
        let realSupport = root.appendingPathComponent("private-support", isDirectory: true)
        let real = ListenBackItem.folder(applicationSupport: realSupport)
        try write("week-2026-12-02-aaaa1111.m4a", in: real)
        try write("week-2026-12-09-cccc3333.m4a", in: real)
        let linked = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: realSupport)

        ListenBackItem.removeEarlierRenders(in: ListenBackItem.folder(applicationSupport: linked), keeping: "week-2026-12-09-cccc3333.m4a")

        XCTAssertEqual(try names(in: real), ["week-2026-12-09-cccc3333.m4a"])
    }

    /// Only the week's files go: nothing else in the folder, and the half-written `week.tmp-` of a render under way stays.
    func testOnlyEarlierWeekFilesAreRemoved() throws {
        let folder = ListenBackItem.folder(applicationSupport: root)
        try write("week-2026-12-09-cccc3333.m4a", in: folder)
        try write("week.tmp-1234.m4a", in: folder)
        try write("history.json", in: folder)

        ListenBackItem.removeEarlierRenders(in: folder, keeping: "week-2026-12-09-cccc3333.m4a")

        XCTAssertEqual(try names(in: folder), ["week-2026-12-09-cccc3333.m4a", "week.tmp-1234.m4a", "history.json"])
    }

    /// A week whose file is gone is made again rather than played (#6308): the lookup finds the week's own file only.
    func testHasRenderedFileFindsOnlyThatWeeksAudio() throws {
        let folder = ListenBackItem.folder(applicationSupport: root)
        let itemId = "listen-back-2026-12-09"
        XCTAssertFalse(ListenBackItem.hasRenderedFile(itemId: itemId, in: folder), "no folder yet")

        try write("week-2026-12-02-aaaa1111.m4a", in: folder) // another week
        try write("week.tmp-2026-12-09.m4a", in: folder) // a render still being written
        try write("history.json", in: folder)
        XCTAssertFalse(ListenBackItem.hasRenderedFile(itemId: itemId, in: folder))

        try write("week-2026-12-09-cccc3333.m4a", in: folder)
        XCTAssertTrue(ListenBackItem.hasRenderedFile(itemId: itemId, in: folder))
        XCTAssertFalse(ListenBackItem.hasRenderedFile(itemId: "spoken-note-1", in: folder), "not a week")
    }
}
