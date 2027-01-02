"""The deploy tool's lock and size cap: either could be removed with every other test green (#7267).
Run: python3 -m unittest ops/server-deploy/test_sm_deploy_guards.py
"""
import fcntl
import io
import os
import tempfile
import unittest
from unittest import mock

from test_sm_deploy import SHA, d


def lock_is_free(path):
    """Whether another deploy could take the lock now. A second open of the file conflicts like another process."""
    fd = os.open(path, os.O_RDWR)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except BlockingIOError:
        return False
    finally:
        os.close(fd)


class OneDeployAtATime(unittest.TestCase):
    def test_the_lock_is_held_while_a_deploy_runs_and_freed_after(self):
        seen = []
        with tempfile.TemporaryDirectory() as folder:
            lock = os.path.join(folder, 'sm-deploy.lock')

            class Probe:
                def deploy(self, target, sha, dry_run=False):
                    seen.append(lock_is_free(lock))

            with mock.patch.object(d, 'LOCK', lock), mock.patch.object(d, 'Deployer', Probe), \
                    mock.patch.object(d, 'log', lambda message: None):
                self.assertEqual(d.main(['--key', 'tools', 'dial', SHA]), 0)
            self.assertEqual(seen, [False], 'a second deploy could have started while the first was running')
            self.assertTrue(lock_is_free(lock))


class DownloadsAreCapped(unittest.TestCase):
    def fetch(self, size, **kwargs):
        with mock.patch.object(d.urllib.request, 'urlopen', lambda request, timeout: io.BytesIO(b'x' * size)):
            return d.http_get('https://example.invalid/file', **kwargs)

    def test_a_download_over_the_cap_is_refused_and_one_at_the_cap_is_not(self):
        self.assertEqual(len(self.fetch(d.MAX_FILE)), d.MAX_FILE)
        with self.assertRaises(d.Refused):
            self.fetch(d.MAX_FILE + 1)
        self.assertEqual(len(self.fetch(10, limit=10)), 10)
        with self.assertRaises(d.Refused):
            self.fetch(11, limit=10)


if __name__ == '__main__':
    unittest.main()
