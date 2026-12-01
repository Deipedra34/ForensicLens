import Foundation
import ForensicLens

/// Renders a `VideoReport` as plain text (also valid Markdown), in the same
/// layout as a photo's report: what was analyzed, the scores, the
/// plain-language explanation, then the timeline, the sampled frames, the
/// encoding structure, the audio track, and the technical details.
public enum VideoReportTextRenderer {
    public static func render(_ video: VideoReport) -> String {
        ReportTextRenderer.render(
            video.report,
            subject: .video,
            title: "ForensicLens Video Report",
            context: context(video),
            sections: [timeline(video.timeline), frames(video.timeline), encoding(video.encoding), audioTrack(video.audio, skipped: video.audioSkipped)]
        )
    }

    /// The audio track: what it is and what its checks measured.
    static func audioTrack(_ audio: AudioTrackAnalysis?, skipped: String?) -> [String] {
        if let skipped {
            return ["Audio track: skipped, it could not be decoded (\(skipped))."]
        }
        guard let audio else { return [] }
        return ["Audio track: \(AudioReportTextRenderer.streamDescription(audio.metadata))."] + AudioReportTextRenderer.measurements(audio)
    }

    /// What was analyzed and how.
    static func context(_ video: VideoReport) -> [String] {
        let metadata = video.metadata
        var stream = [metadata.codec + (metadata.profile.map { " \($0)" } ?? ""), "\(metadata.width)x\(metadata.height)"]
        if let rate = metadata.frameRate { stream.append("\(String(format: "%.3g", rate)) fps") }
        if let duration = metadata.duration { stream.append(TimeRangeDescriber.timestamp(duration)) }
        let container = video.container?.displayName ?? metadata.formatName
        var lines = ["File: \(video.file) (\(container); \(stream.joined(separator: ", ")))"]
        var tags: [String] = []
        if let encoder = metadata.encoderTag { tags.append("encoder \"\(encoder)\"") }
        if let created = metadata.creationTime { tags.append("created \(created)") }
        if !tags.isEmpty { lines.append("Tags: \(tags.joined(separator: ", "))") }

        let sampling = video.sampling
        var sampled = "Sampled \(sampling.analyzedFrames) of \(sampling.totalFrames) frames (\(sampling.rule))"
        if sampling.analyzedFrames < sampling.plannedFrames {
            sampled += ", \(sampling.plannedFrames - sampling.analyzedFrames) planned frames could not be decoded"
        }
        if sampling.frameWidth != metadata.width || sampling.frameHeight != metadata.height {
            sampled += ", analyzed at \(sampling.frameWidth)x\(sampling.frameHeight)"
        }
        lines.append(sampled)
        if let messages = sampling.decoderMessages {
            lines.append("Decoder reported: \(messages.split(whereSeparator: \.isNewline).prefix(3).joined(separator: " / "))")
        }
        if let decoder = video.decoder { lines.append("Decoded with: \(decoder)") }
        return lines
    }

    /// The flagged stretches, in order.
    static func timeline(_ timeline: VideoTimeline, noun: String = "video") -> [String] {
        var lines = ["Timeline", "--------"]
        guard !timeline.segments.isEmpty else {
            return lines + ["No check flagged any part of the \(noun) (\(TimeRangeDescriber.timestamp(timeline.duration)) long)."]
        }
        for segment in timeline.segments {
            lines.append("\(capitalized(TimeRangeDescriber.describe(segment.timeRange))): \(segment.analyzerIDs.joined(separator: ", ")) (peak \(Int(segment.peakScore.rounded()))/100)")
            lines += segment.observations.map { "  - \($0)" }
        }
        return lines
    }

    /// One line per sampled frame.
    static func frames(_ timeline: VideoTimeline) -> [String] {
        guard !timeline.samples.isEmpty else { return [] }
        var lines = ["Sampled frames:"]
        for sample in timeline.samples {
            let time = TimeRangeDescriber.timestamp(sample.time).padding(toLength: 8, withPad: " ", startingAt: 0)
            let frame = "frame \(sample.frameNumber)".padding(toLength: 12, withPad: " ", startingAt: 0)
            let flagged = sample.flaggedAnalyzers.isEmpty ? "" : "  flagged by \(sample.flaggedAnalyzers.joined(separator: ", "))"
            lines.append("  \(time) \(frame) score \(Int(sample.overallScore.rounded()))/100\(flagged)")
        }
        return lines
    }

    static func encoding(_ summary: GOPSummary?) -> [String] {
        guard let summary else { return [] }
        return ["Encoding structure: \(GOPFinding.structureDescription(summary))."]
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
