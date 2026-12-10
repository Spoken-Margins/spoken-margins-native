#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE="$ROOT/Packages/SessionKit"

cd "$PACKAGE"
# Let SwiftPM select every test product. Toolchains can emit either an aggregate
# PackageTests bundle or separate target bundles; a fixed bundle path skips/fails
# valid tests after that layout changes. The outer runner verifies exact test IDs.
# A full run takes a Mac-wide host-test slot (#350); inside verify-tests.py it already holds one.
# Inside Codex's sandbox (CODEX_SANDBOX is set) SwiftPM can't start its own sandbox for the
# manifest ("sandbox_apply: Operation not permitted"), so it runs without one there.
#
# --build-only builds the package and its tests; --skip-build then runs the tests without building.
# verify-tests.py uses the pair so a slow build can't eat the tests' time limit (#844). With no
# argument it builds and tests, as before.
#
# verify-tests.py splits the run (#1328): SessionKitCoreTests in parallel (--core-parallel <xunit file>; with
# --parallel SwiftPM prints no line for a passing test, so the result file is the record), and the other two
# targets serially (--rest), because they hold real-time AVFoundation tests that need the machine to themselves.
# --core-serial is the fallback when the parallel run fails. --skip-build alone runs every test serially.
# A filter is a regex on "Module.Class/test", so each group is anchored on its module names.
#
# --tools builds and tests Packages/SessionKitTools, the developer tools built on SessionKit (#1873). It first seeds its SwiftPM
# state from SessionKit's (seed-sessionkit-tools-state.sh, #4664). Its build goes
# inside SessionKit's .build, which worktrees and the lane link to a warm cache that disk relief can clear.
#
# #1956: XCTest's output to a file is block-buffered, so a hung run's log ended hundreds of results before the test
# that hung. Unbuffered, each test's "started" line reaches the log as it starts.
export NSUnbufferedIO=YES
# #5145: a trailing `--skip <regex>` (verify-tests.py --leave-out-slow, scripts/slow_tier.py) leaves those tests out of
# --core-parallel, --core-serial and --rest; `--only <regex>` runs just those tests (verify-tests.py --plan slow).
ARGS=()
SKIP=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip) [[ -n "${2:-}" ]] || { echo "usage: --skip <regex>" >&2; exit 2; }; SKIP=(--skip "$2"); shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}
SANDBOX=()
if [[ -n "${CODEX_SANDBOX:-}" ]]; then
  SANDBOX=(--disable-sandbox)
fi
CORE='^SessionKitCoreTests\.'
REST='^(SessionKitTests|SessionKitTraceTests)\.'
# #6075: run without --parallel, SwiftPM hands xctest every selected test name in one argument list, and macOS refuses
# a list over 1 MiB (posix_spawn "Argument list too long"). SessionKitCoreTests passed that at 11,697 tests (1.1 MB),
# so its serial run (the fallback that decides a failed parallel run) never started. Serial runs of the core tests go
# in shards by the first letter of the test class, each well under the limit; together they cover every class once.
# scripts/tests/test_sessionkit_steps.py checks the shards still fit as tests are added.
CORE_SHARDS=('^SessionKitCoreTests\.[A-K]' '^SessionKitCoreTests\.[L-O]' '^SessionKitCoreTests\.[P-R]' '^SessionKitCoreTests\.[^A-R]')
# Runs `swift test --skip-build` once per filter, every one even after a failure, and exits with the first failure.
serial_runs() {
  local status=0 filter
  for filter in "$@"; do
    "$ROOT/scripts/host-test-lane" swift test --skip-build --filter "$filter" ${SKIP[@]+"${SKIP[@]}"} ${SANDBOX[@]+"${SANDBOX[@]}"} || {
      local code=$?; [[ $status -ne 0 ]] || status=$code; }
  done
  return "$status"
}
WORKERS=4  # the Mac also runs builds and other jobs: leave it room
case "${1:-}" in
  --core-parallel)
    [[ -n "${2:-}" ]] || { echo "usage: $0 --core-parallel <xunit file>" >&2; exit 2; }
    exec "$ROOT/scripts/host-test-lane" swift test --skip-build --parallel --num-workers "$WORKERS" --filter "$CORE" --xunit-output "$2" ${SKIP[@]+"${SKIP[@]}"} ${SANDBOX[@]+"${SANDBOX[@]}"} ;;
  --core-serial) serial_runs "${CORE_SHARDS[@]}"; exit $? ;;
  --rest) exec "$ROOT/scripts/host-test-lane" swift test --skip-build --filter "$REST" ${SKIP[@]+"${SKIP[@]}"} ${SANDBOX[@]+"${SANDBOX[@]}"} ;;
  --only)
    [[ -n "${2:-}" ]] || { echo "usage: $0 --only <regex>" >&2; exit 2; }
    exec "$ROOT/scripts/host-test-lane" swift test --skip-build --filter "$2" ${SANDBOX[@]+"${SANDBOX[@]}"} ;;
  --build-only) exec "$ROOT/scripts/host-test-lane" swift build --build-tests ${SANDBOX[@]+"${SANDBOX[@]}"} ;;
  --tools) bash "$ROOT/scripts/seed-sessionkit-tools-state.sh" "$PACKAGE"; exec "$ROOT/scripts/host-test-lane" swift test --package-path "$ROOT/Packages/SessionKitTools" --scratch-path "$PACKAGE/.build/tools" ${SANDBOX[@]+"${SANDBOX[@]}"} ;;
  # Every test serially: the other two targets, then the core shards (one list of every test is over the limit).
  --skip-build) serial_runs "$REST" "${CORE_SHARDS[@]}"; exit $? ;;
  "") "$ROOT/scripts/host-test-lane" swift build --build-tests ${SANDBOX[@]+"${SANDBOX[@]}"}
      serial_runs "$REST" "${CORE_SHARDS[@]}"; exit $? ;;
  *) echo "usage: $0 [--build-only | --skip-build | --core-parallel <xunit file> | --core-serial | --rest | --only <regex> | --tools] [--skip <regex>]" >&2; exit 2 ;;
esac
