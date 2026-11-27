import Foundation
import ForensicLens
import ImageDecoding

/// Analyzes a video file: the entry point of this module.
///
/// 1. `ffprobe` reads the container and stream metadata and the packet
///    list (timestamps and keyframe flags; nothing is decoded).
/// 2. The encoding-structure check (`gop`) runs on the packets.
/// 3. The sampling plan picks frames; `ffmpeg` decodes only those, one at a
///    time, and each goes through the image analyzers
///    (`FrameAnalysisRunner`) and into the cross-frame sensor-noise
///    comparison (`prnutemporal`).
/// 4. The per-frame findings are folded into video-level findings
///    (`TimelineAggregator`), combined with the inter-frame ones, and
///    explained -- calibrated confidence and narrative -- exactly like a
///    photo's, then laid out on a timeline.
///
/// If no frame-level check and no cross-frame check is wanted, nothing is
/// decoded at all, so the encoding-structure check alone is fast on any
/// length of video.
public struct VideoAnalyzer: Sendable {
    public let config: ForensicLensConfig
    public let videoConfig: VideoConfig
    public let tools: FFmpegTools
    public let prnuReference: PRNUReferenceFingerprint?

    public init(config: ForensicLensConfig, videoConfig: VideoConfig, tools: FFmpegTools, prnuReference: PRNUReferenceFingerprint? = nil) {
        self.config = config
        self.videoConfig = videoConfig
        self.tools = tools
        self.prnuReference = prnuReference
    }

    /// An analyzer configured from `config`'s `video:` section, with the
    /// FFmpeg tools located.
    ///
    /// - Throws: `VideoForensicsError.invalidConfig` for a bad `video:`
    ///   section or when video analysis is turned off, and
    ///   `.ffmpegUnavailable` when the tools can't be found.
    public static func make(config: ForensicLensConfig, environment: [String: String] = ProcessInfo.processInfo.environment, prnuReference: PRNUReferenceFingerprint? = nil) throws -> VideoAnalyzer {
        let videoConfig = try VideoConfig.from(config)
        guard videoConfig.enabled else {
            throw VideoForensicsError.invalidConfig("video analysis is turned off (video.enabled: false)")
        }
        let tools = try FFmpegTools.locate(configuredPath: videoConfig.ffmpegPath, environment: environment)
        return VideoAnalyzer(config: config, videoConfig: videoConfig, tools: tools, prnuReference: prnuReference)
    }

    /// Every check identifier a video report can contain, in report order:
    /// the image checks run per frame, then the inter-frame checks.
    public static var checkIDs: [String] {
        VideoConfig.defaultFrameAnalyzers + [GOPFinding.analyzerID, CrossFramePRNUFinding.analyzerID]
    }

    /// Analyzes the video at `path`.
    ///
    /// - Parameter only: If given, run only the checks with these
    ///   identifiers (image checks, `gop`, `prnutemporal`), still subject to
    ///   the config.
    /// - Throws: A `VideoForensicsError` saying what went wrong with the
    ///   file or the decode.
    public func analyze(path: String, only: Set<String>? = nil) throws -> VideoReport {
        guard FileManager.default.fileExists(atPath: path) else {
            throw VideoForensicsError.probeFailed("\(path): no such file")
        }
        let probe = VideoProbe(tools: tools)
        let metadata = try probe.metadata(of: path)
        let packets = try probe.packets(of: path, metadata: metadata)
        let timeline = PacketTimeline(packets: packets, frameRate: metadata.frameRate)
        let plan = FrameSamplingPlan(times: timeline.times, everyFrames: videoConfig.sampleEveryFrames, everySeconds: videoConfig.sampleEverySeconds,
                                     maximumFrames: videoConfig.maximumFrames)

        func wanted(_ id: String) -> Bool { only?.contains(id) ?? true }
        let runGOP = videoConfig.gopAnalysis && wanted(GOPFinding.analyzerID)
        let runCrossFrame = videoConfig.crossFramePRNU && wanted(CrossFramePRNUFinding.analyzerID)
        var frameVideoConfig = videoConfig
        frameVideoConfig.frameAnalyzers = videoConfig.frameAnalyzers.filter(wanted)
        let runner = FrameAnalysisRunner(config: config, videoConfig: frameVideoConfig, metadata: metadata, prnuReference: prnuReference)

        var findings: [AnalyzerFinding] = []
        var encoding: GOPSummary?
        if runGOP {
            let analysis = GOPAnomalyDetector.analyze(timeline, intraOnly: metadata.isIntraOnlyCodec)
            encoding = analysis.summary
            findings.append(GOPFinding.finding(from: analysis))
        }

        let decoderLine = tools.versionLine()
        var frames: [FrameAnalysis] = []
        var collector = CrossFramePRNUCollector(plannedSamples: plan.frameNumbers.count)
        var extraction = FrameExtractionResult(deliveredFrames: 0, plannedFrames: 0, decoderMessages: "")
        let size = FrameExtractor.outputSize(width: metadata.width, height: metadata.height, maximumDimension: videoConfig.maximumFrameDimension)
        if !runner.analyzerIDs.isEmpty || runCrossFrame {
            let extractor = FrameExtractor(tools: tools, ffmpegMajorVersion: decoderLine.flatMap(FFmpegTools.majorVersion(fromVersionLine:)))
            extraction = try extractor.extract(path: path, metadata: metadata, plan: plan, maximumDimension: videoConfig.maximumFrameDimension) { frame in
                if !runner.analyzerIDs.isEmpty {
                    frames.append(runner.analyze(frame))
                }
                if runCrossFrame {
                    collector.add(frame)
                }
            }
            findings = TimelineAggregator.videoFindings(frames: frames, analyzerIDs: runner.analyzerIDs,
                                                        notApplicable: runner.notApplicable.filter { wanted($0.analyzerID) }, plan: plan) + findings
            if runCrossFrame {
                findings.append(CrossFramePRNUFinding.finding(from: collector.result(), samples: collector.samples, plan: plan, skippedSamples: collector.skippedSamples.count))
            }
        }

        let scored = SuspicionScorer().score(findings)
        let explained = ReportExplainer(settings: config.report, catalog: VideoDetectors.catalog, subject: .video)
            .explain(scored, imageSize: ImageSize(width: size.width, height: size.height))
        let sampling = VideoReport.Sampling(
            rule: plan.rule,
            plannedFrames: plan.frameNumbers.count,
            analyzedFrames: extraction.deliveredFrames,
            totalFrames: plan.totalFrames,
            frameWidth: size.width,
            frameHeight: size.height,
            decoderMessages: extraction.decoderMessages.isEmpty ? nil : extraction.decoderMessages
        )
        return VideoReport(
            file: path,
            container: VideoContainer.detect(fileAt: path),
            metadata: metadata,
            encoding: encoding,
            sampling: sampling,
            decoder: decoderLine,
            timeline: VideoTimeline.build(findings: explained.findings, frames: frames, duration: plan.duration),
            frames: frames,
            report: explained
        )
    }
}
