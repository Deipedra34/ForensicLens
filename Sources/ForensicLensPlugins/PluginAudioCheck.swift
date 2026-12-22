import Foundation
import ForensicLens
import AudioForensics
import VideoForensics
import ForensicLensPluginAPI

/// A plugin detector as an audio check, run on the decoded audio track of
/// an audio file or a video after the built-in audio checks.
///
/// The plugin gets the same mono samples the built-in checks see, plus the
/// stream's codec, sample rate and channel count as metadata. Time ranges in
/// its finding place it on the report's timeline.
public struct PluginAudioCheck: AudioTrackCheck {
    public let detector: LoadedDetector
    let caller: PluginCaller

    public var identifier: String { detector.identifier }

    public func analyze(_ signal: AudioSignal, metadata: AudioMetadata) -> AnalyzerFinding {
        guard !signal.samples.isEmpty else {
            return .clean(analyzerID: identifier, summary: "\(detector.wording.name) needs decoded audio, and this track has none; not applicable.")
        }
        var details: [String: String] = [
            "format": metadata.formatName,
            "codec": metadata.codec,
            "channels": String(metadata.channels),
            "originalSampleRate": String(metadata.sampleRate)
        ]
        if let bitRate = metadata.bitRate {
            details["bitRate"] = String(bitRate)
        }
        if let encoder = metadata.encoderTag {
            details["encoder"] = encoder
        }
        let input = PluginInput(kind: .audio, audio: PluginAudio(sampleRate: signal.sampleRate, samples: signal.samples), metadata: details)
        return caller.finding(detector, input: input)
    }
}

extension PluginSet {
    /// The enabled audio detectors, as checks for `AudioTrackAnalyzer`.
    public func audioChecks() -> [any AudioTrackCheck] {
        let caller = self.caller
        return detectors(for: .audio).map { PluginAudioCheck(detector: $0, caller: caller) }
    }
}
