# Contributing to ForensicLens

Thanks for taking a look at this project. A few notes before you dive in.

## Getting set up

You'll need Swift 5.9 or newer. Then:

```sh
swift build
swift test
```

Both should work offline, on macOS or Linux, with no extra setup. Most tests build their own synthetic images in memory; the JPEG and PNG decoder tests read small fixture files checked in under `Tests/DecoderFixtures`, so there's still nothing to download or configure.

## Project layout

- `Sources/CStbImage` and `Sources/CImageCodecs`: the only C code in the project (BMP/PPM decoding, and loading libheif/libwebp at run time). Nothing outside `ImageDecoding` should ever import them directly.
- `Sources/ImageDecoding`: every image decoder, and the boundary between C and Swift. Exposes `PixelBuffer` and `ImageData`. The JPEG (`JPEG/`) and PNG (`PNG/`, inflate included) decoders are pure Swift.
- `Sources/ForensicLens`: the actual forensics library. The `Analyzer` protocol, the three analyzers, scoring, and config.
- `Sources/BatchProcessing`: directory scanning, per-file fault isolation, and the bounded concurrent runner shared by `batch` and `forensiclens-eval`.
- `Sources/forensiclens-cli`: the command-line tool.
- `Sources/ForensicLensServer`: the REST API and the review dashboard. The dashboard's page is plain HTML, CSS and JavaScript in `Dashboard/Assets`, embedded in the executable with no frontend build step. A new file there also goes into the list in `DashboardAssets.swift`. Insert text only through `dom.js`, never as HTML.
- `Sources/BatchReview`: the dashboard's batches and review decisions, sorting, filtering and exports, with no HTTP.
- `Sources/JobQueue`: the server's job queue.
- `Sources/forensiclens-eval`: measures precision/recall/F1 against a labeled dataset you supply locally (see "Evaluation" in the README).
- `Sources/forensiclens-benchmark`: backs `scripts/benchmark/run.sh`.

## Adding a new analyzer

Conform to the `Analyzer` protocol in `Sources/ForensicLens/Analyzer.swift`, add it to `ForensicLensEngine`'s analyzer list, and give it a section in `ForensicLensConfig` if it needs tunable thresholds. Add a matching `<Name>AnalyzerTests.swift` file using the shared fixtures in `Tests/ForensicLensTests/Fixtures.swift` rather than real image files. Apart from the decoder fixtures, the suite is meant to run without touching disk or the network.

## Changing the JPEG or PNG decoder

The decoders are checked pixel for pixel against reference decoders, through fixtures in `Tests/DecoderFixtures` written by the Python scripts in `scripts/decoder-fixtures`:

- `make_jpeg_fixtures.py` writes the JPEGs and the pixels libjpeg-turbo decodes them to (it needs Pillow built with libjpeg-turbo). `JPEGReferenceTests` allows a difference of 1 per channel.
- `make_png_fixtures.py` writes the PNGs byte by byte, with their exact pixels. `PNGReferenceTests` requires an exact match, and `check_png_fixtures.py` (run in CI) checks the references against libpng.
- `make_scene_fixtures.py` writes the clean, cloned and spliced photos `ImageEndToEndTests` runs the whole pipeline on.

The scripts are deterministic, so running one again rewrites the same files. When you add a case, add it to the script and regenerate, rather than adding a file by hand, and add its name to the test's list of required fixtures. A decoder change should keep `JPEGMalformedInputTests` and `PNGMalformedInputTests` passing: damaged input must fail with an error, never crash, hang or allocate more than its header justifies (see `DecodingLimits`). For speed, `forensiclens-benchmark decode <file>` times a single decode, and `scripts/benchmark/decode.sh` measures 12 and 24 MP images.

## Code style

- No force-unwraps or `try!` in library code (`Sources/ForensicLens`, `Sources/ImageDecoding`). Use typed errors instead.
- Doc comments on public APIs should explain *why*, not just *what*, especially for trade-offs like block size vs. accuracy in clone detection.
- No Apple-only frameworks. Foundation and the standard library only, so everything keeps building on Linux.

## Pull requests

Keep them focused: one analyzer, one bug fix, one doc pass. Make sure `swift test` passes before opening one.
