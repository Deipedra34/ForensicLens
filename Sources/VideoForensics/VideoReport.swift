import ForensicLens

/// The result of analyzing one video.
///
/// `report` is an ordinary `ForensicReport` whose findings are video-level:
/// one per image check (folded across the sampled frames by
/// `TimelineAggregator`) plus the inter-frame checks, `gop` and
/// `prnutemporal`. Its calibrated confidence and narrative come from the
/// same `ReportExplainer` as a photo's, with the video checks' profiles and
/// wording added and the narrative speaking of "the video"; time ranges on
/// the findings tell it when things happened. Everything else here is the
/// context needed to read and reproduce the result.
public struct VideoReport: Sendable, Equatable, Codable {
    /// How the frames were sampled and decoded.
    public struct Sampling: Sendable, Equatable, Codable {
        /// The rule that picked the frames, e.g. "every 2.0 s".
        public let rule: String
        /// Frames the plan picked, and how many were decoded and analyzed.
        public let plannedFrames: Int
        public let analyzedFrames: Int
        /// Frames in the whole video.
        public let totalFrames: Int
        /// The size frames were analyzed at (smaller than the video's own
        /// when `video.maximumFrameDimension` scaled them down).
        public let frameWidth: Int
        public let frameHeight: Int
        /// What `ffmpeg` reported while decoding, if anything.
        public let decoderMessages: String?
    }

    /// The file analyzed, as given.
    public let file: String
    /// The container recognized from the file's leading bytes, if any.
    public let container: VideoContainer?
    public let metadata: VideoMetadata
    /// The keyframe and timestamp structure, when the encoding-structure
    /// check ran.
    public let encoding: GOPSummary?
    public let sampling: Sampling
    /// The first line of `ffmpeg -version`, for reproducing the decode.
    public let decoder: String?
    /// Where in the video the checks found something.
    public let timeline: VideoTimeline
    /// Every sampled frame's own findings.
    public let frames: [FrameAnalysis]
    /// The video-level findings, suspicion score, calibrated confidence,
    /// and narrative.
    public let report: ForensicReport
    /// The audio track's analysis, if the video has an audio track and the
    /// audio checks ran; its findings are among `report`'s.
    public let audio: AudioTrackAnalysis?
    /// Why the audio track was skipped, if decoding it failed.
    public let audioSkipped: String?

    public init(file: String, container: VideoContainer?, metadata: VideoMetadata, encoding: GOPSummary?, sampling: Sampling, decoder: String?,
                timeline: VideoTimeline, frames: [FrameAnalysis], report: ForensicReport, audio: AudioTrackAnalysis? = nil, audioSkipped: String? = nil) {
        self.file = file
        self.container = container
        self.metadata = metadata
        self.encoding = encoding
        self.sampling = sampling
        self.decoder = decoder
        self.timeline = timeline
        self.frames = frames
        self.report = report
        self.audio = audio
        self.audioSkipped = audioSkipped
    }
}
