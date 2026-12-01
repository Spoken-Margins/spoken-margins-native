import Foundation
import SessionKit
import SessionKitSharing
import ShippedPacketReader
import XCTest

/// A voice Margin made after the voice read to the end of an article, or during a footnote aside mid-article (a zero-width
/// anchor), now travels as a sentence with its quote (#5558). The last shipped build must import the packet and place that Margin with its own resolver, on
/// a byte-identical copy and on another edition, so a friend on that build no longer sees "Couldn't place this one".
final class ZeroWidthVoiceMarginShippedReaderTests: XCTestCase {
    private let text = "Harbours shelter small fishing boats from winter storms. Gulls circle the old stone pier at dawn. "
        + "The lighthouse keeper logs every passing ship by hand. Tourists arrive each summer for the regatta."

    func testTheLastShippedBuildImportsAndPlacesAMarginMadeAtTheEnd() throws {
        try roundTrip(point: text.count, before: "passing ship by hand. Tourists arrive each summer for the regatta.",
                      placedOn: "Tourists arrive each summer for the regatta.")
    }

    /// A mid-article aside's point is where the next sentence starts; that sentence travels, starting at the point.
    func testTheLastShippedBuildImportsAndPlacesAMarginMadeDuringAMidArticleAside() throws {
        let sentence = "The lighthouse keeper logs every passing ship by hand."
        let point = try XCTUnwrap(text.range(of: sentence)).lowerBound.utf16Offset(in: text)
        try roundTrip(point: point, before: "Gulls circle the old stone pier at dawn. ", placedOn: sentence)
    }

    private func roundTrip(point: Int, before: String, placedOn expected: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ZeroWidthShipped-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_777_000_000)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text,
                        externalReference: "https://example.com/harbour", status: "ready")
        let margin = Interjection(
            id: "voice", itemId: item.id, sessionId: "session", targetType: .item, targetId: item.id, createdAt: date,
            roughPercent: 100,
            anchor: Anchor(anchorType: .text, startChar: point, endChar: point, anchorBefore: before, anchorAfter: ""),
            audioPath: nil, audioStatus: "unavailable", transcriptionStatus: "ready", transcript: "A spoken thought.",
            cleanedTranscript: nil, displayText: nil, status: "active")
        let anchor = SharedMarginExport.anchor(for: margin, item: item, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: [])
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision", interjectionId: margin.id, itemId: item.id, sessionId: "session", createdAt: date,
                approvedTranscript: "A spoken thought.", cleanedAudioPath: nil, cleanedAudioDurationMs: nil,
                anchorBefore: margin.anchor.anchorBefore, anchorAfter: margin.anchor.anchorAfter, status: .senderApproved),
            anchor: anchor, representation: .textOnly)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-end", createdAt: date,
            item: SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [nil]),
            itemTransportSelection: .reference, selections: [selection])
        let url = root.appending(path: "end.spokenmargins")
        try exportPacket(prepared, to: url)

        let imported = try XCTUnwrap(ShippedPacketReader.importedMargins(at: url, includingAnchorEvidence: true).first)
        let json = try XCTUnwrap(imported.anchorEvidenceJSON)
        for (edition, copy) in [("same edition", text), ("other edition", text + "\n")] {
            let placed = try XCTUnwrap(
                ShippedPacketReader.placeTextAnchor(anchorEvidenceJSON: json, in: copy, senderText: text), edition)
            XCTAssertEqual(PointAnchorSpan.slice(copy, placed), expected, edition)
        }
    }
}
