#!/usr/bin/env python3
"""The book club part of the emulator journey (android_emulator_journey.py): two listeners share one club.

Runs a club server on this computer, rebuilds the debug app so its clubs go there (never the live server), then on the
one emulator: Ana starts a club, copies the invite message and posts a recorded Margin; the app's data is cleared; Ben
opens the link's hand-off, pastes the message into Following, shares it in, pastes the link alone, joins from that paste, gets and
plays Ana's Margin, mutes, reports and leaves. Run from the root of the branch's
checkout, with the Android tools on PATH (Android/scripts/env.sh) and Go installed.
"""
import os
import re
import shutil
import subprocess
import time
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

from android_emulator_journey import PACKAGE, SHARE, TEXT, TITLE, Failed, adb, find, shell

CLUB = "Emulator Readers"
APK = "Android/app/build/outputs/apk/debug/app-debug.apk"
SERVER = "http://127.0.0.1:8795"
INVITE = r"https://[\w.]+/c/[0-9a-f]{32}#[A-Za-z0-9_\-=.&]+"


def supported():
    """A branch from before book clubs could be pointed at a test server, or before the Follow sheet said it takes an
    invite (#7046), has nothing these steps can run."""
    needed = {"Android/scripts/build-core.sh": "SM_CLUB_TEST_SERVER",
              "Android/bridge/Sources/AndroidCore/Handlers/ClubHandlers.swift": "followFieldPlaceholder"}
    return all(Path(path).exists() and word in Path(path).read_text() for path, word in needed.items())


def run(command, **kwargs):
    subprocess.run(command, check=True, timeout=3600, **kwargs)


def build_app():
    env = dict(os.environ, SM_CLUB_TEST_SERVER="1")
    env.pop("XDG_CONFIG_HOME", None)  # as the workflow's build step: Swift's Android SDK is not under it
    env["ANDROID_NDK_ROOT"] = env["ANDROID_NDK"] = env["ANDROID_NDK_HOME"]
    run(["bash", "Android/scripts/build-core.sh", "x86_64"], env=env)
    run(["./gradlew", ":app:assembleDebug"], cwd="Android", env=env)
    with zipfile.ZipFile(APK) as apk:
        if b"10.0.2.2:8795" not in apk.read("lib/x86_64/libsmcore.so"):
            raise Failed("The rebuilt app does not point its clubs at this computer, so no club is started")


def start_server(out):
    work = (out / "club-server").resolve()
    shutil.rmtree(work, ignore_errors=True)
    (work / "public").mkdir(parents=True)
    binary = work / "smserver"
    run(["go", "build", "-o", str(binary), "./cmd/smserver"], cwd="research/B4/server")
    run([str(binary), "switch", "-public", str(work / "public"), "clubs", "on"])
    server = subprocess.Popen(
        [str(binary), "serve", "-listen", "127.0.0.1:8795", "-state", str(work / "state"), "-public", str(work / "public")],
        stdout=(work / "server.log").open("w"), stderr=subprocess.STDOUT)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for _ in range(60):
        try:
            opener.open(SERVER + "/api/v1/config.json", timeout=2)
            return server, work / "state" / "clubs"
        except OSError:
            time.sleep(1)
    server.kill()
    raise Failed("The club server never answered")


class Listener:
    def __init__(self, journey):
        self.journey = journey

    def fresh(self):
        """A second phone: the app with nothing on it, then the text both listeners have."""
        shell("pm", "clear", PACKAGE)
        adb("install", "-r", "-g", APK)
        shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", "-t", "text/plain",
              "--es", "android.intent.extra.SUBJECT", TITLE, "--es", "android.intent.extra.TEXT", TEXT)
        self.journey.wait("Added to Library")
        self.journey.tap("Done")

    def find_scrolling(self, *wanted, seconds=90):
        """A sheet or a long screen may hold what is wanted below the fold."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            node = find(self.journey.screen(), *wanted)
            if node:
                return node
            shell("input", "swipe", "540", "1800", "540", "900", "300")
            time.sleep(1)
        raise Failed(f"Never saw {' or '.join(wanted)}")

    def press(self, *wanted):
        node = self.find_scrolling(*wanted)
        shell("input", "tap", str(node[2]), str(node[3]))
        return node

    def type(self, field, words):
        self.press(field)
        time.sleep(1)
        shell("input", "text", words.replace(" ", "%s"))
        time.sleep(1)
        if "mInputShown=true" in shell("dumpsys", "input_method", check=False):
            shell("input", "keyevent", "KEYCODE_BACK")  # hides the keyboard, which covers the sheet's buttons
            time.sleep(1)

    def menu(self, item):
        self.journey.tap("Club options")
        self.journey.tap(item)


def ana(journey, person):
    say = journey.say
    say("Club 1. Ana records a Margin")
    person.fresh()
    journey.open_app()
    journey.tap(re.escape(f"Play {TITLE}"))
    journey.state("PLAYING")
    journey.tap("Record a Margin")
    journey.wait("Recording Margin")
    journey.wait(r"Recording duration 0:0[3-9]", r"Recording duration 0:[1-5]\d")
    journey.tap("Save Margin", "Save & resume")
    journey.wait("Record a Margin", "Pause", "Play")
    journey.pause()
    time.sleep(5)

    say("Club 2. Ana starts a club")
    shell("am", "force-stop", PACKAGE)
    journey.open_app()
    journey.tap("Following")
    journey.tap("Start a book club")
    person.type("Club name", CLUB)
    person.type("Your name", "Ana")
    journey.shot("club-start")
    person.press("Start club and invite")
    # The system's share sheet shows the invite message, link and all.
    end = time.monotonic() + 90
    while True:
        journey.screen()
        found = re.search(INVITE, journey.last.replace("&#10;", " ").replace("&amp;", "&"))
        if found:
            break
        if time.monotonic() > end:
            raise Failed("The invite link never showed in the share sheet")
        time.sleep(1)
    link = found.group(0)
    journey.shot("club-invite")
    say("Ana has an invite link")
    # The share sheet's own Copy puts the whole invite message on the clipboard, as for someone who was sent it.
    journey.tap("Copy( text| to clipboard)?")
    time.sleep(1)
    if find(journey.screen(), INVITE, "Copy( text| to clipboard)?"):
        shell("input", "keyevent", "KEYCODE_BACK")  # a share sheet that stays up after copying

    say("Club 3. Ana posts the Margin")
    journey.wait(re.escape(CLUB))
    # The Margin is older than the club, so the pinned button offers it as one of yours rather than as new.
    person.press("Post your Margins", r"Post \d+ new Margins?")
    journey.wait("Post Margins")
    person.press(r"Post \d+ Margins?")
    journey.wait(rf"Posted to {CLUB}")
    journey.shot("club-posted")
    return link


def follow_sheet(journey):
    journey.tap("Follow a show")
    journey.wait("Paste a link to a show, a list or a club")


def paste_alone(person, link):
    """Types the link, cuts it and pastes it back with the phone's own keys, so the field takes a real paste."""
    person.press("Paste a feed or invite link")
    time.sleep(1)
    # A long line typed in one go can lose its end on a slow emulator, so it goes in pieces, each seen in the field.
    for end in range(16, len(link) + 16, 16):
        shell("input", "text", link[end - 16:end])
        person.journey.wait(re.escape(link[:end]), seconds=30)
    shell("input", "keycombination", "113", "29")  # Ctrl+A
    shell("input", "keyevent", "KEYCODE_CUT")
    time.sleep(1)
    if find(person.journey.screen(), re.escape(link)):
        raise Failed("The field still holds the typed link after Cut, so Paste would prove nothing")
    shell("input", "keyevent", "KEYCODE_PASTE")
    time.sleep(1)
    person.journey.wait(re.escape(link))
    if "mInputShown=true" in shell("dumpsys", "input_method", check=False):
        shell("input", "keyevent", "KEYCODE_BACK")


def ben(journey, person, link, clubs):
    say = journey.say
    say("Club 4. Ben joins from the link")
    person.fresh()
    handoff = "spokenmargins://club?link=" + urllib.parse.quote(link, safe="")
    # What the invitation page's "Open in Spoken Margins" button opens.
    shell("am", "start", "-W", "-a", "android.intent.action.VIEW", "-c", "android.intent.category.BROWSABLE",
          "-d", handoff, PACKAGE)
    journey.wait("Join a book club")
    person.press("Not now")

    say("Club 4a. Ben pastes the invite message into Following")
    journey.open_app()
    journey.tap("Skip the guide")
    journey.tap("Following")
    follow_sheet(journey)
    journey.shot("club-follow-sheet")
    # The clipboard outlives the cleared app data: it still holds what Ana copied.
    journey.tap("Paste and follow")
    journey.wait("Join a book club")
    journey.shot("club-paste-message")
    person.press("Not now")

    say("Club 4b. The invite message shared into the app opens Join")
    shell("am", "start", "-W", "-n", SHARE, "-a", "android.intent.action.SEND", "-t", "text/plain",
          "--es", "android.intent.extra.TEXT", f"Join {CLUB} on Spoken Margins\n{link}")
    journey.wait("Join a book club")
    journey.shot("club-shared")
    person.press("Not now")
    journey.open_app()
    journey.tap("Following")

    say("Club 4c. Ben pastes the link alone and joins")
    follow_sheet(journey)
    paste_alone(person, link)
    journey.shot("club-paste-link")
    person.press("Follow")
    journey.wait("Join a book club")
    person.type("Your name", "Ben")
    journey.shot("club-join")
    person.press("Join")

    say("Club 5. Ben gets and plays Ana's Margin")
    journey.wait("Ana", seconds=180)
    journey.wait(r"Voice Margin.*", r".*Ana's Margin")
    journey.wait("New")
    journey.shot("club-friend")
    person.press("Play Ana's Margin")
    journey.state("PLAYING", seconds=90)
    # "New" goes only once the recording itself has played through: the article's narration alone leaves it.
    end = time.monotonic() + 120
    while True:
        screen = journey.screen()
        if find(screen, "Ana") and not find(screen, "New"):
            break
        if time.monotonic() > end:
            raise Failed("Ana's Margin is still marked New, so it was never heard")
        time.sleep(2)
    journey.shot("club-heard")
    journey.pause()

    say("Club 6. Ben mutes, reports and leaves")
    person.menu("Mute this club")
    journey.tap("Club options")
    journey.wait("Unmute this club")
    shell("input", "keyevent", "KEYCODE_BACK")
    entry = journey.wait("Ana")
    shell("input", "swipe", str(entry[2]), str(entry[3]), str(entry[2]), str(entry[3]), "1200")  # a long press
    journey.tap("Report this Margin…")
    person.press("Harassment or defamation")
    person.press("Send Report")
    journey.wait(r"Reported\..*")
    journey.shot("club-reported")
    if not list(clubs.glob("*/disabled/*")):
        raise Failed("The server did not take the reported post down")
    person.menu("Leave club")
    journey.tap("Leave")
    time.sleep(3)
    journey.open_app()
    journey.tap("Following")
    journey.wait("Start a book club")
    if find(journey.screen(), rf"{CLUB}.*"):
        raise Failed("The club Ben left is still under Following")
    journey.shot("club-left")


def club_journey(journey):
    if not supported():
        journey.say("Book clubs: skipped, this branch is older than these steps")
        return
    journey.say("Book clubs: building the app against a club server on this computer")
    build_app()
    shell("input", "keyevent", "KEYCODE_WAKEUP")  # the emulator sat idle through the build
    shell("wm", "dismiss-keyguard", check=False)
    server, clubs = start_server(journey.out)
    try:
        person = Listener(journey)
        link = ana(journey, person)
        ben(journey, person, link, clubs)
    finally:
        server.kill()
