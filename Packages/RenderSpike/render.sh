#!/bin/zsh
# Renders the spike's scenes to PNGs with no simulator. Mac Catalyst is the default: iOS font sizes and UIKit.
#   Packages/RenderSpike/render.sh [catalyst|appkit] [out folder]
set -euo pipefail
here=${0:A:h}
mode=${1:-catalyst}
out=${2:-$here/../../artifacts/render-spike}
cd $here
if [[ $mode == catalyst ]]; then
  swift build --scratch-path .build-catalyst --triple arm64-apple-ios26.0-macabi
  .build-catalyst/out/Products/Debug-maccatalyst/RenderSpike $out
else
  swift build
  "$(swift build --show-bin-path)/RenderSpike" $out
fi
