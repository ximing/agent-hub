#!/usr/bin/env python3
"""Run exact existing SkillPackage + bounded intake tests in a temporary target.

Use when unrelated AgentHubCoreTests sources do not compile. This is additional
evidence, not a replacement for recording the original package-test failure.
Production files and production dependency locks are read only.
"""
import argparse
import hashlib
import json
import pathlib
import subprocess
import tempfile


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--scratch", type=pathlib.Path)
args = parser.parse_args()
repo = pathlib.Path(__file__).resolve().parents[3]
root = args.scratch or pathlib.Path(tempfile.mkdtemp(prefix="rr14y-core-regression-"))
root.mkdir(parents=True, exist_ok=True)
tests = root / "Tests/ExistingCoreTests"
tests.mkdir(parents=True, exist_ok=True)
hashes = {}
for name in ["SkillPackageTests.swift", "BoundedHTTPTransportTests.swift"]:
    source = repo / "swift/AgentHubCore/Tests/AgentHubCoreTests" / name
    data = source.read_bytes()
    (tests / name).write_bytes(data)
    hashes[name] = hashlib.sha256(data).hexdigest()
manifest = '''// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "ExistingSkillRegression", platforms: [.macOS(.v14)],
    dependencies: [.package(path: CORE_PATH)],
    targets: [.testTarget(name: "ExistingCoreTests", dependencies: ["AgentHubCore"])])
'''.replace("CORE_PATH", json.dumps(str(repo / "swift/AgentHubCore")))
(root / "Package.swift").write_text(manifest)
(root / "source-hashes.json").write_text(json.dumps(hashes, indent=2) + "\n")
command = ["swift", "test", "--package-path", str(root), "--scratch-path", str(root / ".build"), "--skip-update"]
print(json.dumps({"command": command, "sourceHashes": hashes}), flush=True)
raise SystemExit(subprocess.call(command))
