#!/usr/bin/env python3
"""Xcode release driver. No Apple upload occurs outside notary-submit."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
PROJECT = ROOT / "apps/macos/AgentHub.xcodeproj"
SCHEME = "AgentHubMac"
BUNDLE_ID = "com.ximing.agenthub"
# Handing out an unsigned app is allowed. These steps are the distribution method.
# They do not claim Developer ID, notarization, or Gatekeeper acceptance.
USER_TRUST_STEPS = (
    "在 Finder 里按住 Control 点 AgentHub.app，选择「打开」，再点「打开」。",
    "若系统仍拦截，打开「系统设置 → 隐私与安全性」，在页面下方点「仍要打开」。",
    "这只表示你信任这一份应用。它没有 Developer ID，也没有 Apple 公证。",
)
MACH_MAGIC = {bytes.fromhex(s) for s in (
    "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}


class GateError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise GateError(message)


def run(argv, *, log=None, check=True, private=False):
    # No shell evaluation; secrets are never accepted as command arguments.
    result = subprocess.run([str(x) for x in argv], stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True)
    if log:
        Path(log).write_text(("[explicit signing/profile values redacted]" if private else shlex.join(map(str, argv)))
                             + "\n" + result.stdout + result.stderr)
    if check:
        require(result.returncode == 0,
                f"{Path(argv[0]).name} failed (exit {result.returncode})"
                + (f"; see {log}" if log else ""))
    return result


def version_values(version, build):
    require(bool(re.fullmatch(r"(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)", version)),
            "version must be numeric major.minor.patch (max 9999.99.99), without leading zeros")
    require(bool(re.fullmatch(r"[1-9][0-9]{0,8}", build)), "build must be a positive integer (max 9 digits)")
    return [f"MARKETING_VERSION={version}", f"CURRENT_PROJECT_VERSION={build}"]


def fresh_output(raw):
    path = Path(raw).expanduser()
    require(path.is_absolute() and ".." not in path.parts, "output must be an absolute path without '..'")
    require(not path.exists() and not path.is_symlink(), "output already exists; choose a new directory")
    resolved = path.resolve()
    require(not resolved.is_relative_to(ROOT), "release artifacts must be outside the repository")
    # mkdir is the exclusive reservation. Never remove/reuse an output on failure.
    path.mkdir(parents=True, exist_ok=False)
    return path.resolve()


def write_json(path, value):
    with Path(path).open("x") as stream:
        json.dump(value, stream, ensure_ascii=False, indent=2)
        stream.write("\n")


def identity_inventory():
    result = run(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"])
    # Only valid identities with associated private keys; never print labels or hashes.
    all_valid = re.findall(r'^\s*\d+\) ([0-9A-Fa-f]{40}) "([^"\n]+)"', result.stdout, re.M)
    developer_ids = {digest.upper() for digest, label in all_valid
                     if label.startswith("Developer ID Application:")}
    return {"valid_codesigning_identity_count": len(all_valid),
            "valid_developer_id_application_count": len(developer_ids)}, developer_ids


def env_value(name, kind):
    require(name and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name), f"explicit --{kind}-env is required")
    value = os.environ.get(name, "")
    require(bool(value) and "\n" not in value and "\x00" not in value, f"{kind} environment reference is empty/invalid")
    return value


def signing_inputs(args):
    identity = env_value(args.identity_env, "identity").upper()
    team = env_value(args.team_env, "team")
    require(bool(re.fullmatch(r"[A-F0-9]{40}", identity)), "identity must be an explicit certificate SHA-1 fingerprint; no automatic selector")
    require(bool(re.fullmatch(r"[A-Z0-9]{10}", team)), "team must be a ten-character Apple Team ID")
    counts, developer_ids = identity_inventory()
    require(identity in developer_ids, "selected identity is not a valid local Developer ID Application identity")
    return identity, team, counts


def xcode_base(output):
    return ["/usr/bin/xcodebuild", "-project", PROJECT, "-scheme", SCHEME,
            "-disableAutomaticPackageResolution", "-skipPackageUpdates",
            "-clonedSourcePackagesDirPath", output / "SourcePackages"]


def check_configuration(output, overrides=()):
    expected = {
        "Debug": ("com.ximing.agenthub.dev", "AgentHubDev.app"),
        "Release": (BUNDLE_ID, "AgentHub.app"),
    }
    configurations = {}
    for configuration, (identifier, product) in expected.items():
        result = run(xcode_base(output) + ["-configuration", configuration, "-showBuildSettings", "-json",
                                         "CODE_SIGNING_ALLOWED=NO", *overrides],
                     log=output / f"{configuration}-settings.log")
        rows = json.loads(result.stdout)
        settings = next(row["buildSettings"] for row in rows if row["target"] == "AgentHub")
        for key, value in {"PRODUCT_BUNDLE_IDENTIFIER": identifier, "FULL_PRODUCT_NAME": product,
                           "MACOSX_DEPLOYMENT_TARGET": "14.0", "ENABLE_HARDENED_RUNTIME": "YES"}.items():
            require(settings.get(key) == value, f"{configuration} setting drift: {key}")
        require(settings.get("MARKETING_VERSION") and settings.get("CURRENT_PROJECT_VERSION"), "missing version settings")
        version_values(settings["MARKETING_VERSION"], settings["CURRENT_PROJECT_VERSION"])
        if configuration == "Release":
            for key, value in {"CODE_SIGN_STYLE": "Manual", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS": "NO",
                               "SKIP_INSTALL": "NO", "ONLY_ACTIVE_ARCH": "NO"}.items():
                require(settings.get(key) == value, f"Release setting drift: {key}")
            require(set(settings["ARCHS"].split()) == {"arm64", "x86_64"}, "Release must target both Mac architectures")
            require("--timestamp" in settings.get("OTHER_CODE_SIGN_FLAGS", ""), "Release must request a secure timestamp")
            entitlements = Path(settings["SRCROOT"]) / settings["CODE_SIGN_ENTITLEMENTS"]
            require(plistlib.loads(entitlements.read_bytes()) == {}, "Release entitlements must remain empty until reviewed")
        configurations[configuration] = {key: settings.get(key) for key in (
            "PRODUCT_BUNDLE_IDENTIFIER", "FULL_PRODUCT_NAME", "MACOSX_DEPLOYMENT_TARGET", "ARCHS",
            "MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "ENABLE_HARDENED_RUNTIME",
            "CODE_SIGN_INJECT_BASE_ENTITLEMENTS", "CODE_SIGN_STYLE", "SKIP_INSTALL")}
    scheme = ET.parse(PROJECT / "xcshareddata/xcschemes/AgentHubMac.xcscheme").getroot()
    require(scheme.find("ArchiveAction").get("buildConfiguration") == "Release", "Archive scheme must use Release")
    entry = (ROOT / "apps/macos/XcodeApp/AgentHubMacApp.swift").read_text()
    shared = (ROOT / "apps/macos/Sources/AgentHubAppUI/AgentHubApplication.swift").read_text()
    require("import AgentHubAppUI" in entry and "AgentHubApplication.main()" in entry, "native entry must use shared AppUI")
    require("HubCommands(model:" in shared and "struct HubCommands: Commands" in shared
            and "Settings {" in shared, "shared Commands/Settings entry missing (static check only)")
    write_json(output / "configuration.json", configurations)
    return configurations


def preflight(args, output):
    configurations = check_configuration(output)
    counts, _ = identity_inventory()
    if args.require_signing:
        signing_inputs(args)
    return {"status": "SIGNING_INPUTS_READY" if args.require_signing else "LOCAL_PREFLIGHT_ONLY",
            "identities": counts, "configurations": configurations,
            "notarization": "NOT_ATTEMPTED", "distribution": "EXTERNAL_PENDING"}


def signature_info(app, output):
    detail = run(["/usr/bin/codesign", "-d", "--verbose=4", app], check=False)
    raw = detail.stdout + detail.stderr
    if "Signature=adhoc" in raw:
        kind = "adhoc"
    elif detail.returncode == 0 and "Authority=Developer ID Application:" in raw:
        kind = "developer-id"
    elif detail.returncode == 0:
        kind = "other-signed"
    else:
        kind = "unsigned"
    verified = run(["/usr/bin/codesign", "--verify", "--strict", "--deep", "--all-architectures", "--verbose=2", app],
                   log=output / "codesign-verify.log", check=False)
    entitlements = {}
    if detail.returncode == 0:
        result = run(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", app], check=False)
        require(result.returncode == 0, "cannot inspect signed entitlements")
        if result.stdout.strip():
            entitlements = plistlib.loads(result.stdout.encode())
    # Do not expose certificate labels, fingerprint or Team ID in reports.
    team = re.search(r"^TeamIdentifier=(.+)$", raw, re.M)
    return {"kind": kind, "strict_deep_verify_exit": verified.returncode,
            "hardened_runtime": bool(re.search(r"flags=.*\bruntime\b", raw)),
            "secure_timestamp": bool(re.search(r"^Timestamp=", raw, re.M)),
            "resource_seal": bool(re.search(r"^Sealed Resources(?:=|\s+)version=", raw, re.M)),
            "entitlement_keys": sorted(entitlements)}, team.group(1) if team else None, entitlements


def user_trust_record():
    return {
        "distribution": "user-trust",
        "user_trust": True,
        "developer_id": False,
        "notarized": False,
        "trust_steps": list(USER_TRUST_STEPS),
    }


def require_developer_id(signature, actual_team, expected_team, entitlements):
    require(signature["kind"] == "developer-id", f"Developer ID required; found {signature['kind']}")
    require(signature["strict_deep_verify_exit"] == 0, "strict/deep signature/resource verification failed")
    require(signature["hardened_runtime"] and signature["secure_timestamp"] and signature["resource_seal"],
            "Developer ID app needs hardened runtime, secure timestamp and a sealed resource envelope")
    require(actual_team == expected_team, "signed Team ID does not match the explicit expected team")
    allowed = {"com.apple.developer.team-identifier", "com.apple.application-identifier"}
    require(not (set(entitlements) - allowed), "unreviewed Release entitlements (including debugging/runtime exceptions) are forbidden")


def inspect_app(app, output, *, stage="local", team=None, version=None, build=None, architectures=None):
    app = Path(app).resolve()
    require(app.is_dir() and app.suffix == ".app", "expected an existing .app bundle")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key, value in {"CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": "AgentHub",
                       "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": "14.0"}.items():
        require(info.get(key) == value, f"bundle Info drift: {key}")
    version_values(info["CFBundleShortVersionString"], info["CFBundleVersion"])
    if version is not None:
        require(info["CFBundleShortVersionString"] == version and info["CFBundleVersion"] == build,
                "archive version/build does not match the request")
    executable = app / "Contents/MacOS/AgentHub"
    slices = run(["/usr/bin/lipo", "-archs", executable]).stdout.split()
    require(set(slices) <= {"arm64", "x86_64"} and slices, "unexpected executable architectures")
    if architectures:
        require(set(slices) == set(architectures), "built architecture slices do not match the request")
    load = run(["/usr/bin/otool", "-l", executable], log=output / "macho-load-commands.log").stdout
    minimums = re.findall(r"\bminos\s+([0-9.]+)", load)
    require(len(minimums) == len(slices) and set(minimums) == {"14.0"}, "Mach-O slices must all target macOS 14.0")
    resources = []
    for locale in ("en", "zh-Hans"):
        matches = list((app / "Contents/Resources").rglob(f"{locale}.lproj/AgentHubAppUI.strings"))
        require(len(matches) == 1, f"expected one shared AppUI resource for {locale}")
        # Xcode can preserve .strings as OpenStep text, which plistlib cannot read.
        resource = run(["/usr/bin/plutil", "-convert", "xml1", "-o", "-", matches[0]])
        require(plistlib.loads(resource.stdout.encode()).get("appTitle") == "Agent Hub", "invalid AppUI title resource")
        resources.append(str(matches[0].relative_to(app)))
    # Current app statically links its packages and has no nested executable code.
    # Fail closed if Helper/Sparkle/frameworks arrive before signing order is reviewed.
    code = []
    for path in (app / "Contents").rglob("*"):
        if path.is_file():
            with path.open("rb") as stream:
                if stream.read(4) in MACH_MAGIC:
                    code.append(str(path.relative_to(app)))
    require(sorted(code) == ["Contents/MacOS/AgentHub"], "new nested code detected; review Xcode embed/sign order before release")
    signature, actual_team, entitlements = signature_info(app, output)
    assessment = run(["/usr/sbin/spctl", "--assess", "--type", "execute", "--verbose=4", app], check=False)
    source = re.search(r"^source=(.+)$", assessment.stdout + assessment.stderr, re.M)
    (output / "gatekeeper-assess.log").write_text(re.sub(r"^origin=.*$", "origin=[redacted]",
                                                       assessment.stdout + assessment.stderr, flags=re.M))
    result = {"app": str(app), "info": {key: info[key] for key in (
        "CFBundleIdentifier", "CFBundleExecutable", "CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion")},
        "architectures": slices, "macho_minimums": minimums, "resources": resources,
        "executable_code": code, "signature": signature,
        "gatekeeper": {"exit": assessment.returncode, "accepted": assessment.returncode == 0,
                       "source": source.group(1) if source else None},
        "stage": stage, "distributable": False}
    if stage == "local":
        result.update(user_trust_record())
    try:
        if stage in ("signed", "distribution"):
            require_developer_id(signature, actual_team, team, entitlements)
        if stage == "distribution":
            staple = run(["/usr/bin/xcrun", "stapler", "validate", app], log=output / "stapler-validate.log", check=False)
            require(staple.returncode == 0, "stapled notarization ticket validation failed")
            require(assessment.returncode == 0, "Gatekeeper rejected the app")
            result["distributable"] = True
    except GateError:
        write_json(output / "inspection.json", result)
        raise
    write_json(output / "inspection.json", result)
    return result


def archive_app(path):
    path = Path(path).resolve()
    require(path.is_dir() and path.suffix == ".xcarchive", "expected an existing .xcarchive")
    info = plistlib.loads((path / "Info.plist").read_bytes())
    require(info.get("ApplicationProperties", {}).get("ApplicationPath") == "Applications/AgentHub.app",
            "archive must contain the installable native AgentHub App")
    return path / "Products/Applications/AgentHub.app"


def archive(args, output):
    overrides = version_values(args.version, args.build)
    check_configuration(output, overrides)
    slices = ["arm64", "x86_64"] if args.architectures == "universal" else [args.architectures]
    signing = ["CODE_SIGNING_ALLOWED=NO"]
    team = None
    if args.signed:
        identity, team, _ = signing_inputs(args)
        signing = ["CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_STYLE=Manual",
                   f"CODE_SIGN_IDENTITY={identity}", f"DEVELOPMENT_TEAM={team}"]
    destination = output / "AgentHub.xcarchive"
    run(xcode_base(output) + ["-configuration", "Release", "-destination", "generic/platform=macOS",
                             "-derivedDataPath", output / "DerivedData", "-archivePath", destination,
                             *overrides, f"ARCHS={' '.join(slices)}", "ONLY_ACTIVE_ARCH=NO", *signing, "archive"],
        log=output / "archive.log", private=args.signed)
    result = inspect_app(archive_app(destination), output, stage="signed" if args.signed else "local", team=team,
                         version=args.version, build=args.build, architectures=slices)
    result["archive"] = str(destination)
    result["status"] = "SIGNED_NOT_NOTARIZED" if args.signed else "USER_TRUST_READY"
    return result


def export(args, output):
    identity, team, _ = signing_inputs(args)
    inspect_dir = output / "archive-inspection"
    inspect_dir.mkdir()
    inspect_app(archive_app(args.archive), inspect_dir, stage="signed", team=team)
    options = {"method": "developer-id", "destination": "export", "signingStyle": "manual",
               "teamID": team, "signingCertificate": identity, "manageAppVersionAndBuildNumber": False}
    options_path = output / "ExportOptions.plist"
    with options_path.open("xb") as stream:
        plistlib.dump(options, stream)
    run(["/usr/bin/xcodebuild", "-exportArchive", "-archivePath", Path(args.archive).resolve(),
         "-exportPath", output / "Export", "-exportOptionsPlist", options_path], log=output / "export.log", private=True)
    inspect_dir = output / "export-inspection"
    inspect_dir.mkdir()
    result = inspect_app(output / "Export/AgentHub.app", inspect_dir, stage="signed", team=team)
    result["status"] = "EXPORTED_NOT_NOTARIZED"
    return result


def notary_submit(args, output):
    require(args.allow_apple_upload, "notary-submit requires --allow-apple-upload and separate caller authorization")
    profile = env_value(args.profile_env, "profile")
    team = env_value(args.team_env, "team")
    inspect_dir = output / "signed-inspection"
    inspect_dir.mkdir()
    inspect_app(args.app, inspect_dir, stage="signed", team=team)
    package = output / "submission.zip"
    run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", Path(args.app).resolve(), package],
        log=output / "package.log")
    result = run(["/usr/bin/xcrun", "notarytool", "submit", package, "--keychain-profile", profile,
                  "--wait", "--output-format", "json"], log=output / "notary-submit.log", private=True)
    receipt = json.loads(result.stdout)
    require(receipt.get("status") == "Accepted", "Apple did not accept notarization; see notary-submit.log")
    return {"status": "NOTARY_ACCEPTED_STAPLE_PENDING", "receipt": receipt, "distributable": False}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("preflight", "archive", "export", "verify", "notary-submit", "staple"):
        sub = commands.add_parser(name)
        sub.add_argument("--output", required=True, help="NEW absolute artifact directory outside the repository")
        if name in ("preflight", "archive", "export"):
            sub.add_argument("--identity-env", help="env variable containing an exact Developer ID Application SHA-1 fingerprint")
        if name in ("preflight", "archive", "export", "verify", "notary-submit", "staple"):
            sub.add_argument("--team-env", help="env variable containing expected Team ID")
        if name == "preflight":
            sub.add_argument("--require-signing", action="store_true")
        if name == "archive":
            mode = sub.add_mutually_exclusive_group(required=True)
            mode.add_argument("--unsigned", action="store_true", help="build an app the user trusts in System Settings; not notarized")
            mode.add_argument("--signed", action="store_true")
            sub.add_argument("--version", required=True)
            sub.add_argument("--build", required=True)
            sub.add_argument("--architectures", choices=("arm64", "x86_64", "universal"), default="universal")
        if name == "export":
            sub.add_argument("--archive", required=True)
        if name in ("verify", "notary-submit", "staple"):
            sub.add_argument("--app", required=True)
        if name == "verify":
            sub.add_argument("--stage", choices=("local", "signed", "distribution"), default="local")
        if name == "notary-submit":
            sub.add_argument("--profile-env", required=True, help="env variable naming an ALREADY configured notarytool keychain profile")
            sub.add_argument("--allow-apple-upload", action="store_true")
    args = parser.parse_args(argv)
    output = None
    try:
        # Reject parameters before reserving paths or running any external command.
        if args.command == "archive":
            version_values(args.version, args.build)
        if args.command == "notary-submit":
            require(args.allow_apple_upload, "Apple upload is disabled; use explicit --allow-apple-upload only when authorized")
        output = fresh_output(args.output)
        if args.command in ("preflight", "archive", "export", "notary-submit"):
            action = {"preflight": preflight, "archive": archive, "export": export, "notary-submit": notary_submit}[args.command]
            result = action(args, output)
        else:
            stage = args.stage if args.command == "verify" else "signed"
            team = env_value(args.team_env, "team") if stage != "local" else None
            if args.command == "staple":
                before = output / "before-staple"
                before.mkdir()
                inspect_app(args.app, before, stage="signed", team=team)
                run(["/usr/bin/xcrun", "stapler", "staple", Path(args.app).resolve()], log=output / "staple.log")
                stage = "distribution"
            result = inspect_app(args.app, output, stage=stage, team=team)
        write_json(output / "result.json", result)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except (GateError, OSError, ValueError, KeyError, StopIteration, ET.ParseError) as error:
        result = {"status": "FAILED", "error": str(error), "distributable": False}
        if output:
            write_json(output / "failure.json", result)
        print(json.dumps(result, ensure_ascii=False), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
