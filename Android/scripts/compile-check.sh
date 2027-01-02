#!/usr/bin/env bash
# Does the Android app still compile, and does its Swift core still behave? The per-pull-request check in
# hosted-portable.yml.
#   compile-check.sh swift    the Swift core for this computer (no NDK) and its tests; run it in
#                             swift:$SM_SWIFT_VERSION-noble
#   compile-check.sh kotlin   the app and its unit tests (no Swift, no NDK, no emulator, no Git LFS)
# It links nothing for a phone and runs no Kotlin test: android-emulator.yml does that, by hand.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLS_ZIP=commandlinetools-linux-13114758_latest.zip

# apt, three tries. A runner that cannot reach it is a runner fault (exit 75), not this change.
packages() {
  local sudo=""; [ "$(id -u)" = 0 ] || sudo=sudo
  for n in 1 2 3; do
    $sudo apt-get update -qq -o Acquire::Retries=3 &&
      $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq -o Acquire::Retries=3 "$@" >/dev/null && return
    sleep $((n * 10))
  done
  echo "::error title=lane-fault::could not reach apt: a runner network fault, not this change"
  exit 75
}

case "${1:-}" in
  swift)
    packages libsqlite3-dev default-jdk-headless
    export JAVA_HOME=/usr/lib/jvm/default-java
    # Outside the checkout: the container runs as root.
    swift build --package-path "$ROOT/Android/bridge" --product smcore --scratch-path /tmp/android-core
    # #7049: after the build, so a red step says which of the two broke.
    swift test --package-path "$ROOT/Android/bridge" --scratch-path /tmp/android-core
    ;;
  kotlin)
    export JAVA_HOME="${JAVA_HOME_21_X64:-}"
    if [ -z "$JAVA_HOME" ]; then
      packages openjdk-21-jdk-headless
      export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
    fi
    # Our own SDK folder, so it does not matter which one the runner image has.
    export ANDROID_HOME="${RUNNER_TEMP:-/tmp}/android-sdk"
    # A runner also names its own SDK here, and Gradle refuses two different ones.
    export ANDROID_SDK_ROOT="$ANDROID_HOME"
    manager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
    if [ ! -x "$manager" ]; then
      mkdir -p "$ANDROID_HOME/cmdline-tools"
      curl -fsSL --retry 3 "https://dl.google.com/android/repository/$TOOLS_ZIP" -o "$ANDROID_HOME/tools.zip"
      unzip -q "$ANDROID_HOME/tools.zip" -d "$ANDROID_HOME/tools"
      mv "$ANDROID_HOME/tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
    fi
    (set +o pipefail; yes | "$manager" --licenses >/dev/null)
    "$manager" "platforms;android-37.2" "build-tools;36.0.0" >/dev/null
    cd "$ROOT/Android"
    # The bundled voice is a Git LFS pointer here, and compiling does not read it.
    build=(./gradlew --no-daemon compileDebugUnitTestKotlin -x :core:voices:checkKittenModel)
    # Gradle downloads its libraries, and a host's passing error should not fail a pull request.
    "${build[@]}" || { sleep 60; "${build[@]}"; }
    ;;
  *) echo "usage: compile-check.sh swift|kotlin" >&2; exit 2 ;;
esac
