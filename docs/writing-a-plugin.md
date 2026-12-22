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

A JPEG file's pixels may be missing: this build doesn't decode JPEG pixels. Formats that need an optional codec library are also missing pixels when the library isn't installed. In those cases `pixels` is `nil`. For a still image, ForensicLens reports your detector as not applicable without calling it.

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

The calibration fields (`family`, `reliability`, `scoreCeiling`, `localizes`) are described in the second half of this guide.
