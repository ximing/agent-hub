# RR-14Y: Yams 6.2.2 isolation POC

**Decision: reject production adoption.** This package is an observation harness,
not an alternative Skill intake path. Production keeps the single Core parser;
no fallback or production Yams dependency was added.

Yams is pinned exactly to `6.2.2`, revision
`a27b21e0c81c5bf42049b897a62aaf387e80f279`. Its only published SwiftPM library
product is `Yams`, with bundled `CYaml` and no remote dependencies. The local
Core dependency supplies the **real current parser** for comparisons; its existing
TOMLDecoder dependency consequently appears in this POC's own lock. Yams and
libYAML are MIT licensed ([fixed README](https://github.com/jpsim/Yams/blob/6.2.2/README.md#license),
[license](https://github.com/jpsim/Yams/blob/6.2.2/LICENSE)).

The public `Parser.singleRoot()` constructs the entire recursive tree before a
caller can inspect it. `loadAlias` substitutes its referenced node at that stage;
`compose` also releases the parser that owns otherwise weak anchor references.
Duplicate-key hashing resolves key tags, losing implicit versus explicit `!!str`
provenance. Holding the parser alive preserves anchors, but does not provide a
way to reject aliases **before** dereferencing or apply a per-parser depth/node
budget. See the [full report](../../../docs/archive/implementation/validation/rr14y.md).

Run from the repository root (Swift 6.2.1, macOS minimum target 14):

```sh
swift test --package-path tools/reuse-poc/yaml --scratch-path /tmp/rr14y-poc --disable-automatic-resolution
python3 tools/reuse-poc/yaml/compare.py --binary /tmp/rr14y-poc/arm64-apple-macosx/debug/yaml-shadow --output /tmp/rr14y-comparison
env AGENT_HUB_LIVE=0 swift test --package-path swift/AgentHubCore --scratch-path /tmp/rr14y-core --disable-automatic-resolution --filter 'SkillPackageTests|BoundedHTTPTransportTests'
env AGENT_HUB_LIVE=0 swift test --package-path apps/macos --scratch-path /tmp/rr14y-ui --disable-automatic-resolution --filter 'SkillPackageEditingTests|SkillPackageEditorDraftTests|TypedAssetCreationTests|AssetEditorModelTests'
```

On an Intel host, replace the binary's `arm64-apple-macosx` directory with its
actual build triple. First dependency checkout needs the fixed GitHub sources;
test inputs and test services are local fixtures/fakes. No user Agent directory,
credentials, real GitHub repository intake, or live Hub service is used.

`fixtures.json` contains 77 cases: 24 old valid, 48 old invalid heads, and 5 outer
delimiter/control cases. Comparison reports **syntax acceptance**, not policy
acceptance: 22 valid field matches, 2 valid field differences, 37 invalid heads
accepted by generic YAML, 11 rejected by both. All 77 legacy acceptance and body
UTF-8 expectations pass. Candidate head observation restores the LF before the
closing delimiter; it never re-encodes a body. The multi-document head probe is
also tested directly, because the unchanged outer splitter closes at its first
exact `\n---\n` marker.

`compare.py` runs six modest resource cases in separate children: 128/1100 depth,
512 aliases, an 8-level alias DAG, and a 1 MiB head / one byte above it. A 10 second
watchdog and sampled 256 MiB RSS stop condition guard the harness; sampling is
not a hard OS memory quota or a peak-memory measurement. Successful trials do
not prove arbitrary hostile input is bounded. The head byte admission example
is a loose upper bound, **not** a replacement for full-file/package limits.

`evidence/` retains actual output and the per-fixture matrix. `observations.json`
has current Core fields/issues/body bytes plus raw Yams syntax observations.
`run-existing-core-tests.py` is an optional fallback **test harness only**: it
copies the exact existing SkillPackage/BoundedHTTPTransport tests to a scratch
package and records their SHA-256. Original package tests also passed after
their unrelated concurrent build blockers were fixed; those failures remain
documented in the report. No production parser fallback is involved.
