import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// The calendar rule, run (#6059, #7270): calendar data stays on the phone. With a calendar linked and meetings read,
/// suggested, reminded about, hidden and started, neither the export nor the share packet of a Library item carries a
/// word of any meeting. `test_calendar_privacy_guard.py` reads the source text; this runs the code.
///
/// A live session the listener starts from a meeting takes its title and description by design (#6059), so that
/// session's own export is not covered here.
@MainActor
final class CalendarPrivacyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// In every piece of meeting text, and nowhere else.
    private let secret = "zzsecret"

    func testExportAndPacketFromALibraryWithACalendarLinkCarryNoMeetingText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("calendar-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "calendar-privacy-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: ["sync": ["canonical_persistence"]]),
            repository: store)

        // The link, and everything the app does with what the calendar says.
        let link = CalendarLinkStore(defaults: defaults)
        link.isLinked = true
        link.remindersOn = true
        let events = [event("a", startsIn: 2), event("b", startsIn: 30), event("c", startsIn: 60)]
        let card = try XCTUnwrap(CalendarMeetingSuggester.card(from: events, now: now))
        let list = CalendarMeetingSuggester.list(from: events, now: now)
        XCTAssertEqual(list.count, 3)
        XCTAssertTrue(card.title.contains(secret), "the meeting words were read, so the checks below are not vacuous")
        XCTAssertFalse(CalendarMeetingReminderPlan.plan(events: events, now: now).isEmpty)
        link.hide(list[1].id, now: now)
        link.markStarted(card.id, now: now)
        var live = LiveSession(id: "live-1", kind: .meeting, title: card.title, startedAt: now)
        live.sessionDescription = CalendarMeetingPrefill.sessionDescription(for: card)
        XCTAssertTrue(live.sessionDescription?.contains(secret) == true)
        try LiveSessionStore.save(live, in: root)

        // Another item in the same Library, with a Margin, exported and shared.
        let item = Item(id: "article", title: "Article", mediaType: "text", text: "A sentence to hear.",
                        externalReference: "https://example.com/post", status: "ready", externalReferenceType: "url")
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "session-article", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: item.id,
            position: Position(), completionPercent: 10, playbackRate: 1))
        try store.saveInterjection(Interjection(
            id: "margin", itemId: item.id, sessionId: "session-article", targetType: .item, targetId: item.id, createdAt: now,
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 10, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "unavailable", transcriptionStatus: "ready", transcript: "My own thought.",
            cleanedTranscript: nil, displayText: nil, status: "ready"))
        let export = try await engine.buildExportReadingOffMain(options: ExportOptions(
            sessionId: "session-article", includeFullText: true, includeReference: true,
            includeListeningMap: true, includeInterjections: true))
        let exported = String(decoding: try JSONEncoder().encode(export), as: UTF8.self)
            + SessionExportMarkdownRenderer.render(export)
        XCTAssertTrue(exported.contains("A sentence to hear."), exported)
        assertNoSecret(exported, "export")

        // The packet, from what the Library holds.
        let stored = try store.loadItem(id: item.id)
        let margin = try XCTUnwrap(store.loadInterjections(sessionId: "session-article").first)
        let packet = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-calendar-1", createdAt: now,
            item: SharedItemIdentity(itemType: .text, canonicalURL: stored.externalReference, title: stored.title),
            itemTransportSelection: .reference,
            selections: [ReviewedInterjectionSelection(
                packageScopedId: "margin-0001",
                revision: InterjectionShareRevision(
                    id: "revision-1", interjectionId: margin.id, itemId: stored.id, sessionId: "session-article", createdAt: now,
                    approvedTranscript: margin.transcript ?? "", anchorBefore: margin.anchor.anchorBefore,
                    anchorAfter: margin.anchor.anchorAfter, status: .senderApproved),
                anchor: PortableAnchorEvidence(anchorType: .text, startChar: margin.anchor.startChar, endChar: margin.anchor.endChar),
                representation: .textOnly)],
            senderDisplayLabel: "Sender")
        let manifest = String(decoding: try JSONEncoder().encode(packet.manifest), as: UTF8.self)
        let artifacts = packet.artifactData.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertTrue(artifacts.contains("My own thought."), artifacts)
        assertNoSecret(manifest + artifacts, "packet")

        // What the link keeps is flags and hashes of occurrences, never a meeting's words.
        let kept = CalendarLinkStore.keys.compactMap { defaults.object(forKey: $0) }.map { "\($0)" }.joined()
        XCTAssertTrue(kept.contains(card.id), "the started meeting was stored: \(kept)")
        assertNoSecret(kept, "calendar link settings")
    }

    private func assertNoSecret(_ text: String, _ place: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.lowercased().contains(secret), "\(place) carries meeting text: \(text)", file: file, line: line)
    }

    /// An event whose every text field carries the marker.
    private func event(_ id: String, startsIn minutes: Double) -> CalendarEventSnapshot {
        let start = now.addingTimeInterval(minutes * 60)
        return CalendarEventSnapshot(
            eventId: "\(secret)-event-\(id)", calendarId: "\(secret)-calendar", title: "\(secret) title \(id)", start: start,
            end: start.addingTimeInterval(1_800),
            attendees: [.init(name: "\(secret) Ana"), .init(name: nil, email: "\(secret)@example.com")],
            notes: "\(secret) agenda", url: URL(string: "https://meet.google.com/\(secret)-\(id)"),
            location: "\(secret) room")
    }
}
