import ForensicLens

/// One detector's result on one file, as the overview, the comparison and
/// the exports show it. Plugin detectors look the same as built-in ones.
public struct DetectorResult: Sendable, Equatable, Codable {
    public let id: String
    /// The detector's plain-language name, from its catalog wording.
    public let name: String
    public let status: DetectorStatus
    /// The detector's own 0...100 score.
    public let score: Double

    public init(id: String, name: String, status: DetectorStatus, score: Double) {
        self.id = id
        self.name = name
        self.status = status
        self.score = score
    }
}

/// The part of a report the overview needs, taken from it once when the
/// analysis finishes and never changed afterwards.
public struct AnalysisSummary: Sendable, Equatable, Codable {
    /// The calibrated confidence score, 0...100. `nil` when no detector
    /// could assess the file: that's "unknown", and showing or sorting it
    /// as 0 would read as "clean".
    public let score: Double?
    public let verdict: String
    /// Every detector's result, in report order.
    public let detectors: [DetectorResult]

    public init(score: Double?, verdict: String, detectors: [DetectorResult]) {
        self.score = score
        self.verdict = verdict
        self.detectors = detectors
    }

    /// Summarizes `report`, naming its detectors from `catalog`.
    public init(_ report: ForensicReport, catalog: DetectorCatalog) {
        let confidence = report.confidence
        score = confidence.flatMap { $0.isInconclusive ? nil : $0.score }
        verdict = confidence?.verdict ?? report.verdict
        detectors = report.findings.map { finding in
            DetectorResult(id: finding.analyzerID, name: catalog.wording(for: finding.analyzerID).name,
                           status: DetectorStatus.classify(finding), score: finding.score)
        }
    }

    /// The detectors that flagged something.
    public var fired: [DetectorResult] {
        detectors.filter { $0.status == .flagged }
    }
}
