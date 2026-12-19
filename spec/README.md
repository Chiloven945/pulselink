# pulselink protocol specification

Rust, Kotlin/JVM, .NET and Zig share the wire protocols, packet vectors and GATT scenarios in this
directory.

## Contents

```text
protocols/
  coyote-v2/
  coyote-v3/
  civet/
  opossum/
  paw-prints/
  websocket-v4/
scenarios/
  gatt.json
test-vectors/
  coyote-v2/
  coyote-v3/
  civet/
  opossum/
  paw-prints/
  websocket-v4/
```

## Running the shared tests

From the repository root run `bash tools/harness.sh vectors all` for the codecs and
`bash tools/harness.sh gatt all` for mock device sessions. The [testing guide](../docs/testing.md)
describes the scenario format and SDK selectors.

## Licensing

Do not copy the official DG-LAB documentation verbatim. The official protocol repositories state
that commercial use of the protocol content requires prior authorization. Files here are original
summaries, links, and test vectors derived from publicly documented wire behavior.

The Apache-2.0 license of the implementations covers source code only. It does not grant rights to
DG-LAB protocols, trademarks, or device firmware.

## Test vector schema

```json
{
  "version": 1,
  "cases": [
    {
      "id": "b0-absolute-a-10",
      "kind": "b0.encode",
      "input": {},
      "expect": {
        "hex": "B0..."
      },
      "notes": "optional"
    }
  ]
}
```

## Vector synchronization

Canonical vectors live here. Implementations may keep test-only copies because their build systems
cannot always include files outside the module directory.

Rust:

```bash
cd pulselink-rs
./scripts/sync-vectors.sh
git diff --exit-code
```

Gradle reads the canonical files as test resources. The .NET test project copies them to the test
output directory. Zig reads them at test time. The GATT runners all use `scenarios/gatt.json`
directly or through their test resources.

Do not fabricate vectors for a protocol that has not been implemented and verified.
