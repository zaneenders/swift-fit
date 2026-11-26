# SwiftFit

A Swift 6 library for reading and writing [Garmin FIT](https://developer.garmin.com/fit/protocol/) activity files.

## Packages

| Target | Description |
|--------|-------------|
| `SwiftFit` | Low-level FIT decoder, writer, CRC, and profile constants |
| `SwiftFitActivity` | Higher-level activity parsing and encoding |

## Usage

```swift
import Foundation
import SwiftFit
import SwiftFitActivity

let data = try Data(contentsOf: fitURL)
let summary = FITActivityParser.parse(try FITFile(data: data))
let laps = summary.laps
let developerFields = summary.file.developerFieldDefinitions
```

To write an activity, supply recorded points and measured lap durations. The encoder calculates session and activity totals from the laps. FIT timestamps count seconds since the FIT epoch. Durations use milliseconds, including subsecond precision.

```swift
let start: UInt32 = 1_000_000_000
let point = FITTrackPoint(lat: 40.76, lon: -111.89, altitudeMeters: 1300,
                          heartRate: 140, speedMps: 3.5, distanceMeters: 35, timestamp: start + 10)
let lap = FITActivityLap(startTime: start, endTime: start + 10,
                         elapsedMilliseconds: 10_000, timerMilliseconds: 10_000,
                         distanceMeters: 35, points: [point])
let run = FITActivitySession(sport: .running, laps: [lap])
let bytesToSave = try FITActivityEncoder.encode(sessions: [run])
```

Pass one session per sport or transition and its laps in chronological order. Gaps between laps in the same session count toward elapsed time. Timer time is the sum of the measured lap timers. Each record requires a timestamp and at least one measurement. Pass `localTimestamp` when the local wall-clock time at the end of the activity is known. The encoder emits start and stop events for continuous sessions. For paused sessions it writes the supplied timer duration and leaves the precise pause times unspecified.

### Decode options

```swift
var options = FITDecodeOptions()
options.validateFileCRC = true
options.validateHeaderCRC = true
options.strictDefinitions = true

let fit = try FITFile(data: data, options: options)
```

By default, `fileCRCValid` and `headerCRCValid` report checksum status. Set the matching validation flags to throw on mismatches. `headerCRCValid` is `nil` for a 12-byte header or a zero header CRC.

For a chained stream, use `FITFile.decodeChain(bytes:options:)`. It returns separate files with their own definitions, timestamps, developer IDs and checksums. Pass an individual `FITFile` to `FITActivityParser.parse(_:)` to inspect its activity data.

Use `FITFile(span:options:)` or `FITFile.decodeChain(span:options:)` for a borrowed `Span<UInt8>`. Decoded messages own their field values. When a device records a numeric field with a partial element, SwiftFit preserves its declared base type and exposes the payload as individual `.byte` values in wire order.

### Writing numeric arrays

Pass one `.array` per field, with one scalar of the declared base type or `.invalid` per element. For example, two heart rate variability intervals occupy four bytes.

```swift
var writer = FITWriter()
let hrv = try writer.define(globalMessageNumber: 78, fields: [(0, 4, .uint16)])
try writer.write(localType: hrv, values: [.array([.uint16(800), .uint16(810)])])
```

### Migrating existing callers

- Replace `encode(summary)` with `encode(sessions:)` when creating an activity. A parsed summary exposes the original decoded messages through `file`, including session, lap and sensor fields. Keep the original bytes for a byte-for-byte copy.
- `FITWriter()` writes protocol 2.0. Select `FITWriter(protocolVersion: .v1)` at construction for older readers. Both `finish()` and `finishData()` now throw.
- Native field accessors look up native fields. Use `developerField(number:developerDataIndex:)` for developer data. Developer IDs are optional byte arrays. String accessors preserve recorded whitespace.
- `FITGlobalMessage.fieldDescription` and `FITFieldDescriptionField` use the Garmin names for message 206. Sport and subsport values preserve unrecognized raw codes.
- For files written with timestamp compression by older SwiftFit versions, set `useLegacySwiftFitCompressedLayout` on the decode options. Standard FIT files use the default layout.

## Supported protocol features

- 12- and 14-byte headers with optional header CRC validation
- Definition and data messages, including reuse of local numbers via `define(globalMessageNumber:localType:fields:developerFields:)`
- Compressed timestamp headers (read and write)
- Packed record speed and cumulative distance in activity summaries
- Developer field payloads in definitions
- `developer_data_id` (207) and `field_description` (206) message parsing
- Little-endian architecture (read and write)
- Big-endian architecture (read)

## Requirements

- macOS 13+
- Swift 6.4+

## Development

```bash
export PATH="$HOME/.swiftly/bin:$PATH"
swift build
swift test
```

The package builds with strict Swift 6 language mode, strict memory safety, and warnings treated as errors.

### WebAssembly

CI cross-compiles both library targets with Embedded Swift for `wasm32-unknown-wasip1`, matching browser-oriented consumers such as SwiftWasm's JavaScriptKit. To run the same check locally, install the WebAssembly SDK matching your Swift toolchain and build the targets explicitly:

```bash
swift sdk install <matching-wasm-sdk-artifactbundle-url> --checksum <checksum>
swift build -c release --swift-sdk <installed-wasm-sdk-id>-embedded --target SwiftFit
swift build -c release --swift-sdk <installed-wasm-sdk-id>-embedded --target SwiftFitActivity
```

The host Swift compiler and WebAssembly SDK must have matching versions. CI also links a consumer of both libraries and runs a compressed activity round-trip using Node’s WASI runtime. See [the smoke test](Tests/WasmSmoke/Sources/WasmSmoke/main.swift).

## Testing

The native unit tests run offline. The separate compatibility suite downloads pinned public FIT files and Garmin’s C reference decoder into a temporary directory. It compares message order and raw measurements against Garmin’s Python SDK, then checks normal and compressed SwiftFit exports. Run it with Python 3 and a C compiler.

```sh
python3 -m venv .build/fit-reference
.build/fit-reference/bin/pip install garmin-fit-sdk==21.222.0
.build/fit-reference/bin/python Scripts/generate_profile.py --check
.build/fit-reference/bin/python Scripts/test_interop.py
```

The profile generator writes the supported field constants when run without `--check`. The test inputs come from [Garmin’s FIT SDK tools](https://github.com/garmin/fit-sdk-tools/tree/main/examples), [the Go FIT corpus](https://github.com/muktihari/fit/tree/main/testdata), and [python-fitparse’s device fixtures](https://github.com/dtcooper/python-fitparse/tree/master/tests/files).

To measure native test coverage, use the commands below.

**macOS**
```bash
export PATH="$HOME/.swiftly/bin:$PATH"
swift test --enable-code-coverage
PROFDATA=$(find .build -name '*.profdata' -print -quit)
BIN=$(find .build -name 'SwiftFitPackageTests' -type f -not -path '*.dSYM*' -print -quit)
xcrun llvm-cov report "$BIN" --instr-profile="$PROFDATA" --ignore-filename-regex='(\.build/|Tests/)'
```

**Linux**
```bash
swift test --enable-code-coverage
PROFDATA=$(find .build -name '*.profdata' -print -quit)
BIN=$(find .build -name 'SwiftFitPackageTests.xctest' -type f -print -quit)
llvm-cov report "$BIN" --instr-profile="$PROFDATA" --ignore-filename-regex='(\.build/|Tests/)'
```

## License

See repository license.
