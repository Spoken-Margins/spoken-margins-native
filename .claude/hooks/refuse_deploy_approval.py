#!/usr/bin/env python3
"""PreToolUse hook: no agent approves a gated deploy (#5403).

Claude sessions reach GitHub as the owner's login, so GitHub cannot tell an agent's Approve from his. The
smserver-deploy environment allows self-review (so he can approve a run his own merge started), which means only
this rule stops a session approving its own server deploy. This refuses any Bash command that names the
pending-deployments endpoint (the approve and reject call) or an `--approve` flag. Reads of waiting runs go through
scripts/deploy_wait_alert.py, whose command line names neither. It does not stop someone using his login by other
means.
"""
import json
import re
import sys

BLOCKED = re.compile(r'pending_deployments|--approve\b')


def main():
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    command = str(((event or {}).get('tool_input') or {}).get('command') or '')
    if BLOCKED.search(command):
        print('Refused: no agent approves or rejects a deploy (#5403). The owner taps Approve on the run himself; '
              'post a Step for Cole with the run link instead.', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
