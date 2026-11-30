"""Build an opt-in GUI fixture from debug objects; never call a live API.

Run from any directory after building the Mac tests. This does not add a
shipping product, change app identity or use the user's application defaults.
"""
from pathlib import Path
import argparse
import plistlib
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--scratch-path", default="/tmp/agent-hub-rr10-build")
parser.add_argument("--output", default="/tmp/agent-hub-rr10-qa/RR10NativeQA.app")
parser.add_argument("--skip-codesign", action="store_true", help="Build the local QA executable without running codesign")
args = parser.parse_args()
debug = Path(args.scratch_path).resolve() / "arm64-apple-macosx/debug"
app = Path(args.output).resolve()
executable = app / "Contents/MacOS/RR10NativeQA"
executable.parent.mkdir(parents=True, exist_ok=True)
(app / "Contents/Info.plist").write_bytes(plistlib.dumps({
    "CFBundleIdentifier": "local.agenthub.rr10-native-qa",
    "CFBundleName": "RR10NativeQA",
    "CFBundleExecutable": "RR10NativeQA",
    "CFBundlePackageType": "APPL",
}))
tests = Path(__file__).resolve().parent.parent / "AgentHubUITests"
# Reuse the in-memory API and model fixtures in a standalone app without an
# XCTest runtime dependency or any connection to a live service.
source = (tests / "ViewModelTests.swift").read_text()
fake = source[source.index("@MainActor\nfinal class FakeHub"):]
source = (tests / "AssetEditorModelTests.swift").read_text()
helpers = source[source.index("@MainActor\nfunc makeModelTestApp"):]
helpers = helpers.replace("    XCTAssertTrue(app.session.authenticated)\n", "")
fake_source = app.parent / "RR10FakeHub.swift"
fake_source.write_text("import AgentHubContract\nimport AgentHubCore\nimport AgentHubUI\nimport CryptoKit\nimport Foundation\n" + fake + helpers)
objects = [str(obj) for target in [
    "AgentHubContract", "AgentHubCore", "FileBackend", "FileBackendC",
    "TOMLDecoder", "AgentHubUI", "AgentHubAppUI",
] for obj in (debug / (target + ".build")).glob("*.o")]
command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
           "-I", str(debug / "Modules"), "-I", str(debug / "FileBackendC.build")]
command += [str(Path(__file__).with_name("RR10NativeQA.swift")), str(fake_source), *objects, "-o", str(executable)]
subprocess.run(command, check=True)
if not args.skip_codesign:
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
print(app)
