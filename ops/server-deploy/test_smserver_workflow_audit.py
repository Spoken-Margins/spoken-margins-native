"""The two lines that make an smserver deploy depend on the server's tests, and the step that reads the live
server afterwards, had no guard (test-honesty audit, 2027-01-02): deleting `go test ./...`, dropping `test` from
the deploy job's `needs`, or deleting the public health check left every test green.

These read the workflow's text, like SmserverWorkflowDriftTests beside them: nothing on a laptop can run the
workflow, so the text is the only thing a host test can hold. They are a tripwire for an edit, not proof the gate works.

Run: python3 -m unittest discover -s ops/server-deploy -t ops/server-deploy
"""
import re
import unittest
from pathlib import Path

REPO = Path(__file__).parent.parent.parent


class SmserverDeployGateTests(unittest.TestCase):
    def setUp(self):
        text = (REPO / '.github/workflows/smserver-deploy.yml').read_text()
        parts = re.split(r'^  (\w+):$', text.split('\njobs:\n', 1)[1], flags=re.M)
        self.jobs = {parts[i]: parts[i + 1] for i in range(1, len(parts), 2)}

    def commands(self, job):
        """The job's text without comment lines, so a commented-out command does not count."""
        return '\n'.join(line for line in self.jobs[job].splitlines() if not line.lstrip().startswith('#'))

    def test_the_test_job_vets_and_tests_the_commit_it_deploys(self):
        test = self.commands('test')
        self.assertRegex(test, r'(?m)^\s+go vet \./\.\.\.$')
        self.assertRegex(test, r'(?m)^\s+go test \./\.\.\.$')
        self.assertIn('ref: ${{ steps.plan.outputs.sha }}', test)  # the deployed commit, not the branch head
        self.assertNotIn('continue-on-error', test)
        self.assertNotRegex(test, r'go (vet|test)[^\n]*\|\|')

    def test_preview_and_deploy_wait_for_the_tests(self):
        self.assertRegex(self.commands('preview'), r'(?m)^    needs: test$')
        needs = re.search(r'(?m)^    needs: \[([^\]]*)\]$', self.commands('deploy'))
        self.assertIsNotNone(needs, 'the deploy job names no needs list')
        self.assertEqual(sorted(n.strip() for n in needs.group(1).split(',')), ['preview', 'test'])
        for job in ('preview', 'deploy'):
            self.assertNotIn('always()', self.commands(job).split('steps:')[0], job)
            self.assertNotIn('continue-on-error', self.commands(job), job)

    def test_a_failed_deploy_on_the_box_fails_the_job(self):
        deploy = self.commands('deploy')
        self.assertIn('set -o pipefail', deploy)
        self.assertRegex(deploy, r'box "smserver \$SHA" \|\| failed ')
        self.assertRegex(deploy, r'box "switch:\$SWITCH \$SHA" \|\| failed ')

    def test_after_a_deploy_both_public_addresses_must_report_the_commit(self):
        deploy = self.commands('deploy')
        check = deploy.split('- name: Check both public health URLs', 1)
        self.assertEqual(len(check), 2, 'the deploy job no longer reads the public health URLs')
        for url in ('https://spokenmargins.com/api/v1/health', 'https://spokenmargins.proximitytoprogress.com/api/v1/health'):
            self.assertIn(url, check[1])
        self.assertIn('exit ${rc:-0}', check[1])
        self.assertRegex(check[1], r'else echo "::error::[^\n]*; rc=1; fi')
