"""The owner-tap list covers every script a workflow runs, or names it as left off on purpose (#6113).

On 2026-12-14 #6249 changed scripts/verify-tests.py and scripts/release_launch.py, the scripts main-t3 and the
release-launch gate run, and could not carry `needs-owner-tap`: the list was only `.github/` and the merge rules,
so nothing held it for the owner. These tests read the workflows, so a script a workflow starts running can't stay
off the list unless someone puts it in NOT_HELD with a reason.
"""
from __future__ import annotations

import importlib.util
import re
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / 'scripts'
sys.path.insert(0, str(SCRIPTS))
import owner_tap_paths as tap  # noqa: E402

WORKFLOW_GLOBS = ('.github/workflows/*.yml', '.github/workflows/*.yaml', '.github/actions/**/*.yml',
                  '.github/actions/**/*.yaml')
# A path under scripts/ or ops/, not inside a longer path or word.
REF = re.compile(r'(?<![\w/.-])(?:\./)?((?:scripts|ops)/[A-Za-z0-9_./-]*[A-Za-z0-9_-])')
TRAILING_COMMENT = re.compile(r'\s#\s.*$')
# Scripts that read the list and are checked out on their own by some workflow.
READERS = ('scripts/owner_tap_alert.py', 'scripts/owner_review_tap.py', 'scripts/lane_merge_rules.py',
           'scripts/sm_status.py', 'scripts/conflict_resolver.py')


def referenced(text: str) -> set[str]:
    """The scripts/ and ops/ paths a workflow names outside comments."""
    found = set()
    for line in text.splitlines():
        if line.lstrip().startswith('#'):
            continue
        for match in REF.finditer(TRAILING_COMMENT.sub('', line)):
            found.add(match.group(1).rstrip('.'))
    return found


def workflow_files() -> list[Path]:
    return sorted({p for pattern in WORKFLOW_GLOBS for p in ROOT.glob(pattern)})


def workflow_references() -> dict[str, set[str]]:
    """Each named path, with the workflows that name it."""
    refs: dict[str, set[str]] = {}
    for workflow in workflow_files():
        for path in referenced(workflow.read_text()):
            refs.setdefault(path, set()).add(workflow.name)
    return refs


def load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Scanner(unittest.TestCase):
    def test_it_reads_commands_and_skips_comments(self):
        text = ("# scripts/in_a_comment.py\n"
                "      - run: python3 scripts/verify-tests.py --plan app  # scripts/trailing.py\n"
                "        sparse-checkout: |\n"
                "          scripts/owner_tap_alert.py\n"
                "      - run: ./scripts/ci-xcodegen.sh\n"
                "    paths: ['scripts/build29-db-reader/**']\n")
        self.assertEqual(referenced(text), {'scripts/verify-tests.py', 'scripts/owner_tap_alert.py',
                                            'scripts/ci-xcodegen.sh', 'scripts/build29-db-reader'})

    def test_it_finds_the_gate_scripts_in_the_real_workflows(self):
        # If the scanner went blind, the coverage test below would pass on nothing.
        refs = workflow_references()
        for path in ('scripts/verify-tests.py', 'scripts/release_launch.py', 'scripts/main_t3.py',
                     'scripts/merge_policy.py'):
            self.assertIn(path, refs)


class Coverage(unittest.TestCase):
    def test_every_script_a_workflow_runs_is_held_or_left_off_on_purpose(self):
        missing = []
        for path, workflows in sorted(workflow_references().items()):
            if path.startswith('scripts/tests/'):
                continue  # tests are never held (#6113, Must not break)
            full = ROOT / path
            if full.is_dir():
                if not tap.is_owner_tap(path.rstrip('/') + '/'):
                    missing.append(f'{path}/ (a folder, named by {", ".join(sorted(workflows))})')
            elif full.is_file() and not tap.is_owner_tap(path) and path not in tap.NOT_HELD:
                missing.append(f'{path} (named by {", ".join(sorted(workflows))})')
        self.assertEqual(missing, [], 'A workflow runs these, but scripts/owner_tap_paths.py neither holds them for '
                                      "the owner's tap (OWNER_TAP_FILES) nor says why not (NOT_HELD)")

    def test_the_phone_and_release_gate_scripts_are_held(self):
        # #6249's files, and the rest of the main-t3, release-launch, phone and upload gate.
        for path in ('scripts/verify-tests.py', 'scripts/release_launch.py', 'scripts/main_t3.py',
                     'scripts/main_t3_gate.py', 'scripts/branch_t3.py', 'scripts/testflight_upload.py',
                     'scripts/phone_build_settings.py', 'scripts/test-scope.py', 'scripts/ci-ios-runtime.sh',
                     'scripts/lane_sim.py', 'scripts/lane_merge_rules.py', 'scripts/owner_tap_paths.py',
                     '.github/workflows/main-t3.yml'):
            self.assertTrue(tap.is_owner_tap(path), path)

    def test_tests_and_ordinary_code_are_not_held(self):
        for path in ('scripts/tests/test_lane_sim.py', 'scripts/tests/test_owner_tap_paths.py',
                     'App/SpokenMarginsApp/Sources/SpokenMarginsApp/Gate1AppModel.swift', 'docs/decisions.md',
                     'scripts/sm_sweep.py', 'x/.github/y', 'docs/scripts/verify-tests.py', ''):
            self.assertFalse(tap.is_owner_tap(path), path)

    def test_each_file_is_on_one_side_and_exists(self):
        self.assertEqual(sorted(tap.OWNER_TAP_FILES & set(tap.NOT_HELD)), [])
        for path in sorted(tap.OWNER_TAP_FILES | set(tap.NOT_HELD)):
            self.assertTrue((ROOT / path).is_file(), f'{path} is listed but does not exist: renamed or removed?')
        for path in tap.NOT_HELD:
            self.assertFalse(tap.is_owner_tap(path), f'{path} is in NOT_HELD but a prefix holds it anyway')
        tracked = subprocess.run(['git', 'ls-files'], cwd=ROOT, capture_output=True, text=True, check=True).stdout
        tracked = tracked.splitlines()
        for prefix in tap.OWNER_TAP_PREFIXES:
            self.assertTrue(any(p.startswith(prefix) for p in tracked), f'{prefix} matches no tracked file')

class Readers(unittest.TestCase):
    """Every script that decides or shows the tap reads this one list."""

    SAMPLE = ('.github/workflows/main-t3.yml', 'scripts/verify-tests.py', 'scripts/release_launch.py',
              'scripts/lane_sim.py', 'scripts/merge_policy.py', 'scripts/tests/test_lane_sim.py', 'App/x.swift',
              'ops/server-deploy/sm_deploy.py')

    def expected(self):
        return [p for p in self.SAMPLE if tap.is_owner_tap(p)]

    def test_the_merge_rules(self):
        rules = load('lane_merge_rules_for_tap_test', SCRIPTS / 'lane_merge_rules.py')
        scope = {'files': [{'path': p} for p in self.SAMPLE]}
        self.assertEqual(rules.owner_tap_paths(scope), sorted(self.expected()))

    def test_the_alert_and_the_review_tap(self):
        alert = load('owner_tap_alert_for_tap_test', SCRIPTS / 'owner_tap_alert.py')
        review = load('owner_review_tap_for_tap_test', SCRIPTS / 'owner_review_tap.py')
        self.assertEqual(alert.owner_tap_paths([{'filename': p} for p in self.SAMPLE]), sorted(self.expected()))
        self.assertTrue(review.touches_tap_paths(['scripts/verify-tests.py']))
        self.assertFalse(review.touches_tap_paths(['scripts/merge_policy.py', 'App/x.swift']))

    def test_the_audit_and_the_away_check(self):
        audit = load('sm_codex_audit_for_tap_test', ROOT / 'ops/codex/sm_codex_audit.py')
        self.assertTrue(audit.touches_owner_tap([{'filename': 'scripts/release_launch.py'}]))
        self.assertFalse(audit.touches_owner_tap([{'filename': 'scripts/merge_policy.py'}]))
        away = load('away_check_for_tap_test', ROOT / 'ops/away/away_check.py')
        self.assertTrue(away.touches_owner_paths([{'path': 'scripts/verify-tests.py'}]))
        self.assertFalse(away.touches_owner_paths([{'path': 'scripts/tests/test_lane_sim.py'}]))

    def test_no_reader_keeps_its_own_copy(self):
        for path in READERS + ('ops/codex/sm_codex_audit.py', 'ops/away/away_check.py'):
            text = (ROOT / path).read_text()
            self.assertNotRegex(text, r"(?m)^OWNER_TAP_(FILES|PREFIXES) = [\{\(\[]",
                                f'{path} keeps its own copy of the owner-tap list; read scripts/owner_tap_paths.py')

    def test_a_workflow_that_checks_out_a_reader_checks_out_the_list(self):
        for workflow in workflow_files():
            text = workflow.read_text()
            for block in re.finditer(r'(?m)^(\s+)sparse-checkout: \|\n((?:\1  .*\n)+)', text):
                listed = {line.strip() for line in block.group(2).splitlines()}
                readers = sorted(listed & set(READERS))
                if readers:
                    self.assertIn('scripts/owner_tap_paths.py', listed,
                                  f'{workflow.name} checks out {", ".join(readers)} without scripts/owner_tap_paths.py')


if __name__ == '__main__':
    unittest.main()
