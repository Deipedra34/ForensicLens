import Foundation
import ForensicLens

/// Settings for video analysis: the `video:` section of `forensiclens.yaml`.
///
/// `ConfigLoader` keeps that section's raw values without interpreting them
/// (`ForensicLensConfig.moduleSettings`), so image analysis never depends on
/// this module; they're parsed and validated here instead.
///
/// The defaults are deliberately conservative: one frame every 2 seconds,
/// at most 12 frames, at full resolution. Each sampled frame costs about as
/// much as analyzing one photo of the same size, so a denser rate on a long
/// or high-resolution video multiplies the run time quickly; see README.md,
/// "Video Forensics".
public struct VideoConfig: Sendable, Equatable {
    /// Whether video files are analyzed at all. When off, the CLI refuses
    /// video input with a message instead of trying to read it as an image.
    public var enabled: Bool
    /// Sample one frame every this many seconds (used unless
    /// `sampleEveryFrames` is set).
    public var sampleEverySeconds: Double
    /// Sample every Nth frame instead; 0 means use `sampleEverySeconds`.
    public var sampleEveryFrames: Int
    /// The most frames analyzed, spread evenly over the whole video when
    /// the sampling rate would pick more. 1 to `maximumFramesLimit`.
    public var maximumFrames: Int
    /// Scale frames down so their larger side is at most this many pixels
    /// before analysis; 0 keeps the original size. Faster, but rescaling
    /// smooths away the sensor noise and demosaicing pattern the PRNU and
    /// CFA checks measure, so leave it at 0 unless speed matters more.
    public var maximumFrameDimension: Int
    /// The image checks run on each sampled frame. Metadata and thumbnail
    /// checks never apply to decoded frames; ELA, JPEG ghosts, and double
    /// compression only apply when frames are JPEG-coded (Motion JPEG) and
    /// report "not applicable" otherwise.
    public var frameAnalyzers: [String]
    /// Whether to check the encoding structure (keyframe placement,
    /// timestamps, frame ordering) for signs of an edit.
    public var gopAnalysis: Bool
    /// Whether to check that the sensor noise stays consistent across the
    /// sampled frames, which a segment spliced in from another camera breaks.
    public var crossFramePRNU: Bool
    /// The `ffmpeg` executable, or the directory holding `ffmpeg` and
    /// `ffprobe`; `nil` searches `FORENSICLENS_FFMPEG_PATH`, `PATH`, and the
    /// usual install locations (see `FFmpegTools`).
    public var ffmpegPath: String?

    public init(enabled: Bool = true, sampleEverySeconds: Double = 2, sampleEveryFrames: Int = 0, maximumFrames: Int = 12, maximumFrameDimension: Int = 0,
                frameAnalyzers: [String] = VideoConfig.defaultFrameAnalyzers, gopAnalysis: Bool = true, crossFramePRNU: Bool = true, ffmpegPath: String? = nil) {
        self.enabled = enabled
        self.sampleEverySeconds = sampleEverySeconds
        self.sampleEveryFrames = sampleEveryFrames
        self.maximumFrames = maximumFrames
        self.maximumFrameDimension = maximumFrameDimension
        self.frameAnalyzers = frameAnalyzers
        self.gopAnalysis = gopAnalysis
        self.crossFramePRNU = crossFramePRNU
        self.ffmpegPath = ffmpegPath
    }

    public static let `default` = VideoConfig()

    /// Every image check that examines pixels, in the engine's run order.
    public static let defaultFrameAnalyzers = ["ela", "clone", "doublecompression", "prnu", "cfa", "jpegghost", "aigenerated", "noiselevel"]

    /// Image checks that read only the file's own bytes (EXIF and its
    /// embedded thumbnail), which a decoded frame doesn't have.
    public static let fileLevelAnalyzers: Set<String> = ["metadata", "thumbnail"]

    /// The largest `maximumFrames` accepted: frame selection is passed to
    /// `ffmpeg` as one filter expression, which has to stay a reasonable size.
    public static let maximumFramesLimit = 1000

    /// The settings in `config`'s `video:` section, on top of the defaults.
    public static func from(_ config: ForensicLensConfig) throws -> VideoConfig {
        try parse(config.moduleSettings["video"] ?? [:])
    }

    /// Parses raw `key: value` settings, on top of the defaults.
    ///
    /// - Throws: `VideoForensicsError.invalidConfig` for an unknown key or a
    ///   value that doesn't parse or is out of range.
    public static func parse(_ settings: [String: String]) throws -> VideoConfig {
        var config = VideoConfig()
        for (key, rawValue) in settings.sorted(by: { $0.key < $1.key }) {
            let value = rawValue.trimmingCharacters(in: .whitespaces)
            switch key {
            case "enabled": config.enabled = try bool(key, value)
            case "sampleEverySeconds": config.sampleEverySeconds = try double(key, value)
            case "sampleEveryFrames": config.sampleEveryFrames = try int(key, value)
            case "maximumFrames": config.maximumFrames = try int(key, value)
            case "maximumFrameDimension": config.maximumFrameDimension = try int(key, value)
            case "frameAnalyzers": config.frameAnalyzers = try list(key, value)
            case "gopAnalysis": config.gopAnalysis = try bool(key, value)
            case "crossFramePRNU": config.crossFramePRNU = try bool(key, value)
            case "ffmpegPath": config.ffmpegPath = unquoted(value).isEmpty ? nil : unquoted(value)
            default:
                throw VideoForensicsError.invalidConfig("unknown key \"\(key)\" under \"video\"")
            }
        }
        try config.validate()
        return config
    }

    /// Checks every value is in range.
    public func validate() throws {
        guard sampleEverySeconds.isFinite, sampleEverySeconds > 0 else {
            throw VideoForensicsError.invalidConfig("video.sampleEverySeconds must be greater than 0, got \(sampleEverySeconds)")
        }
        guard sampleEveryFrames >= 0 else {
            throw VideoForensicsError.invalidConfig("video.sampleEveryFrames must be 0 (use sampleEverySeconds) or a positive frame count, got \(sampleEveryFrames)")
        }
        guard (1...Self.maximumFramesLimit).contains(maximumFrames) else {
            throw VideoForensicsError.invalidConfig("video.maximumFrames must be between 1 and \(Self.maximumFramesLimit), got \(maximumFrames)")
        }
        guard maximumFrameDimension == 0 || maximumFrameDimension >= 64 else {
            throw VideoForensicsError.invalidConfig("video.maximumFrameDimension must be 0 (original size) or at least 64, got \(maximumFrameDimension)")
        }
        for id in frameAnalyzers where !Self.defaultFrameAnalyzers.contains(id) {
            if Self.fileLevelAnalyzers.contains(id) {
                throw VideoForensicsError.invalidConfig("video.frameAnalyzers: \"\(id)\" reads a file's own metadata, which decoded video frames don't have")
            }
            throw VideoForensicsError.invalidConfig("video.frameAnalyzers: unknown check \"\(id)\"; choose from \(Self.defaultFrameAnalyzers.joined(separator: ", "))")
        }
    }

    // MARK: - Value parsing

    private static func bool(_ key: String, _ value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "yes": return true
        case "false", "no": return false
        default: throw VideoForensicsError.invalidConfig("video.\(key) must be true or false, got \"\(value)\"")
        }
    }

    private static func int(_ key: String, _ value: String) throws -> Int {
        guard let parsed = Int(value) else {
            throw VideoForensicsError.invalidConfig("video.\(key) must be a whole number, got \"\(value)\"")
        }
        return parsed
    }

    private static func double(_ key: String, _ value: String) throws -> Double {
        guard let parsed = Double(value), parsed.isFinite else {
            throw VideoForensicsError.invalidConfig("video.\(key) must be a number, got \"\(value)\"")
        }
        return parsed
    }

    /// An inline `[a, b, c]` list, or a single bare entry.
    private static func list(_ key: String, _ value: String) throws -> [String] {
        var inner = value
        if inner.hasPrefix("[") {
            guard inner.hasSuffix("]") else {
                throw VideoForensicsError.invalidConfig("video.\(key) must be a list like [clone, prnu], got \"\(value)\"")
            }
            inner = String(inner.dropFirst().dropLast())
        }
        return inner.split(separator: ",").map { unquoted(String($0).trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    private static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
