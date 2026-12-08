#!/usr/bin/env python3
"""Two differently built, signed versions must read one file-keychain item without UI."""
import argparse
from contextlib import contextmanager, nullcontext
import secrets
import shlex
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import uuid

import signing


@contextmanager
def isolated_keychain(work):
    # A separate unlocked file keychain keeps this probe away from user secrets
    # and avoids depending on an interactive login-keychain unlock in CI.
    keychain = work / 'probe.keychain-db'
    original_search = shlex.split(signing.run(['security', 'list-keychains', '-d', 'user']))
    current = subprocess.run(['security', 'default-keychain', '-d', 'user'], capture_output=True, text=True)
    original_default = shlex.split(current.stdout) if current.returncode == 0 else []
    password = secrets.token_urlsafe(40)
    try:
        signing.run(['security', 'create-keychain', '-p', password, keychain])
        signing.run(['security', 'unlock-keychain', '-p', password, keychain])
        signing.run(['security', 'default-keychain', '-d', 'user', '-s', keychain])
        signing.run(['security', 'list-keychains', '-d', 'user', '-s', *original_search, keychain])
        yield
    finally:
        if original_default:
            signing.run(['security', 'default-keychain', '-d', 'user', '-s', original_default[0]])
        signing.run(['security', 'list-keychains', '-d', 'user', '-s', *original_search])
        if keychain.exists():
            signing.run(['security', 'delete-keychain', keychain])


def perform_upgrade_test(directory, output, isolated=False):
    results = []
    with tempfile.TemporaryDirectory(prefix='agenthub-upgrade-') as temporary, (isolated_keychain(Path(temporary)) if isolated else nullcontext()):
        work = Path(temporary)
        source = Path(__file__).with_name('KeychainUpgradeProbe.swift')
        for kind in ('app', 'cli'):
            target = work / ('Probe.app' if kind == 'app' else 'probe-cli')
            binary = target / 'Contents/MacOS/Probe' if kind == 'app' else target
            binary.parent.mkdir(parents=True, exist_ok=True)
            service = 'com.ximing.agenthub.signing-probe.' + str(uuid.uuid4())
            reports = []
            wrote = False
            try:
                for version in (1, 2):
                    if kind == 'app':
                        info = {'CFBundleIdentifier': signing.IDENTIFIERS[kind], 'CFBundleExecutable': 'Probe',
                                'CFBundlePackageType': 'APPL', 'CFBundleVersion': str(version)}
                        (target / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
                    changed_source = work / f'{kind}-{version}.swift'
                    changed_source.write_text(source.read_text() + f'\nprint("build-{version}")\n')
                    candidate = work / f'{kind}-{version}'
                    signing.run(['swiftc', '-swift-version', '6', '-framework', 'Security', changed_source, '-o', candidate])
                    # Replace the executable at the same install path as a real upgrade.
                    candidate.replace(binary)
                    binary.chmod(0o755)
                    report = signing.sign(target, kind, directory)
                    report['binary_sha256'] = __import__('hashlib').sha256(binary.read_bytes()).hexdigest()
                    reports.append(report)
                    action = 'write' if version == 1 else 'read'
                    result = signing.run([binary, service, action], timeout=20)
                    if version == 1:
                        wrote = True
                        signing.run([binary, service, 'read'], timeout=20)
                    print(f'{kind} v{version}: {result}')
                assert reports[0]['binary_sha256'] != reports[1]['binary_sha256']
                assert reports[0]['designated_requirement'] == reports[1]['designated_requirement']
                # A same-name app without our certificate must not inherit access.
                untrusted = work / ('Untrusted.app' if kind == 'app' else 'untrusted-cli')
                if kind == 'app':
                    shutil.copytree(target, untrusted)
                    untrusted_binary = untrusted / 'Contents/MacOS/Probe'
                else:
                    shutil.copy2(target, untrusted)
                    untrusted_binary = untrusted
                signing.run(['codesign', '--force', '--sign', '-', '--identifier', signing.IDENTIFIERS[kind], untrusted])
                rejected = subprocess.run([str(untrusted_binary), service, 'read'], capture_output=True, text=True, timeout=20)
                if rejected.returncode != 1 or 'keychain-read:' not in rejected.stdout:
                    raise ValueError('Different-identity keychain rejection was not verified')
                results.append({'kind': kind, 'different_binaries': True, 'stable_requirement': True,
                                'read_after_upgrade_without_ui': True, 'different_identity_rejected': True, 'versions': reports})
            finally:
                if wrote:
                    subprocess.run([str(binary), service, 'delete'], capture_output=True, timeout=20)
        output.write_text(json.dumps({'passed': True, 'keychain': 'isolated' if isolated else 'login', 'results': results}, indent=2) + '\n')
    return results


def upgrade_test(directory, output, isolated=False):
    try:
        if not isolated:
            default = signing.run(['security', 'default-keychain', '-d', 'user'])
            keychains = shlex.split(default)
            if len(keychains) != 1 or Path(keychains[0]).name != 'login.keychain-db':
                raise ValueError('Real login.keychain-db is required for release acceptance')
        return perform_upgrade_test(directory, output, isolated)
    except Exception as error:
        output.write_text(json.dumps({'passed': False, 'keychain': 'isolated' if isolated else 'login',
                                     'error': str(error)}, indent=2) + '\n')
        raise


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--isolated', action='store_true', help='Diagnostic only; does not prove login-keychain upgrade access')
    args = parser.parse_args()
    upgrade_test(args.directory, args.output, args.isolated)
