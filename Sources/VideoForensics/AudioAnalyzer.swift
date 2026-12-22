import Foundation
import ForensicLens
import AudioForensics

/// The result of analyzing a standalone audio file (or a video container
/// with no video stream).
public struct AudioReport: Sendable, Equatable, Codable {
    /// The file analyzed, as given.
    public let file: String
    /// The format recognized from the file's leading bytes, if any.
    public let container: AudioContainer?
    public let audio: AudioTrackAnalysis
    /// The first line of `ffmpeg -version`, for reproducing the decode.
    public let decoder: String?
    /// Where in the recording the checks found something.
    public let timeline: VideoTimeline
    /// The findings, suspicion score, calibrated confidence, and narrative.
    public let report: ForensicReport

    public init(file: String, container: AudioContainer?, audio: AudioTrackAnalysis, decoder: String?, timeline: VideoTimeline, report: ForensicReport) {
        self.file = file
        self.container = container
        self.audio = audio
        self.decoder = decoder
        self.timeline = timeline
        self.report = report
    }
}

/// Analyzes an audio file: probes it, decodes its first audio stream, runs
/// the audio checks (`AudioTrackAnalyzer`), and explains the result --
/// calibrated confidence, narrative about "the recording", and a timeline --
/// the same way a photo's or a video's is explained.
public struct AudioAnalyzer: Sendable {
    public let config: ForensicLensConfig
    public let audioConfig: AudioConfig
    public let tools: FFmpegTools
    /// Checks run on the decoded track after the built-in audio checks.
    public let extraChecks: [any AudioTrackCheck]
    /// Calibration profiles and wording for every check that can run.
    public let catalog: DetectorCatalog

    public init(config: ForensicLensConfig, audioConfig: AudioConfig, tools: FFmpegTools,
                extraChecks: [any AudioTrackCheck] = [], catalog: DetectorCatalog = AudioDetectors.catalog) {
        self.config = config
        self.audioConfig = audioConfig
        self.tools = tools
        self.extraChecks = extraChecks
        self.catalog = catalog
    }

    /// An analyzer configured from `config`'s `audio:` section, with the
    /// FFmpeg tools located through the `video:` section's `ffmpegPath` --
    /// audio and video share one FFmpeg.
    ///
    /// - Throws: `VideoForensicsError.invalidConfig` for a bad section or
    ///   when audio analysis is turned off, and `.ffmpegUnavailable` when the
    ///   tools can't be found.
    public static func make(config: ForensicLensConfig, environment: [String: String] = ProcessInfo.processInfo.environment,
                            extraChecks: [any AudioTrackCheck] = [], catalog: DetectorCatalog = AudioDetectors.catalog) throws -> AudioAnalyzer {
        let audioConfig = try AudioConfig.from(config)
        let videoConfig = try VideoConfig.from(config)
        guard audioConfig.enabled else {
            throw VideoForensicsError.invalidConfig("audio analysis is turned off (audio.enabled: false)")
        }
        let tools = try FFmpegTools.locate(configuredPath: videoConfig.ffmpegPath, environment: environment)
        return AudioAnalyzer(config: config, audioConfig: audioConfig, tools: tools, extraChecks: extraChecks, catalog: catalog)
    }

    /// Analyzes the audio file at `path`.
    ///
    /// - Parameter only: If given, run only these audio checks.
    /// - Throws: A `VideoForensicsError` saying what went wrong with the
    ///   file: unreadable, no audio stream, or undecodable.
    public func analyze(path: String, only: Set<String>? = nil) throws -> AudioReport {
        guard FileManager.default.fileExists(atPath: path) else {
            throw VideoForensicsError.probeFailed("\(path): no such file")
        }
        guard let metadata = try VideoProbe(tools: tools).audioMetadata(of: path) else {
            throw VideoForensicsError.noAudioStream("\(path) has no audio stream")
        }
        let trackAnalyzer = AudioTrackAnalyzer(tools: tools, config: audioConfig, extraChecks: extraChecks)
        guard !trackAnalyzer.enabledChecks(only: only).isEmpty else {
            throw VideoForensicsError.invalidConfig("every requested audio check is turned off in the audio section")
        }
        let track = try trackAnalyzer.analyze(path: path, metadata: metadata, only: only)

        let explained = ReportExplainer(settings: config.report, catalog: catalog, subject: .audio)
            .explain(SuspicionScorer().score(track.findings))
        return AudioReport(
            file: path,
            container: AudioContainer.detect(fileAt: path),
            audio: track,
            decoder: tools.versionLine(),
            timeline: VideoTimeline.build(findings: explained.findings, frames: [], duration: track.analyzedDuration),
            report: explained
        )
    }
}
