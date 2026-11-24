#!/usr/bin/env python3
"""Run the built observation binary against local fixtures and bounded trials.

This is POC evidence, never an intake parser or a production fallback. Resource
children are capped at 10 seconds and watched for RSS > 256 MiB; inputs are
deliberately modest. Monitoring is a test harness guard, not a Yams guarantee.
"""
import argparse
import json
import pathlib
import subprocess
import tempfile
import time


def controlled(command, output_dir, label):
    output_path = output_dir / (label + ".stdout")
    error_path = output_dir / (label + ".stderr")
    started = time.monotonic()
    peak_rss_kib = 0
    stopped = None
    with output_path.open("wb") as stdout, error_path.open("wb") as stderr:
        child = subprocess.Popen(command, stdout=stdout, stderr=stderr)
        while child.poll() is None:
            usage = subprocess.run(
                ["ps", "-o", "rss=", "-p", str(child.pid)],
                capture_output=True, text=True, timeout=2,
            ).stdout.strip()
            if usage.isdigit():
                peak_rss_kib = max(peak_rss_kib, int(usage))
            if peak_rss_kib > 256 * 1024:
                stopped = "RSS watchdog"
            if time.monotonic() - started > 10:
                stopped = "10-second watchdog"
            if stopped:
                child.kill()
                break
            time.sleep(0.02)
        code = child.wait(timeout=2)
    result = {
        "exit": code, "seconds": round(time.monotonic() - started, 3),
        "sampledPeakRSSKiB": peak_rss_kib, "watchdog": stopped,
    }
    if code == 0:
        result["result"] = json.loads(output_path.read_text())
    else:
        result["stderrTail"] = error_path.read_text(errors="replace")[-2000:]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path)
    args = parser.parse_args()
    output = args.output or pathlib.Path(tempfile.mkdtemp(prefix="rr14y-shadow-"))
    output.mkdir(parents=True, exist_ok=True)
    fixtures_path = pathlib.Path(__file__).parent / "Tests/SkillYAMLPOCTests/fixtures.json"
    fixtures = json.loads(fixtures_path.read_text())
    observed = controlled([str(args.binary), str(fixtures_path)], output, "fixtures")
    if observed["exit"] != 0:
        raise SystemExit(json.dumps(observed, ensure_ascii=False, indent=2))
    rows = observed["result"]
    comparisons = []
    unexpected = []
    for fixture, row in zip(fixtures, rows, strict=True):
        if row["id"] != fixture["id"] or row["legacyAccepted"] != fixture["legacyAccepted"]:
            unexpected.append(fixture["id"])
        yams = row["yams"]
        status = "outer-only"
        fields_match = None
        if "head" in fixture:
            if not yams["syntaxAccepted"]:
                status = "both-reject" if not fixture["legacyAccepted"] else "valid-syntax-rejected"
            elif not fixture["legacyAccepted"]:
                status = "old-invalid-yams-syntax-accepted"
            else:
                fields = yams.get("fields", {})
                disable = fields.get("disable-model-invocation")
                fields_match = (
                    fields.get("name") == row["legacyName"]
                    and fields.get("description") == row["legacyDescription"]
                    and (None if disable is None else disable == "true") == row["legacyDisable"]
                )
                # Python str equality preserves codepoints, unlike Swift's
                # canonical-equivalence String equality. Body is raw UTF-8.
                status = "valid-field-match" if fields_match else "valid-field-difference"
        if "head" in fixture or "body" in fixture:
            expected_body = fixture.get("body", "\n正文🙂 é / é\n\n尾行\n")
            if bytes(row["bodyUTF8"]) != expected_body.encode("utf-8"):
                unexpected.append(fixture["id"] + ":body")
        comparisons.append({"id": fixture["id"], "status": status, "fieldsMatch": fields_match})
    resources = {}
    for case in ["depth-128", "depth-1100", "aliases-512", "alias-dag-8", "bytes-at-limit", "bytes-over-limit"]:
        resources[case] = controlled([str(args.binary), "--resource", case], output, case)
    counts = {status: sum(row["status"] == status for row in comparisons) for status in sorted({r["status"] for r in comparisons})}
    report = {"counts": counts, "unexpectedLegacyOrBody": unexpected, "matrix": comparisons, "resources": resources}
    (output / "comparison.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({"counts": counts, "unexpectedLegacyOrBody": unexpected, "resources": resources, "output": str(output)}, ensure_ascii=False, indent=2))
    if unexpected or any(r["exit"] != 0 for r in resources.values()):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
