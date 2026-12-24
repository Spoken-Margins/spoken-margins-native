"""ops/server-deploy/wait-for-server.sh (#6960): a deploy waits for the server before it sends anything.

The script runs for real against real sockets on this machine.
"""
import os
import socket
import subprocess
import sys
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_workflow_files import parse  # noqa: E402

SCRIPT = ROOT / 'ops/server-deploy/wait-for-server.sh'
NEVER = '::error::The server was never reached (3 tries), so nothing on it changed.'


def run(host, port, tries=3, pause='0'):
    env = dict(os.environ, SM_REACH_PORT=str(port), SM_REACH_TRIES=str(tries), SM_REACH_PAUSE=pause,
               SM_REACH_TIMEOUT='2', SM_REACH_IP_URL='')
    return subprocess.run([str(SCRIPT), host], env=env, capture_output=True, text=True, timeout=60)


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


class Waiting(unittest.TestCase):
    def test_a_server_that_answers_passes_at_once(self):
        with socket.socket() as server:
            server.bind(('127.0.0.1', 0))
            server.listen()
            done = run('smci@127.0.0.1', server.getsockname()[1])
        self.assertEqual((done.returncode, done.stdout), (0, ''), done.stderr)

    def test_a_server_that_answers_on_a_later_try_passes(self):
        port = free_port()
        server = socket.socket()
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        env = dict(os.environ, SM_REACH_PORT=str(port), SM_REACH_TRIES='60', SM_REACH_PAUSE='0.5')
        proc = subprocess.Popen([str(SCRIPT), '127.0.0.1'], env=env, stdout=subprocess.PIPE, text=True)
        watchdog = threading.Timer(60, proc.kill)
        watchdog.start()
        try:
            first = proc.stdout.readline()  # start listening only after a try has failed
            server.bind(('127.0.0.1', port))
            server.listen()
            rest = proc.stdout.read()
            self.assertEqual(proc.wait(), 0, first + rest)
            self.assertIn('Try 1 of 60: the server did not answer', first)
            self.assertIn('The server answered on try ', rest)
        finally:
            watchdog.cancel()
            proc.stdout.close()
            server.close()

    def test_every_try_failing_ends_on_the_never_reached_line(self):
        done = run('smci@127.0.0.1', free_port())
        lines = done.stdout.splitlines()
        self.assertEqual(done.returncode, 1)
        self.assertEqual(len([line for line in lines if line.startswith('Try ')]), 3)
        self.assertEqual(lines[-1], NEVER)

    def test_a_bad_host_is_refused_without_being_run(self):
        for host in ('x;id', 'a b', '$(id)', 'smci@', ''):
            with self.subTest(host=host):
                done = run(host, 22)
                self.assertEqual(done.returncode, 2, done.stdout)
                self.assertIn('nothing on it changed', done.stdout)


class Workflows(unittest.TestCase):
    """Every job that connects to the server waits for it before the first ssh."""

    CONNECTS = ('ssh ', 'deploy-web.sh', 'deploy-spoken-margins-site.sh')

    def test_each_deploy_waits_before_it_connects(self):
        for name in ('deploy-web', 'deploy-site', 'smserver-deploy', 'server-deploy'):
            jobs = parse(ROOT / '.github/workflows' / f'{name}.yml')['jobs']
            waited = 0
            for job_name, job in jobs.items():
                script = '\n'.join(step.get('run') or '' for step in job['steps'])
                code = '\n'.join(line for line in script.splitlines() if not line.lstrip().startswith('#'))
                first = min((code.find(c) for c in self.CONNECTS if c in code), default=-1)
                if first < 0:
                    continue
                with self.subTest(workflow=name, job=job_name):
                    wait = code.find('wait-for-server.sh')
                    self.assertTrue(0 <= wait < first, 'no wait before the first connection')
                    waited += 1
            self.assertGreater(waited, 0, f'{name}: found no job that connects')


if __name__ == '__main__':
    unittest.main()
