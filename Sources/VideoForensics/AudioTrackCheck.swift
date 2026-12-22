import ForensicLens
import AudioForensics

/// A check run on a decoded audio track, after the built-in audio checks --
/// a plugin detector, for one. It sees the same mono samples they do, and
/// its finding joins theirs on the timeline and in the confidence.
public protocol AudioTrackCheck: Sendable {
    /// A stable identifier, unique among all checks.
    var identifier: String { get }

    /// The finding for `signal`, the decoded track described by `metadata`.
    /// A check that can't judge the track says so in the finding rather
    /// than throwing.
    func analyze(_ signal: AudioSignal, metadata: AudioMetadata) -> AnalyzerFinding
}
