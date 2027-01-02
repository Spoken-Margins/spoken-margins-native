#!/usr/bin/env bash
# Does the Android app still compile, and do its tests still pass? The per-pull-request check in hosted-portable.yml.
#   compile-check.sh swift    the Swift core for this computer (no NDK) and its tests
#   compile-check.sh kotlin   builds that core, then compiles the app and runs every module's Kotlin tests against it
#                             (#7259). The Kitten model must be the real file, not a Git LFS pointer.
# Run both in swift:$SM_SWIFT_VERSION-noble. Neither links anything for a phone or starts an emulator:
# android-emulator.yml does that, by hand.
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
    packages libsqlite3-dev openjdk-21-jdk-headless unzip curl ffmpeg python3
    export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
    # The core the tests load (smcore.path in each module's build file). Incremental when the swift half ran first.
    swift build --package-path "$ROOT/Android/bridge" --product smcore --scratch-path /tmp/android-core
    core="$ROOT/Android/bridge/.build/debug"
    mkdir -p "$core"
    cp /tmp/android-core/debug/libsmcore.so "$core/libsmcore.so"
    # Our own SDK folder, so it does not matter which one the machine has.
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
    # Gradle downloads its libraries, and a host's passing error should not fail a pull request. Only the compile is
    # tried twice: a test that fails is not run again.
    build=(./gradlew --no-daemon --max-workers=2 compileDebugUnitTestKotlin)
    "${build[@]}" || { sleep 60; "${build[@]}"; }
    # No old result may stand in for a test that did not run.
    find . -type d -path '*/build/test-results' -prune -exec rm -rf {} +
    status=0
    # A test that waits forever would hold the job until GitHub cancels it (a broken Trash made one do that).
    timeout 45m ./gradlew --no-daemon --max-workers=2 --no-build-cache --continue testDebugUnitTest || status=$?
    [ "$status" != 124 ] || echo "::error title=android-tests::the Kotlin tests did not finish in 45 minutes"
    # Also when Gradle passed: a skipped test or one that never ran is green to Gradle.
    python3 "$ROOT/scripts/android_test_results.py" "$ROOT/Android"
    exit "$status"
    ;;
  *) echo "usage: compile-check.sh swift|kotlin" >&2; exit 2 ;;
esac
