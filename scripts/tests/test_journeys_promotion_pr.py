"""A script that passed twice gets its own PR, with no person running anything (#7267)."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
import journeys_promotion_pr as promotion
import open_cloud_prs

J1, J2, J3 = 'AppUITests/J1Tests', 'AppUITests/J2Tests', 'AppUITests/J3Tests'
LISTING = {'version': 1, 'gating': [{'test': J3, 'journey': 'J3'}],
           'probation': [{'test': J1, 'journey': 'J1', 'batch': 'a'}, {'test': J2, 'journey': 'J2'}]}


def report(sha='BASE', **results):
    said = ', '.join(f'{name} {status}' for name, status in results.items())
    return f'Lane report scripted-journeys-{sha}\n  scripted journeys (only those on gating are verdict input): {said}\n'


TWO_PASSES = [report(J1Tests='passed', J2Tests='passed', J3Tests='failed'),
              report(J1Tests='passed', J2Tests='failed', J3Tests='failed')]


class Promotion(unittest.TestCase):
    def repo(self, folder):
        root, origin = Path(folder) / 'work', Path(folder) / 'origin.git'
        (root / 'TestPlans').mkdir(parents=True)
        (root / promotion.LISTING).write_text(json.dumps(LISTING, indent=2) + '\n')
        subprocess.run(['git', 'init', '-q', '--bare', str(origin)], check=True)
        for command in (['init', '-q', '-b', 'main'], ['config', 'user.name', 'a'], ['config', 'user.email', 'a@b'],
                        ['config', 'commit.gpgsign', 'false'], ['add', '.'], ['commit', '-qm', 'base'],
                        ['remote', 'add', 'origin', str(origin)], ['push', '-q', 'origin', 'main']):
            subprocess.run(['git', '-C', str(root), *command], check=True)
        return root, origin

    def run_promote(self, bodies, open_pulls='[]'):
        api = []

        def sh(command, cwd):
            if command[0] == 'gh':
                api.append(command)
                return open_pulls if '/pulls?' in command[2] else ''
            return promotion.run(command, cwd)

        with tempfile.TemporaryDirectory() as folder:
            root, origin = self.repo(folder)
            head = subprocess.run(['git', '-C', str(root), 'rev-parse', '--short=7', 'HEAD'], capture_output=True,
                                  text=True).stdout.strip()
            bodies = [body.replace('BASE', head) for body in bodies]
            asked = promotion.promote(root, bodies, sh, repo='o/r', say=lambda line: None)
            log = subprocess.run(['git', '-C', str(origin), 'log', '--format=%H%x1f%B%x00', f'main..{promotion.BRANCH}'],
                                 capture_output=True, text=True).stdout
            commits = [entry.strip().split('\x1f', 1) for entry in log.split('\0') if entry.strip()]
            listing = subprocess.run(['git', '-C', str(origin), 'show', f'{promotion.BRANCH}:{promotion.LISTING}'],
                                     capture_output=True, text=True).stdout
        return asked, api, commits, listing

    def test_two_passes_ask_for_a_pr_that_moves_only_the_promotions(self):
        asked, api, commits, listing = self.run_promote(TWO_PASSES)
        self.assertTrue(asked)
        listing = json.loads(listing)
        self.assertEqual([e['test'] for e in listing['gating']], [J3, J1])  # J3 red twice stays: no demotion here
        self.assertEqual([e['test'] for e in listing['probation']], [J2])
        self.assertNotIn('batch', listing['gating'][1])
        self.assertIn('inputs[branch]=claude/journey-promotion', api[-1])
        # open-cloud-prs reads the newest commit as a request, with the label that arms it.
        request = open_cloud_prs.parse_request(commits[0][1])
        self.assertIn('J1Tests', request.body)
        self.assertEqual(list(request.labels), ['automerge'])
        for _, text in commits:
            self.assertIn('Signed-off-by: github-actions[bot]', text)

    def test_a_pass_from_when_it_was_not_on_probation_never_promotes_it_back(self):
        # J1 was demoted by hand: the older pass is from a commit that had it elsewhere (or unreadable here).
        bodies = [report(sha='1234567', J1Tests='passed'), report(J1Tests='passed')]
        self.assertFalse(self.run_promote(bodies)[0])

    def test_nothing_due_or_one_already_open_pushes_nothing(self):
        for bodies, pulls in ((TWO_PASSES[:1], '[]'), (TWO_PASSES, '[{"number": 1}]')):
            asked, api, commits, _ = self.run_promote(bodies, pulls)
            self.assertFalse(asked)
            self.assertEqual(commits, [])
            self.assertFalse([c for c in api if 'dispatches' in ' '.join(c)])


if __name__ == '__main__':
    unittest.main()
