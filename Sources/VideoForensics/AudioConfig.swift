import Foundation
import ForensicLens
import AudioForensics

/// Settings for audio analysis: the `audio:` section of `forensiclens.yaml`.
///
/// They apply to standalone audio files and to the audio track of a video.
/// Like `video:`, the section is kept raw by `ConfigLoader` and parsed
/// here, so image analysis never depends on it.
public struct AudioConfig: Sendable, Equatable {
    /// Whether audio is analyzed at all: standalone audio files are refused
    /// with a message when off, and videos are analyzed without their audio.
    public var enabled: Bool
    /// The waveform continuity check (`audiosplice`).
    public var waveformDiscontinuity: Bool
    /// How many times larger than its surroundings a jump in the waveform
    /// must be. Lower is more sensitive (and flags more clicks). At least 4.
    public var discontinuityThreshold: Double
    /// The background-noise check (`audionoise`).
    public var noiseFloorConsistency: Bool
    /// How many dB a stretch's background must differ from the usual one.
    /// Lower is more sensitive. At least 1.
    public var noiseFloorThreshold: Double
    /// The codec check (`audiocodec`): bandwidth, bitrate, earlier encodes.
    public var codecAnalysis: Bool
    /// How many Hz a stretch's bandwidth must differ from the usual one.
    /// Lower is more sensitive. At least 250.
    public var bandwidthTolerance: Double
    /// Only the first this-many seconds of a track are decoded and analyzed
    /// (0 for the whole track). Bounds memory: a decoded second takes about
    /// 190 kB at 48 kHz.
    public var maximumDuration: Double

    public init(enabled: Bool = true, waveformDiscontinuity: Bool = true, discontinuityThreshold: Double = WaveformDiscontinuityDetector.defaultThreshold,
                noiseFloorConsistency: Bool = true, noiseFloorThreshold: Double = NoiseFloorConsistency.defaultThreshold,
                codecAnalysis: Bool = true, bandwidthTolerance: Double = CodecBandwidthAnalysis.defaultTolerance, maximumDuration: Double = 600) {
        self.enabled = enabled
        self.waveformDiscontinuity = waveformDiscontinuity
        self.discontinuityThreshold = discontinuityThreshold
        self.noiseFloorConsistency = noiseFloorConsistency
        self.noiseFloorThreshold = noiseFloorThreshold
        self.codecAnalysis = codecAnalysis
        self.bandwidthTolerance = bandwidthTolerance
        self.maximumDuration = maximumDuration
    }

    public static let `default` = AudioConfig()

    /// Whether any audio check is on.
    public var anyCheckEnabled: Bool {
        enabled && (waveformDiscontinuity || noiseFloorConsistency || codecAnalysis)
    }

    /// The settings in `config`'s `audio:` section, on top of the defaults.
    public static func from(_ config: ForensicLensConfig) throws -> AudioConfig {
        try parse(config.moduleSettings["audio"] ?? [:])
    }

    /// Parses raw `key: value` settings, on top of the defaults.
    ///
    /// - Throws: `VideoForensicsError.invalidConfig` for an unknown key or a
    ///   value that doesn't parse or is out of range.
    public static func parse(_ settings: [String: String]) throws -> AudioConfig {
        var config = AudioConfig()
        for (key, rawValue) in settings.sorted(by: { $0.key < $1.key }) {
            let value = rawValue.trimmingCharacters(in: .whitespaces)
            switch key {
            case "enabled": config.enabled = try ModuleSettingParser.bool("audio", key, value)
            case "waveformDiscontinuity": config.waveformDiscontinuity = try ModuleSettingParser.bool("audio", key, value)
            case "discontinuityThreshold": config.discontinuityThreshold = try ModuleSettingParser.double("audio", key, value)
            case "noiseFloorConsistency": config.noiseFloorConsistency = try ModuleSettingParser.bool("audio", key, value)
            case "noiseFloorThreshold": config.noiseFloorThreshold = try ModuleSettingParser.double("audio", key, value)
            case "codecAnalysis": config.codecAnalysis = try ModuleSettingParser.bool("audio", key, value)
            case "bandwidthTolerance": config.bandwidthTolerance = try ModuleSettingParser.double("audio", key, value)
            case "maximumDuration": config.maximumDuration = try ModuleSettingParser.double("audio", key, value)
            default:
                throw VideoForensicsError.invalidConfig("unknown key \"\(key)\" under \"audio\"")
            }
        }
        try config.validate()
        return config
    }

    /// Checks every value is in range.
    public func validate() throws {
        guard discontinuityThreshold >= 4 else {
            throw VideoForensicsError.invalidConfig("audio.discontinuityThreshold must be at least 4, got \(discontinuityThreshold)")
        }
        guard noiseFloorThreshold >= 1 else {
            throw VideoForensicsError.invalidConfig("audio.noiseFloorThreshold must be at least 1 dB, got \(noiseFloorThreshold)")
        }
        guard bandwidthTolerance >= 250 else {
            throw VideoForensicsError.invalidConfig("audio.bandwidthTolerance must be at least 250 Hz, got \(bandwidthTolerance)")
        }
        guard maximumDuration == 0 || maximumDuration >= 1 else {
            throw VideoForensicsError.invalidConfig("audio.maximumDuration must be 0 (the whole track) or at least 1 second, got \(maximumDuration)")
        }
    }
}
