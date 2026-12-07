#!/bin/zsh
# Renders the bundled welcome piece (#4712) from App/SpokenMarginsApp/Resources/Welcome/welcome-piece.md with Phonon,
# the voice new listeners start on (#2858), and writes welcome-piece.m4a (mono HE-AAC, 24 kbps, chapter marks) and
# welcome-piece.json (chapters, paragraph times, digest) beside it. Mac with Apple silicon only.
#
# Never re-render once Cole's welcome Margin is recorded: his packet names the m4a by its SHA-256, so new bytes
# orphan it. Change the words first, then he records. The script refuses while a packet sits in the folder.
#
# Usage: scripts/render-welcome-piece.sh [--force] [bitrate]   (default 24000; try 32000 to compare by ear)
set -euo pipefail
root=${0:A:h:h}
dir=$root/App/SpokenMarginsApp/Resources/Welcome
force=0
if [[ ${1:-} == --force ]]; then force=1; shift; fi
bitrate=${1:-24000}
packets=($dir/*.spokenmargins(N))
if (( ${#packets} && ! force )); then
  echo "Cole's welcome Margin names this audio by its digest; a re-render orphans it. Use --force only with a new recording." >&2
  exit 1
fi
work=${SM_WELCOME_WORK:-$HOME/Library/Caches/sm-welcome-render}
models=$work/model/phonon-31m-en-coreml
mkdir -p $work

# The model is the catalog's Phonon archive, checked against the catalog's digest.
if [[ ! -f $models/bundle.json ]]; then
  curl -sSL -o $work/phonon.zip https://github.com/gradium-ai/xn-ptts/releases/download/v0.4.2/phonon-31m-en-coreml.zip
  echo "10f3a99fd39256db44f826267ef21d78cca959b16c0554926344c09fde27b436  $work/phonon.zip" | shasum -a 256 -c -
  unzip -q -o $work/phonon.zip -d $work/model
fi

swift build -c release --disable-keychain --package-path $root/scripts/welcome-render --scratch-path $work/build >$work/build.log 2>&1 \
  || { tail -20 $work/build.log; exit 1; }
$work/build/release/welcome-render --models $models --text $dir/welcome-piece.md \
  --wav $work/piece.wav --timings $work/timings.json 2>$work/render.log

afconvert -f m4af -d aach -b $bitrate $work/piece.wav $work/piece.m4a
manifest=$root/scripts/welcome_piece_manifest.py
mux() {
  python3 $manifest chapters $work/timings.json $work/chapters.txt $1
  ffmpeg -v error -y -i $work/piece.m4a -i $work/chapters.txt -map 0:a -map_metadata 1 -map_chapters 1 -c copy -f ipod $dir/welcome-piece.m4a
  afconvert -f WAVE -d LEI16 $dir/welcome-piece.m4a $work/decoded.wav
}
mux 0
offset=$(python3 $manifest offset $work/piece.wav $work/decoded.wav)
mux $offset
python3 $manifest manifest $work/timings.json $dir/welcome-piece.m4a $work/decoded.wav $dir/welcome-piece.json $offset
echo "offset: $offset ms"
afinfo $dir/welcome-piece.m4a | grep -E "estimated duration|bit rate"
ls -l $dir/welcome-piece.m4a
