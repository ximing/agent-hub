import hashlib
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import release
import publish


class ReleaseTests(unittest.TestCase):
    def test_tag_must_match_stable_source_version(self):
        release.validate_tag('cli-v0.1.0', '0.1.0')
        for tag in ('v0.1.0', 'cli-v0.2.0', 'cli-v0.1.0-rc.1'):
            with self.assertRaises(ValueError):
                release.validate_tag(tag, '0.1.0')

    def test_complete_assets_and_checksum_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / 'binary'
            binary.write_bytes(b'fixture binary')
            binary.chmod(0o755)
            destination = root / 'assets'
            release.package_binary(binary, destination, '0.1.0', 'arm64')
            with self.assertRaises(ValueError):
                release.manifest(destination, '0.1.0')
            release.package_binary(binary, destination, '0.1.0', 'x86_64')
            release.manifest(destination, '0.1.0')
            self.assertEqual((destination / 'cli-version.txt').read_text(), '0.1.0\n')
            for line in (destination / 'SHA256SUMS').read_text().splitlines():
                digest, filename = line.split('  ')
                self.assertEqual(digest, hashlib.sha256((destination / filename).read_bytes()).hexdigest())
            for archive in destination.glob('*.tar.gz'):
                with tarfile.open(archive) as bundle:
                    self.assertEqual(bundle.getnames(), ['agent-hub'])
                    self.assertEqual(bundle.getmember('agent-hub').mode, 0o755)

    def test_published_release_cannot_be_overwritten(self):
        with patch('sys.argv', ['publish.py', 'cli-v0.1.0', '/unused']), \
             patch.object(publish, 'version', return_value='0.1.0'), \
             patch.object(publish.subprocess, 'check_output', return_value='[{"tagName":"cli-v0.1.0","isDraft":false,"isPrerelease":false}]'), \
             patch.object(publish.subprocess, 'run') as run:
            with self.assertRaises(ValueError):
                publish.main()
            run.assert_not_called()

    def test_upload_failure_never_publishes_draft(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ('agent-hub-0.1.0-macos-arm64.tar.gz', 'agent-hub-0.1.0-macos-x86_64.tar.gz',
                         'cli-version.txt', 'install-cli.sh', 'SHA256SUMS'):
                (root / name).touch()
            with patch('sys.argv', ['publish.py', 'cli-v0.1.0', directory]), \
                 patch.object(publish, 'version', return_value='0.1.0'), \
                 patch.object(publish.subprocess, 'check_output', return_value='[]'), \
                 patch.object(publish.subprocess, 'run', side_effect=[None, RuntimeError('upload failed')]) as run:
                with self.assertRaises(RuntimeError):
                    publish.main()
                self.assertEqual(run.call_count, 2)
                self.assertFalse(any('edit' in call.args[0] for call in run.call_args_list))


if __name__ == '__main__':
    unittest.main()
