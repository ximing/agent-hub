#!/usr/bin/env python3
"""Persistent self-signed code identity. Private material only comes from secrets."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CERTIFICATE = Path(__file__).with_name('certificate.cer')
IDENTIFIERS = {'app': 'com.ximing.agenthub', 'cli': 'com.ximing.agenthub.cli'}


def run(command, **kwargs):
    # In particular, never print security import/keychain password arguments.
    result = subprocess.run(list(map(str, command)), capture_output=True, text=True, **kwargs)
    if result.returncode:
        detail = ': ' + (result.stdout + result.stderr).strip() if Path(command[0]).name in ('codesign', 'swiftc', 'Probe', 'probe-cli') else ''
        raise ValueError(f'{Path(command[0]).name} {command[1]} failed (exit {result.returncode})' + detail)
    return result.stdout.strip()


def fingerprint():
    return hashlib.sha1(CERTIFICATE.read_bytes()).hexdigest().upper()


def requirement(kind):
    return f'identifier "{IDENTIFIERS[kind]}" and certificate leaf = H"{fingerprint()}"'


def setup(directory):
    # Missing credentials must fail closed rather than release an unsigned update.
    encoded = os.environ.get('AGENT_HUB_SIGNING_P12_BASE64', '')
    password = os.environ.get('AGENT_HUB_SIGNING_P12_PASSWORD', '')
    if not encoded or not password:
        raise ValueError('Both AGENT_HUB_SIGNING_P12_BASE64 and AGENT_HUB_SIGNING_P12_PASSWORD are required')
    payload = base64.b64decode(encoded, validate=True)
    directory = Path(directory).resolve()
    directory.mkdir(parents=True, mode=0o700, exist_ok=False)
    original = shlex.split(run(['security', 'list-keychains', '-d', 'user']))
    keychain = directory / 'signing.keychain-db'
    state = {'keychain': str(keychain), 'original_search_list': original}
    (directory / 'state.json').write_text(json.dumps(state))
    p12 = directory / 'identity.p12'
    p12.write_bytes(payload)
    p12.chmod(0o600)
    keychain_password = secrets.token_urlsafe(40)
    try:
        run(['security', 'create-keychain', '-p', keychain_password, keychain])
        run(['security', 'set-keychain-settings', '-lut', '21600', keychain])
        run(['security', 'unlock-keychain', '-p', keychain_password, keychain])
        run(['security', 'import', p12, '-k', keychain, '-P', password, '-T', '/usr/bin/codesign'])
        run(['security', 'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s',
             '-k', keychain_password, keychain])
        run(['security', 'list-keychains', '-d', 'user', '-s', *original, keychain])
        # Self-signed identities are not Apple-trusted; do not filter with -v.
        identities = run(['security', 'find-identity', '-p', 'codesigning', keychain])
        if fingerprint() not in identities:
            raise ValueError('Imported identity does not match the repository certificate pin')
    except Exception:
        cleanup(directory)
        raise
    finally:
        p12.unlink(missing_ok=True)
    print('Persistent signing identity imported; original keychain search list retained.')


def cleanup(directory):
    directory = Path(directory).resolve()
    state_file = directory / 'state.json'
    if not state_file.exists():
        return
    state = json.loads(state_file.read_text())
    keychain = Path(state['keychain'])
    if keychain != directory / 'signing.keychain-db':
        raise ValueError('Invalid signing keychain state')
    run(['security', 'list-keychains', '-d', 'user', '-s', *state['original_search_list']])
    if keychain.exists():
        run(['security', 'delete-keychain', keychain])
    (directory / 'identity.p12').unlink(missing_ok=True)
    state_file.unlink()


def verify(path, kind):
    path = Path(path).resolve()
    if kind == 'app':
        info = plistlib.loads((path / 'Contents/Info.plist').read_bytes())
        if info.get('CFBundleIdentifier') != IDENTIFIERS[kind]:
            raise ValueError('App bundle identifier changed')
    run(['codesign', '--verify', '--strict', '--all-architectures', '-R', '=' + requirement(kind), path])
    with tempfile.TemporaryDirectory(prefix='agenthub-certificate-') as temporary:
        prefix = Path(temporary) / 'signer-'
        run(['codesign', '-d', '--extract-certificates=' + str(prefix), path])
        if Path(str(prefix) + '0').read_bytes() != CERTIFICATE.read_bytes():
            raise ValueError('Signed leaf certificate does not match the repository pin')
    display = subprocess.run(['codesign', '-d', '-r-', path], capture_output=True, text=True, check=True)
    dr = display.stdout + display.stderr
    lines = [line.split('designated => ', 1)[1] for line in dr.splitlines() if 'designated => ' in line]
    if len(lines) != 1 or 'cdhash' in lines[0] or fingerprint().lower() not in lines[0].lower():
        raise ValueError('Code identity must be pinned to the persistent certificate, not a build hash')
    return {'identifier': IDENTIFIERS[kind], 'certificate_sha256': hashlib.sha256(CERTIFICATE.read_bytes()).hexdigest(),
            'designated_requirement': lines[0], 'signature_verified': True,
            'developer_id': False, 'notarized': False}


def sign(path, kind, directory):
    keychain = Path(directory).resolve() / 'signing.keychain-db'
    if not keychain.is_file():
        raise ValueError('Run signing setup first')
    # Sign only our completed build output, never use --deep signing.
    run(['codesign', '--force', '--sign', fingerprint(), '--keychain', keychain,
         '--identifier', IDENTIFIERS[kind], '--requirements', '=designated => ' + requirement(kind),
         '--options', 'runtime', '--timestamp=none', Path(path).resolve()])
    return verify(path, kind)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['setup', 'cleanup', 'sign', 'verify'])
    parser.add_argument('--directory', type=Path)
    parser.add_argument('--path', type=Path)
    parser.add_argument('--kind', choices=IDENTIFIERS)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    try:
        if args.command in ('setup', 'cleanup', 'sign') and args.directory is None:
            parser.error('--directory is required')
        if args.command in ('sign', 'verify') and (args.path is None or args.kind is None):
            parser.error('--path and --kind are required')
        if args.command == 'setup':
            setup(args.directory)
        elif args.command == 'cleanup':
            cleanup(args.directory)
        else:
            result = sign(args.path, args.kind, args.directory) if args.command == 'sign' else verify(args.path, args.kind)
            if args.report:
                args.report.write_text(json.dumps(result, indent=2) + '\n')
            print(json.dumps(result, indent=2))
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f'Signing failed: {error}\n')


if __name__ == '__main__':
    main()
