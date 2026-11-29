#!/usr/bin/env python3
"""Publish only after both build jobs pass; never mutate a published version."""
import json
from pathlib import Path
import re
import subprocess
import sys

from release import VERSION_PATTERN, validate_tag, version


def main():
    tag, directory = sys.argv[1:]
    current = version()
    validate_tag(tag, current)
    releases = json.loads(subprocess.check_output(
        ['gh', 'release', 'list', '--limit', '1000', '--json', 'tagName,isDraft,isPrerelease'], text=True))
    existing = next((r for r in releases if r['tagName'] == tag), None)
    if existing and not existing['isDraft']:
        raise ValueError('This version is already published; bump Version.swift instead of replacing assets')
    stable = [tuple(map(int, r['tagName'][5:].split('.'))) for r in releases
              if not r['isDraft'] and not r['isPrerelease']
              and re.fullmatch('cli-v' + VERSION_PATTERN, r['tagName'])]
    latest = not stable or tuple(map(int, current.split('.'))) > max(stable)
    assets = [str(Path(directory) / name) for name in (
        f'agent-hub-{current}-macos-arm64.tar.gz', f'agent-hub-{current}-macos-x86_64.tar.gz',
        'cli-version.txt', 'install-cli.sh', 'SHA256SUMS')]
    if not all(Path(asset).is_file() for asset in assets):
        raise ValueError('Missing release assets')
    if not existing:
        subprocess.run(['gh', 'release', 'create', tag, '--verify-tag', '--draft',
                        '--title', f'Agent Hub CLI {current}', '--generate-notes'], check=True)
    subprocess.run(['gh', 'release', 'upload', tag, *assets, '--clobber'], check=True)
    subprocess.run(['gh', 'release', 'edit', tag, '--draft=false',
                    '--latest=' + str(latest).lower()], check=True)


if __name__ == '__main__':
    main()
