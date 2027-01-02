#!/usr/bin/env python3
"""A fourth set of areas for the Android app on a running emulator, run on its own:
android_emulator_fourth_journey.py --out DIR SECTION [SECTION...]

Spoken words and a friend's voice (#7284, #6943, #6944) need a google_apis image with en-US installed
(android_speech_helper/prepare.sh), espeak-ng and parecord on the computer running the emulator, and numpy. The rest
run on any image. What is heard is what the emulator's own sound output carried, compared with the sentence that was
spoken into its microphone; no person listens.

android_emulator_files/slipway-map.spokenmargins is a map-only packet for slipway-walk.txt, written by
SessionKitSharing's ListeningMapPacketBuilder (the iPhone's own exporter) on a Linux host, not on an iPhone.
"""
import argparse
import json
import subprocess
import sys
import time
import re
import urllib.request
from pathlib import Path

from android_emulator_areas_journey import words
from android_emulator_journey import MAIN, PACKAGE, Failed, Journey, adb, find, shell
from android_emulator_more_journey import epub
from android_emulator_third_journey import VAULT, Third

FILES = Path(__file__).resolve().parent / "android_emulator_files"
SPOKEN = "The ferry leaves the harbor at noon on Friday."
OTHER = "Purple elephants never borrow the accountant's umbrella."
SPOTIFY = "https://open.spotify.com/episode/6sjIbj427d3ZTT8aTzIDHH"  # NASA's "Artemis Geology Training"
YOUTUBE = "https://youtu.be/21X5lGlDOfg"
NASA = "https://www.nasa.gov/feeds/podcasts/houston-we-have-a-podcast"
BUSY = "https://hnrss.org/newest"  # a public feed with new items every minute
ZOTERO = "https://www.zotero.org/groups/2183860/dried_fish_matters"
APPLE_NASA = "1262594123"  # its episodes run about an hour
DOWNLOADS = "content://com.android.providers.downloads.documents/root/downloads"


def say_to_file(text, path):
    subprocess.run(["espeak-ng", "-s", "130", "-w", str(path), text], check=True)


def samples(path):
    import numpy

    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", "16000", "-f", "s16le", "-"],
                         check=True, capture_output=True).stdout
    return numpy.frombuffer(raw, dtype=numpy.int16).astype(float)


def likeness(heard, wanted):
    """The best normalised correlation of any one-second piece of `wanted` anywhere in `heard`, 0 to 1."""
    import numpy

    size = 16000
    long = samples(heard)
    short = samples(wanted)
    best = 0.0
    for start in range(0, max(1, len(short) - size), size // 2):
        piece = short[start:start + size]
        piece = piece - piece.mean()
        norm = numpy.linalg.norm(piece)
        if len(piece) < size or norm < size ** 0.5 * 200 or len(long) < size:  # silence matches anything
            continue
        length = len(long) + size
        found = numpy.fft.irfft(numpy.fft.rfft(long, length) * numpy.conj(numpy.fft.rfft(piece, length)), length)
        found = found[:len(long) - size]
        energy = numpy.cumsum(numpy.concatenate(([0.0], long ** 2)))
        window = numpy.sqrt(numpy.maximum(energy[size:] - energy[:-size], size * 200.0 ** 2))[:len(found)]
        best = max(best, float(numpy.max(numpy.abs(found) / (window * norm))))
    return best


class Fourth(Third):
    def speak(self, text=SPOKEN):
        path = self.j.out / "spoken.wav"
        say_to_file(text, path)
        subprocess.run(["paplay", "--device=emulator", str(path)], check=True, timeout=60)

    def capture(self, name):
        """Starts recording what the emulator plays; the returned function stops it and gives the file."""
        path = self.j.out / f"{name}-heard.wav"
        process = subprocess.Popen(["parecord", "--device=emulator.monitor", "--file-format=wav", "--rate=16000",
                                    "--channels=1", str(path)])

        def stop():
            process.terminate()
            process.wait(timeout=30)
            return path
        return stop

    def compare(self, heard, what):
        say_to_file(SPOKEN, self.j.out / "spoken.wav")
        say_to_file(OTHER, self.j.out / "other.wav")
        same = likeness(heard, self.j.out / "spoken.wav")
        different = likeness(heard, self.j.out / "other.wav")
        self.j.say(f"{what}: likeness to the spoken sentence {same:.2f}, to a sentence nobody said {different:.2f}")
        if same < 0.3 or same < 2 * different:
            raise Failed(f"{what} does not carry the spoken sentence")

    def screen_words(self):
        return " | ".join(n[0] or n[1] for n in self.j.screen() if n[0] or n[1])

    def record_aloud(self, text=SPOKEN):
        self.tap("Record a Margin")
        self.j.wait("Recording Margin")
        time.sleep(2)
        self.speak(text)
        time.sleep(3)
        self.shot("recording")
        self.tap("Save Margin", "Save & resume")
        time.sleep(5)

    # Spoken words (#7284, #6943).

    def spoken_words(self):
        self.clear()
        adb("logcat", "-c", check=False)
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.now_playing_for("Harbor notes")
        time.sleep(8)
        self.record_aloud()
        self.j.pause()
        self.start("Margins")
        self.j.wait(r"(?is).*ferry.*(noon|friday).*|(?is).*(noon|friday).*ferry.*", seconds=180)
        self.j.say(f"Margins tab: {self.screen_words()}")
        self.shot("words")
        self.press(r"Details, .+")
        time.sleep(3)
        self.shot("words-detail")
        shell("input", "keyevent", "KEYCODE_HOME")
        shell("am", "force-stop", PACKAGE)
        self.start("Margins")
        self.j.wait(r"(?is).*ferry.*", seconds=60)
        self.shot("words-reopened")
        self.j.say(f"After close and reopen: {self.screen_words()}")
        written = self.app_files("*.m4a")
        self.pull(written[0], "margin.m4a")
        self.compare(self.j.out / "margin.m4a", "The saved recording")

    # A friend's file from another app, and their voice (#6944).

    def friend_voice(self):
        text = words("harbor", "ferry", "breakwater")
        self.clear()
        self.share_text("Harbor notes", text)
        self.now_playing_for("Harbor notes")
        time.sleep(15)
        self.record_aloud()
        self.j.pause()
        self.open_item("Harbor notes")
        self.press("Share Margins")
        self.j.wait("Send 1 Margin", seconds=60)
        self.tap("Your name")
        self.type("Ana")
        self.keyboard_away()
        self.tap("Send 1 Margin")
        time.sleep(8)
        written = self.app_files("*.spokenmargins")
        if not written:
            raise Failed("No packet file was written")
        path = self.j.out / "from-ana.spokenmargins"
        self.pull(written[0], path.name)
        self.back()
        self.clear()
        self.share_text("Harbor notes", text)
        self.push(path)
        self.from_files(path.name)
        self.j.wait("From Ana", seconds=180)
        self.shot("arrival-from-files")
        self.j.say(f"Arrival: {self.screen_words()}")
        stop = self.capture("friend")
        try:
            self.press(r"Hear it.*")
            time.sleep(15)
            self.shot("arrival-hearing")
        finally:
            heard = stop()
        self.compare(heard, "What played after Hear it")

    def files_app(self):
        """The Files app, freshly: it keeps a selection from last time otherwise."""
        for package in ("com.google.android.documentsui", "com.android.documentsui"):
            shell("am", "force-stop", package, check=False)
        shell("am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", DOWNLOADS, "-t", "vnd.android.document/root")
        time.sleep(4)

    def from_files(self, name):
        """Taps a file in the Files app, as another app handing it over does."""
        self.files_app()
        self.pick(name)
        time.sleep(2)
        if self.has("Open with", "Just once", r"Open with .*", seconds=4):
            self.shot("open-with-choice")
            self.tap(r"Spoken Margins", seconds=10) if self.has("Spoken Margins", seconds=2) else None
            if self.has("Just once", seconds=3):
                self.tap("Just once")

    # Getting things in (#6937).

    def epub_from_files(self):
        self.clear()
        self.share_text("Harbor notes", words("harbor"))
        path = Path("/tmp/emulator-book.epub")
        epub(path)
        self.push(path)
        self.from_files(path.name)
        self.j.wait("Added to Library", seconds=120)
        self.shot("epub-open-with")
        self.tap("Open Spoken Margins")
        self.listen("epub-open-with-playing")

    def audio_from_files(self):
        """Audio has no open-with entry on either app; another app hands it over with Share."""
        self.clear()
        self.share_text("Harbor notes", words("harbor"))
        self.push(Path("Contracts/fixtures/audio/evidence-length-48k-stereo.mp3"), "emulator-talk.mp3")
        self.files_app()
        node = self.seek("emulator-talk.mp3")
        self.hold(node)
        self.tap("Share")
        time.sleep(3)
        self.shot("audio-share-sheet")
        self.tap("Spoken Margins", seconds=30)
        self.j.wait("Added to Library", seconds=120)
        self.shot("audio-shared")
        self.tap("Open Spoken Margins")
        self.listen("audio-shared-playing")

    def outcome(self, link, name, seconds=240):
        self.clear()
        self.add_link(link)
        self.said("Added to Library", "Choose the matching episode", r".*could not.*", r".*couldn't.*",
                  r".*did not.*", r".*No readable.*", r".*took too long.*", seconds=seconds)
        time.sleep(3)
        self.shot(name)
        self.j.say(f"{name}, {link}: {self.screen_words()}")

    def spotify(self):
        self.outcome(SPOTIFY, "link-spotify")
        if self.has("Choose the matching episode", seconds=2):
            self.tap(r".*% match.*")
            self.said("Added to Library", seconds=240)
        if not self.has("Added to Library", seconds=3):
            raise Failed("The Spotify link was not added")
        self.press("Open")
        self.listen("link-spotify-playing")

    def youtube(self):
        self.outcome(YOUTUBE, "link-youtube")

    # Following (#6938).

    def follow(self, link):
        self.follow_sheet()
        self.tap("Paste an RSS feed link", "Paste a feed or invite link")
        self.type(link)
        self.keyboard_away()
        self.press("Follow")

    def new_counts(self):
        self.clear()
        self.follow(BUSY)
        self.j.wait(r".*Hacker News.*", seconds=180)
        time.sleep(3)
        self.start("Following")
        self.shot("counts-before")
        self.j.say(f"Just followed: {self.screen_words()}")
        time.sleep(240)
        for _ in range(3):
            shell("input", "swipe", "540", "330", "540", "1700", "900")
            self.shot("counts-pulled")
            if self.has(r"(?s).*\b\d+\+? new\b.*", seconds=45):
                break
        self.j.wait(r"(?s).*\b\d+\+? new\b.*", seconds=30)
        self.shot("counts-after")
        self.j.say(f"After a refresh: {self.screen_words()}")

    def hear_less(self):
        self.clear()
        self.follow(NASA)
        self.j.wait(r".*Houston We Have a Podcast.*", seconds=240)
        self.start("Following")
        self.tap(r".*Houston We Have a Podcast.*")
        self.press("Hear less")
        header = self.j.wait("Skip episodes about", seconds=30)
        time.sleep(2)
        self.shot("hear-less-words")
        chips = [n for n in self.j.screen() if n[3] > header[3] and re.fullmatch(r"[A-Za-z’'-]{4,}", n[0])]
        if not chips:
            raise Failed(f"No word to skip was offered: {self.screen_words()}")
        word = min(chips, key=lambda n: (n[3], n[2]))
        self.touch(word)
        self.j.wait(r"(?s)Skipping .*", seconds=30)
        self.shot("hear-less-chosen")
        self.seek(r"Skipped by your rules \(\d+\)")
        self.press("Show")
        self.seek(r"(?s).*Skipped: about.*")
        self.shot("hear-less-skipped")
        self.j.say(f"Rule for “{word[0]}”: {self.screen_words()}")
        self.start("Following")
        self.tap("Hear less rules")
        self.j.wait("Words skipped", seconds=30)
        self.shot("hear-less-rules")

    def papers(self):
        self.clear()
        self.follow(ZOTERO)
        time.sleep(30)
        self.shot("papers-followed")
        self.start("Following")
        self.j.say(f"Following: {self.screen_words()}")
        self.tap(r"(?i).*dried fish.*", seconds=60)
        self.seek("Add")
        self.shot("papers-list")
        self.press("Add")
        self.j.wait("In Library", "Open", seconds=180)
        self.shot("papers-added")
        self.j.say(f"Paper list: {self.screen_words()}")

    def follow_list(self):
        self.clear()
        path = Path("/tmp/emulator-follow-list.json")
        path.write_text('{"schemaVersion":"spoken-margins.link-list.v1","title":"Science brief","followList":"Science",'
                        '"entries":[{"url":"https://en.wikipedia.org/wiki/Marginalia","title":"Marginalia"},'
                        f'{{"url":"{NASA}","follow":true,"title":"Houston"}}]}}')
        self.push(path)
        self.choose_file(path.name)
        self.j.wait(r"(?s).*Saved as the collection.*", r"Follow Houston", seconds=240)
        self.shot("follow-list-added")
        self.press("Follow Houston")
        time.sleep(30)
        self.shot("follow-list-followed")
        self.start("Following")
        time.sleep(5)
        self.shot("follow-list-following")
        self.j.say(f"Following after the list: {self.screen_words()}")

    # The sleep timer running out (#6939).

    def sleep_end_of_article(self):
        self.clear()
        self.share_text("Short walk", "One short sentence about the harbor. " * 8)
        self.now_playing_for("Short walk")
        self.tap("Sleep timer")
        self.press("End of article")
        self.j.wait(r"Stopped at the end of the article\.", seconds=300)
        self.shot("sleep-end-of-article")

    def sleep_minutes(self):
        self.clear()
        lookup = f"https://itunes.apple.com/lookup?id={APPLE_NASA}&entity=podcastEpisode&limit=1"
        with urllib.request.urlopen(lookup, timeout=30) as reply:
            results = json.load(reply)["results"]
        self.add_link(next(r["trackViewUrl"] for r in results if r.get("wrapperType") == "podcastEpisode"))
        self.said("Added to Library", seconds=240)
        self.press("Open")
        self.listen("sleep-episode")
        self.j.play()
        if not self.has("Sleep timer", seconds=5):
            self.tap(r"Open Now Playing")
        self.tap("Sleep timer")
        self.press("15 minutes")
        set_at = time.monotonic()
        time.sleep(3)
        self.shot("sleep-set")
        while time.monotonic() - set_at < 13 * 60:
            time.sleep(60)
        now = self.j.session()
        if not now or now[0] != "PLAYING":
            raise Failed(f"Playback stopped before the timer was due: {now}")
        self.j.say(f"13 minutes on: {now[0]} at {now[1]} ms")
        place = self.j.state("PAUSED", seconds=240)
        self.j.say(f"PAUSED at {place} ms, {time.monotonic() - set_at:.0f} s after choosing 15 minutes")
        self.j.wait(r"Sleep timer paused playback\.", seconds=30)
        self.shot("sleep-ran-out")

    # Skim (#6940).

    def skim(self):
        self.clear()
        text = (FILES / "slipway-walk.txt").read_text()
        self.share_text("Slipway walk", text)
        self.push(FILES / "slipway-map.spokenmargins")
        self.choose_file("slipway-map.spokenmargins")
        self.j.wait("Add the Listening Map", seconds=120)
        self.shot("map-arrival")
        self.press("Add the Listening Map")
        self.press("Open the item")
        self.listen("skim-before")
        if not self.has("Skim ahead", seconds=8):
            self.tap(r"Open Now Playing", "Slipway walk")
        before = self.j.session()[1]
        stop = self.capture("skim")
        try:
            self.tap("Skim ahead")
            self.j.wait(r"(?s).*Summary \d.*", seconds=30)
            self.shot("skim-summary")
            time.sleep(8)
        finally:
            stop()
        self.tap("Done") if self.has("Done", seconds=3) else None
        time.sleep(3)
        after = self.j.pause()
        self.shot("skim-after")
        if after <= before + 10_000:
            raise Failed(f"Skim left the place at {after} ms, from {before} ms")
        self.j.say(f"Skim ahead: {before} ms to {after} ms")

    # Linked Obsidian notes (#6946).

    def linked_notes(self):
        self.clear()
        shell("rm", "-rf", VAULT)
        shell("mkdir", "-p", VAULT)
        own = "My own page about the harbor."
        shell("sh", "-c", f"echo '{own}' > '{VAULT}/Harbor notes.md'")
        self.notes("Harbor notes", "harbor", "ferry", "breakwater")
        self.write_margin("Harbor notes", "A first thought")  # Export is offered once there is a Margin
        self.export_page("Notes folders")
        self.press("Choose a notes folder")
        time.sleep(3)
        if not self.has("Vault", seconds=5):
            self.tap("Documents")
        self.press("Vault")
        self.tap("USE THIS FOLDER", "Use this folder")
        self.tap("ALLOW", "Allow")
        time.sleep(5)
        self.press("Link notes for Obsidian")
        time.sleep(3)
        self.shot("linking-on")
        self.write_margin("Harbor notes", "The ferry matters here")
        time.sleep(30)
        written = shell("find", VAULT, "-type", "f", "-name", "*.md").splitlines()
        self.j.say(f"Notes folder holds: {written}")
        for number, name in enumerate(written):
            body = shell("cat", name)
            (self.j.out / f"vault-{number}.md").write_text(body)
            self.j.say(f"--- {name}\n{body}")
        if not any("[[Harbor notes]]" in shell("cat", name) for name in written):
            raise Failed("No note links to the listener's own page")
        if shell("cat", f"{VAULT}/Harbor notes.md").strip() != own:
            raise Failed("The listener's own page was changed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("sections", nargs="+")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    journey = Journey(args.out)
    screens = Fourth(journey)
    failed = []
    adb("logcat", "-c", check=False)
    for name in args.sections:
        journey.say(f"Area: {name}")
        try:
            getattr(screens, name)()
            journey.say(f"Area {name}: PASS")
        except Exception as error:  # the next section still runs
            journey.say(f"Area {name}: FAIL: {error}")
            journey.shot(f"failed-{name}")
            failed.append(name)
        (args.out / f"logcat-{name}.txt").write_bytes(adb("logcat", "-d", binary=True, check=False))
        adb("logcat", "-c", check=False)
    journey.say(f"Failed: {', '.join(failed)}" if failed else "PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
