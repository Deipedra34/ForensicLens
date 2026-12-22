/// A rectangle of the analyzed image, in its pixel coordinates (origin top
/// left): where something was observed.
public struct PluginRegion: Codable, Sendable, Equatable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A stretch of audio (or video), in seconds from its start: when
/// something was observed.
public struct PluginTimeRange: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let firstFrame: Int?
    public let lastFrame: Int?

    public init(start: Double, end: Double, firstFrame: Int? = nil, lastFrame: Int? = nil) {
        self.start = start
        self.end = end
        self.firstFrame = firstFrame
        self.lastFrame = lastFrame
    }
}

/// One observation behind a finding: a sentence a reader can follow, how
/// strongly it argues for manipulation (0-100), and where or when it was made.
public struct PluginIndicator: Codable, Sendable, Equatable {
    public let message: String
    public let weight: Double
    public let regions: [PluginRegion]
    public let timeRanges: [PluginTimeRange]

    public init(message: String, weight: Double, regions: [PluginRegion] = [], timeRanges: [PluginTimeRange] = []) {
        self.message = message
        self.weight = weight
        self.regions = regions
        self.timeRanges = timeRanges
    }

    private enum CodingKeys: String, CodingKey {
        case message, weight, regions, timeRanges
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(String.self, forKey: .message)
        weight = try container.decode(Double.self, forKey: .weight)
        regions = try container.decodeIfPresent([PluginRegion].self, forKey: .regions) ?? []
        timeRanges = try container.decodeIfPresent([PluginTimeRange].self, forKey: .timeRanges) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(message, forKey: .message)
        try container.encode(weight, forKey: .weight)
        if !regions.isEmpty { try container.encode(regions, forKey: .regions) }
        if !timeRanges.isEmpty { try container.encode(timeRanges, forKey: .timeRanges) }
    }
}

/// What a detector concluded about one input.
///
/// It has exactly the shape (and JSON form) of the findings ForensicLens's
/// built-in detectors produce, so a plugin's results go through the same
/// suspicion score, calibrated confidence, timeline, narrative, and reports.
/// How a finding is read:
/// - a `score` of at least 0.5 means the detector flagged something;
/// - a score of 0 with a summary saying "not applicable" (use
///   `notApplicable`) means the detector doesn't apply to this input, and
///   it counts neither for nor against it;
/// - a score of 0 with "not assessed" (use `notAssessed`) means it applies
///   but couldn't judge this input (too small, too dark, ...);
/// - any other score-0 finding means it looked and found nothing (`clean`).
public struct PluginFinding: Codable, Sendable, Equatable {
    /// The detector's identifier, as in the manifest. The host sets it to
    /// the detector that was asked, whatever a plugin puts here.
    public let analyzerID: String
    /// 0 (nothing found) to 100 (strong evidence of manipulation).
    public let score: Double
    /// One sentence for the report.
    public let summary: String
    public let indicators: [PluginIndicator]

    public init(analyzerID: String, score: Double, summary: String, indicators: [PluginIndicator] = []) {
        self.analyzerID = analyzerID
        self.score = score.isFinite ? min(100, max(0, score)) : 0
        self.summary = summary
        self.indicators = indicators
    }

    /// Looked, and found nothing.
    public static func clean(_ detector: String, summary: String) -> PluginFinding {
        PluginFinding(analyzerID: detector, score: 0, summary: summary)
    }

    /// Doesn't apply to this input (a color check on a grayscale image, say).
    public static func notApplicable(_ detector: String, reason: String) -> PluginFinding {
        PluginFinding(analyzerID: detector, score: 0, summary: "\(reason); not applicable.")
    }

    /// Applies, but couldn't judge this input (too small, too flat, ...).
    public static func notAssessed(_ detector: String, reason: String) -> PluginFinding {
        PluginFinding(analyzerID: detector, score: 0, summary: "Not assessed: \(reason).")
    }
}
