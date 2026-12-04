#!/usr/bin/env python3
"""Check, inside smserver-deploy's `deploy` job, that the owner's Approve really gates this run (#5403). Stdlib.

GitHub creates a missing environment on first use with no rules at all, so a job in `smserver-deploy` passing proves
nothing by itself (the same trap scripts/testflight_upload.py's gate closes). Before the server key is used, this
refuses unless:

1. the `smserver-deploy` environment requires the owner's review;
2. it admits the `main` branch alone;
3. this run has an approval from the owner for `smserver-deploy`.

Self-review stays allowed on purpose: the owner may approve a run his own merge started (Cole, 2026-11-29). Agents
act as his login, so no agent approves an smserver-deploy run (OWNER.md; a hook in .claude/settings.json refuses the
call), and this check cannot tell his tap from an agent's.

    python3 ops/server-deploy/smserver_gate.py --run-id ID      (GH_TOKEN and GITHUB_REPOSITORY from the environment)
"""
import argparse
import json
import os
import subprocess
import sys

ENVIRONMENT = 'smserver-deploy'
OWNER = 'uncomposed'


def problems(environment, policies, approvals, owner=OWNER):
    out = []
    rules = (environment or {}).get('protection_rules') or []
    logins = {(r.get('reviewer') or {}).get('login') for rule in rules if rule.get('type') == 'required_reviewers'
              for r in rule.get('reviewers') or []}
    if owner not in logins:
        out.append(f'the {ENVIRONMENT} environment does not require {owner}\'s review')
    branch = (environment or {}).get('deployment_branch_policy') or {}
    names = sorted((p.get('name'), p.get('type', 'branch')) for p in policies or [])
    if not branch.get('custom_branch_policies') or names != [('main', 'branch')]:
        out.append(f'the {ENVIRONMENT} environment does not admit main alone')
    if not any(a.get('state') == 'approved' and (a.get('user') or {}).get('login') == owner
               and any(e.get('name') == ENVIRONMENT for e in a.get('environments') or []) for a in approvals or []):
        out.append(f'this run has no approval from {owner} for {ENVIRONMENT}')
    return out


def gh(path):
    done = subprocess.run(['gh', 'api', path], capture_output=True, text=True, timeout=60)
    if done.returncode:
        raise SystemExit(f'::error::gh api {path} failed: {done.stderr.strip()[:200]}')
    return json.loads(done.stdout or 'null')


def main(argv=None, api=gh):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--run-id', required=True)
    opts = parser.parse_args(argv)
    repo = os.environ.get('GITHUB_REPOSITORY', 'Spoken-Margins/spoken-margins-native')
    found = problems(api(f'repos/{repo}/environments/{ENVIRONMENT}'),
                     (api(f'repos/{repo}/environments/{ENVIRONMENT}/deployment-branch-policies') or {}).get('branch_policies'),
                     api(f'repos/{repo}/actions/runs/{opts.run_id}/approvals'))
    for line in found:
        print(f'::error::{line}')
    if found:
        print('Nothing was deployed: the smserver-deploy gate must be the owner\'s Approve (#5403).')
        return 1
    print(f'{OWNER} approved this run in {ENVIRONMENT}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
