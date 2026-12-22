"""#6481: every `pull_request_target` workflow must be one the repository's Actions event policy allows.

Since 2026-12-02 GitHub blocks `pull_request_target` by default in public repositories that set no Actions event
policy of their own ("By default, GitHub blocks the `pull_request_target` event in public repositories",
docs.github.com/en/actions/how-tos/administer/control-workflow-execution). A blocked run ends `startup_failure` with
no jobs and no log, so nothing says why. From 2026-12-02 22:51Z every run of the four workflows below ended that way
for 16 days, and unlabelling an armed PR stopped taking it out of the merge queue.

The fix is an Actions policy (Settings > Actions > Policies, Restrict events) that allows `pull_request_target`,
scoped to exactly these workflow files. A new `pull_request_target` workflow is blocked until it is added to that
policy, so this test fails until the list below, and the policy, name it. Each listed workflow runs main's own copy,
checks out only main, and reads the PR as data without running its code. That is the condition for allowing it,
so check it before adding one.
"""
from pathlib import Path
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / '.github' / 'workflows'

# Keep in step with the repository's Actions event policy scope.
ALLOWED = {
    'merge-queue-dequeued.yml',
    'merge-queue-label-bridge.yml',
    'signoff-check.yml',
    'testflight-request.yml',
}


def triggers(path):
    data = yaml.safe_load(path.read_text())
    # PyYAML reads the bare key `on` as True.
    on = data.get(True, data.get('on')) if isinstance(data, dict) else None
    if isinstance(on, str):
        return {on}
    return set(on or ())


def pull_request_target_workflows():
    return {
        path.name
        for path in sorted(WORKFLOWS.glob('*.y*ml'))
        if 'pull_request_target' in triggers(path)
    }


class PullRequestTargetPolicyTests(unittest.TestCase):
    def test_every_pull_request_target_workflow_is_in_the_policy_list(self):
        unlisted = pull_request_target_workflows() - ALLOWED
        self.assertFalse(
            unlisted,
            f'{sorted(unlisted)} use pull_request_target, which GitHub blocks in this public repository unless the '
            'Actions event policy allows it (#6481). Add each to that policy and to ALLOWED here, or use another '
            'trigger.',
        )

    def test_the_policy_list_names_only_workflows_that_still_use_it(self):
        stale = ALLOWED - pull_request_target_workflows()
        self.assertFalse(stale, f'{sorted(stale)} no longer use pull_request_target: take them out of ALLOWED and '
                                'out of the Actions event policy, so the policy allows no more than it needs.')

    def test_a_bare_on_key_and_a_list_are_both_read(self):
        for text in ('on:\n  pull_request_target:\n    types: [labeled]\n', 'on: [push, pull_request_target]\n',
                     'on: pull_request_target\n'):
            with self.subTest(text=text):
                with tempfile.TemporaryDirectory() as folder:
                    path = Path(folder) / 'w.yml'
                    path.write_text(text)
                    self.assertIn('pull_request_target', triggers(path))


if __name__ == '__main__':
    unittest.main()
