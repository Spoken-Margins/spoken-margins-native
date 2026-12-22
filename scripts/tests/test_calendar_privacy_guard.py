"""Calendar data stays on the phone (#6059, Done when 4).

The calendar link reads events through EventKit and hands SessionKit plain snapshots. This guard fails when a calendar
source file reaches for the network, or when packet, export or network code reads the calendar types, so event text
can only reach a live session the listener chose to start.
"""
from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp"
SESSIONKIT = ROOT / "Packages/SessionKit/Sources"

CALENDAR_FILES = [
    SESSIONKIT / "SessionKit/CalendarMeeting.swift",
    SESSIONKIT / "SessionKit/CalendarLinkStore.swift",
    APP / "CalendarEventKitSource.swift",
    APP / "CalendarLink.swift",
    APP / "CalendarLinkViews.swift",
    APP / "MeetingSuggestionCard.swift",
]
NETWORK = re.compile(r"\b(URLSession|URLRequest|NWConnection|dataTask|upload\(|WKWebView|CloudKit|CKContainer)\b")
CALENDAR_TYPES = re.compile(r"\b(CalendarEventSnapshot|CalendarMeeting|CalendarEventKitSource|CalendarLink|EKEvent|EKEventStore)\b")
# Code that sends or packs things: share packets, exports, network clients.
OUTWARD = re.compile(r"(Sharing|Packet|Export|Upload|Network|Relay|Mailbox|Server|Http|Fetcher)", re.IGNORECASE)


class CalendarPrivacyGuardTests(unittest.TestCase):
    def test_calendar_files_exist_and_use_no_network(self) -> None:
        for path in CALENDAR_FILES:
            self.assertTrue(path.exists(), path)
            text = path.read_text()
            self.assertIsNone(NETWORK.search(text), f"{path.name} uses the network")

    def test_eventkit_is_read_only_in_the_adapter(self) -> None:
        for path in list(APP.rglob("*.swift")) + list(SESSIONKIT.rglob("*.swift")):
            if path.name == "CalendarEventKitSource.swift" or path.name == "CalendarLink.swift":
                continue
            text = path.read_text(errors="ignore")
            self.assertNotIn("EKEventStore(", text, f"{path} opens the calendar store outside the adapter")

    def test_outward_code_never_reads_calendar_types(self) -> None:
        offenders = []
        for path in list(APP.rglob("*.swift")) + list(SESSIONKIT.rglob("*.swift")):
            if path in CALENDAR_FILES or not OUTWARD.search(str(path.relative_to(ROOT))):
                continue
            if CALENDAR_TYPES.search(path.read_text(errors="ignore")):
                offenders.append(str(path.relative_to(ROOT)))
        self.assertEqual(offenders, [], "packet, export or network code reads calendar types")

    def test_guard_catches_a_lookalike(self) -> None:
        self.assertIsNotNone(NETWORK.search("let task = URLSession.shared.dataTask(with: url)"))
        self.assertIsNotNone(CALENDAR_TYPES.search("func pack(_ m: CalendarMeeting)"))
        self.assertIsNotNone(OUTWARD.search("Packages/SessionKit/Sources/SessionKitSharing/PacketWriter.swift"))


if __name__ == "__main__":
    unittest.main()
