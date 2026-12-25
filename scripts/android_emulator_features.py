#!/usr/bin/env python3
"""Four extra checks of the native Android app on a booted emulator, on top of android_emulator_journey.py.

1 import and play a PDF, an EPUB and a web article; 2 follow a podcast, play an episode, record a Margin;
3 back up all Margins and share one Margin as a file; 4 switch to another on-device voice and play.
Needs `adb` on PATH, one booted emulator, the debug APK installed with `adb install -r -g`, and internet.
It hears nothing. Always exits 0: read summary.txt. Usage: android_emulator_features.py --out DIR
"""
import argparse
import io
import re
import sys
import time
import traceback
import urllib.request
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from android_emulator_journey import MAIN, PACKAGE, SHARE, Failed, Journey, adb, find, shell  # noqa: E402

EPUB_URL = "https://www.gutenberg.org/ebooks/1952.epub.noimages"  # The Yellow Wallpaper, public domain
ARTICLES = ["https://en.wikipedia.org/wiki/Lighthouse", "https://en.wikipedia.org/wiki/Orchard"]
FEEDS = ["https://feeds.npr.org/510318/podcast.xml", "https://feeds.npr.org/510289/podcast.xml"]
START = r"Start listening|Continue|Replay"  # an item page's main button (ListeningChoices.kt)
PLACES = ["harbor", "library", "orchard", "station", "bakery", "lighthouse", "market", "bridge", "garden", "museum"]


class NotTried(Exception):
    pass


def sentences(tag, count):
    return [f"Sentence {n} of the {tag} check is about the {PLACES[n % len(PLACES)]} at dawn." for n in range(1, count + 1)]


def make_pdf(path, pages=3, per_page=30):
    """A plain text PDF. Each page has well over the 200 letters below which the app takes it for a scan."""
    lines = sentences("portable document", pages * per_page)
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", None, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
               "<< /Title (Emulator PDF check) >>"]
    kids = []
    for page in range(pages):
        body = "BT /F1 11 Tf 14 TL 60 740 Td\n"
        body += "".join(f"({line}) Tj T*\n" for line in lines[page * per_page:(page + 1) * per_page]) + "ET"
        number = len(objects) + 1
        kids.append(f"{number} 0 R")
        objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
                       f"/Resources << /Font << /F1 3 0 R >> >> /Contents {number + 1} 0 R >>")
        objects.append(f"<< /Length {len(body)} >>\nstream\n{body}\nendstream")
    objects[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {pages} >>"
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, content in enumerate(objects, 1):
        offsets.append(len(out))
        out += f"{number} 0 obj\n{content}\nendobj\n".encode("ascii")
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    out += "".join(f"{offset:010d} 00000 n \n" for offset in offsets).encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info 4 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    path.write_bytes(bytes(out))


def make_epub(path):
    """The stand-in when the download fails."""
    text = "".join(f"<p>{line}</p>" for line in sentences("electronic book", 60))
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as book:
        book.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        book.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
                      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" '
                      'media-type="application/oebps-package+xml"/></rootfiles></container>')
        book.writestr("book.opf", '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
                      'unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">'
                      'emulator-check</dc:identifier><dc:title>Emulator EPUB check</dc:title><dc:language>en</dc:language>'
                      '</metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>'
                      '<spine><itemref idref="c"/></spine></package>')
        book.writestr("c.xhtml", '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>One</title>'
                      f'</head><body><h1>Chapter one</h1>{text}</body></html>')


def content_uri(local, name):
    """Puts a file in the phone's Downloads and returns MediaStore's content: address for it."""
    shell("mkdir", "-p", "/sdcard/Download")
    adb("push", str(local), f"/sdcard/Download/{name}")
    said = shell("content", "call", "--uri", "content://media", "--method", "scan_file",
                 "--arg", f"/storage/emulated/0/Download/{name}", check=False)
    found = re.search(r"content://media/[\w/]+/\d+", said)
    if found:
        return found.group(0)
    for _ in range(15):
        rows = shell("content", "query", "--uri", "content://media/external/file", "--projection", "_id",
                     "--where", f"_display_name='{name}'", check=False)
        ids = re.findall(r"_id=(\d+)", rows)
        if ids:
            return f"content://media/external/file/{ids[-1]}"
        time.sleep(2)
    raise Failed(f"MediaStore has no content address for {name}: {said.strip()}")


class Check(Journey):
    def texts(self):
        return [t or d for t, d, _, _ in self.screen() if t or d]

    def swipe_up(self):
        size = re.findall(r"(\d+)x(\d+)", shell("wm", "size"))[-1]
        width, height = int(size[0]), int(size[1])
        shell("input", "swipe", str(width // 2), str(height * 7 // 10), str(width // 2), str(height * 4 // 10), "400")
        time.sleep(1)

    def seek(self, *wanted, swipes=10):
        """Like wait, scrolling down until it shows."""
        for _ in range(swipes):
            for _ in range(3):
                node = find(self.screen(), *wanted)
                if node:
                    return node
                time.sleep(1)
            self.swipe_up()
        raise Failed(f"Scrolled and never saw {' or '.join(wanted)}")

    def touch(self, node):
        shell("input", "tap", str(node[2]), str(node[3]))

    def tab(self, name):
        """The tab bar's word, which is the lowest one: a screen's title says the same."""
        self.wait(name)
        matches = [n for n in self.screen() if name in (n[0], n[1])]
        if not matches:
            raise Failed(f"Lost the {name} tab")
        self.touch(max(matches, key=lambda n: n[3]))
        time.sleep(1)

    def home(self):
        shell("am", "force-stop", PACKAGE)
        self.open_app()
        node = self.wait("Library", "Skip the guide")
        if "Skip the guide" in (node[0], node[1]):
            self.touch(node)
            self.wait("Library")

    def shared(self, *args):
        """Hands something to the share sheet, waits for it to be added, and opens it in the app."""
        said = shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", *args)
        if "Exception" in said or "Error:" in said:
            raise Failed(f"The share did not start: {said.strip()}")
        end = time.monotonic() + 240
        while True:
            screen = self.screen()
            button = find(screen, "Open Spoken Margins")
            if button:
                break
            if find(screen, "Problem", "Choose the matching episode", "There was nothing to add."):
                raise Failed(f"The import was refused: {[t for t, _, _, _ in screen if t]}")
            if time.monotonic() > end:
                raise Failed(f"Never saw the import finish: {[t for t, _, _, _ in screen if t]}")
            time.sleep(2)
        self.shot("added")
        self.touch(button)

    def share_text(self, title, tag):
        self.shared("-t", "text/plain", "--es", "android.intent.extra.SUBJECT", title,
                    "--es", "android.intent.extra.TEXT", " ".join(sentences(tag, 60)))

    def listen(self):
        """From an item's page: press its main button and see the position move."""
        self.tap(START, seconds=120)
        self.moves()
        self.shot("playing")

    def record(self):
        """On Now Playing."""
        node = self.wait("Record a Margin", seconds=120)
        time.sleep(1.5)  # the button ignores taps for 0.8 s after the screen opens (SETTLE_MS)
        self.touch(node)
        self.wait("Recording Margin")
        self.wait(r"Recording duration 0:0[3-9]", r"Recording duration 0:[1-5]\d")
        self.shot("recording")
        self.tap("Save Margin", "Save & resume")
        self.wait("Record a Margin")
        if find(self.screen(), "No Margin was saved"):
            raise Failed("The Margin was not saved")
        self.shot("saved")

    def margin_row(self):
        """Opens the Margins tab and returns a Margin's chevron, making a Margin first if there is none."""
        self.home()
        self.tab("Margins")
        try:
            return self.seek(r"Details, .*", swipes=4)
        except Failed:
            self.say("No Margin yet, so one is made")
        self.share_text("Emulator margin source", "margin source")
        self.listen()
        self.record()
        self.home()
        self.tab("Margins")
        return self.seek(r"Details, .*")

    def files(self):
        """The app's own files, with size and time. run-as works because this is the debug build."""
        out = shell("run-as", PACKAGE, "find", "files", "cache", "-type", "f", "-exec", "stat", "-c", "%n|%s|%Y", "{}", ";",
                    check=False)
        return {line.strip() for line in out.splitlines() if "|" in line}

    def chooser(self, before, pattern):
        """Waits for Android's share sheet, and checks a file matching `pattern` was written for it."""
        end = time.monotonic() + 120
        while True:
            top = [line for line in shell("dumpsys", "activity", "activities").splitlines() if "ResumedActivity" in line]
            if any(re.search(r"Chooser|Resolver|intentresolver|com\.android\.bluetooth", line) for line in top):
                break
            if time.monotonic() > end:
                raise Failed(f"The share sheet never opened. On screen: {self.texts()}")
            time.sleep(2)
        time.sleep(2)
        self.shot("share-sheet")
        made = [f for f in self.files() - before if re.search(pattern, f.split("|")[0]) and int(f.split("|")[1]) > 0]
        if not made:
            raise Failed(f"The share sheet opened but no new file matching {pattern} was found")
        path = made[0].split("|")[0]
        (self.out / Path(path).name).write_bytes(adb("exec-out", "run-as", PACKAGE, "cat", path, binary=True, check=False))
        self.say(f"File made: {', '.join(made)}")
        return ", ".join(Path(f.split("|")[0]).name for f in made)

    # 1
    def pdf(self):
        local = self.out / "emulator-check.pdf"
        make_pdf(local)
        uri = content_uri(local, local.name)
        self.share_file(uri, "application/pdf")
        self.listen()
        return "generated 3-page PDF"

    def share_file(self, uri, mime):
        # The read grant covers the data address and not an extra that `am` adds, so the address goes in both.
        self.shared("-d", uri, "-t", mime, "--eu", "android.intent.extra.STREAM", uri, "--grant-read-uri-permission")

    def epub(self):
        local = self.out / "emulator-check.epub"
        note = "Project Gutenberg 1952"
        try:
            request = urllib.request.Request(EPUB_URL, headers={"User-Agent": "emulator-check/1.0"})
            with urllib.request.urlopen(request, timeout=90) as response:
                data = response.read()
            if not zipfile.is_zipfile(io.BytesIO(data)):
                raise ValueError("not an EPUB")
            local.write_bytes(data)
        except (OSError, ValueError) as error:
            note = f"generated EPUB, the download failed: {error}"
            make_epub(local)
        self.say(note)
        self.share_file(content_uri(local, local.name), "application/epub+zip")
        self.listen()
        return note

    def article(self):
        errors = []
        for url in ARTICLES:
            try:
                shell("am", "force-stop", PACKAGE)
                self.shared("-t", "text/plain", "--es", "android.intent.extra.TEXT", url)
                self.listen()
                return url
            except Failed as error:
                errors.append(f"{url}: {error}")
                self.say(errors[-1])
        raise Failed("; ".join(errors))

    def clean(self):
        shell("pm", "clear", PACKAGE)
        shell("pm", "grant", PACKAGE, "android.permission.RECORD_AUDIO", check=False)
        shell("pm", "grant", PACKAGE, "android.permission.POST_NOTIFICATIONS", check=False)
        self.home()

    def report(self):
        """What the screen says and what the app's own process logged."""
        print(f"On screen: {self.texts()}", flush=True)
        pid = shell("pidof", PACKAGE, check=False).split()
        if pid:
            print(adb("logcat", "-d", f"--pid={pid[0]}", "*:I", check=False)[-12000:], flush=True)
        print(shell("run-as", PACKAGE, "find", "files", "-type", "f", check=False)[-4000:], flush=True)

    def epub_clean_real(self):
        self.clean()
        try:
            return self.epub()
        finally:
            self.report()

    def epub_clean_generated(self):
        self.clean()
        local = self.out / "emulator-generated.epub"
        make_epub(local)
        try:
            self.share_file(content_uri(local, local.name), "application/epub+zip")
            self.listen()
            return "generated EPUB"
        finally:
            self.report()

    def epub_after_pdf(self):
        self.clean()
        self.pdf()
        shell("am", "force-stop", PACKAGE)
        try:
            return self.epub()
        finally:
            self.report()

    # backup and restore
    def margin_count(self):
        """Every Margin chevron on the Margins tab, scrolling until nothing new shows."""
        self.home()
        self.tab("Margins")
        time.sleep(3)
        seen, last = set(), None
        for _ in range(6):
            screen = self.screen()
            seen |= {t or d for t, d, _, _ in screen if re.match(r"Details, ", t or d)}
            said = [t or d for t, d, _, _ in screen]
            if said == last:
                break
            last = said
            self.swipe_up()
        print(f"Margins tab: {sorted(seen)}", flush=True)
        print(f"Margins screen: {last}", flush=True)
        self.shot("margins")
        return seen

    def sums(self):
        out = shell("run-as", PACKAGE, "find", "files", "-type", "f", "-exec", "md5sum", "{}", ";", check=False)
        print(out[-5000:], flush=True)
        return {line.split()[0]: line.split(None, 1)[1] for line in out.splitlines()
                if re.search(r"\.(m4a|caf|wav|aac|mp4)\s*$", line)}

    def restore_round(self):
        self.clean()
        made = []
        for label, make in [("text", self.text_item), ("pdf", self.pdf), ("article", self.article), ("podcast", self.podcast)]:
            try:
                self.home()
                make()
                if label != "podcast":  # the podcast check records its own
                    self.record()
                made.append(label)
            except Exception as error:
                print(f"Could not make a Margin on the {label}: {error}", flush=True)
        print(f"Margins made on: {made}", flush=True)
        before_rows, before_sums = self.margin_count(), self.sums()
        self.home()
        self.tab("Settings")
        self.touch(self.seek("Friends & Sharing"))
        self.touch(self.seek("Back up all Margins"))
        end = time.monotonic() + 120
        while True:
            zips = [f.split("|")[0] for f in self.files() if "Spoken-Margins-backup.zip|" in f and int(f.split("|")[1]) > 0]
            if zips:
                break
            if time.monotonic() > end:
                raise Failed(f"No backup file. On screen: {self.texts()}")
            time.sleep(2)
        time.sleep(5)
        print(f"After backup, on screen: {self.texts()}", flush=True)
        print("Left-out note: " + shell("run-as", PACKAGE, "cat", zips[0] + ".note", check=False), flush=True)
        local = self.out / "Spoken-Margins-backup.zip"
        local.write_bytes(adb("exec-out", "run-as", PACKAGE, "cat", zips[0], binary=True, check=False))
        print(f"Backup size {local.stat().st_size}", flush=True)
        with zipfile.ZipFile(local) as outer:
            for name in outer.namelist():
                data = outer.read(name)
                print(f"  {name} {len(data)} bytes", flush=True)
                if zipfile.is_zipfile(io.BytesIO(data)):
                    with zipfile.ZipFile(io.BytesIO(data)) as inner:
                        for entry in inner.infolist():
                            print(f"    {entry.filename} {entry.file_size}", flush=True)
                            if entry.filename.endswith(".json"):
                                print("      " + inner.read(entry).decode("utf-8", "replace")[:1500], flush=True)
                else:
                    print(f"    starts {data[:200]!r}", flush=True)
        # Erase the app, then restore from Downloads through the system file picker.
        shell("input", "keyevent", "KEYCODE_HOME")
        self.clean()
        print(f"Margins after erasing: {len(self.margin_count())}", flush=True)
        content_uri(local, local.name)
        for attempt in (1, 2):
            self.home()
            self.tab("Settings")
            self.touch(self.seek("Friends & Sharing"))
            self.touch(self.seek("Restore from a backup"))
            time.sleep(4)
            if not find(self.screen(), r"Spoken-Margins-backup.*"):
                self.tap("Show roots")
                self.tap("Downloads")
            self.tap(r"Spoken-Margins-backup.*")
            time.sleep(5)
            end = time.monotonic() + 300
            while find(self.screen(), "Working…"):
                if time.monotonic() > end:
                    raise Failed("Restore never finished")
                time.sleep(3)
            print(f"Restore {attempt} said: {self.texts()}", flush=True)
            self.shot(f"restore{attempt}")
            if attempt == 1:
                after_rows, after_sums = self.margin_count(), self.sums()
        lost = [path for digest, path in before_sums.items() if digest not in after_sums]
        print(f"Rows before {len(before_rows)}, after {len(after_rows)}", flush=True)
        print(f"Recording-type files before {len(before_sums)}; not byte-identical after restore: {lost}", flush=True)
        if len(after_rows) < len(before_rows) or not after_rows:
            raise Failed(f"Margins before {len(before_rows)}, after {len(after_rows)}")
        return f"Margins on {made}; rows {len(before_rows)} before and {len(after_rows)} after"

    def text_item(self):
        self.share_text("Emulator restore text", "restore text")
        self.listen()

    # 2
    def podcast(self):
        errors = []
        for feed in FEEDS:
            try:
                self.follow(feed)
                break
            except Failed as error:
                errors.append(f"{feed}: {error}")
                self.say(errors[-1])
        else:
            raise Failed("No feed could be followed. " + "; ".join(errors))
        self.shot("followed")
        self.tap(r"Play the newest from .+")
        self.state("PLAYING", seconds=420)
        self.moves()
        self.shot("episode")
        self.record()
        self.home()
        self.tab("Margins")
        self.seek(r"Details, .*")
        self.shot("margins")
        return feed

    def follow(self, feed):
        self.home()
        self.tab("Following")
        if find(self.screen(), r"Play the newest from .+"):
            return
        self.tap("Follow a show")
        self.tap("Paste an RSS feed link")
        time.sleep(2)
        shell("input", "text", feed)
        time.sleep(1)
        if "mInputShown=true" in shell("dumpsys", "input_method"):
            shell("input", "keyevent", "KEYCODE_BACK")  # closes the keyboard, which would be tapped instead
            time.sleep(1)
        self.tap("Follow")
        self.wait(r"Play the newest from .+", seconds=120)

    # 3
    def backup(self):
        self.margin_row()
        self.home()
        self.tab("Settings")
        self.touch(self.seek("Friends & Sharing"))
        button = self.seek("Back up all Margins")
        before = self.files()
        time.sleep(1)  # a second apart, so a rewritten file has a new time
        self.touch(button)
        return self.chooser(before, r"Spoken-Margins-backup\.zip$")

    def share_margin(self):
        self.touch(self.margin_row())
        self.touch(self.seek("Share this Margin"))
        button = self.wait("Send 1 Margin")
        before = self.files()
        time.sleep(1)
        self.touch(button)
        return self.chooser(before, r"SharedPackages/")

    # 4
    def voices(self):
        self.home()
        self.tab("Settings")
        self.touch(self.seek("Listening"))
        # The row's value, not the "Voice" heading above it, which says the same as the row's title.
        self.tap(r"Kitten \(Jasper\)", "Choose a voice", "Kokoro", r"Phone voice.*")
        self.wait("Voices")

    def play_in(self, name, row):
        self.touch(row)
        time.sleep(2)
        self.shot("chosen")
        self.tap("Back")
        self.wait(re.escape(name))  # the Listening page's Voice row now says it
        self.share_text(f"Emulator {name} check", f"{name} voice")
        self.listen()

    def kokoro(self):
        self.voices()
        node = self.seek("Download Kokoro", "Try Kokoro again", "Hear a sample of Kokoro")
        if "Hear a sample of Kokoro" not in (node[0], node[1]):
            self.touch(node)
            time.sleep(3)
            confirm = find(self.screen(), "Download")  # asked only on a metered network
            if confirm:
                self.touch(confirm)
        end = time.monotonic() + 900
        while True:
            screen = self.screen()
            if find(screen, "Hear a sample of Kokoro"):
                break
            if find(screen, r"Couldn't download Kokoro.*", "The download didn’t finish", r"This phone doesn't have the memory.*"):
                raise Failed(f"The download failed: {[t for t, _, _, _ in screen if t]}")
            if time.monotonic() > end:
                raise Failed(f"Kokoro was not ready after 15 minutes: {[t for t, _, _, _ in screen if t]}")
            # Its progress and buttons can sit below the fold.
            self.swipe_up()
            time.sleep(8)
        self.play_in("Kokoro", self.wait("Kokoro"))
        return "downloaded and played; which voice made the sound is not checked"

    def phone_voice(self):
        engines = shell("cmd", "package", "query-services", "--brief", "-a", "android.intent.action.TTS_SERVICE", check=False)
        if "/" not in engines:
            raise NotTried("this image has no speech engine, so there is no phone voice to use")
        self.voices()
        self.play_in("Phone voice", self.seek("Phone voice"))
        return f"engine: {' '.join(engines.split())[:200]}"


CHECKS = [("backup-restore", Check.restore_round)]


def keep_evidence(check):
    """Screenshot, screen xml, logcat; prints what the screen said and the last log lines that matter."""
    try:
        said = check.texts()
        check.shot("failed")
        print(f"On screen: {said}", flush=True)
        log = adb("logcat", "-d", check=False)
        (check.out / "logcat.txt").write_text(log)
        (check.out / "media_session.txt").write_text(shell("dumpsys", "media_session", check=False))
        pid = shell("pidof", PACKAGE, check=False).strip()
        wanted = r"spokenmargins|AndroidRuntime|FATAL|DEBUG\s+:|onnxruntime|ExoPlayer|TextToSpeech|MediaProvider.*Exception"
        if pid:
            wanted += rf"|^\S+ \S+\s+{pid.split()[0]}\s"
        lines = [line for line in log.splitlines() if re.search(wanted, line, re.IGNORECASE)] or log.splitlines()
        print("\n".join(line[:300] for line in lines[-40:]), flush=True)
    except Exception as error:  # the evidence must never stop the next check
        print(f"Could not keep the evidence: {error}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    out = parser.parse_args().out
    out.mkdir(parents=True, exist_ok=True)
    summary = []
    for name, run in CHECKS:
        (out / name).mkdir(exist_ok=True)
        check = Check(out / name)
        failed = False
        try:
            check.say(f"== {name}")
            shell("am", "force-stop", PACKAGE)
            shell("input", "keyevent", "KEYCODE_HOME")  # leaves a share sheet the last check opened
            adb("logcat", "-c", check=False)
            line = f"{name}: PASS ({run(check)})"
        except NotTried as reason:
            line = f"{name}: NOT TRIED({reason})"
        except Exception as error:
            traceback.print_exc()
            line = f"{name}: FAIL({error})"
            failed = True
        summary.append(line)
        try:
            check.say(line)
            if failed:
                keep_evidence(check)
        except Exception as error:
            print(f"{line}\nCould not record it: {error}", flush=True)
        (out / "summary.txt").write_text("\n".join(summary) + "\n")
    print("== SUMMARY\n" + "\n".join(summary), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
