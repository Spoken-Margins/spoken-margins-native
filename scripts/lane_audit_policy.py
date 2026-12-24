"""Which paths get an audit, shared by the auditor and the merge gate (#6834).

One list, so the gate waits for every audit the auditor starts. It was two: web player changes were audited and could
merge past a blocking finding.

Execution tiers remain test-scope's concern. A host-domain change can still
require a persistence audit. Keep the auditor's existing path exemptions.
"""
import re

PERSISTENCE_PATTERNS = [
    r"(^|/)SessionKitPersistence/",
    r"sqlite",
    r"migration",
    r"persist",
    r"ledger",
    r"(^|/)SessionEngine[^/]*\.swift$",
    r"^Contracts/fixtures/(persistence|prepared-audio)/",
]

NEVER_RISKY_RE = re.compile(
    r"(^|/)(docs|research|Design)/|(^|/)[^/]*Tests/|\.md$", re.I
)
# Risky areas, from the SKILL.md of the scheduled task this replaces.
# Matched case-insensitively against each changed path. Docs, research and
# test-only files never make a PR risky on their own (a test-only diff has
# been judged "no Codex audit due" by the threads, e.g. #418).
RISKY_PATTERNS = {
    "sharing": [
        r"(^|/)SessionKitSharing/",
        r"packet",
        r"^Contracts/fixtures/(sharing|interjection-packages)/",
    ],
    "persistence": PERSISTENCE_PATTERNS,
    "audio": [
        r"(^|/)SessionKitAudio/",
        r"audio ?session",
        r"playbackcoordinator",
        r"player",
        r"supertonic",
        r"^Contracts/fixtures/audio/",
    ],
    # The lane itself (owner rule 2026-10-01): a copy of LANE_PREFIXES and
    # LANE_FILES in the repo's scripts/test-scope.py, which the runner uses
    # for its hold. Keep the two in step. scripts/tests/ stays off (tests).
    "lane": [
        r"^\.github/workflows/",
        r"^scripts/lane",
        r"^scripts/(xcodebuild-lane|host-test-lane|install-lane-guard\.py|test-scope\.py"
        r"|hot_file_ratchet\.py|merge_audit\.py|merge_policy\.py|signoff_check\.py|verify-tests\.py|trunk\.py"
        r"|required_checks\.py|dispatch_required_check\.py"
        r"|owner_review_tap\.py|real_use_proof\.py|design_queue\.py"
        r"|parallel_unittest\.py|runner_test_seconds\.json|ci_step_budgets\.json)$",
        r"^TestPlans/(AppBehavior|AudioAdapters)\.xctestplan$",
    ],
}
_RISKY_RE = {k: [re.compile(p, re.I) for p in v] for k, v in RISKY_PATTERNS.items()}


def path_areas(paths: list[str]) -> list[str]:
    """The risky areas these paths touch, in RISKY_PATTERNS' order. Docs and tests alone make none."""
    counted = [path for path in paths if not NEVER_RISKY_RE.search(path)]
    return [area for area, patterns in _RISKY_RE.items()
            if any(pattern.search(path) for pattern in patterns for path in counted)]
