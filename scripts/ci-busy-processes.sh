#!/usr/bin/env bash
# What is busy on a hosted Mac while the scripted journeys run (#7180): 12 of 13 runs from 2026-12-24 to 12-31 had
# one element query taking 3 to 17 s for minutes, whichever test was running, and nothing recorded what else ran.
# hosted-journeys.yml starts this in the background and uploads the file with the run's evidence. Local times, as in
# xcode-tests.log, so a slow spell there can be looked up here. Executable paths only, never arguments: the artifact
# of a public repository must not carry a token someone passed on a command line.
# Remove it once the process is named on #7180 and dealt with.
#
#   ci-busy-processes.sh <file> [samples]     samples: how many to take; 0 or none means until killed
set -u
out="${1:?the file to append to}"
samples="${2:-0}"
every="${SM_BUSY_EVERY:-30}"
mkdir -p "$(dirname "$out")"
taken=0
while :; do
  started=$(date +%s)
  {
    printf '=== %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    # The second of top's two samples: its CPU figures cover the 5 s between them; the first one's are all zero. The
    # header carries load, memory, swap and disk totals.
    top -l 2 -s 5 -n 15 -o cpu -stats pid,ppid,cpu,mem,state,time,command |
      awk '/^Processes:/ { block++ } block == 2'
    printf -- '--- paths, busiest first\n'
    ps -A -r -o pid=,ppid=,%cpu=,rss=,time=,comm= | head -n 15
  } >>"$out" 2>&1
  taken=$((taken + 1))
  [ "$samples" -gt 0 ] && [ "$taken" -ge "$samples" ] && break
  rest=$((every - ($(date +%s) - started)))
  [ "$rest" -gt 0 ] && sleep "$rest"
done
