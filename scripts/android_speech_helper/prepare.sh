#!/usr/bin/env bash
# Builds the helper beside this file, installs it on the booted emulator and waits for en-US to be installed in the
# on-device recognizer (a google_apis image). Usage: prepare.sh OUT_DIR [seconds]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd)
limit=${2:-1200}
work=$(mktemp -d)
tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
jar=$(ls "$ANDROID_HOME"/platforms/android-3[4-9]*/android.jar | sort -V | head -1)
javac -d "$work/classes" -classpath "$jar" "$here/Download.java"
"$tools/d8" --min-api 34 --lib "$jar" --output "$work" "$work"/classes/com/spokenmargins/speechhelper/*.class
"$tools/aapt2" link -o "$work/helper.apk" --manifest "$here/AndroidManifest.xml" -I "$jar"
(cd "$work" && zip -q helper.apk classes.dex)
keytool -genkeypair -keystore "$work/key" -storepass android -keypass android -alias k -keyalg RSA -validity 2 -dname CN=helper >/dev/null 2>&1
"$tools/zipalign" -f 4 "$work/helper.apk" "$work/aligned.apk"
"$tools/apksigner" sign --ks "$work/key" --ks-pass pass:android "$work/aligned.apk"
adb install -r -g "$work/aligned.apk" >/dev/null
end=$((SECONDS + limit))
while [ "$SECONDS" -lt "$end" ]; do
  adb logcat -c
  adb shell am start -S -n com.spokenmargins.speechhelper/.Download >/dev/null
  # The recognizer asks the person before it downloads, in a dialog of its own: say yes, then leave it to finish.
  for _ in 1 2 3 4 5 6; do
    sleep 8
    adb shell uiautomator dump /sdcard/speech.xml >/dev/null 2>&1 || true
    screen=$(adb exec-out cat /sdcard/speech.xml 2>/dev/null || true)
    printf %s "$screen" >"$out/speech-screen.xml"
    adb exec-out screencap -p >"$out/speech-screen.png"
    button=$(python3 "$here/button.py" <<<"$screen")
    if [ -n "$button" ]; then
      adb exec-out screencap -p > "$out/speech-dialog.png"
      # shellcheck disable=SC2086
      adb shell input tap $button
      echo "Tapped the download dialog at $button" | tee -a "$out/speech-helper.txt"
      sleep 90
      break
    fi
  done
  adb logcat -d -s SMSpeech:I | tee -a "$out/speech-helper.txt"
  adb logcat -d > "$out/speech-logcat.txt"
  if grep -qE "SMSpeech *: (READY|success)" "$out/speech-helper.txt"; then
    echo "en-US is installed after $SECONDS s"
    adb shell am force-stop com.spokenmargins.speechhelper
    exit 0
  fi
done
echo "en-US was not installed within $limit s" >&2
exit 1
