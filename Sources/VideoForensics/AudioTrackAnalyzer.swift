import Foundation
import ForensicLens
import AudioForensics

/// What the audio checks found in one audio track.
public struct AudioTrackAnalysis: Sendable, Equatable, Codable {
    public let metadata: AudioMetadata
    /// Seconds of audio decoded and analyzed.
    public let analyzedDuration: Double
    /// The sample rate the track was analyzed at.
    public let analysisSampleRate: Int
    /// Whether only the first `audio.maximumDuration` seconds were analyzed.
    public let truncated: Bool
    /// What `ffmpeg` reported while decoding, if anything.
    public let decoderMessages: String?
    /// One finding per audio check run: `audiosplice`, `audiocodec`, `audionoise`.
    public let findings: [AnalyzerFinding]
    /// The track's usual noise floor (dBFS), encoder cutoff (Hz; `nil` for
    /// full band or when not measured), and bitrate (bits per second), for
    /// reports.
    public let noiseFloor: Double?
    public let bandwidthCutoff: Double?
    public let measuredBitrate: Double?

    public init(metadata: AudioMetadata, analyzedDuration: Double, analysisSampleRate: Int, truncated: Bool, decoderMessages: String?,
                findings: [AnalyzerFinding], noiseFloor: Double?, bandwidthCutoff: Double?, measuredBitrate: Double?) {
        self.metadata = metadata
        self.analyzedDuration = analyzedDuration
        self.analysisSampleRate = analysisSampleRate
        self.truncated = truncated
        self.decoderMessages = decoderMessages
        self.findings = findings
        self.noiseFloor = noiseFloor
        self.bandwidthCutoff = bandwidthCutoff
        self.measuredBitrate = measuredBitrate
    }
}

/// Runs the audio checks on one track of a file: decodes it
/// (`AudioExtractor`), lists its packets when the codec is lossy, and hands
/// the samples and packets to the checks in `AudioForensics`, which know
/// nothing about files or FFmpeg.
public struct AudioTrackAnalyzer: Sendable {
    public let tools: FFmpegTools
    public let config: AudioConfig
    /// Checks to run after the built-in ones, on the same decoded track
    /// (plugin detectors, for one).
    public let extraChecks: [any AudioTrackCheck]

    public init(tools: FFmpegTools, config: AudioConfig, extraChecks: [any AudioTrackCheck] = []) {
        self.tools = tools
        self.config = config
        self.extraChecks = extraChecks
    }

    /// The audio checks the config turns on, filtered by `only` when given.
    public func enabledChecks(only: Set<String>? = nil) -> [String] {
        guard config.enabled else { return [] }
        var ids: [String] = []
        if config.waveformDiscontinuity { ids.append(AudioFindings.spliceID) }
        if config.codecAnalysis { ids.append(AudioFindings.codecID) }
        if config.noiseFloorConsistency { ids.append(AudioFindings.noiseID) }
        ids += extraChecks.map(\.identifier)
        return ids.filter { only?.contains($0) ?? true }
    }

    /// Decodes the track `metadata` describes and runs every enabled check.
    ///
    /// - Throws: A `VideoForensicsError` if the track can't be decoded.
    public func analyze(path: String, metadata: AudioMetadata, only: Set<String>? = nil) throws -> AudioTrackAnalysis {
        let checks = enabledChecks(only: only)
        let extraction = try AudioExtractor(tools: tools).extract(path: path, metadata: metadata, maximumDuration: config.maximumDuration)
        let signal = extraction.signal

        var findings: [AnalyzerFinding] = []
        var noiseFloor: Double?
        var cutoff: Double?
        var bitrate: Double?

        if checks.contains(AudioFindings.spliceID) {
            findings.append(AudioFindings.splice(WaveformDiscontinuityDetector.analyze(signal, threshold: config.discontinuityThreshold)))
        }
        if checks.contains(AudioFindings.codecID) {
            let bandwidth = CodecBandwidthAnalysis.analyze(signal, tolerance: config.bandwidthTolerance)
            cutoff = bandwidth.baselineCutoff
            var consistency: BitrateConsistencyResult?
            if !metadata.isLossless {
                // Packet sizes only add to the evidence; a container that
                // won't list them leaves the bandwidth check to stand alone.
                if let packets = try? VideoProbe(tools: tools).audioPackets(of: path, metadata: metadata) {
                    let result = BitrateConsistency.analyze(packets)
                    consistency = result
                    bitrate = result.notAssessedReason == nil ? result.baseline : nil
                }
            }
            let transcode = TranscodeCheck.check(baselineCutoff: bandwidth.baselineCutoff, codec: metadata.codec, bitrate: metadata.bitRate ?? 0,
                                                 channels: metadata.channels, sampleRate: metadata.sampleRate)
            findings.append(AudioFindings.codec(CodecAnalysis(codec: metadata.codec, lossless: metadata.isLossless, bandwidth: bandwidth,
                                                              bitrate: consistency, transcode: transcode)))
        }
        if checks.contains(AudioFindings.noiseID) {
            let result = NoiseFloorConsistency.analyze(signal, threshold: config.noiseFloorThreshold)
            noiseFloor = result.notAssessedReason == nil ? result.baseline : nil
            findings.append(AudioFindings.noise(result))
        }
        for check in extraChecks where checks.contains(check.identifier) {
            findings.append(check.analyze(signal, metadata: metadata))
        }

        return AudioTrackAnalysis(
            metadata: metadata,
            analyzedDuration: signal.duration,
            analysisSampleRate: signal.sampleRate,
            truncated: extraction.truncated,
            decoderMessages: extraction.decoderMessages.isEmpty ? nil : extraction.decoderMessages,
            findings: findings,
            noiseFloor: noiseFloor,
            bandwidthCutoff: cutoff,
            measuredBitrate: bitrate
        )
    }

    /// Findings saying each enabled check couldn't run on the track, for
    /// when decoding it failed: the rest of a video's analysis goes on, and
    /// the report says what was skipped and why.
    public func failedFindings(_ error: Error, only: Set<String>? = nil) -> [AnalyzerFinding] {
        enabledChecks(only: only).map { id in
            AnalyzerFinding(analyzerID: id, score: 0, summary: "Could not run \(id) on the audio track: \(error)", indicators: [])
        }
    }
}
