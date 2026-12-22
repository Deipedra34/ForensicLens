import ForensicLens
import ImageDecoding

/// The image checks' findings on one sampled frame.
public struct FrameAnalysis: Sendable, Equatable, Codable {
    /// Position in the sampling plan.
    public let sample: Int
    /// Frame number in the video, in display order.
    public let frameNumber: Int
    /// Seconds from the first frame.
    public let time: Double
    /// The frame's suspicion score, as the image engine combines it.
    public let overallScore: Double
    /// One finding per check run on the frame.
    public let findings: [AnalyzerFinding]

    public init(sample: Int, frameNumber: Int, time: Double, overallScore: Double, findings: [AnalyzerFinding]) {
        self.sample = sample
        self.frameNumber = frameNumber
        self.time = time
        self.overallScore = overallScore
        self.findings = findings
    }
}

/// Runs the existing image analyzers on decoded frames.
///
/// Each frame goes through `ForensicLensEngine` exactly as a photo would --
/// same analyzers, same config, same tiling -- as an `ImageData` holding
/// only its pixels. The analyzers don't know they're looking at a video
/// frame, and nothing about detection is duplicated here: this only decides
/// which checks make sense for frames of this video, and records why the
/// others don't.
public struct FrameAnalysisRunner: Sendable {
    public let engine: ForensicLensEngine
    /// The checks run on every frame.
    public let analyzerIDs: [String]
    /// Checks that don't apply to this video's frames, and why. These are
    /// reported once for the whole video as "not applicable".
    public let notApplicable: [(analyzerID: String, reason: String)]

    /// The JPEG-specific checks (see `ImageFormat.jpegAnalysisNotApplicableReason`).
    static let jpegAnalyzers: Set<String> = ["ela", "jpegghost", "doublecompression"]

    /// - Parameter extraAnalyzers: Analyzers to run on every frame besides
    ///   the built-in ones (plugin detectors for video, for one). They always
    ///   run; `video.frameAnalyzers` only picks among the built-in checks.
    public init(config: ForensicLensConfig, videoConfig: VideoConfig, metadata: VideoMetadata, prnuReference: PRNUReferenceFingerprint? = nil,
                extraAnalyzers: [any Analyzer] = []) {
        var frameConfig = config
        // Per-frame reports only feed the video timeline; the narrative is
        // written once, for the whole video.
        frameConfig.report.narrative = false
        engine = ForensicLensEngine(config: frameConfig, prnuReference: prnuReference, additionalAnalyzers: extraAnalyzers)
        let extraIDs = Set(extraAnalyzers.map(\.identifier))

        var notApplicable: [(analyzerID: String, reason: String)] = []
        for id in VideoConfig.fileLevelAnalyzers.sorted() {
            notApplicable.append((analyzerID: id, reason: "Decoded video frames carry no EXIF metadata or embedded thumbnail; \(id) is not applicable."))
        }
        var run: [String] = []
        for id in engine.availableAnalyzerIDs where videoConfig.frameAnalyzers.contains(id) || extraIDs.contains(id) {
            if Self.jpegAnalyzers.contains(id), !metadata.isJPEGBased {
                notApplicable.append((analyzerID: id, reason: "\(metadata.codec) video is compressed with its own block transforms and in-loop filtering, not as JPEG images, so there's no JPEG compression history to analyze; \(id) is not applicable."))
            } else {
                run.append(id)
            }
        }
        analyzerIDs = run
        self.notApplicable = notApplicable
    }

    /// The findings of every check on `frame`.
    public func analyze(_ frame: DecodedFrame) -> FrameAnalysis {
        let image = ImageData(rawBytes: [], pixels: frame.pixels, format: nil)
        let report = engine.run(on: image, only: Set(analyzerIDs))
        return FrameAnalysis(sample: frame.sample, frameNumber: frame.frameNumber, time: frame.time, overallScore: report.overallScore, findings: report.findings)
    }
}
