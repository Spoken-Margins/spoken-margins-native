"""Calendar data stays on the phone (#6059, Done when 4).

The calendar link reads events through EventKit and hands SessionKit plain snapshots. This guard fails when a calendar
source file reaches for the network, when any other file names both a calendar type and a network type, whatever the
file is called, or when packet, export or network code reads the calendar types, so event text can only reach a live
session the listener chose to start. It reads the source text, so it can't follow meeting words handed on as plain
strings; `CalendarPrivacyTests` (SessionKitCoreTests) runs the export and the packet and reads what they carry (#7270).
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

# Every Swift file that ships: the app, its extensions, the Watch, the shared folders and the packages.
SHIPPED = sorted(path for root in ("App", "Packages") for path in (ROOT / root).rglob("*.swift")
                 if not any(part.startswith(".") or part.endswith("Tests") or part == "TestFixtures"
                            for part in path.relative_to(ROOT).parts))
# The app's own types that send things, by name: a file handing a meeting to one names no system network type.
CLIENT_DECLARATION = re.compile(r"^(?:(?:public|package|final|@MainActor|nonisolated)\s+)*(?:struct|class|actor|enum|protocol)\s+"
                                r"(\w+(?:Client|Transport|Uploader|Downloader|Fetcher|Sender|Mailbox|Relay|API))\b", re.M)
# Clients of the phone's own players, recorders and models send nothing; naming one beside a meeting is no offence.
ON_DEVICE = re.compile(r"Playback|Recording|Speech|Transcription|Preparation|FoundationModel")
# Top-level types of the calendar files, so a new one is covered the day it is added.
DECLARATION = re.compile(r"^(?:(?:public|package|final|@MainActor|nonisolated)\s+)*(?:struct|class|actor|enum|protocol)\s+(\w+)", re.M)


def code(path: Path) -> str:
    """The file without its comment lines."""
    return re.sub(r"(?m)^\s*//.*$", "", path.read_text(errors="ignore"))


def calendar_types() -> re.Pattern[str]:
    # Views and pictures hold no meeting data of their own, and naming one (a Settings row) is no reason to fail.
    names = {name for path in CALENDAR_FILES for name in DECLARATION.findall(code(path))
             if not name.endswith(("Screen", "Sheet", "Card", "Content", "Picture", "Tile"))}
    return re.compile(r"\b(EK[A-Z]\w*|" + "|".join(sorted(names)) + r")\b")


def network_types() -> re.Pattern[str]:
    clients: set[str] = set()
    for path in SHIPPED:
        clients.update(name for name in CLIENT_DECLARATION.findall(code(path)) if not ON_DEVICE.search(name))
    extra = "|".join(sorted(clients))
    return re.compile(NETWORK.pattern + (rf"|\b({extra})\b" if extra else ""))


def names_both(text: str, calendar: re.Pattern[str], network: re.Pattern[str]) -> bool:
    return bool(calendar.search(text) and network.search(text))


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

    def test_no_other_file_names_a_calendar_type_and_a_network_type(self) -> None:
        calendar, network = calendar_types(), network_types()
        offenders = [str(path.relative_to(ROOT)) for path in SHIPPED
                     if path not in CALENDAR_FILES and names_both(code(path), calendar, network)]
        self.assertEqual(offenders, [], "a file outside the calendar files reads calendar types and uses the network")

    def test_a_neutrally_named_file_that_sends_a_meeting_title_is_caught(self) -> None:
        calendar, network = calendar_types(), network_types()
        send = "var request = URLRequest(url: endpoint)\nrequest.httpBody = Data(meeting.title.utf8)\n"
        for source in ("func tidy(_ meeting: CalendarMeeting) {\n" + send,
                       "let meeting = CalendarLink.shared.card\n_ = try await URLSession.shared.data(for: request)\n",
                       "func file(_ meeting: CalendarMeeting, by transport: any ShareLinkTransport) {}\n",
                       "let events = try EKEventStore().events\nlet task = URLSession.shared.dataTask(with: url)\n"):
            self.assertTrue(names_both(source, calendar, network), source)
        self.assertFalse(names_both("func show(_ meeting: CalendarMeeting) {}", calendar, network))
        self.assertFalse(names_both(send, calendar, network))

    def test_guard_catches_a_lookalike(self) -> None:
        self.assertIsNotNone(NETWORK.search("let task = URLSession.shared.dataTask(with: url)"))
        self.assertIsNotNone(CALENDAR_TYPES.search("func pack(_ m: CalendarMeeting)"))
        self.assertIsNotNone(OUTWARD.search("Packages/SessionKit/Sources/SessionKitSharing/PacketWriter.swift"))


if __name__ == "__main__":
    unittest.main()
