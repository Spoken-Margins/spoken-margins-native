#!/usr/bin/env python3
"""Zip the deploy-guard plugin for upload to claude.ai (#7103).

A cloud thread in a project runs no hooks from a repository's .claude/settings.json, so the refusal in
.claude/hooks/refuse_deploy_approval.py reaches it only as a plugin on the owner's claude.ai account. The script is
copied from there at build time, so there is one copy to edit.
"""
import argparse
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOOK = HERE.parents[1] / '.claude/hooks/refuse_deploy_approval.py'
FILES = {
    '.claude-plugin/plugin.json': HERE / 'plugin/.claude-plugin/plugin.json',
    'hooks/hooks.json': HERE / 'plugin/hooks/hooks.json',
    'hooks/refuse_deploy_approval.py': HOOK,
}


def build(out):
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as archive:
        for name, source in FILES.items():
            archive.writestr(name, source.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('out', type=Path, help='the .zip to write')
    build(parser.parse_args().out)


if __name__ == '__main__':
    main()
