import ForensicLens

/// Calibration profiles and narrative wording for the audio checks.
///
/// Each reads a different trace, so agreement between them -- or with a
/// video check on the same stretch -- counts as independent: the waveform
/// (`audioWaveform`), the background noise (`audioNoise`), and the codec's
/// re-encoding traces (`compressionHistory`, the family the JPEG
/// re-compression checks belong to). All three are supporting signals,
/// weighted accordingly: each has innocent explanations that are common in
/// real recordings.
public enum AudioDetectors {
    public static let profiles: [DetectorProfile] = [
        DetectorProfile(
            analyzerID: AudioFindings.spliceID, family: .audioWaveform, scoreCeiling: 90, localizes: false, reliability: 0.5,
            reliabilityNote: "Clicks, dropouts, and digital glitches in an unedited recording break the waveform too; a crossfaded edit doesn't break it at all."
        ),
        DetectorProfile(
            analyzerID: AudioFindings.codecID, family: .compressionHistory, scoreCeiling: 90, localizes: false, reliability: 0.55,
            reliabilityNote: "Passages with little high-frequency content, variable-bitrate encoders, and platform re-encodes blur the codec's traces."
        ),
        DetectorProfile(
            analyzerID: AudioFindings.noiseID, family: .audioNoise, scoreCeiling: 90, localizes: false, reliability: 0.4,
            reliabilityNote: "The background changes naturally when the recorder moves, the room or device changes, or noise reduction kicks in."
        ),
    ]

    public static let wordings: [DetectorWording] = [
        DetectorWording(
            analyzerID: AudioFindings.spliceID,
            name: "the waveform continuity check",
            looksFor: "looks for places where the audio waveform jumps within a single sample, as it does where two recordings are cut together",
            flagMeaning: "The waveform breaks abruptly at some point, which is what joining two pieces of audio without a crossfade leaves.",
            caveat: "Clicks, dropouts, and digital glitches break the waveform without any editing, and a crossfaded edit leaves no break."
        ),
        DetectorWording(
            analyzerID: AudioFindings.codecID,
            name: "the audio codec check",
            looksFor: "compares the bandwidth and bitrate the audio encoder left across the track, and whether the track was encoded before",
            flagMeaning: "Part of the track, or all of it, carries the traces of a different or earlier encode, as material taken from another file or re-encoded after an edit does.",
            caveat: "Quiet passages with little high-frequency content, variable-bitrate encoding, and re-encoding by an app or platform can produce the same traces."
        ),
        DetectorWording(
            analyzerID: AudioFindings.noiseID,
            name: "the background-noise check",
            looksFor: "compares the background noise (room tone and hiss) between the quiet moments across the track",
            flagMeaning: "Part of the track has a noticeably different background noise from the rest, as audio from another recording does.",
            caveat: "The background changes naturally when the recorder moves or a different room, device, or noise reduction comes into play."
        ),
    ]

    /// The built-in catalog plus the audio checks.
    public static let catalog = DetectorCatalog.builtIn.adding(profiles: profiles, wordings: wordings)
}
