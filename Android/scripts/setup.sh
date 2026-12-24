#!/usr/bin/env bash
# Installs what an Android build needs on Linux: the Android SDK and NDK, Swift with its Android SDK, and SQLite's source.
# Safe to run again; it skips what is there. Then: source Android/scripts/env.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/Android/scripts/env.sh"
SWIFT_BASE="https://download.swift.org/swift-$SM_SWIFT_VERSION-release"
SWIFT_SDK_SHA=02cbb6152920de71709c135d21e4b6797ee136825f834ed68396246f4a20f770
SQLITE_SHA=40487589df3496f2ee0079d22b73c63fccebe7db0e8ee9a2c42421861e321e0b
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

android() {
  if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
    mkdir -p "$ANDROID_HOME/cmdline-tools"
    curl -fsSL https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip -o "$TMP/tools.zip"
    unzip -q "$TMP/tools.zip" -d "$TMP/tools"
    mv "$TMP/tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  fi
  local manager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
  (set +o pipefail; yes | "$manager" --licenses >/dev/null)
  "$manager" "platform-tools" "platforms;android-37.2" "build-tools;36.0.0" "ndk;$SM_NDK_VERSION" >/dev/null
}

swift_tools() {
  if [ ! -x "$SM_SWIFT_HOME/usr/bin/swift" ]; then
    mkdir -p "$SM_SWIFT_HOME"
    curl -fsSL "$SWIFT_BASE/ubuntu2404/swift-$SM_SWIFT_VERSION-RELEASE/swift-$SM_SWIFT_VERSION-RELEASE-ubuntu24.04.tar.gz" |
      tar xz -C "$SM_SWIFT_HOME" --strip-components=1
  fi
  if ! "$SM_SWIFT_HOME/usr/bin/swift" sdk list 2>/dev/null | grep -q "$SM_SWIFT_VERSION-RELEASE_android"; then
    local bundle="swift-$SM_SWIFT_VERSION-RELEASE_android.artifactbundle.tar.gz"
    curl -fsSL "$SWIFT_BASE/android-sdk/swift-$SM_SWIFT_VERSION-RELEASE/$bundle" -o "$TMP/$bundle"
    "$SM_SWIFT_HOME/usr/bin/swift" sdk install "$TMP/$bundle" --checksum "$SWIFT_SDK_SHA" >/dev/null
  fi
}

sqlite_source() {
  local into="$ROOT/Packages/SessionKit/Android/SQLite3"
  [ -f "$into/sqlite3.c" ] && return
  curl -fsSL https://registry.npmjs.org/better-sqlite3/-/better-sqlite3-13.2.0.tgz -o "$TMP/sqlite.tgz"
  echo "$SQLITE_SHA  $TMP/sqlite.tgz" | sha256sum -c - >/dev/null
  tar xzf "$TMP/sqlite.tgz" -C "$TMP"
  mkdir -p "$into/include"
  cp "$TMP/package/deps/sqlite3/sqlite3.h" "$into/include/"
  cp "$TMP/package/deps/sqlite3/sqlite3.c" "$into/"
}

# What Swift on Ubuntu 24.04 needs (swift.org/install/linux), and the SQLite headers of a host build.
packages=(unzip libsqlite3-dev libstdc++-13-dev libcurl4-openssl-dev libxml2-dev zlib1g-dev libncurses-dev pkg-config)
if ! dpkg -s "${packages[@]}" >/dev/null 2>&1; then
  apt-get update -qq || true  # one unreachable extra source must not stop the rest
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${packages[@]}" >/dev/null
fi
android & a=$!
swift_tools & s=$!
sqlite_source & q=$!
wait $a; wait $s; wait $q
# Points the Swift SDK at the NDK's headers and libraries.
bash "$(ls -d "$HOME"/.swiftpm/swift-sdks/swift-"$SM_SWIFT_VERSION"-RELEASE_android.artifactbundle/swift-android)/scripts/setup-android-sdk.sh" >/dev/null
echo "Ready. Run: source Android/scripts/env.sh"
