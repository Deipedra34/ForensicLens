/// A place where a recording's waveform breaks: a likely splice point.
public struct AudioDiscontinuity: Sendable, Equatable, Codable {
    /// When, in seconds from the start of the track.
    public let time: Double
    public let sample: Int
    /// How abrupt the jump is (see `WaveformJump`).
    public let sharpness: Double
    public let backgroundRatio: Double
    /// Level after minus level before, in dB, over `contextDuration` on
    /// either side.
    public let levelChange: Double
    /// How much the spectral envelope's shape changes across the point, in
    /// dB (root-mean-square over the bands, after removing the overall level
    /// change).
    public let envelopeChange: Double
    /// How suspicious this alone is, 0 to 100.
    public let weight: Double
}

/// The result of `WaveformDiscontinuityDetector.analyze`.
public struct WaveformDiscontinuityResult: Sendable, Equatable {
    /// The discontinuities found, strongest first (at most `maximumReported`).
    public let discontinuities: [AudioDiscontinuity]
    /// How many were found before keeping the strongest.
    public let totalFound: Int
    /// The envelope change between neighboring stretches anywhere in the
    /// track, in dB: what the change at a discontinuity is compared with.
    public let typicalEnvelopeChange: Double
    /// Why the track couldn't be judged, if it couldn't.
    public let notAssessedReason: String?
}

/// Detects splice points in a recording from its waveform.
///
/// It looks at three things around each instantaneous jump
/// (`WaveformJumps`):
/// - **Amplitude and phase**: the jump itself. A cut without a crossfade
///   steps the waveform in a single sample; a continuous recording never does.
/// - **Level**: the loudness `contextDuration` before and after. Material
///   from another recording is rarely at the same level.
/// - **Spectral envelope**: the shape of the spectrum before and after,
///   compared with how much it changes between neighboring stretches
///   anywhere else in the track. Another room, microphone, or voice has
///   another envelope.
///
/// The jump alone carries a moderate weight (40); a level change of at
/// least `levelChangeThreshold` dB and an envelope change well above the
/// track's own typical change each add to it (up to 85). A single click or
/// a dropped sample shows up as a weaker event; a cut between two
/// different recordings as a strong one.
public enum WaveformDiscontinuityDetector {
    public static let defaultThreshold = 12.0
    /// Seconds compared on either side of a jump.
    public static let contextDuration = 0.2
    /// Seconds left out right at the jump.
    public static let guardDuration = 0.005
    /// A level change at least this large (dB) counts.
    public static let levelChangeThreshold = 6.0
    /// An envelope change at least this large (dB) and at least twice the
    /// track's typical change counts.
    public static let minimumEnvelopeChange = 6.0
    /// Tracks shorter than this (seconds) aren't judged.
    public static let minimumDuration = 1.0
    /// At most this many discontinuities are kept.
    public static let maximumReported = 20
    /// Points sampled across the track for its typical envelope change.
    static let referencePoints = 24

    public static func analyze(_ signal: AudioSignal, threshold: Double = defaultThreshold) -> WaveformDiscontinuityResult {
        guard signal.duration >= minimumDuration else {
            return WaveformDiscontinuityResult(discontinuities: [], totalFound: 0, typicalEnvelopeChange: 0, notAssessedReason: "the track is shorter than \(Int(minimumDuration)) s")
        }
        guard signal.level(0..<signal.samples.count) > -100 else {
            return WaveformDiscontinuityResult(discontinuities: [], totalFound: 0, typicalEnvelopeChange: 0, notAssessedReason: "the track is silent")
        }
        let scan = WaveformJumps.scan(signal, threshold: threshold)
        guard !scan.saturated else {
            return WaveformDiscontinuityResult(discontinuities: [], totalFound: 0, typicalEnvelopeChange: 0,
                                               notAssessedReason: "the track is full of sharp transients (clipping, crackle, or dense percussion), so splice points can't be told apart from them")
        }

        let context = max(1, Int(contextDuration * Double(signal.sampleRate)))
        let guardSamples = max(1, Int(guardDuration * Double(signal.sampleRate)))
        let typical = typicalEnvelopeChange(signal, context: context, guardSamples: guardSamples)

        var found: [AudioDiscontinuity] = []
        for jump in scan.jumps {
            let before = (jump.sample - context)..<(jump.sample - guardSamples)
            let after = (jump.sample + guardSamples)..<(jump.sample + context)
            let levelChange = signal.level(after) - signal.level(before)
            let envelope = envelopeChange(signal, before: before, after: after) ?? 0

            var weight = 40.0
            if abs(levelChange) >= levelChangeThreshold { weight += 20 }
            if envelope >= max(minimumEnvelopeChange, 2 * typical) { weight += 20 }
            if jump.sharpness >= 4 * threshold { weight += 5 }
            found.append(AudioDiscontinuity(
                time: signal.time(ofSample: jump.sample), sample: jump.sample, sharpness: jump.sharpness, backgroundRatio: jump.backgroundRatio,
                levelChange: levelChange, envelopeChange: envelope, weight: min(85, weight)
            ))
        }
        let strongest = found.sorted { lhs, rhs in
            if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
            return lhs.time < rhs.time
        }
        return WaveformDiscontinuityResult(discontinuities: Array(strongest.prefix(maximumReported)), totalFound: found.count,
                                           typicalEnvelopeChange: typical, notAssessedReason: nil)
    }

    /// How much the spectral envelope's shape differs between `before` and
    /// `after`, in dB, or `nil` if either is too short to measure (at the
    /// very start or end of the track).
    static func envelopeChange(_ signal: AudioSignal, before: Range<Int>, after: Range<Int>) -> Double? {
        let size = fftSize(forContext: min(before.count, after.count))
        guard size >= 256,
              let first = Spectrum.averagePower(signal, range: before, size: size, maximumFrames: 4),
              let second = Spectrum.averagePower(signal, range: after, size: size, maximumFrames: 4) else { return nil }
        let a = Spectrum.bandLevels(first, size: size, sampleRate: signal.sampleRate)
        let b = Spectrum.bandLevels(second, size: size, sampleRate: signal.sampleRate)
        return shapeDistance(a, b)
    }

    /// The root-mean-square difference between two envelopes after removing
    /// their mean difference (so a pure loudness change scores 0).
    static func shapeDistance(_ a: [Double], _ b: [Double]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        let differences = zip(a, b).map { $0 - $1 }
        let mean = differences.reduce(0, +) / Double(differences.count)
        let energy = differences.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        return (energy / Double(differences.count)).squareRoot()
    }

    /// The median envelope change between neighboring stretches at evenly
    /// spaced points across the track, at least 1 dB.
    static func typicalEnvelopeChange(_ signal: AudioSignal, context: Int, guardSamples: Int) -> Double {
        let count = signal.samples.count
        guard count > 2 * context else { return 1 }
        var changes: [Double] = []
        for point in 1...referencePoints {
            let center = context + (count - 2 * context) * point / (referencePoints + 1)
            let before = (center - context)..<(center - guardSamples)
            let after = (center + guardSamples)..<(center + context)
            if let change = envelopeChange(signal, before: before, after: after) {
                changes.append(change)
            }
        }
        return max(1, WaveformJumps.median(changes))
    }

    /// The largest power of two up to 2048 that fits twice in `context` samples.
    static func fftSize(forContext context: Int) -> Int {
        var size = 2048
        while size > 1, size * 2 > context { size /= 2 }
        return size
    }
}
