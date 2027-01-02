"""The paths only the owner merges: one list, read by every script that decides or shows his merge tap.

Owner rule 2026-10-09 (#1203, #1210): a PR touching `.github/` or the merge rules merges only on the owner's tap
(the `owner-tap` label or his approving review of the head), because a bad workflow or rule could wave later PRs
through. Owner, 2026-12-10 (#5928, #6113): the CI and lane scripts are his tap too, "I think this is significant
enough that it should require my tap."

What is on the list:
1. Everything under `.github/`, the merge rules (scripts/lane_merge_rules.py) and this file.
2. Every file under scripts/ or ops/ that a workflow runs to build, test, ship or deploy (OWNER_TAP_FILES): the CI
   flow, the main-t3 and release-launch gate, the phone build and TestFlight upload, and the server and site deploys.
   On 2026-12-14 #6249 changed scripts/verify-tests.py and scripts/release_launch.py and could not carry
   `needs-owner-tap`, because neither was listed.
3. The lane and CI script families by name (`scripts/ci-*`, `scripts/lane_*`, `scripts/lane-*`), which the Mac lane
   runs without a workflow naming them (#5928 changed scripts/lane_sim.py), and the two folders a workflow uses whole.

Every other file a workflow names is in NOT_HELD with its reason: the merge-queue, trust and audit helpers the owner
kept off on 2026-11-22, and scripts that only report. scripts/tests/test_owner_tap_paths.py reads the workflows and
fails when one names a file in neither, so a new script a workflow runs is put on one side on purpose.

Not covered: tests under scripts/tests/, and what a listed script imports or runs in turn. Following those would
hold nearly every script and validator in the repository.

Read by scripts/lane_merge_rules.py (merge policy), scripts/owner_tap_alert.py (`needs-owner-tap` and the alert),
scripts/owner_review_tap.py, scripts/sm_status.py, ops/codex/sm_codex_audit.py and ops/away/away_check.py. The
workflows that check out only a few files list this one too (a test keeps them in step). .github/CODEOWNERS names
the same paths for the owner, and a test keeps it equal.

Stdlib only, no imports, Python 3.9-compatible.
"""
from __future__ import annotations

OWNER_TAP_FILES = frozenset({
    'ops/bandwidth/bandwidth_check.py',
    'ops/bandwidth/sm-bandwidth.service',
    'ops/bandwidth/sm-bandwidth.timer',
    'ops/dial/dial_gate.py',
    'ops/dial/sm-dial-gate.service',
    'ops/dial/sm-dial-gate.timer',
    'ops/dispatch-backstop/sm-dispatch-backstop.service',
    'ops/dispatch-backstop/sm-dispatch-backstop.timer',
    'ops/dispatch-backstop/sm_dispatch_backstop.py',
    'ops/testdesk/sm_integration_run.py',
    'ops/voice-catalog/sm-voice-catalog.service',
    'ops/voice-catalog/sm-voice-catalog.timer',
    'scripts/TestFlightOwnerUploadOptions.plist',
    'scripts/TestFlightUploadOptions.plist',
    'scripts/android_compile_scope.py',  # decides which Android steps a required check runs (#7012)
    'scripts/bootstrap-python-tools.sh',
    'scripts/branch_t3.py',
    'scripts/check-build29-database.sh',
    'scripts/deploy-spoken-margins-site.sh',
    'scripts/deploy-ssh-setup.sh',
    'scripts/deploy_check.py',
    'scripts/freeze-shipped-reader.sh',
    'scripts/hosted_t3_check.py',
    'scripts/journeys_gate.py',  # holds an upload on a red journey (#7267)
    'scripts/journeys_promotion_pr.py',  # runs with a token that can push
    'scripts/lane_merge_rules.py',
    'scripts/linux_core_tests.py',
    'scripts/main_slow.py',
    'scripts/main_t3.py',
    'scripts/main_t3_bisect.py',
    'scripts/main_t3_gate.py',
    'scripts/merge_group_mac.py',  # decides two required checks in every merge group (#6486)
    'scripts/owner_tap_paths.py',
    'scripts/phone_build_settings.py',
    'scripts/queue_guards.py',
    'scripts/release_gate.py',
    'scripts/release_launch.py',
    'scripts/run-sessionkit-linux-tests.sh',
    'scripts/test-scope.py',
    'scripts/testflight_owner.py',
    'scripts/testflight_testers.py',
    'scripts/testflight_upload.py',
    'scripts/verify-bundle.py',
    'scripts/verify-tests.py',
    'scripts/voice_catalog.py',
    'scripts/voice_catalog_tools.py',
})

# Files a workflow runs that stay off the list, each with its reason. scripts/tests/test_owner_tap_paths.py fails when a
# workflow names a file that is in neither OWNER_TAP_FILES nor here, so a new script is put on one side on purpose.
MERGE_HELPER = ('a merge-queue, trust or audit helper: the owner kept these off his list on 2026-11-22 (#4915). '
                'The merge rules themselves (scripts/lane_merge_rules.py) stay his tap.')
REPORT = 'reports, counts or alerts only: it decides no merge, test, build, upload or deploy'
NOT_HELD = {
    'scripts/comment_trust.py': MERGE_HELPER,
    'scripts/conflict_resolver.py': MERGE_HELPER,
    'scripts/merge_audit.py': MERGE_HELPER,
    'scripts/merge_policy.py': MERGE_HELPER,
    'scripts/merge_queue_dequeued.py': MERGE_HELPER,
    'scripts/merge_queue_label_bridge.py': MERGE_HELPER,
    'scripts/no_runner.py': MERGE_HELPER,
    'scripts/open_cloud_prs.py': MERGE_HELPER,
    'scripts/owner_review_tap.py': MERGE_HELPER,
    'scripts/owner_tap_alert.py': MERGE_HELPER,
    'scripts/required_checks.py': MERGE_HELPER,
    'scripts/rerun_cancelled_check.py': MERGE_HELPER,
    'scripts/signoff_check.py': MERGE_HELPER,
    'scripts/trunk.py': MERGE_HELPER,
    'ops/codex/sm_codex_audit.py': MERGE_HELPER,
    'scripts/api_budget_watch.py': REPORT,
    'scripts/ci_harness.py': REPORT,
    'scripts/ci_step_budgets.py': REPORT,
    'scripts/deploy_wait_alert.py': REPORT,
    'scripts/dep_vuln_watch.py': REPORT,
    'scripts/flake_tally.py': REPORT,
    'scripts/flake_tally_report.py': REPORT,
    'scripts/interaction_limit_watch.py': REPORT,
    'scripts/linux_core_tally.py': REPORT,
    'scripts/merge_stall_watch.py': REPORT,
    'scripts/package_watch.py': REPORT,
    'scripts/pipeline_dashboard.py': REPORT,
    'scripts/pipeline_events.py': REPORT,
    'scripts/sm_live.py': REPORT,
    'scripts/substack-canary.sh': REPORT,
    'scripts/substack_canary_issue.py': REPORT,
}

OWNER_TAP_PREFIXES = (
    '.github/',
    'scripts/ci-',
    'scripts/lane_',
    'scripts/lane-',
    'scripts/build29-db-reader/',  # the shipped reader the packet-compat check builds (shipped-build-compat.yml)
    'ops/server-deploy/',  # checked out whole by server-deploy.yml and smserver-deploy.yml
)


def is_owner_tap(path: str) -> bool:
    """Whether a change to <path> merges only on the owner's tap."""
    return bool(path) and (path in OWNER_TAP_FILES or path.startswith(OWNER_TAP_PREFIXES))


def owner_tap_paths(paths) -> list:
    """The <paths> only the owner's tap merges, sorted."""
    return sorted({p for p in paths or [] if is_owner_tap(p)})
