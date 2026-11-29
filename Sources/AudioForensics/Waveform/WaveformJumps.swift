/// One instantaneous jump in a waveform: a place where the signal changes
/// direction far more abruptly than anything around it.
public struct WaveformJump: Sendable, Equatable {
    /// The sample the jump lands on.
    public let sample: Int
    /// Size of the jump: the absolute second difference at that sample.
    public let magnitude: Double
    /// How many times larger than the waveform's typical second difference
    /// over the surrounding second.
    public let backgroundRatio: Double
    /// How many times larger than the median second difference within a few
    /// milliseconds of it -- high for a single-sample step, low for a
    /// natural attack that builds over several milliseconds.
    public let sharpness: Double
}

/// The result of `WaveformJumps.scan`.
public struct WaveformJumpScan: Sendable, Equatable {
    public let jumps: [WaveformJump]
    /// The track had more candidate jumps than `WaveformJumps.maximumCandidates`
    /// (constant crackle, clipping, or dense percussion), so the scan
    /// stopped early and its result can't be relied on.
    public let saturated: Bool
}

/// Finds instantaneous discontinuities in a waveform.
///
/// A continuous recording changes smoothly from one sample to the next:
/// even a loud, sudden sound builds up over a few milliseconds. Cutting two
/// pieces of audio together without a crossfade joins them at whatever
/// values they had, so the waveform steps -- a jump in amplitude and a
/// break in phase in a single sample. The second difference
/// `x[n] - 2x[n-1] + x[n-2]` (the waveform's curvature) turns that step into
/// an isolated spike.
///
/// A sample counts as a jump when its second difference is at least
/// `threshold` times both
/// - the typical second difference over the surrounding second (it stands
///   out from the recording's background), and
/// - the median within a few milliseconds of it (it's a single-sample event,
///   not a natural attack, which raises its whole neighborhood).
///
/// Jumps within `mergeWindow` of each other are one event (a step spikes on
/// two consecutive samples). With white noise, the largest second
/// difference in a second of audio is about six times the typical one, so
/// the default threshold of 12 leaves a wide margin for ordinary noise.
public enum WaveformJumps {
    /// Frames the background level is measured in.
    public static let frameDuration = 0.01
    /// The background of a frame is the median over this many seconds on
    /// either side.
    public static let backgroundSpan = 0.5
    /// Half-width of the neighborhood sharpness is measured against.
    public static let neighborhood = 0.005
    /// Jumps closer than this are one event.
    public static let mergeWindow = 0.05
    /// A floor for the background, about -80 dBFS of curvature, so near
    /// digital silence doesn't turn the faintest tick into a jump.
    public static let minimumBackground = 1e-4
    /// The most candidate samples examined before the scan gives up.
    public static let maximumCandidates = 20_000

    /// The jumps in `signal` at `threshold` (see the type's documentation).
    public static func scan(_ signal: AudioSignal, threshold: Double) -> WaveformJumpScan {
        let samples = signal.samples
        guard samples.count >= 3, threshold > 0 else { return WaveformJumpScan(jumps: [], saturated: false) }

        let frameLength = max(1, Int(Double(signal.sampleRate) * frameDuration))
        let background = backgroundLevels(samples, frameLength: frameLength, span: max(1, Int(backgroundSpan / frameDuration)))
        let radius = max(3, Int(Double(signal.sampleRate) * neighborhood))

        var candidates: [WaveformJump] = []
        var examined = 0
        for index in 2..<samples.count {
            let magnitude = abs(secondDifference(samples, index))
            let frame = min(background.count - 1, index / frameLength)
            let level = max(background[frame], minimumBackground)
            guard magnitude >= threshold * level else { continue }
            examined += 1
            if examined > maximumCandidates {
                return WaveformJumpScan(jumps: merged(candidates, window: Int(mergeWindow * Double(signal.sampleRate))), saturated: true)
            }
            let local = localMedian(samples, around: index, radius: radius)
            let sharpness = magnitude / max(local, minimumBackground / 100)
            guard sharpness >= threshold else { continue }
            candidates.append(WaveformJump(sample: index, magnitude: magnitude, backgroundRatio: magnitude / level, sharpness: sharpness))
        }
        return WaveformJumpScan(jumps: merged(candidates, window: Int(mergeWindow * Double(signal.sampleRate))), saturated: false)
    }

    /// The second difference at `index` (which must be at least 2).
    static func secondDifference(_ samples: [Float], _ index: Int) -> Double {
        Double(samples[index]) - 2 * Double(samples[index - 1]) + Double(samples[index - 2])
    }

    /// Each frame's background: the median, over `span` frames on either
    /// side, of the frames' mean absolute second difference.
    static func backgroundLevels(_ samples: [Float], frameLength: Int, span: Int) -> [Double] {
        let frameCount = max(1, (samples.count + frameLength - 1) / frameLength)
        var means = [Double](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let start = max(2, frame * frameLength)
            let end = min(samples.count, (frame + 1) * frameLength)
            guard end > start else { continue }
            var total = 0.0
            for index in start..<end {
                total += abs(secondDifference(samples, index))
            }
            means[frame] = total / Double(end - start)
        }
        var levels = [Double](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let window = Array(means[max(0, frame - span)...min(frameCount - 1, frame + span)])
            levels[frame] = median(window)
        }
        return levels
    }

    /// The median absolute second difference within `radius` samples of
    /// `index`, leaving out the two samples on either side of it (a step
    /// spikes on two consecutive samples).
    static func localMedian(_ samples: [Float], around index: Int, radius: Int) -> Double {
        var values: [Double] = []
        values.reserveCapacity(2 * radius)
        let lower = max(2, index - radius)
        let upper = min(samples.count - 1, index + radius)
        guard upper >= lower else { return 0 }
        for position in lower...upper where abs(position - index) > 2 {
            values.append(abs(secondDifference(samples, position)))
        }
        return median(values)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// The strongest jump of each group closer together than `window` samples.
    static func merged(_ jumps: [WaveformJump], window: Int) -> [WaveformJump] {
        var result: [WaveformJump] = []
        for jump in jumps {
            if let last = result.last, jump.sample - last.sample <= window {
                if jump.magnitude > last.magnitude {
                    result[result.count - 1] = jump
                }
            } else {
                result.append(jump)
            }
        }
        return result
    }
}
