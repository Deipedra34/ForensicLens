# Changelog

Notable changes, newest first. Each release's tag message has the same summary.

## 3.7.0

JPEG and PNG pixel decoding.

> **Behavior change: JPEG scores change, and `--fail-threshold` checks can start failing.** Before 3.7 a JPEG got only metadata analysis (EXIF and the thumbnail check), and every pixel detector skipped it. Now every detector runs on its pixels, so a JPEG's score can go up or down, and a GitHub Action, pre-commit hook or script that passed under 3.6 can fail under 3.7 (or the other way round). PNG files, which 3.6 reported as skipped, are now analyzed and can fail a check too. Re-run your images and look at the scores before upgrading a pinned check. To keep the 3.6 behavior for JPEG, set `decoding.jpegPixels: false` in `forensiclens.yaml`. Results from 3.6 and 3.7 aren't comparable.

- **JPEG decoding in pure Swift**, with no new dependency: baseline, extended sequential and progressive Huffman-coded files, in one scan or several; grayscale, YCbCr and Adobe RGB; 4:4:4, 4:2:2, 4:2:0, 4:4:0, 4:1:1 and other sampling; restart markers. The IDCT, chroma upsampling and color conversion follow libjpeg-turbo's defaults, and reference tests require every pixel within 1 of libjpeg-turbo's output. Decoded pixels may still differ slightly from other decoders.
- **CMYK/YCCK, 12-bit, lossless, hierarchical and arithmetic-coded JPEGs** aren't decoded. They still get metadata analysis, and every report says why the pixel checks didn't run ("Unsupported image format variant: JPEG with ..."): a stderr warning in the CLI, a note in batch and `forensiclens-eval` output, a notice in the HTML report, `pixelDecodingFailure` in the web demo.
- **PNG decoding in pure Swift**, inflate included: every color type, bit depths 1 to 16, all five filters, Adam7 interlacing, with CRC-32 and Adler-32 checked. 16-bit samples are reduced to 8 bits and alpha is dropped. EXIF is read from the `eXIf` chunk. Reference tests require an exact match, and CI checks the references against libpng.
- **Every image detector runs on JPEG and PNG.** The JPEG-specific checks (ELA, double compression, JPEG ghosts) treat PNG like BMP: they run, since a PNG is often a decoded JPEG that keeps its compression history, and JPEG ghost detection reports "not applicable" when there's none. JPEG compression weakens sensor-noise (PRNU) and demosaicing (CFA) traces, so those checks report "not assessed" more often on JPEGs; on a JPEG that result now names the quality the file was saved at, estimated from its quantization table.
- **Accepted everywhere images are:** the CLI (`batch` picks up `.jpg`, `.jpeg` and `.png` by default), the GitHub Action, the pre-commit hook, the REST API, the review dashboard, the HTML report, `forensiclens-eval` (CASIA's JPEGs no longer need converting), PRNU reference folders and the web demo. The "convert JPEGs first" messages are gone.
- **Orientation:** pixels stay as stored. The EXIF orientation is read and used only to draw the HTML report's and the web demo's overlays over the image as browsers show it.
- **The HTML report** gives the file's format, size and estimated JPEG quality under the header.
- **New `forensiclens-cli info <image>`** describes a file without analyzing it: format, size, whether its pixels decode and why not, EXIF orientation, and for a JPEG its coding (baseline or progressive), chroma subsampling and estimated quality. `--json` too. `formats` points to it.
- **Scores from metadata alone are marked** wherever they appear: `batch` counts them in its summary line and JSON (`metadataOnlyCount`, `metadataOnlyReason`) and tags them on `reports/index.html`; `forensiclens-eval` counts them (`counts.metadataOnly`), and `--exclude-metadata-only` leaves them out of the metrics.
- **For library users:** `JPEGQuality.estimate(in:)` and `ImageData.jpegQualityEstimate`, `JPEGDecoder.structure(_:)`, `ImageData.exifOrientation`, and `ImageData.pixelDecodingFailure`. `ImageData.load(_:options:)` takes `LoadOptions(decodeJPEGPixels:)`.
- **Safety:** sizes are checked against `DecodingLimits` before anything is allocated (2^27 pixels, 100 progressive scans, 512 MiB of inflated PNG data), and a header whose image its data couldn't possibly code is refused up front. Truncated, corrupt and hostile files end in an error, never a crash or a hang; tests cut every fixture at every offset, flip every byte, damage compressed data at random, and try decompression bombs.
- **Thresholds were developed on synthetic images.** No detection accuracy has been measured on real JPEG datasets for this release, so none is claimed; `forensiclens-eval` is there to measure it on yours.
- The C JPEG stub is removed. Decode time and peak memory for 12 and 24 MP images are measured by a new `decode-benchmark` workflow and listed in the README.
- CI runs every CLI and evaluation example in the README as written.

## 3.6.0

Review dashboard.

- `forensiclens-server` serves a dashboard at `/dashboard` for reviewing many files at once. Upload images, videos and recordings by file picker or drag and drop; each goes through the existing job queue, and one that fails doesn't affect the others.
- An overview table with each file's type, status, calibrated score and the detectors that fired, sortable by name, status and score, and filterable by type, score range and detector.
- A page for each file with the narrative report, every detector's result (including "not applicable"), region overlays with a toggle for each detector, and a timeline for video and audio.
- Side-by-side comparison of two or more files, with synchronized zoom and pan for images.
- Reviewer decisions (unreviewed, cleared, needs attention) with notes, stored apart from the analysis. They never change a result or a score.
- JSON and CSV export with decisions and notes. CSV cells a spreadsheet could run as formulas are escaped.
- New endpoints under `/batches`, described in `openapi.yaml`. They need the API key when one is set, refuse cross-site requests, and expire with `--report-ttl` unless `--persist-dir` keeps them. The existing endpoints are unchanged.
- New server options: `--max-batch-files` (50 by default) and `--plugins`, which loads plugin detectors in the server. It's off by default.
- The page is plain HTML, CSS and JavaScript, compiled into the executable, under a restrictive Content-Security-Policy and with no third-party requests.
- Batch and review state is its own `BatchReview` module, tested without HTTP.

## 3.5.0

Plugin API.

- Third-party detectors load from a plugins directory without rebuilding ForensicLens. A plugin is a shared library with a JSON manifest. Its detectors implement the versioned `ForensicDetector` protocol from the new `ForensicLensPluginAPI` library product. They get decoded pixels or audio plus metadata, and return findings shaped like the built-in ones: regions, time ranges, "not applicable" and "not assessed".
- Plugin findings join the same report, calibrated confidence, narrative, HTML overlays and video/audio timeline. The manifest supplies their wording and calibration: evidence family, reliability, score ceiling.
- Plugins declare what they examine:
  - still images, run on the whole image;
  - sampled video frames;
  - audio tracks, after the built-in audio checks.
- Each manifest is validated before any code is loaded: fields, identifiers, a supported plugin API version, and a library inside the plugin's folder. The library's own API version and detectors are checked against it. Anything wrong skips that plugin with a log line saying why. Nothing a plugin does can stop the analysis.
- By default each plugin call runs in a `forensiclens-plugin-host` helper process:
  - a per-plugin timeout (`plugins.timeout`, 30 s) kills a hung call;
  - a crash only takes down the helper;
  - either way the plugin is skipped for the rest of the run.

  `plugins.isolation: in-process` trades both protections for speed.
- New CLI features:
  - `forensiclens-cli detectors` lists built-in and plugin detectors with their source, inputs and status;
  - a plugin detector's identifier works as a command;
  - `--disable <ids>` turns off built-in or plugin detectors for one run;
  - `--plugins <dir>` and `--no-plugins` choose the plugins for one run;
  - a new `plugins:` config section.
- An example plugin in `Examples/FlatRegionsPlugin` flags untextured image blocks and clipped audio. A guide, `docs/writing-a-plugin.md`, covers writing a plugin.
- Plugins aren't sandboxed: they run with ForensicLens's privileges, so install only plugins you trust. Plugin loading is its own `ForensicLensPlugins` module; the `ForensicLens` library never depends on it, and without a plugins directory every pipeline runs exactly as before. Plugins are supported on macOS and Linux.

## 3.4.0

REST API server and Docker image.

- `forensiclens-server` serves the analysis pipeline over HTTP: `POST /analyze` analyzes an image while the request waits; `POST /analyze/async`, `GET /jobs/{id}`, and `GET /jobs/{id}/report` run video, audio (and images, if wanted) through a job queue. Reports are exactly the CLI's `--json` output. Every error has a JSON body with a stable code.
- A bounded job queue with a configurable number of workers and waiting jobs; a full queue answers 503 with `Retry-After`. Its state machine is its own dependency-free `JobQueue` module.
- Listens on 127.0.0.1 by default, with an optional API key in `X-API-Key`. Not a hardened internet-facing service: no TLS or rate limiting, a single node, in memory. See README.md, "REST API & Docker".
- No retention by default: uploads are deleted once analyzed, and finished jobs expire after `--report-ttl`. `--persist-dir` keeps uploads and reports when asked.
- A Dockerfile bundling the server with FFmpeg, libheif, and libwebp, an example `docker-compose.yml`, and a smoke test that CI runs against the image.
- `openapi.yaml` describes every endpoint, and a test keeps it in step with the server's routes.
- Built on Vapor, on macOS and Linux only. The library, the CLI, and the WebAssembly build don't depend on it, and on Windows the server isn't part of the package.

## 3.3.0

Chain of custody and report signing.

- `--sign-with <keyfile>` (with `--output <file>`) signs any image, video, or audio report. It writes a readable chain-of-custody record (`<report>.custody.json`) and a detached Ed25519 signature over it (`<report>.custody.sig`). The record holds the SHA-256 of the analyzed file and of every report, the ForensicLens version, the UTC time, the detectors that ran, and the full configuration. The report itself is untouched.
- `generate-keypair` creates a signing keypair, with the private key readable by its owner only and never overwritten.
- `verify-report` checks a report, its record, and its signature against a public key (and optionally the analyzed file). Each kind of failure gets its own verdict: wrong key, altered record, invalid signature, modified report, missing report, input mismatch. It exits with 3 when verification fails and 1 when it can't run.
- Opt-in RFC 3161 trusted timestamps with `--timestamp-url`: only a hash is sent, and the token is stored next to the signature and checked against it. Checking the authority's own signature on the token is left to OpenSSL for now, and documented as such.
- `--output <file>` for single-file reports.
- `forensiclens-cli formats` also lists the video and audio formats, and whether ffmpeg and ffprobe were found.
- Hashing and signing use swift-crypto, in a new `ReportSigning` module; the image library still has no dependencies.

## 3.2.0

Audio forensics.

- Audio files (WAV, AIFF, MP3, AAC, M4A, FLAC, Ogg/Opus) are recognized automatically, and a video's audio track is analyzed along with its frames. Audio-only Matroska, WebM, and MP4 files fall back from video to audio analysis.
- New `audiosplice` check: instantaneous breaks in the waveform where two recordings were cut together, weighted by the level and spectral change around them.
- New `audiocodec` check: stretches encoded at another bandwidth or bitrate, and whole tracks encoded from a lower-quality file (the audio counterpart of JPEG ghosts and double compression).
- New `audionoise` check: whether the background noise stays the same throughout.
- Audio findings join the same timeline, calibrated confidence, and narrative ("the recording" for audio files). An audio track that can't be decoded is skipped with a reason instead of failing the video.
- Audio is decoded through the same `ffmpeg` path as video. A new `audio:` config section, `--max-audio-duration`, and the `AudioForensics` library product.

## 3.1.0

Video forensics.

- Video files (MP4, MOV, MKV, WebM, AVI, MPEG-TS, MPEG-PS, FLV) are recognized automatically by the CLI, from their leading bytes or, for a damaged header, their extension.
- Sampled frames (by default one every 2 seconds, at most 12) run through the existing image analyzers, unchanged. Their findings are folded into one video-level finding per check, with the stretches of video each flagged.
- New `gop` check: keyframe placement, timestamp gaps and jumps, and prediction-structure changes in the encoding structure, read from the packet list without decoding a frame.
- New `prnutemporal` check: whether the camera sensor's noise stays consistent across the sampled frames, which a segment from another camera breaks.
- A timeline-based report. Calibrated confidence boosts independent checks that flag the same stretch, and the narrative says when in the video things were found.
- Decoding uses the `ffmpeg` and `ffprobe` executables as separate processes: no build dependency, and image analysis never needs them. A new `video:` config section and `--sample-every`, `--sample-every-frames`, `--max-frames`, `--max-frame-size`, and `--ffmpeg` options.
