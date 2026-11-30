import ForensicLens

/// What the codec-level checks found in one track.
public struct CodecAnalysis: Sendable, Equatable {
    /// The track's codec, as FFmpeg names it ("mp3", "aac", "pcm_s16le", ...).
    public let codec: String
    /// Whether that codec is lossless (no encoder bandwidth of its own).
    public let lossless: Bool
    public let bandwidth: CodecBandwidthResult
    /// `nil` for lossless or uncompressed audio, where packet sizes say
    /// nothing about an encoder.
    public let bitrate: BitrateConsistencyResult?
    public let transcode: TranscodeFinding?

    public init(codec: String, lossless: Bool, bandwidth: CodecBandwidthResult, bitrate: BitrateConsistencyResult?, transcode: TranscodeFinding?) {
        self.codec = codec
        self.lossless = lossless
        self.bandwidth = bandwidth
        self.bitrate = bitrate
        self.transcode = transcode
    }
}

extension AudioFindings {
    /// The `audiocodec` finding: stretches encoded at another bandwidth or
    /// bitrate, and whether the whole track was encoded before.
    public static func codec(_ analysis: CodecAnalysis) -> AnalyzerFinding {
        var indicators: [Indicator] = []
        let usual = analysis.bandwidth.baselineCutoff.map { "stops at \(kilohertz($0))" } ?? "reaches the full band"

        for segment in analysis.bandwidth.segments {
            let range = TimeRange(start: segment.start, end: segment.end)
            let here = segment.cutoff.map { "stops at \(kilohertz($0))" } ?? "reaches the full band"
            indicators.append(Indicator(
                message: "\(capitalized(TimeRangeDescriber.describe(range))), the audio \(here), where the rest of the track \(usual): this stretch went through an encoder at a different quality setting.",
                weight: segment.weight,
                timeRanges: [range]
            ))
        }
        for segment in analysis.bitrate?.segments ?? [] {
            let range = TimeRange(start: segment.start, end: segment.end)
            let kind = analysis.bitrate?.isConstantBitrate == true ? "constant-bitrate stream" : "stream"
            indicators.append(Indicator(
                message: "\(capitalized(TimeRangeDescriber.describe(range))), the \(kind) is coded at \(kilobits(segment.bitrate)) instead of \(kilobits(segment.baseline)): this stretch was encoded separately.",
                weight: segment.weight,
                timeRanges: [range]
            ))
        }
        if let transcode = analysis.transcode {
            let message: String
            if let expected = transcode.expectedCutoff {
                message = "The whole track stops at \(kilohertz(transcode.measuredCutoff)), but \(analysis.codec) at this bitrate keeps at least \(kilohertz(expected)): it was most likely encoded from a lower-quality file (encoded twice)."
            } else {
                message = "This \(analysis.codec) file is lossless, yet its audio stops sharply at \(kilohertz(transcode.measuredCutoff)): it was encoded with a lossy codec before."
            }
            indicators.append(Indicator(message: message, weight: transcode.weight))
        }

        let weights = indicators.map(\.weight)
        if weights.isEmpty {
            let bandwidthReason = analysis.bandwidth.notAssessedReason
            let bitrateReason = analysis.bitrate?.notAssessedReason
            if let reason = bandwidthReason, analysis.bitrate == nil || bitrateReason != nil {
                return AnalyzerFinding(analyzerID: codecID, score: 0, summary: "Codec analysis not assessed: \(reason).", indicators: [])
            }
            var notes = [Indicator(message: "Bandwidth: the audio \(usual) throughout.", weight: 0)]
            if let bitrate = analysis.bitrate, bitrate.notAssessedReason == nil {
                notes.append(Indicator(message: "Bitrate: \(kilobits(bitrate.baseline))\(bitrate.isConstantBitrate ? ", constant" : ", variable") throughout.", weight: 0))
            }
            return AnalyzerFinding(analyzerID: codecID, score: 0,
                                   summary: "The track looks encoded in one pass: its bandwidth\(analysis.bitrate == nil ? "" : " and bitrate") stay the same throughout.",
                                   indicators: notes)
        }
        let count = indicators.count
        return AnalyzerFinding(
            analyzerID: codecID,
            score: combined(weights),
            summary: "Found \(count) sign\(count == 1 ? "" : "s") of re-encoding in the \(analysis.codec) track.",
            indicators: indicators
        )
    }

    static func kilobits(_ bitsPerSecond: Double) -> String {
        "\(Int((bitsPerSecond / 1000).rounded())) kbit/s"
    }
}
