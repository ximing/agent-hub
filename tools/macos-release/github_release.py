#!/usr/bin/env python3
"""Package self-signed native app DMGs and publish a complete GitHub release."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools/code-signing"))
import signing

from release import GateError, inspect_app, require, version_values

ARCHITECTURES = ("arm64", "x86_64")
INSTALL_NOTES = """Agent Hub — macOS 14+

Apple Silicon (M series): arm64. Intel: x86_64.
Open the DMG and drag AgentHub.app to Applications.
This app is signed with a persistent self-signed certificate, not Apple Developer ID.
It has no Apple notarization. Signing preserves code identity, but self-signed builds may still need keychain authorization after updates.
On first launch, Control-click AgentHub.app in Finder and choose Open.
If blocked, use System Settings > Privacy & Security > Open Anyway.

打开 DMG，将 AgentHub.app 拖入 Applications。首次打开如被拦截，
在 Finder 中按住 Control 点应用并选择「打开」，或前往
「系统设置 → 隐私与安全性 → 仍要打开」。应用使用固定自签证书；升级后仍可能要求钥匙串授权，未做 Developer ID 签名或公证。

The CLI is released separately under cli-vX.Y.Z.
CLI install: https://github.com/ximing/agent-hub#readme
"""


def metadata(tag):
    match = re.fullmatch(r"app-v([0-9]+\.[0-9]+\.[0-9]+)-build([0-9]+)", tag)
    require(match is not None, "expected tag app-vX.Y.Z-buildN")
    version, build = match.groups()
    version_values(version, build)
    return version, build


def asset_name(tag, arch):
    version, build = metadata(tag)
    require(arch in ARCHITECTURES, "unsupported Mac architecture")
    return f"AgentHub-{version}-build{build}-macos-{arch}-self-signed.dmg"


def package(tag, arch, app, output):
    version, build = metadata(tag)
    name = asset_name(tag, arch)
    app = Path(app).resolve()
    output = Path(output).resolve()
    require(not output.exists(), "package output already exists; choose a fresh directory")
    output.mkdir(parents=True)
    inspection = output / "inspection"
    inspection.mkdir()
    report = signing.verify(app, 'app')
    (inspection / 'persistent-signature.json').write_text(json.dumps(report, indent=2) + '\n')
    inspect_app(app, inspection, version=version, build=build, architectures=[arch])
    with tempfile.TemporaryDirectory(prefix="agenthub-dmg-") as temporary:
        stage = Path(temporary)
        subprocess.run(["ditto", str(app), str(stage / "AgentHub.app")], check=True)
        (stage / "Applications").symlink_to("/Applications", target_is_directory=True)
        (stage / "README.txt").write_text(INSTALL_NOTES)
        subprocess.run(["hdiutil", "create", "-volname", f"Agent Hub {version}",
                        "-srcfolder", str(stage), "-format", "UDZO", str(output / name)], check=True)
    subprocess.run(["hdiutil", "verify", str(output / name)], check=True)


def manifest(tag, output):
    metadata(tag)
    output = Path(output)
    assets = [output / asset_name(tag, arch) for arch in ARCHITECTURES]
    require(all(p.is_file() and not p.is_symlink() and p.stat().st_size > 0 for p in assets),
            "both architecture DMGs are required; no partial release")
    checksums = "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in assets)
    (output / "SHA256SUMS").write_text(checksums)
    (output / "INSTALL.txt").write_text(INSTALL_NOTES)
    return [*assets, output / "SHA256SUMS", output / "INSTALL.txt"]


def publish(tag, output):
    assets = manifest(tag, output)
    releases = json.loads(subprocess.check_output(
        ["gh", "release", "list", "--limit", "1000", "--json", "tagName,isDraft"], text=True))
    existing = next((r for r in releases if r["tagName"] == tag), None)
    require(existing is None or existing["isDraft"], "app version already published; use a new build number")
    version, build = metadata(tag)
    if existing is None:
        subprocess.run(["gh", "release", "create", tag, "--verify-tag", "--draft", "--latest=false",
                        "--title", f"Agent Hub App {version} ({build})", "--notes-file",
                        str(Path(output) / "INSTALL.txt")], check=True)
    subprocess.run(["gh", "release", "upload", tag, *map(str, assets), "--clobber"], check=True)
    # Keep releases/latest pointing to the CLI: its installer reads cli-version.txt there.
    subprocess.run(["gh", "release", "edit", tag, "--draft=false", "--latest=false"], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("metadata", "package", "publish"):
        command = commands.add_parser(name)
        command.add_argument("--tag", required=True)
        if name != "metadata":
            command.add_argument("--output", required=True)
        if name == "package":
            command.add_argument("--arch", required=True, choices=ARCHITECTURES)
            command.add_argument("--app", required=True)
    args = parser.parse_args()
    try:
        if args.command == "metadata":
            version, build = metadata(args.tag)
            print(f"version={version}\nbuild={build}")
        elif args.command == "package":
            package(args.tag, args.arch, args.app, args.output)
        else:
            publish(args.tag, args.output)
    except (GateError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"App release failed: {error}\n")


if __name__ == "__main__":
    main()
