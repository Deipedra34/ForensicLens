/// A stretch of a video one flagged detector pointed at.
struct TimelineClaim: Equatable {
    let analyzerID: String
    let family: EvidenceFamily
    let range: TimeRange
}

/// Time ranges from different detectors that overlap, gathered into one
/// stretch of the video.
struct TimelineCluster: Equatable {
    let claims: [TimelineClaim]

    /// The detectors with a range in this stretch, sorted.
    var analyzerIDs: [String] {
        Array(Set(claims.map(\.analyzerID))).sorted()
    }

    /// The distinct evidence families behind those detectors.
    var families: Set<EvidenceFamily> {
        Set(claims.map(\.family))
    }

    /// Where the detectors actually agree: the span of every overlap
    /// between ranges from two different detectors (the temporal
    /// counterpart of `RegionCluster.agreementRegion`), or the span of all
    /// claims for a stretch only one detector flagged.
    var agreementRange: TimeRange {
        var overlaps: [TimeRange] = []
        for i in claims.indices {
            for j in claims.indices where j > i && claims[i].analyzerID != claims[j].analyzerID {
                guard TimelineClustering.overlaps(claims[i].range, claims[j].range),
                      let overlap = claims[i].range.intersection(claims[j].range) else { continue }
                overlaps.append(overlap)
            }
        }
        return TimeRange.spanning(overlaps) ?? TimeRange.spanning(claims.map(\.range)) ?? TimeRange(start: 0, end: 0)
    }
}

/// Finds stretches of a video that more than one detector flagged: the same
/// rule as `RegionClustering`, along the time axis instead of the image
/// plane. Every time range on a flagged finding's indicators is a claim
/// (whatever the detector; only video analysis produces them), and two
/// claims from different detectors belong together when their overlap
/// covers at least a quarter of the shorter one.
enum TimelineClustering {
    static let minimumOverlapFraction = RegionClustering.minimumOverlapFraction

    /// Cap on the ranges taken from any one detector.
    static let maximumRangesPerDetector = 256

    static func overlaps(_ a: TimeRange, _ b: TimeRange) -> Bool {
        guard let overlap = a.intersection(b) else { return false }
        let shorter = min(a.duration, b.duration)
        guard shorter > 0 else { return false }
        return overlap.duration >= minimumOverlapFraction * shorter
    }

    /// The claims made by the flagged findings among `findings`.
    static func claims(from findings: [AnalyzerFinding], catalog: DetectorCatalog) -> [TimelineClaim] {
        var claims: [TimelineClaim] = []
        for finding in findings where DetectorStatus.classify(finding) == .flagged {
            let family = catalog.profile(for: finding.analyzerID).family
            var seen = Set<TimeRange>()
            for range in finding.indicators.flatMap(\.timeRanges) {
                guard seen.count < maximumRangesPerDetector else { break }
                guard range.duration > 0, seen.insert(range).inserted else { continue }
                claims.append(TimelineClaim(analyzerID: finding.analyzerID, family: family, range: range))
            }
        }
        return claims
    }

    /// `claims` grouped into stretches of overlapping ranges from different
    /// detectors, in the order each stretch's first claim appears.
    static func clusters(of claims: [TimelineClaim]) -> [TimelineCluster] {
        var parent = Array(claims.indices)

        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }

        for i in claims.indices {
            for j in claims.indices where j > i {
                guard claims[i].analyzerID != claims[j].analyzerID, overlaps(claims[i].range, claims[j].range) else { continue }
                let a = root(i)
                let b = root(j)
                if a != b {
                    parent[b] = a
                }
            }
        }

        var order: [Int] = []
        var members: [Int: [TimelineClaim]] = [:]
        for index in claims.indices {
            let key = root(index)
            if members[key] == nil {
                order.append(key)
            }
            members[key, default: []].append(claims[index])
        }
        return order.compactMap { members[$0].map(TimelineCluster.init(claims:)) }
    }
}
