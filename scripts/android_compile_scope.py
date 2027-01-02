#!/usr/bin/env python3
"""Which halves of the Android app a change can break (the Android steps of hosted-portable.yml).

Prints `android_core=` (the Swift core) and `android_app=` (the Kotlin app and its tests) for a file of changed paths, one a line.
No list, or an empty one, is unsure and says true for both. Usage: android_compile_scope.py [changed-files]
"""
import re
import sys
from pathlib import Path

# This check's own files run both halves, so a change to the check is proved by the check.
OWN = (r'\.github/workflows/hosted-portable\.yml|Android/scripts/|scripts/android_compile_scope\.py'
       r'|scripts/android_test_results\.py')
# The last two are files the bridge's tests read from outside their package.
CORE = re.compile(rf'(?:{OWN}|Android/bridge/|Packages/SessionKit/(?:Sources/|Linux/|Package)'
                  r'|Contracts/fixtures/web-packets/|Site/onboarding/catalog/)')
# The Kotlin tests call the bridge's sources, so those run them too (#7259); its Swift tests they never see. SessionKit
# changes run only the Swift half: the Kotlin half takes about half an hour, and most PRs that touch SessionKit are the
# iPhone's.
# The last three are what the Kotlin build and tests read from outside Android/.
APP = re.compile(rf'(?:{OWN}|Android/(?!bridge/Tests/)(?!.*\.md$)'
                 r'|App/SpokenMarginsApp/Resources/(?:Kitten|VoiceCatalog|SamplePaper|Welcome|Legal|Supertonic/licenses)/'
                 r'|App/SharedResources/browserTextCapture\.js|Contracts/fixtures/web-packets/|Site/onboarding/catalog/)')


def scope(paths):
    paths = [p.strip() for p in paths if p.strip()]
    if not paths:
        return True, True
    return any(CORE.match(p) for p in paths), any(APP.match(p) for p in paths)


if __name__ == '__main__':
    changed = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    core, app = scope(changed.read_text().splitlines() if changed and changed.is_file() else [])
    print(f'android_core={str(core).lower()}\nandroid_app={str(app).lower()}')
