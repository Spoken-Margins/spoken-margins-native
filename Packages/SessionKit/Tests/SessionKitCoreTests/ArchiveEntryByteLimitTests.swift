import Foundation
import XCTest
import ZIPFoundation
import SessionKit
import SessionKitEPUB
import SessionKitSharing

/// A zip entry whose header understates its size must be stopped at the stated size by every reader that unpacks one,
/// not inflated in full first (`ArchiveEntryByteLimit`). Each case writes an honest zip, then rewrites the entry's
/// uncompressed size in its headers to its compressed size, so the header says ratio 1 and a few kilobytes while the
/// deflate stream still inflates to megabytes. The inflated sizes stay small (a few MB of zeros) so the tests stay cheap.
final class ArchiveEntryByteLimitTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveEntryByteLimitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: The rule

    func testTheLimitIsTheSmallerOfTheDeclaredSizeAndTheCap() {
        XCTAssertEqual(ArchiveEntryByteLimit(declaredSize: 10, cap: 100).limit, 10)
        XCTAssertEqual(ArchiveEntryByteLimit(declaredSize: 100, cap: 10).limit, 10)
    }

    func testAnEntryThatInflatesToExactlyItsLimitIsAdmittedAndOneByteMoreIsNot() {
        var limit = ArchiveEntryByteLimit(declaredSize: 10, cap: 100)
        XCTAssertTrue(limit.admit(4))
        XCTAssertTrue(limit.admit(6))
        XCTAssertTrue(limit.admit(0))
        XCTAssertFalse(limit.admit(1))
        XCTAssertEqual(limit.produced, 11)
    }

    func testACountThatWouldOverflowIsRefused() {
        var limit = ArchiveEntryByteLimit(declaredSize: .max, cap: .max)
        XCTAssertTrue(limit.admit(Int.max))
        XCTAssertTrue(limit.admit(Int.max))
        XCTAssertFalse(limit.admit(Int.max))
    }

    // MARK: The readers

    /// 6 MB of zeros under `artifacts/` is over the packet reader's 5 MB artifact cap, yet its header claims a few KB.
    /// Before the running count the reader inflated all 6 MB and failed only later, with `manifestMissing`.
    func testThePacketReaderStopsAnEntryThatInflatesPastItsHeader() throws {
        let path = "artifacts/commentary-layer.json"
        let url = try lyingZip(named: "bomb.spokenmargins", path: path, inflatedBytes: 6 * 1_024 * 1_024)
        XCTAssertThrowsError(
            try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent("out"))
        ) { error in
            XCTAssertEqual(error as? SpokenMarginsPackageArchiveError, .invalidAsset(path))
        }
    }

    func testTheBackupReaderStopsAPacketThatInflatesPastItsHeader() throws {
        let url = try lyingZip(named: "backup.zip", path: "Episode-1.spokenmargins", inflatedBytes: 2 * 1_024 * 1_024)
        XCTAssertThrowsError(try MarginsBackupArchive.extractPackets(from: url, into: root.appendingPathComponent("packets"))) { error in
            XCTAssertEqual(error as? MarginsBackupArchive.Failure, .tooLarge)
        }
    }

    /// A Word document's body that is valid XML followed by 2 MB of spaces reads fine when honest; with a header that
    /// understates it, it is refused as too large instead of read past what the header promised.
    func testTheWordReaderStopsADocumentPartThatInflatesPastItsHeader() throws {
        let xml = Data("""
        <?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p></w:body></w:document>
        """.utf8) + Data(repeating: UInt8(ascii: " "), count: 2 * 1_024 * 1_024)
        let honest = try zip(named: "honest.docx", path: "word/document.xml", data: xml)
        XCTAssertEqual(try DocxPlainText.text(from: Data(contentsOf: honest)), "Hello")

        let lying = try zip(named: "lying.docx", path: "word/document.xml", data: xml)
        try understateUncompressedSize(in: lying)
        XCTAssertThrowsError(try DocxPlainText.text(from: Data(contentsOf: lying))) { error in
            XCTAssertEqual(error as? DocxPlainText.Failure, .tooLarge)
        }
    }

    // MARK: Fixtures

    private func lyingZip(named name: String, path: String, inflatedBytes: Int) throws -> URL {
        let url = try zip(named: name, path: path, data: Data(count: inflatedBytes))
        try understateUncompressedSize(in: url)
        return url
    }

    private func zip(named name: String, path: String, data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        let archive = try Archive(url: url, accessMode: .create)
        try archive.addEntry(
            with: path, type: .file, uncompressedSize: Int64(data.count),
            modificationDate: Date(timeIntervalSince1970: 315_532_800), permissions: 0o644, compressionMethod: .deflate
        ) { position, size in
            let start = Int(position)
            guard start < data.count else { return Data() }
            return data.subdata(in: start..<min(data.count, start + size))
        }
        return url
    }

    /// Rewrites every header's uncompressed size to the entry's compressed size: the local file header (offset 22), the
    /// central directory record (offset 24) and a data descriptor if one follows the data (offset 12).
    private func understateUncompressedSize(in url: URL) throws {
        var bytes = [UInt8](try Data(contentsOf: url))
        func u32(_ at: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) } }
        func put(_ value: UInt32, _ at: Int) { for i in 0..<4 { bytes[at + i] = UInt8((value >> (8 * UInt32(i))) & 0xff) } }
        var patched = 0
        var index = 0
        while index + 30 <= bytes.count {
            switch u32(index) {
            case 0x0403_4b50 where u32(index + 18) > 0:
                put(u32(index + 18), index + 22); patched += 1
            case 0x0201_4b50:
                put(u32(index + 20), index + 24); patched += 1
            case 0x0807_4b50:
                put(u32(index + 8), index + 12); patched += 1
            default: break
            }
            index += 1
        }
        XCTAssertGreaterThanOrEqual(patched, 2, "expected a local header and a central directory record")
        try Data(bytes).write(to: url)
    }
}
