#!/bin/sh
# (Mac) The pictures the app would cut for picture-only figures (#4587), for papers of the C1 corpus, to look at.
#
#   research/C1/mac/figure-clips.sh pmc-pmc11960816 pmc-pmc10817199
#
# Writes artifacts/4587/<paper id>/ (git ignores artifacts/): one PNG per caption float and summary.json. Commit no
# PDF and no crop. Needs the corpus PDFs, which it fetches as run.sh does.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
c1=$(cd "$here/.." && pwd)
repo=$(cd "$c1/../.." && pwd)
[ "$#" -gt 0 ] || { echo "usage: figure-clips.sh <paper-id>..." >&2; exit 2; }
if [ ! -x "$c1/.venv/bin/python" ]; then
    python3 -m venv "$c1/.venv"
    "$c1/.venv/bin/pip" install --quiet -r "$c1/requirements.txt"
fi
"$c1/.venv/bin/python" "$c1/tools/fetch.py" --only "$@" || echo "Warning: some PDFs failed to fetch." >&2
"$here/sync-app-sources.sh"
swift build --package-path "$here" -c release
"$here/.build/release/c1-extract" --root "$c1" --figure-clips "${FIGURE_CLIPS_DIR:-$repo/artifacts/4587}" --only "$@"
