"""#7180: the hosted journeys record what else is busy on the Mac, so a slow spell names its process."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts' / 'ci-busy-processes.sh'

# macOS `top -l 2` prints two blocks; only the second has real CPU figures.
TOP = '''#!/bin/sh
printf 'Processes: 400 total\\nCPU usage: 0.0%% user\\n\\nPID CPU COMMAND\\n1 0.0 first-block\\n'
printf 'Processes: 400 total\\nCPU usage: 80.0%% user\\n\\nPID CPU COMMAND\\n77 240.0 mediaanalysisd\\n'
'''
PS = '''#!/bin/sh
echo "$@" >> "$PS_ARGS"
echo "  77     1 240.0 900000 12:00.00 /System/Library/mediaanalysisd"
'''


class BusyProcesses(unittest.TestCase):
    def sample(self, samples, top=TOP):
        with tempfile.TemporaryDirectory() as tmp:
            tools = Path(tmp, 'bin')
            tools.mkdir()
            for name, body in (('top', top), ('ps', PS)):
                Path(tools, name).write_text(body)
                Path(tools, name).chmod(0o755)
            out, args = Path(tmp, 'evidence', 'busy.txt'), Path(tmp, 'args')
            env = dict(os.environ, PATH=f"{tools}{os.pathsep}{os.environ['PATH']}", PS_ARGS=str(args),
                       SM_BUSY_EVERY='0')
            subprocess.run(['bash', str(SCRIPT), str(out), str(samples)], env=env, check=True, timeout=60)
            return out.read_text(), args.read_text()

    def test_each_sample_is_timed_and_names_the_process_by_its_path(self):
        text, _ = self.sample(2)
        self.assertEqual(len([line for line in text.splitlines() if line.startswith('=== 2')]), 2)
        self.assertEqual(text.count('/System/Library/mediaanalysisd'), 2)
        self.assertIn('CPU usage: 80.0% user', text)
        self.assertNotIn('first-block', text)

    def test_arguments_are_never_asked_for(self):
        _, args = self.sample(1)
        self.assertIn('comm=', args)
        for column in ('command=', 'args='):
            self.assertNotIn(column, args)

    def test_a_failing_top_still_leaves_the_process_list(self):
        text, _ = self.sample(1, top='#!/bin/sh\necho "top: no" >&2\nexit 1\n')
        self.assertIn('/System/Library/mediaanalysisd', text)

    def test_the_journeys_step_starts_it_first_and_the_file_is_uploaded(self):
        workflow = (ROOT / '.github' / 'workflows' / 'hosted-journeys.yml').read_text()
        step = workflow[workflow.index('- name: Scripted journeys'):workflow.index('- name: Keep the evidence')]
        start = step.index('artifacts/integration-run/busy-processes.txt >/dev/null 2>&1 &')
        self.assertLess(start, step.index('sm_integration_run.py --hosted --journeys'))
        self.assertIn('kill "$sampler"', step)
        self.assertIn('path: artifacts/integration-run/', workflow)


if __name__ == '__main__':
    unittest.main()
