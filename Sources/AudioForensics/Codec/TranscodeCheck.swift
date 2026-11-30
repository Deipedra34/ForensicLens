/// A track whose bandwidth is narrower than its own format would leave.
public struct TranscodeFinding: Sendable, Equatable, Codable {
    /// The cutoff measured across the track, in Hz.
    public let measuredCutoff: Double
    /// The lowest cutoff the track's codec and bitrate normally leave, in
    /// Hz, or `nil` for a lossless codec (which leaves none).
    public let expectedCutoff: Double?
    public let weight: Double
}

/// Whether a whole track was encoded before it was encoded as it is now.
///
/// The audio counterpart of double JPEG compression: encoding is lossy
/// once, and the first encode's bandwidth survives every later one. A
/// lossy encoder at a given bitrate keeps at least a known bandwidth (LAME
/// MP3 at 128 kbit/s keeps about 16-17 kHz; AAC at 64 kbit/s per channel
/// about 14-16 kHz), so a 256 kbit/s MP3 that stops at 11 kHz was most
/// likely made from a 64 kbit/s file -- re-encoded after an edit, or passed
/// off as higher quality than it is. A lossless file (WAV, FLAC, ALAC) has
/// no cutoff of its own, so a sharp one well below what microphones and
/// converters leave (about 20 kHz) means its audio was lossy-encoded before.
///
/// The bitrate table is deliberately conservative (lower than what common
/// encoders keep), and the measured cutoff has to fall `margin` Hz below
/// it, so only clear cases count. What doesn't transfer from JPEG: there's
/// no quantization-table history to read back from the decoded samples,
/// because audio codecs adapt their quantization frame by frame; the
/// bandwidth is the one trace that reliably survives.
public enum TranscodeCheck {
    /// How far below the expected cutoff the measured one must be (Hz).
    public static let margin = 1500.0
    /// For a lossless codec, a cutoff below this (Hz) points to an earlier lossy encode.
    public static let losslessCutoffLimit = 16_000.0

    public static let losslessCodecs: Set<String> = [
        "flac", "alac", "wavpack", "ape", "tta", "mlp", "truehd",
        "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be", "pcm_s32le", "pcm_s32be", "pcm_f32le", "pcm_f32be",
        "pcm_f64le", "pcm_u8", "pcm_s8",
    ]

    /// The lowest cutoff (Hz) an encoder normally leaves for `codec` at
    /// `bitrate` bits per second over `channels` channels, or `nil` when
    /// there's no reliable expectation (an unknown codec, or a bitrate too
    /// low to say).
    public static func expectedMinimumCutoff(codec: String, bitrate: Int, channels: Int, sampleRate: Int) -> Double? {
        let kilobits = Double(bitrate) / 1000
        let perChannel = kilobits / Double(max(1, channels))
        let expected: Double?
        switch codec.lowercased() {
        case "mp3", "mp3float", "mp3adu":
            // Total bitrate; joint stereo shares it between the channels.
            let total = channels == 1 ? kilobits * 2 : kilobits
            switch total {
            case 256...: expected = 18_000
            case 192..<256: expected = 17_000
            case 160..<192: expected = 16_000
            case 128..<160: expected = 15_000
            case 96..<128: expected = 13_000
            case 64..<96: expected = 10_000
            default: expected = nil
            }
        case "aac", "aac_latm", "aac_fixed":
            switch perChannel {
            case 96...: expected = 16_000
            case 64..<96: expected = 14_000
            case 48..<64: expected = 11_000
            case 32..<48: expected = 8_000
            default: expected = nil
            }
        default:
            expected = nil
        }
        // Nothing can be kept above half the sample rate.
        return expected.map { min($0, Double(sampleRate) / 2 - 1000) }
    }

    /// The finding for a track coded as `codec` at `bitrate` (bits per
    /// second, 0 if unknown) whose measured usual cutoff is
    /// `baselineCutoff` (`nil` for full band), or `nil` if nothing's off.
    public static func check(baselineCutoff: Double?, codec: String, bitrate: Int, channels: Int, sampleRate: Int) -> TranscodeFinding? {
        guard let measured = baselineCutoff else { return nil }
        if losslessCodecs.contains(codec.lowercased()) {
            guard measured < losslessCutoffLimit else { return nil }
            return TranscodeFinding(measuredCutoff: measured, expectedCutoff: nil, weight: 45)
        }
        guard bitrate > 0, let expected = expectedMinimumCutoff(codec: codec, bitrate: bitrate, channels: channels, sampleRate: sampleRate),
              measured < expected - margin else { return nil }
        return TranscodeFinding(measuredCutoff: measured, expectedCutoff: expected, weight: 40)
    }
}
