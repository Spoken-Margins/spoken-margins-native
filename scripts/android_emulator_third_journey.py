#!/usr/bin/env python3
"""A third set of areas for android_emulator_journey.py: the downloaded and phone voices (#6941), friends' Margins,
replies, scope and Listen Back (#6943), and the notes folder, comment copies, AI round trips and transcripts (#6946).

Sections stand on their own, as in android_emulator_areas_journey.py. The voice downloads are the real ones. It hears
nothing, and an emulator's speed says nothing about a phone's.
"""
import json
import re
import time
import zipfile
from pathlib import Path

from android_emulator_areas_journey import WORD, words
from android_emulator_journey import MAIN, PACKAGE, Failed, shell, adb
from android_emulator_more_journey import MARGIN, PDF, More

DOCX = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
VAULT = "/sdcard/Documents/Vault"
LINKS = json.dumps({"schemaVersion": "spoken-margins.link-list.v1", "title": "Reading on notes",
                    "entries": [{"url": "https://en.wikipedia.org/wiki/Marginalia", "title": "Marginalia"}]},
                   separators=(",", ":"))
RULES = json.dumps({"format": "spokenmargins.rules", "version": 1,
                    "rules": [{"action": "skip", "words": ["election"], "why": "Not this month"}]},
                   separators=(",", ":"))
VTT = """WEBVTT

00:00:01.000 --> 00:00:06.000
<v Priya>We should move the harbor walk to Friday morning.

00:00:06.500 --> 00:00:12.000
<v Sam>Friday works if the ferry is running by then.

00:00:12.500 --> 00:00:20.000
<v Priya>Then I will ask the harbor office and write back to everyone.
"""


class Third(More):
    # Shared steps.

    def notes(self, title, *places):
        self.share_text(title, words(*places))

    def now_playing_for(self, title):
        """Starts the item and leaves its player, with the Margin buttons, on screen."""
        self.open_item(title)
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=300)
        if not self.has("Write a Margin", seconds=8):
            self.tap(r"Open Now Playing", re.escape(title))

    def write_margin(self, title, text):
        self.now_playing_for(title)
        self.tap("Write a Margin")
        self.tap("Your Margin")
        self.type(text)
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        self.j.pause()

    def app_files(self, *patterns):
        found = []
        for pattern in patterns:
            found += shell("run-as", PACKAGE, "find", ".", "-name", pattern, "-type", "f", check=False).splitlines()
        return found

    def pull(self, path, name):
        data = adb("exec-out", "run-as", PACKAGE, "cat", path, binary=True)
        (self.j.out / name).write_bytes(data)
        return data

    def to_clipboard(self, text):
        """Types it into the app's own text box and copies it, as a reply copied from an AI app would be."""
        self.add()
        self.press("Type or paste text")
        self.press("Text to read")
        for at in range(0, len(text), 16):
            shell("input", "text", text[at:at + 16].replace(" ", "%s"))
        time.sleep(2)
        self.shot("clipboard-typed")
        shell("input", "keycombination", "113", "29")  # Ctrl+A
        shell("input", "keycombination", "113", "31")  # Ctrl+C
        time.sleep(1)

    def export_page(self, door):
        self.start("Margins")
        self.tap("Export Margins")
        self.press(door)

    # Voices (#6941).

    def voices_page(self):
        self.start("Settings")
        self.press("Listening")
        self.seek(r"Kitten \(Jasper\)", r"James", r"Lily", r"Kokoro", r"Phone voice.*")
        self.press(r"Kitten \(Jasper\)", r"James", r"Lily", r"Kokoro", r"Phone voice.*")
        self.j.wait("Voices", seconds=30)

    def downloaded_bytes(self):
        out = shell("run-as", PACKAGE, "du", "-sk", "files/voices", check=False).split()
        return int(out[0]) * 1024 if out and out[0].isdigit() else 0

    def choose_voice(self, name, title, shot):
        """Selects the voice, then narrates the item with it and sees the position move."""
        self.voices_page()
        self.press(name)
        if self.has("Terms of Use", seconds=3):
            self.press("Agree and Enable On-Device Voice")
            self.press(name)
        self.j.wait("Reading to you", seconds=60)
        self.shot(f"{shot}-chosen")
        began = time.monotonic()
        self.open_item(title)
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=400)
        self.j.say(f"{name}: PLAYING {time.monotonic() - began:.0f} s after opening the item (emulator)")
        first = self.j.pause()
        later = self.j.played_to(first + 8_000, seconds=400)
        self.j.say(f"{name}: position moved from {first} ms to {later} ms")
        self.shot(f"{shot}-playing")

    def voice_resume(self):
        """Kokoro's download, with the app killed half way: what was fetched is kept, and it finishes."""
        self.clear()
        self.voices_page()
        adb("emu", "network", "speed", "16000:16000", check=False)  # slow enough to stop it part way
        try:
            self.press("Download Kokoro")
            if self.has("Terms of Use", seconds=3):
                self.press("Agree and Enable On-Device Voice")
            if self.has(r"Download Kokoro without Wi-Fi\?", seconds=2):
                self.last("Download")
            end = time.monotonic() + 300
            while self.downloaded_bytes() < 15_000_000:  # nothing else here: a screen dump takes long enough to miss it
                if time.monotonic() > end:
                    raise Failed(f"Only {self.downloaded_bytes()} bytes of Kokoro arrived in five minutes")
                time.sleep(0.5)
            self.j.kill()
            kept = self.downloaded_bytes()
            self.j.say(f"Kokoro: app killed with {kept} bytes on the phone")
            shell("am", "start", "-W", "-n", MAIN)
            sizes = []
            for _ in range(8):
                sizes.append(self.downloaded_bytes())
                time.sleep(1)
            self.j.say(f"Kokoro: sizes in the seconds after reopening: {sizes}")
            if min(sizes) < kept - 1_000_000:
                raise Failed(f"The download started over: {kept} bytes before, {min(sizes)} after")
            self.voices_page()
            self.shot("kokoro-after-kill")
            if self.has("Try Kokoro again", "Download Kokoro", seconds=5):
                self.press("Try Kokoro again", "Download Kokoro")
                if self.has(r"Download Kokoro without Wi-Fi\?", seconds=2):
                    self.last("Download")
            after = self.downloaded_bytes()
            if after < kept - 1_000_000:
                raise Failed(f"Asking again started the download over: {kept} bytes before, {after} after")
        finally:
            adb("emu", "network", "speed", "full", check=False)
        self.seek("Remove Kokoro", r"Downloading \d+%")
        self.j.wait("Remove Kokoro", seconds=900)
        self.j.say(f"Kokoro: finished, {self.downloaded_bytes()} bytes on the phone")
        self.shot("kokoro-downloaded")

    def voice_kokoro(self):
        """Needs the download above."""
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.choose_voice("Kokoro", "Harbor notes", "kokoro")

    def voice_james(self):
        self.voices_page()
        self.press("Download James")
        if self.has("Terms of Use", seconds=3):
            self.press("Agree and Enable On-Device Voice")
            if self.has("Download James", seconds=3):
                self.press("Download James")
        if self.has(r"Download James without Wi-Fi\?", seconds=2):
            self.last("Download")
        self.j.wait("Remove James", seconds=900)
        self.notes("Orchard notes", "orchard", "cider press", "beehive")
        self.choose_voice("James", "Orchard notes", "james")

    def voice_phone(self):
        engines = shell("cmd", "package", "query-services", "--brief", "-a", "android.intent.action.TTS_SERVICE",
                        check=False)
        self.j.say(f"Speech engines on this emulator: {engines.strip()}")
        self.notes("Slipway notes", "slipway", "boathouse")
        self.voices_page()
        self.seek(r"Phone voice")
        self.shot("phone-voices")
        adb("logcat", "-c", check=False)
        self.choose_voice("Phone voice", "Slipway notes", "phone-voice")
        # With no engine the app reads with Kitten and says nothing (#7281); with Google's, its log shows the reading.
        if "com.google.android.tts" in engines and "Synthesis request" not in adb("logcat", "-d"):
            raise Failed("The phone's speech engine was never asked to read")

    # Friends' Margins, replies and scope (#6943).

    def replies(self):
        """Ana's file arrives (friend_file); answer in writing and aloud, then narrow the tab to one item."""
        self.friend_file()
        self.start("Margins")
        self.press(r"Shared( · \d+ new)?")
        self.j.wait(r".*The ferry matters here.*", seconds=30)
        self.shot("margins-shared")
        self.press(r"Details, The ferry matters here.*")
        self.j.wait("Shared Margin", seconds=30)
        self.shot("shared-detail")
        self.press("Reply in writing")
        self.tap(r"What do you want to say to Ana\?")
        self.type("I agree about the ferry")
        self.tap("Save Margin", "Save & resume")
        time.sleep(4)
        self.start("Margins")
        self.press(r"Shared( · \d+ new)?")
        self.press(r"Details, The ferry matters here.*")
        self.seek("1 reply")
        self.shot("shared-with-reply")
        self.press("Reply")
        self.j.record("spoken-reply")
        self.start("Margins")
        self.press(r"Shared( · \d+ new)?")
        self.press(r"Details, The ferry matters here.*")
        self.seek("2 replies")
        self.scroll()
        self.shot("shared-two-replies")
        self.start("Margins")
        self.press("Share replies with Ana")
        self.j.wait("Send 2 Margins", seconds=30)
        self.shot("send-replies")
        # Scope: with a second item holding a Margin, choosing one item leaves the other's out.
        self.notes("Orchard notes", "orchard", "cider press")
        self.write_margin("Orchard notes", "Pick the apples on Monday")
        self.start("Margins")
        self.j.wait(r".*Pick the apples.*", seconds=30)
        self.seek(r".*I agree about the ferry.*")
        self.shot("margins-everything")
        for _ in range(3):
            self.scroll(up=True)
        self.tap("Change what's shown", "Everything")
        self.last("Orchard notes")
        self.gone(r".*I agree about the ferry.*")
        self.j.wait(r".*Pick the apples.*")
        self.shot("margins-scoped")

    def set_clock(self, offset):
        stamp = time.strftime("%m%d%H%M%Y.%S", time.gmtime(time.time() + offset))
        shell("settings", "put", "global", "auto_time", "0")
        shell("date", "-u", stamp)
        self.j.say(f"The emulator's clock is set to {shell('date').strip()}")

    def listen_back(self):
        """Two Margins made yesterday (the clock is set back) and one today, then the week played through."""
        self.clear()
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.notes("Orchard notes", "orchard", "cider press", "beehive")
        adb("root")
        adb("wait-for-device")
        time.sleep(3)
        try:
            self.set_clock(-26 * 3600)
            self.write_margin("Harbor notes", "Ask the harbor office about Friday")
            self.now_playing_for("Harbor notes")
            self.tap("Record a Margin")
            self.j.record("week-spoken")
            self.j.pause()
        finally:
            self.set_clock(0)
            shell("settings", "put", "global", "auto_time", "1", check=False)
            adb("unroot", check=False)
            adb("wait-for-device")
            time.sleep(3)
        self.write_margin("Orchard notes", "Pick the apples on Monday")
        self.start("Margins")
        self.j.wait("Your week", seconds=30)
        self.shot("week-card")
        self.press(r"Play · \d+ min")
        self.j.wait(r"LISTEN BACK · 1 OF 3.*", seconds=400)
        self.shot("week-first")
        self.j.state("PLAYING", seconds=120)
        self.tap("Keep")
        self.j.wait("Kept", seconds=30)
        self.shot("week-kept")
        self.j.play()
        self.j.wait(r"LISTEN BACK · 2 OF 3.*", seconds=240)  # it goes on by itself
        self.shot("week-second")
        self.tap("Next Margin")
        self.j.wait(r"LISTEN BACK · 3 OF 3.*", seconds=60)
        self.shot("week-third")
        self.tap("Previous Margin")
        self.j.wait(r"LISTEN BACK · 2 OF 3.*", seconds=60)
        self.tap("Next Margin")
        self.j.wait(r"LISTEN BACK · 3 OF 3.*", seconds=60)
        self.tap("Next Margin")
        self.j.wait("That's your week", seconds=120)
        self.j.wait("3 heard · 1 kept")
        self.shot("week-end")
        self.tap("Make a note of 1 kept")
        self.j.wait("Sharing text", seconds=30)
        self.shot("week-note-share")
        self.back()
        self.tap("Close")
        self.j.wait(r"Heard .+", seconds=30)
        self.shot("week-heard")

    # Notes, exports and AI round trips (#6946).

    def notes_folder(self):
        self.clear()
        shell("mkdir", "-p", VAULT)
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.write_margin("Harbor notes", MARGIN)
        self.export_page("Notes folders")
        self.press("Choose a notes folder")
        time.sleep(3)
        self.shot("folder-picker")
        if not self.has("Vault", seconds=5):
            self.tap("Documents")  # the picker opens at the top of the phone's storage
        self.press("Vault")
        self.tap("USE THIS FOLDER", "Use this folder")
        self.tap("ALLOW", "Allow")
        time.sleep(8)
        self.shot("folder-added")
        written = shell("find", VAULT, "-type", "f").splitlines()
        self.j.say(f"Notes folder holds: {written}")
        bodies = [shell("cat", name) for name in written]
        if not any(MARGIN in body for body in bodies):
            raise Failed(f"No note in the folder holds the Margin: {written}")
        (self.j.out / "vault-note.md").write_text(next(b for b in bodies if MARGIN in b))
        self.write_margin("Harbor notes", "A second thought about the breakwater")
        time.sleep(20)  # written in the background
        written = shell("find", VAULT, "-type", "f").splitlines()
        self.j.say(f"Notes folder after a new Margin: {written}")
        if not any("second thought" in shell("cat", name) for name in written):
            raise Failed("The new Margin was not written into the folder by itself")
        self.export_page("Notes folders")
        self.seek("Link notes for Obsidian")
        self.shot("folder-settings")

    def export_files(self):
        """After notes_folder: all Margins in one file, and one item as JSON."""
        self.export_page("Export an item")
        self.press("Harbor notes")
        self.press("JSON")
        time.sleep(3)
        # The picker opens wherever it was last, which may be the notes folder.
        places = "/sdcard/Download /sdcard/Documents"
        shell("sh", "-c", f"find {places} -name '*.json' -delete")
        self.press("Save to a file")
        self.tap("SAVE", "Save", seconds=30)
        self.j.wait("Saved.", seconds=30)
        self.shot("export-json-saved")
        saved = shell("sh", "-c", f"find {places} -name '*.json'").splitlines()
        if not saved:
            raise Failed("No JSON file was saved")
        saved_text = shell("cat", saved[0])
        json.loads(saved_text)
        if MARGIN not in saved_text:
            raise Failed(f"The saved JSON does not hold the Margin: {saved_text[:300]}")
        self.j.say(f"Saved JSON: {saved[0]}")
        self.export_page("All Margins, one file")
        time.sleep(5)
        self.shot("export-all-share")
        written = self.app_files("*.md")
        bodies = [self.pull(path, f"export-all-{n}.md").decode(errors="replace") for n, path in enumerate(written)]
        if not any(MARGIN in body and "second thought" in body for body in bodies):
            raise Failed(f"No one file holds both Margins: {written}")

    def comment_copy(self, source, mime, title, suffix):
        self.clear()
        self.open_with(self.push(source), mime)
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=300)
        time.sleep(12)
        if not self.has("Write a Margin", seconds=5):
            self.tap(r"Open Now Playing", title)
        self.tap("Write a Margin")
        self.tap("Your Margin")
        self.type("Check this line")
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        self.j.pause()
        self.export_page("Word or PDF with Margins")
        self.press(title)
        self.seek(r"Share a copy with 1 comment", "Choose the file")
        self.shot(f"comments-{suffix}")
        if self.has("Choose the file", seconds=2):
            self.j.say(f"{suffix}: the app had no copy of the file, so it was chosen again")
            self.press("Choose the file")
            self.pick(source.name)
        before = set(self.app_files(f"*.{suffix}"))
        self.press("Share a copy with 1 comment")
        time.sleep(6)
        self.shot(f"comments-{suffix}-share")
        made = [path for path in self.app_files(f"*.{suffix}") if path not in before]
        if not made:
            raise Failed(f"No commented {suffix} was made")
        self.pull(made[0], f"commented.{suffix}")
        self.back()
        return self.j.out / f"commented.{suffix}"

    def comments_word(self):
        copy = self.comment_copy(WORD, DOCX, r"(?i).*headings.*", "docx")
        with zipfile.ZipFile(copy) as book:
            comments = book.read("word/comments.xml").decode()
        if "Check this line" not in comments:
            raise Failed(f"The Word copy's comments do not hold the Margin: {comments[:500]}")
        self.j.say("The Word copy holds the Margin as a comment")

    def comments_pdf(self):
        data = self.comment_copy(PDF, "application/pdf", r"The Last Lamp.*", "pdf").read_bytes()
        wanted = "Check this line"
        forms = (wanted.encode(), wanted.encode("utf-16-be"), wanted.encode("utf-16-be").hex().upper().encode(),
                 wanted.encode("utf-16-be").hex().encode())
        if b"/Annot" not in data or not any(form in data for form in forms):
            raise Failed(f"No annotation with the Margin's words in the PDF: /Annot {b'/Annot' in data}")
        self.j.say("The PDF copy holds the Margin as an annotation")

    def ai_listening(self):
        self.clear()
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.write_margin("Harbor notes", MARGIN)
        self.export_page("Your AI")
        self.press("Send to my AI")
        time.sleep(5)
        self.shot("ai-send-share")
        written = self.app_files("*.md")
        bodies = [self.pull(path, f"ai-review-{n}.md").decode(errors="replace") for n, path in enumerate(written)]
        if not any("spokenmargins.rules" in body for body in bodies):
            raise Failed(f"No listening file that asks for rules was made: {written}")
        self.back()
        self.to_clipboard(RULES)
        self.export_page("Your AI")
        self.press("Paste reply")
        self.seek("Turn on")
        self.shot("ai-rule-offered")
        self.press("Turn on")
        self.seek("Rule on.")
        self.shot("ai-rule-on")

    def ai_brief(self):
        self.clear()
        self.notes("Harbor notes", "harbor")
        self.write_margin("Harbor notes", MARGIN)
        self.export_page("Your AI")
        self.press("Ask for things to hear")
        self.press(r"What should the collection be about\?")
        self.type("margin notes")
        self.keyboard_away()
        self.press("1. Copy brief to my AI")
        self.j.wait(r"Copied\. Open your AI.*", seconds=30)
        self.shot("ai-brief-copied")
        self.to_clipboard(LINKS)
        self.export_page("Your AI")
        self.press("Ask for things to hear")
        self.press("2. Paste your AI's reply")
        self.seek("Add all 1")
        self.shot("ai-reply-links")
        self.press("Add all 1")
        self.seek("Added")
        self.shot("ai-reply-added")
        self.start()
        self.press("All items") if self.has("All items") else None
        self.seek(r".*Marginalia.*")
        self.shot("ai-reply-in-library")

    def transcript(self):
        self.clear()
        path = Path("/tmp/emulator-meeting.vtt")
        path.write_text(VTT)
        self.push(path)
        self.notes("Harbor notes", "harbor")
        self.write_margin("Harbor notes", MARGIN)  # the Export button is there once there is a Margin
        self.export_page("Meeting transcript")
        self.press("Choose a transcript")
        self.pick(path.name)
        self.j.wait("Added to your Library", seconds=120)
        self.shot("transcript-added")
        self.press("Open it")
        self.listen("transcript-playing")
        self.j.wait(r"(?s).*Priya: We should move the harbor walk.*", seconds=30)

    def apps(self):
        """No real accounts: a made-up key must be refused by the service itself, and say so."""
        self.clear()
        self.notes("Harbor notes", "harbor", "ferry")
        self.write_margin("Harbor notes", MARGIN)
        self.export_page("Readwise and Zotero")
        self.press("Zotero API key")
        self.type("notarealkey000000000000")
        self.keyboard_away()
        self.press("Connect Zotero")
        self.j.wait(r"Zotero refused that key\.", seconds=60)
        self.shot("zotero-refused")
        self.start("Margins")
        self.tap("Export Margins")
        self.press("Readwise and Zotero")
        self.press("Readwise access token")
        self.type("notarealkey000000000000")
        self.keyboard_away()
        self.press("Connect Readwise")
        self.seek("Send Margins to Readwise")
        self.shot("readwise-saved")
        self.press("Send Margins to Readwise")
        self.j.wait(r"Readwise rejected the token\..*", seconds=60)
        self.shot("readwise-refused")


THIRD = ("voice_resume", "voice_kokoro", "voice_james", "voice_phone", "replies", "listen_back", "notes_folder",
         "export_files", "comments_word", "comments_pdf", "ai_listening", "ai_brief", "transcript", "apps")


def third_journey(journey):
    """Runs every section, the first from an app with nothing in it, and returns the ones that failed."""
    screens = Third(journey)
    screens.clear()
    failed = []
    for name in THIRD:
        journey.say(f"Area: {name}")
        try:
            getattr(screens, name)()
            journey.say(f"Area {name}: PASS")
        except Exception as error:  # the next section still runs
            journey.say(f"Area {name}: FAIL: {error}")
            journey.shot(f"failed-{name}")
            failed.append(name)
    return failed
