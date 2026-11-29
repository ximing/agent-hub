"""Real extraction/checksums/atomic installation against local release fixtures."""
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / 'skills/agent-hub/scripts/install-cli.sh'


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='agent hub installer ')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.stub = self.root / 'stubs'
        self.stub.mkdir()
        self.bin = self.root / 'bin'
        self.state = self.root / 'state'
        self.env = dict(os.environ, PATH=f'{self.stub}:/usr/bin:/bin:/usr/sbin:/sbin',
                        AGENT_HUB_CLI_BIN_DIR=str(self.bin), AGENT_HUB_CLI_STATE_DIR=str(self.state),
                        TEST_ROOT=str(self.root), TEST_ARCH='arm64')
        self.command('uname', 'if [ "$1" = -s ]; then echo "${TEST_OS:-Darwin}"; else echo "$TEST_ARCH"; fi')
        self.command('sw_vers', 'echo "${TEST_MACOS:-14.0}"')
        self.command('sysctl', 'echo "${TEST_TRANSLATED:-0}"')
        self.command('git', 'exit 99')
        self.command('swift', 'exit 99')
        curl = self.stub / 'curl'
        curl.write_text(f'#!{sys.executable}\n' + '''import os, pathlib, shutil, sys
root = pathlib.Path(os.environ['TEST_ROOT'])
url = next(arg for arg in sys.argv if arg.startswith('https://'))
with (root / 'requests').open('a') as log: log.write(url + '\\n')
if os.environ.get('TEST_NETWORK_FAIL') == '1': sys.exit(22)
relative = ('latest/' + url.split('/latest/download/')[1] if '/latest/download/' in url
            else url.split('/releases/download/')[1])
source = root / 'releases' / relative
if not source.is_file(): sys.exit(22)
shutil.copyfile(source, sys.argv[sys.argv.index('-o') + 1])
''')
        curl.chmod(0o755)
        self.release('0.1.0')

    def command(self, name, body):
        path = self.stub / name
        path.write_text('#!/bin/bash\nset -e\n' + body + '\n')
        path.chmod(0o755)

    def release(self, version, binary_version=None, member='agent-hub', symlink=False):
        directory = self.root / 'releases' / f'cli-v{version}'
        directory.mkdir(parents=True, exist_ok=True)
        hashes = []
        for arch in ('arm64', 'x86_64'):
            archive = directory / f'agent-hub-{version}-macos-{arch}.tar.gz'
            body = f'#!/bin/bash\nif [ "$1" = --version ]; then echo "agent-hub {binary_version or version}"; fi\n'.encode()
            with tarfile.open(archive, 'w:gz') as bundle:
                info = tarfile.TarInfo(member)
                info.mode = 0o755
                if symlink:
                    info.type = tarfile.SYMTYPE
                    info.linkname = '/bin/sh'
                    bundle.addfile(info)
                else:
                    info.size = len(body)
                    bundle.addfile(info, io.BytesIO(body))
            hashes.append(f'{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive.name}\n')
        (directory / 'SHA256SUMS').write_text(''.join(hashes))
        latest = self.root / 'releases/latest'
        latest.mkdir(exist_ok=True)
        (latest / 'cli-version.txt').write_text(version + '\n')
        return directory

    def run_script(self, *args, code=0, stdin=False):
        command = ['bash', '-s', '--', *args] if stdin else ['bash', str(SCRIPT), *args]
        result = subprocess.run(command, env=self.env, text=True, capture_output=True,
                                input=SCRIPT.read_text() if stdin else None)
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return result.stdout

    def test_install_current_update_and_offline_version(self):
        self.run_script('--check', code=10)
        self.assertFalse(self.bin.exists())
        self.run_script(stdin=True)
        old = (self.bin / 'agent-hub').resolve()
        self.run_script('--check')
        self.run_script()
        self.assertEqual((self.bin / 'agent-hub').resolve(), old)
        self.release('0.2.0')
        self.run_script('--check', code=10)
        self.run_script()
        self.assertNotEqual((self.bin / 'agent-hub').resolve(), old)
        self.assertTrue(old.exists())
        self.env['TEST_NETWORK_FAIL'] = '1'
        self.assertIn('installed=0.2.0', self.run_script('--version'))

    def test_network_and_checksum_failures_preserve_install(self):
        self.run_script()
        old = (self.bin / 'agent-hub').resolve()
        directory = self.release('0.2.0')
        (directory / 'agent-hub-0.2.0-macos-arm64.tar.gz').write_bytes(b'corrupt')
        self.run_script(code=1)
        self.assertEqual((self.bin / 'agent-hub').resolve(), old)
        self.assertFalse((self.state / 'install.lock').exists())
        self.env['TEST_NETWORK_FAIL'] = '1'
        self.run_script(code=1)
        self.assertEqual((self.bin / 'agent-hub').resolve(), old)

    def test_missing_release_asset_does_not_install(self):
        (self.root / 'releases/cli-v0.1.0/SHA256SUMS').unlink()
        self.run_script(code=1)
        self.assertFalse((self.bin / 'agent-hub').exists())

    def test_version_mismatch_does_not_install(self):
        self.release('0.2.0', binary_version='0.1.0')
        self.run_script(code=1)
        self.assertFalse((self.bin / 'agent-hub').exists())

    def test_unsafe_archive_is_rejected(self):
        self.release('0.2.0', member='../escape')
        self.run_script(code=1)
        self.assertFalse((self.bin / 'agent-hub').exists())
        self.release('0.2.0', symlink=True)
        self.run_script(code=1)
        self.assertFalse((self.bin / 'agent-hub').exists())

    def test_unmanaged_file_and_symlink_are_preserved(self):
        self.bin.mkdir()
        binary = self.bin / 'agent-hub'
        binary.write_text('user binary')
        self.run_script(code=1)
        self.assertEqual(binary.read_text(), 'user binary')
        binary.unlink()
        binary.symlink_to(self.root / 'unrelated')
        self.run_script(code=1)
        self.assertEqual(os.readlink(binary), str(self.root / 'unrelated'))

    def test_lock_refuses_concurrent_update(self):
        self.run_script()
        self.release('0.2.0')
        (self.state / 'install.lock').mkdir()
        self.run_script(code=1)
        self.assertTrue((self.state / 'install.lock').exists())

    def test_invalid_version_and_no_release(self):
        self.run_script('--version', code=1)
        latest = self.root / 'releases/latest/cli-version.txt'
        latest.write_text('0.1.0-rc.1')
        self.run_script(code=1)
        latest.unlink()
        self.run_script(code=1)
        self.assertFalse(self.bin.exists())

    def test_numeric_comparison_and_explicit_downgrade(self):
        self.release('0.10.0')
        self.run_script()
        old = (self.bin / 'agent-hub').resolve()
        self.release('0.9.0')
        self.run_script('--check')
        self.run_script()
        self.assertEqual((self.bin / 'agent-hub').resolve(), old)
        self.run_script('--release', '0.9.0')
        self.assertIn('installed=0.9.0', self.run_script('--version'))

    def test_intel_and_rosetta_architecture(self):
        self.env['TEST_ARCH'] = 'x86_64'
        self.run_script()
        self.assertIn('architecture=x86_64', self.run_script('--version'))
        self.env['TEST_TRANSLATED'] = '1'
        self.run_script()
        self.assertIn('architecture=arm64', self.run_script('--version'))

    def test_unsupported_os_architecture_and_macos(self):
        for key, value in [('TEST_OS', 'Linux'), ('TEST_ARCH', 'ppc'), ('TEST_MACOS', '13.0')]:
            original = self.env.get(key)
            self.env[key] = value
            self.run_script(code=1)
            self.assertFalse(self.bin.exists())
            if original is None:
                del self.env[key]
            else:
                self.env[key] = original

    def test_migrates_managed_source_install(self):
        old = self.state / 'build.old'
        old.mkdir(parents=True)
        binary = old / 'agent-hub'
        binary.write_text('#!/bin/bash\nexit 0\n')
        binary.chmod(0o755)
        (old / 'revision').write_text('a' * 40)
        self.bin.mkdir()
        (self.bin / 'agent-hub').symlink_to(binary)
        self.run_script()
        self.assertIn('installed=0.1.0', self.run_script('--version'))
        self.assertTrue(binary.exists())


if __name__ == '__main__':
    unittest.main()
