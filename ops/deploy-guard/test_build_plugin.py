"""The deploy-guard plugin zip refuses the approval call from wherever it is unpacked (#7103)."""
import json
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

import build_plugin


class DeployGuardPluginTests(unittest.TestCase):
    def test_the_zipped_hook_refuses_the_blocked_words_and_allows_the_rest(self):
        with tempfile.TemporaryDirectory(prefix='plugin root ') as folder:
            root = Path(folder) / 'unpacked'
            zipped = Path(folder) / 'guard.zip'
            build_plugin.build(zipped)
            with zipfile.ZipFile(zipped) as archive:
                archive.extractall(root)
            json.loads((root / '.claude-plugin/plugin.json').read_text())
            entry = json.loads((root / 'hooks/hooks.json').read_text())['hooks']['PreToolUse'][0]
            self.assertEqual(entry['matcher'], 'Bash')
            # Harmless words only: nothing here is run as a command.
            for command, expected in (('echo pending_deployments', 2), ('echo --approve', 2),
                                      ('python3 scripts/deploy_wait_alert.py --dry-run', 0),
                                      ('gh workflow run smserver-deploy.yml -f dry_run=true', 0)):
                result = subprocess.run(entry['hooks'][0]['command'], shell=True, capture_output=True, text=True,
                                        env={**os.environ, 'CLAUDE_PLUGIN_ROOT': str(root)}, cwd=folder,
                                        input=json.dumps({'tool_name': 'Bash', 'tool_input': {'command': command}}))
                self.assertEqual(result.returncode, expected, (command, result.stderr))


if __name__ == '__main__':
    unittest.main()
