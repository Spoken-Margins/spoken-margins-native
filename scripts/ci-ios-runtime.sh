#!/bin/bash
# Makes sure a hosted Mac has the iOS 26 simulator runtime the app targets, before main-t3 and branch-t3 test on it
# (#5221). The hosted image ships iOS 27 only; Xcode 27.0 downloads iOS 26.5 in about 2.5 min (8.5 GB download, 8 GiB
# of disk; spike #4842, run 45285363085). An image that already has an iOS 26 runtime downloads nothing.
#
# A download that fails is tried again (3 tries in all). If there is still no iOS 26 runtime, the step fails with a
# clear message: testing on iOS 27 instead would miss iOS 26-only breaks such as #3984's 43.99-point button, and a red
# run says so where a warning would be lost. In main-t3 the failure comes before `pending`, so no commit status is set
# and the next tick tries again; no "Main T3 failed" issue is opened for it.
#
# A runtime that simctl lists as available can still be refused by `simctl create` ("Invalid runtime", #5570: runs
# 47765304711 and 47816221805, on builds 23F73 and 23F77 alike, while other runs of both passed). So every runtime is
# proved with a throwaway `simctl create` that is deleted again. One simctl calls invalid gets a fresh CoreSimulatorService and
# a second probe; refused again, it is deleted and downloaded anew, within the same 3 tries. scripts/lane_sim.py
# retries its own `simctl create` once the same way on a hosted runner, for a refusal that comes later.
#
# Usage: scripts/ci-ios-runtime.sh <workflow label>
set -uo pipefail

label=${1:-ci}
# The next step (SM_LANE_IOS_MAJOR, lane_sim.IOS_MAJOR) expects major 26.
version=26.5
major=26
tries=3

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

# Prints "<runtime identifier> <iPhone device type>" for the runtime runtime_of_major names, or nothing.
probe_target() {
  xcrun simctl list runtimes --json 2>/dev/null | /usr/bin/python3 -c '
import json, sys
major = sys.argv[1]
ok = [r for r in json.load(sys.stdin)["runtimes"]
      if r.get("isAvailable") and r.get("platform") == "iOS" and r["version"].split(".")[0] == major]
ok.sort(key=lambda r: [int(p) for p in r["version"].split(".") if p.isdigit()])
if ok and ok[-1].get("identifier"):
    r = ok[-1]
    phones = [t.get("identifier", "") for t in r.get("supportedDeviceTypes", []) if t.get("productFamily", "iPhone") == "iPhone"]
    phone = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
    if phones and phone not in phones:
        phone = phones[-1]
    print(r["identifier"], phone)
' "$major" 2>/dev/null
}

# Creates and deletes a throwaway iPhone on the runtime. Returns 0 when it works, 1 when simctl calls the runtime
# invalid (the #5570 fault), and 2 for any other failure (disk, device type), which says nothing about the runtime.
probe_once() {
  local identifier=$1 phone=$2 udid errors status=2
  errors=$(mktemp)
  if udid=$(xcrun simctl create "SM runtime probe" "$phone" "$identifier" 2>"$errors"); then
    xcrun simctl delete "$udid" >/dev/null 2>&1 || echo "::warning title=$label iOS::Could not delete probe device $udid."
    status=0
  else
    echo "simctl create on $identifier failed: $(cat "$errors")"
    grep -q 'Invalid runtime' "$errors" && status=1
  fi
  rm -f "$errors"
  return $status
}

# Proves the runtime takes a new device, restarting CoreSimulatorService once if simctl calls it invalid. Still
# invalid after the restart, it is deleted so the next download replaces it, and this returns 1. A probe that can't
# run, or fails for another reason, is a warning and returns 0: it is no evidence of a broken runtime.
probe_runtime() {
  local target identifier phone disk outcome
  target=$(probe_target)
  read -r identifier phone <<<"$target"
  if [ -z "${identifier:-}" ]; then
    echo "::warning title=$label iOS::simctl lists iOS $major but gave no identifier, so the runtime was not probed."
    return 0
  fi
  probe_once "$identifier" "$phone"; outcome=$?
  case $outcome in
    0) echo "simctl create works on $identifier."; return 0 ;;
    2) echo "::warning title=$label iOS::The probe of $identifier failed for a reason other than an invalid runtime; going on."
       return 0 ;;
  esac
  echo "::warning title=$label iOS::simctl lists $identifier as available but calls it invalid; restarting CoreSimulatorService (#5570)."
  xcrun simctl runtime list -v 2>&1 | head -40 || true
  killall -9 com.apple.CoreSimulator.CoreSimulatorService >/dev/null 2>&1 || true
  sleep 5
  xcrun simctl list runtimes >/dev/null 2>&1 || true
  probe_once "$identifier" "$phone"; outcome=$?
  case $outcome in
    0) echo "simctl create works on $identifier after the restart."; return 0 ;;
    2) echo "::warning title=$label iOS::After the restart the probe failed for another reason; going on."; return 0 ;;
  esac
  echo "::warning title=$label iOS::$identifier is still invalid after the restart; deleting it so it is downloaded again."
  # `simctl runtime list -j` keys each installed runtime image by its udid, which `simctl runtime delete` takes.
  for disk in $(xcrun simctl runtime list -j 2>/dev/null | /usr/bin/python3 -c '
import json, sys
for udid, r in json.load(sys.stdin).items():
    if r.get("runtimeIdentifier") == sys.argv[1]:
        print(udid)
' "$identifier" 2>/dev/null); do
    echo "Deleting runtime image $disk."
    xcrun simctl runtime delete "$disk" || echo "::warning title=$label iOS::Could not delete runtime image $disk."
  done
  return 1
}

found=$(runtime_of_major)
case $? in
  0) ;;
  *) echo "::error title=$label iOS::xcrun simctl could not list the simulator runtimes, so the run can't tell whether iOS $major is installed."
     exit 1 ;;
esac
if [ -n "$found" ]; then
  if probe_runtime; then
    echo "iOS $found is already on this image; nothing to download."
    exit 0
  fi
  found=''
fi

echo "No iOS $major simulator runtime on this image. Downloading iOS $version."
df -h / | tail -1
for try in $(seq 1 "$tries"); do
  start=$(date +%s)
  if xcodebuild -downloadPlatform iOS -buildVersion "$version" -architectureVariant arm64; then
    echo "Download $try of $tries finished in $(( $(date +%s) - start )) s."
    found=$(runtime_of_major) || found=''
    if [ -n "$found" ]; then
      probe_runtime && break
      found=''
    else
      echo "::warning title=$label iOS::The download finished but simctl lists no iOS $major runtime yet."
    fi
  else
    echo "::warning title=$label iOS::Download $try of $tries of iOS $version failed after $(( $(date +%s) - start )) s."
  fi
  [ "$try" -lt "$tries" ] && sleep $(( try * 30 ))
done

if [ -z "$found" ]; then
  echo "::error title=$label iOS::Could not install a working iOS $version simulator runtime after $tries tries. The run stops here rather than testing on iOS 27, which would miss iOS $major-only breaks (#5221)."
  exit 1
fi
echo "Installed iOS $found."
df -h / | tail -1
