"""Regression coverage for complete, immutable app releases and CLI latest isolation."""
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import github_release as app


class GitHubReleaseTests(unittest.TestCase):
    tag = "app-v0.2.0-build43"

    def test_tag_validation_precedes_external_commands(self):
        for tag in ("cli-v0.2.0", "app-v0.2.0-build0", "app-v01.2.0-build1",
                    "app-v0.2.0-build01", "app-v0.2.0-build43\n", "app-v$(whoami)-build1"):
            with self.subTest(tag=tag), self.assertRaises(app.GateError):
                app.metadata(tag)
        self.assertEqual(app.metadata(self.tag), ("0.2.0", "43"))

    def test_manifest_requires_both_architectures_and_hashes_bytes(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            arm = directory / app.asset_name(self.tag, "arm64")
            arm.write_bytes(b"arm image")
            with self.assertRaises(app.GateError):
                app.manifest(self.tag, directory)
            self.assertFalse((directory / "SHA256SUMS").exists())
            intel = directory / app.asset_name(self.tag, "x86_64")
            intel.write_bytes(b"intel image")
            app.manifest(self.tag, directory)
            sums = (directory / "SHA256SUMS").read_text()
            for image in (arm, intel):
                self.assertIn(hashlib.sha256(image.read_bytes()).hexdigest() + "  " + image.name, sums)

    def test_published_release_is_never_replaced(self):
        with patch.object(app, "manifest", return_value=[]), \
             patch.object(app.subprocess, "check_output", return_value='[{"tagName":"app-v0.2.0-build43","isDraft":false}]'), \
             patch.object(app.subprocess, "run") as run:
            with self.assertRaises(app.GateError):
                app.publish(self.tag, "/unused")
            run.assert_not_called()

    def test_publish_preserves_cli_latest_and_uploads_before_visibility(self):
        with patch.object(app, "manifest", return_value=[Path("app.dmg")]), \
             patch.object(app.subprocess, "check_output", return_value="[]"), \
             patch.object(app.subprocess, "run") as run:
            app.publish(self.tag, "/unused")
            commands = [call.args[0] for call in run.call_args_list]
            self.assertEqual([command[2] for command in commands], ["create", "upload", "edit"])
            self.assertIn("--latest=false", commands[0])
            self.assertIn("--latest=false", commands[-1])
            self.assertIn("--draft=false", commands[-1])


if __name__ == "__main__":
    unittest.main()
