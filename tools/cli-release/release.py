#!/usr/bin/env python3
"""Build, verify and package versioned macOS CLI assets (no publishing locally)."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import sys
import json

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/code-signing"))
import signing

ROOT = Path(__file__).resolve().parents[2]
VERSION_FILE = ROOT / 'swift/AgentHubCLI/Sources/AgentHubCLICore/Version.swift'
VERSION_PATTERN = r'(?:0|[1-9][0-9]{0,5})\.(?:0|[1-9][0-9]{0,5})\.(?:0|[1-9][0-9]{0,5})'
ARCHITECTURES = ('arm64', 'x86_64')


def version():
    match = re.search(r'public static let current = "(' + VERSION_PATTERN + r')"', VERSION_FILE.read_text())
    if not match:
        raise ValueError('Version.swift must declare a stable X.Y.Z CLI version')
    return match[1]


def validate_tag(tag, current):
    if tag != f'cli-v{current}':
        raise ValueError(f'Tag {tag!r} does not match CLI version cli-v{current}')


def output(*command, **kwargs):
    return subprocess.check_output(command, text=True, **kwargs).strip()


def package_binary(binary, destination, current, arch):
    destination.mkdir(parents=True, exist_ok=True)
    archive = destination / f'agent-hub-{current}-macos-{arch}.tar.gz'
    with tarfile.open(archive, 'w:gz', format=tarfile.USTAR_FORMAT) as bundle:
        info = bundle.gettarinfo(str(binary), arcname='agent-hub')
        info.uid = info.gid = 0
        info.uname = info.gname = ''
        info.mode = 0o755
        info.mtime = 0
        with binary.open('rb') as source:
            bundle.addfile(info, source)
    return archive


def build(destination, current, arch):
    if output('uname', '-s') != 'Darwin' or output('uname', '-m') != arch:
        raise ValueError('Build and smoke-test each architecture on its native macOS runner')
    package = str(ROOT / 'swift/AgentHubCLI')
    env = dict(os.environ, MACOSX_DEPLOYMENT_TARGET='14.0')
    subprocess.run(['swift', 'build', '--package-path', package, '-c', 'release',
                    '--arch', arch, '--product', 'agent-hub', '--disable-automatic-resolution'], check=True, env=env)
    path = output('swift', 'build', '--package-path', package, '-c', 'release', '--arch', arch,
                  '--show-bin-path', env=env)
    binary = Path(path) / 'agent-hub'
    if output('lipo', '-archs', str(binary)) != arch:
        raise ValueError('Binary architecture does not match release asset')
    if output(str(binary), '--version') != f'agent-hub {current}':
        raise ValueError('Binary version does not match release version')
    subprocess.run([str(binary), '--help'], check=True, stdout=subprocess.DEVNULL)
    # Swift runtime libraries are supplied by supported macOS versions. Reject
    # dependencies on Homebrew, a build checkout or a local developer toolchain.
    for row in output('otool', '-L', str(binary)).splitlines()[1:]:
        library = row.strip().split(' (', 1)[0]
        if not library.startswith(('/usr/lib/', '/System/Library/', '@rpath/libswift')):
            raise ValueError(f'Non-system runtime dependency: {library}')
    signing_directory = os.environ.get('AGENT_HUB_SIGNING_DIRECTORY')
    if not signing_directory:
        raise ValueError('AGENT_HUB_SIGNING_DIRECTORY is required; unsigned releases are disabled')
    report = signing.sign(binary, 'cli', signing_directory)
    if output(str(binary), '--version') != f'agent-hub {current}':
        raise ValueError('Signed CLI failed its launch smoke test')
    destination.mkdir(parents=True, exist_ok=True)
    (destination / f'signing-{arch}.json').write_text(json.dumps(report, indent=2) + '\n')
    print(package_binary(binary, destination, current, arch))


def manifest(destination, current):
    expected = {f'agent-hub-{current}-macos-{arch}.tar.gz' for arch in ARCHITECTURES}
    actual = {path.name for path in destination.glob('*.tar.gz')}
    if actual != expected:
        raise ValueError(f'Release needs exactly both architecture archives: {sorted(expected)}')
    for name in expected:
        with tarfile.open(destination / name, 'r:gz') as bundle:
            entries = bundle.getmembers()
            if len(entries) != 1 or entries[0].name != 'agent-hub' or not entries[0].isfile():
                raise ValueError(f'Invalid archive layout: {name}')
    shutil.copyfile(ROOT / 'skills/agent-hub/scripts/install-cli.sh', destination / 'install-cli.sh')
    (destination / 'cli-version.txt').write_text(current + '\n')
    assets = expected | {'install-cli.sh', 'cli-version.txt'}
    checksums = [f'{hashlib.sha256((destination / name).read_bytes()).hexdigest()}  {name}\n'
                 for name in sorted(assets)]
    (destination / 'SHA256SUMS').write_text(''.join(checksums))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('version', 'build', 'manifest'))
    parser.add_argument('--tag', help='Require the tag to match the source version')
    parser.add_argument('--arch', choices=ARCHITECTURES)
    parser.add_argument('--output', type=Path, default=ROOT / 'dist/cli-release')
    args = parser.parse_args()
    current = version()
    if args.tag:
        validate_tag(args.tag, current)
    if args.command == 'version':
        print(current)
    elif args.command == 'build':
        if not args.arch:
            parser.error('build requires --arch')
        build(args.output, current, args.arch)
    else:
        manifest(args.output, current)


if __name__ == '__main__':
    main()
