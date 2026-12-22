import Foundation
import XCTest
import ImageDecoding
@testable import VideoForensics

/// Synthetic video files for the end-to-end video tests, encoded with the
/// installed `ffmpeg` from frames built in memory.
///
/// Those tests need FFmpeg, which image analysis (and the rest of the
/// suite) doesn't: without it they skip, unless
/// `FORENSICLENS_REQUIRE_FFMPEG=1` is set -- as CI does -- in which case a
/// missing FFmpeg fails them instead of quietly skipping.
enum VideoFixtures {
    static var ffmpegRequired: Bool {
        ProcessInfo.processInfo.environment["FORENSICLENS_REQUIRE_FFMPEG"] == "1"
    }

    /// The installed tools, or a skip (a failure when FFmpeg is required).
    static func tools() throws -> FFmpegTools {
        do {
            return try FFmpegTools.locate()
        } catch {
            if ffmpegRequired { throw error }
            throw XCTSkip("FFmpeg isn't installed, so the end-to-end video tests are skipped: \(error)")
        }
    }

    /// A fresh temporary directory; the caller removes it.
    static func temporaryDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("forensiclens-video-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Losslessly compressed video: FFV1 in Matroska keeps every pixel, so
    /// the sensor noise of each frame survives exactly. Intra-only.
    static let lossless = ["-c:v", "ffv1"]

    /// MPEG-4 Part 2 (FFmpeg's built-in encoder, present in every build) in
    /// MP4: a keyframe every 12 frames, no B-frames, and scene-change
    /// keyframes off, so the keyframe cadence is exactly what's asked for.
    static func mpeg4(extraArguments: [String] = []) -> [String] {
        ["-c:v", "mpeg4", "-g", "12", "-bf", "0", "-sc_threshold", "1000000000", "-q:v", "4", "-pix_fmt", "yuv420p"] + extraArguments
    }

    /// Encodes `frames` (all the same size; grayscale or RGB) at `fps` into
    /// `output`, with the codec arguments given.
    static func encode(_ frames: [PixelBuffer], fps: Int, to output: URL, codec: [String], tools: FFmpegTools) throws {
        guard let first = frames.first else { throw VideoForensicsError.unsupportedVideo("no frames to encode") }
        let raw = output.deletingPathExtension().appendingPathExtension("raw")
        var bytes = Data()
        bytes.reserveCapacity(frames.count * first.pixels.count)
        for frame in frames {
            precondition(frame.width == first.width && frame.height == first.height && frame.channels == first.channels, "fixture frames must match")
            bytes.append(contentsOf: frame.pixels)
        }
        try bytes.write(to: raw)
        defer { try? FileManager.default.removeItem(at: raw) }

        let pixelFormat = first.channels == 1 ? "gray" : "rgb24"
        let arguments = ["-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", pixelFormat, "-s", "\(first.width)x\(first.height)",
                         "-r", String(fps), "-i", raw.path] + codec + [output.path]
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: arguments)
        guard result.status == 0 else {
            throw VideoForensicsError.decodeFailed("encoding the fixture failed: \(result.stderr)")
        }
    }

    /// Encodes `frames` at `fps` with a mono audio track of `audio` samples
    /// at `sampleRate`, using the video and audio codec arguments given
    /// (e.g. `mpeg4(...)` and `["-c:a", "pcm_s16le"]` into Matroska).
    static func encode(_ frames: [PixelBuffer], fps: Int, audio: [Float], sampleRate: Int, to output: URL, videoCodec: [String], audioCodec: [String], tools: FFmpegTools) throws {
        guard let first = frames.first else { throw VideoForensicsError.unsupportedVideo("no frames to encode") }
        let rawVideo = output.deletingPathExtension().appendingPathExtension("video.raw")
        let rawAudio = output.deletingPathExtension().appendingPathExtension("audio.raw")
        var bytes = Data()
        for frame in frames { bytes.append(contentsOf: frame.pixels) }
        try bytes.write(to: rawVideo)
        try floatData(audio).write(to: rawAudio)
        defer {
            try? FileManager.default.removeItem(at: rawVideo)
            try? FileManager.default.removeItem(at: rawAudio)
        }
        let pixelFormat = first.channels == 1 ? "gray" : "rgb24"
        var arguments: [String] = ["-v", "error", "-nostdin", "-y"]
        arguments += ["-f", "rawvideo", "-pix_fmt", pixelFormat, "-s", "\(first.width)x\(first.height)", "-r", String(fps), "-i", rawVideo.path]
        arguments += ["-f", "f32le", "-ar", String(sampleRate), "-ac", "1", "-i", rawAudio.path]
        arguments += ["-map", "0:v", "-map", "1:a"]
        arguments += videoCodec
        arguments += audioCodec
        arguments.append(output.path)
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: arguments)
        guard result.status == 0 else { throw VideoForensicsError.decodeFailed("encoding the fixture failed: \(result.stderr)") }
    }

    /// Encodes mono `samples` at `sampleRate` into `output` with the codec
    /// arguments given (e.g. `["-c:a", "aac", "-b:a", "128k"]`).
    static func encodeAudio(_ samples: [Float], sampleRate: Int, to output: URL, codec: [String], tools: FFmpegTools) throws {
        let raw = output.deletingPathExtension().appendingPathExtension("raw")
        try floatData(samples).write(to: raw)
        defer { try? FileManager.default.removeItem(at: raw) }
        let arguments = ["-v", "error", "-nostdin", "-y", "-f", "f32le", "-ar", String(sampleRate), "-ac", "1", "-i", raw.path] + codec + [output.path]
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: arguments)
        guard result.status == 0 else { throw VideoForensicsError.decodeFailed("encoding the audio fixture failed: \(result.stderr)") }
    }

    /// The audio of `file`, decoded back to mono samples at `sampleRate`.
    static func decodeAudio(_ file: URL, sampleRate: Int, tools: FFmpegTools) throws -> [Float] {
        let result = try FFmpegTools.run(tools.ffmpeg, arguments: ["-v", "error", "-nostdin", "-i", file.path, "-vn", "-ac", "1", "-ar", String(sampleRate),
                                                                   "-f", "f32le", "pipe:1"])
        guard result.status == 0 else { throw VideoForensicsError.decodeFailed("decoding the audio fixture failed: \(result.stderr)") }
        return AudioExtractor.samples(fromFloat32LittleEndian: result.stdout)
    }

    /// Little-endian 32-bit float PCM.
    static func floatData(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 4)
        for sample in samples {
            withUnsafeBytes(of: sample.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// A slowly panning gradient with a little noise: content an encoder
    /// predicts well from frame to frame, so it never decides on its own to
    /// insert a keyframe.
    static func panningFrames(count: Int, width: Int = 128, height: Int = 96, seed: UInt64 = 11) throws -> [PixelBuffer] {
        var generator = Fixtures.SeededGenerator(seed: seed)
        return try (0..<count).map { index in
            var pixels = [UInt8](repeating: 0, count: width * height * 3)
            for y in 0..<height {
                for x in 0..<width {
                    let base = 60.0 + 100.0 * Double((x + index) % width) / Double(width) + 30.0 * Double(y) / Double(height)
                    let noise = Double((generator.next() >> 33) % 5) - 2
                    let value = UInt8(clamping: Int((base + noise).rounded()))
                    let offset = (y * width + x) * 3
                    pixels[offset] = value
                    pixels[offset + 1] = UInt8(clamping: Int(value) - 10)
                    pixels[offset + 2] = UInt8(clamping: Int(value) + 10)
                }
            }
            return try PixelBuffer(width: width, height: height, channels: 3, pixels: pixels)
        }
    }
}
