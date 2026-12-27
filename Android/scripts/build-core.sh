#!/usr/bin/env bash
# Builds the Swift core. Usage: build-core.sh host|arm64-v8a|x86_64 ...
#   host        the library JVM tests load (Android/bridge/.build/debug/libsmcore.so)
#   arm64-v8a   real phones; x86_64 emulators on Intel. Both are copied to core/bridge/src/main/jniLibs/.
#   SM_CLUB_TEST_SERVER=1 points an x86_64 emulator's book clubs at a server on this computer, never a phone's.
#   SM_CORE_CONFIG=debug builds the phone or emulator library faster and with less memory, for a quick look.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$ROOT/Android/scripts/env.sh"
cd "$ROOT/Android/bridge"
for abi in "${@:-host}"; do
  case "$abi" in
    host) swift build --product smcore; continue ;;
    arm64-v8a) arch=aarch64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "unknown ABI $abi" >&2; exit 2 ;;
  esac
  if [ "${SM_CLUB_TEST_SERVER:-}" = 1 ] && [ "$abi" != x86_64 ]; then
    echo "SM_CLUB_TEST_SERVER is for the x86_64 emulator only" >&2; exit 2
  fi
  triple="$arch-unknown-linux-android28"
  # Our own zlib entry: the host's would put this computer's own libraries on the phone's link line.
  build=(env SM_ANDROID=1 PKG_CONFIG_PATH="$ROOT/Android/scripts/pkgconfig" swift build -c "${SM_CORE_CONFIG:-release}" --product smcore --scratch-path ".build/android-$abi"
    --swift-sdk "swift-$SM_SWIFT_VERSION-RELEASE_android" --triple "$triple" --static-swift-stdlib)
  "${build[@]}"
  out="$ROOT/Android/core/bridge/src/main/jniLibs/$abi"
  mkdir -p "$out"
  bin="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
  "$bin/bin/llvm-strip" --strip-unneeded -o "$out/libsmcore.so" "$("${build[@]}" --show-bin-path)/libsmcore.so"
  cp "$bin/sysroot/usr/lib/$arch-linux-android/libc++_shared.so" "$out/"
  ls -lh "$out" | tail -2
done
