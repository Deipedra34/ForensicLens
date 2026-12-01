import Foundation
import ForensicLens

/// Renders an `AudioReport` as plain text (also valid Markdown), in the
/// same layout as photo and video reports: what was analyzed, the scores,
/// the plain-language explanation, the timeline, then the technical details.
public enum AudioReportTextRenderer {
    public static func render(_ audio: AudioReport) -> String {
        ReportTextRenderer.render(
            audio.report,
            subject: .audio,
            title: "ForensicLens Audio Report",
            context: context(audio),
            sections: [VideoReportTextRenderer.timeline(audio.timeline, noun: "recording"), measurements(audio.audio)]
        )
    }

    /// What was analyzed and how.
    static func context(_ audio: AudioReport) -> [String] {
        let container = audio.container?.displayName ?? audio.audio.metadata.formatName
        var lines = ["File: \(audio.file) (\(container); \(streamDescription(audio.audio.metadata)))"]
        if let encoder = audio.audio.metadata.encoderTag {
            lines.append("Tags: encoder \"\(encoder)\"")
        }
        lines += decoding(audio.audio)
        if let decoder = audio.decoder {
            lines.append("Decoded with: \(decoder)")
        }
        return lines
    }

    /// "aac, 48000 Hz, 2 channels, 128 kbit/s, 12.0 s".
    static func streamDescription(_ metadata: AudioMetadata) -> String {
        var parts = [metadata.codec, "\(metadata.sampleRate) Hz", "\(metadata.channels) channel\(metadata.channels == 1 ? "" : "s")"]
        if let bitRate = metadata.bitRate {
            parts.append("\(Int((Double(bitRate) / 1000).rounded())) kbit/s")
        }
        if let duration = metadata.duration {
            parts.append(TimeRangeDescriber.timestamp(duration))
        }
        return parts.joined(separator: ", ")
    }

    /// How much was decoded, at what rate, and anything the decoder said.
    static func decoding(_ audio: AudioTrackAnalysis) -> [String] {
        var analyzed = "Analyzed \(TimeRangeDescriber.timestamp(audio.analyzedDuration)) at \(audio.analysisSampleRate) Hz, mixed to mono"
        if audio.truncated {
            analyzed += " (only the start of the track: see audio.maximumDuration)"
        }
        var lines = [analyzed]
        if let messages = audio.decoderMessages {
            lines.append("Decoder reported: \(messages.split(whereSeparator: \.isNewline).prefix(3).joined(separator: " / "))")
        }
        return lines
    }

    /// What the checks measured across the whole track.
    static func measurements(_ audio: AudioTrackAnalysis) -> [String] {
        var parts: [String] = []
        if let floor = audio.noiseFloor {
            parts.append(String(format: "background noise floor about %.1f dBFS", floor))
        }
        if audio.findings.contains(where: { $0.analyzerID == "audiocodec" }) {
            parts.append(audio.bandwidthCutoff.map { String(format: "bandwidth up to %.1f kHz", $0 / 1000) } ?? "full bandwidth")
        }
        if let bitrate = audio.measuredBitrate {
            parts.append("\(Int((bitrate / 1000).rounded())) kbit/s measured from the packets")
        }
        guard !parts.isEmpty else { return [] }
        return ["Audio measurements: \(parts.joined(separator: "; "))."]
    }
}
