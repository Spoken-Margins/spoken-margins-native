#!/bin/bash
# Puts XcodeGen on a hosted Mac without Homebrew (#5671), for main-t3, branch-t3 and hosted-integration.
#
# The hosted image has no XcodeGen, and `brew install xcodegen` stopped main-t3 on cec735d before any test (run
# 46850538209, 2026-12-02): "Homebrew's files could not be checked inside the macOS sandbox". So this script downloads
# XcodeGen's own release zip, pinned by version and SHA-256, the same 2.48.0 the image's Homebrew bottle gave the green
# runs before (run 46831297745 poured xcodegen--2.48.0). Homebrew is only the fallback when that download fails, and it
# gets one retry; each path says in the run's output why it was taken.
#
# Usage: scripts/ci-xcodegen.sh [workflow label]
# The bin folder is added to $GITHUB_PATH, so later steps find `xcodegen`. SM_XCODEGEN_VERSION, SM_XCODEGEN_SHA256 and
# SM_XCODEGEN_DIR exist for scripts/tests/test_ci_xcodegen.py; the workflows never set them.
set -uo pipefail

label=${1:-ci}
version=${SM_XCODEGEN_VERSION:-2.48.0}
sha256=${SM_XCODEGEN_SHA256:-620c9f0dc10849f94728ab5df52d225ebab8187439dd6fee1925e59e80dff892}
url="https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
base=${SM_XCODEGEN_DIR:-${RUNNER_TEMP:-/tmp}/xcodegen-$version}

if command -v xcodegen >/dev/null; then
  echo "XcodeGen is already on this image."
  xcodegen --version
  exit 0
fi

digest() {
  if command -v shasum >/dev/null; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi
}

# The release zip: xcodegen/bin/xcodegen beside xcodegen/share/xcodegen, which XcodeGen reads its presets from.
from_release() {
  rm -rf "$base" && mkdir -p "$base" || return 1
  local zip="$base/xcodegen.zip"
  if ! curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 30 -o "$zip" "$url"; then
    echo "::warning title=$label XcodeGen::Could not download XcodeGen $version from $url."
    return 1
  fi
  local got
  got=$(digest "$zip")
  if [ "$got" != "$sha256" ]; then
    echo "::warning title=$label XcodeGen::XcodeGen $version's zip has SHA-256 $got, not the pinned $sha256; not using it."
    return 1
  fi
  unzip -q -o "$zip" -d "$base" || return 1
  [ -x "$base/xcodegen/bin/xcodegen" ] || { echo "::warning title=$label XcodeGen::The zip has no xcodegen/bin/xcodegen."; return 1; }
  echo "$base/xcodegen/bin" >> "${GITHUB_PATH:-/dev/null}"
  export PATH="$base/xcodegen/bin:$PATH"
}

if from_release; then
  echo "XcodeGen $version from its release zip (SHA-256 checked)."
  xcodegen --version
  exit 0
fi

echo "The release zip failed, so trying Homebrew (one retry)."
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
for try in 1 2; do
  if brew install xcodegen; then
    xcodegen --version
    exit 0
  fi
  echo "::warning title=$label XcodeGen::brew install xcodegen failed (try $try of 2)."
  [ "$try" -lt 2 ] && sleep 20
done
echo "::error title=$label XcodeGen::No XcodeGen: the pinned $version release zip and Homebrew both failed. This is the hosted runner, not the commit under test."
exit 1
