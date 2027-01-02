#!/usr/bin/env python3
"""The Android app's screens, area by area, on the emulator that android_emulator_journey.py already has running.

Each section starts the app afresh and stands on its own: one that fails is reported and the rest still run, so a
run says what works and what does not. Real things go in: shared text, a Word file through Android's share intent,
a podcast's public feed. Screenshots and screen dumps go beside the main journey's. It hears nothing.
"""
import re
import time
from pathlib import Path

from android_emulator_journey import MAIN, PACKAGE, SHARE, Failed, find, shell, adb

# A public feed that is small (1 MB) and has long episodes.
FEED = "https://www.nasa.gov/feeds/podcasts/houston-we-have-a-podcast"
# In the built branch's checkout, where the workflow runs this from: its own checkout holds only scripts/.
WORD = Path("Contracts/fixtures/word/headings-and-lists.docx")


def words(*places):
    return " ".join(
        f"Part {n} of this check is about the {place}, which is quiet in the early morning."
        for n, place in enumerate(places * 30, 1))


class Screens:
    def __init__(self, journey):
        self.j = journey

    # Finding and touching.

    def has(self, *wanted, seconds=4):
        end = time.monotonic() + seconds
        while True:
            node = find(self.j.screen(), *wanted)
            if node or time.monotonic() > end:
                return node

    def scroll(self, up=False):
        a, b = ("900", "1700") if up else ("1700", "900")
        shell("input", "swipe", "540", a, "540", b, "500")
        time.sleep(1)

    def seek(self, *wanted, swipes=7):
        """Scrolls down until it is on screen."""
        for _ in range(swipes):
            node = self.has(*wanted, seconds=2)
            if node:
                return node
            self.scroll()
        return self.j.wait(*wanted, seconds=10)

    def touch(self, node):
        shell("input", "tap", str(node[2]), str(node[3]))
        time.sleep(1)

    def tap(self, *wanted, seconds=30):
        self.touch(self.j.wait(*wanted, seconds=seconds))

    def press(self, *wanted):
        """Scrolls to it, then taps it."""
        self.touch(self.seek(*wanted))

    def last(self, *wanted, seconds=30):
        """The lowest match: a tab rather than its screen's heading, a dialog's button rather than its title."""
        self.j.wait(*wanted, seconds=seconds)
        matches = [n for n in self.j.screen() if any(re.fullmatch(w, n[0]) or re.fullmatch(w, n[1]) for w in wanted)]
        if not matches:
            raise Failed(f"Lost sight of {' or '.join(wanted)}")
        self.touch(max(matches, key=lambda n: n[3]))

    def gone(self, *wanted, seconds=30):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            seen = self.j.screen()  # empty when the screen could not be read, which shows nothing
            if seen and not find(seen, *wanted):
                return
            time.sleep(1)
        raise Failed(f"Still showing {' or '.join(wanted)}")

    def type(self, text):
        for at in range(0, len(text), 16):
            shell("input", "text", text[at:at + 16].replace(" ", "%s"))
        time.sleep(1)

    def back(self):
        shell("input", "keyevent", "KEYCODE_BACK")
        time.sleep(1)

    def keyboard_away(self):
        if "mInputShown=true" in shell("dumpsys", "input_method", check=False):
            self.back()

    def shot(self, name):
        self.j.screen()
        self.j.shot(name)

    def start(self, tab="Library"):
        shell("input", "keyevent", "KEYCODE_MEDIA_PAUSE")
        shell("am", "force-stop", PACKAGE)
        shell("am", "start", "-W", "-n", MAIN)
        # An app with nothing in it yet opens on the first-run question.
        if self.has(re.escape(tab), "Skip the guide", seconds=60) and self.has("Skip the guide", seconds=1):
            self.tap("Skip the guide")
        self.last(tab, seconds=60)

    def share_text(self, title, text):
        shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", "-t", "text/plain",
              "--es", "android.intent.extra.SUBJECT", title, "--es", "android.intent.extra.TEXT", text)
        self.j.wait("Added to Library", "Already in your Library", seconds=90)
        self.tap("Done")

    def row_menu(self, title):
        self.press(re.escape(f"More for {title}"))

    # The areas.

    def getting_in(self):
        """#6937: a Word file and pasted text arrive."""
        self.share_text("Harbor notes", words("harbor", "ferry", "breakwater"))
        self.share_text("Orchard notes", words("orchard", "cider press", "beehive"))
        mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        adb("push", str(WORD), f"/sdcard/Download/{WORD.name}")
        shell("content", "call", "--uri", "content://media", "--method", "scan_volume", "--arg", "external_primary")
        time.sleep(5)
        rows = shell("content", "query", "--uri", "content://media/external/file", "--projection", "_id:_display_name")
        found = [re.search(r"_id=(\d+)", line).group(1) for line in rows.splitlines() if WORD.name in line]
        if not found:
            raise Failed(f"The pushed Word file is not in the media list: {rows[-400:]}")
        shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.VIEW", "-t", mime,
              "-d", f"content://media/external/file/{found[-1]}", "--grant-read-uri-permission")
        self.j.wait("Added to Library", seconds=90)
        self.shot("in-word-file")
        self.tap("Done")
        self.start()
        self.tap("Add to Library")
        self.press("Type or paste text")
        self.press(r"Title \(optional\)")
        self.type("Typed by hand")
        self.keyboard_away()
        self.press("Text to read")
        self.type("A short note typed straight into the app about a lighthouse keeper.")
        self.keyboard_away()
        self.press("Add text")
        time.sleep(5)
        for _ in range(3):  # what came in is said at the top of the screen
            self.scroll(up=True)
        self.j.wait("Added to Library", "Open", seconds=90)
        self.shot("in-typed-text")
        self.start()
        self.tap("Add to Library")
        self.press("Web address")
        self.type("https://en.wikipedia.org/wiki/Marginalia")
        self.press("Add link")
        time.sleep(40)
        if self.has("The page took too long to load.*", seconds=2):  # the public site, on a slow emulator
            self.j.say("Note: the article timed out once; adding it again")
            self.start()
            self.tap("Add to Library")
            self.press("Web address")
            self.type("https://en.wikipedia.org/wiki/Marginalia")
            self.press("Add link")
        time.sleep(10)
        for _ in range(3):
            self.scroll(up=True)
        self.j.wait("Added to Library", seconds=120)
        self.shot("in-article-link")

    def library(self):
        """#6935, #6936: search, sort, finished, queue, collection, item page, find, trash, delete for good."""
        self.start()
        self.tap("Search title, source, author, or friend")
        self.type("Orchard")
        self.keyboard_away()
        self.j.wait("Orchard notes")
        self.gone("Harbor notes")
        self.shot("library-search")
        self.tap("Clear search")
        self.tap("Sort Library", "Recently Added")
        self.press("Title")
        order = [self.j.wait(title)[3] for title in ("Harbor notes", "Orchard notes", "Typed by hand")]
        if order != sorted(order):
            raise Failed("The Library is not in title order")
        self.shot("library-sorted")
        self.row_menu("Harbor notes")
        self.tap("Mark finished")
        self.gone("Harbor notes")
        self.tap("Undo", seconds=10)
        self.j.wait("Harbor notes")
        self.row_menu("Orchard notes")
        self.tap("Add to queue")
        self.j.wait(r"Play queue.*")
        self.shot("library-queue")
        self.press(r"Play queue.*")
        self.j.wait("Plays in this order")
        self.j.wait("Orchard notes")
        self.shot("library-queue-page")
        self.back()
        self.row_menu("Orchard notes")
        self.tap("Add to collection…")
        self.tap("New collection…")
        self.tap("Name")
        self.type("Morning walks")
        self.tap("Create")
        if self.has("Done"):
            self.tap("Done")
        self.tap("Collections")
        self.press("Morning walks")
        self.j.wait("Orchard notes")
        self.shot("library-collection")

        self.start()
        self.press("All items") if self.has("All items") else None
        self.press("Harbor notes")
        self.j.wait("Start listening", "Continue")
        self.press("Find in text")
        self.last("Find in text")  # the field, under the heading of the same words
        self.type("breakwater")
        self.keyboard_away()
        self.shot("item-find")
        self.tap(r".*breakwater.*quiet.*")
        self.j.state("PLAYING", seconds=120)
        time.sleep(20)  # a few sentences, so there is a place and a session to keep
        place = self.j.pause()
        time.sleep(5)  # the place is written on pause, and nothing on screen says when
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press("Harbor notes")
        self.seek("Listening sessions")
        self.shot("item-sessions")
        for _ in range(3):
            self.scroll(up=True)
        self.press("Continue")
        self.j.state("PLAYING", seconds=120)
        resumed = self.j.pause()
        # The narration's clock is estimated up to where it starts, so the two readings differ; the start does not pass.
        if resumed < place * 0.6:
            raise Failed(f"Continue came back at {resumed} ms, but the place was {place} ms")

        self.start()
        self.press("All items") if self.has("All items") else None
        self.press(r"Headings.*", r".*headings.*")
        self.seek("Chapters")
        self.scroll()
        self.shot("item-chapters")
        for _ in range(3):
            self.scroll(up=True)
        self.tap("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=120)
        self.shot("item-blocks")

        self.start()
        self.press("All items") if self.has("All items") else None
        self.tap("Filter Library", "Unfinished")
        self.press("Completed")
        self.gone("Harbor notes")
        self.shot("library-filtered")
        self.tap("Reset filters")
        self.seek("Harbor notes")
        self.tap("Library options")
        self.tap("Select items")
        self.press("Harbor notes")
        self.press("Orchard notes")
        self.j.wait("2 selected")
        self.shot("library-select")
        self.tap("Actions for selected")
        self.shot("library-select-actions")
        self.press("Mark as finished")
        self.gone("Harbor notes")
        self.gone("Orchard notes")
        self.shot("library-bulk-finished")
        self.tap("Undo", seconds=10)
        self.j.wait("Harbor notes")
        self.j.wait("Orchard notes")

        self.start()
        self.press("All items") if self.has("All items") else None
        self.row_menu("Orchard notes")
        self.press("Move to Recently Deleted")
        self.tap("Undo", seconds=10)
        self.seek("Orchard notes")
        self.row_menu("Orchard notes")
        self.press("Move to Recently Deleted")
        self.gone("Orchard notes")
        self.tap("Library options")
        self.tap("Recently Deleted")
        self.shot("library-trash")
        self.tap("Restore Orchard notes", "Restore")
        self.gone("Restore Orchard notes")
        self.back()
        self.seek("Orchard notes")
        self.row_menu("Typed by hand")
        self.press("Move to Recently Deleted")
        self.tap("Library options")
        self.tap("Recently Deleted")
        self.tap("Delete Typed by hand forever", "Delete forever")
        self.last("Delete forever")
        self.j.wait("Nothing here")
        self.shot("library-deleted-forever")

    def following(self):
        """#6938, and #6935's downloads: follow a real feed, open the show, add and download, unfollow with Undo."""
        self.start("Following")
        self.tap("Follow a show")
        self.tap(r"Paste an RSS feed link", r"Paste a feed or invite link")
        self.type(FEED)
        self.keyboard_away()
        self.press("Follow")
        show = self.j.wait(r"Open .*Houston.*", r".*Houston We Have a Podcast.*", seconds=180)
        self.shot("following-followed")
        self.gone(r"Following Houston.*", seconds=30)  # its Undo sits over the rows below
        self.touch(show)
        self.seek("Episodes")
        self.shot("following-show")
        self.press(r"More for .+")
        self.tap("Add to Library")
        time.sleep(5)
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press(r"More for (?!Harbor|Orchard|Typed|Marginalia|Headings|headings).+")
        try:
            # A tapped download goes ahead on mobile data, as on iPhone; only a download nobody tapped waits for Wi-Fi.
            shell("svc", "data", "enable")
            shell("svc", "wifi", "disable")
            time.sleep(8)
            if "Active default network: none" in shell("dumpsys", "connectivity"):
                # Some boots never bring the emulator's mobile network up, and nothing can download without one.
                self.j.say("Note: no mobile network on this emulator, so the download goes over Wi-Fi")
                shell("svc", "wifi", "enable")
                time.sleep(15)
            self.tap("Download")
            self.j.wait(r".*Downloaded.*", seconds=400)
        finally:
            shell("svc", "wifi", "enable", check=False)
        self.shot("library-downloaded")
        self.start("Following")
        self.press(r"Open .*Houston.*", r".*Houston We Have a Podcast.*")
        self.press(r"Unfollow .+")
        if self.has("Unfollow"):
            self.last("Unfollow")
        self.tap("Undo", seconds=15)
        self.j.wait(r".*Houston.*")
        self.shot("following-undone")

    def now_playing(self):
        """#6940, #6939: tabs, speed, sleep timer, queue, a pasted map."""
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press("Harbor notes")
        self.tap("Start listening", "Continue", "Replay")
        if not self.has("Record a Margin", seconds=30):
            self.tap(r"Open Now Playing", "Harbor notes")
        self.j.state("PLAYING", seconds=120)
        self.tap("Timeline")
        self.shot("now-timeline")
        self.tap("Now")
        self.tap(r"Speed .*")
        self.shot("now-speed")
        self.press(r"1\.5×", r"1\.5x")
        if self.has(r"0\.75×", seconds=3):  # the sheet is still up
            self.back()
        self.j.wait(r"Speed 1\.5.*", r"1\.5×")
        self.tap("Sleep timer")
        self.press("15 minutes")
        self.j.wait("Sleep timer, on", r"Sleep in \d+ min")
        self.shot("now-sleep")
        if self.has("Turn off"):
            self.back()
        self.tap("More")
        self.tap("Listening Map")
        self.shot("now-map")

    def margins(self):
        """#6942, #6943: write one, find it, star, reply, edit, delete and undo."""
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press("Harbor notes")
        self.tap("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=120)
        self.tap("Write a Margin")
        self.tap("Your Margin")
        self.type("The ferry matters here")
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        self.start("Margins")
        self.tap("Search your notes or a title")
        self.type("ferry matters")
        self.keyboard_away()
        self.press(r"Details, The ferry matters here.*")
        self.shot("margin-detail")
        self.press("Star")
        self.j.wait("Starred")
        self.press("Reply in writing")
        self.tap("Your Margin")
        self.type("And the breakwater")
        self.shot("margin-reply-writing")
        self.tap("Save Margin", "Save & resume")
        time.sleep(5)
        self.shot("margin-after-save")
        # A Margin that never left the phone has nothing a reply could name, so what was written is kept on its own.
        self.start("Margins")
        self.seek(r".*And the breakwater.*")
        self.shot("margin-reply-kept")
        self.press(r"Details, The ferry matters here.*")
        self.press("Edit")
        self.tap(r"The ferry matters here")
        shell("input", "keyevent", "KEYCODE_MOVE_END")
        self.type(" most")
        self.last("Save")
        for _ in range(3):
            self.scroll(up=True)
        self.j.wait(r".*matters here most.*")
        self.press("Delete Margin")
        self.last("Delete")
        self.j.wait("Margin deleted.")
        self.tap("Undo")
        self.gone("Margin deleted.")
        self.shot("margin-undone")
        self.start("Margins")
        self.press("Starred")
        self.j.wait(r".*matters here most.*")
        self.shot("margins-starred")
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press("Harbor notes")
        self.seek("Margins on this text")
        self.scroll()
        self.shot("item-margins")
        for _ in range(4):
            self.scroll(up=True)
        self.press("Read all Margins")
        self.j.wait("All Margins", r".*matters here most.*")
        self.shot("item-notebook")
        self.back()
        self.tap("Share Margins")
        self.j.wait(r"Send \d+ Margins?", "Your name", seconds=30)
        self.shot("item-share")

    def export(self):
        """#6946: one item as Markdown."""
        self.start("Margins")
        self.tap("Export Margins")
        self.press("Export an item")
        self.press("Harbor notes")
        self.seek("Copy")
        self.shot("export-item")
        self.press("Copy")
        self.j.wait(r"Copied\.?", seconds=15)
        self.press("Preview") if self.has("Preview") else None
        self.scroll()
        self.shot("export-preview")

    def settings(self):
        """#6945: every Settings page opens, at both looks for the root."""
        # Each page, and something only that page says.
        pages = {"Notes & Files": "Export Margins", "Listening": "Speaking speed", "Storage": "Storage budget",
                 "Friends & Sharing": "Back up all Margins", "Privacy": "Privacy policy",
                 "Help & Diagnostics": "Share diagnostics", "About": "Version"}
        for page, says in pages.items():
            self.start("Settings")
            self.press(re.escape(page))
            self.j.wait(says, seconds=30)
            self.shot("settings-" + re.sub(r"\W+", "-", page.lower()))
        self.start("Settings")
        self.press("Listening")
        self.press(r"Kitten \(Jasper\)")  # the row's value: "Voice" is also the heading over it
        self.j.wait(r"Hear a sample of .+", r".*MB to download")
        self.shot("settings-voices")
        self.press(r"Hear a sample of .+")
        self.j.wait(r"Stop the .+ sample", seconds=30)
        self.press("Download James")
        if self.has("Terms of Use"):  # asked once, at the end of the text
            self.press("Agree and Enable On-Device Voice")
        if self.has(r"Download James without Wi-Fi\?", seconds=3):
            self.last("Download")
        self.j.wait("Remove James", seconds=600)
        self.shot("settings-voice-downloaded")
        self.press("Remove James")
        if self.has("Remove"):
            self.last("Remove")
        self.seek("Download James")
        self.start("Settings")
        self.press("Help & Diagnostics")
        self.press("Share diagnostics")
        time.sleep(4)
        front = shell("dumpsys", "activity", "activities")
        if not re.search(r"topResumedActivity.*(Chooser|Resolver|intentresolver)", front):
            raise Failed("Share diagnostics did not open the share sheet")
        self.shot("settings-diagnostics-share")
        # The file's name has spaces in it.
        written = shell("run-as", PACKAGE, "find", ".", "-iname", "*diagnostic*", "-type", "f").splitlines()
        if not written:
            raise Failed("No diagnostics file was written")
        report = shell("run-as", PACKAGE, "cat", written[0])
        self.j.say(f"Diagnostics file {written[0]}: {len(report)} characters")
        if not report.strip() or "ferry matters" in report or "Harbor notes" in report:
            raise Failed("The diagnostics file is empty, or holds a title or Margin text")
        self.back()
        self.start("Settings")
        self.press("About")
        self.press("Open-source licences")
        self.shot("settings-licences")
        try:
            shell("cmd", "uimode", "night", "yes")
            shell("settings", "put", "system", "font_scale", "2.0")
            self.start("Settings")
            self.shot("settings-dark-large")
            self.seek("About")
        finally:
            shell("cmd", "uimode", "night", "no", check=False)
            shell("settings", "put", "system", "font_scale", "1.0", check=False)
            time.sleep(3)

    def first_run(self):
        """#6945: an empty app reaches a first Margin. Last, because it clears the app's data."""
        shell("pm", "clear", PACKAGE)
        for permission in ("RECORD_AUDIO", "POST_NOTIFICATIONS"):
            shell("pm", "grant", PACKAGE, f"android.permission.{permission}", check=False)
        shell("am", "start", "-W", "-n", MAIN)
        self.j.wait("What do you want to hear first\\?", seconds=60)
        self.shot("first-run")
        self.press("A PDF or doc")
        self.press("Try a sample paper")
        self.j.state("PLAYING", seconds=300)
        self.shot("first-run-playing")
        self.tap("Record a Margin")
        self.j.record("first-run")
        self.j.wait("Margins 1")


SECTIONS = ("getting_in", "library", "following", "now_playing", "margins", "export", "settings", "first_run")


def areas_journey(journey):
    """Runs every section and returns the ones that failed."""
    screens = Screens(journey)
    failed = []
    for name in SECTIONS:
        journey.say(f"Area: {name}")
        try:
            getattr(screens, name)()
            journey.say(f"Area {name}: PASS")
        except Exception as error:  # the next section still runs
            journey.say(f"Area {name}: FAIL: {error}")
            journey.shot(f"failed-{name}")
            failed.append(name)
    return failed
