#!/bin/bash
# Makes sure a hosted Mac has the iOS 26 simulator runtime the app targets, before main-t3 and branch-t3 test on it
# (#5221). The hosted image ships iOS 27 only; Xcode 27.0 downloads iOS 26.5 in about 2.5 min (8.5 GB download, 8 GiB
# of disk; spike #4842, run 45285363085). An image that already has an iOS 26 runtime downloads nothing.
#
# Why the runtime is then moved to a plain bundle (#6366). Xcode installs iOS 26.5 as a MobileAsset "Patchable Cryptex
# Disk Image". On the 12-16 image (Xcode 27.3 RC beside 27.0, one system CoreSimulator 1215.3 for both) that kind can't
# be mounted as a cryptex on a hosted VM (libcryptex: "Image4 manifest is empty"), so simdiskimaged falls back to a plain
# mount, registers the same image again, and keeps retrying for the whole run: it unmounts and ejects the shared volume
# /Library/Developer/CoreSimulator/Volumes/iOS_23F7x under the test's simulators. Probe runs 50205244049 to 50205273638
# show it mid-test; it explains every fault on #6366 ("cannot determine the runtime bundle", "simctl boot failed: No such
# file", clone startup stalls). So the script copies the runtime bundle (from a private, read-only attach of a copy of
# the image) to /Library/Developer/CoreSimulator/Profiles/Runtimes, where CoreSimulator lists it as a "Legacy Download"
# that nothing remounts, deletes the cryptex registrations and restarts the simulator service. Exploration run 50274490791: one registration, five boots of an iOS 26.5 clone over
# 18 min, no remount. It costs about 10 min (a 16 GB copy) per run.
#
# A download that fails is tried again (3 tries in all). If there is still no iOS 26 runtime, the step fails with a
# clear message: testing on iOS 27 instead would miss iOS 26-only breaks such as #3984's 43.99-point button, and a red
# run says so where a warning would be lost. In main-t3 the failure comes before `pending`, so no commit status is set
# and the next tick tries again; no "Main T3 failed" issue is opened for it.
#
# Usage: scripts/ci-ios-runtime.sh <workflow label>
set -uo pipefail

label=${1:-ci}
# The next step (SM_LANE_IOS_MAJOR, lane_sim.IOS_MAJOR) expects major 26.
version=26.5
major=26
tries=3
# Where CoreSimulator finds plain runtime bundles. A test points it elsewhere.
runtimes_dir=${SM_SIM_RUNTIMES_DIR:-/Library/Developer/CoreSimulator/Profiles/Runtimes}

# Prints the newest available iOS runtime of $major ("26.5 (23F77)"), or nothing. Returns 2 when simctl can't list
# the runtimes, so a broken listing is never read as "no iOS 26" (which would start an 8.5 GB download).
runtime_of_major() {
  local listing
  listing=$(xcrun simctl list runtimes --json) || return 2
  printf '%s' "$listing" | /usr/bin/python3 -c '
import json, sys
major = sys.argv[1]
ok = [r for r in json.load(sys.stdin)["runtimes"]
      if r.get("isAvailable") and r.get("platform") == "iOS" and r["version"].split(".")[0] == major]
ok.sort(key=lambda r: [int(p) for p in r["version"].split(".") if p.isdigit()])
print("%s (%s)" % (ok[-1]["version"], ok[-1].get("buildversion", "?")) if ok else "")
' "$major" || return 2
}

# Prints one line per iOS $major disk image: "<uuid>\t<image kind>\t<state>\t<bundle path>\t<mount path>\t<image path>".
ios_images() {
  xcrun simctl runtime list -v | /usr/bin/python3 -c '
import re, sys
major = sys.argv[1]
cur = None
for line in sys.stdin.read().splitlines() + [""]:
    head = re.match(r"^iOS (\d+)\.\S* \(\S+\) - ([0-9A-F-]{36})$", line)
    if head or not line.startswith("    "):
        if cur and cur["major"] == major:
            print("\t".join([cur["uuid"], cur.get("Image Kind", ""), cur.get("State", ""), cur.get("Bundle Path", ""),
                             cur.get("Mount Path", ""), cur.get("Image Path", "")]))
        cur = dict(major=head.group(1), uuid=head.group(2)) if head else None
        continue
    if cur is not None and ": " in line:
        key, value = line.strip().split(": ", 1)
        cur.setdefault(key, value)
' "$major"
}

# Moves a cryptex-held iOS $major runtime to a plain bundle that simdiskimaged leaves alone (#6366, see above).
settle_runtime() {
  local images bundle dest uuid
  images=$(ios_images) || { echo "::error title=$label iOS::simctl could not list the runtime images."; return 1; }
  if [ -z "$images" ]; then
    echo "::error title=$label iOS::simctl runtime list -v shows no iOS $major image, so the run can't tell how it is held."
    return 1
  fi
  if ! printf '%s\n' "$images" | awk -F'\t' '$2 ~ /Cryptex/ {f=1} END {exit !f}'; then
    echo "The iOS $major runtime is not a cryptex image; nothing to move."
    return 0
  fi
  local row mount image_path rel image work
  row=$(printf '%s\n' "$images" | awk -F'\t' '$2 ~ /Cryptex/ && $3 == "Ready" && $4 != "" && $5 != "" && $6 != "" {print; exit}')
  bundle=$(printf '%s' "$row" | cut -f4); mount=$(printf '%s' "$row" | cut -f5); image_path=$(printf '%s' "$row" | cut -f6)
  rel=${bundle#"$mount"/}
  if [ -z "$row" ] || [ "$rel" = "$bundle" ]; then
    echo "::error title=$label iOS::No ready iOS $major cryptex image with a bundle under its mount to move. Images: $images"
    return 1
  fi
  # The shared mount can be pulled away at any moment (run 50283555998 lost it mid-copy), so copy from a private one:
  # clone the image file (APFS, instant), delete the cryptex registrations so nothing rescans it, attach the clone
  # read-only at a mount point simdiskimaged doesn't manage, and copy the bundle from there.
  image=$image_path
  [ -d "$image" ] && image=$(find "$image" -type f -size +1000000k -print 2>/dev/null | head -1)
  if [ -z "$image" ] || [ ! -f "$image" ]; then
    echo "::error title=$label iOS::Can't find the iOS $major image file under $image_path."
    ls -laR "$image_path" 2>&1 | head -40
    return 1
  fi
  work="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ios-$major-runtime"
  sudo rm -rf "$work"; mkdir -p "$work/mnt"
  local start; start=$(date +%s)
  if ! { sudo cp -c "$image" "$work/image" 2>/dev/null || sudo cp "$image" "$work/image"; }; then
    echo "::error title=$label iOS::Could not copy the iOS $major image file $image."
    return 1
  fi
  echo "Took a copy of $image in $(( $(date +%s) - start )) s."
  for uuid in $(printf '%s\n' "$images" | awk -F'\t' '$2 ~ /Cryptex/ {print $1}'); do
    xcrun simctl runtime delete "$uuid" || echo "Could not delete runtime image $uuid (it may share an asset already deleted)."
  done
  sudo killall -9 com.apple.CoreSimulator.CoreSimulatorService simdiskimaged 2>/dev/null || true
  if ! sudo hdiutil attach -readonly -nobrowse -noverify -mountpoint "$work/mnt" "$work/image" &&
     ! sudo hdiutil attach -readonly -nobrowse -noverify -mountpoint "$work/mnt" \
         -imagekey diskimage-class=CRawDiskImage "$work/image"; then
    echo "::error title=$label iOS::Could not attach the iOS $major image copy."
    return 1
  fi
  dest="$runtimes_dir/$(basename "$bundle")"
  start=$(date +%s)
  sudo mkdir -p "$runtimes_dir"
  sudo rm -rf "$dest"
  if ! sudo ditto "$work/mnt/$rel" "$dest" || [ ! -f "$dest/Contents/Info.plist" ]; then
    echo "::error title=$label iOS::Copying the iOS $major runtime bundle to $dest failed."
    sudo hdiutil detach "$work/mnt" -force >/dev/null 2>&1
    return 1
  fi
  echo "Copied the iOS $major runtime to $dest in $(( $(date +%s) - start )) s."
  sudo hdiutil detach "$work/mnt" -force >/dev/null 2>&1 || true
  sudo rm -rf "$work"
  sudo killall -9 com.apple.CoreSimulator.CoreSimulatorService simdiskimaged 2>/dev/null || true
  # The service comes back on the next simctl call; give it up to a minute to list the bundle.
  local wait
  for wait in 1 2 3 4 5 6; do
    sleep 10
    images=$(ios_images) || images=''
    [ "$(printf '%s\n' "$images" | awk -F'\t' -v d="$dest" 'NF {n++} $2 == "Legacy Download" && $3 == "Ready" && $4 == d {ok++} END {print (n == 1 && ok == 1)}')" = 1 ] && break
  done
  echo "iOS $major images now:"; printf '%s\n' "$images"
  if [ "$(printf '%s\n' "$images" | awk -F'\t' -v d="$dest" 'NF {n++} $2 == "Legacy Download" && $3 == "Ready" && $4 == d {ok++} END {print (n == 1 && ok == 1)}')" != 1 ]; then
    echo "::error title=$label iOS::After the move the iOS $major runtime is not one ready plain bundle at $dest."
    return 1
  fi
  found=$(runtime_of_major) || found=''
  if [ -z "$found" ]; then
    echo "::error title=$label iOS::After the move simctl lists no available iOS $major runtime."
    return 1
  fi
  echo "iOS $found is held as a plain bundle."
  df -h / | tail -1
}

found=$(runtime_of_major)
case $? in
  0) ;;
  *) echo "::error title=$label iOS::xcrun simctl could not list the simulator runtimes, so the run can't tell whether iOS $major is installed."
     exit 1 ;;
esac
if [ -n "$found" ]; then
  echo "iOS $found is already on this image; nothing to download."
  exit 0
fi

echo "No iOS $major simulator runtime on this image. Downloading iOS $version."
df -h / | tail -1
for try in $(seq 1 "$tries"); do
  start=$(date +%s)
  if xcodebuild -downloadPlatform iOS -buildVersion "$version" -architectureVariant arm64; then
    echo "Download $try of $tries finished in $(( $(date +%s) - start )) s."
    found=$(runtime_of_major) || found=''
    [ -n "$found" ] && break
    echo "::warning title=$label iOS::The download finished but simctl lists no iOS $major runtime yet."
  else
    echo "::warning title=$label iOS::Download $try of $tries of iOS $version failed after $(( $(date +%s) - start )) s."
  fi
  [ "$try" -lt "$tries" ] && sleep $(( try * 30 ))
done

if [ -z "$found" ]; then
  echo "::error title=$label iOS::Could not install the iOS $version simulator runtime after $tries tries. The run stops here rather than testing on iOS 27, which would miss iOS $major-only breaks (#5221)."
  exit 1
fi
echo "Installed iOS $found."
df -h / | tail -1
settle_runtime || exit 1
