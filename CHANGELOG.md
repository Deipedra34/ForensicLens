# Changelog

Notable changes, newest first. Each release's tag message has the same summary.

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
