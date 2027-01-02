"""Web browser tests that pass on retry are tallied on #2176 (#7264). The names are read from a real report shape by
the workflow's own script, run with node."""
import json
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
import flake_tally  # noqa: E402
import web_retry_tally  # noqa: E402

WORKFLOW = (ROOT / '.github/workflows/hosted-web.yml').read_text()
NAME = 'reply-box.spec.ts › a box that answers 503 full [phone]'


def report(status):
    return {'stats': {'flaky': 1}, 'suites': [{'title': 'reply-box.spec.ts', 'suites': [], 'specs': [
        {'file': 'reply-box.spec.ts', 'title': 'a box that answers 503 full', 'tests': [{'status': status, 'projectName': 'phone'}]}]}]}


def list_retries(status, folder):
    """The workflow's "List tests that passed on retry" script over a report with one test of `status`."""
    script = textwrap.dedent(re.search(r"<<'JS'\n(.*?)\n +JS\n", WORKFLOW, re.S).group(1))
    (folder / 'artifacts').mkdir()
    (folder / 'results.json').write_text(json.dumps(report(status)))
    subprocess.run(['node', '--input-type=module', '-', 'results.json'], input=script, cwd=folder, text=True, check=True,
                   capture_output=True, env={'PATH': '/usr/local/bin:/usr/bin:/bin:' + str(Path(NODE).parent),
                                            'GITHUB_STEP_SUMMARY': str(folder / 'summary.md')})


NODE = __import__('shutil').which('node') or '/usr/bin/node'


class Ops:
    def __init__(self):
        self.posted, self.opened = [], []

    def post(self, body):
        self.posted.append({'body': body, 'user': {'login': 'github-actions[bot]'}})

    def comments(self):
        return list(self.posted)

    def open_issues(self):
        return [{'body': body, 'user': {'login': 'github-actions[bot]'}} for _, body in self.opened]

    def closed_issues(self, since):
        return []

    def open_issue(self, title, body):
        self.opened.append((title, body))
        return 'url'


class WebRetryTally(unittest.TestCase):
    def tally(self, status, ops, run_id):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            list_retries(status, tmp)
            self.assertEqual(web_retry_tally.main([str(tmp / 'artifacts')], {'HEAD_SHA': 'a' * 40, 'RUN_ID': run_id}, ops), 0)

    def test_a_retry_pass_in_the_report_becomes_a_tally_line(self):
        ops = Ops()
        self.tally('flaky', ops, '7')
        [comment] = ops.posted
        self.assertEqual(flake_tally.parse_line(comment['body'])[:2], (NAME, '7'))

    def test_a_clean_pass_tallies_nothing(self):
        ops = Ops()
        self.tally('expected', ops, '7')
        self.assertEqual(ops.posted, [])

    def test_the_third_files_one_issue_and_the_fourth_none(self):
        ops = Ops()
        for run_id in '1234':
            self.tally('flaky', ops, run_id)
        self.assertEqual([title for title, _ in ops.opened], ['Flaky: ' + NAME])

    def test_other_text_is_not_tallied_and_cannot_mention_anyone(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / 'a.txt').write_text('flake-tally: x\n@uncomposed\nx.spec.ts › <!-- flake-test: y --> @uncomposed [phone]\n')
            self.assertEqual(web_retry_tally.names(Path(tmp)), ['x.spec.ts › !-- flake-test: y -- uncomposed [phone]'])

    def test_a_title_with_double_spaces_is_counted_under_the_name_read_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / 'a.txt').write_text('x.spec.ts › two  spaces here [phone]\n')
            self.assertEqual(web_retry_tally.names(Path(tmp)), ['x.spec.ts › two spaces here [phone]'])

    def test_the_job_that_may_comment_runs_the_bases_script_and_gates_nothing(self):
        job = WORKFLOW.split('\n  web-retry-tally:\n')[1].split('\n  web:\n')[0]
        self.assertIn('ref: ${{ github.event.pull_request.base.sha || \'main\' }}', job)
        self.assertIn('head.repo.full_name == github.repository', job)
        self.assertIn('needs: [changes, web-shard]', WORKFLOW)


if __name__ == '__main__':
    unittest.main()
