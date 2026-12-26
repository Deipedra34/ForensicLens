// Reading a report. Images, videos and recordings have different reports
// with the same findings inside; the rest of the dashboard only sees this.

/// The findings, narrative and timeline of any report, matched up with the
/// detector names and statuses in the file's `summary`.
export function readReport(raw, summary) {
  const inner = raw.report ?? raw;
  const findings = new Map((inner.findings ?? []).map((finding) => [finding.analyzerID, finding]));
  return {
    explanation: inner.explanation ?? null,
    verdict: inner.confidence?.verdict ?? inner.verdict,
    suspicionScore: inner.overallScore,
    assessed: inner.confidence?.assessedDetectors,
    total: inner.confidence?.totalDetectors,
    // Set for video and audio only.
    timeline: raw.timeline ?? null,
    audioSkipped: raw.audioSkipped ?? null,
    detectors: summary.detectors.map((detector) => {
      const finding = findings.get(detector.id);
      const indicators = finding?.indicators ?? [];
      return {
        ...detector,
        text: finding?.summary ?? "",
        indicators,
        regions: distinct(indicators.flatMap((indicator) => indicator.regions ?? [])),
        timeRanges: distinct(indicators.flatMap((indicator) => indicator.timeRanges ?? [])),
      };
    }),
  };
}

function distinct(values) {
  return [...new Map(values.map((value) => [JSON.stringify(value), value])).values()];
}
