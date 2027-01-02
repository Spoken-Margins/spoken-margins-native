#!/usr/bin/env python3
"""A second set of areas for android_emulator_journey.py: kinds of file, podcast links, more of Following, a fuller
Timeline, and a friend's Margins opened from a .spokenmargins file.

Sections stand on their own, as in android_emulator_areas_journey.py. The public pages and feeds are real ones, and the
packets are the sharing test kit's and one the app makes itself. It hears nothing.
"""
import json
import re
import time
import urllib.request
import zipfile
from pathlib import Path

from android_emulator_areas_journey import Screens, words
from android_emulator_journey import MAIN, PACKAGE, SHARE, Failed, find, shell, adb

# All in the built branch's checkout, where the workflow runs this from.
PDF = Path("TestPlans/phone-files/outline-chapters-test.pdf")
AUDIO = Path("Contracts/fixtures/audio/evidence-length-48k-stereo.mp3")
KIT = Path("docs/sharing-test-kit/packets")

APPLE_SHOW = "1262594123"  # NASA's Houston We Have a Podcast
HPR_FEED = "https://hackerpublicradio.org/hpr_rss.php"
NASA_FEED = "https://www.nasa.gov/feeds/podcasts/houston-we-have-a-podcast"
HPR_EPISODE = "https://hpr.nyc3.cdn.digitaloceanspaces.com/eps/hpr4737/hpr4737.mp3"
SUBSTACK = "https://www.astralcodexten.com"
PICTURED = "https://en.wikipedia.org/wiki/Lighthouse"
MARGIN = "The ferry matters here"
PARAGRAPHS = "\n\n".join(words(place).split(". Part 5 ")[0] + "." for place in ("harbor", "ferry", "breakwater", "slipway"))
MAP = json.dumps({
    "schemaVersion": "listening-map.v1",
    "overview": "A walk from the harbor to the slipway.",
    "chapters": [
        {"id": f"c{n}", "title": f"The {place}", "description": f"Quiet at the {place}.",
         "anchor": f"Part 1 of this check is about the {place}"}
        for n, place in enumerate(("harbor", "ferry", "breakwater", "slipway"), 1)
    ],
}, separators=(",", ":"))


def epub(path):
    """A two-chapter book, the least an EPUB can be."""
    def page(title, body):
        return ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" '
                'xmlns:epub="http://www.idpf.org/2007/ops"><head><title>%s</title></head><body>%s</body></html>'
                % (title, body))
    chapters = [("The Harbor", words("harbor")), ("The Orchard", words("orchard"))]
    with zipfile.ZipFile(path, "w") as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        book.writestr("META-INF/container.xml",
                      '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                      '<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = "".join(f'<item id="c{n}" href="c{n}.xhtml" media-type="application/xhtml+xml"/>' for n in (1, 2))
        book.writestr("book.opf",
                      '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">'
                      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">emulator-book</dc:identifier>'
                      '<dc:title>Emulator Book</dc:title><dc:language>en</dc:language></metadata>'
                      '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
                      f'{items}</manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>')
        links = "".join(f'<li><a href="c{n}.xhtml">{title}</a></li>' for n, (title, _) in enumerate(chapters, 1))
        book.writestr("nav.xhtml", page("Contents", f'<nav epub:type="toc"><ol>{links}</ol></nav>'))
        for n, (title, body) in enumerate(chapters, 1):
            book.writestr(f"c{n}.xhtml", page(title, f"<h1>{title}</h1><p>{body}</p>"))


class More(Screens):
    # Reaching files and the Add screen.

    def clear(self):
        shell("pm", "clear", PACKAGE)
        for permission in ("RECORD_AUDIO", "POST_NOTIFICATIONS"):
            shell("pm", "grant", PACKAGE, f"android.permission.{permission}", check=False)
        time.sleep(8)  # Android is still removing the old task, and can take a new process down with it

    def push(self, path, name=None):
        """Puts a file in Download and returns its number in the media list."""
        name = name or path.name
        adb("push", str(path), f"/sdcard/Download/{name}")
        shell("content", "call", "--uri", "content://media", "--method", "scan_volume", "--arg", "external_primary")
        time.sleep(5)
        rows = shell("content", "query", "--uri", "content://media/external/file", "--projection", "_id:_display_name")
        found = [re.search(r"_id=(\d+)", line).group(1) for line in rows.splitlines() if line.rstrip().endswith("=" + name)]
        if not found:
            raise Failed(f"{name} is not in the media list: {rows[-400:]}")
        return found[-1]

    def pick(self, name):
        """In the system's file picker, which is on screen: chooses a file from Download."""
        shown = re.escape(name)
        if not self.has(shown, seconds=8) and not self.has("Files in Downloads", seconds=2):
            self.tap("Show roots")
            self.last("Downloads")
        node = self.seek(shown)  # a folder with several files in it puts some below the screen
        if node[3] > 2000:  # half under the navigation bar, where a tap does nothing
            self.scroll()
            node = self.seek(shown)
        self.touch(node)
        time.sleep(3)

    def add(self):
        self.start()
        self.tap("Add to Library")

    def choose_file(self, name):
        self.add()
        self.press("Choose files")
        self.pick(name)

    def add_link(self, link, field="Web address", button="Add link"):
        self.add()
        self.press(field)
        self.type(link)
        self.keyboard_away()
        self.press(button)

    def said(self, *wanted, seconds=180):
        """What an import says, which is at the top of the Add screen."""
        end = time.monotonic() + seconds
        while True:
            node = self.has(*wanted, seconds=3)
            if node:
                return node
            self.scroll(up=True)
            if time.monotonic() > end:
                raise Failed(f"Never saw {' or '.join(wanted)}")

    def open_with(self, number, mime, opened="Open Spoken Margins"):
        shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.VIEW", "-t", mime,
              "-d", f"content://media/external/file/{number}", "--grant-read-uri-permission")
        self.j.wait("Added to Library", "Already in your Library", seconds=120)
        self.tap(opened)

    def listen(self, shot):
        """On an item's page: starts it, waits for sound to be asked for, and leaves it paused."""
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=180)
        time.sleep(6)
        self.shot(shot)
        return self.j.pause()

    def open_item(self, title):
        self.start()
        self.press("All items") if self.has("All items") else None
        self.press(title)

    def hold(self, node):
        shell("input", "swipe", str(node[2]), str(node[3]), str(node[2]), str(node[3]), "1200")
        time.sleep(2)

    # Getting things in (#6937).

    def pdf(self):
        self.open_with(self.push(PDF), "application/pdf")
        self.listen("file-pdf")

    def markdown(self):
        path = Path("/tmp/emulator-notes.md")
        path.write_text(f"# Emulator Markdown\n\n## Harbor\n\n{words('harbor')}\n\n## Orchard\n\n{words('orchard')}\n")
        self.open_with(self.push(path), "text/markdown")
        self.listen("file-markdown")

    def epub_file(self):
        path = Path("/tmp/emulator-book.epub")
        epub(path)
        self.push(path)
        self.choose_file(path.name)
        self.said("Added to Library")
        self.shot("file-epub-added")
        self.press("Open")
        self.listen("file-epub")

    def audio_file(self):
        self.push(AUDIO, "emulator-talk.mp3")
        self.choose_file("emulator-talk.mp3")
        self.said("Added to Library")
        self.shot("file-audio-added")
        self.press("Open")
        self.listen("file-audio")

    def apple_link(self):
        """An Apple Podcasts link to one episode, as its share button gives it."""
        lookup = f"https://itunes.apple.com/lookup?id={APPLE_SHOW}&entity=podcastEpisode&limit=1"
        with urllib.request.urlopen(lookup, timeout=30) as reply:
            results = json.load(reply)["results"]
        link = next(r["trackViewUrl"] for r in results if r.get("wrapperType") == "podcastEpisode")
        self.j.say(f"Apple Podcasts link: {link}")
        self.add_link(link)
        self.said("Added to Library")
        self.shot("link-apple")

    def paste_button(self):
        """Copies a link inside the app, then takes it with the paste button."""
        self.add()
        self.press("Type or paste text")
        self.press("Text to read")
        self.type("https://en.wikipedia.org/wiki/Marginalia")
        shell("input", "keycombination", "113", "29")  # Ctrl+A
        shell("input", "keycombination", "113", "31")  # Ctrl+C
        time.sleep(1)
        self.start()
        self.tap("Add to Library")
        self.tap("Paste a link or text")
        self.said("Added to Library", "Already in your Library")
        self.shot("link-pasted")

    # Following (#6938).

    def follow_sheet(self):
        self.start("Following")
        self.tap("Follow a show")

    def browse_and_search(self):
        self.follow_sheet()
        self.press("Browse podcasts and writers")
        self.j.wait("Packs", seconds=60)
        self.shot("following-catalog")
        self.tap("Search shows and episodes")
        self.type("Hacker Public Radio")
        self.keyboard_away()
        self.j.wait("Shows", seconds=120)
        self.shot("following-search")
        self.tap("Follow", seconds=30)
        self.j.wait(r"Following .+\.", seconds=180)  # what is said, not the tab of the same name
        self.shot("following-from-search")

    def opml(self):
        path = Path("/tmp/emulator-follows.opml")
        outlines = "".join(f'<outline type="rss" text="{name}" xmlUrl="{url}"/>'
                           for name, url in (("Hacker Public Radio", HPR_FEED), ("Houston We Have a Podcast", NASA_FEED)))
        path.write_text(f'<?xml version="1.0"?><opml version="2.0"><body>{outlines}</body></opml>')
        self.push(path)
        self.follow_sheet()
        self.press("Import from another app")
        self.tap("Choose a file")
        self.pick(path.name)
        self.j.wait(r"\d+ new, \d+ already followed", seconds=60)
        self.shot("following-opml-preview")
        self.press(r"Follow \d+ shows?")
        self.j.wait(r"Followed [1-9]\d* shows?\.", seconds=240)
        self.shot("following-opml-followed")
        self.press("Export what you follow")
        self.tap("SAVE", "Save", seconds=30)
        self.j.wait("Saved what you follow.", seconds=30)
        saved = shell("ls", "/sdcard/Download")
        name = next((line for line in saved.splitlines() if line.startswith("Following") and "opml" in line), None)
        if not name:
            raise Failed(f"No exported file in Download: {saved}")
        written = shell("cat", f"/sdcard/Download/{name}")
        if "hpr_rss" not in written:
            raise Failed(f"The export does not name the feed that was followed: {written[:500]}")
        self.j.say(f"Exported {name}: {len(written)} characters, {written.count('<outline ')} shows")
        if "nationalaeronautics" not in written:
            self.j.say("Note: the NASA show, whose public Megaphone address reads like a private one, is left out")

    def quiet_and_collections(self):
        """Needs the shows the OPML file followed."""
        self.start("Following")
        pull = ("input", "swipe", "540", "700", "540", "1800", "400")
        shell(*pull)
        time.sleep(1)
        self.shot("following-refreshing")
        time.sleep(30)
        self.shot("following-refreshed")
        self.hold(self.j.wait(r"Hacker Public Radio", seconds=30))
        self.tap("Collections…")
        self.press("New collection")
        self.tap("Name")
        self.type("Tech talk")
        self.tap("Save", "Create")
        time.sleep(3)
        if self.has("Done"):
            self.last("Done")
        self.start("Following")
        self.j.wait("Tech talk", seconds=30)
        self.shot("following-collection")
        self.tap(r"Hacker Public Radio")
        self.press("Hear less")
        self.press(r"Quiet Hacker Public Radio")
        self.start("Following")
        self.seek(r"Quiet \(1\)")
        self.shot("following-quiet")
        self.tap("Hear less rules")
        self.j.wait("Quiet shows", seconds=30)
        self.shot("following-rules")
        self.press("Hear as usual")
        self.gone("Hear as usual")

    def substack(self):
        self.follow_sheet()
        self.tap("Paste an RSS feed link", "Paste a feed or invite link")
        self.type(SUBSTACK)
        self.keyboard_away()
        self.press("Follow")
        self.j.wait(r".*Astral Codex Ten.*", seconds=180)
        self.shot("following-substack")

    # Playing and the Timeline (#6940).

    def pictures(self):
        self.add_link(PICTURED)
        self.said("Added to Library", "Already in your Library", seconds=240)
        self.press("Open")
        self.listen("now-pictured")
        self.tap(r"Open Now Playing", "Lighthouse.*")
        self.tap("Timeline")
        for _ in range(60):
            if self.has(r".*Picture · .*", seconds=1):
                break
            shell("input", "swipe", "540", "1200", "540", "450", "400")  # the list ends where the player's controls begin
            time.sleep(1)
        self.j.wait(r".*Picture · .*", seconds=10)
        time.sleep(15)  # pictures are fetched when their rows are drawn
        self.shot("timeline-pictures")

    def map_and_jump(self):
        self.share_text("Slipway walk", PARAGRAPHS)
        self.open_item("Slipway walk")
        self.listen("now-slipway")
        self.tap(r"Open Now Playing", "Slipway walk")
        # Tap to jump: a paragraph well below the one being read.
        before = self.j.session()[1]
        self.tap(r"Part 1 of this check is about the breakwater.*")
        time.sleep(8)
        after = self.j.pause()
        self.shot("now-jumped")
        if after <= before + 15_000:  # more than the eight seconds of waiting would play
            raise Failed(f"Tapping a later paragraph left the place at {after} ms, from {before} ms")
        self.j.say(f"Tap to jump: {before} ms to {after} ms")
        self.tap("More")
        self.tap("Listening Map")
        self.press("Paste its answer")
        for at in range(0, len(MAP), 16):
            shell("input", "text", MAP[at:at + 16].replace(" ", "%s"))
        self.keyboard_away()
        self.press("Use this map")
        self.said("Your map is in place.", "4 chapters", seconds=60)
        self.shot("map-pasted")
        self.back()
        self.tap("Timeline")
        self.j.wait(r"Chapter · .*", r"Scene · .*", seconds=30)
        self.shot("timeline-chapters")

    def queue(self):
        self.share_text("Orchard notes", words("orchard", "cider press", "beehive"))
        self.share_text("Harbor notes", words("harbor", "ferry", "breakwater"))
        self.start()
        self.press("All items") if self.has("All items") else None
        self.row_menu("Orchard notes")
        self.tap("Add to queue")
        self.press("Harbor notes")
        self.listen("now-queue")
        self.tap(r"Open Now Playing", "Harbor notes")
        self.tap("More")
        self.tap("Play queue")
        self.j.wait("Orchard notes")
        self.shot("player-queue")
        self.tap("Orchard notes")
        self.j.state("PLAYING", seconds=120)
        self.back()
        self.j.wait("Orchard notes", seconds=30)
        self.shot("player-queue-played")

    # A friend's Margins (#6944).

    def friend_file(self):
        """Ana makes a file in the app; the app is cleared and Ben, who has the same text, opens it."""
        text = words("harbor", "ferry", "breakwater")
        self.clear()
        self.share_text("Harbor notes", text)
        self.open_item("Harbor notes")
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=180)
        time.sleep(15)
        if not self.has("Record a Margin", seconds=3):
            self.tap(r"Open Now Playing", "Harbor notes")
        self.tap("Record a Margin")
        self.j.record("friend")
        self.tap("Write a Margin")
        self.tap("Your Margin")
        self.type(MARGIN)
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        self.j.pause()
        self.open_item("Harbor notes")
        self.press("Share Margins")
        self.j.wait("Send 2 Margins", seconds=30)
        self.tap("Your name")
        self.type("Ana")
        self.keyboard_away()
        self.shot("send-ana")
        self.tap("Send 2 Margins")
        time.sleep(5)
        self.shot("send-share-sheet")
        written = shell("run-as", PACKAGE, "find", ".", "-name", "*.spokenmargins", "-type", "f").splitlines()
        if not written:
            raise Failed("No packet file was written")
        packet = adb("exec-out", "run-as", PACKAGE, "cat", written[0], binary=True)
        path = self.j.out / "from-ana.spokenmargins"
        path.write_bytes(packet)
        self.j.say(f"Ana's file: {len(packet)} bytes")
        self.back()
        self.clear()
        self.share_text("Harbor notes", text)
        self.push(path)
        self.choose_file(path.name)
        self.j.wait("From Ana", seconds=120)
        self.j.wait("2 Margins, placed in your copy.")
        self.shot("arrival-ana")
        self.press(r"Hear it.*")
        time.sleep(4)
        self.shot("arrival-hearing")
        for _ in range(3):
            self.scroll(up=True)
        self.press("Listen with Ana’s Margins")
        self.j.state("PLAYING", seconds=180)
        self.j.pause()
        self.tap("Timeline")
        self.seek(r"From Ana · .*")
        self.shot("timeline-friend")

    def hide_and_back_up(self):
        """After friend_file: hide the sender and show them again, write a Margin, back everything up and restore it."""
        self.start("Settings")
        self.press("Friends & Sharing")
        self.press("Hide sender")
        self.j.wait("Hidden. Nothing was deleted.", seconds=30)
        self.seek("Show again")
        self.shot("friends-hidden")
        self.press("Show again")
        self.gone("Show again")
        # A backup is of one's own Margins, and Ben has none yet.
        self.open_item("Harbor notes")
        self.press("Start listening", "Continue", "Replay")
        self.j.state("PLAYING", seconds=180)
        if not self.has("Write a Margin", seconds=5):
            self.tap(r"Open Now Playing", "Harbor notes")
        self.tap("Write a Margin")
        self.tap("Your Margin")
        self.type("Ben was here")
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        self.j.pause()
        self.start("Settings")
        self.press("Friends & Sharing")
        self.press("Back up all Margins")
        time.sleep(8)
        self.shot("backup-share-sheet")
        written = shell("run-as", PACKAGE, "find", ".", "-name", "*.zip", "-type", "f").splitlines()
        if not written:
            raise Failed("No backup file was written")
        backup = adb("exec-out", "run-as", PACKAGE, "cat", written[0], binary=True)
        path = self.j.out / "emulator-backup.zip"
        path.write_bytes(backup)
        self.back()
        self.clear()
        self.push(path)
        self.start("Settings")
        self.press("Friends & Sharing")
        self.press("Restore from a backup")
        self.pick(path.name)
        time.sleep(15)
        self.shot("restored")
        self.start("Margins")
        self.j.wait(r".*Ben was here.*", seconds=60)
        self.shot("restored-margins")

    def kit_article(self):
        """The kit's article packet, made on a Mac by the iPhone's own code. Android fetches the article it names."""
        self.clear()
        packet = KIT / "kit-4-article.spokenmargins"
        self.push(packet)
        self.choose_file(packet.name)
        self.j.wait(r"From Dee.*", seconds=240)
        self.j.wait(r"3 Margins, placed in your copy\.")
        self.shot("kit-article-arrival")
        self.press(r"Listen with .*Margins")
        self.j.state("PLAYING", seconds=240)
        self.j.pause()
        self.tap("Timeline")
        if not self.has(r"From Dee.*", seconds=5):
            self.tap(r"Show In Congress.*")  # the chapter that holds them starts folded
        self.seek(r"From Dee.*")
        self.shot("kit-article-timeline")
        self.start()
        self.seek(r"Declaration of Independence.*")
        self.shot("kit-article-library")

    def kit_episode(self):
        """The kit's episode packet onto the same episode. Android places by transcript, and this one has none."""
        self.clear()
        self.add_link(HPR_EPISODE)
        self.said("Added to Library", seconds=240)
        packet = KIT / "kit-1-episode-a.spokenmargins"
        self.push(packet)
        self.choose_file(packet.name)
        self.j.wait(r"From Ada.*", seconds=180)
        self.j.wait(r"4 Margins, placed in your copy\.")
        time.sleep(5)
        self.shot("kit-episode-arrival")
        self.scroll()
        self.shot("kit-episode-margins")


MORE = ("pdf", "markdown", "epub_file", "audio_file", "apple_link", "paste_button", "browse_and_search", "opml",
        "quiet_and_collections", "substack", "pictures", "map_and_jump", "queue", "friend_file", "hide_and_back_up",
        "kit_article", "kit_episode")


def more_journey(journey):
    """Runs every section from an app with nothing in it, and returns the ones that failed."""
    screens = More(journey)
    screens.clear()
    failed = []
    for name in MORE:
        journey.say(f"Area: {name}")
        try:
            getattr(screens, name)()
            journey.say(f"Area {name}: PASS")
        except Exception as error:  # the next section still runs
            journey.say(f"Area {name}: FAIL: {error}")
            journey.shot(f"failed-{name}")
            failed.append(name)
    return failed
