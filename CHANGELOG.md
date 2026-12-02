# Changelog

Notable changes, newest first. Each release's tag message has the same summary.

## 3.1.0

Video forensics.

- Video files (MP4, MOV, MKV, WebM, AVI, MPEG-TS, MPEG-PS, FLV) are recognized automatically by the CLI, from their leading bytes or, for a damaged header, their extension.
- Sampled frames (by default one every 2 seconds, at most 12) run through the existing image analyzers, unchanged. Their findings are folded into one video-level finding per check, with the stretches of video each flagged.
- New `gop` check: keyframe placement, timestamp gaps and jumps, and prediction-structure changes in the encoding structure, read from the packet list without decoding a frame.
- New `prnutemporal` check: whether the camera sensor's noise stays consistent across the sampled frames, which a segment from another camera breaks.
- A timeline-based report. Calibrated confidence boosts independent checks that flag the same stretch, and the narrative says when in the video things were found.
- Decoding uses the `ffmpeg` and `ffprobe` executables as separate processes: no build dependency, and image analysis never needs them. A new `video:` config section and `--sample-every`, `--sample-every-frames`, `--max-frames`, `--max-frame-size`, and `--ffmpeg` options.
