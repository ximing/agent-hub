import base64
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import signing


class SigningTests(unittest.TestCase):
    def test_identity_is_certificate_pinned_and_different_for_app_and_cli(self):
        for kind in signing.IDENTIFIERS:
            requirement = signing.requirement(kind)
            self.assertIn(signing.fingerprint(), requirement)
            self.assertIn(signing.IDENTIFIERS[kind], requirement)
            self.assertNotIn('cdhash', requirement)
        self.assertNotEqual(signing.requirement('app'), signing.requirement('cli'))

    def test_missing_credentials_cannot_fall_back_to_unsigned(self):
        with tempfile.TemporaryDirectory() as temporary, patch.dict(signing.os.environ, {}, clear=True), patch.object(signing, 'run') as run:
            directory = Path(temporary) / 'signing'
            with self.assertRaises(ValueError): signing.setup(directory)
            self.assertFalse(directory.exists())
            run.assert_not_called()

    def test_setup_failure_restores_search_list_and_removes_private_payload(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary) / 'signing'
            environment = {'AGENT_HUB_SIGNING_P12_BASE64': base64.b64encode(b'not-a-p12').decode(),
                           'AGENT_HUB_SIGNING_P12_PASSWORD': 'test-only'}
            with patch.dict(signing.os.environ, environment, clear=True), patch.object(signing, 'run') as run:
                run.side_effect = ['"/original/login.keychain-db"', ValueError('import unavailable'), '']
                with self.assertRaises(ValueError): signing.setup(directory)
                self.assertFalse((directory / 'identity.p12').exists())
                self.assertIn(['security', 'list-keychains', '-d', 'user', '-s', '/original/login.keychain-db'],
                              [call.args[0] for call in run.call_args_list])

    def test_cli_does_not_accept_app_requirement(self):
        with patch.object(signing, 'run', side_effect=ValueError('wrong identity')) as run:
            with self.assertRaises(ValueError): signing.verify('/tmp/probe', 'cli')
            self.assertIn(signing.IDENTIFIERS['cli'], run.call_args.args[0][-2])


if __name__ == '__main__':
    unittest.main()
