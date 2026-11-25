# RR-14T TOMLDecoder isolation POC

Run from the repository root on the validated Apple Silicon toolchain:

```sh
swift test --package-path tools/reuse-poc/toml --scratch-path /tmp/rr14t-poc-build -Xswiftc -target -Xswiftc arm64-apple-macosx14.0
```

The package requires macOS 14, pins the official `dduan/TOMLDecoder` 0.4.5
(`a2bbd2796fe3064e107de18cb56031052c4fa899`), and contains no production
configuration paths. Its JSON corpus has 14 valid and 26 invalid documents.
The three XCTest methods exercise full recursive validation, table/dotted-key
value access with exact UTF-8 comparison, invalid UTF-8, and a demonstration
that structure-only construction leaves invalid leaf values lazy.

Validation uses `TOMLTable(source:)` followed by `Dictionary<String, Any>`
conversion, as documented in the fixed-tag [public source](https://github.com/dduan/TOMLDecoder/blob/0.4.5/Sources/TOMLDecoder/TOMLTable.swift).
The dictionary is never serialized. This POC provides no writer or source spans.
The dependency is [MIT licensed](https://github.com/dduan/TOMLDecoder/blob/0.4.5/LICENSE.md).

See [the implementation report](../../../docs/archive/implementation/validation/rr14t.md)
for the adopted Core subset, byte-span proof, actual runs and limitations.
