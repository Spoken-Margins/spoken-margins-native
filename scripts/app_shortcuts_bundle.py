#!/usr/bin/env python3
"""Check that a built SpokenMarginsApp.app carries the Siri phrases the source registers (#4814), and that no App
Intents text in it, or in an extension, contains "siri", which App Store Connect refuses (ITMS-90626, #6701).

Siri can only match "Add a Margin in Spoken Margins" if the build wrote the App Shortcuts into the app:
`Metadata.appintents/extract.actionsdata` (the shortcuts and their phrases) and `Metadata.appintents/nlu` (Siri's
training for them), under the display name "Spoken Margins". Three sessions checked this by hand on built apps
(build 37 on 2026-11-22, the d4f4b35 phone build on 2026-12-15) and found it right each time. This makes the check a
script, so a build that loses the phrases fails where it is built instead of on the owner's phone.

It reads the phrases from `SpokenMarginsAppShortcuts.swift`, so a new phrase needs no change here. It cannot say
whether Siri on a phone has registered the phrases; that is a phone check.

    python3 scripts/app_shortcuts_bundle.py path/to/SpokenMarginsApp.app
"""
import argparse
import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROVIDER = ROOT / "App/SpokenMarginsApp/Sources/SpokenMarginsApp/SpokenMarginsAppShortcuts.swift"
DISPLAY_NAME = "Spoken Margins"
SOURCE_TOKEN = r"\(.applicationName)"
BUNDLE_TOKEN = "${applicationName}"


def source_shortcuts(text):
    """{intent type name: [phrases]} from the provider's source, with the name token as the bundle spells it."""
    text = re.sub(r"//[^\n]*", "", text)
    found = {}
    pattern = r"AppShortcut\(\s*intent:\s*(\w+)\(\)\s*,\s*phrases:\s*\[(.*?)\]\s*,\s*shortTitle"
    for match in re.finditer(pattern, text, re.S):
        phrases = re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(2))
        found[match.group(1)] = [phrase.replace(SOURCE_TOKEN, BUNDLE_TOKEN) for phrase in phrases]
    if text.count("AppShortcut(") != len(found):
        raise ValueError("an AppShortcut in the provider source that this check cannot read")
    if not found:
        raise ValueError("no AppShortcut phrases in the provider source")
    return found


FORBIDDEN_WORD = re.compile(r"siri", re.I)


def siri_mentions(app):
    """Lines naming each App Intents metadata string, in the app or an extension, that contains "siri" (#6701).

    App Store Connect refuses such an upload (ITMS-90626, "Invalid Siri Support"); Build 39.1 was refused on
    2026-12-21 for one intent description. Only string values are read, never keys.
    """
    app = Path(app)
    found = []

    def walk(value, where, file):
        if isinstance(value, str):
            if FORBIDDEN_WORD.search(value):
                found.append(f"{file} {where or '/'} says {value[:100]!r}: App Store Connect refuses \"siri\" "
                             "in App Intent text (ITMS-90626)")
        elif isinstance(value, dict):
            for key, item in value.items():
                walk(item, f"{where}/{key}", file)
        elif isinstance(value, list):
            for index, item in enumerate(value):
                walk(item, f"{where}/{index}", file)

    for path in sorted(app.rglob("Metadata.appintents/extract.actionsdata")):
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError) as error:
            found.append(f"cannot read {path.relative_to(app)}: {error}")
            continue
        walk(data, "", str(path.relative_to(app)))
    return found


TOOL_PROTOCOL = "com.apple.link.systemProtocol.ToolIntent"
# Both, because an app with any tool loses its App Shortcut phrases in Siri (SiriToolTest.swift).
TOOL_INTENTS = ("AddMarginToSpokenMarginsIntent", "RecordMarginShortcutIntent")


def tool_problems(app):
    """For a build meant to carry Siri's tool actions (#6858, project.yml's SM_SIRI_TOOLS): each Margin action the built metadata
    does not mark as a tool. Read from an Xcode 27.3 archive built both ways on 2026-12-23: with the setting each
    action's `systemProtocols` names TOOL_PROTOCOL, without it the list is empty."""
    try:
        data = json.loads((Path(app) / "Metadata.appintents" / "extract.actionsdata").read_text())
    except (OSError, ValueError) as error:
        return [f"no readable Metadata.appintents/extract.actionsdata: {error}"]
    actions = data.get("actions") or {}
    return [f"{intent} is not marked as a tool: was the app built with SM_SIRI_TOOLS off?"
            for intent in TOOL_INTENTS
            if TOOL_PROTOCOL not in ((actions.get(intent) or {}).get("systemProtocols") or [])]


def problems(app, expected):
    """What is wrong with the built app's App Shortcuts, as plain lines; empty when it carries every phrase."""
    app = Path(app)
    found = siri_mentions(app)
    try:
        with (app / "Info.plist").open("rb") as source:
            info = plistlib.load(source)
    except (OSError, plistlib.InvalidFileException) as error:
        return [f"cannot read the app's Info.plist: {error}"]
    if info.get("CFBundleDisplayName") != DISPLAY_NAME:
        found.append(f"CFBundleDisplayName is {info.get('CFBundleDisplayName')!r}, but the phrases say {DISPLAY_NAME!r}")
    metadata = app / "Metadata.appintents"
    try:
        data = json.loads((metadata / "extract.actionsdata").read_text())
    except (OSError, ValueError) as error:
        return found + [f"no readable Metadata.appintents/extract.actionsdata: {error}"]
    if not any((metadata / "nlu").glob("*")):
        found.append("Metadata.appintents/nlu is missing or empty: Siri has no training for the phrases")
    built = {}
    for shortcut in data.get("autoShortcuts") or []:
        built[shortcut.get("actionIdentifier")] = [p.get("key") for p in shortcut.get("phraseTemplates") or []]
    actions = data.get("actions") or {}
    for intent, phrases in expected.items():
        if intent not in built:
            found.append(f"{intent} is not an App Shortcut in the built app")
            continue
        missing = [p for p in phrases if p not in built[intent]]
        if missing:
            found.append(f"{intent} lacks the phrases {missing}")
        action = actions.get(intent) or {}
        visibility = action.get("visibilityMetadata") or {}
        if not action.get("isDiscoverable", False) or visibility.get("assistantOnly"):
            found.append(f"{intent} is not discoverable in the built app")
    return found


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    args = parser.parse_args(argv)
    lines = problems(args.app, source_shortcuts(PROVIDER.read_text()))
    for line in lines:
        print(f"::error::Siri phrases: {line}")
    if lines:
        return 1
    print("Built app Siri phrases (App Shortcuts metadata and training, no \"siri\" in intent text): passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
