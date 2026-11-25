/// One detector's part in a calibrated confidence: its raw score, and each
/// step that turned it into evidence.
public struct DetectorContribution: Sendable, Equatable, Codable {
    public let analyzerID: String

    /// Whether the detector could judge the image; see `DetectorStatus`.
    public let status: DetectorStatus

    /// The detector's own score, 0-100, exactly as it reported it.
    public let rawScore: Double

    /// `rawScore` on the common 0...1 scale (see `ScoreNormalizer`). 0
    /// unless the detector flagged something.
    public let normalizedStrength: Double

    /// The detector's reliability weight (see `DetectorProfile`).
    public let reliability: Double

    /// `normalizedStrength * reliability`: what this detector adds to the
    /// calibrated confidence, 0...1.
    public let evidence: Double

    public init(analyzerID: String, status: DetectorStatus, rawScore: Double, normalizedStrength: Double, reliability: Double, evidence: Double) {
        self.analyzerID = analyzerID
        self.status = status
        self.rawScore = rawScore
        self.normalizedStrength = normalizedStrength
        self.reliability = reliability
        self.evidence = evidence
    }
}

/// An area that detectors from more than one independent evidence family
/// flagged, and how much their agreement raised the calibrated confidence.
public struct RegionAgreement: Sendable, Equatable, Codable {
    /// Where the agreeing detectors' regions overlap: the smallest rectangle
    /// containing every overlap between two of them.
    public let region: Region

    /// The detectors that flagged this area, sorted.
    public let analyzerIDs: [String]

    /// Their distinct evidence families, sorted; at least two.
    public let families: [EvidenceFamily]

    /// The extra confidence this agreement is worth, 0...1 (see
    /// `ConfidenceCalibrator`).
    public let boost: Double

    /// Whether this is the agreement that was applied. Only the strongest
    /// one is, so the same detectors agreeing on several areas don't stack.
    public let applied: Bool

    public init(region: Region, analyzerIDs: [String], families: [EvidenceFamily], boost: Double, applied: Bool) {
        self.region = region
        self.analyzerIDs = analyzerIDs
        self.families = families
        self.boost = boost
        self.applied = applied
    }
}

/// A stretch of a video that detectors from more than one independent
/// evidence family flagged, and how much their agreement raised the
/// calibrated confidence: the temporal counterpart of `RegionAgreement`.
public struct TimelineAgreement: Sendable, Equatable, Codable {
    /// Where the agreeing detectors' time ranges overlap.
    public let timeRange: TimeRange

    /// The detectors that flagged this stretch, sorted.
    public let analyzerIDs: [String]

    /// Their distinct evidence families, sorted; at least two.
    public let families: [EvidenceFamily]

    /// The extra confidence this agreement is worth, 0...1.
    public let boost: Double

    /// Whether this is the agreement that was applied. Only the strongest
    /// agreement of either kind (an area or a stretch of time) is.
    public let applied: Bool

    public init(timeRange: TimeRange, analyzerIDs: [String], families: [EvidenceFamily], boost: Double, applied: Bool) {
        self.timeRange = timeRange
        self.analyzerIDs = analyzerIDs
        self.families = families
        self.boost = boost
        self.applied = applied
    }

    func applying(_ applied: Bool) -> TimelineAgreement {
        TimelineAgreement(timeRange: timeRange, analyzerIDs: analyzerIDs, families: families, boost: boost, applied: applied)
    }
}

extension RegionAgreement {
    func applying(_ applied: Bool) -> RegionAgreement {
        RegionAgreement(region: region, analyzerIDs: analyzerIDs, families: families, boost: boost, applied: applied)
    }
}

/// The calibrated result of combining every detector's finding: how
/// confident ForensicLens is, 0-100, that the image was manipulated, and
/// exactly how each detector contributed. See `ConfidenceCalibrator` for
/// the rule.
public struct CalibratedConfidence: Sendable, Equatable, Codable {
    /// Calibrated confidence that the image was manipulated, 0-100, rounded
    /// to one decimal.
    public let score: Double

    /// A short verdict for `score`, on the same bands as the suspicion
    /// score's, or `CalibratedConfidence.inconclusiveVerdict` when no
    /// detector could judge the image at all.
    public let verdict: String

    /// How many detectors could judge the image (flagged or clean).
    public let assessedDetectors: Int

    /// How many detectors ran, including those that were not applicable,
    /// not assessed, or failed.
    public let totalDetectors: Int

    /// Every detector's contribution, in the order the findings came in.
    public let contributions: [DetectorContribution]

    /// Areas independent detectors agreed on, strongest first. Empty when no
    /// two families flagged overlapping regions.
    public let agreements: [RegionAgreement]

    /// Stretches of a video independent detectors agreed on, strongest
    /// first. Always empty for a still image.
    public let timelineAgreements: [TimelineAgreement]

    public init(score: Double, verdict: String, contributions: [DetectorContribution], agreements: [RegionAgreement] = [], timelineAgreements: [TimelineAgreement] = []) {
        self.score = score
        self.verdict = verdict
        self.contributions = contributions
        self.agreements = agreements
        self.timelineAgreements = timelineAgreements
        self.assessedDetectors = contributions.filter { $0.status.isAssessed }.count
        self.totalDetectors = contributions.count
    }

    private enum CodingKeys: String, CodingKey {
        case score, verdict, assessedDetectors, totalDetectors, contributions, agreements, timelineAgreements
    }

    // Hand-written so JSON written before `timelineAgreements` existed (a
    // still image's report from an earlier version) still decodes.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        score = try container.decode(Double.self, forKey: .score)
        verdict = try container.decode(String.self, forKey: .verdict)
        assessedDetectors = try container.decode(Int.self, forKey: .assessedDetectors)
        totalDetectors = try container.decode(Int.self, forKey: .totalDetectors)
        contributions = try container.decode([DetectorContribution].self, forKey: .contributions)
        agreements = try container.decodeIfPresent([RegionAgreement].self, forKey: .agreements) ?? []
        timelineAgreements = try container.decodeIfPresent([TimelineAgreement].self, forKey: .timelineAgreements) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(score, forKey: .score)
        try container.encode(verdict, forKey: .verdict)
        try container.encode(assessedDetectors, forKey: .assessedDetectors)
        try container.encode(totalDetectors, forKey: .totalDetectors)
        try container.encode(contributions, forKey: .contributions)
        try container.encode(agreements, forKey: .agreements)
        if !timelineAgreements.isEmpty {
            try container.encode(timelineAgreements, forKey: .timelineAgreements)
        }
    }

    /// The verdict when every detector was not applicable, not assessed, or
    /// failed: a score of 0 then means "no evidence either way", not
    /// "likely authentic".
    public static let inconclusiveVerdict = "inconclusive"

    /// Whether no detector could judge the image.
    public var isInconclusive: Bool {
        assessedDetectors == 0
    }
}
