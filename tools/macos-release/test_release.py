"""Small regression suite for irreversible command and artifact-path gates."""

import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from subprocess import CompletedProcess
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("release", Path(__file__).with_name("release.py"))
release = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(release)


class ReleaseGateTests(unittest.TestCase):
    def invoke(self, args):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return release.main(args)

    def test_existing_output_and_broken_symlink_are_never_reused(self):
        with tempfile.TemporaryDirectory() as parent:
            output = Path(parent) / "release"
            output.mkdir()
            sentinel = output / "AgentHub.app"
            sentinel.write_text("previous release")
            with self.assertRaises(release.GateError):
                release.fresh_output(str(output))
            self.assertEqual(sentinel.read_text(), "previous release")
            link = Path(parent) / "link"
            link.symlink_to(Path(parent) / "absent")
            with self.assertRaises(release.GateError):
                release.fresh_output(str(link))

    def test_repository_or_relative_output_is_rejected(self):
        for path in ("release-output", str(release.ROOT / "must-not-create-release"), "/tmp/../must-not-create-release"):
            with self.assertRaises(release.GateError):
                release.fresh_output(path)

    def test_invalid_version_never_starts_xcode_or_creates_output(self):
        with tempfile.TemporaryDirectory() as parent, patch.object(release, "run") as run:
            output = Path(parent) / "release"
            for version, build in (("0.1.0-beta", "1"), ("0.1.0", "0"), ("$(touch /tmp/no)", "1")):
                self.assertEqual(self.invoke(["archive", "--unsigned", "--version", version,
                                             "--build", build, "--output", str(output)]), 1)
            run.assert_not_called()
            self.assertFalse(output.exists())

    def test_notary_upload_requires_explicit_flag_before_any_command(self):
        with tempfile.TemporaryDirectory() as parent, patch.object(release, "run") as run:
            output = Path(parent) / "notary"
            self.assertEqual(self.invoke(["notary-submit", "--app", "/missing/AgentHub.app",
                                         "--profile-env", "PROFILE", "--output", str(output)]), 1)
            run.assert_not_called()
            self.assertFalse(output.exists())

    def test_export_cannot_implicitly_choose_any_identity(self):
        with tempfile.TemporaryDirectory() as parent, patch.object(release, "run") as run:
            self.assertEqual(self.invoke(["export", "--archive", "/missing/AgentHub.xcarchive",
                                         "--output", str(Path(parent) / "export")]), 1)
            run.assert_not_called()

    def test_user_trust_distribution_is_not_gatekeeper_acceptance(self):
        record = release.user_trust_record()
        self.assertTrue(record["user_trust"])
        self.assertFalse(record["developer_id"])
        self.assertFalse(record["notarized"])
        self.assertEqual(record["distribution"], "user-trust")
        self.assertIn("仍要打开", "\n".join(record["trust_steps"]))

    def test_adhoc_never_satisfies_developer_id_even_if_verify_succeeds(self):
        signature = {"kind": "adhoc", "strict_deep_verify_exit": 0, "hardened_runtime": True,
                     "secure_timestamp": True, "resource_seal": True}
        with self.assertRaisesRegex(release.GateError, "found adhoc"):
            release.require_developer_id(signature, "EXAMPLE123", "EXAMPLE123", {})

    def test_native_signature_output_distinguishes_unsigned_adhoc_and_developer_id(self):
        cases = [
            (1, "code object is not signed at all", "unsigned", False),
            (0, "Signature=adhoc\nSealed Resources=none\n", "adhoc", False),
            (0, "Authority=Developer ID Application: [fixture]\nflags=0x10000(runtime)\n"
                "Timestamp=[fixture]\nTeamIdentifier=[fixture]\nSealed Resources version=2 rules=13 files=2\n",
             "developer-id", True),
        ]
        for code, raw, expected, sealed in cases:
            replies = [CompletedProcess([], code, "", raw), CompletedProcess([], 0, "", "")]
            if code == 0:
                replies.append(CompletedProcess([], 0, "", ""))
            with self.subTest(kind=expected), patch.object(release, "run", side_effect=replies):
                info, _, _ = release.signature_info(Path("/fixture/AgentHub.app"), Path("/fixture"))
                self.assertEqual(info["kind"], expected)
                self.assertEqual(info["resource_seal"], sealed)

    def test_developer_id_still_requires_seal_runtime_timestamp_team_and_entitlements(self):
        good = {"kind": "developer-id", "strict_deep_verify_exit": 0, "hardened_runtime": True,
                "secure_timestamp": True, "resource_seal": True}
        for field in ("hardened_runtime", "secure_timestamp", "resource_seal"):
            with self.subTest(field=field), self.assertRaises(release.GateError):
                release.require_developer_id({**good, field: False}, "TEAM", "TEAM", {})
        with self.assertRaises(release.GateError):
            release.require_developer_id(good, "OTHER", "TEAM", {})
        for permission in ("com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation",
                           "keychain-access-groups"):
            with self.subTest(permission=permission), self.assertRaises(release.GateError):
                release.require_developer_id(good, "TEAM", "TEAM", {permission: True})


if __name__ == "__main__":
    unittest.main()
