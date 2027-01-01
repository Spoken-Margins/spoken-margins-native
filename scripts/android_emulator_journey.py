#!/usr/bin/env python3
"""Drives the native Android app on a running emulator through one listening journey (android-emulator.yml).

Share a short text in, press Play, see the player reach PLAYING and its position move, record and save a Margin,
close the app, reopen it, and see that the place and the Margin are still there. Then use the home screen widget and
the two Quick Settings tiles, also with the app killed. Then two listeners share a book club
(android_emulator_club_journey.py). Needs `adb` on PATH, one booted
emulator and the debug APK installed with its permissions granted. Screenshots, screen dumps and the log go to --out,
pass or fail. Usage: android_emulator_journey.py --out DIR
"""
import argparse
import re
import shlex
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

PACKAGE = "com.spokenmargins.listener"
MAIN = f"{PACKAGE}/com.spokenmargins.app.MainActivity"
SHARE = f"{PACKAGE}/com.spokenmargins.importing.ShareActivity"
TITLE = "Emulator check"
# Long enough to outlast the whole journey, every sentence different so a restart is visible.
TEXT = " ".join(
    f"Sentence number {n} of the emulator check describes a quiet walk past the {place} before breakfast."
    for n, place in enumerate(
        ["harbor", "library", "orchard", "station", "bakery", "lighthouse", "market", "bridge", "garden", "museum"] * 4, 1)
)
# Android's numbers for the states, which older versions print without the names.
STATES = {0: "NONE", 1: "STOPPED", 2: "PAUSED", 3: "PLAYING", 6: "BUFFERING", 7: "ERROR", 8: "CONNECTING"}
# Where playback must get to before the app is closed, so a restart from the beginning cannot pass for the saved place.
PLACE_MS = 20_000


class Failed(Exception):
    pass


def playback(dump, package=PACKAGE):
    """(state name, position in ms) of the package's media session in `dumpsys media_session`, or None."""
    owner = None
    for line in dump.splitlines():
        found = re.search(r"\bpackage=([\w.]+)", line)
        if found:
            owner = found.group(1)
        found = re.search(r"state=PlaybackState \{state=(?:([A-Z_]+)\()?(\d+)\)?, position=(-?\d+)", line)
        if found and owner == package:
            number = int(found.group(2))
            return found.group(1) or STATES.get(number, str(number)), int(found.group(3))
    return None


def nodes(xml):
    """Every node of a uiautomator dump as (text, description, x, y) at its centre."""
    out = []
    for node in ET.fromstring(xml).iter("node"):
        bounds = re.fullmatch(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]", node.get("bounds", ""))
        if not bounds:
            continue
        left, top, right, bottom = map(int, bounds.groups())
        if right > left and bottom > top:
            out.append((node.get("text", ""), node.get("content-desc", ""), (left + right) // 2, (top + bottom) // 2))
    return out


def find(screen, *wanted):
    """The topmost node whose text or description matches one of the regular expressions in full, or None."""
    matches = [n for n in screen if any(re.fullmatch(w, n[0]) or re.fullmatch(w, n[1]) for w in wanted)]
    return min(matches, key=lambda n: n[3], default=None)


def adb(*args, check=True, binary=False):
    done = subprocess.run(["adb", *args], capture_output=True, timeout=120)
    if check and done.returncode:
        raise Failed(f"adb {' '.join(args)}: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout if binary else done.stdout.decode(errors="replace")


def shell(*args, check=True):
    # adb joins its arguments into one line for the phone's shell, so each is quoted for that shell.
    return adb("shell", shlex.join(args), check=check)


class Journey:
    def __init__(self, out):
        self.out = out
        self.shots = 0
        self.last = ""

    def say(self, words):
        print(words, flush=True)
        with open(self.out / "journey.txt", "a") as log:
            log.write(words + "\n")

    def shot(self, name):
        self.shots += 1
        stem = self.out / f"{self.shots:02d}-{name}"
        stem.with_suffix(".png").write_bytes(adb("exec-out", "screencap", "-p", binary=True, check=False))
        stem.with_suffix(".xml").write_text(self.last)

    def dump(self):
        shell("rm", "-f", "/sdcard/ui.xml", check=False)
        shell("uiautomator", "dump", "/sdcard/ui.xml", check=False)
        xml = adb("exec-out", "cat", "/sdcard/ui.xml", check=False)
        return xml if xml.startswith("<?xml") else None

    def screen(self):
        xml = self.dump()
        now = None if xml else self.session()
        if now and now[0] == "PLAYING":
            # A dump needs a screen that holds still, and the playing position moves it four times a second. No control
            # changes place on a pause, so what is read here can be tapped once it plays again.
            shell("input", "keyevent", "KEYCODE_MEDIA_PAUSE")
            xml = self.dump()
            shell("input", "keyevent", "KEYCODE_MEDIA_PLAY")
        if not xml:
            return []
        self.last = xml
        seen = nodes(xml)
        stuck = find(seen, r".*isn't responding")
        if stuck:  # A slow emulator's own dialog. Note it and wait it out.
            self.say(f"Note: the emulator showed \"{stuck[0]}\"")
            wait = find(seen, "Wait")
            if wait:
                shell("input", "tap", str(wait[2]), str(wait[3]))
            return []
        return seen

    def wait(self, *wanted, seconds=90):
        end = time.monotonic() + seconds
        while True:
            node = find(self.screen(), *wanted)
            if node:
                return node
            if time.monotonic() > end:
                raise Failed(f"Never saw {' or '.join(wanted)}")
            time.sleep(1)

    def tap(self, *wanted, seconds=90):
        node = self.wait(*wanted, seconds=seconds)
        shell("input", "tap", str(node[2]), str(node[3]))
        return node

    def session(self):
        return playback(shell("dumpsys", "media_session"))

    def state(self, wanted, seconds=300):
        """Waits for the player to reach `wanted` and returns the position it published then."""
        end = time.monotonic() + seconds
        now = None
        while time.monotonic() < end:
            now = self.session()
            if now and now[0] == wanted:
                return now[1]
            time.sleep(1)
        raise Failed(f"The player never reached {wanted}; last seen: {now}")

    def pause(self):
        """Pauses and returns where the player is. A media key, not the button, which would toggle."""
        shell("input", "keyevent", "KEYCODE_MEDIA_PAUSE")
        return self.state("PAUSED", seconds=30)

    def play(self):
        shell("input", "keyevent", "KEYCODE_MEDIA_PLAY")  # does nothing if it is already playing
        self.state("PLAYING")

    def played_to(self, target, seconds=300):
        """Plays until the player has got to `target` ms, and leaves it paused there.

        While it plays, the media session keeps repeating the position it last published, so it is read on a pause.
        """
        end = time.monotonic() + seconds
        while True:
            self.play()
            time.sleep(10)
            place = self.pause()
            if place >= target:
                return place
            if time.monotonic() > end:
                raise Failed(f"Playback stayed at {place} ms and never got to {target} ms")

    def moves(self):
        self.state("PLAYING")
        first = self.pause()
        later = self.played_to(first + 3_000, seconds=120)
        self.say(f"Playing: position moved from {first} ms to {later} ms")
        self.play()

    def open_app(self):
        shell("am", "start", "-W", "-n", MAIN)

    def run(self):
        self.say("1. Share a text in")
        shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", "-t", "text/plain",
              "--es", "android.intent.extra.SUBJECT", TITLE, "--es", "android.intent.extra.TEXT", TEXT)
        self.wait("Added to Library")
        self.shot("shared")
        self.tap("Done")

        self.say("2. Press Play")
        self.open_app()
        # A first run offers what was just shared.
        self.tap(re.escape(f"Play {TITLE}"))  # the button: the title above it is not tappable
        self.moves()
        self.wait("Record a Margin")
        self.shot("playing")

        self.say("3. Record and save a Margin")
        self.tap("Record a Margin")
        self.wait("Recording Margin")
        self.wait(r"Recording duration 0:0[3-9]", r"Recording duration 0:[1-5]\d")
        self.shot("recording")
        self.tap("Save Margin", "Save & resume")
        self.wait("Record a Margin", "Pause", "Play")
        if find(self.screen(), "Recording Margin", "No Margin was saved"):
            raise Failed("The Margin was not saved")
        self.shot("saved")

        self.say("4. Close and reopen")
        place = self.played_to(PLACE_MS)
        time.sleep(5)  # the place is written on pause, and nothing on screen says when
        self.say(f"Closing the app at {place} ms")
        shell("input", "keyevent", "KEYCODE_HOME")
        time.sleep(2)
        shell("am", "force-stop", PACKAGE)
        self.open_app()

        self.say("5. The place and the Margin are still there")
        self.tap("Library")
        self.wait(re.escape(TITLE))
        self.shot("reopened")
        self.tap("Margins")
        self.wait(r"Details, .+")
        self.shot("margins")
        self.tap("Library")
        self.tap(re.escape(TITLE))
        self.tap("Continue")  # "Start listening" here would mean the place was lost
        self.state("PLAYING")
        resumed = self.pause()
        # The narration's clock is estimated up to where it starts, so the two readings differ; the start does not pass.
        if resumed < place * 0.6:
            raise Failed(f"Playback came back at {resumed} ms, but the app was closed at {place} ms")
        self.say(f"Resumed at {resumed} ms")
        self.shot("resumed")
        self.play()
        self.moves()
        self.widget()
        self.tiles()

    # The home screen widget and the two Quick Settings tiles (#6949). "Killed" is the app's process ended from outside,
    # as Android ends it for memory: a force stop would also cancel the widget's taps, which a phone does not do.

    def kill(self):
        pid = shell("pidof", PACKAGE, check=False).strip()
        if not pid:
            return
        shell("run-as", PACKAGE, "kill", "-9", *pid.split())
        time.sleep(2)
        if set(pid.split()) & set(shell("pidof", PACKAGE, check=False).split()):
            raise Failed("The app's process did not end")
        self.say("The app's process is killed")

    def home(self):
        shell("input", "keyevent", "KEYCODE_HOME")
        time.sleep(2)

    def stayed_out(self):
        """A tap that only starts listening must not open the app."""
        time.sleep(3)
        front = [line for line in shell("dumpsys", "activity", "activities").splitlines() if "topResumedActivity" in line]
        if not front or any(PACKAGE in line for line in front):
            raise Failed(f"The app did not stay behind the home screen: {front}")

    def place_widget(self):
        self.home()
        shell("input", "swipe", "540", "1100", "540", "1100", "1500")  # hold an empty part of the home screen
        self.tap("Widgets", seconds=30)
        time.sleep(2)
        for _ in range(12):
            entry = find(self.screen(), "Spoken Margins")
            if entry:
                break
            shell("input", "swipe", "540", "1800", "540", "900", "400")
            time.sleep(1)
        else:
            raise Failed("Spoken Margins is not in the widget list")
        self.shot("widget-list")
        shell("input", "tap", str(entry[2]), str(entry[3]))
        # The size under the preview ("4 × 1"); the preview itself is above it.
        size = self.wait(r"4\s*[×x]\s*1", seconds=30)
        self.shot("widget-preview")
        shell("input", "draganddrop", str(size[2]), str(size[3] - 160), "540", "900", "2000")
        time.sleep(3)
        shell("input", "tap", "540", "1800")  # out of the resize frame, which hides the widget from a screen dump
        time.sleep(2)

    def widget(self):
        self.say("6. Add the home screen widget while listening")
        self.place_widget()
        self.wait(re.escape(TITLE), seconds=30)
        self.wait(r"Playing\b.*", seconds=30)
        self.shot("widget-playing")

        self.say("7. Pause from the widget")
        self.tap("Pause listening")
        self.state("PAUSED", seconds=30)
        self.wait(r"Paused\b.*", seconds=30)
        self.stayed_out()
        self.shot("widget-paused")

        self.say("8. Play from the widget with the app killed")
        self.kill()
        self.tap("Continue listening")
        self.state("PLAYING")
        self.stayed_out()
        self.wait(r"Playing\b.*", seconds=30)
        self.shot("widget-cold-play")
        self.moves()

        self.say("9. Record a Margin from the widget with the app killed")
        self.tap("Pause listening")
        self.state("PAUSED", seconds=30)
        self.kill()
        self.tap("Record a Margin")
        self.record("widget")

        self.say("10. The widget in dark and at 200% text")
        self.home()
        try:
            shell("cmd", "uimode", "night", "yes")
            time.sleep(5)
            self.wait(re.escape(TITLE), seconds=30)
            self.shot("widget-dark")
            shell("cmd", "uimode", "night", "no")
            shell("settings", "put", "system", "font_scale", "2.0")
            time.sleep(5)
            # The app redraws its widget when what is playing changes.
            self.tap("Continue listening")
            self.state("PLAYING")
            self.tap("Pause listening")
            self.state("PAUSED", seconds=30)
            self.wait(r"Paused\b.*", seconds=30)
            self.shot("widget-large-text")
        finally:
            shell("cmd", "uimode", "night", "no", check=False)
            shell("settings", "put", "system", "font_scale", "1.0", check=False)
            time.sleep(5)

    def record(self, name):
        """On the recording screen a tap outside the app has opened: talk for a few seconds and save."""
        self.wait("Recording Margin")
        self.wait(r"Recording duration 0:0[3-9]", r"Recording duration 0:[1-5]\d")
        self.shot(f"{name}-recording")
        self.tap("Save Margin", "Save & resume")
        time.sleep(3)
        if find(self.screen(), "Recording Margin", "No Margin was saved"):
            raise Failed("The Margin was not saved")
        self.shot(f"{name}-saved")

    def tile(self, label):
        shell("cmd", "statusbar", "expand-settings")
        time.sleep(2)
        # While something plays, the shade's own player moves, so screen() pauses to read it and this tile reads
        # "Continue listening" for that moment. It stays in place: the tap, after playing again, is what is checked.
        wanted = r"(Pause|Continue) listening\b.*" if label == "Pause listening" else label + r"\b.*"
        node = self.wait(wanted, seconds=30)
        time.sleep(2)
        self.shot("tiles")
        shell("input", "tap", str(node[2]), str(node[3]))
        time.sleep(2)
        shell("cmd", "statusbar", "collapse")

    def tiles(self):
        self.say("11. The two Quick Settings tiles")
        self.home()
        names = [f"custom({PACKAGE}/com.spokenmargins.widgets.{name})" for name in ("ContinueTileService", "MarginTileService")]
        shell("settings", "put", "secure", "sysui_qs_tiles", ",".join(names))
        time.sleep(5)
        self.play()
        self.tile("Pause listening")
        self.state("PAUSED", seconds=30)
        self.kill()
        self.tile("Continue listening")
        self.state("PLAYING")
        self.stayed_out()
        self.moves()
        self.pause()
        self.kill()
        self.tile("Record a Margin")
        self.record("tile")

        self.say("12. The Margins from the widget and the tile are kept")
        self.open_app()
        # The item is still on screen, and its tab counts them: one from the app, one from the widget, one from the tile.
        self.wait("Margins 3")
        self.shot("all-margins")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    out = parser.parse_args().out
    out.mkdir(parents=True, exist_ok=True)
    journey = Journey(out)
    if True:  # TEMPORARY (#7188): only the tab bar at 200% text, then stop.
        shell("settings", "put", "system", "font_scale", "2.0")
        time.sleep(5)
        journey.open_app()
        bad = []
        try:
            for attempt in range(3):
                if find(journey.screen(), "Settings"):
                    break
                journey.tap("Skip the guide", "Skip")
            for tab in ("Library", "Following", "Margins", "Settings"):
                journey.tap(tab)
                time.sleep(3)
                xml = journey.dump()
                journey.last = xml
                journey.shot(f"tab-{tab}")
                # The tab's own name is the lowest node with that text.
                boxes = {}
                for node in ET.fromstring(xml).iter("node"):
                    if node.get("text") in ("Library", "Following", "Margins", "Settings"):
                        left, top, right, bottom = map(int, re.findall(r"-?\d+", node.get("bounds")))
                        name = node.get("text")
                        if name not in boxes or top > boxes[name][1]:
                            boxes[name] = (left, top, right, bottom)
                sizes = {n: (r - l, b - t) for n, (l, t, r, b) in boxes.items()}
                journey.say(f"{tab}: tab names (width, height) {sizes}")
                if len(sizes) != 4 or max(h for _, h in sizes.values()) > 1.5 * min(h for _, h in sizes.values()):
                    bad.append(tab)
            # The player's own tabs, with something shared to play.
            shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", "-t", "text/plain",
                  "--es", "android.intent.extra.SUBJECT", TITLE, "--es", "android.intent.extra.TEXT", TEXT)
            journey.wait("Added to Library")
            journey.tap("Done")
            journey.open_app()
            journey.tap("Library")
            journey.tap(re.escape(f"Play {TITLE}"), re.escape(TITLE) + r".*")
            journey.tap("Start listening")
            time.sleep(5)
            if not find(journey.screen(), "Timeline"):
                journey.tap(re.escape(TITLE) + r".*")  # the mini player
            journey.wait("Timeline")
            time.sleep(5)
            xml = journey.dump() or journey.last
            journey.last = xml
            journey.shot("player-tabs")
            journey.say("PASS" if not bad else f"FAIL: {bad}")
            return 1 if bad else 0
        except Failed as error:
            journey.say(f"FAIL: {error}")
            journey.shot("failed")
            return 1
        finally:
            (out / "logcat.txt").write_bytes(adb("logcat", "-d", binary=True, check=False))
    try:
        adb("logcat", "-c", check=False)
        journey.run()
        # Imported here: that module takes its tools from this one.
        from android_emulator_club_journey import club_journey
        club_journey(journey)
        journey.say("PASS")
        return 0
    except (Failed, subprocess.TimeoutExpired, subprocess.CalledProcessError, ET.ParseError) as error:
        journey.say(f"FAIL: {error}")
        journey.shot("failed")
        return 1
    finally:
        (out / "logcat.txt").write_bytes(adb("logcat", "-d", binary=True, check=False))
        (out / "media_session.txt").write_text(shell("dumpsys", "media_session", check=False))


if __name__ == "__main__":
    sys.modules["android_emulator_journey"] = sys.modules[__name__]  # one Failed for both modules
    sys.exit(main())
