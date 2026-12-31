<p align="center">
  <a href="https://github.com/Deipedra34/ForensicLens/actions/workflows/tests.yml"><img src="https://github.com/Deipedra34/ForensicLens/actions/workflows/tests.yml/badge.svg" alt="Build Status"></a>
  <a href="https://codecov.io/gh/Deipedra34/ForensicLens"><img src="https://codecov.io/gh/Deipedra34/ForensicLens/branch/main/graph/badge.svg" alt="Code Coverage"></a>
  <a href="https://swiftpackageindex.com/Deipedra34/ForensicLens"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDeipedra34%2FForensicLens%2Fbadge%3Ftype%3Dswift-versions" alt="Swift Versions"></a>
  <a href="https://swiftpackageindex.com/Deipedra34/ForensicLens"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDeipedra34%2FForensicLens%2Fbadge%3Ftype%3Dplatforms" alt="Platforms"></a>
</p>

<p align="center">
  <img src="docs/banner.svg" alt="ForensicLens — image manipulation detection, built with Swift" width="100%">
</p>

# ForensicLens

A Swift library and CLI for spotting signs of digital manipulation in still images. It runs eight independent forensic techniques (Error Level Analysis, EXIF/metadata inconsistency checks, copy-move/clone detection, double JPEG compression detection, PRNU sensor-noise analysis, CFA demosaicing consistency, JPEG ghost detection, and EXIF thumbnail consistency), plus a check for statistical signals consistent with a fully AI-generated image and a fast noise-level consistency pre-check, and rolls the results into a single 0-100 suspicion score plus an itemized, human-readable report.

Pure Swift and C, no Apple-only frameworks. Builds and tests on macOS and Linux. Decodes JPEG (baseline and progressive) and PNG in pure Swift, BMP and PPM/PGM natively, and HEIF/HEIC (the iPhone default) and WebP through libheif and libwebp when they're installed. See [Supported Formats](#supported-formats). Video files (MP4, MOV, MKV, WebM, AVI, MPEG-TS, ...) are analyzed too, frame by frame and across frames, and so are audio files (WAV, MP3, AAC/M4A, FLAC, Ogg, ...) and videos' soundtracks, when FFmpeg is installed. See [Video Forensics](#video-forensics) and [Audio Forensics](#audio-forensics).

> **Changed in 3.7: JPEG files are now fully analyzed.** Before 3.7, ForensicLens couldn't decode JPEG pixels, so a JPEG got only its EXIF metadata and thumbnail checked, and every pixel detector skipped it. Now JPEG pixels are decoded and every detector runs on them. **The score of the same JPEG will change** -- usually upward, since several more detectors weigh in -- so a `--fail-threshold` check (in CI, the GitHub Action, or the pre-commit hook) that passed on a JPEG may now fail. Set `decoding.jpegPixels: false` in `forensiclens.yaml` to get the old metadata-only analysis back (see the [configuration reference](#configuration-reference-forensiclensyaml)). The detectors' thresholds were developed on synthetic images, and no accuracy figure for JPEG input has been measured; see [Supported Formats](#supported-formats) for what decodes and the limitations.

## Why eight techniques instead of one

None of these methods are conclusive on their own, and each one is blind to a different kind of edit.

- **ELA** catches localized edits in a JPEG's compression history: a pasted patch that hasn't been through the same recompression as everything around it. It has nothing to say about a clean copy-move that happened within a single compression pass, though.
- **Metadata analysis** catches evidence left behind by an editing tool or an impossible timestamp, but a careful edit that strips or fakes EXIF just sails right through it.
- **Clone detection** catches duplicated regions no matter what the compression history looks like -- including a copied patch that was rotated or rescaled before being pasted back -- but it's blind to edits that don't involve copying part of the same image.
- **Double compression detection** catches whether the file was JPEG-compressed *twice* -- the fingerprint left by opening an already-compressed photo, editing it, and saving it again -- even when the edit itself was a clean, precisely-aligned copy-move that leaves ELA and clone detection with nothing unusual to see. It has nothing to say about a first-generation, once-compressed original, edited or not.
- **PRNU sensor-noise analysis** catches a region whose sensor noise doesn't match the rest of the frame: a patch spliced in from another photo, or one that was smoothed, resampled, or generated. Given reference images from a camera, it can also check whether the photo carries that camera's sensor fingerprint at all. It works on uncompressed or lightly compressed images near native resolution, and has little to say about heavily recompressed, resized, or social-media copies.
- **CFA demosaicing consistency** catches a region that lacks the period-2 interpolation pattern a Bayer-sensor camera leaves in every color channel, or carries it on a misaligned grid: typical of a patch spliced from another source, rendered, generated, or resampled. Like PRNU, it needs images close to the camera's own output. Recompression, resizing, and phone computational-photography pipelines weaken or remove the pattern, so it's a supporting signal, never a verdict on its own.

- **JPEG ghost detection** catches a region that was JPEG-compressed at a different quality than the rest of the image, typically a patch spliced in from another JPEG. ELA shows that a region's error level differs, and double-compression detection says whether the whole image was saved twice; this names the region and the quality it came from. It needs JPEG-derived pixels and reports "not applicable" on anything else.
- **EXIF thumbnail consistency** catches a JPEG whose main image no longer matches the small preview the camera embedded at capture, or has a different shape. That happens when an editor changed the picture but carried the old EXIF block along, or the file was assembled from two sources. It needs a file that still has its camera thumbnail, and many don't.

All eight assume a real photo that may have been edited. One more check asks whether there's a real photo underneath at all:

- **AI-generated image signals** look for two classical statistical traces of GAN/diffusion generation: periodic spectral peaks left by upsampling layers, and the absence of camera sensor noise anywhere in the frame. By default both must agree before it scores. It's not a trained classifier, it misses many generated images, and it reports signals rather than verdicts. See [AI-Generated Image Detection](#ai-generated-image-detection).

One more is about speed rather than a new kind of evidence:

- **Noise-level consistency** catches a region with noticeably less noise than the rest of the image (smoothed, denoised, rendered, or from a cleaner source) or more (from a noisier source, or with added noise), and says which. It only measures how much noise each block has, not PRNU's sensor-specific pattern, so it's an order of magnitude cheaper than PRNU and suitable to run first, or to leave on when the heavier detectors are off. It's also more prone to false positives, because noise legitimately varies with brightness and texture. See [Noise-Level Consistency Check](#noise-level-consistency-check).

Run all eight and combine the results, and you catch a wider range of edits than any single technique would on its own. That's the whole point of `SuspicionScorer`.

## Architecture

```mermaid
flowchart TB
    subgraph Input
        File[Image file bytes]
    end

    subgraph CStbImage["CStbImage (C)"]
        Decode[BMP / PPM / PGM decoders]
    end

    subgraph ImageDecoding["ImageDecoding (Swift)"]
        PixelBuffer[PixelBuffer]
        ImageData[ImageData]
    end

    subgraph ForensicLens["ForensicLens"]
        Analyzer["Analyzer protocol"]
        ELA[ELAAnalyzer]
        Meta[MetadataAnalyzer]
        Clone[CloneDetectionAnalyzer]
        DoubleComp[DoubleCompressionAnalyzer]
        PRNU[PRNUAnalyzer]
        CFA[CFAAnalyzer]
        Ghost[JPEGGhostAnalyzer]
        Thumb[ThumbnailConsistencyAnalyzer]
        AIGen[AIGeneratedImageAnalyzer]
        Noise[NoiseLevelAnalyzer]
        Scorer[SuspicionScorer]
        Config[ForensicLensConfig]
    end

    subgraph Output
        Report[ForensicReport]
    end

    subgraph HTMLReporting["HTMLReporting"]
        HTML[HTMLReportGenerator]
    end

    File --> Decode
    Decode --> PixelBuffer
    File --> ImageData
    PixelBuffer --> ImageData
    ImageData --> ELA
    ImageData --> Meta
    ImageData --> Clone
    ImageData --> DoubleComp
    ImageData --> PRNU
    ImageData --> CFA
    ImageData --> Ghost
    ImageData --> Thumb
    ImageData --> AIGen
    ImageData --> Noise
    Analyzer -.conforms.-> ELA
    Analyzer -.conforms.-> Meta
    Analyzer -.conforms.-> Clone
    Analyzer -.conforms.-> DoubleComp
    Analyzer -.conforms.-> PRNU
    Analyzer -.conforms.-> CFA
    Analyzer -.conforms.-> Ghost
    Analyzer -.conforms.-> Thumb
    Analyzer -.conforms.-> AIGen
    Analyzer -.conforms.-> Noise
    Config --> ELA
    Config --> Meta
    Config --> Clone
    Config --> DoubleComp
    Config --> PRNU
    Config --> CFA
    Config --> Ghost
    Config --> Thumb
    Config --> AIGen
    Config --> Noise
    ELA --> Scorer
    Meta --> Scorer
    Clone --> Scorer
    DoubleComp --> Scorer
    PRNU --> Scorer
    CFA --> Scorer
    Ghost --> Scorer
    Thumb --> Scorer
    AIGen --> Scorer
    Noise --> Scorer
    Scorer --> Report
    Report --> HTML
    ImageData --> HTML
```

The rule that keeps this modular: **`CStbImage` is the only place C code lives, and `ImageDecoding` is the only module allowed to import it.** Everything above `ImageDecoding` (every analyzer, the scorer, the CLI) works exclusively with the plain-Swift `PixelBuffer` / `ImageData` types and never sees a C pointer. Swapping in a real JPEG decoder later, or adding PNG support, means touching `ImageDecoding` and nothing else.

Analyzers themselves are pluggable through the `Analyzer` protocol. `ForensicLensEngine` doesn't know about `ELAAnalyzer` or `CloneDetectionAnalyzer` by name; it just runs whatever's in its analyzer list and enabled in config. Adding another analyzer is just a matter of conforming to the protocol and registering it.

Above a configurable size threshold, `ForensicLensEngine` routes an image through `Sources/ForensicLens/Tiling` before it ever reaches an analyzer: the tiling layer splits the decoded `PixelBuffer` into overlapping tiles, drives each analyzer's existing, unmodified `analyze` method per tile, and stitches the per-tile findings back into one report -- see "Tiled processing for large images" below. Every analyzer keeps operating on a single `ImageData`/`PixelBuffer`, exactly as the diagram above shows; tiling is an implementation detail of what gets handed to `ImageData`, not a change to the `Analyzer` contract itself.

## Features

| Analyzer | What it looks for | Needs decoded pixels? | Needs EXIF? |
|---|---|:---:|:---:|
| Error Level Analysis | Regions with a compression-error signature inconsistent with the rest of the image | Yes (not applicable to HEIF/WebP) | No |
| EXIF / Metadata | Editing-software signatures, impossible or drifted timestamps, missing camera fields, cross-field inconsistencies (GPS vs. capture timestamp, GPS vs. camera identity, GPS altitude sign, editing software vs. unedited-camera claim) | No | Yes (JPEG, PNG, HEIF, WebP) |
| Copy-Move (Clone) Detection | Duplicated regions pasted elsewhere in the same image: exact copies via block matching, plus rotated and/or rescaled copies via keypoint matching and RANSAC (reports the recovered rotation and scale) | Yes | No |
| Double JPEG Compression Detection | A periodic pattern in a DCT coefficient's histogram, left behind when a JPEG is decompressed, edited, and re-compressed a second time | Yes (JPEG only; not applicable to HEIF/WebP) | No |
| PRNU Sensor Noise Analysis | Blocks whose sensor-noise level or correlation structure doesn't match the rest of the image; optionally, whether the image carries a known camera's PRNU fingerprint (`--reference`) | Yes | No |
| CFA Demosaicing Consistency | Blocks missing the period-2 Bayer interpolation pattern the rest of the image shows, or carrying it on a shifted grid | Yes (RGB only) | No |
| JPEG Ghost Detection | Blocks whose JPEG "ghost" (the quality at which re-compression changes them least) differs from the rest of the image's | Yes (JPEG-derived only; not applicable to HEIF/WebP) | No |
| EXIF Thumbnail Consistency | An embedded EXIF thumbnail whose content or aspect ratio no longer matches the main image | No for JPEG (decodes it itself); yes for PNG, HEIF and WebP | Yes (JPEG, PNG, HEIF, or WebP with a thumbnail) |
| AI-Generated Image Signals | Statistical signals consistent with GAN/diffusion generation: upsampling-lattice spectral peaks plus no camera sensor noise anywhere in the frame (classical signal analysis, not a classifier; signals, not verdicts) | Yes | No |
| Noise-Level Consistency | Blocks with noticeably less noise (too smooth) or more noise (too noisy) than the rest of the image; a fast pre-check alongside PRNU, not a replacement | Yes | No |

| Capability | Status |
|---|---|
| Library + CLI in one package | Yes |
| Plain-text, JSON, and CSV report output | Yes |
| Self-contained HTML visual report with region overlays | Yes |
| Per-analyzer enable/disable via config | Yes |
| Tiled processing of large images (bounded memory, cross-tile clone detection) | Yes |
| Concurrent batch scanning of a directory of images | Yes |
| CI / pre-commit integration (GitHub Action, pre-commit hook, `--fail-threshold`) | Yes |
| Cross-platform (macOS / Linux) | Yes |
| Browser demo (WebAssembly, analysis runs client-side) | Yes, see [Web Demo](#web-demo) |
| JPEG and PNG input, decoded in pure Swift (baseline and progressive JPEG; every PNG color type and depth, interlaced or not) | Yes, on every platform, WebAssembly included; see [Supported Formats](#supported-formats) |
| HEIF/HEIC and WebP input | Yes, with libheif / libwebp installed (loaded at run time; see [Supported Formats](#supported-formats)) |
| Calibrated confidence score with a plain-language explanation (brief or full) and a technical appendix | Yes, see [Confidence Scoring and Reports](#confidence-scoring-and-reports) |
| Video files: image checks on sampled frames, encoding-structure and cross-frame sensor-noise checks, timeline report | Yes, with FFmpeg installed (run as separate processes; see [Video Forensics](#video-forensics)) |
| Audio files and video soundtracks: waveform splice, codec re-encoding, and background-noise checks on the same timeline | Yes, with FFmpeg installed (the same decode path; see [Audio Forensics](#audio-forensics)) |
| Signed chain-of-custody records for reports (Ed25519, optional RFC 3161 timestamps) | Yes, see [Chain of Custody & Report Signing](#chain-of-custody--report-signing) |
| Third-party detector plugins: versioned API, manifest validated before loading, per-plugin timeout, crash isolation | Yes, on macOS and Linux; see [Plugin API](#plugin-api). Not sandboxed: install only plugins you trust |
| Review dashboard for batches: overview, region overlays and timelines, side-by-side comparison, reviewer notes, JSON and CSV export | Yes, served locally by `forensiclens-server` on macOS, Linux and Docker; see [Review Dashboard](#review-dashboard) |
| Third-party dependencies | None for the image library (the JPEG and PNG decoders, inflate included, are part of it); the CLI's report signing uses swift-crypto. libheif, libwebp, and FFmpeg are optional at run time |

### HTML visual report

Text and JSON reports say *what* was flagged; the HTML report shows *where*. `--html-report` writes a single `.html` file that opens in any browser, with nothing else to ship alongside it:

- **Suspicion score** and verdict at the top, color-coded by severity, with a line giving the file's format, size and, for a JPEG, the quality it was saved at (estimated from its quantization table). If the pixels couldn't be decoded, a notice says every score on the page comes from metadata checks alone, and why.
- **The analyzed image**, embedded directly in the page as a base64 `data:` URI (JPEG, PNG, BMP, and WebP are embedded byte-for-byte; PPM/PGM and HEIF/HEIC, which most browsers can't display, are converted to BMP from the already-decoded pixels). A JPEG is shown upright from its EXIF orientation, as browsers show it, and the overlay turns with it.
- **Semi-transparent overlay boxes** on the image for every region an analyzer flagged, one color per analyzer: orange for Error Level Analysis, blue for copy-move (clone) detection -- both the source block and its copy -- purple for double JPEG compression, whose evidence is image-wide, so its box covers the whole area the DCT histogram was sampled from, green for PRNU sensor-noise analysis (one box per noise-inconsistent block, plus the analyzed area when an image fails a `--reference` camera check), pink for CFA demosaicing consistency (one box per block whose Bayer pattern is missing or misaligned), teal for JPEG ghost detection (one box per block compressed at a different quality than the rest of the image), indigo for EXIF thumbnail consistency, one box around the part of the image that differs most from its thumbnail, amber for AI-generated image signals, one box around the crop whose spectrum showed upsampling-lattice peaks, and green-teal for noise-level consistency (one box per block that's too smooth or too noisy).
- **A checkbox per analyzer** above the image to show or hide that layer (a few lines of inline JavaScript, no libraries), plus a legend mapping each color to its analyzer.
- **"What this means"**: the calibrated confidence and the plain-language explanation (headline, summary, key findings, caveats, and at full verbosity a collapsible check-by-check walkthrough). See [Confidence Scoring and Reports](#confidence-scoring-and-reports).
- **The full findings breakdown** below the image: analyzer name, score, summary, and every indicator with its region coordinates -- the same information as the text/JSON report.
- **A calibration table** at the end: each check's raw score, normalized strength, reliability, and evidence, and any area independent checks agreed on.

An image with nothing flagged still gets a valid report that says "No anomalies detected." Overlay coordinates are in the original image's pixel space (the same `regions` now included on each `Indicator` in JSON output), so boxes stay aligned at any zoom level.

<!-- Screenshot placeholder: add docs/images/html-report.png showing a report with ELA and clone overlays, then reference it here. -->

## Installation

Requires Swift 5.9+.

**As a library**, add it to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Deipedra34/ForensicLens.git", from: "1.0.0")
]
```

and depend on the `ForensicLens` product from your target. If you're working from a local checkout instead, `.package(path: "../forensiclens")` works the same way.

**As a CLI**, download a prebuilt archive from the [releases page](https://github.com/Deipedra34/ForensicLens/releases): `forensiclens-<version>-macos-universal.tar.gz` (Apple silicon and Intel) or `forensiclens-<version>-linux-x86_64.tar.gz`, checked against `SHA256SUMS`. The Linux binaries carry the Swift runtime, so Swift doesn't need to be installed. The macOS binaries aren't signed; if macOS blocks a binary you downloaded with a browser, run `xattr -d com.apple.quarantine forensiclens-cli` on it. On Linux, plugins are best run from a source build, since a plugin library uses the shared Swift runtime rather than the copy inside the prebuilt binary.

Or build it from source:

```sh
git clone https://github.com/Deipedra34/ForensicLens.git
cd ForensicLens
swift build -c release
.build/release/forensiclens-cli report path/to/image.bmp
```

**HEIF/HEIC and WebP support** needs libheif and libwebp at run time (not to build). On macOS, `brew install libheif webp`; on Ubuntu 24.04 or newer, `sudo apt install libheif1 libheif-plugin-libde265 libwebp7`. `forensiclens-cli formats` confirms they were found, and also lists the video and audio formats and whether FFmpeg was found for them. Other platforms and details: [Supported Formats](#supported-formats).

## CLI usage

```
forensiclens-cli <command> <image-path> [--json] [--config <path>] [--html-report <path>]
forensiclens-cli batch <directory|file>... [options]
forensiclens-cli formats
forensiclens-cli info <image-path> [--json] [--config <path>]

COMMANDS:
  report              Run every enabled analyzer and print a combined report.
  ela                 Run only Error Level Analysis.
  metadata            Run only EXIF/metadata analysis.
  clone               Run only copy-move (clone) detection.
  doublecompression   Run only double JPEG compression detection.
  prnu                Run only PRNU sensor-noise analysis.
  cfa                 Run only CFA demosaicing consistency analysis.
  jpegghost           Run only JPEG ghost detection.
  thumbnail           Run only the EXIF thumbnail consistency check.
  aigenerated         Run only the AI-generated image check (spectral
                       upsampling artifacts + absence of camera sensor
                       noise; signals, not a verdict).
  noiselevel          Run only the noise-level consistency check (fast:
                       flags blocks noticeably smoother or noisier than
                       the rest of the image; a supporting signal and
                       pre-check alongside prnu, not a replacement).
  batch               Scan directories and/or image files and print one summary report.
  formats             List the image formats this build handles, and whether the
                       libheif/libwebp libraries for HEIF/HEIC and WebP were found.
  info                Describe an image without analyzing it: format, size, whether
                       its pixels decode (and why not), and for a JPEG its coding,
                       chroma subsampling and estimated quality.
  help                Show usage.

OPTIONS (report / ela / metadata / clone / doublecompression / prnu / cfa / jpegghost / thumbnail / aigenerated / noiselevel):
  --json           Print the report as JSON instead of plain text.
  --html-report <path>
                   Also write a self-contained HTML report to <path>:
                    the image with each analyzer's flagged regions
                    overlaid, per-analyzer layer toggles, and the
                    full findings breakdown.
  --config <path>  Path to a forensiclens.yaml config file.
                    Defaults to ./forensiclens.yaml; a missing file
                    falls back to built-in defaults.
  --tile-size <n>  Force this tile size and enable tiling, even below
                    forensiclens.yaml's tilingThreshold. Useful for
                    comparing tiled vs. non-tiled output on the same
                    image. Cannot combine with --no-tiling.
  --no-tiling      Force single-block processing, even above
                    tilingThreshold. Cannot combine with --tile-size.
  --no-feature-matching
                   Skip clone detection's rotation/scale-tolerant
                    feature-matching pass and run block matching
                    only (faster; misses rotated/rescaled clones).
  --reference <folder>
                   Build a PRNU fingerprint from the images in
                    <folder> (several unedited, full-resolution
                    shots from one camera; 10+ recommended) and
                    check whether the image's sensor noise
                    matches it. Overrides prnu.referenceFolder.
  --narrative <brief|full|off>
                   How much plain-language explanation the report
                    includes: brief (default: headline, summary, key
                    findings, caveats), full (adds a walkthrough of
                    every check), or off (only the calibrated
                    confidence and technical details). Overrides
                    report.narrative / report.narrativeVerbosity.

OPTIONS (batch):
  --no-recursive        Only scan the top-level directory, skip subdirectories.
  --extensions <list>   Comma-separated file extensions to treat as images.
                         Defaults to "jpg,jpeg,png,heic,heif,hif,webp".
  --max-concurrency <n> Maximum number of images analyzed at once. Defaults
                         to the number of available CPU cores.
  --format <fmt>        Report format: text (default), json, or csv.
  --output <path>       Write the report to a file instead of stdout.
  --html-report-dir <path>
                        Write one HTML report per image scoring above
                         the threshold into <path>, plus an index.html
                         linking them all, highest score first.
  --html-report-threshold <score>
                        Minimum score (exclusive) for an HTML report.
                         Defaults to 0: any non-zero score.
  --fail-threshold <score>
                        After printing the report, exit with status 2
                         if any image scored at or above <score>
                         (0-100). Off by default. 70, where the
                         "likely manipulated" verdict starts, is a
                         sensible value for CI.
  --config <path>       Same as above.
  --tile-size <n>       Same as above, applied to every file in the batch.
  --no-tiling           Same as above, applied to every file in the batch.
  --no-feature-matching Same as above, applied to every file in the batch.
  --reference <folder>  Same as above; the fingerprint is built once and
                         every file in the batch is checked against it.
  --narrative <brief|full|off>
                        Same as above, for each image's report (HTML
                         reports and JSON output carry it).
```

Examples:

```sh
# Full combined report, plain text
forensiclens-cli report photo.jpg

# The same, with a check-by-check walkthrough in the plain-language explanation,
# or with only the calibrated confidence and technical details
forensiclens-cli report photo.jpg --narrative full
forensiclens-cli report photo.jpg --narrative off

# A PNG (screenshots, exports, a JPEG saved losslessly): every check runs on it too
forensiclens-cli report screenshot.png

# An iPhone photo (HEIC) or a WebP image: decoded through libheif / libwebp,
# with no extra flags (see Supported Formats)
forensiclens-cli report IMG_0001.HEIC
forensiclens-cli report image.webp

# Which formats this build can decode, and whether libheif/libwebp were found
forensiclens-cli formats
# What ForensicLens makes of one file before analyzing it: format, size, whether
# its pixels decode (and why not), and for a JPEG its coding and estimated quality
forensiclens-cli info photo.jpg
forensiclens-cli info photo.jpg --json

# Just clone detection, as JSON
forensiclens-cli clone photo.jpg --json

# Clone detection with block matching only (skips the rotation/scale-tolerant pass)
forensiclens-cli clone photo.jpg --no-feature-matching

# PRNU sensor-noise consistency only, then also against a known camera's fingerprint
forensiclens-cli prnu photo.jpg
forensiclens-cli prnu photo.jpg --reference camera-reference/

# CFA demosaicing consistency only
forensiclens-cli cfa photo.bmp

# JPEG ghost detection only
forensiclens-cli jpegghost photo.jpg

# EXIF thumbnail consistency only (straight on the camera JPEG)
forensiclens-cli thumbnail camera-photo.jpg

# Signals consistent with a fully AI-generated image only
forensiclens-cli aigenerated render.bmp

# Noise-level consistency only: blocks too smooth or too noisy for the rest of the image
forensiclens-cli noiselevel photo.ppm

# Custom thresholds
forensiclens-cli report photo.jpg --config strict.yaml

# Recursively scan a folder of images, sorted by suspicion score
# (JPEG, PNG, HEIC/HEIF, and WebP files are picked up by default)
forensiclens-cli batch photos/

# Only the top-level directory, and only BMP/PPM files
forensiclens-cli batch photos/ --no-recursive --extensions bmp,ppm

# Export the batch report as JSON instead of printing a table
forensiclens-cli batch photos/ --format json --output report.json

# Visual HTML report with flagged regions overlaid on the image
forensiclens-cli report photo.jpg --html-report photo-report.html

# One HTML report per image scoring above 45, plus reports/index.html
forensiclens-cli batch photos/ --html-report-dir reports/ --html-report-threshold 45

# Scan specific files and fail (exit 2) if any scores 70 or higher
forensiclens-cli batch new-1.jpg new-2.jpg --fail-threshold 70

# Compare tiled vs. non-tiled output on the same large image
forensiclens-cli report large-photo.jpg --tile-size 512
forensiclens-cli report large-photo.jpg --no-tiling
```

`batch` reuses the exact same `ForensicLensEngine` pipeline the single-image commands do -- every image is decoded and run through every enabled analyzer, then combined into a `ForensicReport` -- just fanned out concurrently across a whole directory instead of one file at a time. A file that fails to decode (or throws during analysis) is logged to stderr with its path and the reason, then skipped; it never aborts the rest of the batch. Progress ("42/500 processed") and per-file skip warnings go to stderr, so they never contaminate the report on stdout or in `--output`.

A JPEG whose pixels can't be decoded (CMYK, 12-bit, lossless or arithmetic-coded, or any JPEG with `decoding.jpegPixels: false`) isn't skipped: it's scored from its metadata, like every JPEG before 3.7. Since a score like that says little about the pixels, the batch says so: a warning on stderr, "(N from metadata only)" in the text summary line and a note on that row, and `metadataOnlyCount` plus a per-file `metadataOnlyReason` in JSON. The single-image commands print the same warning on stderr.

`batch` takes any mix of directories (scanned for matching extensions, recursively unless `--no-recursive`) and individual image files. That's how the GitHub Action and pre-commit hook pass it just the changed or staged images.

With `--fail-threshold <score>`, `batch` prints its report as usual, then lists every image that scored at or above the threshold on stderr and exits with status **2**. If nothing reaches the threshold, it exits 0. Status 1 is kept for errors such as a bad flag or a missing path, so CI can tell "an image was flagged" apart from "the scan broke". Skipped (undecodable) files have no score and never trip it. Without the flag, `batch` exits 0 on success, as before.

With `--html-report-dir`, each image whose overall score is above `--html-report-threshold` (default 0, so any non-zero score) gets its own HTML report in that directory, written as soon as the image finishes so the batch never holds every image in memory at once. Report names are derived from each image's path relative to the scanned directory (`nested/photo.jpg` becomes `nested_photo.jpg.html`). Once the batch completes, an `index.html` in the same directory lists every generated report sorted by suspicion score, highest first, linking to each.

Sample plain-text output, with `--narrative off` (by default, a "What this means" section comes first and the calibration arithmetic last; see [Confidence Scoring and Reports](#confidence-scoring-and-reports) for complete examples):

```
ForensicLens Report
====================
Overall suspicion score: 78/100 (likely manipulated)

[ela] score 62/100 -- 2 region(s) show error levels inconsistent with a single uniform compression history.
  - 4.3% of the image falls inside 2 region(s) with recompression error at or above 28.0 (expected background level for an untouched image is well below this).
  - Region (128,96)-(144,112) shows a mean error level of 61.2, notably higher than the image average of 9.8.
[metadata] score 35/100 -- 1 metadata anomaly found.
  - Software tag reports "Adobe Photoshop 25.0", which matches known editing tool signature "photoshop".
[clone] score 0/100 -- No duplicated regions detected.
[doublecompression] score 42/100 -- Periodic DCT coefficient pattern detected at coefficient (1,1); this image's pixel data is consistent with having been JPEG-compressed twice.
  - Histogram of DCT coefficient (1,1), sampled on an 8x8 block grid offset by (0,0) px, shows a periodic double-peak pattern with periodicity strength 0.31 (threshold 0.24) -- periodic DCT coefficient pattern detected; image was likely re-compressed after editing.
```

### Using it as a CI check or pre-commit hook

ForensicLens ships a composite GitHub Action (`action.yml`) and a pre-commit hook (`.pre-commit-hooks.yaml`). Both run `forensiclens-cli batch --fail-threshold` on only the images a pull request, push, or commit touches. Minimal setup:

```yaml
# .github/workflows/image-forensics.yml
on: [pull_request]
jobs:
  forensiclens:
    runs-on: ubuntu-24.04   # not ubuntu-latest for now, see INTEGRATION.md
    steps:
      - uses: Deipedra34/ForensicLens@v1.9.0
        with:
          fail-threshold: "70"
          html-report: "true"
```

```yaml
# .pre-commit-config.yaml
repos:
  - repo: https://github.com/Deipedra34/ForensicLens
    rev: v1.9.0
    hooks:
      - id: forensiclens
```

See [INTEGRATION.md](INTEGRATION.md) for every input and output, how changed files are detected, build caching, and the hook's options.

### Library usage

```swift
import ForensicLens
import ImageDecoding

let bytes = try Data(contentsOf: fileURL)
let image = try ImageData.load([UInt8](bytes))

let config = try ConfigLoader.load(contentsOfFile: "forensiclens.yaml")
let engine = ForensicLensEngine(config: config)

let report = engine.run(on: image)
print(report.textReport)     // or: JSONEncoder().encode(report)

// The calibrated confidence and plain-language explanation travel with it:
print(report.confidence?.score ?? 0, report.explanation?.headline ?? "")
```

## Confidence Scoring and Reports

Each detector reports its own 0-100 score, and those scores aren't comparable as they stand: they top out at different values, and some detectors are far more prone to false positives than others. So every report carries two combined numbers, plus a plain-language explanation of what was found:

- **Suspicion score** (`overallScore`, unchanged). `SuspicionScorer` takes the strongest finding and adds 15% of each other one. Batch sorting, `--fail-threshold`, the HTML report index, and `forensiclens-eval` keep using it, so existing thresholds behave exactly as before.
- **Calibrated confidence** (`confidence.score`). The calibration rule below combines the same findings on one scale, weights each detector by how reliable it is, and boosts areas that independent detectors agree on. It's the number the narrative explains.
- **Explanation** (`explanation`). A headline, a short summary, the key findings with where they are in the picture, caveats, and optionally a check-by-check walkthrough, written for someone who isn't a forensics expert. A technical appendix holds the raw numbers behind it.

None of this changes what any detector reports. Calibration (`Sources/ForensicLens/Confidence`) and the narrative (`Sources/ForensicLens/Narrative`) are separate layers that read finished findings, and both are deterministic, rule-based code: the narrative is assembled from fixed sentence templates and the findings' own numbers and regions, with no network access and no model involved.

### The calibration rule

1. **Status.** Each finding is classified from its own score and summary: *flagged* (score at least 0.5, so it shows as 1/100 or more), *clean*, *not applicable* (a JPEG-specific check on a HEIC, a color check on a grayscale image, a thumbnail check without a thumbnail), *not assessed* (too small, flat, or clipped to judge), or *failed* (the engine's "Could not run ..."). Only flagged findings add evidence. The last three are left out entirely: not counted as clean, and not counted against the image.
2. **Normalize.** A flagged detector's raw score is divided by the highest score it can produce, so 1.0 means "this detector's strongest possible finding" for every detector. The noise-level check tops out at 80, the AI-generated image check at 75, the thumbnail check at 90, and the others at 100.
3. **Weight.** The normalized strength is multiplied by the detector's reliability, which reflects how often its documented limitations produce false positives on untouched photos. That gives the detector's evidence `e`, from 0 to 1.
4. **Combine.** Evidence combines as `1 - (1 - e1)(1 - e2)...` rather than adding up. Each detector closes part of the remaining gap to 100, so several weak signals stay well short of one strong one, and the result can never pass 100.
5. **Agreement.** Every flagged region from a detector that points at a specific area is compared with the others. Regions from different detectors overlap when their intersection covers at least a quarter of the smaller one. An area flagged by detectors from `k >= 2` different evidence families gets a boost `b = min(0.6, 0.5 x (k - 1) x m)`, where `m` is the agreeing detectors' mean evidence. It enters step 4 as one more term. Detectors in the same family read the same trace, so their agreement earns nothing. Only the strongest agreeing area counts, so two detectors flagging many of the same blocks can't stack boosts.

The result is scaled to 0-100 and rounded to one decimal, and read on the same verdict bands as the suspicion score: below 20 "likely authentic", below 45 "minor anomalies", below 70 "suspicious", otherwise "likely manipulated". When no detector could judge the image at all (every one not applicable, not assessed, or failed), the verdict is **"inconclusive"**, not "likely authentic".

| Detector | Score ceiling | Reliability | Evidence family | Why that reliability |
|---|---:|---:|---|---|
| Copy-move (clone) detection | 100 | 0.95 | duplication | Exact block matches and geometrically verified keypoint matches rarely happen by chance; repeating patterns are the main innocent cause. |
| EXIF thumbnail consistency | 90 | 0.85 | thumbnail | A thumbnail that no longer matches is strong evidence the picture changed after capture; benign re-exporters and rotations are the innocent causes. |
| PRNU sensor noise | 100 | 0.80 | sensor noise | Dark, clipped, and strongly textured areas are its documented source of false positives. |
| JPEG ghost detection | 100 | 0.80 | compression history | A different compression quality in one region rarely arises innocently, but it needs JPEG-derived pixels. |
| CFA demosaicing | 100 | 0.70 | demosaicing | Recompression, resizing, and phone processing weaken the pattern unevenly; documented as a supporting signal. |
| Double JPEG compression | 100 | 0.65 | compression history | Shows the file was saved twice, which any innocent re-save also does, and doesn't say where. |
| Error Level Analysis | 100 | 0.60 | compression history | High-contrast edges, text, and fine texture have elevated error levels in untouched JPEGs too. |
| EXIF / metadata | 100 | 0.60 | metadata | Editing software and re-saved timestamps are as common in innocent exports as in manipulation. |
| AI-generated image signals | 75 | 0.50 | generation | Not a trained classifier: JPEG grids, resampling, screenshots, and graphics can trip it. |
| Noise-level consistency | 80 | 0.40 | sensor noise | Documented as more false-positive-prone than PRNU: exposure, texture, defocus, and smooth surfaces change noise in untouched photos. |

A detector with no built-in profile (a custom analyzer added through the library) counts on a 0-100 scale at reliability 0.5, in a family of its own. The profiles live in `DetectorProfile.builtIn`.

**Worked examples**, all from `ConfidenceCalibrationTests` and `RegionAgreementCalibrationTests`:

- The noise-level check's strongest possible finding on its own (raw 80) is a suspicion score of 80, "likely manipulated". Calibrated, it's 1.0 x 0.4 = **40, "minor anomalies"**: a reason to look closer, not a verdict. Clone detection at the same normalized strength gives 95.
- Clone detection at 90 (evidence 0.855) plus a metadata finding at 35 (evidence 0.21): 1 - 0.145 x 0.79 = **88.5**.
- PRNU at 60 (evidence 0.48) and CFA at 60 (evidence 0.42) flagging *different* blocks: 1 - 0.52 x 0.58 = **69.8**. Flagging the *same* block, two independent families agree, boost 0.5 x 0.45 = 0.225: 1 - 0.3016 x 0.775 = **76.6**.
- PRNU at 60 and the noise-level check at 40 flagging the same block: both read sensor noise, so no boost: 1 - 0.52 x 0.8 = **58.4**.
- A HEIC whose only flag is a clone finding scores exactly what that finding scores alone. ELA, JPEG ghost, and double-compression detection are not applicable to HEIC and add nothing either way.

### Verbosity: brief, full, or off

The narrative comes in two lengths, set with `report.narrativeVerbosity` in `forensiclens.yaml` or `--narrative` on the command line:

| Setting | What the report includes |
|---|---|
| `brief` (default) | Headline, summary, key findings (areas independent checks agree on, then the three strongest flagging checks with where they flagged, the rest summed up in one line), caveats, and the technical details. |
| `full` | Everything in `brief`, with every flagging check listed on its own, plus a check-by-check walkthrough: what each check looks for and what it concluded, including the ones that found nothing, didn't apply, or couldn't reach an answer. |
| `off` | No narrative (`report.narrative: false`, or `--narrative off`). Reports still carry the calibrated confidence and its per-detector breakdown, for integrations that only want the numbers. |

```sh
forensiclens-cli report photo.bmp                      # brief narrative
forensiclens-cli report photo.bmp --narrative full     # adds the check-by-check walkthrough
forensiclens-cli report photo.bmp --json --narrative off
```

The narrative appears in the text report (which is also valid Markdown), in `--json` output, in HTML reports (a "What this means" card above the findings and a calibration table below them), and in the [web demo](#web-demo).

### Example: brief

`forensiclens-cli report web/samples/copy-move.ppm`, the web demo's bundled copy-move forgery:

```
ForensicLens Report
====================
Overall suspicion score: 89/100 (likely manipulated)
Calibrated confidence: 84.6/100 (likely manipulated) -- 5 of 10 checks could examine this image

What this means
---------------
Likely manipulated: there is strong evidence this image was edited.

ForensicLens ran 10 checks; 5 of them could examine this image, and 1 found something. Combining their results, with less weight on checks that often flag untouched photos, gives a calibrated confidence of 84.6/100 (likely manipulated) that the image was manipulated.

Key findings:
  - The copy-paste check found a strong signal. Part of the picture appears to have been copied and pasted into another spot in the same picture, a common way to hide or duplicate something. Where: an area of 32x32 pixels in the upper left (x 8-40, y 8-40) and an area of 32x32 pixels in the lower right (x 88-120, y 88-120).

Keep in mind:
  - Not every check could examine this image: 4 don't apply to this kind of image and 1 couldn't reach a reliable answer (for example, the image is too small, flat, or overexposed for it). They count neither for nor against it (the file information check (EXIF), the double-save check, the camera color-pattern check (CFA), the JPEG quality-mismatch check (JPEG ghost), and the embedded-preview check).
  - Only one check found anything. Genuinely repeating patterns, such as tiles, bricks, or a clear sky, can occasionally match too.
  - These are statistical signals, not proof. Weigh them together with where the image came from and what it shows.

Technical details
-----------------
[ela] score 0/100 -- No cross-quality-consistent error-level anomalies detected across quality levels 70, 80, 90 (mean 0.0).
[metadata] score 0/100 -- PPM format does not carry EXIF metadata; nothing to analyze.
[clone] score 89/100 -- 9 duplicated region pair(s) found, suggesting copy-move editing.
  ... (every finding and indicator, as before)

Calibration (raw score -> normalized strength x reliability = evidence):
  ela                clean            0.0 -> no evidence (found nothing)
  metadata           notApplicable    0.0 -> not counted
  clone              flagged         89.0 -> 0.89 x 0.95 = 0.85
  doublecompression  notApplicable    0.0 -> not counted
  prnu               clean            0.0 -> no evidence (found nothing)
  cfa                notAssessed      0.0 -> not counted
  jpegghost          notApplicable    0.0 -> not counted
  thumbnail          notApplicable    0.0 -> not counted
  aigenerated        clean            0.0 -> no evidence (found nothing)
  noiselevel         clean            0.0 -> no evidence (found nothing)
  Combined: 1 - product(1 - evidence) = 84.6/100 (likely manipulated)
```

On an image with several planted signals (a block spliced in from another source plus a copy-move clone; the end-to-end test's fixture), independent checks agreeing on one area leads the key findings, and the calibration shows the agreement boost:

```
Overall suspicion score: 100/100 (likely manipulated)
Calibrated confidence: 99.9/100 (likely manipulated) -- 6 of 10 checks could examine this image

Key findings:
  - An area of 64x64 pixels in the center (x 128-192, y 64-128) was flagged by the camera color-pattern check (CFA), the copy-paste check, the noise-level check, and the camera sensor-noise check (PRNU). These checks look for different kinds of traces, so their agreement on the same area is the strongest evidence in this report.
  - The copy-paste check found a strong signal. Part of the picture appears to have been copied and pasted into another spot in the same picture, a common way to hide or duplicate something. Where: an area of 32x32 pixels in the upper left (x 16-48, y 16-48), an area of 16x16 pixels near the top (x 120-136, y 16-32), an area of 16x16 pixels in the upper left (x 56-72, y 40-56), and 8 more areas.
  - The camera color-pattern check (CFA) found a strong signal. Some areas are missing the camera's color pattern, or carry it shifted, as if they came from somewhere else or were rendered or resampled. Where: an area of 64x64 pixels in the center (x 128-192, y 64-128).
  - The camera sensor-noise check (PRNU) found a moderate signal. Some areas don't carry the same sensor noise as the rest of the picture, as if they came from another photo or were smoothed, resampled, or generated. Where: an area of 64x64 pixels in the center (x 128-192, y 64-128).
  - The noise-level check also found weaker signals; see the technical details.

...
Calibration (raw score -> normalized strength x reliability = evidence):
  ela                clean            0.0 -> no evidence (found nothing)
  metadata           notApplicable    0.0 -> not counted
  clone              flagged        100.0 -> 1.00 x 0.95 = 0.95
  doublecompression  notApplicable    0.0 -> not counted
  prnu               flagged         74.7 -> 0.75 x 0.80 = 0.60
  cfa                flagged         99.4 -> 0.99 x 0.70 = 0.70
  jpegghost          notApplicable    0.0 -> not counted
  thumbnail          notApplicable    0.0 -> not counted
  aigenerated        clean            0.0 -> no evidence (found nothing)
  noiselevel         flagged         80.0 -> 1.00 x 0.40 = 0.40
  Agreement: cfa + clone + noiselevel + prnu at x 128-192, y 64-128 [demosaicing, duplication, sensorNoise] boost 0.600
  Combined: 1 - product(1 - evidence) = 99.9/100 (likely manipulated)
```

### Example: full

`--narrative full` adds the walkthrough after the caveats. For the same copy-move sample:

```
Check by check:
  - The re-save check (ELA) checks whether every part of the image reacts the same way to being saved again as a JPEG. Result: nothing unusual found.
  - The file information check (EXIF) reads the information the camera or editing program stored inside the file, such as the camera model, dates, and software. Result: doesn't apply to this image. PPM format does not carry EXIF metadata; nothing to analyze.
  - The copy-paste check looks for parts of the picture that were copied and pasted elsewhere in the same picture, even if rotated or resized. Result: a strong signal (89/100 on its own scale, counted as 84.6/100 after weighting). Part of the picture appears to have been copied and pasted into another spot in the same picture, a common way to hide or duplicate something. Where: an area of 32x32 pixels in the upper left (x 8-40, y 8-40) and an area of 32x32 pixels in the lower right (x 88-120, y 88-120).
  - The double-save check checks whether the photo was saved as a JPEG more than once. Result: doesn't apply to this image. PPM format was never JPEG-compressed, so it has no DCT quantization history to analyze; not applicable.
  - The camera sensor-noise check (PRNU) compares the faint, camera-specific noise pattern that a sensor leaves across every part of a photo. Result: nothing unusual found.
  - The camera color-pattern check (CFA) looks for the fine color pattern a camera's sensor leaves in every part of a photo when it builds a full-color image. Result: couldn't reach a reliable answer. No consistent CFA demosaicing pattern across the image (median green trace strength 0.01), as is typical after recompression, resizing, or a computational-photography pipeline; block consistency not assessed (low confidence).
  - The JPEG quality-mismatch check (JPEG ghost) checks whether every part of the image was saved at the same JPEG quality. Result: doesn't apply to this image. No JPEG compression history found: this image doesn't appear to have ever been JPEG-compressed (e.g. a lossless original or a PNG/BMP export), so JPEG ghost detection is not applicable.
  - The embedded-preview check compares the small preview picture the camera stored inside the file with the picture itself. Result: doesn't apply to this image. Only JPEG files (and HEIF or WebP files with EXIF metadata) carry an EXIF thumbnail, and this is a PPM file. EXIF thumbnail consistency is not applicable.
  - The AI-generation traces check looks for statistical traces common in AI-generated images: regular patterns left by image upscaling, and no camera sensor noise anywhere. Result: nothing unusual found.
  - The noise-level check compares how grainy each part of the picture is. Result: nothing unusual found.
```

### In JSON

`--json` output (and the library's `ForensicReport`, which is `Codable`) gains two objects next to the existing `overallScore`, `verdict`, and `findings`. Both are omitted when absent, and JSON written before they existed still decodes:

- `confidence`: `score`, `verdict`, `assessedDetectors`, `totalDetectors`, `contributions` (per detector: `analyzerID`, `status`, `rawScore`, `normalizedStrength`, `reliability`, `evidence`), and `agreements` (per agreeing area: `region`, `analyzerIDs`, `families`, `boost`, `applied`).
- `explanation` (unless the narrative is off): `verbosity`, `headline`, `summary`, `keyFindings` (each with `text`, `analyzerIDs`, and `regions`), `caveats`, `walkthrough` (each with `analyzerID`, `name`, `status`, `text`; empty at `brief`), and `technicalAppendix` (each detector's `status`, `rawScore`, `normalizedStrength`, `reliability`, `evidence`, and its own `summary`).

Library users get the same from `ForensicLensEngine.run`, or can apply it to findings of their own with `ReportExplainer`, `ConfidenceCalibrator`, and `NarrativeGenerator`, each usable on its own.

**Limitations of the calibration.** The reliability weights are documented judgment calls taken from each detector's own limitations (see its section), not values fitted to a labeled benchmark. Combining evidence as independent assumes the detectors' errors are independent, which is only approximately true even across families. So treat the calibrated confidence as a well-ordered strength of evidence, not a probability you could bet on. To check how it behaves on your own images, run `forensiclens-eval` (which scores with the suspicion score) and compare against the calibrated scores in the JSON reports.

## Video Forensics

ForensicLens also analyzes video files. Give the CLI a video instead of an image and it's recognized automatically: from the file's leading bytes, or from its extension when the header is damaged. It then samples frames, runs the image checks on each sampled frame, adds two checks that only make sense across frames, and reports *when* in the video something was found. The report has the same calibrated confidence and plain-language narrative as a photo's.

Video support is optional and kept apart from image analysis. It lives in its own `VideoForensics` module, which the `ForensicLens` library doesn't depend on. Decoding is done by the `ffmpeg` and `ffprobe` executables, run as separate processes only when a video is analyzed. Nothing needs FFmpeg to build, and image analysis never needs it to run. Without FFmpeg, a video fails with a clear "FFmpeg is not available" message, and images work as always.

### What it checks

- **The image checks, on sampled frames.** Each sampled frame goes through the same `ForensicLensEngine` a photo does: the same analyzers, config, and tiling, with the frame's decoded pixels as input. No detector knows it's looking at a video frame, and none is reimplemented for video. Per detector, the frames' findings are folded into one video-level finding. Its score is the strongest frame's score. Its time ranges are the stretches of video covered by the flagged frames: each sampled frame stands for the video up to the next sampled frame. Two kinds of check don't apply to decoded frames and are reported once as *not applicable*:
  - the EXIF metadata and thumbnail checks, because decoded frames carry neither;
  - the JPEG-specific checks (ELA, JPEG ghosts, double compression), unless the video is Motion JPEG. Other codecs use their own transforms and in-loop filtering, so there is no JPEG compression history to measure.
- **Encoding structure (`gop`).** A camera or a single encoding pass usually writes a very regular stream: keyframes at a fixed spacing, timestamps one frame interval apart, and the same prediction structure (with or without B-frames) throughout. Cutting frames out, inserting a segment, or splicing in separately encoded material breaks that regularity at the edit. This check reads only the packet list (timestamps, sizes, and keyframe flags), so it decodes nothing and is fast on any length of video. It reports:
  - a keyframe earlier or later than the stream's regular spacing, or a run of them;
  - more time between two frames than the frame rate allows;
  - repeated timestamps, and decode timestamps that run backwards;
  - a stretch that uses B-frames when the rest doesn't, or the other way round;
  - packets the demuxer flags as corrupt.

  The keyframe rules only apply when one spacing accounts for at least 70% of keyframe intervals. Encoders that place keyframes at scene cuts have no such spacing, and the check skips those rules (and says so) rather than flag every cut. Intra-only codecs (Motion JPEG, ProRes, FFV1, ...) skip them too, because every frame is a keyframe.
- **Cross-frame sensor noise (`prnutemporal`).** Every frame a camera records carries the same faint sensor fingerprint (PRNU). The check extracts each sampled frame's noise residual with the PRNU module's own extraction (`SensorNoiseResidual`), from a 512-pixel crop at the frame's center at full resolution. It then looks for the contiguous run of frames whose residuals agree least with the rest. A run of at least two sampled frames is flagged when two conditions hold:
  - the other frames agree with each other (mean correlation at least 0.02, so there is a fingerprint to compare against);
  - the run agrees with them less than half as well.

  That's what a segment recorded with another camera, or generated or re-rendered, looks like. Black, blown-out, and flat frames are left out rather than counted as disagreeing.
- **The timeline.** Flagged stretches from every check are merged into one timeline. Calibration treats time the way it treats image regions. When independent checks (different evidence families) flag overlapping stretches, by at least a quarter of the shorter one, the confidence gets the same agreement boost as two checks flagging one area of a photo. Only the single strongest agreement of either kind counts. The narrative leads with those stretches ("From 12.0 s to 18.0 s (frames 360-539), the video was flagged by ..."), and each flagged check says when it fired ("When: ...").

### Containers and codecs

Recognized containers are MP4, M4V, and 3GP; QuickTime MOV; Matroska MKV; WebM; AVI; MPEG transport stream (TS, MTS, M2TS); MPEG program stream (MPG, VOB); and FLV. HEIF/HEIC and AVIF still images share MP4's `ftyp` box. They are told apart by its brands and stay with image analysis, so an iPhone photo is never mistaken for a video. FFmpeg does the demuxing and decoding, so any codec your FFmpeg build can decode works: H.264, HEVC, VP8/VP9, AV1, MPEG-4 Part 2, Motion JPEG, ProRes, FFV1, and so on. Frames are analyzed as 8-bit RGB in display order, without applying the rotation flag a player would. Only the first video stream is analyzed; embedded cover art is skipped.

### Setting up FFmpeg

Install FFmpeg, which brings `ffprobe` along. CI tests with the versions Homebrew and Ubuntu 24.04 ship; older releases back to 4.4 are supported but not tested.

```sh
brew install ffmpeg            # macOS (Homebrew)
sudo apt install ffmpeg        # Ubuntu / Debian
sudo dnf install ffmpeg        # Fedora (from RPM Fusion)
```

Nothing has to be rebuilt afterwards; `forensiclens-cli formats` confirms the tools were found. They are looked up each time a video is analyzed, in this order:

1. An explicit path: `--ffmpeg <path>`, `video.ffmpegPath` in the config, or the `FORENSICLENS_FFMPEG_PATH` environment variable. Each can name the `ffmpeg` executable itself or the directory that holds it, and `ffprobe` is taken from the same place. `FORENSICLENS_FFPROBE_PATH` points at `ffprobe` separately, if it lives elsewhere. An explicit path that doesn't hold the tool is an error, so another copy is never used silently.
2. The directories on `PATH`.
3. The usual install locations: `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, and `/snap/bin`.

The report records the `ffmpeg -version` line it decoded with.

**Why executables, not libraries, and what that means for licensing.** The package doesn't link FFmpeg's libraries (libavformat, libavcodec, ...). It runs the two command-line tools as separate processes and reads their output: JSON metadata, a packet list, and raw RGB frames on a pipe. Linking would have tied the build to FFmpeg's C headers and to an ABI that changes with every major version. It would also have made FFmpeg a build dependency on every platform, including the WebAssembly demo, which has no use for it. It would have put the license question into the package itself, too. FFmpeg is LGPL 2.1+ by default, and GPL when built with `--enable-gpl` components such as libx264 or libx265, which most distribution and Homebrew builds include. A program that links a GPL build becomes subject to the GPL. As it is, ForensicLens neither links nor redistributes FFmpeg. Users install whichever build they like, and its license governs that build. Calling an installed executable is ordinary use under either license. If you ship ForensicLens together with an FFmpeg binary, that FFmpeg's license terms apply to what you ship, as they would for any program you bundle.

### Sampling and performance

**Each sampled frame costs about as much as analyzing one photo of the same size**, because it goes through the same analyzers. Ten 1080p frames take about as long as ten 2-megapixel photos, and copy-move detection and PRNU dominate as they do for photos (see [Benchmarking](#benchmarking) for per-analyzer timings on your machine). Everything else is cheap:

- reading the metadata and packet list;
- the encoding-structure check;
- the cross-frame comparison, a 512 x 512 residual per frame plus one correlation per pair;
- decoding, done once front to back, with `ffmpeg` stopping after the last frame it needs.

So the run time grows with the number of sampled frames and their size, not with the video's length. Memory stays at about one decoded frame plus 2 MB per frame kept for the cross-frame check, capped at 120 frames.

The defaults are deliberately conservative: one frame every 2 seconds, at most 12 frames spread evenly over the whole video, at full resolution. A long video therefore gets 12 frames regardless of its length. A short clip gets one every 2 seconds.

| To... | Use |
|---|---|
| Look closer at a short clip | `--sample-every 0.5` (or `--sample-every-frames 10`) and a higher `--max-frames` |
| Cover a long video more densely | raise `--max-frames`; run time grows in proportion |
| Find a short spliced segment with `prnutemporal` | sample densely enough that it spans at least 2 sampled frames |
| Get a fast first look | `gop` alone (decodes nothing), or `--max-frame-size 720` |
| Check one thing only | the check's own command: `gop`, `prnutemporal`, `clone`, `prnu`, ... |

`--max-frame-size` (`video.maximumFrameDimension`) scales frames down before analysis. That speeds up every check, but resampling smooths away the sensor noise and color-filter pattern `prnu`, `cfa`, and `prnutemporal` measure. Keep it at 0 (full resolution) unless speed matters more than those checks. `video.frameAnalyzers` picks the image checks run per frame, and each is still subject to its own section's `enabled` flag. An empty list runs only the inter-frame checks.

### Commands

```sh
forensiclens-cli report clip.mp4                       # every check, on 12 frames spread over the video
forensiclens-cli report clip.mov --narrative full      # with a check-by-check walkthrough
forensiclens-cli report clip.mp4 --json > clip.json    # everything, including every sampled frame's findings
forensiclens-cli report clip.mp4 --sample-every 0.5 --max-frames 60
forensiclens-cli gop clip.mp4                          # encoding structure only: nothing is decoded
forensiclens-cli prnutemporal interview.mkv --sample-every-frames 15
forensiclens-cli clone clip.mp4 --max-frames 30        # one image check, on the sampled frames
forensiclens-cli report clip.mp4 --ffmpeg /opt/ffmpeg/bin
```

The text report starts with what was analyzed, then the scores and the narrative, then three video-specific blocks:

- the **timeline**: each flagged stretch, which checks flagged it, and what each observed;
- one line per **sampled frame**: its time, frame number, image-check score, and which checks flagged it;
- the **encoding structure** in one sentence.

The technical details and calibration follow, as for a photo. The layout:

```text
ForensicLens Video Report
=========================
File: clip.mp4 (MP4; h264 High, 1920x1080, 30 fps, 24.0 s)
Tags: encoder "...", created ...
Sampled 12 of 720 frames (every 2.0 s)
Decoded with: ffmpeg version ...

Overall suspicion score: .../100 (...)
Calibrated confidence: .../100 (...) -- 9 of 12 checks could examine this video

What this means
---------------
...

Timeline
--------
From 12.0 s to 16.0 s (frames 360-479): gop, prnutemporal (peak .../100)
  - [gop] A keyframe at frame 360 (12.0 s) comes only 14 frames after the previous one; ...
  - [prnutemporal] 2 sampled frames from 12.0 s to 16.0 s (frames 360-479) don't share the sensor noise of the rest of the video: ...

Sampled frames:
  0.0 s    frame 0      score 4/100
  2.0 s    frame 60     score 3/100
  ...

Encoding structure: 720 frames, 12 keyframes, regularly one every 60 frames (2.0 s), with B-frames.

Technical details
-----------------
...
```

`--json` prints a `VideoReport`:

- `file` and `container`;
- `metadata`: codec, profile, pixel format, size, frame rates, duration, frame count, bit rate, the encoder and creation-time tags;
- `encoding`: the keyframe and timestamp structure;
- `sampling`: the rule, planned and analyzed frames, the size frames were analyzed at, and anything the decoder reported;
- `decoder`: the `ffmpeg -version` line, for reproducing the decode;
- `timeline`: the segments and every sample;
- `frames`: every sampled frame's own findings, regions included;
- `report`: the video-level `ForensicReport`, with `confidence` and `explanation` as for a photo.

On video findings, `timeRanges` (seconds, with first and last frame numbers) appear on indicators and key findings. `timelineAgreements` appear next to `agreements` in the confidence. `--html-report` and `batch` are for images only.

### Library usage

```swift
import ForensicLens
import VideoForensics

let config = try ConfigLoader.load(contentsOfFile: "forensiclens.yaml")
let analyzer = try VideoAnalyzer.make(config: config)   // reads the video: section, finds ffmpeg/ffprobe
let video = try analyzer.analyze(path: "clip.mp4")      // or analyze(path:only: ["gop"]) for one check

print(VideoReportTextRenderer.render(video))
for segment in video.timeline.segments {
    print(segment.timeRange.start, segment.timeRange.end, segment.analyzerIDs)
}
print(video.report.confidence?.score ?? 0)             // the same calibrated confidence as for photos
```

Depend on the `VideoForensics` product for this. A target that depends on `ForensicLens` alone never builds or loads any of it.

### Limitations

- **Platform transcoding destroys most of the signal.** Video posted to social media or a messaging app has almost always been re-encoded by that platform, often more than once, at a lower bit rate and resolution and sometimes a different frame rate. Re-encoding replaces the original keyframe and timestamp structure with the platform's own, and that new structure is regular even where the original was cut. Heavy compression and downscaling also wash out the sensor-noise fingerprint and the color-filter pattern that `prnutemporal`, `prnu`, and `cfa` read. A clean report on such a file says very little. These checks are meant for originals or near-originals: the file from the camera or phone, or an export that wasn't recompressed by a third party.
- **Encoding-structure findings have innocent explanations too.** Some situations produce the same irregularities as an edit:
  - variable frame rate recording, which most phones use in low light;
  - frames dropped during capture;
  - some cameras' keyframe-on-demand behavior;
  - joining clips in camera.

  That's why `gop` carries a reliability of 0.5 and reads as evidence, not proof. A splice that was re-encoded as a whole, with its keyframes re-placed, leaves nothing for it to find.
- **Cross-frame sensor noise needs fairly static, well-lit footage.** Video compression, fast motion, dark scenes, and especially digital stabilization weaken the fingerprint, or shift it from frame to frame. The check then reports *not assessed* (too weak) or, less often, a false inconsistency. Scene content that leaks into the noise residual can make frames of one scene agree more with each other than with frames of a different scene from the same camera, so a hard cut between very different scenes can look like a splice. A segment shorter than two sampled frames isn't reported at all.
- **Sampling can miss things.** Image checks only see sampled frames. An edit confined to a few frames between two samples goes unseen by them, though `gop` still reads every packet. Each sampled frame's finding is attributed to the whole stretch up to the next sample, so the reported times are only as precise as the sampling rate.
- **Frames aren't photos.** Video frames are chroma-subsampled and compressed with motion-compensated prediction, so some image checks behave differently than on photos:
  - `noiselevel` and `aigenerated` can react to codec smoothing;
  - `cfa` rarely survives the encode;
  - the JPEG-specific checks are not applicable unless the video is Motion JPEG.

  The per-frame reliability weights are the photo ones.
- **One video stream.** Only the first video stream is analyzed, and its rotation flag is ignored. The first audio track is analyzed alongside it (see [Audio Forensics](#audio-forensics)); subtitles and further streams are ignored.
- **Images-only output modes.** `--html-report` and `batch` handle images only; use `--json` for a video's complete report.

## Audio Forensics

ForensicLens analyzes audio too: standalone audio files and the audio track of a video. An unedited recording has one encoder's characteristics, one background, and a waveform that never jumps. A stretch spliced in from another recording, cut out, or re-saved through a different encoder tends to leave at least one of three traces:
- an abrupt jump in the waveform at the cut;
- a background noise that doesn't match the rest;
- the codec traces of a different, or earlier, encode.

Audio support is built like video support. The `AudioForensics` module holds the checks as pure functions of decoded samples and packet sizes, with no knowledge of files or FFmpeg. `VideoForensics` decodes the audio with the same `ffmpeg` and `ffprobe` processes it uses for video frames. That gives one decode path and no audio library, and FFmpeg's licensing stays as described in [Video Forensics](#video-forensics). The `ForensicLens` image library depends on neither module.

### Formats

The CLI recognizes these audio files from their leading bytes, or from their extension when the header is damaged:

| Format | Extensions | Typical codecs |
|---|---|---|
| WAV | `.wav` | PCM (8 to 32-bit, float) |
| AIFF / AIFC | `.aiff`, `.aif`, `.aifc` | PCM |
| MP3 | `.mp3` (with or without ID3) | MPEG-1/2 Layer III |
| AAC (ADTS) | `.aac` | AAC |
| M4A | `.m4a`, `.m4b` | AAC, ALAC |
| FLAC | `.flac` | FLAC |
| Ogg | `.ogg`, `.oga`, `.opus` | Vorbis, Opus, FLAC |

Audio-only Matroska (`.mka`), WebM, MP4, and MOV files are sniffed as video containers first. When they turn out to have no video stream, they fall back to audio analysis. M4A files are told apart from MP4 movies by their `ftyp` brand. Any codec your FFmpeg build decodes works inside these containers. The first audio stream is decoded, mixed down to mono (a splice or a re-encode affects every channel at once), and resampled to at most 48 kHz.

### The checks

- **Waveform continuity (`audiosplice`).** A continuous recording changes smoothly from sample to sample; even a sudden, loud sound builds up over a few milliseconds. Two pieces of audio cut together without a crossfade join at whatever values they had, so the waveform steps within a single sample: an amplitude and phase discontinuity. The check finds those steps through the waveform's second difference. A step counts when its second difference is at least 12 times (`audio.discontinuityThreshold`) both of these:
  - the typical value over the surrounding second, so it stands out from the recording;
  - the median within 5 ms of it, so it's a single-sample event and not a natural attack.

  It then compares 200 ms on either side. A level change of at least 6 dB, and a change in the spectral envelope's shape well beyond what the track shows between any neighboring stretches, each raise the weight. A lone click scores 40 to 45; a cut between two different recordings scores up to 85. With white noise, the largest second difference in a second of audio is about six times the typical one, so the threshold leaves a wide margin.
- **Codec traces (`audiocodec`).** The audio counterpart of the JPEG ghost and double-compression checks. Lossy encoders discard everything above a cutoff chosen from the bitrate: roughly 16 kHz for 128 kbit/s MP3, 11 kHz at 64 kbit/s, lower for voice settings. That leaves a sharp edge in the spectrum, and no later encode can restore what an earlier one removed. The check uses that edge three ways:
  - **Bandwidth per second.** Each one-second window's spectrum is reduced to 250 Hz bands. A cutoff is the highest edge where the level drops by at least 25 dB across a kilohertz and never comes back. Two or more windows whose bandwidth differs from the track's median by at least 1.5 kHz (`audio.bandwidthTolerance`) are reported. That catches a stretch encoded at another bitrate or by another encoder, or a lossy clip pasted into a lossless recording, even after the whole file is re-encoded.
  - **Bitrate per second**, from the packet sizes the container lists (lossy codecs only; nothing is decoded). A constant-bitrate stream should never change. A variable-bitrate stream should vary around one level, so a stretch must differ by 35% and four times the stream's own spread.
  - **An earlier, lower-quality encode** of the whole track, the counterpart of double JPEG compression. A 256 kbit/s MP3 whose audio stops at 11 kHz was most likely made from a 64 kbit/s file. A lossless file (WAV, FLAC, ALAC) with a sharp cutoff below 16 kHz was lossy-encoded before.

  What doesn't carry over from JPEG is the quantization grid. JPEG ghosts rely on an aligned 8x8 DCT grid with fixed quantization tables, while audio codecs use overlapping, adaptively switched transform windows and adapt their quantization frame by frame. So this check reads the spectrum's edge, the one trace that reliably survives decoding, rather than per-coefficient quantization.
- **Background noise (`audionoise`).** The audio counterpart of the image noise-level consistency check. Room tone, hiss, and hum stay put while speech or music comes and goes, and audio from another recording carries its own. Each half-second window's noise floor is the 10th-percentile level of its 20 ms frames, which are the quiet moments between words or notes. Two or more consecutive windows that differ from the track's median floor are reported, provided they are a minority of the track. The difference must be at least 6 dB (`audio.noiseFloorThreshold`), or three times the track's own spread when its floor naturally varies.

### On the timeline, in the confidence, in the narrative

Audio findings carry time ranges like video findings, and go through the same timeline, calibration, and narrative:
- **In a video,** they sit on the video's timeline next to the frame and encoding-structure findings. The three audio checks read their own evidence families (`audioWaveform`, `audioNoise`, and `compressionHistory` for the codec). A cut in the soundtrack that lines up with a keyframe the encoding-structure check flagged is two independent traces agreeing, and earns the agreement boost.
- **For an audio file,** the narrative speaks of "the recording" instead of "the image" or "the video".

Each audio check is weighted as a supporting signal: reliability 0.5 for the waveform, 0.55 for the codec, and 0.4 for the background (see the limitations below).

### Commands

```sh
forensiclens-cli report interview.wav                    # every audio check
forensiclens-cli report voicemail.m4a --narrative full
forensiclens-cli report podcast.mp3 --json > podcast.json
forensiclens-cli audiosplice interview.wav               # one audio check: audiosplice, audiocodec, or audionoise
forensiclens-cli report podcast.mp3 --max-audio-duration 0   # the whole track, not just the first 10 minutes
forensiclens-cli report clip.mp4                         # a video: frames, encoding structure, and its audio track
forensiclens-cli audiosplice clip.mp4                    # only the video's audio track, nothing decoded from the picture
```

An audio report has the same layout as a photo's or a video's:
- what was analyzed: format, codec, sample rate, channels, bitrate, duration, encoder tag, and how much was decoded at what rate;
- the scores and the narrative;
- the timeline;
- what the checks measured across the track: noise floor, bandwidth, and bitrate;
- the technical details and calibration.

A video report adds an "Audio track" line. If the audio track couldn't be decoded, the report says it was skipped and why, the three audio checks show as *failed*, and the CLI prints a warning on stderr. The rest of the video is analyzed as usual. `--json` prints an `AudioReport` (`file`, `container`, `audio`, `decoder`, `timeline`, `report`). A video's JSON gains `audio`, the same per-track analysis: metadata, analyzed duration and rate, findings, noise floor, bandwidth, and bitrate. It also gains `audioSkipped`. `--html-report` and `batch` are for images only. A `batch` run whose `--extensions` include audio files skips them as unreadable images, the way it skips any file it can't decode.

### Configuration and performance

```yaml
audio:
  enabled: true                  # false = refuse audio files with a message; videos are analyzed without their audio
  waveformDiscontinuity: true    # audiosplice
  discontinuityThreshold: 12     # how much a jump must stand out (min 4; lower = more sensitive, more clicks)
  noiseFloorConsistency: true    # audionoise
  noiseFloorThreshold: 6         # dB a stretch's background must differ (min 1)
  codecAnalysis: true            # audiocodec
  bandwidthTolerance: 1500       # Hz a stretch's bandwidth must differ (min 250)
  maximumDuration: 600           # seconds analyzed from the start (0 = all; --max-audio-duration)
```

FFmpeg is found the same way as for video, including `--ffmpeg` and `video.ffmpegPath`. Audio is cheap next to video frames. A track is decoded once, and every check is a pass or two over the samples plus averaged FFTs of a few frames per second. Memory is what `maximumDuration` bounds: a decoded second takes about 190 kB at 48 kHz, so the default ten minutes is about 115 MB. Raise it, or set it to 0, for longer recordings when memory allows.

### Limitations

- **Heavily compressed and re-shared audio says little.** Voice calls, voice messages, and audio that went through social-media or messaging re-encodes are low-bitrate. Often they are also resampled, mixed down, run through noise suppression, and loudness-normalized. Those steps smear waveform steps, flatten or reshape the background, and impose the platform's own uniform bandwidth on the whole file, a cut-in stretch included. A clean result on such a file is weak evidence. The checks are meant for originals: the recorder's file, or an export that wasn't recompressed by a third party.
- **The background can change for real.** The recorder moves, someone opens a window, the device or room changes mid-recording, or noise reduction kicks in, and the noise floor changes with it. A stretch with no pauses at all measures its foreground rather than its background. That's why `audionoise` has the lowest weight of the three.
- **Not every break is a cut, and not every cut breaks.** Clicks, dropouts, buffer glitches, and digital clipping in an unedited recording step the waveform too. They usually lack the level and spectral change around a real splice, so they score low, but they do score. A crossfaded edit, even a 10 ms one, leaves no step at all for `audiosplice` to find; the other two checks may still catch it. A track dense with sharp transients (crackle, heavy distortion, some percussion) is reported as *not assessed* rather than guessed at.
- **Bandwidth needs high-frequency content.** Quiet passages, and material that has little energy near the codec's cutoff (much speech, low-passed music), can't show where an encoder cut. Those windows are left out, and short or quiet tracks aren't assessed. Variable-bitrate encoders and some AAC encoders vary their bandwidth with the content, which blurs the comparison.
- **One track, mixed to mono, from the start.** Only the first audio stream is analyzed, mixed to mono. By default only its first ten minutes are analyzed (`audio.maximumDuration`). An edit affecting one channel only is diluted by the mixdown.
- **Timing in a video is approximate.** Audio times are measured from the first decoded sample and video times from the first frame. In most files both start together, but a container that offsets them shifts the audio findings on the timeline by that offset.

## Chain of Custody & Report Signing

When a report may be relied on later, it matters whether it was changed after the fact. Legal review, journalism, and internal investigations are examples. ForensicLens can sign a report when it writes it. Signing hashes the analyzed file and the report. It records those hashes together with the ForensicLens version, the time, the detectors that ran, and the configuration they ran with. It then signs that record with a key you control. Anyone with your public key can check later that the report is exactly what was produced, from that exact file.

Signing is opt-in. Without `--sign-with`, nothing changes. The report itself is never altered: the record and signature are separate files next to it.

### 1. Create a keypair (once)

```sh
forensiclens-cli generate-keypair ~/.forensiclens/custody
```

This writes two files:
- `custody.key`, the **private** key, which signs. It's created readable by you only, and an existing key is never overwritten.
- `custody.pub`, the **public** key, which verifies. Give it to whoever needs to check your reports.

The command also prints the public key's fingerprint (`SHA256:...`), which you can publish or read out to confirm someone has the right public key. The keys are Ed25519, stored as base64 between `BEGIN`/`END` lines.

Keeping the private key safe:
- Anyone who has the private key can sign reports as you.
- Keep it off shared drives, out of synced folders, out of email and chat, and out of version control (add `*.key` to `.gitignore`).
- Keep an offline backup. A lost key can't sign again, though reports it already signed still verify with the public key.
- If it may have leaked, stop using it, generate a new pair, and tell everyone who trusts the old public key that reports signed after the leak can't be relied on.

### 2. Sign a report

Add `--output` (a signed report has to be a file) and `--sign-with` to any image, video, or audio command:

```sh
forensiclens-cli report photo.jpg --output photo-report.txt --sign-with ~/.forensiclens/custody.key
forensiclens-cli report photo.jpg --json --output photo-report.json --html-report photo-report.html --sign-with ~/.forensiclens/custody.key
forensiclens-cli report interview.mp4 --output interview-report.txt --sign-with ~/.forensiclens/custody.key
forensiclens-cli audiosplice call.wav --output call-report.txt --sign-with ~/.forensiclens/custody.key
```

Next to the report, this writes:

- **`photo-report.txt.custody.json`**, the chain-of-custody record, in readable JSON. It holds:
  - the format version;
  - the tool and its version;
  - `createdAt` (UTC) and where that time came from;
  - the analyzed file's name, size, and SHA-256;
  - each report's name, role, format, size, and SHA-256 (the main report, plus the HTML report if one was written);
  - the kind of analysis, the command, the detectors whose findings are in the report, and the full configuration they ran with;
  - the signing key's fingerprint.

  Files are named without their directories, so the record doesn't reveal local paths.
- **`photo-report.txt.custody.sig`**, the detached Ed25519 signature over the record file's exact bytes. It also names the key that made it and the record's SHA-256.

The key is read before the analysis starts. A missing, malformed, or wrong-kind key, such as a public key given to `--sign-with`, stops the command with an error that says which, and nothing gets written. ForensicLens never produces an unsigned or wrongly signed report in place of a signed one. Signing works with every report format, including the calibrated confidence and narrative, since it signs the report file as written. `batch` doesn't sign yet.

### 3. Verify a report

```sh
forensiclens-cli verify-report photo-report.txt --public-key custody.pub --input photo.jpg
```

`--input` is optional. With it, verification also confirms that the file you have is the one that was analyzed. The record and signature are found next to the report; `--record` and `--signature` point elsewhere. Verification checks, in order:

| Verdict | Meaning |
|---|---|
| `PASSED` | Signed with this key; the record, every report, and (with `--input`) the analyzed file are exactly as signed. |
| `FAILED (wrong key)` | The signature names a different key than the one given. Either you have the wrong public key, or the report wasn't signed by whom you think. |
| `FAILED (custody record altered)` | The record was edited after signing. |
| `FAILED (invalid signature)` | The signature doesn't verify over the record: the signature file was tampered with or corrupted. |
| `FAILED (hash mismatch)` | A report was modified after signing; even an added space counts. |
| `FAILED (report missing)` | A report named in the record (an HTML report, say) isn't where the record says. |
| `FAILED (input mismatch)` | The `--input` file isn't the one that was analyzed. |
| `FAILED (timestamp invalid)` | A trusted timestamp is named but missing, or covers a different signature. |

Every check is listed with `[ok]` or `[FAIL]`, followed by what the signed record says: tool version, time, input, command, and detectors. The exit status is 0 when the report verifies and 3 when it doesn't. A usage error or an unreadable or malformed file exits with 1, so scripts can tell "doesn't verify" from "couldn't be checked".

### What this proves, and what it doesn't

A report that verifies proves two things. First, it is byte for byte the report that was signed, and the record names the exact file analyzed, the ForensicLens version, the detectors, and the configuration. Second, whoever signed it held the private key. Nothing more:

- **It says nothing about whether the analyzed file is authentic.** A tampered image, correctly analyzed and signed, is still just a faithfully signed record of that analysis. The signature covers the report, not the truth of what the report concludes, and the detectors' limitations apply exactly as they always do.
- **The signer is whoever holds the key.** A verified signature ties the report to the key, not to a person. That link only holds as far as the private key was kept private, and as far as the verifier got the public key from a trustworthy source. That's what the fingerprint is for.
- **The time in the record comes from the local system clock.** It is the time on the machine that signed, and anyone who controls that machine can set its clock. Without a trusted timestamp, `createdAt` shows when the signer's computer *said* it was, nothing more.
- **This is a supporting evidentiary aid, not legal advice.** It is not a substitute for legal advice about what any jurisdiction or institution will accept as proof. Rules on electronic evidence, signatures, and chain of custody differ between courts and countries. Ask a lawyer before relying on these records in a legal process.

### Trusted timestamps (RFC 3161)

An independent timestamp authority (TSA) can vouch for when the signature existed, instead of the local clock:

```sh
forensiclens-cli report photo.jpg --output photo-report.txt --sign-with custody.key --timestamp-url https://freetsa.org/tsr
```

After signing, ForensicLens sends the authority an RFC 3161 request. The request carries only the SHA-256 of the signature and a random nonce; no report, record, or file ever leaves the machine. The authority's token is saved as `photo-report.txt.custody.tsr`, and the signature file points to it. The signed record itself still says `local system clock`, because a record can't contain a timestamp of its own signature. The token is separate evidence about the signature. If the authority can't be reached or refuses, signing fails with that error rather than silently skipping the timestamp. The option is off unless `--timestamp-url` is given, so ForensicLens never contacts the network on its own.

`verify-report` checks that the token is present and covers this exact signature, and shows the authority's time. It does **not** check the authority's own signature on the token or its certificate chain. That needs a CMS and X.509 implementation, which this module doesn't have yet, so it is a documented gap. Check it with OpenSSL and the authority's CA certificate (published by the authority; `tsa-ca.pem` below). The hash that was timestamped is stored in the signature file as `timestamp.imprint`:

```sh
openssl ts -verify -in photo-report.txt.custody.tsr -token_in \
  -digest "$(jq -r .timestamp.imprint photo-report.txt.custody.sig)" \
  -CAfile tsa-ca.pem
```

Until that step is part of `verify-report`, a timestamp counts as verified only once OpenSSL has checked it. Without `--timestamp-url`, the only time is the local clock, with the limitation described above.

### Why swift-crypto

Hashing and signing are the one place in ForensicLens where a dependency is clearly the right call. Hand-written cryptography is easy to get subtly wrong, and wrong signatures don't announce themselves. ForensicLens uses [swift-crypto](https://github.com/apple/swift-crypto), Apple's open-source Swift cryptography library, for SHA-256 and Ed25519. It has the same API as CryptoKit: on macOS it uses CryptoKit itself, and on Linux the audited BoringSSL code underneath. Only the `ReportSigning` module (and through it the CLI) depends on it. The `ForensicLens` library, the image analyzers, and the WebAssembly demo still build with nothing but the Swift toolchain. The only code here that isn't from swift-crypto lays bytes out: the key file format and the small DER encoder for timestamp requests. Neither computes anything cryptographic.

## REST API & Docker

`forensiclens-server` serves the same analysis pipeline over HTTP, so another system (a moderation pipeline, an internal review tool, a CI check) can send a file and get a report back without wrapping the CLI. It calls straight into the same `ForensicLensEngine` and video and audio analyzers the CLI uses, so a report from the API is exactly what `forensiclens-cli report <file> --json` prints for the same file and config.

Images are analyzed while the request waits. Video and audio take longer, so they go through a job queue: submit the file, poll the job, fetch the report.

### Running it with Docker

The image bundles the server with FFmpeg (for video and audio) and libheif and libwebp (for HEIF/HEIC and WebP), so every format works out of the box:

```bash
docker build -t forensiclens-server .
docker run --rm -p 127.0.0.1:8080:8080 forensiclens-server
```

Or with the example [`docker-compose.yml`](docker-compose.yml), which also sets an API key:

```bash
export FORENSICLENS_API_KEY=$(openssl rand -hex 32)
docker compose up -d
curl http://127.0.0.1:8080/health
```

Inside the container the server listens on all interfaces, since a published port can't reach it otherwise. Both examples publish the port on `127.0.0.1` only, so it's still reachable from this machine only. `scripts/docker/smoke-test.sh` builds the image and checks the health endpoint, an image analysis, and a video job through it. CI runs it on every push (`.github/workflows/docker.yml`).

### Running it without Docker

```bash
swift build -c release --product forensiclens-server
.build/release/forensiclens-server            # http://127.0.0.1:8080
.build/release/forensiclens-server --help
```

Video and audio need FFmpeg installed, as for the CLI (see [Setting up FFmpeg](#setting-up-ffmpeg)). The server builds on macOS and Linux. Its web framework doesn't support Windows, so on Windows `Package.swift` leaves the server out and everything else builds as before.

### Options

Each option can also be set through the environment variable shown. An option on the command line wins over its variable.

| Option | Variable | Default | |
|---|---|---|---|
| `--host` | `FORENSICLENS_HOST` | `127.0.0.1` | Address to listen on. |
| `--port` | `FORENSICLENS_PORT` | `8080` | |
| `--api-key-file` | `FORENSICLENS_API_KEY_FILE` | none | File holding the API key. `FORENSICLENS_API_KEY` sets the key directly. |
| `--workers` | `FORENSICLENS_WORKERS` | `2` | Asynchronous jobs analyzed at once. |
| `--queue-capacity` | `FORENSICLENS_QUEUE_CAPACITY` | `16` | Jobs that may wait for a worker; beyond that, new jobs get 503. |
| `--report-ttl` | `FORENSICLENS_REPORT_TTL` | `900` | Seconds a finished job's status and report stay available. |
| `--max-upload-mb` | `FORENSICLENS_MAX_UPLOAD_MB` | `256` | Largest upload accepted, in MiB. Uploads are held in memory while they arrive. |
| `--max-batch-files` | `FORENSICLENS_MAX_BATCH_FILES` | `50` | Most files in one batch of the [review dashboard](#review-dashboard). |
| `--work-dir` | `FORENSICLENS_WORK_DIR` | a new temporary directory | Where uploads are kept while they're analyzed. |
| `--persist-dir` | `FORENSICLENS_PERSIST_DIR` | off | Keep every upload, report and review batch here. |
| `--config` | `FORENSICLENS_CONFIG` | `forensiclens.yaml` | The analysis config, as for the CLI. Defaults if missing. |
| `--plugins` | `FORENSICLENS_SERVER_PLUGINS` | off | Load [plugin](#plugin-api) detectors from this directory. Install only plugins you trust. |

### Endpoints

The complete reference is [`openapi.yaml`](openapi.yaml) (OpenAPI 3.1), which every endpoint, status code, and schema is described in. Generate a client from it rather than writing one by hand. A test checks that it lists exactly the routes the server has.

| Method and path | What it does |
|---|---|
| `GET /health` | `{"status":"ok","version":...,"queue":{...}}`, with how many jobs are queued and running. Never needs the API key. |
| `POST /analyze` | Analyzes an image and answers `200` with its report. Video and audio get `422` with code `use_async_endpoint`. |
| `POST /analyze/async` | Queues an image, video, or audio file. Answers `202` with the job and a `Location` header, or `503` with `Retry-After` when the queue is full. |
| `GET /jobs/{id}` | The job's `status` (`queued`, `running`, `complete`, or `failed`), its timestamps, its `kind`, and on failure an `error` saying why. |
| `GET /jobs/{id}/report` | The report of a complete job. `409` while it's still queued or running (`job_not_finished`), or when it failed (`job_failed`). |
| `GET /dashboard`, `/batches...` | The [review dashboard](#review-dashboard) and its endpoints. |

Uploads are `multipart/form-data` with the file in a field named `file`. The format is recognized from the file's content the same way the CLI recognizes it, so the filename doesn't matter (its extension only helps with a video whose header is damaged). The server always runs the full `report` analysis with the config it started with.

Every error has the same body, with a stable `code` to branch on and a `message` for people:

```json
{"error": {"code": "unsupported_media_type", "message": "\"notes.txt\" isn't an image, video, or audio format ForensicLens recognizes (see `forensiclens-cli formats`)"}}
```

The codes are `bad_request` (not a multipart upload, no `file` field, an empty file), `unauthorized`, `payload_too_large`, `unsupported_media_type`, `use_async_endpoint`, `analysis_failed`, `job_not_found` (unknown, malformed, or expired id), `job_not_finished`, `job_failed`, `queue_full`, `persistence_failed`, `not_found`, and `internal_error`. The batch endpoints add `batch_not_found`, `file_not_found`, `batch_full`, `cross_site_request` and `host_not_allowed`.

### Example requests

```bash
# An image, analyzed while the request waits
curl -F file=@photo.jpg http://127.0.0.1:8080/analyze

# A video: queue it...
curl -F file=@clip.mp4 http://127.0.0.1:8080/analyze/async
# {"id":"0b5c6a1e-...","status":"queued","kind":"video","statusURL":"/jobs/0b5c6a1e-...",...}

# ...poll until "status" is "complete" (or "failed", with an "error")...
curl http://127.0.0.1:8080/jobs/0b5c6a1e-...

# ...and fetch the report
curl http://127.0.0.1:8080/jobs/0b5c6a1e-.../report

# With an API key configured, every request but /health sends it
curl -H "X-API-Key: $FORENSICLENS_API_KEY" -F file=@photo.jpg http://127.0.0.1:8080/analyze
```

### Security and data retention

**This is not a hardened internet-facing service.** It has no TLS of its own, no rate limiting, and no access control beyond one optional shared key. It's meant for this machine or a trusted internal network:

- **It listens on `127.0.0.1` by default.** Nothing beyond this machine can reach it until you pass `--host 0.0.0.0` (or publish the Docker port more widely).
- **The API key is basic access control, not authentication.** When one is set (`FORENSICLENS_API_KEY`, or `--api-key-file` to keep it out of the process list), every request except `GET /health` and the dashboard's page itself must send it in `X-API-Key`, or gets `401`. It's a single shared secret, compared in constant time, and sent in the clear unless something in front adds TLS.
- **To serve other machines, put it behind your own reverse proxy and auth layer**, which terminates TLS, authenticates callers, limits request rates and sizes, and logs access. Don't expose it to the public internet directly.
- **Nothing is retained by default.** An upload is written to a private directory (readable by the server's user only) under a random name, and deleted as soon as its analysis ends, whether it succeeded or not. A synchronous report exists only in its response. An asynchronous job's status and report are kept in memory for `--report-ttl` seconds after it finishes (15 minutes by default), then deleted, after which its id answers `404`. Whatever is left in the upload directory on shutdown is deleted too.
- **Persistence is opt-in.** With `--persist-dir`, each upload and its report are also kept in `<dir>/<id>/` (`upload.<ext>` and `report.json`, where `<id>` is the job's id, or for a synchronous request the `X-ForensicLens-Persisted-ID` response header), and the server never deletes them. If that directory can't be written, the request or job fails with `persistence_failed` rather than quietly keeping nothing. In Docker, mount a volume the image's `forensiclens` user can write.
- **Uploads are buffered in memory** up to `--max-upload-mb` (256 MiB by default) before anything is analyzed. Size the limit, `--workers`, and `--queue-capacity` to the memory you have.

### Limitations

- **One node, in memory.** The job queue lives in the server process: no clustering, no horizontal scaling, no shared state between instances. Jobs that are queued or running when the server stops are lost, and so are finished results not yet fetched. Running several instances behind a load balancer doesn't work for the asynchronous flow, since a job can only be polled on the instance that accepted it.
- **No per-request options.** Every request runs the full `report` analysis with the config the server started with. Run separate instances for different configs.
- **Video and audio need FFmpeg**, as for the CLI. Without it, image analysis works and video and audio jobs fail with an error saying FFmpeg is missing. The Docker image includes it.
- **No streaming of large uploads to disk**, as noted above, and no resumable uploads.

### Why Vapor

The server is built on [Vapor](https://vapor.codes), a widely used Swift web framework on Apple's SwiftNIO that runs on macOS and Linux, for the same reason signing uses swift-crypto rather than hand-written cryptography. HTTP parsing, keep-alive, request size limits, and multipart decoding are easy to get subtly wrong, and mistakes there are security bugs. It's isolated the same way: only the `ForensicLensServer` target and the `forensiclens-server` executable depend on it. The `ForensicLens` library, the CLI, and the WebAssembly demo don't, and `swift build --product forensiclens-cli` never compiles it. The job queue (`Sources/JobQueue`) has no dependencies at all, and routing (`Sources/ForensicLensServer/Routes`) is kept apart from the code that hands an upload to the analyzers (`Sources/ForensicLensServer/Analysis`), which holds no analysis logic of its own.

## Review Dashboard

The CLI and the web demo show one file at a time. The review dashboard is for a batch: submit many images, videos and recordings, sort them by suspicion, look into what was found, compare files side by side, and record a decision about each. It's part of `forensiclens-server` (see [REST API & Docker](#rest-api--docker)) and runs entirely on your machine.

**Scores are supporting signals, not verdicts.** A high score doesn't prove manipulation, and a low one doesn't prove a file is authentic. The dashboard helps decide what to look at first. The decision is the reviewer's.

### Starting it

```bash
swift build -c release --product forensiclens-server
.build/release/forensiclens-server
```

Then open <http://127.0.0.1:8080/dashboard>. In Docker it's at the same address, with FFmpeg included:

```bash
docker build -t forensiclens-server .
docker run --rm -p 127.0.0.1:8080:8080 forensiclens-server
```

Finished batches are deleted after 15 minutes by default, which is short for a long review. To allow more time, larger batches, or keep them:

```bash
.build/release/forensiclens-server --report-ttl 14400 --max-batch-files 200     # four hours
.build/release/forensiclens-server --persist-dir ./reviews                      # until you delete them
```

Video and audio need FFmpeg, as everywhere in ForensicLens. To include [plugin](#plugin-api) detectors, build the helper they run in and name the plugins directory. The server never loads plugins from the CLI's default locations:

```bash
swift build -c release --product forensiclens-plugin-host
.build/release/forensiclens-server --plugins ~/my-plugins
```

### Using it

- **Add files** by dropping them on the page or with *Choose files*. They're uploaded one at a time and go through the server's job queue. The page waits when the queue is full. A corrupt or unsupported file is marked *Failed* with the reason, and the rest carry on.
- **The overview** lists each file's type, status, calibrated score, the detectors that fired, and your decision. Click *File*, *Status* or *Calibrated score* to sort, and filter by type, detector and score range. A file no detector could assess is *Inconclusive*, not 0, and sorts last.
- **A file's page** has the narrative report and every detector's result. A check that doesn't apply says *Not applicable* instead of showing a score. Images show the flagged regions, with a checkbox for each detector. Videos and recordings show a timeline of when something was found. Plugin detectors look the same as built-in ones.
- **To compare**, tick two or more files and press *Compare*. Scores and detector results line up in rows, and zooming or moving one picture does the same in the others.
- **To review**, mark a file *Unreviewed*, *Cleared* or *Needs attention*, with a note if you like. Decisions are stored apart from the analysis and never change a result or a score.

Everything works from the keyboard. In a picture, `+` and `-` zoom, the arrow keys move, and `0` fits it again. Statuses always have a symbol and a word, so none depends on color.

Pictures are shown from the files you picked, in the browser's memory, because the server deletes its copy after the analysis. After reloading the page, a file's page offers to pick the file again. That only opens it in the browser and doesn't upload it.

### Exporting

*Export JSON* and *Export CSV* download the whole batch with every decision and note. The JSON has each file's full report, with the review next to it. The CSV has one row per file: name, type, status, calibrated score, verdict, detectors that fired, checks that didn't apply, error, review status, note, and when it was reviewed.

In the CSV, a cell that a spreadsheet could run as a formula (starting with `=`, `+`, `-` or `@`) gets a leading apostrophe, so a file named `=HYPERLINK(...)` stays text.

### Batches from a script

The page uses ordinary endpoints, described in [`openapi.yaml`](openapi.yaml):

| Method and path | What it does |
|---|---|
| `POST /batches`, `GET /batches` | Starts a batch, or lists them. |
| `POST /batches/{id}/files` | Adds one file, in a `multipart/form-data` field named `file`. `409` when the batch is full, `503` when the queue is. |
| `GET /batches/{id}` | The files with their status, score, detectors and review. Takes `sort` (`score`, `name`, `status`), `order` (`asc`, `desc`), `kind`, `minScore`, `maxScore` and `detector`. |
| `GET /batches/{id}/files/{fileID}/report` | One file's full report. |
| `PUT /batches/{id}/files/{fileID}/review` | Records `{"status": "cleared", "note": "..."}`. The other statuses are `unreviewed` and `needsAttention`. |
| `GET /batches/{id}/export` | The export, with `format=json` or `format=csv`, and the same sorting and filtering. |

```bash
batch=$(curl -s -X POST http://127.0.0.1:8080/batches | python3 -c 'import json, sys; print(json.load(sys.stdin)["batch"]["id"])')
curl -F file=@photo.jpg "http://127.0.0.1:8080/batches/$batch/files"
curl "http://127.0.0.1:8080/batches/$batch?sort=score&order=desc"
curl -o batch.csv "http://127.0.0.1:8080/batches/$batch/export?format=csv"
```

### Security

- **Local by default, behind the same API key.** The server listens on `127.0.0.1` unless told otherwise. With an API key set, every batch endpoint needs it. Only the page itself opens without one, since a browser can't send a key when it opens an address; it holds no data and asks for the key. The key stays in the page's memory and is never stored.
- **File names, notes, metadata and plugin output are untrusted.** The page only ever inserts them as text. Its Content-Security-Policy allows nothing but the server's own scripts and styles, and has the browser refuse any string inserted as HTML. Nothing is loaded from or sent to another site.
- **Other websites can't use it through your browser.** Requests that change something are refused if another site made them. Without an API key, the batch endpoints also answer only at `localhost`, an IP address or the `--host` name, which stops a website that points its own name at your machine. To use another host name, set an API key.
- **Limits and cleanup are the server's.** Each file is limited by `--max-upload-mb` (256) and each batch by `--max-batch-files` (50). Batches are deleted with their reports and reviews `--report-ttl` seconds after their last file finished.

### Limitations

- **A single-user local tool.** There are no accounts or roles, and no record of who made a decision. If two people use the same server, the last decision about a file wins.
- **Batches expire** with the server's TTL, reviews and notes included, and reviewing doesn't extend it. Export before then, or use `--persist-dir`, which keeps batches (in `<dir>/batches`), reports and uploads until you delete them. A file still being analyzed when the server stops has to be added again.
- **Pictures aren't kept by the server**, as described above. A browser that can't display a format, such as HEIC outside Safari, shows the regions without the picture.
- **Videos and recordings aren't played**, only their timeline is shown.
- **The Docker image can't run plugins.** It doesn't include the helper they run in.
- **Scores aren't verdicts.** Every detector's own limitations, described in its section of this README, apply here too.

## Plugin API

Third-party detectors can be added without changing ForensicLens. A plugin is a shared library (`.dylib` on macOS, `.so` on Linux) with a JSON manifest next to it. It provides one or more detectors. Each detector receives decoded pixels or audio plus metadata, and returns a finding with the same shape as a built-in check's: a score, a summary, and indicators that can point at regions of an image or stretches of a recording. Plugin findings go through the same calibrated confidence, plain-language narrative, HTML overlays and video/audio timeline as the built-in ones. The manifest supplies each detector's wording and calibration.

Without a plugins directory nothing changes. Plugin loading lives in its own module (`ForensicLensPlugins`), which the `ForensicLens` library never depends on.

### Trying the example plugin

[`Examples/FlatRegionsPlugin`](Examples/FlatRegionsPlugin) is a complete plugin with two detectors:
- `example.flatregions` flags untextured blocks in images and video frames.
- `example.clipping` flags clipped stretches in audio.

```bash
swift build -c release --product ExampleFlatRegionsPlugin
mkdir -p ~/.forensiclens/plugins/flatregions
cp Examples/FlatRegionsPlugin/forensiclens-plugin.json ~/.forensiclens/plugins/flatregions/
cp .build/release/libExampleFlatRegionsPlugin.* ~/.forensiclens/plugins/flatregions/

forensiclens-cli detectors                       # built-in checks and plugin detectors
forensiclens-cli report photo.png                # plugin detectors run alongside the built-in ones
forensiclens-cli example.flatregions photo.png   # just this detector
```

Every run that loads plugins logs to stderr what loaded and what was skipped, and why:

```
Plugin loaded: Flat Regions (example) 1.0.0 by ForensicLens examples -- example.flatregions, example.clipping
Plugin skipped: broken-plugin: it targets plugin API version 2, but this version of ForensicLens supports 1; the plugin needs an update (or ForensicLens does)
```

### Writing a detector

A detector is a Swift type conforming to `ForensicDetector`, from the `ForensicLensPluginAPI` library product. The plugin exports one C entry point that registers its detectors:

```swift
import ForensicLensPluginAPI

struct Overexposure: ForensicDetector {
    let identifier = "acme.overexposure"
    let inputKinds: Set<PluginInputKind> = [.image]

    func analyze(_ input: PluginInput) throws -> PluginFinding {
        guard let pixels = input.pixels else {
            return .notApplicable(identifier, reason: "No decoded pixels")
        }
        // ... examine pixels.luma(x:y:) ...
        return PluginFinding(analyzerID: identifier, score: 40, summary: "One blown-out region.",
                             indicators: [PluginIndicator(message: "Clipped highlights.", weight: 40,
                                                          regions: [PluginRegion(x: 10, y: 10, width: 64, height: 64)])])
    }
}

@_cdecl("forensiclens_plugin_v1")
public func forensiclensPluginV1() -> UnsafeRawPointer {
    PluginExport.register([Overexposure()])
}
```

The manifest, `forensiclens-plugin.json`, declares the following:
- the plugin's identity: identifier, name, version and author;
- the plugin API version it targets;
- the library's base name;
- for each detector: its identifier (namespaced, like `acme.overexposure`), the inputs it examines, the wording reports use, and its calibration (evidence family, reliability, score ceiling).

[Writing a ForensicLens Plugin](docs/writing-a-plugin.md) covers all of it step by step.

### How plugins are loaded

1. **Discovery.** Plugins are looked for in this order:
   - `--plugins <dir>`;
   - `plugins.directory` in `forensiclens.yaml`;
   - the `FORENSICLENS_PLUGINS` environment variable;
   - `~/.forensiclens/plugins` if it exists.

   Each subdirectory holding a `forensiclens-plugin.json` is a plugin.
2. **Validation, before any code is loaded.** The manifest is parsed and checked:
   - required fields;
   - identifier syntax;
   - no clash with a built-in check's identifier;
   - a supported plugin API version;
   - a library file that exists inside the plugin's own folder.

   A plugin that fails any of these is skipped with a log line saying why.
3. **Loading.** The library is loaded with `dlopen` and its `forensiclens_plugin_v1` entry point is looked up. The plugin API version the library was built for, and the detectors it provides, must match the manifest. A library that can't be loaded, lacks the entry point, or disagrees with its manifest is skipped. So is a plugin whose identifier or detectors another plugin already took. ForensicLens never stops because of a plugin.

### Isolation and timeouts

By default (`plugins.isolation: process`), each call runs in a small helper process, `forensiclens-plugin-host`, which is built and installed next to `forensiclens-cli`.
- **Timeouts.** A call that takes longer than `plugins.timeout` seconds (default 30) is killed. The plugin is then skipped for the rest of the run, and its findings say why.
- **Crashes.** A plugin that crashes takes down only its helper. ForensicLens reports the crash as that detector's failure and carries on.

`isolation: in-process` calls the plugin directly. It's faster, but it has neither protection. A hung call is abandoned after the timeout (its thread can't be stopped), and a crash takes ForensicLens down with it.

### Where plugin detectors run

| Declared input | Runs on | Results appear in |
|---|---|---|
| `image` | every still image, on the whole decoded image (never tile by tile) | findings, confidence, narrative, HTML overlays |
| `video` | every frame sampled from a video | the frame findings, combined into the video's findings and timeline like the built-in image checks |
| `audio` | the decoded mono track of an audio file or a video's soundtrack, after the built-in audio checks | findings, confidence, narrative, and the timeline (from its time ranges) |

A plugin finding whose summary says "not applicable" or "not assessed" is counted as such, exactly like a built-in check's. A plugin that fails, times out or crashes is counted as a failed check: neither evidence for manipulation nor against it. Whatever a plugin returns is bounded before it reaches a report:
- its score and weights are clamped;
- its text, indicators, regions and time ranges are capped;
- its identifier is forced to the detector that was asked.

### CLI and configuration

| | |
|---|---|
| `forensiclens-cli detectors` | Lists every detector, built-in and plugin, with where it comes from, what it examines, and whether it runs. Plugins that were skipped are listed with the reason. |
| `forensiclens-cli <detector-id> <file>` | Runs just that detector, as `ela` or `audiosplice` do. |
| `--disable <ids>` | Comma-separated detectors not to run this time, built-in or plugin. |
| `--plugins <dir>` / `--no-plugins` | Load plugins from `<dir>` for this run, or none at all. |

```yaml
plugins:
  enabled: true
  directory: ~/forensic-plugins     # empty: $FORENSICLENS_PLUGINS, then ~/.forensiclens/plugins
  disabled: [example.clipping]      # load, but don't run
  timeout: 30                       # seconds per call, 1-3600
  isolation: process                # or in-process
```

### Limitations

- **No sandboxing.** A plugin is native code running with ForensicLens's own privileges. It can read and write your files, use the network, and start programs, including from the helper process. Install plugins only from sources you trust, as you would any other program. Process isolation protects ForensicLens from a plugin's crashes and hangs, not from what its code deliberately does.
- **The timeout guards against hangs, not harm.** It bounds how long a call takes, not what the call does in that time. With `in-process` isolation a timed-out call is abandoned rather than stopped, and its thread keeps running until it returns.
- **Calibration is the plugin author's claim.** The reliability, evidence family and score ceiling in a manifest feed the confidence score as declared. ForensicLens can't verify them. `forensiclens-cli detectors` and each report's technical appendix show where every detector came from.
- **API versioning isn't a guarantee against every change.** The plugin API version covers the boundary: the function table, the request and response encoding, and the meaning of `PluginInput` and `PluginFinding`. A plugin built for an unsupported version is refused, not loaded. But a major internal refactor can still change something a plugin relies on implicitly, such as which metadata keys are set or how frames are sampled, and plugins may then need an update.
- **A process per call.** Process isolation starts the helper for every call. That's cheap next to analyzing an image, but noticeable for many tiny inputs.
- **Platforms.** Plugins load on macOS and Linux. Windows is not supported, and the WebAssembly demo can't load native code.
- **Same toolchain.** Build a plugin with the same Swift compiler as the ForensicLens it runs in. The boundary is plain C, but each plugin links its own copy of the Swift runtime libraries.

### Why `dlopen`, and not SwiftPM plugins

SwiftPM's "plugins" are build tools and commands that run while a package is built. They can't add code to an already-built program, and compiling detectors in through SwiftPM would mean rebuilding ForensicLens for every plugin. Loading Swift code at run time and calling it with Swift types doesn't work either. ForensicLens's types aren't compiled for a stable ABI, and a module duplicated in a plugin would get its own, incompatible copies of every type.

So the boundary is plain C. A plugin exports one `@_cdecl` function, `forensiclens_plugin_v1`, which returns a versioned table of C function pointers. Inputs and findings cross as bytes: JSON for structure, raw pixels or samples alongside. ForensicLens loads the library with `dlopen`, which behaves the same on macOS and Linux. The manifest is checked before loading, the API version is checked against both the manifest and the library, and calls run in a separate process. Together these turn a broken or mismatched plugin into a log line rather than a crash. Libraries are never unloaded, since unloading Swift code isn't safe. [Writing a ForensicLens Plugin](docs/writing-a-plugin.md#14-why-a-shared-library-and-not-a-swiftpm-plugin) has more on this.

## Web Demo

`web/` is a static page that runs the full analysis pipeline in the browser: every analyzer the CLI runs, from ELA and EXIF/metadata through the AI-generated image check and the noise-level check. It uses the same `ForensicLensEngine` and analyzers as the CLI, compiled to WebAssembly. Pick or drag in an image to get the overall suspicion score, a "What this means" card with the calibrated confidence and the plain-language explanation (with the check-by-check walkthrough behind a disclosure), each analyzer's score, summary, and indicators, and the flagged regions drawn over the image (one toggleable color per analyzer, as in the HTML report). A "Try a sample" button loads a bundled copy-move forgery.

**Privacy: the image never leaves your browser.** The file is read locally and analyzed inside the page's own WebAssembly module, in a web worker. Nothing is uploaded. The only network requests are the page's own static files (HTML, CSS, JavaScript, `forensiclens.wasm`, and the sample if you click it). The page's Content-Security-Policy blocks requests to any other origin. The module itself has no file system or network access: its WASI host (`web/wasi-shim.js`) provides only a clock, random numbers, and console output.

### Building

You need a Swift toolchain (6.2 or newer) plus the **Swift SDK for WebAssembly** for *exactly* that toolchain version. The SDK is published on swift.org, maintained with the SwiftWasm project. The URL and checksum for each release are on the [getting-started page](https://www.swift.org/documentation/articles/wasm-getting-started.html). For Swift 6.2.4, for example:

```sh
swift sdk install \
  https://download.swift.org/swift-6.2.4-release/wasm-sdk/swift-6.2.4-RELEASE/swift-6.2.4-RELEASE_wasm.artifactbundle.tar.gz \
  --checksum 32fdb8772d73bb174f77b5c59bc88a0d55003d75712832129394d3465158fb43
```

Then build:

```sh
scripts/wasm/build.sh                     # finds the installed Wasm SDK; or SWIFT_SDK=<id from `swift sdk list`>
```

That writes `web/forensiclens.wasm`. If Binaryen's `wasm-opt` is on your `PATH`, the script also runs it, shrinking the module by about 20%; `WASM_OPT=0` skips it. The `.wasm` is a build output and is ignored by git.

### Running locally

```sh
python3 -m http.server --directory web 8000
# then open http://localhost:8000
```

It has to be served over HTTP. Browsers won't run module workers or fetch WebAssembly from a `file://` page. Any static server works.

To check a build without a browser, `node web/smoke-test.mjs` (Node.js 20 or newer) loads the module through the same JavaScript the page uses. It checks that the bundled copy-move sample is detected, that a uniform image scores 0, and that PRNU and CFA each flag exactly a synthetic spliced block. It checks that corrupt, truncated, empty, and unsupported input each come back as a clear error without breaking the module. It also checks that running analyzers one at a time and combining them gives the same score as one full run. Finally it prints per-analyzer timings.

### What runs, and what doesn't

- All ten analyzers run with the default configuration, exactly as `forensiclens-cli report` does without a config file, and the explanation is written at full verbosity. It's the same code, so the same image should give the same scores and regions. The smoke test checks the outcomes the native test suite checks.
- Formats are the same as the CLI, except HEIF/HEIC and WebP: their decoders are libheif and libwebp, which a WebAssembly module can't load, so the page reports that it can't decode them. JPEG and PNG are decoded by the same pure-Swift decoders as the CLI, so they get every analyzer, BMP and PPM/PGM too (see [Supported Formats](#supported-formats)). A JPEG the decoder doesn't handle (CMYK, 12-bit, ...) gets metadata analysis, and the page says why its pixels weren't decoded. For a JPEG the page also shows the quality estimated from its quantization table, and draws the overlays turned to match the browser's upright view of a photo with an EXIF orientation. Other formats get an "Unrecognized image format" error. The page previews JPEG, PNG and BMP with the browser's own decoder and PPM/PGM with a small JavaScript decoder (`web/pnm.js`).
- There's no config file, no PRNU `--reference` mode (it needs a folder of camera images), and no batch mode.

### Performance

The page loads a large module once: about 44 MiB after `wasm-opt` (17 MiB gzipped), most of it Foundation and its Unicode (ICU) data. A static host that compresses responses, as GitHub Pages does, sends the gzipped size. Analysis then runs in a web worker, one analyzer at a time, with a progress bar naming the analyzer currently running, so the page stays responsive.

Measured in Node.js 22 (the same V8 engine as Chrome) on a GitHub-hosted runner, for synthetic demosaiced RGB images:

| Image | Total | ELA | Clone | JPEG ghost | PRNU | CFA | Metadata, double compression |
|---|---|---|---|---|---|---|---|
| 512x512 | 0.8-1.4 s | 0.22-0.37 s | 0.20-0.32 s | 0.26-0.44 s | 0.06-0.09 s | 0.05-0.07 s | < 0.05 s |
| 1024x1024 | 3.5-6.3 s | 0.81-1.39 s | 1.37-2.69 s | 0.98-1.67 s | 0.18-0.29 s | 0.12-0.19 s | < 0.05 s |

The ranges span two runs on shared runners, which differed by about 1.7x across the board. WebAssembly runs single-threaded. Clone detection's block matching is quadratic in the number of textured blocks, so it dominates on larger, detailed images. Extrapolating from the table, a detailed 12-megapixel photo could take several minutes and much more memory; that wasn't measured. PRNU and CFA stay comparatively cheap, because PRNU caps its working resolution (`maximumWorkingDimension`) and CFA is linear in pixel count. JPEG ghost detection is linear too, at about 1.2x ELA, from its 11 re-compression passes.

### How it's built

- **Target: `wasm32-unknown-wasi`.** It's the only Swift WebAssembly target with both a C library (which the `CStbImage` decoders need) and Foundation (which the analyzers use for formatting, calendars, and JSON). `wasm32-unknown-unknown` and Embedded Swift (`*_wasm-embedded` SDKs) have neither. Browsers don't implement WASI, so the page supplies the few WASI calls the Swift runtime makes and answers the rest with "not supported".
- **A separate package.** `wasm/Package.swift` depends on the main package by path, so the main `Package.swift`, its targets, the CLI, and the native tests are untouched. Its one target, `forensiclens-wasm`, is linked as a WASI *reactor*: initialized once, then called repeatedly, rather than run once like a command. `WebAnalysisAPI.swift` holds plain Swift glue over the existing engine (bytes in, JSON out, errors as JSON), and `Exports.swift` exposes it as five C-ABI functions.
- **Shared code needed one change.** No detector used an API missing under WASI. The only change is in `DaubechiesWavelet`: Swift 6.2 targeting WebAssembly couldn't type-check one one-line `map` closure in reasonable time, so it's now written as an equivalent loop, with no behavior change on any platform.
- **Robustness.** `web/forensiclens.js` creates a fresh module instance for every call. If the engine ever traps, only that call fails, with a readable error, and the page keeps working. Undecodable input never reaches a trap: it's rejected with a message such as "Unrecognized image format" or "Could not decode the image: ...".

### Hosting (optional, not set up)

The page is plain static files, so any static host works once `web/forensiclens.wasm` is built. One way to put it on GitHub Pages: a workflow that installs Swift and the matching Wasm SDK, runs `scripts/wasm/build.sh`, and publishes `web/` with `actions/upload-pages-artifact` and `actions/deploy-pages`. Pages serves `.wasm` with the right MIME type and compresses it. This repository doesn't do that yet.

## Configuration reference (`forensiclens.yaml`)

Every key is optional; anything you omit just falls back to the built-in default. See `Sources/ForensicLens/Config/ForensicLensConfig.swift` for the typed `Codable` definitions these map onto.

```yaml
ela:
  enabled: true
  elaQualityLevels: [70, 80, 90] # recompressed & combined at every level listed; consistency across levels drives the score
  errorThreshold: 28          # per-region mean error (0-255) considered "hot"
  flaggedRegionFraction: 0.015 # image area fraction that must be "hot" to flag

metadata:
  enabled: true
  flagMissingExif: false
  suspiciousSoftwareKeywords: [photoshop, gimp, lightroom, "affinity photo", pixelmator, snapseed, "paint.net", picsart]
  maxTimestampDriftSeconds: 2592000  # 30 days
  maxGPSTimestampDriftSeconds: 300   # 5 minutes; GPS timestamp vs. DateTimeOriginal
  maxDigitizedDriftSeconds: 300      # 5 minutes; DateTimeDigitized vs. DateTimeOriginal

cloneDetection:
  enabled: true
  blockSize: 16
  blockStride: 8
  minimumBlockVariance: 20
  similarityThreshold: 6
  minimumBlockDistance: 24          # also the min. distance between matched keypoints
  featureMatchingEnabled: true      # rotation/scale-tolerant second pass; false = block matching only
  minimumMatchedKeypoints: 12       # keypoint matches that must agree on one transform to report a clone
  ransacReprojectionThreshold: 3    # RANSAC inlier threshold, in pixels
  maximumKeypoints: 2000            # keypoint cap per image; matching cost is quadratic in this

doubleCompression:
  enabled: true
  acCoefficientRow: 1     # row (0-7) of the 8x8 DCT coefficient to histogram
  acCoefficientColumn: 1  # column (0-7) of that coefficient
  periodicityThreshold: 0.24 # fraction of histogram spectral energy in one peak that counts as periodic

tiling:
  enabled: true            # master switch; false always processes as a single block
  tilingThreshold: 4096    # max(width, height) in px above which an image is tiled
  tileSize: 1024           # side length, in px, of each tile's core region
  tileOverlap: 64          # px of extra context on each side; must be a multiple of 8

prnu:
  enabled: true
  blockSize: 64                  # px per compared block, at working resolution (min 16)
  correlationThreshold: 0.5      # blocks with a noise-consistency score (0-1) below this are flagged
  maximumWorkingDimension: 2048  # larger images: downsampled for the local check, center-cropped for --reference
  # referenceFolder: path/to/reference-images   # same-camera images for fingerprint verification (or --reference)

cfa:
  enabled: true
  blockSize: 64                  # px per compared block (min 16, rounded up to even)
  consistencyThreshold: 0.3      # blocks below this fraction of the image's typical Bayer-pattern strength are flagged

jpegGhost:
  enabled: true
  minimumQuality: 50             # re-compression sweep range (1-100)...
  maximumQuality: 100
  qualityStep: 5                 # ...and step; each level is one full re-compression of the image
  blockSize: 32                  # px per compared block (min 16, rounded up to a multiple of 8)
  disagreementThreshold: 10      # quality points a block's ghost must differ from the image's to be flagged

thumbnail:
  enabled: true
  similarityThreshold: 0.7       # below this thumbnail/main similarity (-1 to 1) = content mismatch; aspect ratio is reported separately

aiGenerated:
  enabled: true
  spectralSensitivity: 0.5       # 0-1; lattice peak must be 10^(2 - this)x its spectral background (~32x)
  prnuAbsenceThreshold: 0.5      # 0-1; share of blocks that must carry sensor-like noise; 0 disables the signal
  singleSignalWeight: 0          # 0 = both signals must agree, 0.5 = average, 1 = either suffices

noiseLevel:
  enabled: true                  # cheapest pixel analyzer; can stay on with the heavy ones off
  blockSize: 64                  # px per compared block (min 16)
  smoothThreshold: 0.5           # below this fraction of the typical noise level = too smooth (0.01-0.99)
  noisyThreshold: 2.0            # above this multiple of the typical noise level = too noisy (min 1.01)

report:
  narrative: true                # false = no plain-language explanation; the calibrated confidence is always included
  narrativeVerbosity: brief      # brief | full (full adds a check-by-check walkthrough); --narrative overrides both

decoding:
  jpegPixels: true               # false = the 3.6 behavior: JPEGs get metadata-only analysis (EXIF, thumbnail), pixel detectors skip them

video:                           # video files only; see "Video Forensics"
  enabled: true                  # false = refuse video input with a message
  sampleEverySeconds: 2          # one frame every N seconds (--sample-every)
  sampleEveryFrames: 0           # every Nth frame instead; 0 = use sampleEverySeconds (--sample-every-frames)
  maximumFrames: 12              # at most this many frames, spread over the whole video (1-1000; --max-frames)
  maximumFrameDimension: 0       # scale frames to this many px on the larger side first; 0 = full size (--max-frame-size)
  frameAnalyzers: [ela, clone, doublecompression, prnu, cfa, jpegghost, aigenerated, noiselevel]
  gopAnalysis: true              # the encoding-structure check (gop)
  crossFramePRNU: true           # the cross-frame sensor-noise check (prnutemporal)
  ffmpegPath:                    # ffmpeg, or its directory; empty = FORENSICLENS_FFMPEG_PATH, PATH, usual locations (--ffmpeg)

audio:                           # audio files and videos' soundtracks; see "Audio Forensics"
  enabled: true
  waveformDiscontinuity: true    # audiosplice
  discontinuityThreshold: 12     # min 4; lower = more sensitive
  noiseFloorConsistency: true    # audionoise
  noiseFloorThreshold: 6         # dB, min 1
  codecAnalysis: true            # audiocodec
  bandwidthTolerance: 1500       # Hz, min 250
  maximumDuration: 600           # seconds from the start; 0 = all (--max-audio-duration)
```

## Per-analyzer implementation notes

Deeper trade-off discussion lives in [`docs/algorithms.md`](docs/algorithms.md) and as doc comments on the analyzer types themselves. Short version:

- **Tiled processing for large images.** Every analyzer below is written and tested against a whole image, and stays that way -- tiling lives entirely in `Sources/ForensicLens/Tiling`, outside the analyzers themselves. Once an image's larger dimension exceeds `tilingThreshold`, `ForensicLensEngine` splits it into overlapping tiles (`tileSize` core, `tileOverlap` of extra context on each side) instead of decoding and holding the whole thing as one block, which is what actually bounds peak memory on a very large input. ELA and double-compression detection run unmodified against each tile and get merged back into one image-wide finding (`SpatialTileMerger`), taking the strongest tile's score plus a small corroboration bonus from other hot tiles rather than summing every tile -- summing would double-count a real anomaly caught independently by two overlapping tiles. `tileOverlap` defaults to 64px and must stay a multiple of 8: both analyzers work in JPEG's native 8x8 DCT block grid, and a non-8-aligned overlap would shift that grid out of phase at a tile boundary, showing up as a spurious seam of recompression error. **Clone detection gets different treatment, and it's a correctness guarantee, not just a performance detail:** its candidate-block fingerprint index is built and searched globally across every tile rather than reset per tile, so a copy-move whose source and pasted copy land in two distant tiles is still found -- see `TiledCloneDetection`'s doc comment. Metadata analysis isn't tiled at all; it just reads EXIF once from the whole file, same as always. Tiling is fully transparent to the CLI: `report`, `ela`, `clone`, etc., and `batch`, all go through the same `ForensicLensEngine.run`, with no separate tiled code path to opt into. Use `--tile-size <n>` / `--no-tiling` to force one path or the other for comparison.
- **ELA** doesn't rely on a real JPEG codec. It simulates a JPEG-style lossy recompression pass (block DCT, quantize at a configured quality, dequantize, inverse DCT) directly against the decoded pixel buffer, which is the exact lossy step ELA actually depends on. That's what lets it run against any format this package can decode, not just JPEG. Rather than trusting a single arbitrarily-chosen quality, it recompresses at every quality listed in `elaQualityLevels` (default `[70, 80, 90]`) and combines the resulting error maps: each pixel's combined error is scaled by the *fraction* of quality levels that independently flagged it as an outlier, so a region that's only hot at one quality level gets suppressed toward the noise floor, while a region that's hot at every configured level keeps its full weight. That cross-level consistency, not the single noisiest level, is what drives the suspicion score -- see `ELAAnalyzer.combine`'s doc comment for the full reasoning. Scanning at N quality levels costs roughly N times the work of the old single-quality pass.
- **Metadata analysis** reads EXIF straight out of the raw file bytes, from the `APP1` marker segment (or a PNG's `eXIf` chunk, a HEIF `Exif` item, a WebP `EXIF` chunk), so it works even on JPEGs whose pixels can't be decoded, such as CMYK ones. Beyond flagging individual fields (missing, malformed, editing-software signatures), it also runs cross-field checks that compare related values against each other, since two contradicting fields are a stronger tampering signal than either looks alone: GPS timestamp vs. `DateTimeOriginal` (default 5-minute tolerance -- see `MetadataAnomaly.gpsTimestampDrift`'s doc comment for why this assumes both clocks read the same wall-clock time, and its limits on cameras set to local time), `DateTimeDigitized` vs. `DateTimeOriginal` drift (default 5 minutes), GPS location present without camera Make/Model or vice versa (asymmetric weighting -- GPS without an identified device is the more surprising direction), `GPSAltitude` decoding negative without `GPSAltitudeRef` indicating "below sea level", and a `Software` tag naming an editor while Make/Model/Lens and an unchanged `ModifyDate` still claim an untouched camera original.
- **Clone detection** runs in two passes that report into one `clone` finding.
  - **Block matching (fast path, always on).** Slides a `blockSize` window across the image, fingerprints each block as a coarse 4x4 grid of average brightness, and reports pairs of distant blocks whose fingerprints are nearly identical. It filters out flat, low-variance blocks before comparing anything. Skip that step and a clear sky or a plain wall would "match" itself thousands of times over and swamp any real finding. It's cheap and precise for the common case, a patch pasted back unmodified, but it compares pixels at a fixed orientation and scale. A patch that was rotated even a few degrees, or resized, before pasting no longer matches its source block-for-block, and this pass misses it.
  - **Rotation/scale-tolerant feature matching (second pass, on by default).** This catches the case above. `FeatureCloneDetector` finds Harris corners across a 5-level image pyramid (each level 1/1.2 the size of the last), gives each corner an orientation from its intensity centroid, and describes it with a 256-bit BRIEF descriptor whose sampling pattern is rotated to that orientation. This is the ORB recipe, implemented in plain Swift. The same physical corner therefore gets nearly the same descriptor in a rotated or rescaled copy. Every keypoint is matched against every other keypoint in the same image, using a ratio test and skipping keypoints too close together. `RANSACAffineEstimator` then searches those matches for one affine transform that a large group of them agrees on, to within `ransacReprojectionThreshold` pixels. Coincidental matches scatter with no common geometry, while a real clone's matches all move together, so a consensus of at least `minimumMatchedKeypoints` matches confirms a clone pair. It also recovers the rotation angle and scale factor between the two regions, which the report includes ("...under a rotation of 30.0 degrees and a scale of 1.25x..."). Each pair's source and copy are reported as regions, drawn as overlays in the HTML report like block matches. The search repeats after removing each confirmed pair's matches, so several independent clones can be found in one image. The two passes look for the same kind of edit, so the finding's score is the higher of the two passes' scores (same 0-100 formula: area covered plus amount of evidence), not their sum.
  - **Why on by default, and why pure Swift.** Rotating or resizing a pasted patch is an ordinary editor operation and defeats block matching completely, so the second pass is enabled by default. Turn it off with `featureMatchingEnabled: false` or `--no-feature-matching` when speed matters more. OpenCV is the usual source of ORB and RANSAC, but it's a large C++ system library with no SwiftPM package that builds cleanly on Linux, and Apple's Vision framework doesn't exist on Linux at all. Either would break this project's dependency-free, macOS-and-Linux build, so the whole pipeline is written in plain Swift, a few small files under `Sources/ForensicLens/Analyzers/FeatureMatching`. Every stage is deterministic: the descriptor pattern and RANSAC sampling use fixed seeds, so the same image always produces the same report.
  - **Limitations.** Keypoint descriptors need room. A cloned region smaller than roughly 40-50px across, at the source's scale, rarely has `minimumMatchedKeypoints` keypoints far enough inside it to describe without picking up the surrounding pasted-over pixels, so small clones are left to block matching (which handles them only if unrotated). Flat or very smooth regions have no corners to match. Mirrored (flipped) copies aren't detected, since BRIEF descriptors aren't mirror-invariant. Scale changes beyond about 3x either way, or heavy shear, are rejected as implausible. Like block matching, genuinely repetitive real-world texture (tiled floors, brick, window grids) can be self-similar under a consistent transform and produce false positives; raise `minimumMatchedKeypoints` if that's a problem. Cost: extraction is roughly linear in pixel count, plus a matching step quadratic in `maximumKeypoints` (each comparison is just four XOR-popcounts). That's usually far cheaper than block matching's quadratic block comparison on large images, but it's a real addition on small ones. Working memory is around 24 bytes per pixel at full resolution while extracting.
  - **Tiling.** On a tiled (large) image, both passes pool their evidence image-wide before matching rather than resetting per tile: block candidates and keypoints are each collected tile by tile into one global index, so a copy-move whose source and pasted copy fall in two different tiles is still caught. See "Tiled processing for large images" above.
- **Double compression detection** looks for the classic double-JPEG-compression signature: it splits the decoded image into an 8x8 grid of luma blocks (JPEG's own block size), runs a forward DCT on each one, and builds a histogram of one chosen low-frequency AC coefficient (`(1,1)` by default) across every block. A JPEG compressed once quantizes that coefficient to multiples of a single step, which just thins the histogram out evenly. Compressing a *second* time at a different quality requantizes values that are already multiples of the first step to multiples of a second, generally different one -- and because the two steps don't line up, some of the final histogram's non-empty bins end up noticeably fatter or thinner than their neighbors, in a pattern that repeats with a period tied to the ratio between the two steps. This analyzer removes the histogram's broad, natural envelope (a small local moving average) and runs a discrete Fourier transform over what's left, purely to see whether one frequency's energy dominates -- a strong single peak means a periodic comb is present; a flat spectrum means the histogram never had one. Since a crop between the two compressions shifts JPEG's 8x8 block grid relative to the file's own pixel `(0, 0)`, it repeats this scan at several candidate pixel offsets and keeps whichever one shows the strongest periodicity. Being a JPEG-quantization-specific signal, it reports "not applicable" on any non-JPEG input rather than a false negative. See `DoubleCompressionAnalyzer` and `DCTPeriodicityAnalysis`'s doc comments for the full reasoning.
- **PRNU sensor-noise analysis**, **CFA demosaicing consistency**, **JPEG ghost detection**, **EXIF thumbnail consistency**, **AI-generated image detection**, and the **noise-level consistency check** have their own sections below.

## PRNU Analysis

Every camera sensor's pixels differ very slightly in how strongly they respond to light. That *photo response non-uniformity* (PRNU) leaves a faint, fixed noise pattern on every photo the sensor takes. The pattern is unique to the sensor and survives ordinary handling. `PRNUAnalyzer` recovers it as the image's noise residual and uses it in two ways.

**Residual extraction.** The luminance channel is denoised with the wavelet-domain, locally adaptive Wiener filter that is standard for PRNU work (Mihcak et al., as used by Lukas, Fridrich & Goljan). It's a 4-level orthonormal Daubechies (db4) decomposition. Each detail coefficient keeps `w * sigma0^2 / (s^2 + sigma0^2)` as residual, where `s^2` is the local signal variance (the smallest estimate over 3x3 to 9x9 windows) and `sigma0 = 3` gray levels. That keeps nearly all of a coefficient in flat areas and very little on edges. The residual (original minus denoised) is then zero-meaned row by row and column by column, which strips readout artifacts that sensors of the same model share. The transform is hand-written in Swift (`Sources/ForensicLens/Analyzers/PRNU`), with a unit test that it reconstructs its input exactly.

### Mode 1: local consistency (single image, always on)

The residual is cut into `blockSize` blocks (64px by default). Each block gets a *noise signature*: its residual level, and the correlation of its residual with itself at the 12 nearest spatial lags. That structure is set by the sensor, its color filter array, and the camera's demosaicing. Each block is compared against the image's own aggregate signature, the median over every *other* block, so neither the block itself nor a spliced region spanning several blocks pulls the reference toward itself. The comparison yields a consistency score from 0 to 1: one minus the worst lag-correlation disagreement, times the square root of the noise-level ratio. Blocks below `correlationThreshold` are flagged. They're reported as regions, in the same shape as clone detection's, and drawn in the HTML report. They feed `SuspicionScorer` like any other finding: up to 70 points for how many blocks are flagged (saturating at 5% of the analyzed blocks), plus up to 30 for how far below the threshold they fall.

Why a noise *signature* rather than correlating each block's raw residual with the rest of the image: a PRNU pattern is different at every pixel, which is exactly what makes it a fingerprint. Nothing elsewhere in a single image says what one block's pattern should be, so a pixel-wise correlation between a block and the rest of the same frame would measure only chance. What one sensor does imprint uniformly is the noise's character, and that's what a splice from another source, or a smoothed, resampled, or synthesized region, changes. The flip side is that a region from a different camera whose noise is *statistically identical* can't be caught from the image alone. That's what reference mode is for.

### Mode 2: reference fingerprint verification (optional)

```sh
forensiclens-cli prnu photo.ppm --reference camera-reference/
forensiclens-cli report photo.ppm --reference camera-reference/
forensiclens-cli batch photos/ --reference camera-reference/ --extensions bmp,ppm
```

`--reference` (or `referenceFolder` under `prnu` in `forensiclens.yaml`) names a folder of images known to come from one camera. Their residuals are averaged into a fingerprint with the standard maximum-likelihood estimator, `K = sum(W_i * I_i) / sum(I_i^2)`, skipping clipped pixels. The image under test is then correlated against `I * K`, and the result is reported as PCE (peak-to-correlation energy), the standard camera-matching statistic. PCE of 60 or more counts as a match, which supports a claim that the camera took the photo. Below 60 contradicts that claim: either a different camera took it, or it was resized, cropped, or heavily processed since capture. That scores 60 ("suspicious", not "likely manipulated", since an honest resize also fails). The fingerprint is built once per run and shared by every image in a batch.

For this to mean anything:

- **Use several reference images.** At least 2 are required and **10 or more are recommended**. With fewer, every result says "low confidence" and a mismatch's score is scaled down proportionally. Bright, smooth, in-focus shots (sky, walls) give the cleanest fingerprints.
- **Use native, unedited captures.** References must be full-resolution, unrotated, uncropped shots straight from the camera, not files that went through ForensicLens's own conversions or any editor. They must all be the same size, or the run stops with an error naming the odd one out. Only images of that same size can be checked; any other size is reported as "skipped", never as a mismatch.
- **Decodable formats only.** Files in the folder that aren't images are skipped. An image that can't be decoded (a CMYK or 12-bit JPEG, a damaged file, any JPEG with `decoding.jpegPixels: false`, HEIF without libheif) stops the run with an error naming the file and the reason, rather than silently building a thinner fingerprint than the folder suggests.
- **Prefer lossless references where the camera offers them.** JPEG references work since 3.7, straight from the camera, but JPEG compression smooths away part of the sensor noise, in the references and in the image under test alike, so PCE values come out lower than from raw or PNG captures and a weak match can drop below 60. If a JPEG test image doesn't match a JPEG reference set, treat that as inconclusive rather than as proof of another camera, especially at quality below about 90.

### Limitations

- PRNU is **weak on heavily compressed, resized, or downloaded-from-social-media images**: recompression and resampling destroy most of the pattern. On such images, expect "consistent" results that mean little, and reference mismatches even for the right camera.
- It needs **reasonably large blocks and image resolution**. Below about 64px a block's noise estimate gets noisy enough to flag honest texture. An image needs at least 4 blocks at working resolution to be assessed at all.
- **Dark, clipped, and heavily textured areas** are unreliable: there's little sensor response to measure, or scene detail leaks into the residual. Blocks more than half clipped to black or white are skipped. Strong texture is the most likely source of false positives; raise `blockSize` or lower `correlationThreshold` if it's a problem.
- An image with **no measurable noise at all** (synthetic, flat, heavily denoised) gets a low-confidence "not assessed" result with score 0, not a guess. The same goes for too few usable blocks.
- Thresholds were tuned on synthetic sensor simulations (see Testing), not on a real-photo benchmark. Running `forensiclens-eval` on your own data is the way to calibrate them.

### Performance

This is one of the more expensive analyzers. Residual extraction costs roughly a few hundred floating-point operations per pixel (forward and inverse 8-tap wavelet transforms, and a four-window variance estimate in every subband). Working memory is a handful of `Double` planes the size of the working image. Both are bounded by `maximumWorkingDimension` (default 2048):

- **Local consistency** box-downsamples a larger image by the smallest integer factor that fits (a 6000x4000 photo is analyzed at 2000x1333). That trades sensitivity for speed: averaging pixels averages away part of the noise being measured and blurs small inconsistent regions together. It attenuates noise uniformly across the frame, though, so block-to-block comparison keeps working. Raise the cap to analyze closer to native resolution, at quadratically growing cost.
- **Reference verification** never downsamples, since that would erase the per-pixel pattern it matches. It center-crops to the cap at native resolution instead, which keeps plenty of pixels for PCE while bounding cost. PCE adds three 2D FFTs of the crop, zero-padded to a power of two. Building the fingerprint costs one residual extraction per reference image, once per run.
- PRNU always runs as a single block, outside the tiling layer: blocks compare against an image-wide aggregate, which per-tile passes would fragment, and the working-resolution cap already bounds its cost. The [benchmark table](#benchmarking) includes it. Disable it with `enabled: false` under `prnu` when throughput matters more.

**Why a hand-written FFT.** PCE needs the correlation at every relative shift, and only an FFT makes that practical (`O(N log N)` instead of quadratic). Accelerate's vDSP FFT is Apple-only, and FFTW would add a C system dependency to a package with none, so either would break the macOS-and-Linux, dependency-free build. `FFT.swift` is a plain iterative radix-2 Cooley-Tukey transform with its own unit tests, the same reasoning as clone detection's pure-Swift feature matching. It's slower than vDSP, but it runs only once per analyzed image, and only in reference mode. It now lives in `Sources/ForensicLens/FrequencyDomain`, next to the small `PowerSpectrum` helper, since [AI-generated image detection](#ai-generated-image-detection) is a second user of it.

## CFA Consistency Analysis

Most camera sensors see color through a Bayer color filter array. Each pixel site records only red, green, or blue: green on half the sites in a checkerboard, red and blue on a quarter each, in a repeating 2x2 layout. The camera then *demosaics*, interpolating the two missing colors at every site from neighboring samples. The interpolated samples are therefore predictable from their neighbors in a way the recorded ones aren't, and that difference alternates with period 2 in each direction. `CFAAnalyzer` looks for regions where that period-2 pattern is missing, or out of step with the rest of the image. Examples are a patch spliced in from another photo, rendered or generated content, a region that was resized, and one painted over with a resampling brush.

```sh
forensiclens-cli cfa photo.bmp
forensiclens-cli report photo.bmp --html-report photo-report.html   # CFA blocks drawn in pink
forensiclens-cli batch photos/ --extensions bmp,ppm
```

**How it measures the pattern.** Every color channel is predicted at every pixel from its four horizontal and vertical neighbors. The squared prediction error is then summarized separately for each of the four positions of the 2x2 lattice, as a median per block, so a single hard edge or a neighboring block's pixels bleeding across the border can't dominate. A channel's *trace strength* in a block is the log ratio of error energy at the lattice positions where that channel was recorded to the energy at the positions where it was interpolated. A clearly positive value means the demosaicing pattern is present. About 0 means it isn't. A negative value means the block's pattern sits on a different lattice, such as a Bayer grid offset by one pixel. Which positions are "recorded" isn't assumed, because cameras use all four Bayer orderings and cropping shifts the grid. Every block casts one equal vote, so a single noisy patch can't outvote the image. Each block's strengths are divided by the image's own median per channel and combined, with green weighted double since it's sampled at twice the density. The result is a consistency score of about 1 for an ordinary block, about 0 for a block with no pattern, and below 0 for a shifted grid. Blocks under `consistencyThreshold` (default 0.3) are flagged. They're reported as regions in the same shape as clone detection and PRNU, and scored the same way: up to 70 points for the share of blocks flagged (saturating at 5%), plus up to 30 for how far below the threshold they fall.

**Why not the full EM method.** Popescu & Farid's original approach fits each channel's interpolation coefficients with an expectation-maximization loop. That's a weighted least-squares solve per iteration per block. It then looks for a periodic peak in the Fourier spectrum of the resulting per-pixel probability map. That models any linear demosaicing kernel and gives per-pixel probabilities, but it adds iterative linear algebra and several tuning parameters (neighborhood size, noise model, convergence) that would be hard to get right and test without a numerics dependency. The fixed 4-neighbor predictor used here is a simplified form of Ferrara et al.'s (2012) local prediction-error approach. It's exact for bilinear demosaicing and only approximate for the edge-adaptive kernels real cameras use, so it measures less contrast than a fitted model would on the same image. It also can't localize below the block size. On the other hand it's deterministic, linear-time, and needs no new dependency. Since every block is judged *relative to the same image's own blocks*, a systematic underestimate cancels out.

### Limitations

This is a **supporting signal, not a standalone verdict**, for the same reasons as PRNU analysis:

- **Recompression and resizing weaken or destroy the trace.** JPEG quantization smooths the interpolation contrast away, and any resampling replaces the sensor lattice with a new one. Most images that have been shared online, or exported at a different size, have little or none left. When the image as a whole has no usable trace (median green strength below about a 1.5x energy contrast), it's reported as "not assessed" with score 0, since absence across the whole frame says nothing about tampering.
- **Computational-photography pipelines** often produce no CFA trace, or an unusual one. Modern phones merge several exposures, apply multi-frame denoising, super-resolution, and AI upscaling, so the final pixels were never demosaiced from a single raw frame. A phone photo with no trace isn't suspicious. One with a partial trace can produce flags that mean little.
- **Heavy denoising, sharpening, and in-camera processing** change neighboring-pixel correlations, and can mask or mimic the pattern.
- **Flat, noiseless, and clipped areas** carry no detail to reveal the pattern either way, and are skipped. Strongly textured areas vary more from block to block, the most likely source of false positives; lower `consistencyThreshold` if that's a problem.
- **Grayscale images** (and anything already converted to grayscale) have no color channels to analyze and are reported as not applicable. Diagonally offset splices (shifted one pixel in both directions) only show up in the red and blue channels, and are caught less reliably than horizontal or vertical offsets.
- Defaults were tuned on simulated Bayer captures (see Testing), not on a real-photo benchmark. Calibrate on your own data with `forensiclens-eval`.

**Cost.** One pass per color channel with a 4-pixel predictor, plus a median per lattice position per block: linear in pixel count, and much cheaper than PRNU. It reads one block at a time, so memory stays at a few block-sized planes regardless of image size. It never downsamples, since that would erase the lattice it measures. Like PRNU, it runs outside the tiling layer, because every block is compared against an image-wide baseline and lattice phase.

## JPEG Ghost Detection

Re-saving a JPEG at the quality it was last saved at changes almost nothing: its DCT coefficients are already multiples of that quality's quantization steps, so quantizing them again lands them back in place. Re-saving at any other quality changes it noticeably. `JPEGGhostAnalyzer` uses that, after Farid (2009). It re-compresses the image at every quality from `minimumQuality` to `maximumQuality` in `qualityStep` increments (default 50 to 100 in steps of 5, so 11 passes). For each `blockSize` block it records how much each pass changed it. Plotted against quality, that difference trends down toward 100, but dips sharply wherever the region was saved before. Those dips are its *ghosts*.

Saving the finished image leaves a deep dip at the final quality in every block. A region spliced in from a JPEG saved at another quality carries a *second* dip at its own original quality. So a block's ghost quality is its lowest-quality dip, the earliest compression it shows (a dip counts if it's below both neighbors by at least 30%). The image's quality is the most common block ghost quality. Blocks at least `disagreementThreshold` quality points away from it (default 10, two steps) are flagged and drawn in teal. They're reported as regions in the same shape as clone detection, PRNU, and CFA, and scored the same way: up to 70 points for the share of blocks flagged (saturating at 5%), plus up to 30 for how far their quality is off.

```sh
forensiclens-cli jpegghost photo-from-jpeg.bmp
forensiclens-cli report photo-from-jpeg.bmp --html-report photo-report.html   # ghost blocks drawn in teal
```

```yaml
jpegGhost:
  qualityStep: 10          # half the work; can step over a ghost between two levels
  disagreementThreshold: 15
```

**JPEG-only.** A never-compressed image has no ghosts at all: its curves fall steadily toward quality 100. Rather than score such input, the analyzer reports **"not applicable"** (score 0) for lossless originals and PNG/BMP/PPM exports that never went through JPEG. A BMP or PPM *decoded from* a JPEG keeps the compression history in its pixels and is analyzed normally. That's the way to analyze JPEGs today, as in [Using CASIA](#using-casia), since this package doesn't decode JPEG pixels itself yet. A file that's tagged JPEG but shows no usable ghost is reported as "not assessed". That happens when it was saved above the swept range, cropped off its 8x8 grid, or resized.

**Limitations**

- **Same quality, no signal.** A splice from a JPEG saved at the same quality as the host (within `disagreementThreshold`) leaves nothing to disagree about.
- **Coarser re-saving erases it.** If the composite is saved at a *lower* quality than the splice's original, the coarser quantization wipes out the splice's finer grid, and its ghost with it. The reverse works: a quality-60 patch saved into a quality-85 image is found, and so is a quality-90 patch in a quality-70 image saved at 90.
- **Uniform re-saving, resizing, and cropping** off the 8x8 grid weaken or erase ghosts everywhere. A heavily recompressed or social-media copy usually has only the platform's final quality left.
- **Alignment.** A spliced patch that doesn't sit on the host's 8x8 grid carries its old grid at an offset. In testing, a 64px patch offset by (3, 5) pixels was caught in only one of the four blocks it covered.
- **Flat areas** that re-compression doesn't change measurably are skipped, as are blocks whose curve shows no ghost at all.
- Only luminance is analyzed. It's quantized with the same table the simulator uses, at full resolution, while chroma is usually subsampled with a different table.

**Cost and reuse.** Each swept quality is one luminance-only re-compression of the whole image. It runs through the same `JPEGRecompressionSimulator` (now in `Sources/ForensicLens/JPEG/JPEGRecompression.swift`) that ELA and the double-compression tests use, so there's one re-compression routine in the package. With the defaults that's 11 single-channel passes, against ELA's default 3 qualities x 3 color channels, so roughly 1.2x ELA's time: linear in pixel count, and listed in the [benchmark table](#benchmarking). There's no downsampling, which would destroy the 8x8 grid the ghosts live on. Raise `qualityStep` to 10 to halve the work, at the risk of stepping over a ghost that falls between two levels. Only one re-compressed copy of the image is held at a time, and like PRNU and CFA it runs outside the tiling layer, because every block is compared against one image-wide dominant quality.

## EXIF Thumbnail Consistency

Most cameras and phones embed a small preview of the photo, typically 160x120, in the JPEG's EXIF data (IFD1), generated once at capture. Plenty of editing workflows change the main image and save it while copying the old EXIF block across unchanged. The thumbnail then still shows the picture as it was taken. `ThumbnailConsistencyAnalyzer` compares the two.

```sh
forensiclens-cli thumbnail camera-photo.jpg
forensiclens-cli report camera-photo.jpg --html-report report.html   # differing area drawn in indigo
```

```yaml
thumbnail:
  similarityThreshold: 0.8   # more sensitive (default 0.7)
```

**How it works.** The thumbnail's bytes come from IFD1 through the same `ExifReader` metadata analysis uses, extended to follow IFD0's link to IFD1. Both images are decoded by `JPEGDecoder` in the `ImageDecoding` module, luminance only for this comparison. The main image is decoded at 1/8 scale (just each 8x8 block's mean, no inverse DCT) whenever that's still at least the thumbnail's size, which skips most of the decoding work. Black letterbox or pillarbox bars are trimmed off the thumbnail, since some cameras put a 3:2 photo's preview in a fixed 4:3 frame. Then the main image is area-resampled to the thumbnail's content size, and the two are compared with normalized cross-correlation. That's computed over the whole picture and over each cell of a 4x4 grid, and the score is the lowest of these. NCC ignores brightness and contrast, so a camera's separate tone curve for previews and the thumbnail's own heavy compression don't count. The per-cell part is what catches local edits. In testing (a 512x384 scene, 64x48 thumbnail), pasting a 128px object into the main image only moved the global correlation from 0.98 to 0.94, but its cell dropped to 0.11. A 64px object gave 0.47, while unedited images' worst cells stayed at about 0.91 to 0.96. A perceptual hash was the alternative. It's coarser and can't say where two images differ, while the grid can point at the area.

**Two separate signals**, reported as separately labeled indicators because they mean different things:

- **Content mismatch:** similarity below `similarityThreshold` (default 0.7). Something in the picture was added, removed, or replaced after capture, or the file combines two sources. Scores 60 to 90, rising the further below the threshold it is, and marks the least similar area of the main image.
- **Aspect-ratio mismatch:** the thumbnail's content and the main image differ in shape by more than about 4%. The image was cropped or reframed after capture. Scores 35, because cropping is an everyday, usually innocent edit. Content is then compared against a *centered* crop of the thumbnail with the main image's shape: a centered crop still matches, and the report says so; an off-center crop also shows up as a content mismatch.

The result is one whole-image finding, not a per-block map: there's one thumbnail, and at most one area to point at.

**When it applies.** Only to JPEG files that still carry a JPEG-compressed EXIF thumbnail. Everything else is reported as **not applicable** with the reason, and scores 0:

- not a JPEG
- no EXIF data
- no embedded thumbnail (many tools and sharing sites strip it)
- an uncompressed (TIFF-style) thumbnail
- a corrupt or truncated thumbnail
- a main image or thumbnail this decoder can't read: progressive, arithmetic-coded, 12-bit, CMYK
- two featureless images

**Limitations.** A supporting signal, not proof, framed the same way as PRNU and CFA:

- Many editors and phone galleries **regenerate the thumbnail on every save**, so a matching thumbnail says nothing about whether the image was edited.
- A mismatch shows the main image changed after the thumbnail was made, **not that anyone was deceiving**. Benign tools (re-exporters, batch converters, some RAW workflows, apps that rotate pixels without touching EXIF) can do that too.
- **Small edits are invisible** at thumbnail resolution. In testing, with a 64x48 thumbnail of a 512x384 image, a 32px object (4 thumbnail pixels across) only moved its cell's similarity to 0.90, above the threshold, while a 64px one (8 thumbnail pixels) was caught at 0.47. With the more common 160x120 thumbnails of multi-megapixel photos, the smallest detectable edit is a similar share of the frame: a few percent of its width.
- An image **rotated after capture** without updating the thumbnail reads as both an aspect-ratio and a content mismatch.

**The JPEG decoder.** `JPEGDecoder` is pure Swift with no new dependency. It handles baseline, extended sequential and progressive Huffman JPEGs, in one scan or several: 8-bit, grayscale or YCbCr (or RGB by an Adobe marker), any chroma subsampling, and restart markers. Its IDCT and chroma upsampling follow libjpeg-turbo's defaults (islow, fancy upsampling). While writing it, it was cross-checked against Windows' own JPEG codec (GDI+). It matched GDI+'s decoding of the same files to within 0.4 gray levels on average (4:4:4), and to within 0.2 levels for 1/8-scale luminance. The tests embed a JPEG written by GDI+ alongside round trips through a test-only encoder, and since 3.7 they compare it against libjpeg-turbo's output for a set of reference files (see [Supported Formats](#supported-formats)). Since 3.7 `ImageData.load` uses it for every JPEG, so ELA, clone detection, PRNU, CFA and JPEG ghost detection score JPEG files; `decoding.jpegPixels: false` turns that off.

**Cost.** One header parse, a full decode of a ~160x120 thumbnail, and an entropy decode of the main image without inverse transforms. That's linear in file size, and much cheaper than any pixel analyzer. It doesn't appear in the benchmark table, whose synthetic PPM images carry no EXIF.

## AI-Generated Image Detection

Every other pixel analyzer here assumes a real photograph that may have been *edited*, and looks for the edit. But many manipulated images today aren't edits of a real photo at all: a GAN or diffusion model generated the whole thing. `AIGeneratedImageAnalyzer` (`aigenerated`) asks that different question: does this image show statistical signals consistent with having been generated, rather than captured by a camera?

> **Read this as a hint, not a verdict.** This check uses classical statistical signal analysis, not a trained classifier. It looks for two specific traces that some generators leave. It will miss many generated images, especially from newer or less common models, and some ordinary images carry one of the traces too. Every result is worded as "signals consistent with AI generation", never "this image is AI-generated". Read [the limitations](#limitations-of-ai-generated-image-detection) before relying on it.

```sh
forensiclens-cli aigenerated render.bmp
forensiclens-cli report render.bmp --html-report report.html   # analyzed crop drawn in amber when flagged
```

### Limitations of AI-generated image detection

These are inherent to the approach, not bugs waiting for a fix:

- **It's not a trained classifier.** It measures two hand-picked statistical traces. It has never seen a generated image, has no notion of what generated content "looks like", and knows nothing about faces, lighting, anatomy, text, or semantic plausibility.
- **It under-detects.** Newer and less common generative models often avoid checkerboard artifacts entirely (anti-aliased or resize-then-convolve upsampling, latent-diffusion decoders whose traces don't fall on the 2/4/8-pixel lattice), and many produce texture that passes for sensor noise. Expect many generated images to score 0. **A score of 0 is not evidence that an image is a real photo.**
- **It will likely get worse over time.** As generators evolve to reduce exactly these traces, with better upsampling and synthetic noise or simulated camera pipelines, both signals fade. The thresholds were set on synthetic fixtures, not on a benchmark of current generators, and nothing here adapts on its own.
- **Post-processing erases the evidence.** Resizing, recompression, cropping off the original grid, filtering, or screenshotting a generated image can remove its spectral peaks. The PRNU-absence signal is only as good as the noise that survives, and heavy compression destroys real cameras' noise too.
- **Innocent images can trip one signal, occasionally both.** Spectral peaks come from JPEG grids, demosaicing, resampling, and periodic scenes. Missing sensor noise comes from screenshots, graphics, scans, and heavily processed photos. A heavily processed screenshot of a repeating pattern can, in principle, trip both. The default rule requires both signals to agree for exactly this reason, and raising `singleSignalWeight` makes false positives more likely.
- **Only one crop's spectrum is examined.** The spectral check looks at the centered 512x512 (at most) crop at native resolution, so an artifact confined to the image's edges is missed. A partially generated image (an inpainted region in a real photo) keeps the real photo's sensor noise, and is the local detectors' job, not this one's.

Treat a positive result as a reason to look closer, with other evidence and your own judgment, never as proof. Treat a negative result as no information at all.

### Signal 1: spectral upsampling artifacts

Generators build an image up from a small latent through repeated 2x upsampling: transposed convolutions, or nearest-neighbor or pixel-shuffle upsampling followed by convolutions. Each of those layers treats output pixels differently depending on their position modulo the upsampling factor. That leaves a faint pattern that repeats every 2, 4, or 8 pixels, the well-known "checkerboard artifact". In the Fourier spectrum, a pattern with period `p` puts sharp peaks at bins that are multiples of `N/p`, while camera noise and natural texture spread their energy smoothly.

`SpectralArtifactDetector` measures exactly that:

1. It takes the largest centered power-of-two square of the luminance that fits, from 64x64 up to 512x512, **at native resolution**. Resampling would imprint a new periodic structure and wipe out the one being measured.
2. It high-passes that crop (each pixel minus its 3x3 mean), so the strong low-frequency slope of natural images doesn't bury fine-detail peaks.
3. It applies a 2D Hann window and computes the power spectrum with the package's shared FFT (`Sources/ForensicLens/FrequencyDomain`).
4. At every frequency on the 2-, 4- and 8-pixel lattices (every multiple of `N/8` on both axes, one per conjugate pair), it divides the strongest power within one bin by the median power of the ring of bins around it (distance 2 to 4).
5. It compares the strongest ratio against a threshold of `10^(2 - spectralSensitivity)`, about 32x by default. Power in a noise-like bin is roughly exponentially distributed, so chance peaks on the camera-like test images stay around 7x to 13x. Below the threshold the spectral signal is exactly 0. At the threshold it's 0.5, and it rises with the logarithm of the excess to 1 at 30x the threshold.

### Signal 2: no camera sensor-noise fingerprint anywhere (PRNU absence)

A camera image carries sensor noise across its whole frame: shot noise, read noise, and the sensor's PRNU pattern. That stays true even after part of the image has been edited, because the untouched regions keep it. A generated image never passed through a sensor.

`PRNUGlobalPresence` reuses the PRNU module wholesale: the same luminance plane, working-resolution downsampling, wavelet noise residual, 12-lag block noise signatures, and clipped-block filter as [PRNU Analysis](#prnu-analysis). For each block it asks one absolute question: **does this block's residual look like sensor noise at all?** To pass, the residual needs a standard deviation of at least 0.6 gray levels (8-bit rounding alone leaves about 0.29). It also needs no correlation coefficient beyond ±0.7 at any short lag. Sensor noise is close to white, while smooth synthetic texture, upsampled noise, and periodic patterns are not. *Coverage* is the share of usable blocks that pass. Below `prnuAbsenceThreshold` (default 0.5), the absence signal rises linearly, from 0 at the threshold to 1 at zero coverage.

**How this differs from the existing PRNU detector.** `PRNUAnalyzer`'s local consistency check asks whether any block's noise *disagrees* with the rest of the image. It uses the image's own aggregate noise as the reference and flags outliers, which is right for a real photo with a pasted-in region. An image whose noise is absent *everywhere* has no outliers, so that check correctly calls it consistent and scores 0. That's exactly the profile of a fully synthetic image. The global check fills the gap with an absolute test that doesn't depend on the rest of the image. It stays quiet on a locally tampered camera photo, because most of that photo's blocks still carry sensor noise. The two share every building block and complement each other: local consistency catches a fake *region* in a real photo, and global absence catches a frame with no real photo underneath.

The tests check this directly. On the synthetic "generated" fixture, the local check flags no blocks while the global check flags the whole image. On a camera image with a noise-free patch spliced in, the global check stays at 0 and leaves the patch to the local check.

### Combining the two signals

`AIGenerationScore` combines the spectral signal `s` and the absence signal `a`, both 0 to 1:

```
likelihood = min(s, a) + singleSignalWeight * (max(s, a) - min(s, a))
score      = 75 * likelihood
```

The weaker signal sets a floor, and the stronger one adds `singleSignalWeight` of whatever it has beyond that:

| `singleSignalWeight` | Rule | Spectral only (`s=1, a=0`) | Absence only (`s=0, a=1`) | Both (`s=1, a=1`) |
|---|---|:---:|:---:|:---:|
| `0` (default) | both must agree: `min(s, a)` | 0 | 0 | 75 |
| `0.5` | average | 37.5 | 37.5 | 75 |
| `1` | either suffices: `max(s, a)` | 75 | 75 | 75 |

**Why both must agree by default.** Each signal on its own has common innocent causes. Lattice-frequency peaks also come from JPEG's 8x8 block grid, a camera's color-filter-array demosaicing (a period-2 pattern), resampling, and genuinely periodic scenes like fabric, fences, or a screen photographed up close. Missing sensor noise also describes screenshots, graphics, scans, heavily compressed or denoised photos, and downscaled web copies. Ordinary images rarely show *both*. Raising `singleSignalWeight` adds sensitivity to generators that leave only one trace, at the cost of more false positives.

The finding feeds `SuspicionScorer` like any other analyzer. Its maximum of 75 is in the "likely manipulated" band, but below the 90s that conclusive evidence like an exact clone match can reach. A signal that couldn't be measured (an image under 64x64, flat, or mostly clipped) enters the rule as 0, so missing data never adds evidence. If neither check can run, the result is "Not assessed (low confidence)" with score 0. Each signal also gets its own indicator in the report, with its raw measurement: the strongest peak ratio against its threshold, and the sensor-noise coverage and median level. So a reviewer can see *which* trace was present even when the combined score is 0.

```yaml
aiGenerated:
  enabled: true
  spectralSensitivity: 0.5     # peak must be 10^(2 - this)x its background: 100x at 0, ~32x at 0.5, 10x at 1
  prnuAbsenceThreshold: 0.5    # share of blocks that must carry sensor-like noise; 0 disables the signal
  singleSignalWeight: 0        # 0 = both must agree, 0.5 = average, 1 = either suffices
```

The PRNU-absence check uses `prnu.blockSize` and `prnu.maximumWorkingDimension`, so both PRNU-based checks see the image the same way.

**Cost.** One forward 2D FFT of at most 512x512, plus one PRNU residual extraction at PRNU's working resolution, which is about the cost of PRNU's local check. It runs as a single block, outside the tiling layer, because both signals are image-wide.

## Noise-Level Consistency Check

A photo taken in one exposure on one sensor has roughly the same amount of noise across most of its area: the same sensor, the same ISO, the same processing. A region spliced in from another photo usually doesn't, and neither does one that was smoothed with a denoiser or a blur brush, painted, or rendered. `NoiseLevelAnalyzer` (`noiselevel`) measures how much noise each block of the image has, compares it with the image's own typical level, and flags blocks that are clearly off in either direction.

```sh
forensiclens-cli noiselevel photo.bmp
forensiclens-cli noiselevel photo.bmp --json
forensiclens-cli report photo.bmp --html-report photo-report.html   # noise-level blocks drawn in green-teal
forensiclens-cli noiselevel photo.bmp --config fast.yaml            # e.g. as a pre-check with the heavy detectors off
```

**How it measures noise.** Each block's luma (plus a one-pixel border) goes through Immerkaer's 3x3 second-difference mask (`1 -2 1 / -2 4 -2 / 1 -2 1`). The mask cancels flat areas and linear gradients, so in smooth parts of a photo what it leaves behind is mostly noise. The block's noise level is the median absolute response, scaled to a standard deviation in gray levels (`1.4826 * median|r| / 6`). A median rather than a mean square means up to half a block can be edges or texture without moving the estimate much. Blocks more than half clipped to black or white are skipped, since a saturated sensor site records no noise.

**How blocks are compared.** The image's typical noise level is the median over all measured blocks, so a splice covering less than half the image can't drag the baseline toward itself. Each block's ratio to it is checked against two thresholds:

- below `smoothThreshold` (default 0.5): **too smooth**. Less noise than the rest of the image: a denoised, blurred, painted, synthetic, or rendered region, or one pasted from a cleaner, lower-ISO source.
- above `noisyThreshold` (default 2.0): **too noisy**. More noise than the rest: a region pasted from a noisier source (higher ISO, a smaller sensor, heavier compression), or noise added to hide an edit.

The two directions are reported separately, in the summary and as separate indicators, because they point at different edits. When the image's blocks naturally vary a lot, the thresholds widen automatically: a block must also lie three robust standard deviations from the typical level (the median absolute deviation of every block's log ratio), so a scene whose noise varies everywhere isn't flagged everywhere. Flagged blocks are reported as regions in the same shape as clone detection, PRNU, CFA, and JPEG ghost detection, drawn in green-teal in the HTML report, and the finding feeds `SuspicionScorer` like every other analyzer's. The score is up to 55 points for the share of blocks flagged (saturating at 5%) plus up to 25 for how far past the thresholds they fall, so at most 80: lower than the other region detectors can reach, because this check is the more prone to false positives.

**How it differs from PRNU, and why both.** PRNU analysis is after a specific sensor's fixed noise *pattern*. Recovering it takes a wavelet denoiser, and its local check compares each block's noise level *and* correlation structure with the rest of the image; given reference images, it can also tell whether a photo came from a particular camera. This check only measures how *much* noise each block has:

| | PRNU sensor-noise analysis | Noise-level consistency |
|---|---|---|
| Measures | Noise level and correlation structure per block; optionally a camera's fixed pattern | Noise level per block, and which way it deviates |
| Residual | 4-level db4 wavelet transform, a four-window Wiener filter in every subband, inverse transform | One 3x3 high-pass filter (nine multiply-adds per pixel) |
| Resolution | Downsampled to `maximumWorkingDimension` (2048px) on larger images | Always full resolution |
| Weak on | Heavily compressed, resized, or social-media copies; dark, saturated, or heavily textured areas | Splices from a source with a similar noise level; scenes whose noise varies naturally (high dynamic range, fine texture) |
| Cost | One of the more expensive analyzers | The cheapest pixel analyzer (see [Performance](#performance-of-the-noise-level-check)) |
| False positives | Fewer | More (exposure, texture, defocus; see [Limitations](#limitations-of-the-noise-level-check)) |

So it's a **fast pre-check and a supporting signal, not a replacement for PRNU**. It's cheap enough to leave on, or to run first, when the heavier detectors (PRNU, CFA, clone detection, JPEG ghosts) are turned off for speed. It never downsamples, so on a large photo it can still localize a small smoothed or re-noised region that PRNU's reduced-resolution pass averages away, and it says which way the region deviates, which PRNU doesn't. When it flags a block, PRNU (and CFA, for RGB camera output) is the better judge of whether that block really came from somewhere else; agreement between them counts for more than either alone, which is how `SuspicionScorer` treats corroborating findings anyway.

**Why not reuse PRNU's residual.** `PRNUResidualExtractor` is built to isolate a faint, fixed pattern a fraction of a gray level strong, which needs its full denoising pipeline on a padded, whole-image plane. Measuring how much noise a block has needs none of that precision, and reusing it would make this check exactly as expensive as the one it's meant to be a cheap complement to. The Immerkaer mask is a standard fast noise estimator for this job, a few lines long, and works on one block at a time.

### Configuration

```yaml
noiseLevel:
  enabled: true
  blockSize: 64          # px per compared block (min 16)
  smoothThreshold: 0.5   # below this fraction of the typical noise level: too smooth (0.01-0.99)
  noisyThreshold: 2.0    # above this multiple of the typical noise level: too noisy (min 1.01)
```

Raising `smoothThreshold` or lowering `noisyThreshold` flags milder deviations; the two are independent, so you can, say, keep the "too noisy" side strict on images with lots of fine texture. Smaller blocks localize more precisely but give noisier estimates (each block's level comes from fewer pixels).

### Performance of the noise-level check

Per block, it reads the block's luma once (with a one-pixel border), runs the nine-tap high-pass filter, and finds the median absolute response by quickselect, in linear expected time, rather than sorting. That's linear in pixel count with no downsampling, no transform, and no padding, and memory stays at one block-sized plane at a time whatever the image size. Like PRNU and CFA, it runs outside the tiling layer, because every block is compared with one image-wide baseline.

Measured in a release build on synthetic RGB noise images (Windows, x86-64, single-threaded, best of three runs; one run at 2048x2048). Absolute times will differ on your machine, but the ratios hold:

| Image | Noise level | PRNU | CFA | ELA | Clone detection |
|---|---:|---:|---:|---:|---:|
| 512x512 | 4.9 ms | 43.8 ms | 40.3 ms | 138 ms | 333 ms |
| 1024x1024 | 25.6 ms | 181 ms | 168 ms | 557 ms | 4.4 s |
| 2048x2048 | 79 ms | 898 ms | 640 ms | 2.3 s | not run |

That's roughly **7-11x cheaper than PRNU and 6-8x cheaper than CFA**, the two detectors it complements, and one to two orders of magnitude cheaper than ELA and clone detection. Above 2048px PRNU stops growing (it downsamples to `maximumWorkingDimension`) while this check keeps working at full resolution, so the gap narrows on very large images; it stays linear either way. `forensiclens-benchmark` times it alongside the other analyzers (the "Noise Level" rows of the [benchmark table](#benchmarking) after the next CI run).

### Limitations of the noise-level check

> **Treat a noise-level flag as a supporting signal, not evidence on its own.** Noise legitimately varies within an untouched photo, so this check produces more false positives than PRNU, especially on high-dynamic-range scenes.

- **Exposure.** A sensor's photon shot noise grows with the square root of the light it collects, so an untouched photo's shadows are less noisy than its highlights. Brightness by itself doesn't matter (the high-pass filter ignores it): with constant read noise, bands from brightness 40 to 220 measure the same. But under shot noise, a scene spanning shadows to highlights has noise levels spanning more than 2x. The check limits the damage two ways, and neither is complete:
  - When many blocks vary, the thresholds widen (three robust standard deviations), so a scene whose noise varies everywhere isn't flagged everywhere. The cost is sensitivity: in a strongly high-dynamic-range photo, a splice with a quarter of the expected noise can go uncaught while the same splice in an evenly lit photo is flagged. The tests pin down both sides.
  - A flagged block that's darker than typical and too smooth (or brighter and too noisy) by about the amount shot noise predicts (within a factor of 1.5 of `sqrt(block brightness / typical brightness)`) is marked as *exposure-explained*, says so in its indicator, and counts a quarter as much. One deep shadow in an otherwise evenly lit photo is still flagged as too smooth, a genuine false positive, but on its own it stays in the "likely authentic" range. A splice can land in a shadow too, which is why such blocks are down-weighted rather than dropped, and real sensors (read noise, tone curves, in-camera noise reduction) don't follow the shot-noise model exactly.
- **Texture and edges** leak into the high-pass residual and read as noise. The median-based estimate tolerates up to half a block of them, but a block full of fine texture (foliage, gravel, fabric, text) can be flagged as too noisy. Raise `noisyThreshold` if your images are heavily textured.
- **Defocus, motion blur, and smooth surfaces** look too smooth: an out-of-focus background or a clear sky carries less high-frequency detail, and in-camera noise reduction is often stronger in flat areas. Nearly clipped areas behave the same way; fully clipped blocks are skipped.
- **Compression and resizing** change noise unevenly with content. JPEG quantization removes more noise from flat blocks than textured ones, and downscaling averages noise away. Heavily processed copies, screenshots, and synthetic images often have no measurable noise at all and are reported as not assessed.
- **It can't tell sources apart by noise level alone.** A splice from a camera with a similar noise level, at a similar ISO, is invisible to it; that's what PRNU's pattern matching is for.
- **8-bit quantization.** The residual of 8-bit pixels is coarsely quantized (whole numbers, for grayscale input), so on very clean images (noise around 1 gray level or less) block estimates are coarse, and the ratio between blocks moves in visible steps.
- Defaults were tuned on synthetic images (see Testing), not on a real-photo benchmark. Calibrate on your own data with `forensiclens-eval`, and read flags next to what PRNU and CFA say about the same blocks.

## Supported Formats

ForensicLens identifies a file's format from its contents (magic numbers and container headers), never from its name. Extensions only decide which files `batch` and `forensiclens-eval` pick up from a directory.

| Format | Extensions | Pixels decoded by | EXIF read from | Analyzers |
|---|---|---|---|---|
| JPEG | `.jpg`, `.jpeg` | Built in, pure Swift (`JPEGDecoder`) | `APP1` segment | Every analyzer |
| PNG | `.png` | Built in, pure Swift (`PNGDecoder`, inflate included) | `eXIf` chunk | Every analyzer |
| BMP | `.bmp` | Built in (`CStbImage`) | (none) | Every pixel analyzer |
| PPM / PGM (binary) | `.ppm`, `.pgm` | Built in (`CStbImage`) | (none) | Every pixel analyzer |
| HEIF / HEIC | `.heic`, `.heif`, `.hif` | libheif, loaded at run time | `Exif` item | Every analyzer except the JPEG-specific ones |
| WebP (lossy and lossless) | `.webp` | libwebp, loaded at run time | `EXIF` chunk | Every analyzer except the JPEG-specific ones |

Video and audio files are recognized the same way, from their contents first, and go to video or audio analysis instead: MP4, MOV, MKV, WebM, AVI, MPEG-TS, MPEG-PS, and FLV videos; WAV, AIFF, MP3, AAC, M4A, FLAC, and Ogg audio. See [Video Forensics](#video-forensics) and [Audio Forensics](#audio-forensics). `forensiclens-cli formats` lists all of them and whether the libraries and tools each needs were found.

TIFF, AVIF, GIF, and other formats aren't supported: they fail with an "unrecognized image format" error, and `batch` skips them with that reason. Every format decodes to the same 8-bit `PixelBuffer` (RGB, or one channel for grayscale), so the analyzers don't know or care where the pixels came from. A HEIC is decoded as it's meant to be displayed (rotation and mirroring applied), images with more than 8 bits per channel are reduced to 8, and alpha is dropped. Only the primary image of a HEIF file is analyzed. Animated WebP is rejected with a clear error.

### JPEG

JPEG pixels are decoded in pure Swift, with no codec library: baseline and extended sequential (SOF0/SOF1), multi-scan sequential, and progressive JPEG (SOF2, spectral selection and successive approximation); grayscale, YCbCr, and RGB (per an Adobe `APP14` marker or `R`/`G`/`B` component IDs); every common chroma subsampling (4:4:4, 4:2:2, 4:2:0, 4:4:0, 4:1:1, and other integral factors); and restart markers. The inverse DCT, chroma upsampling, and color conversion follow libjpeg-turbo's defaults (islow IDCT, "fancy" upsampling).

These variants aren't decoded: CMYK and YCCK (four components), 12-bit samples, lossless, hierarchical, and arithmetic-coded JPEG. Such a file still loads: its EXIF metadata and thumbnail are analyzed as usual, and every pixel analyzer reports that it couldn't run, with the reason ("Unsupported image format variant: JPEG with CMYK or YCCK color (four components)"). A damaged or truncated JPEG is treated the same way.

To check a particular file, `forensiclens-cli info photo.jpg` prints whether its pixels decode (and if not, why), whether it's baseline or progressive, its chroma subsampling, and the quality it was saved at, estimated from its quantization table by matching the standard IJG tables (exact for files written by libjpeg and most software built on it; for cameras with their own tables it's the nearest IJG quality, only a rough guide).

### PNG

PNG is decoded in pure Swift too, inflate included: every color type (grayscale, RGB, palette, grayscale with alpha, RGBA), every bit depth the format allows (1, 2, 4, 8, and 16), all five row filters, and Adam7 interlacing. Chunk CRCs and the zlib stream's Adler-32 checksum are verified; a critical chunk with a bad CRC is an error, an ancillary one is skipped, as libpng does. 16-bit samples keep their high byte, palette images expand to RGB, and alpha (including `tRNS` transparency) is dropped, leaving the stored colors, as with HEIF and WebP. EXIF is read from the `eXIf` chunk. A PNG whose pixels can't be decoded is an error (and `batch` skips it), since unlike a JPEG it has no metadata worth analyzing on its own.

### Orientation

Pixels are always analyzed in stored orientation, so every region a report gives is in stored-pixel coordinates, whatever the EXIF `Orientation` tag says. The tag matters only where regions are drawn over the image for a person: the HTML report and the web demo show a JPEG upright, as browsers do, and turn the overlay boxes to match. PNG and WebP are shown as stored, since browsers differ on honoring their orientation tag. (HEIC is the exception the other way: libheif applies its rotation and mirroring while decoding, as noted above.)

### Safety limits

Both decoders check sizes before allocating: an image over 2^27 pixels (about 134 megapixels) is refused from its header; a PNG may not inflate to more than 512 MiB, and its compressed data must inflate to exactly the size its header implies, so a decompression bomb stops at that size; a JPEG may have at most 100 scans; and a file whose data is too short to describe the image it claims (deflate can't expand data more than 1032-fold, and every JPEG block costs at least one bit) is refused before anything that size is allocated. Truncated or corrupt input returns an error, never a crash, a hang, or a partially decoded image; the test suite checks this by truncating fixtures at every offset, corrupting every byte, and decoding a thousand randomly damaged files.

### Format-agnostic and JPEG-specific detectors

- **Format-agnostic: copy-move (clone) detection, PRNU sensor noise, CFA demosaicing (RGB only), noise-level consistency, EXIF metadata, and EXIF thumbnail consistency.** These run on the decoded pixels or on the EXIF block, whatever the container. EXIF from HEIF and WebP goes through the same reader as JPEG's `APP1` segment (`ContainerMetadata` only finds the block), so every metadata check and the thumbnail check work the same way on all three.
- **JPEG-specific: Error Level Analysis, JPEG ghost detection, and double JPEG compression detection.** All three model JPEG's 8x8 DCT quantization. HEIC uses HEVC and lossy WebP uses VP8, with different block sizes and transforms and in-loop deblocking, and lossless WebP isn't lossy at all. On those formats they would measure codec artifacts rather than edits, so they report **"not applicable"** with a score of 0 and the reason in the summary. PNG, BMP, and PPM/PGM still get them, because such a file is often a decoded JPEG and keeps its compression history.

A few format-specific notes:

- **Lossy compression weakens the finest traces.** JPEG's quantization, and re-encoding with HEVC or VP8 (all with chroma subsampling), wipe out much of the sensor noise and Bayer interpolation pattern that PRNU and CFA analysis read, so on a typical JPEG or phone HEIC those two are more likely to report "not assessed", or miss an edit, than on lossless input; the more strongly compressed the file, the more so. Clone detection, the EXIF checks, and the thumbnail check hold up much better. The end-to-end tests check clone, PRNU, CFA, and thumbnail detection on bit-exact lossless WebP, and clone, PRNU, and thumbnail detection on lossless HEIC.
- **HEIF thumbnails.** The thumbnail check reads the JPEG thumbnail in EXIF IFD1. Many HEIC files, iPhone captures among them, store their thumbnail as a separate HEVC image instead, which this check doesn't read, so it's often "not applicable" for them.
- **Missing EXIF.** A HEIF file without EXIF is treated like a JPEG without it (flagged only with `metadata.flagMissingExif`). A WebP without EXIF never is: most WebP files are web exports whose encoder never wrote any.

### Installing libheif and libwebp

HEIC is HEVC-coded, and writing an HEVC decoder is far outside this project's scope. ForensicLens uses the reference open-source implementations instead: [libheif](https://github.com/strukturag/libheif) (with libde265 for HEVC), used by GIMP, ImageMagick, and most Linux desktops, and Google's [libwebp](https://chromium.googlesource.com/webm/libwebp). Neither is linked at build time. The `CImageCodecs` target opens them with `dlopen` the first time a HEIF or WebP file needs decoding, declaring only the functions it uses from their long-stable C APIs. That keeps the image library dependency-free: building it needs nothing but the Swift toolchain, so the WebAssembly demo is unaffected. (The CLI also fetches swift-crypto, for report signing.) Installing either library later turns its format on without rebuilding. macOS and Linux use the same code path. macOS's ImageIO can decode HEIC natively, but using it there and libheif on Linux would give two decoders with slightly different output for the same file.

Install the libraries (runtime packages are enough, no `-dev` packages needed):

| Platform | Command |
|---|---|
| macOS (Homebrew) | `brew install libheif webp` |
| Ubuntu 24.04+ / Debian 13+ | `sudo apt install libheif1 libheif-plugin-libde265 libwebp7` |
| Older Ubuntu / Debian | `sudo apt install libheif1 libwebp7` (libde265 is built into `libheif1` there) |
| Fedora | `sudo dnf install libwebp libheif-freeworld` (`libheif-freeworld` is in RPM Fusion; Fedora's own `libheif` can't decode HEVC) |

Then check what was found:

```sh
forensiclens-cli formats
```

It lists every format and either the library it loaded (for example `decoded by libheif 1.17.6 (/usr/lib/x86_64-linux-gnu/libheif.so.1)`) or why not, with the install command. Libraries are looked up by their usual names on the system library path, plus the Homebrew (`/opt/homebrew/lib`, `/usr/local/lib`) and MacPorts locations on macOS. Set `FORENSICLENS_LIBHEIF_PATH` or `FORENSICLENS_LIBWEBP_PATH` to the full path of a library file to use a specific copy. Without a library, its files fail with an error naming the library and how to install it (and `batch` skips them with that reason), while everything else works as before. Windows and WebAssembly have no run-time library loading here, so HEIF and WebP are unavailable on those platforms.

Library users can check the same thing with `CodecLibrary.libheif.status` / `CodecLibrary.libwebp.status`. A new format plugs in behind the `PixelDecoder` protocol, with one decoder per file under `Sources/ImageDecoding/Decoders/`, without touching the analyzers.

**Where decoding lives.** BMP and binary PPM/PGM are decoded by `CStbImage` (C), JPEG and PNG by `JPEGDecoder` and `PNGDecoder` (Swift), all behind the `ImageDecoding` module, so JPEG and PNG work on every platform the package builds for, WebAssembly included. Library users can call `JPEGDecoder` and `PNGDecoder` directly, or go through `ImageData.load`, which picks the decoder from the file's contents.

## Benchmarking

```sh
scripts/benchmark/run.sh
```

This builds and runs `forensiclens-benchmark` in release mode against synthetic noise images at a few sizes.

The table below is generated by [`.github/workflows/benchmark.yml`](.github/workflows/benchmark.yml) from that script's `--json` output (via `scripts/benchmark/update-readme.sh`) and reflects the most recent run on GitHub's `ubuntu-24.04` runners, so it stays current without anyone copying numbers in by hand. **Don't hand-edit the table between the markers below** -- change the benchmark script or the workflow instead and let CI regenerate it; a manual edit will just get overwritten on the next run.

<!-- BENCHMARK-TABLE-START -->

| Analyzer | Image size | Time (ms) |
| --- | --- | --- |
| ELA | 64x64 | 2.71 |
| Clone Detection | 64x64 | 0.82 |
| Double Compression | 64x64 | 1.56 |
| PRNU | 64x64 | 0.00 |
| CFA | 64x64 | 0.00 |
| JPEG Ghost | 64x64 | 2.88 |
| Noise Level | 64x64 | 0.00 |
| Metadata | 64x64 | 0.00 |
| ELA | 128x128 | 9.53 |
| Clone Detection | 128x128 | 8.93 |
| Double Compression | 128x128 | 7.90 |
| PRNU | 128x128 | 1.90 |
| CFA | 128x128 | 2.40 |
| JPEG Ghost | 128x128 | 11.43 |
| Noise Level | 128x128 | 0.31 |
| Metadata | 128x128 | 0.00 |
| ELA | 256x256 | 37.85 |
| Clone Detection | 256x256 | 49.63 |
| Double Compression | 256x256 | 28.25 |
| PRNU | 256x256 | 7.63 |
| CFA | 256x256 | 9.51 |
| JPEG Ghost | 256x256 | 46.05 |
| Noise Level | 256x256 | 1.14 |
| Metadata | 256x256 | 0.00 |

<!-- BENCHMARK-TABLE-END -->

ELA scales roughly linearly with pixel count, since it's a fixed amount of work per 8x8 block -- multiplied by the number of quality levels in `elaQualityLevels` (3 by default), since it recompresses once per configured level. Dropping to fewer quality levels is the lever to pull if ELA itself is the bottleneck; the table above reflects the default three-level scan, so it runs roughly 3x what a single-quality scan would take. Clone detection scales worse: block matching compares every candidate block against every other candidate block, which is quadratic in block count. So a larger `blockSize` or `blockStride` in `forensiclens.yaml` is the lever to pull if it's too slow on large images. The clone timings include the rotation/scale-tolerant feature-matching pass, which adds keypoint extraction (roughly linear in pixel count) and keypoint matching (quadratic in `maximumKeypoints`, but with very cheap comparisons). `--no-feature-matching` drops back to block matching alone. Metadata analysis only reads a file's header, so its cost stays flat regardless of image size. PRNU analysis scales linearly with pixel count up to `maximumWorkingDimension`, past which the image is downsampled to fit, so its cost levels off. At the default 64px block size, the 64x64 row holds a single block, below the four the check needs, so it only measures that size check. The larger rows run the full wavelet denoise and consistency pass. The table doesn't include reference verification (`--reference`), which adds FFTs on top. CFA analysis is linear in pixel count. JPEG ghost detection costs about 1.2x ELA (11 single-channel re-compressions against ELA's 9). The benchmark's never-compressed noise images have no JPEG history, but finding that out takes the full sweep, so its rows show the whole cost. The benchmark's random-noise images carry no demosaicing pattern, so its rows cover measuring every block, and skip only the cheap per-block scoring that a "not assessed" result never reaches.

These sizes all sit well under the default `tilingThreshold` (4096px), so the table above reflects the untiled, single-block path every image this small already used before tiling existed. A genuinely "large" case -- large enough to trigger tiling automatically -- isn't in the automated table above: clone detection's quadratic block-comparison cost (see above) makes a multi-thousand-pixel image impractically slow for a CI benchmark run regardless of tiling, since tiling pools candidates globally rather than shrinking that comparison (a correctness requirement -- see "Tiled processing for large images"). Tiling exists to bound peak *memory* on a large image, not to reduce total analysis work, so it wouldn't materially change these numbers anyway for the analyzers it does apply to. To see tiling's effect on a specific large image of your own, compare `--tile-size <n>` against `--no-tiling` directly:

```sh
forensiclens-cli report large-photo.bmp --tile-size 512 --json
forensiclens-cli report large-photo.bmp --no-tiling --json
```

### Decoding performance

Decoding comes before any analysis, so it's measured separately, by [`.github/workflows/decode-benchmark.yml`](.github/workflows/decode-benchmark.yml) running `scripts/benchmark/decode.sh`:

```sh
scripts/benchmark/decode.sh                       # Linux, with Python 3 and Pillow
forensiclens-benchmark decode photo.jpg --runs 5  # one file, anywhere
```

The test images are photo-like (gradients with coarse and fine noise), written by Pillow: a baseline and a progressive JPEG at quality 90, 4:2:0, and an 8-bit RGB PNG at zlib level 6. Time is the median of 3 decodes in one process; peak memory is the whole process's maximum resident set (GNU `time`), so it includes the file, the decoded image and the runtime. Measured on a GitHub-hosted `ubuntu-24.04` runner (x86_64, 4 cores), Swift 6.3.3, release build, on 2026-12-31:

| Image | Format | File size | Decode time | Peak memory |
|---|---|---|---|---|
| 12 MP (4000x3000) | baseline JPEG | 3 MiB | 154 ms | 74 MiB |
| 12 MP (4000x3000) | progressive JPEG | 3 MiB | 271 ms | 108 MiB |
| 12 MP (4000x3000) | PNG | 24 MiB | 283 ms | 169 MiB |
| 24 MP (6000x4000) | baseline JPEG | 7 MiB | 315 ms | 129 MiB |
| 24 MP (6000x4000) | progressive JPEG | 6 MiB | 553 ms | 151 MiB |
| 24 MP (6000x4000) | PNG | 49 MiB | 599 ms | 287 MiB |

Decoding is single-threaded and scales about linearly with pixel count. A progressive JPEG takes nearly twice as long as a baseline one, because it keeps every quantized coefficient (2 bytes per pixel per component) until its last scan and reads the data in several passes; a baseline file is decoded straight into the output. A PNG's peak is its compressed data, the inflated scanlines (3 bytes per pixel plus a filter byte per row) and the decoded image at once. Shared runners are noisy, so treat the times as a rough guide.

## Evaluation

The benchmark above measures how *fast* ForensicLens is. `forensiclens-eval` measures how *accurate* it is: it runs the full analysis pipeline (the same `ForensicLensEngine` / `SuspicionScorer` path and the same skip-on-error fault isolation `batch` uses) over a labeled dataset of authentic and tampered images, flags each image whose suspicion score meets a threshold, and reports precision, recall, F1, accuracy, and the confusion matrix. "Tampered" is the positive class, so precision answers "of the images ForensicLens flagged, how many were really tampered?" and recall answers "of the tampered images, how many did it flag?"

### Dataset layout

`--dataset` accepts either of two layouts:

1. **Folders** (recommended): a root directory with an `authentic/` and a `tampered/` subdirectory. Each is scanned recursively, so nested folders (e.g. `tampered/CM/` and `tampered/Sp/`) are fine. Which files count as images is controlled by `--extensions` (default: `bmp,heic,heif,hif,jpeg,jpg,pgm,png,ppm,tif,tiff,webp`). A file in a format this build can't decode (a TIFF, or a HEIC without libheif installed) is skipped and listed in the report, like a corrupt one. A JPEG whose pixels can't be decoded (CMYK, say) isn't skipped: it's scored on its metadata alone, as `batch` would score it.

   ```
   my-dataset/
     authentic/
       img001.bmp
       ...
     tampered/
       img101.bmp
       ...
   ```

2. **CSV manifest**: a file with one `path,label` row per image, for datasets that don't naturally split into two folders. Relative paths resolve against the manifest's own directory; an optional `path,label` header row, blank lines, and `#` comments are ignored; paths containing commas can be double-quoted. Labels are `authentic` or `tampered` (case-insensitive), and the aliases `au`/`tp` (CASIA's filename prefixes), `real`/`fake`, `original`/`forged`, and `0`/`1` are accepted too.

   ```csv
   path,label
   images/Au_ani_00001.bmp,authentic
   images/Tp_D_NRN_S_N_ani00018_sec00096_00138.bmp,tampered
   ```

A missing `authentic/` or `tampered/` folder, an empty class, a malformed manifest line, or an unknown label stops the run with an error naming the problem (and the manifest line number, where relevant). An individual unreadable or undecodable image, on the other hand, is logged as a warning, skipped, excluded from the metrics, and listed under `skipped` in the JSON report -- exactly like `batch`. A JPEG that could only be scored from its metadata (see `batch` under [CLI usage](#cli-usage)) is kept in the metrics, but the report counts such images (`counts.metadataOnly`), notes them under the header, and marks each sample with `metadataOnlyReason` in JSON, so you can see how many of the scores rest on metadata alone. `--exclude-metadata-only` leaves them out of the metrics instead, listed under `skipped` with the reason, to measure what the pixel analysis does by itself.

### Using CASIA

[CASIA](http://forensics.idealtest.org/) (v1.0 and v2.0), from the Institute of Automation, Chinese Academy of Sciences, is the standard academic benchmark for image tampering detection. **It is not redistributable and is not included in this repository.** You have to request/download it yourself from its official source and use it under the terms of its license. `forensiclens-eval` never downloads anything: it only reads a dataset you've already placed on disk.

CASIA doesn't use this project's folder names. Both versions ship authentic images in an `Au/` folder and tampered images in a `Tp/` folder (CASIA v1.0 further splits `Tp/` into `CM/` copy-move and `Sp/` splicing subfolders), and every filename is prefixed `Au_` or `Tp_`. Ground-truth masks, if you downloaded them, are a separate set of files: keep them out of the dataset folders, since they aren't images to classify.

CASIA's JPEGs and BMPs are read as they are: since 3.7, JPEG pixels are decoded, so they no longer need converting first. Only its TIFFs (some of CASIA v2.0's tampered images) need a step, since TIFF isn't supported: convert them to PNG, which is lossless, so the pixels stay exactly as they were. With [ImageMagick](https://imagemagick.org/):

```sh
mkdir -p casia2-prepared/authentic casia2-prepared/tampered
cp CASIA2/Au/*.jpg CASIA2/Au/*.bmp casia2-prepared/authentic/
cp CASIA2/Tp/*.jpg casia2-prepared/tampered/
magick mogrify -path casia2-prepared/tampered -format png CASIA2/Tp/*.tif
```

(For CASIA v1.0, which is all JPEG, copy both `Tp/CM/` and `Tp/Sp/` into `tampered/`.) If you'd rather keep everything in one flat folder, build a manifest from the filename prefixes instead:

```sh
cd casia2-flat
{ echo "path,label"
  for f in *.jpg *.bmp *.png; do
    case "$f" in
      Au_*) echo "$f,authentic" ;;
      Tp_*) echo "$f,tampered" ;;
    esac
  done; } > manifest.csv
```

### Running it

```sh
# Single threshold (default 45, where SuspicionScorer's verdict turns "suspicious")
swift run -c release forensiclens-eval --dataset casia2-prepared

# A custom threshold, also saving the full report (metrics + per-image scores) as JSON
swift run -c release forensiclens-eval --dataset casia2-prepared --threshold 30 --output eval.json

# Sweep thresholds 0-100 in steps of 5 and report which one maximizes F1
swift run -c release forensiclens-eval --dataset casia2-prepared --sweep

# The same, counting only images whose pixels were decoded and analyzed
swift run -c release forensiclens-eval --dataset casia2-prepared --sweep --exclude-metadata-only

# Finer sweep over a narrower range, exported as CSV for plotting precision/recall curves
swift run -c release forensiclens-eval --dataset casia2-flat/manifest.csv \
  --sweep --sweep-min 10 --sweep-max 60 --sweep-step 1 --csv sweep.csv --output sweep.json
```

Images are scored once per run, so a sweep costs no more analysis time than a single threshold. The sweep's best-F1 threshold is the number to use when tuning the score you act on from `forensiclens-cli`. `--config` takes the same `forensiclens.yaml` as the CLI, so you can measure how a config change affects accuracy, and `--max-concurrency` bounds parallelism like it does for `batch`. Run `forensiclens-eval --help` for every option.

### Not part of CI

Unlike the benchmark table above, which `.github/workflows/benchmark.yml` regenerates automatically, **evaluation results are not produced by CI** and never will be: the dataset can't be bundled with the repository or downloaded automatically. Run the evaluation locally and record results by hand, noting the dataset and version, how it was prepared, the ForensicLens commit, the config, and the threshold, so the number can be reproduced. No CASIA results are published in this README yet. The `swift test` suite only checks the evaluation tool itself, against a tiny synthetic dataset.

The detectors' thresholds were developed on synthetic images, not tuned on a labeled set of real photographs, and no accuracy figure for JPEG input has been measured. Results from before 3.7 aren't comparable either: JPEGs then got metadata analysis only, and now every detector runs on their pixels. Evaluate on your own data before relying on a threshold.

## Testing

```sh
swift test
```

The whole suite runs offline, without special privileges or real photos, against synthetic images built in-memory by `Tests/ForensicLensTests/Fixtures.swift`. Each analyzer has its own test file (`ELAAnalyzerTests.swift`, `MetadataAnalyzerTests.swift`, `CloneDetectionAnalyzerTests.swift`, `DoubleCompressionAnalyzerTests.swift`), plus `ScoringTests.swift` and `ConfigTests.swift`, and between them they cover edge cases like corrupt image bytes, images with no EXIF, and uniform images with nothing to clone. `RANSACAffineEstimatorTests.swift` covers geometric verification on its own, with no images: synthetic point correspondences generated from a known transform, mixed with planted outliers, must give back that transform's rotation, scale, and translation with every outlier rejected, even when outliers outnumber inliers. Random correspondences, too few correspondences, and collinear points must give no estimate rather than a bogus one. `FeatureCloneDetectionTests.swift` covers the rotation/scale-tolerant clone pass end to end. It pastes a patch of a synthetic texture back into the image after rotating it 30 or 90 degrees, scaling it 1.25x, or rotating 45 degrees while shrinking it to 0.8x. It then checks that the clone is found with the right rotation and scale, and that both reported regions overlap the known ground truth. It also checks that block matching alone misses the rotated copy, that authentic texture, pixel noise, flat images, and tiny images produce no clone (and no crash), and that a rotated clone split across tiles is still found when tiled. `FeatureMatchingCLITests.swift` covers the `--no-feature-matching` flag. The PRNU tests simulate camera sensors (`PRNUFixtures.swift`): a fixed per-pixel gain pattern applied to smooth synthetic scenes, plus read noise. `PRNUMathTests.swift` checks the math on its own against exact or analytic answers: wavelet reconstruction and orthonormality, the Wiener shrinkage rule, FFT outputs and shift recovery, NCC values, lag-correlation signatures of checkerboard and stripe patterns, leave-one-out medians, the consistency formula, and PCE. `PRNUAnalyzerTests.swift` splices a block with no sensor noise, and one with spatially correlated noise, into a simulated capture and checks that exactly that block is flagged, including at reduced working resolution. It also checks that an untouched capture, a uniform image, a clipped image, and a too-small image produce no false finding. `PRNUReferenceTests.swift` builds a fingerprint from five captures of one simulated sensor and checks that a new capture from that sensor matches while one from a different sensor scores lower. It also covers every building error (too few images, mismatched sizes, noiseless references, undecodable or missing files) and `--reference` end to end. The CFA tests simulate a Bayer camera (`CFAFixtures.swift`): a smooth RGB scene is sampled through an RGGB mosaic with sensor noise and bilinearly demosaiced. `CFAPeriodicityTests.swift` checks the math on hand-built grids: the predictor, lattice phases, and the strength statistic's exact values. It also checks that an interpolated green-like or red-like pattern scores high on the right phase, that random noise scores near zero, and that one high-energy block can't outvote the rest. `CFAAnalyzerTests.swift` splices a block of random pixels, one rendered without a mosaic, one upsampled by pixel duplication, and one from a capture with a one-pixel-shifted Bayer grid into a simulated capture. It checks that exactly that block is flagged, and the shifted one as a shifted lattice. It also checks that an untouched capture, an image with no mosaic at all, random noise, flat, grayscale, and too-small images produce no false finding. The JPEG ghost tests build every JPEG with the same simulator the analyzers use. `JPEGGhostMathTests.swift` checks the sweep's quality levels, block difference maps, the ghost quality of hand-made difference curves (a steadily falling curve has none, the lowest of several dips wins, shallow ripples and the lossless end never count), and the dominant-quality vote. `ConfigTests.swift` covers the `jpegGhost` and `thumbnail` sections. `JPEGDecoderTests.swift` round-trips images through a test-only baseline encoder (`TestJPEGEncoder.swift`: 4:4:4, 4:2:0 with restart markers, grayscale). It decodes a JPEG written by an independent encoder (Windows' GDI+, embedded in the test), checks 1/8-scale decoding against full-scale block means, and makes sure truncated, corrupt, progressive, and non-JPEG input fail with a clear error. `ThumbnailSimilarityTests.swift` checks resampling, letterbox trimming, aspect ratios, and the similarity score on small synthetic planes: identical and brightness-shifted images score 1, unrelated ones near 0, and one replaced cell is found and located. `ThumbnailConsistencyAnalyzerTests.swift` builds complete camera-style JPEGs with an EXIF thumbnail in IFD1. An unedited image must match its thumbnail. An object pasted in after the thumbnail must be flagged as a content mismatch at that spot. A 16:9 crop of a 4:3 photo must be reported as reframed rather than edited. A letterboxed 3:2 thumbnail must not be mistaken for a crop. No thumbnail, no EXIF, a truncated or uncompressed thumbnail, an undecodable main image, and a non-JPEG file must all be not applicable. `JPEGGhostAnalyzerTests.swift` takes a host texture saved at one quality, splices in a block of another texture pre-compressed at a clearly different quality, and saves the composite again. It checks that exactly the spliced blocks are flagged, both for a quality-60 patch in a quality-85 image and for a quality-90 patch in a quality-70 image saved at 90, in grayscale and RGB. It also checks that an untouched JPEG is consistent and that a patch re-saved at a coarser quality goes undetected (a documented limitation). Finally, a never-compressed image must report "not applicable", a JPEG-tagged file without a usable ghost "not assessed", and flat, too-small, and too-narrow-range inputs a clear summary. `DoubleCompressionAnalyzerTests.swift` builds its own synthetic, natural-photo-like texture and feeds it through the same block-DCT recompression simulator `ELAAnalyzer` uses -- once for the single-compression case, twice at different qualities for the double-compression case -- to verify the periodicity check fires only on the latter. `BatchCommandTests.swift` covers the `batch` CLI command; it's the one file in the suite that touches the filesystem, writing its fixture images to a temporary directory (still no network access, and nothing committed to the repo) to exercise real directory scanning and fault isolation on a corrupt file. `TilingTests.swift` covers the tiling layer directly: tile geometry (including partial edge tiles on an image that doesn't divide evenly), automatic activation above `tilingThreshold`, that `--no-tiling` and forced tiling produce materially equivalent scores on the same image, and -- the one correctness requirement in this feature, not just a performance one -- that a synthetic clone spanning two distant tiles is still detected. `TilingCLITests.swift` covers `--tile-size` / `--no-tiling` flag parsing, including the two flags' mutual exclusivity. `FailThresholdTests.swift` covers `batch --fail-threshold`: a run with an image at or above the threshold exits non-zero, one below it exits 0, and skipped files never count. It also covers `batch` over an explicit list of files. The GitHub Action itself is exercised in CI by `.github/workflows/test-action.yml`, against the small fixture images in `.github/action-test-fixtures`. `EvaluationMetricsTests.swift` checks the precision/recall/F1/accuracy and threshold-sweep math against hand-worked confusion matrices, with no images involved, and `EvaluationToolTests.swift` covers `forensiclens-eval`'s dataset layouts and manifest parsing, its error messages for a malformed dataset, and an end-to-end run (single threshold and sweep, JSON and CSV output) over a handful of synthetic authentic and copy-move images written to a temporary directory, including a corrupt file that must be skipped rather than abort the run. The AI-generated image tests isolate each trace in its own synthetic fixture (`AIGeneratedFixtures.swift`): a camera-like capture through a simulated sensor, a noise-free render, and a periodic upsampling pattern (a checkerboard plus a period-4 component). `PowerSpectrumTests.swift` checks the shared frequency-domain utility against pure tones, a Nyquist checkerboard, constant planes, and white noise. `SpectralArtifactDetectorTests.swift` checks that the grid pattern scores high, with and without camera noise on top, that natural-photo-like noise and white noise score exactly 0, and that tiny, flat, and empty images give an insufficient measurement instead of a crash. `PRNUGlobalPresenceTests.swift` checks that simulated camera noise doesn't flag while noise-free, periodic, and smoothed residuals do. It also checks that the local PRNU check calls the noise-free fixture consistent while the global check flags it, and that a locally tampered camera image still carries a fingerprint. `AIGenerationScoreTests.swift` checks the combination rule at every weight, and `AIGeneratedImageAnalyzerTests.swift` runs both signals end to end on the likely-fake and likely-real images. Those end-to-end tests check that only the combination scores under the default rule, that either signal alone scores once `singleSignalWeight` allows it, that degenerate images give a low-confidence result, and that the wording never claims a verdict. `AIGeneratedCLITests.swift` covers the `aigenerated` command and its HTML layer. The noise-level tests build their images from the same smooth synthetic scene with seeded Gaussian noise (`NoiseLevelFixtures.swift`). `NoiseVarianceTests.swift` checks the two smallest units on inputs with exact answers: the high-pass filter cancels flat areas, linear gradients, and curvature along one axis, a single spike gives back the mask itself, a +-a checkerboard has a variance of exactly 256a^2/36, the median-based estimate ignores a minority of outliers that dominate the mean-square one, Gaussian noise of a known sigma is recovered to within a few percent, and the quickselect median matches a sorted median on random, constant, and sorted input. `NoiseDeviationTests.swift` checks the comparison rules on plain numbers: the median baseline and its robust spread, cutoffs that widen but never tighten, the direction of a deviation, its severity, and which deviations brightness-dependent shot noise explains. `NoiseLevelAnalyzerTests.swift` splices a box-blurred block and a block with four times the noise into an otherwise uniformly noisy image and checks that exactly those two are flagged, as too smooth and too noisy respectively, in grayscale and RGB, at 64px and 32px blocks, with each threshold controlling only its own direction. It also checks that an untouched image is consistent everywhere, and that uniform-color, blown-out, too-small, and undecoded images give a clear low-confidence result instead of a crash. `NoiseLevelExposureTests.swift` documents the false-positive behavior on untouched images with varying brightness: constant read noise across very different exposures and moderate shot-noise differences are never flagged; a strongly high-dynamic-range scene widens the cutoffs instead of flagging, at the cost of missing a splice the same check catches in an evenly lit scene; and one deep natural shadow in an evenly lit scene is flagged as too smooth but marked exposure-explained and kept under a score of 20. `NoiseLevelPipelineTests.swift` covers the engine, the enabled flag, running it alone with every heavier detector off, tiling, and the scorer, and `NoiseLevelCLITests.swift` the `noiselevel` command and its HTML layer.

The HEIF/HEIC and WebP tests build their fixtures in-process too, with libheif and libwebp's own encoders, from the same synthetic pixels as every other test. `HEIFWebPDecodingTests.swift` checks format detection, that lossless WebP round-trips bit-exactly, that lossy WebP and HEIC keep their dimensions and colors, and that truncated or garbled files fail with a clear `ImageDecodingError` instead of crashing. `HEIFWebPMetadataTests.swift` checks EXIF extraction from hand-assembled HEIF (`Exif` item in `mdat` or `idat`) and WebP (`EXIF` chunk) containers, including malformed ones, and that `MetadataAnalyzer` scores them like JPEG. `JPEGSpecificDetectorApplicabilityTests.swift` checks that ELA, JPEG ghost, and double-compression detection report "not applicable" on HEIF and WebP, tiled or not. `HEIFWebPPipelineTests.swift` runs the full engine on HEIF and WebP files carrying a planted copy-move clone, PRNU splice, CFA splice, or edit after the EXIF thumbnail, and checks that each is found through the new decoders. `HEIFWebPBatchTests.swift` and `HEIFWebPEvaluationTests.swift` cover default extensions, `formats`, and skipping corrupt HEIF/WebP files in `batch` and `forensiclens-eval`. Tests that need libheif or libwebp skip themselves (with the install command) when the library isn't installed. CI installs both, plus libheif's HEVC encoder plugin for writing the fixtures, and sets `FORENSICLENS_REQUIRE_IMAGE_CODECS=1`, which turns a missing library into a failure instead of a skip.

The JPEG and PNG decoders are tested against files on disk, in `Tests/DecoderFixtures`, each with the pixels a reference decoder produces for it:

- **JPEG** (`jpeg/`): 27 small files covering grayscale and color, 4:4:4, 4:2:2, 4:2:0, 4:4:0, 4:1:1 and mixed sampling, progressive and multi-scan files, restart intervals, optimized Huffman tables, Adobe RGB and YCC markers, and odd sizes, plus a CMYK file under `unsupported/`. `scripts/decoder-fixtures/make_jpeg_fixtures.py` writes them with Pillow (and, for variants Pillow can't write, a small encoder next to it) and stores libjpeg-turbo's decoded output as PPM/PGM. `JPEGReferenceTests.swift` requires every pixel within 1 of it.
- **PNG** (`png/`): 41 files covering every color type, every bit depth, all five filters, Adam7, stored, fixed-Huffman and dynamic blocks, many and one-byte IDAT chunks, and ancillary chunks, written byte by byte by `make_png_fixtures.py` so they cover cases encoders avoid. `PNGReferenceTests.swift` requires an exact match, and CI's `decoder-references` job checks every reference image against libpng's own decoder (`pngtopnm`) with `check_png_fixtures.py`.
- **Scenes** (`scenes/`): a clean, a cloned and a spliced 512x384 JPEG, simulated through a Bayer sensor with PRNU and noise by `make_scene_fixtures.py`. `ImageEndToEndTests.swift` runs the whole pipeline on them: the clean photo must not be "likely manipulated", and the clone and the splice must be found where they are.

`JPEGMalformedInputTests.swift` and `PNGMalformedInputTests.swift` cut those files short at every offset, flip bits in every byte, damage the compressed data at random (fixing up PNG's CRCs, so the inflater itself has to cope), and build hostile headers: oversized dimensions, decompression bombs, over-subscribed Huffman tables. Every case must end in an error or a correctly sized image, never a crash or a hang.

Confidence calibration and the narrative are tested on synthetic findings with hand-worked expected scores, and end to end. `ConfidenceCalibrationTests.swift` checks normalization against each detector's ceiling, reliability weighting (the noise-level check's strongest finding calibrates to 40 where the suspicion score says 80), and the evidence combination. `RegionAgreementCalibrationTests.swift` checks the agreement boost: PRNU and CFA on the same block give 76.6 against 69.8 apart, same-family detectors and whole-image detectors earn nothing, regions must overlap by a quarter, the boost is capped, and only the strongest area counts. `NotApplicableCalibrationTests.swift` checks the status of every kind of finding, real analyzer output on HEIF/WebP and tiny images included, and that not-applicable, unassessed, and failed detectors neither add nor dilute evidence; nothing assessable is "inconclusive". `NarrativeGeneratorTests.swift` and `NotApplicableNarrativeTests.swift` check, by key terms and structure rather than exact sentences, that the narrative names the right detectors and regions, leads with agreeing areas, differs between brief and full, merges runs of blocks into areas, and explains checks that didn't apply as such. `NarrativeEndToEndTests.swift` runs the engine on a synthetic image with a spliced block and a copy-move clone and checks the report points at both. `ReportOutputTests.swift`, `HTMLExplanationTests.swift`, `NarrativeCLITests.swift`, and `ReportConfigTests.swift` cover the text, JSON, and HTML output, `--narrative`, and the `report` config section.

Video analysis has unit tests that need no FFmpeg and end-to-end tests that encode real files with it. `VideoProbeTests.swift` covers:
- container sniffing, including HEIF and AVIF stills that must stay images and damaged files named by extension;
- parsing of canned `ffprobe` JSON and packet output, including string-typed numbers and "N/A".

`FrameSamplingTests.swift` covers sampling plans (every N frames, every K seconds, the even spread under the cap, timestamp gaps, and start offsets), the exact `ffmpeg` arguments, version parsing, reading whole frames off a pipe, and how the tools are found. `VideoConfigTests.swift` covers the `video` section. `GOPAnomalyTests.swift` runs the encoding-structure check on synthetic packet sequences:
- a regular camera stream, with and without B-frames, and adaptive scene-cut keyframes, none of which may flag;
- an encoder restart mid-stream, a segment with a different keyframe spacing, a cut leaving a timestamp gap, two recordings joined without re-timing, a stretch without the rest's B-frames, and corrupt packets, each of which must be found at the right frames;
- the intra-only and too-short cases.

`CrossFramePRNUTests.swift` covers the segment search on hand-built correlation matrices and on residuals of simulated captures from two sensors. `TimelineAggregationTests.swift` covers folding frame findings into video findings, the merged timeline, and the timeline agreement boost with hand-worked scores. `TimelineCalibrationTests.swift` and `TimelineNarrativeTests.swift` cover the time-range parts of calibration and the narrative.

The end-to-end tests write their videos with the installed `ffmpeg` from synthetic frames (`VideoFixtures.swift`). `VideoSpliceEndToEndTests.swift` encodes a lossless clip whose last third comes from a second simulated sensor and checks that the full pipeline flags exactly that stretch on the timeline, in the narrative, and in the text and JSON output. `VideoEncodingEndToEndTests.swift` covers four cases:
- an MPEG-4 clip with a regular keyframe cadence, which must come out clean;
- the same clip with a keyframe forced in mid-GOP, which must be flagged at its time;
- garbage, truncated, audio-only, and missing files, each of which must fail with a clear error.

`VideoCLITests.swift` covers detection, the video options, and the video commands. `VideoIsolationTests.swift` checks that the image library doesn't depend on, import, or mention the video module, that a `video` config section changes nothing for images, and that without FFmpeg a video fails clearly while images still work. The FFmpeg-dependent tests skip themselves when FFmpeg isn't installed. CI installs it and sets `FORENSICLENS_REQUIRE_FFMPEG=1`, which turns a missing FFmpeg into a failure. A separate CI job builds the `ForensicLens` target alone, checks the video module wasn't compiled, and runs the whole suite with no FFmpeg available.

Audio analysis is tested the same way, from the pure checks up:
- **`WaveformDiscontinuityTests.swift`** checks that a hard cut between two synthetic recordings is found within a millisecond, with its level and spectral change. It also checks that these produce no break: a phase-continuous glide in pitch and loudness, a 20 ms crossfade, a sound with a 10 ms attack, and plain noise and tones. A single click must be only a weak signal.
- **`NoiseFloorConsistencyTests.swift`** covers floor levels with exact answers, and a synthetic recording with a noisier stretch between its sounds.
- **`CodecBandwidthTests.swift`** low-passes noise the way an encoder does, with an overlap-added brick-wall FFT filter. It checks that a stretch cut at 11 kHz inside a 16 kHz track is found, and so is a lossy stretch in a full-band recording. A natural roll-off must not count as an edge.
- **`CodecConsistencyTests.swift`** covers bitrate changes in constant- and variable-bitrate packet streams, and the earlier-encode check.
- **`AudioFindingsTests.swift`** covers the findings' wording and scores, and a hand-worked timeline agreement between two audio checks, with the narrative about "the recording".
- **`AudioContainerTests.swift`** and **`AudioConfigTests.swift`** cover format sniffing (M4A versus MP4 included), the `audio` section, `ffprobe` audio metadata, and decoding float PCM safely.

With FFmpeg installed, four more test files run:
- **`AudioVideoEndToEndTests.swift`** encodes a video whose soundtrack has another recording cut in at 1.4 s, with a keyframe forced at the same moment. The cut and the noisier stretch must be flagged on the video's timeline, next to and agreeing with the encoding-structure finding.
- **`AudioFileEndToEndTests.swift`** runs the same take as a WAV file. It also covers an MP3 track with a stretch encoded at 32 kbit/s and the whole file then re-encoded at 128 (when the FFmpeg build includes LAME), a 192 kbit/s AAC file made from a 16 kbit/s one, corrupt and missing files, and the audio commands, including an audio-only Matroska file falling back from video to audio analysis.

Report signing is tested without the network:
- **`FileDigestTests.swift`** checks SHA-256 against the FIPS 180-2 test vectors, that the same bytes always hash the same, from memory or from files of any size, and that one flipped bit changes the hash.
- **`SigningKeyTests.swift`** checks key round trips, the owner-only private key file, that an existing key is never overwritten, and a clear error for each malformed key file, including the public key used as a private one and the reverse.
- **`ReportSigningTests.swift`** signs a report and an HTML report and checks the record. It then checks that verification passes, and that each failure gets its own verdict: a modified report, a missing or modified second report, a wrong public key, an edited record, a forged signature, and the wrong input file.
- **`TrustedTimestampTests.swift`** checks the exact bytes of an RFC 3161 request, reading granted and rejected responses and a token's imprint and time, and how verification treats a token for this signature, for another signature, and a missing one.
- **`SigningCLITests.swift`** covers `generate-keypair`, `--sign-with` on image reports (text, JSON, and HTML) and, with FFmpeg, audio reports, `verify-report`'s exit codes, and every misuse error.

The WebAssembly build has its own smoke test, `node web/smoke-test.mjs`, run after `scripts/wasm/build.sh` (see [Web Demo](#web-demo)). It also checks that reports carry the calibrated confidence and the narrative, and that combining per-analyzer runs gives the same ones as a full run. It isn't part of `swift test` or CI, since it needs the Swift SDK for WebAssembly.

To generate the same coverage report as CI locally (Linux/macOS with the Swift toolchain's `llvm-cov`/`llvm-profdata`):

```sh
swift test --enable-code-coverage
llvm-profdata merge -sparse .build/debug/codecov/*.profraw -o .build/debug/codecov/default.profdata
llvm-cov export -format="lcov" \
  .build/debug/forensiclensPackageTests.xctest \
  -instr-profile .build/debug/codecov/default.profdata \
  > coverage.lcov
```

The REST API server has two test targets of its own, written with Swift Testing. `Tests/JobQueueTests` covers the job queue alone, with no HTTP and no analysis. It checks the state machine's allowed and refused transitions, jobs completing and failing through the queue, the worker limit, first-in-first-out order, refusal when the queue is full (and acceptance again once there's room), and expiry. `Tests/ForensicLensServerTests` drives the real server through Vapor's in-memory test client: the health check and API key; a synchronous image analysis whose response must equal the engine's own report byte for byte; the asynchronous flow end to end for an image, and for a real video when FFmpeg is installed (skipped otherwise, and required in CI like the CLI's video tests); jobs that fail, ids that don't exist, a report asked for too early, and a full queue; bad uploads of every kind; TTL expiry, persistence, and that no upload is left behind; the server's options; and that `openapi.yaml` lists exactly the routes the server has.

The review dashboard is tested at three levels:

- `Tests/BatchReviewTests` covers batch and review state, sorting, filtering, and CSV escaping, with no HTTP.
- `Tests/ForensicLensServerTests` covers it through the server: a mixed batch, a batch with one corrupt file, the limits, the API key, cross-site requests, hostile names and notes, TTL cleanup, and persistence.
- `scripts/dashboard/browser-test.py` opens the page in a real, headless Chrome and goes through a review, checking that hostile file names, notes and plugin output show up as text. It needs Python 3.8 or later and Chrome, and CI runs it on Linux:

```bash
swift build --product forensiclens-server
scripts/dashboard/browser-test.py
```

## License

MIT, see [LICENSE](LICENSE).

---

<p align="center"><em>-by Deipedra</em></p>
