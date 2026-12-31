# Writing a ForensicLens Plugin

This guide shows how to add a detector to ForensicLens without changing ForensicLens itself. A plugin is a shared library plus a JSON manifest. You write it, drop it in a plugins directory, and its detectors run next to the built-in checks:
- for images, video frames, audio, or any mix of them;
- with their findings in the same reports, confidence score, narrative and timeline.

The complete working example used throughout is [`Examples/FlatRegionsPlugin`](../Examples/FlatRegionsPlugin). This guide covers plugin API **version 1**.

Contents:

1. [How a plugin fits in](#1-how-a-plugin-fits-in)
2. [Setting up the package](#2-setting-up-the-package)
3. [Writing a detector](#3-writing-a-detector)
4. [What a detector gets: `PluginInput`](#4-what-a-detector-gets-plugininput)
5. [What a detector returns: `PluginFinding`](#5-what-a-detector-returns-pluginfinding)
6. [The entry point](#6-the-entry-point)
7. [The manifest](#7-the-manifest)
8. [Calibration: how much your findings count](#8-calibration-how-much-your-findings-count)
9. [Building, installing and running](#9-building-installing-and-running)
10. [Timeouts, crashes and isolation](#10-timeouts-crashes-and-isolation)
11. [Testing a plugin](#11-testing-a-plugin)
12. [Versioning](#12-versioning)
13. [Security: what a plugin can do](#13-security-what-a-plugin-can-do)
14. [Why a shared library and not a SwiftPM plugin](#14-why-a-shared-library-and-not-a-swiftpm-plugin)
15. [Troubleshooting](#15-troubleshooting)

## 1. How a plugin fits in

```
~/.forensiclens/plugins/
└── flatregions/                         one folder per plugin
    ├── forensiclens-plugin.json         the manifest: read and checked first
    └── libExampleFlatRegionsPlugin.dylib   (.so on Linux)
```

When a run starts, ForensicLens does the following:

1. It finds the plugins directory and reads each manifest. It validates the manifest completely, including the API version, before touching the library.
2. It loads each library and asks it which API version it was built for and which detectors it provides. Both must match the manifest.
3. It calls the detectors on each input of the kinds they declare. By default each call runs in a separate helper process, with a timeout.
4. It checks and bounds every finding. It then treats the finding exactly like a built-in check's. The manifest supplies the wording the narrative uses and the calibration the confidence score uses.

Anything that goes wrong is logged with a reason, and that plugin or detector is skipped. This includes a malformed manifest, an incompatible API version, a library that won't load, a crash or a hang. Analysis always carries on.

## 2. Setting up the package

A plugin depends on one library, `ForensicLensPluginAPI`. It contains only the plugin-facing types, plus a small C module that defines the boundary. A plugin never links the ForensicLens engine.

In a package of your own:

```swift
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AcmeDetectors",
    platforms: [.macOS(.v12)],
    products: [
        // A dynamic library: this is the file that goes in the plugins directory.
        .library(name: "AcmeDetectors", type: .dynamic, targets: ["AcmeDetectors"])
    ],
    dependencies: [
        .package(url: "https://github.com/Deipedra34/ForensicLens.git", from: "3.5.0")
    ],
    targets: [
        .target(name: "AcmeDetectors", dependencies: [
            .product(name: "ForensicLensPluginAPI", package: "ForensicLens")
        ])
    ]
)
```

SwiftPM resolves the whole ForensicLens package graph, but it builds only `ForensicLensPluginAPI` and the small C module under it.

`swift build -c release` produces `.build/release/libAcmeDetectors.dylib` (or `.so`). The library's base name, `AcmeDetectors`, is what the manifest's `library` field holds.

Build the plugin with the same Swift compiler as the ForensicLens it will run in. The boundary between the two is plain C, so a mismatch can't corrupt anything. But the plugin carries its own copy of the Swift runtime libraries it links, and one built by a much older or newer toolchain may fail to load.

## 3. Writing a detector

A detector is a type conforming to `ForensicDetector`:

```swift
import ForensicLensPluginAPI

struct FlatRegions: ForensicDetector {
    let identifier = "example.flatregions"
    let inputKinds: Set<PluginInputKind> = [.image, .video]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        guard let pixels = input.pixels else {
            return .notApplicable(identifier, reason: "No decoded pixels were provided")
        }
        // ... measure something ...
        return PluginFinding(analyzerID: identifier, score: 62, summary: "9 of 64 blocks (14.1%) have no texture at all.",
                             indicators: [PluginIndicator(message: "Untextured 16x16 blocks.", weight: 62,
                                                          regions: [PluginRegion(x: 32, y: 32, width: 48, height: 16)])])
    }
}
```

- **`identifier`** must be lowercase letters, digits, `.`, `-` and `_`, at most 64 characters. It must be namespaced with a dot (`acme.overexposure`, not `overexposure`). It can't be a built-in check's identifier (`ela`, `clone`, `prnu`, `gop`, `audiosplice`, and so on). Users run, list and disable the detector by this identifier, so keep it stable across releases.
- **`inputKinds`** says what the detector is called for:
  - `.image`: still images;
  - `.video`: each frame sampled from a video;
  - `.audio`: an audio file's track, or a video's soundtrack.

  It must match the manifest.
- **`analyze`** is called once per input. It may be called from any thread, and possibly in a fresh process each time. Keep it free of shared mutable state, and don't rely on anything surviving between calls.
- **Throwing** marks the detector as having failed on that input, with the error's description as the reason. That's the right response to "something went wrong". A failed check is neither evidence for manipulation nor against it, and the rest of the analysis carries on.

## 4. What a detector gets: `PluginInput`

| Property | For | Contents |
|---|---|---|
| `kind` | all | `.image`, `.video` or `.audio`: which of your `inputKinds` this call is for. |
| `pixels` | image, video | `PluginPixels`: `width`, `height`, `channels` (1 for grayscale, 3 for RGB), and `bytes`, 8 bits per channel, rows top to bottom, channels interleaved. `value(x:y:channel:)` and `luma(x:y:)` read one pixel and return 0 outside the image. |
| `audio` | audio | `PluginAudio`: `sampleRate` and `samples`, mono `Float`s in -1...1. Multichannel tracks are mixed down first, as for the built-in audio checks. Long tracks are cut to `audio.maximumDuration`, ten minutes by default. |
| `metadata` | all | Facts about the input as text. For images: `format`. For audio: `format`, `codec`, `channels`, `originalSampleRate`, and when known `bitRate` and `encoder`. Never rely on a key being present. |

Images are always given whole, never tile by tile, whatever the tiling settings are. Image size is limited only by memory. If your detector is expensive, scale its work to the image, or return `.notAssessed` above a size you can handle.

Since 3.7 your detector gets decoded pixels for JPEG and PNG files as well as BMP and PPM/PGM: 8-bit, one channel for grayscale and three (RGB) otherwise, in stored orientation (the EXIF orientation is not applied), with any PNG alpha dropped. Pixels can still be missing: for a JPEG variant ForensicLens doesn't decode (CMYK, 12-bit, lossless or arithmetic-coded), for any JPEG when the user sets `decoding.jpegPixels: false`, and for HEIF/HEIC or WebP when libheif or libwebp isn't installed. In those cases `pixels` is `nil`. For a still image, ForensicLens reports your detector as not applicable without calling it.

## 5. What a detector returns: `PluginFinding`

A finding has the same shape as a built-in check's. It carries `analyzerID`, which must be your `identifier`, plus `score`, `summary` and `indicators`.

- **`score`** runs from 0 (nothing found) to the `scoreCeiling` your manifest declares, at most 100. Values outside 0–100 are clamped. Keep it at or under your ceiling: the confidence score divides by the ceiling to put your detector on the same scale as the built-in ones.
- **`summary`** is one or two sentences for the report, at most 1000 characters.
- **`indicators`** are the individual observations, at most 200. Each has:
  - a `message`;
  - a `weight` (0–100: how much this observation counts);
  - optionally `regions` (`PluginRegion(x:y:width:height:)`, in the pixels you were given);
  - optionally `timeRanges` (`PluginTimeRange(start:end:)`, in seconds from the start of the track).

  Regions are drawn in the HTML report and named in the narrative ("in the upper left"). Time ranges place the finding on the video or audio timeline. Each indicator can carry at most 500 regions or time ranges.

Three helpers cover the cases where nothing is flagged:

| Helper | Use it when | Counted as |
|---|---|---|
| `.clean(id, summary:)` | You examined the input and found nothing. | Evidence the input is untouched, as for a built-in check. |
| `.notApplicable(id, reason:)` | The input is out of scope: too small, the wrong kind of content, missing data. The summary becomes "*reason*; not applicable." | Neither for nor against. Leaves the "checks that could examine this" count. |
| `.notAssessed(id, reason:)` | You could have examined it, but couldn't reach a conclusion, for example because the whole image is uniform. The summary becomes "Not assessed: *reason*." | Neither for nor against. |

Use these helpers rather than writing those phrases yourself: report classification relies on their exact wording.

Whatever a plugin returns is bounded before it reaches a report:
- the identifier is forced to the detector that was asked;
- scores and weights are clamped;
- text and lists are truncated to the limits above.

A misbehaving plugin can't flood a report or pass itself off as another detector.

## 6. The entry point

The library exports exactly one C function, `forensiclens_plugin_v1`, that registers the plugin's detectors:

```swift
@_cdecl("forensiclens_plugin_v1")
public func forensiclensPluginV1() -> UnsafeRawPointer {
    PluginExport.register([FlatRegions(), Clipping()])
}
```

`PluginExport.register` builds the function table ForensicLens calls through:
- the plugin API version the library was compiled against;
- a function describing the detectors;
- a function running one;
- a function freeing what it returned.

Inputs and findings cross that boundary as bytes: a small JSON header, then the raw pixels or samples. You never handle the encoding: `PluginExport` decodes each request into a `PluginInput`, calls your detector, and encodes its `PluginFinding` or error.

## 7. The manifest

`forensiclens-plugin.json` sits next to the library. ForensicLens reads it, and refuses the plugin if anything in it is wrong, before it loads any code. The example's manifest:

```json
{
  "manifestVersion": 1,
  "identifier": "com.example.flatregions",
  "name": "Flat Regions (example)",
  "version": "1.0.0",
  "author": "ForensicLens examples",
  "apiVersion": 1,
  "library": "ExampleFlatRegionsPlugin",
  "description": "An example plugin: finds untextured blocks in images and video frames, and clipped stretches in audio.",
  "detectors": [
    {
      "id": "example.flatregions",
      "name": "the flat-region check (example plugin)",
      "inputs": ["image", "video"],
      "looksFor": "looks for blocks with no texture at all, which a camera's sensor noise never leaves behind",
      "flagMeaning": "Part of the image is perfectly uniform, as a solid-color fill, a heavy retouch, or a pasted graphic would be.",
      "caveat": "Heavily compressed or denoised images, and graphics, can be flat without any editing; ...",
      "family": "sensorNoise",
      "reliability": 0.35,
      "scoreCeiling": 70,
      "localizes": true
    }
  ]
}
```

| Field | Required | Rules |
|---|:---:|---|
| `manifestVersion` | yes | `1`: the format of this file. |
| `identifier` | yes | The plugin's own identifier: same character rules as a detector's, at most 64 characters, unique among installed plugins. |
| `name`, `author` | yes | Shown in logs and in `forensiclens-cli detectors`. |
| `version` | yes | Your plugin's version, without spaces, for example `1.0.0`. |
| `apiVersion` | yes | The plugin API version you built against: `1`. A version this ForensicLens doesn't support skips the plugin with a log line saying which versions it does support. |
| `library` | yes | The library's base name: `AcmeDetectors` for `libAcmeDetectors.dylib` or `.so`. No paths. The file must be inside the plugin's folder; a symbolic link pointing outside it is refused. |
| `description` | no | One line about the plugin. |
| `detectors` | yes | 1 to 32 detectors, each matching one the library registers, with the same `inputs`. |

Each detector's text fields are what the narrative says about it. Each must be non-empty and at most 500 characters. Write them to read naturally in place:

- **`name`** is used mid-sentence. Start it lowercase with an article: "the flat-region check" reads as "*The flat-region check* found a moderate signal."
- **`looksFor`** completes "*name* …": "looks for blocks with no texture at all".
- **`flagMeaning`** is a full sentence on what a flag means.
- **`caveat`** is a full sentence on innocent causes, shown when your detector's finding is one the reader should weigh carefully.

The calibration fields (`family`, `reliability`, `scoreCeiling`, `localizes`) are described next.

## 8. Calibration: how much your findings count

The calibrated confidence weighs each detector's finding by how far it can be trusted. These four manifest fields describe your detector to it:

| Field | Default | Meaning |
|---|---|---|
| `family` | `other` | The kind of trace the detector reads. Detectors in the same family aren't independent: two sensor-noise checks agreeing is one piece of evidence, not two. Families are `compressionHistory`, `sensorNoise`, `demosaicing`, `duplication`, `metadata`, `thumbnail`, `generation`, `encodingStructure`, `audioWaveform`, `audioNoise` and `other`. Pick the one your detector actually measures. |
| `reliability` | `0.5` | From 0.05 to 1: how much your strongest possible finding counts on its own. For comparison, the built-in values are clone detection 0.95, PRNU 0.8, ELA 0.6, and the noise-level check 0.4. If your detector has common innocent causes, keep this low. It can still raise the confidence alongside other checks, but it can't carry a verdict alone. |
| `scoreCeiling` | `100` | The highest score your detector can produce. Scores are divided by it, so a detector that tops out at 70 isn't read as only 70% sure. Never return more. |
| `localizes` | `false` | Whether your regions point at a specific part of the image. Only localizing detectors take part in region agreement, where two checks flagging the same area corroborate each other, and only their regions are named in the narrative. |

These numbers are the plugin author's claims. ForensicLens can't check them, and anyone reading a report should know where a detector came from. `forensiclens-cli detectors` lists every detector's source, and the JSON report's technical appendix shows each detector's reliability.

## 9. Building, installing and running

```bash
swift build -c release
mkdir -p ~/.forensiclens/plugins/acme
cp forensiclens-plugin.json .build/release/libAcmeDetectors.dylib ~/.forensiclens/plugins/acme/
forensiclens-cli detectors
```

ForensicLens looks for plugins in the first of these that is set:
1. `--plugins <dir>` on the command line;
2. `plugins.directory` in `forensiclens.yaml`;
3. the `FORENSICLENS_PLUGINS` environment variable;
4. `~/.forensiclens/plugins`, if that directory exists.

Each subdirectory with a `forensiclens-plugin.json` is one plugin. Hidden folders and stray files are ignored.

When it loads, each run logs a line per plugin to stderr. Stdout stays clean for `--json`.

```
Plugin loaded: Acme Detectors 1.0.0 by Acme -- acme.overexposure
Plugin skipped: acme-old: it targets plugin API version 2, but this version of ForensicLens supports 1; the plugin needs an update (or ForensicLens does)
```

Then:

```bash
forensiclens-cli report photo.png                     # your detector runs with the built-in checks
forensiclens-cli acme.overexposure photo.png --json   # only yours
forensiclens-cli report clip.mp4 --disable acme.overexposure
forensiclens-cli report photo.png --no-plugins        # built-in checks only
```

A detector can also be turned off for every run with `plugins.disabled: [acme.overexposure]`. It still loads and is listed, but doesn't run.

## 10. Timeouts, crashes and isolation

`plugins.isolation` decides where your code runs:

- **`process`** (the default): each call runs in `forensiclens-plugin-host`, a small helper installed next to `forensiclens-cli`. It loads your library, runs one detector on one input, prints the result, and exits.
  - **Timeout.** A call that takes longer than `plugins.timeout` seconds (default 30, range 1–3600) is terminated. If it doesn't stop, it's killed.
  - **Crash.** If your code crashes, only the helper dies.

  In both cases the detector's finding says what happened, and the plugin isn't called again for the rest of the run. Each call starts a process, which costs a few milliseconds. That's negligible next to analyzing an image, but it adds up over many short audio tracks.
- **`in-process`**: calls go straight into the library loaded into ForensicLens. It's faster, but a crash takes ForensicLens down too. A call that times out is abandoned, not stopped, since a thread can't be killed safely. Its result is ignored and the plugin is skipped, but the thread runs on until it finishes. Use this only for plugins you've tested well.

Make `analyze` return in seconds, not minutes, for typical inputs. When a full analysis would take too long, return `.notAssessed` instead of hanging.

## 11. Testing a plugin

Test your detectors as ordinary Swift: construct a `PluginInput`, call `analyze`, and check the finding.

```swift
import XCTest
import ForensicLensPluginAPI
@testable import AcmeDetectors

final class OverexposureTests: XCTestCase {
    func testABlownOutImageIsFlagged() throws {
        let white = PluginPixels(width: 64, height: 64, channels: 3, bytes: [UInt8](repeating: 255, count: 64 * 64 * 3))
        let finding = try Overexposure().analyze(PluginInput(kind: .image, pixels: white))
        XCTAssertGreaterThan(finding.score, 0)
    }
}
```

To test the whole path, including the manifest, the library and the boundary, install the plugin into a temporary directory and run `forensiclens-cli detectors --plugins <dir>`. Then run a single-detector command on a sample file. A manifest problem, a mismatch between manifest and library, or a crash shows up there with a reason.

ForensicLens's own tests do exactly this with the example plugin, and with a test plugin whose detectors hang, crash and throw on purpose. See `PluginIntegrationTests`, `PluginIsolationTests` and `PluginCLITests` under `Tests/ForensicLensTests`.

## 12. Versioning

Two version numbers matter, and they're independent:

- **`apiVersion`**: the plugin API. It covers the boundary's function table, the request and response encoding, and the meaning of `PluginInput` and `PluginFinding`. It changes only when that contract does. ForensicLens accepts the versions it supports (this release: `1`), checks the manifest's claim before loading, and checks it again against what the library reports. A plugin built for a version it doesn't support is skipped, never loaded "and hoped for the best".
- **`version`**: your plugin's own release, for people and logs.

The API version is a promise about the boundary, not about everything behind it. A large internal refactor of ForensicLens could still change something a plugin relies on implicitly. Examples are which metadata keys are set, how big the sampled frames are, or how scores are weighed. Watch the changelog when upgrading, and rebuild against the new `ForensicLensPluginAPI`.

## 13. Security: what a plugin can do

**Plugins are not sandboxed.** A plugin is native code running with the same privileges as ForensicLens:
- it can read and write your files;
- it can use the network;
- it can start programs.

This is true in the helper process too. Process isolation protects ForensicLens from a plugin's *crashes and hangs*, not from what its code deliberately does. The timeout bounds how long a call takes, not what it does in that time.

So:

- Install plugins only from sources you trust, as you would any other program. Review the code if you can, and build it yourself.
- Don't run untrusted plugins on a machine that holds sensitive evidence or credentials.
- The manifest is checked before any code loads, so a malformed or mismatched plugin never runs at all. But a well-formed manifest says nothing about whether the code behind it is benign.
- Findings are bounded and labeled with their source, but a plugin can still report whatever it likes. Treat a detector you can't vouch for accordingly, and keep its `reliability` honest if you write one.

## 14. Why a shared library and not a SwiftPM plugin

**SwiftPM "plugins" are the wrong tool.** They are build tools and command plugins: they run while a package is being built, to generate code or run a command. They can't add code to an already-built program. A detector compiled in through SwiftPM would need a rebuild of ForensicLens per plugin, which is just a fork.

**Swift's own runtime loading isn't viable either.** Loading a library and calling into it with Swift types would need a stable Swift ABI for ForensicLens's own types. Those types are compiled without library evolution, so their layout isn't stable from one build to the next. Two copies of a module, one in ForensicLens and one in a plugin, would also give two incompatible versions of every type.

**So the boundary is plain C.** The plugin exports one `@_cdecl` function. It returns a table of C function pointers carrying the API version. Data crosses as bytes: JSON for structure, raw bytes for pixels and samples. ForensicLens loads the library with `dlopen`, which works the same on macOS and Linux. On top of that sit the manifest checked before loading, the version checked twice, and the separate process per call. Together they make a broken or mismatched plugin a log line rather than a crash. Libraries are never unloaded: unloading Swift code that may still have live metadata or threads isn't safe.

Windows isn't supported, and neither is the WebAssembly demo, which can't load native code.

## 15. Troubleshooting

| Log line says | What to do |
|---|---|
| `no forensiclens-plugin.json in it` | The folder holds no manifest. Each plugin needs its own subfolder with the manifest at its top level. |
| `the manifest isn't valid JSON for a plugin manifest: ...` | The reason names the field, for example `the required field "author" is missing` or `detectors[0].inputs has the wrong type`. |
| `it targets plugin API version N, but ... supports M` | Rebuild against the `ForensicLensPluginAPI` of the ForensicLens you run, and update `apiVersion`. |
| `its library libAcmeDetectors.dylib isn't next to the manifest` | Copy the built file next to the manifest, and check `library`: a base name like `AcmeDetectors`, not `libAcmeDetectors.dylib`. |
| `its library ... is a link to a file outside the plugin's directory` | Copy the library into the plugin's folder instead of linking to it. |
| `its library couldn't be loaded: ...` | The reason comes from the system loader: a wrong architecture, a missing dependency, or a toolchain mismatch. |
| `its library doesn't export forensiclens_plugin_v1` | The `@_cdecl("forensiclens_plugin_v1")` function is missing, or the library product isn't `.dynamic`. |
| `its manifest says plugin API version N, but its library was built for version M` | The manifest's `apiVersion` doesn't match the `ForensicLensPluginAPI` the library was built with. |
| `its library and manifest disagree about its detectors: ...` | The detectors registered in code and those listed in the manifest differ, in identifiers or inputs. |
| `plugins can't be run in a separate process: ...` | `forensiclens-plugin-host` isn't next to `forensiclens-cli`. Install it there, set `FORENSICLENS_PLUGIN_HOST` to its path, or set `plugins.isolation: in-process`. |
| A finding says `Could not run ... didn't finish within 30 s` | Make the detector faster, return `.notAssessed` for inputs too big to handle, or raise `plugins.timeout`. |
