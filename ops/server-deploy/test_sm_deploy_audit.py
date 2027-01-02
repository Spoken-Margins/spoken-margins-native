"""Gaps a mutation pass found in test_sm_deploy.py (test-honesty audit, 2027-01-02). Each test fails on one
behaviour-breaking edit of sm_deploy.py that the 66 existing tests let through.

Run: python3 -m unittest discover -s ops/server-deploy -t ops/server-deploy
"""
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE))
import sm_deploy as d  # noqa: E402
import test_sm_deploy as base  # noqa: E402  (as a module, so its own test classes are not collected twice)

SHA, FakeGitHub = base.SHA, base.FakeGitHub


def own_tests_only(cls):
    """Keeps the parent's fixtures and drops the tests it inherits, so they run once, in test_sm_deploy.py."""
    for name in dir(cls):
        if name.startswith('test_') and name not in cls.__dict__:
            setattr(cls, name, None)
    return cls


@own_tests_only
class FailedSwitchTests(base.Base):
    """`smserver switch` exiting non-zero must fail the deploy, never log "switched": the owner turns replies
    off from his phone and reads this line to know it happened."""

    def test_a_switch_command_that_fails_is_a_failed_deploy(self):
        def run(cmd, **_):
            return subprocess.CompletedProcess(cmd, 1, stdout='', stderr='config.json: permission denied')
        dep = d.Deployer(get=FakeGitHub({}), run=run, root=self.root)
        with self.assertRaises(RuntimeError) as caught:
            dep.deploy('switch:replies:off', SHA)
        self.assertIn('permission denied', str(caught.exception))
        self.assertNotIn('switched replies off', self.logs)


@own_tests_only
class UnstampedHealthTests(base.SmserverTests):
    """A health answer with no commit (a binary built without the stamp) says nothing about which commit runs."""

    def test_a_health_answer_without_a_commit_is_not_the_target(self):
        for doc in ({'status': 'ok'}, {'status': 'ok', 'commit': ''}, {'status': 'ok', 'commit': SHA[:6]}):
            self.assertFalse(d.Deployer.runs(doc, SHA), doc)
        self.assertTrue(d.Deployer.runs({'status': 'ok', 'commit': SHA[:7]}, SHA))

    def test_an_unstamped_running_server_is_still_replaced(self):
        unit = d.render(self.UNIT, d.TARGETS['smserver']['render'])
        self.install_running(b'old binary', unit, self.CONF)  # units already match: only the binary differs
        self.health = [{'status': 'ok', 'commit': ''}]
        self.after_restart = [{'status': 'ok', 'commit': SHA[:7]}]
        self.deployer().deploy('smserver', SHA)
        self.assertNotIn(f'already running {SHA[:7]}, nothing to do', self.logs)
        self.assertEqual(self.path('/usr/local/bin/smserver').read_bytes(), b'new binary')


@own_tests_only
class UnitOnlyChangeTests(base.SmserverTests):
    """The right commit is already running but the unit on disk differs (a flag edited by hand, or a deploy that
    stopped half way): the deploy must still install the commit's unit, not say "nothing to do"."""

    def test_the_same_commit_with_a_different_unit_is_deployed(self):
        self.health = [{'status': 'ok', 'commit': SHA[:9]}]  # setUp left a unit with another -maps-cap-usd
        self.after_restart = [{'status': 'ok', 'commit': SHA[:9]}]
        self.deployer().deploy('smserver', SHA)
        self.assertNotIn(f'already running {SHA[:7]}, nothing to do', self.logs)
        self.assertEqual(self.path('/etc/systemd/system/smserver.service').read_text(),
                         d.render(self.UNIT, d.TARGETS['smserver']['render']))


@own_tests_only
class InactiveServiceTests(base.SmserverTests):
    """systemd says smserver is not active (crash-looping) while something still answers health on the port: the
    wait must not call that healthy."""

    def test_health_does_not_count_while_the_service_is_not_active(self):
        self.active = False
        self.health = [{'status': 'ok', 'commit': SHA[:7]}]
        self.assertFalse(self.deployer().wait_healthy(SHA))
