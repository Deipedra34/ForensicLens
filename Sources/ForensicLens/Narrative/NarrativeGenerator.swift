/// Writes the plain-language explanation of a report.
///
/// Everything is assembled from fixed templates -- `DetectorWording` for
/// what each check is and means, `RegionDescriber` for where things are --
/// filled in with the numbers and regions from the findings and the
/// calibrated confidence. The same input always gives the same text, and
/// nothing here touches the network or calls out to any service.
///
/// `findings` and `confidence` must describe the same run, with the
/// confidence computed from those findings (`ConfidenceCalibrator`), so its
/// contributions line up with the findings one-to-one.
public struct NarrativeGenerator: Sendable {
    public let verbosity: NarrativeVerbosity

    /// At `brief` verbosity, how many flagging checks get a key finding of
    /// their own (strongest evidence first); the rest are summed up in one
    /// line. `full` lists every one.
    static let briefDetectorLimit = 3

    /// How many regions a key finding spells out before saying "and N more".
    static let briefRegionLimit = 3
    static let fullRegionLimit = 8

    /// Where each detector's wording and profile come from.
    public let catalog: DetectorCatalog

    /// Whether the narrative is about a still image or a video.
    public let subject: NarrativeSubject

    /// How many time ranges a key finding spells out before saying "and N more".
    static let briefTimeRangeLimit = 3
    static let fullTimeRangeLimit = 8

    public init(verbosity: NarrativeVerbosity = .brief, catalog: DetectorCatalog = .builtIn, subject: NarrativeSubject = .image) {
        self.verbosity = verbosity
        self.catalog = catalog
        self.subject = subject
    }

    /// The explanation of `findings`, given their calibrated `confidence`.
    /// `imageSize`, when known, lets regions be described by where they are
    /// in the picture.
    public func explain(findings: [AnalyzerFinding], confidence: CalibratedConfidence, imageSize: ImageSize? = nil) -> ReportExplanation {
        ReportExplanation(
            verbosity: verbosity,
            headline: headline(for: confidence),
            summary: summary(for: confidence),
            keyFindings: keyFindings(findings: findings, confidence: confidence, imageSize: imageSize),
            caveats: caveats(confidence: confidence),
            walkthrough: verbosity == .full ? walkthrough(findings: findings, confidence: confidence, imageSize: imageSize) : [],
            technicalAppendix: technicalAppendix(findings: findings, confidence: confidence)
        )
    }

    // MARK: - Headline and summary

    /// The bottom line, by verdict band.
    func headline(for confidence: CalibratedConfidence) -> String {
        let noun = subject.noun
        if confidence.isInconclusive {
            return "Inconclusive: none of the checks could examine this \(noun)."
        }
        let flaggedCount = confidence.contributions.filter { $0.status == .flagged }.count
        switch confidence.score {
        case ..<20:
            return flaggedCount == 0
                ? "No signs of manipulation were found."
                : "Only weak, isolated signs of manipulation were found."
        case ..<45:
            return "A few minor anomalies were found, but nothing conclusive."
        case ..<70:
            return "Suspicious: there is some evidence this \(noun) was edited."
        default:
            return "Likely manipulated: there is strong evidence this \(noun) was edited."
        }
    }

    /// How many checks ran and could judge the image, how the score was
    /// reached, and the score.
    func summary(for confidence: CalibratedConfidence) -> String {
        let noun = subject.noun
        let total = confidence.totalDetectors
        let ran = "ForensicLens ran \(total) \(Self.plural(total, "check", "checks"))"
        guard !confidence.isInconclusive else {
            return "\(ran), but none of them could examine this \(noun), so there is no evidence either way. That is not the same as the \(noun) being authentic."
        }

        let assessed = confidence.assessedDetectors
        let flaggedCount = confidence.contributions.filter { $0.status == .flagged }.count
        let couldExamine = assessed == total
            ? "all of them could examine this \(noun)"
            : "\(assessed) of them could examine this \(noun)"
        let found = flaggedCount == 0
            ? "none found anything unusual"
            : "\(flaggedCount) found something"
        let score = "\(Self.formatted(confidence.score))/100 (\(confidence.verdict))"

        guard flaggedCount > 0 else {
            return "\(ran); \(couldExamine), and \(found). The calibrated confidence that it was manipulated is \(score)."
        }
        let agreement: String
        if confidence.agreements.contains(where: \.applied) {
            agreement = " and extra weight where independent checks point at the same area"
        } else if confidence.timelineAgreements.contains(where: \.applied) {
            agreement = " and extra weight where independent checks point at the same part of the \(subject.noun)"
        } else {
            agreement = ""
        }
        return "\(ran); \(couldExamine), and \(found). Combining their results, with less weight on checks that often flag \(subject.untouched)\(agreement), gives a calibrated confidence of \(score) that the \(noun) was manipulated."
    }

    // MARK: - Key findings

    /// Areas independent checks agree on first, then each check that
    /// flagged something, strongest evidence first.
    func keyFindings(findings: [AnalyzerFinding], confidence: CalibratedConfidence, imageSize: ImageSize?) -> [ReportExplanation.KeyFinding] {
        var result: [ReportExplanation.KeyFinding] = []

        for agreement in confidence.agreements {
            let names = agreement.analyzerIDs.map { catalog.wording(for: $0).name }
            let place = Self.capitalized(RegionDescriber.describe(agreement.region, in: imageSize))
            let weight = agreement.applied
                ? "These checks look for different kinds of traces, so their agreement on the same area is the strongest evidence in this report."
                : "Independent checks agree here too."
            result.append(ReportExplanation.KeyFinding(
                text: "\(place) was flagged by \(RegionDescriber.joined(names)). \(weight)",
                analyzerIDs: agreement.analyzerIDs,
                regions: [agreement.region]
            ))
        }

        for agreement in confidence.timelineAgreements {
            let names = agreement.analyzerIDs.map { catalog.wording(for: $0).name }
            let when = Self.capitalized(TimeRangeDescriber.describe(agreement.timeRange))
            let weight = agreement.applied
                ? "These checks look for different kinds of traces, so their agreement on the same part of the \(subject.noun) is the strongest evidence in this report."
                : "Independent checks agree here too."
            result.append(ReportExplanation.KeyFinding(
                text: "\(when), the \(subject.noun) was flagged by \(RegionDescriber.joined(names)). \(weight)",
                analyzerIDs: agreement.analyzerIDs,
                regions: [],
                timeRanges: [agreement.timeRange]
            ))
        }

        let flagged = zip(findings, confidence.contributions)
            .filter { $0.1.status == .flagged }
            .sorted { $0.1.evidence > $1.1.evidence }
        let listed = verbosity == .brief ? Array(flagged.prefix(Self.briefDetectorLimit)) : flagged
        let regionLimit = verbosity == .brief ? Self.briefRegionLimit : Self.fullRegionLimit
        let timeLimit = verbosity == .brief ? Self.briefTimeRangeLimit : Self.fullTimeRangeLimit

        for (finding, contribution) in listed {
            let wording = catalog.wording(for: finding.analyzerID)
            let regions = catalog.profile(for: finding.analyzerID).localizes ? Self.regions(of: finding) : []
            let times = Self.timeRanges(of: finding)
            var text = "\(Self.capitalized(wording.name)) found a \(Self.strengthWord(contribution.normalizedStrength)) signal. \(wording.flagMeaning)"
            if !times.isEmpty {
                text += " When: \(TimeRangeDescriber.list(times, limit: timeLimit))."
            }
            if !regions.isEmpty {
                text += " Where: \(RegionDescriber.list(regions, in: imageSize, limit: regionLimit))."
            } else if times.isEmpty, let detail = finding.indicators.max(by: { $0.weight < $1.weight })?.message {
                text += " Detail: \(detail)"
            }
            result.append(ReportExplanation.KeyFinding(text: text, analyzerIDs: [finding.analyzerID], regions: regions, timeRanges: times))
        }

        let unlisted = flagged.dropFirst(listed.count)
        if !unlisted.isEmpty {
            let names = unlisted.map { catalog.wording(for: $0.0.analyzerID).name }
            result.append(ReportExplanation.KeyFinding(
                text: "\(Self.capitalized(RegionDescriber.joined(names))) also found weaker signals; see the technical details.",
                analyzerIDs: unlisted.map { $0.0.analyzerID },
                regions: []
            ))
        }
        return result
    }

    /// The distinct regions on `finding`'s indicators, in order, with runs
    /// of overlapping blocks merged into single areas (see
    /// `RegionDescriber.merged`).
    static func regions(of finding: AnalyzerFinding) -> [Region] {
        var seen = Set<Region>()
        return RegionDescriber.merged(finding.indicators.flatMap(\.regions).filter { seen.insert($0).inserted })
    }

    /// The distinct time ranges on `finding`'s indicators, with touching
    /// ones merged into single stretches. Empty for a still image.
    static func timeRanges(of finding: AnalyzerFinding) -> [TimeRange] {
        TimeRangeDescriber.merged(finding.indicators.flatMap(\.timeRanges))
    }

    /// "strong", "moderate", or "weak", for a normalized strength.
    static func strengthWord(_ normalizedStrength: Double) -> String {
        switch normalizedStrength {
        case 0.75...: return "strong"
        case 0.4...: return "moderate"
        default: return "weak"
        }
    }

    // MARK: - Caveats

    /// The reliability at or below which a check counts as prone to false
    /// positives for the caveats (see `DetectorProfile.reliability`).
    static let falsePositiveProneReliability = 0.5

    /// What to keep in mind: checks that couldn't judge the image, thin
    /// coverage, evidence resting only on false-positive-prone checks or on
    /// a single check, a clean result not being proof, and that every
    /// result is a signal rather than a verdict.
    func caveats(confidence: CalibratedConfidence) -> [String] {
        var result: [String] = []
        let contributions = confidence.contributions
        let unavailable = contributions.filter { !$0.status.isAssessed }
        let flagged = contributions.filter { $0.status == .flagged }

        if !unavailable.isEmpty {
            let names = unavailable.map { catalog.wording(for: $0.analyzerID).name }
            let opening = confidence.isInconclusive ? "No check could examine this \(subject.noun)" : "Not every check could examine this \(subject.noun)"
            result.append("\(opening): \(Self.unavailableBreakdown(unavailable, noun: subject.noun)). They count neither for nor against it (\(RegionDescriber.joined(names))).")
        }

        let assessed = confidence.assessedDetectors
        if assessed > 0, assessed * 2 < confidence.totalDetectors {
            result.append("Only \(assessed) of \(confidence.totalDetectors) checks could examine this \(subject.noun), so the result rests on less evidence than usual.")
        }

        if !flagged.isEmpty, flagged.allSatisfy({ $0.reliability <= Self.falsePositiveProneReliability }) {
            let wordings = flagged.map { catalog.wording(for: $0.analyzerID) }
            let names = RegionDescriber.joined(wordings.map(\.name))
            let caveats = wordings.map(\.caveat).joined(separator: " ")
            result.append("Everything flagged comes from \(names), which \(flagged.count == 1 ? "often flags" : "often flag") \(subject.untouched) too, so it counts for less. \(caveats) Treat it as a reason to look closer, not as proof.")
        } else if flagged.count == 1, let only = flagged.first {
            result.append("Only one check found anything. \(catalog.wording(for: only.analyzerID).caveat)")
        }

        if flagged.isEmpty, !confidence.isInconclusive {
            result.append("No check found anything, but that isn't proof the \(subject.noun) is untouched: a careful edit can avoid every one of these checks.")
        }

        result.append("These are statistical signals, not proof. Weigh them together with where the \(subject.noun) came from and what it shows.")
        return result
    }

    /// "2 don't apply to this kind of image, 1 couldn't reach a reliable
    /// answer, and 1 couldn't run".
    static func unavailableBreakdown(_ unavailable: [DetectorContribution], noun: String = "image") -> String {
        let notApplicable = unavailable.filter { $0.status == .notApplicable }.count
        let notAssessed = unavailable.filter { $0.status == .notAssessed }.count
        let failed = unavailable.filter { $0.status == .failed }.count
        var parts: [String] = []
        if notApplicable > 0 {
            parts.append("\(notApplicable) \(plural(notApplicable, "doesn't", "don't")) apply to this kind of \(noun)")
        }
        if notAssessed > 0 {
            parts.append("\(notAssessed) couldn't reach a reliable answer (for example, the \(noun) is too small, flat, or overexposed for \(plural(notAssessed, "it", "them")))")
        }
        if failed > 0 {
            parts.append("\(failed) couldn't run on this file")
        }
        return RegionDescriber.joined(parts)
    }

    // MARK: - Walkthrough

    /// Every check in run order: what it looks for, and what it concluded.
    func walkthrough(findings: [AnalyzerFinding], confidence: CalibratedConfidence, imageSize: ImageSize?) -> [ReportExplanation.DetectorExplanation] {
        zip(findings, confidence.contributions).map { finding, contribution in
            let wording = catalog.wording(for: finding.analyzerID)
            let result: String
            switch contribution.status {
            case .flagged:
                let strength = Self.strengthWord(contribution.normalizedStrength)
                let numbers = "\(Self.formatted(contribution.rawScore))/100 on its own scale, counted as \(Self.formatted(contribution.evidence * 100))/100 after weighting"
                let regions = catalog.profile(for: finding.analyzerID).localizes ? Self.regions(of: finding) : []
                let times = Self.timeRanges(of: finding)
                let when = times.isEmpty ? "" : " When: \(TimeRangeDescriber.list(times, limit: Self.fullTimeRangeLimit))."
                let place = regions.isEmpty ? "" : " Where: \(RegionDescriber.list(regions, in: imageSize, limit: Self.fullRegionLimit))."
                result = "Result: a \(strength) signal (\(numbers)). \(wording.flagMeaning)\(when)\(place)"
            case .clean:
                result = "Result: nothing unusual found."
            case .notApplicable:
                result = "Result: doesn't apply to this \(subject.noun). \(finding.summary)"
            case .notAssessed:
                result = "Result: couldn't reach a reliable answer. \(finding.summary)"
            case .failed:
                result = "Result: couldn't run. \(Self.failureReason(finding.summary))"
            }
            return ReportExplanation.DetectorExplanation(
                analyzerID: finding.analyzerID,
                name: wording.name,
                status: contribution.status,
                text: "\(Self.capitalized(wording.name)) \(wording.looksFor). \(result)"
            )
        }
    }

    /// The reason after the engine's "Could not run <name>: " prefix.
    static func failureReason(_ summary: String) -> String {
        guard summary.hasPrefix("Could not run"), let colon = summary.firstIndex(of: ":") else { return summary }
        let reason = summary[summary.index(after: colon)...].trimmingWhitespace()
        return reason.isEmpty ? summary : capitalized(reason)
    }

    // MARK: - Technical appendix

    /// Every check's raw numbers, in run order, at every verbosity: its
    /// own score and summary, and each calibration step applied to it.
    func technicalAppendix(findings: [AnalyzerFinding], confidence: CalibratedConfidence) -> [ReportExplanation.AppendixEntry] {
        zip(findings, confidence.contributions).map { finding, contribution in
            ReportExplanation.AppendixEntry(
                analyzerID: finding.analyzerID,
                name: catalog.wording(for: finding.analyzerID).name,
                status: contribution.status,
                rawScore: contribution.rawScore,
                normalizedStrength: contribution.normalizedStrength,
                reliability: contribution.reliability,
                evidence: contribution.evidence,
                summary: finding.summary
            )
        }
    }

    // MARK: - Helpers

    static func plural(_ count: Int, _ singular: String, _ plural: String) -> String {
        count == 1 ? singular : plural
    }

    /// `85.5` as "85.5", `40.0` as "40".
    static func formatted(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(rounded)
    }

    /// `text` with its first letter capitalized.
    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
