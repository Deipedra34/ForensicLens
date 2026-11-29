/// The bandwidth measured in one window of a track.
public struct BandwidthWindow: Sendable, Equatable, Codable {
    /// Start and end, in seconds.
    public let start: Double
    public let end: Double
    /// Whether the window had enough sound, high enough up the spectrum, to
    /// measure a bandwidth at all.
    public let assessable: Bool
    /// The frequency (Hz) of a sharp low-pass cutoff -- the kind a lossy
    /// encoder or a resampler leaves -- or `nil` when the spectrum runs on
    /// with no such edge.
    public let cutoff: Double?
}

/// A stretch whose bandwidth differs from the rest of the track.
public struct CodecBandwidthSegment: Sendable, Equatable, Codable {
    public let start: Double
    public let end: Double
    /// The stretch's cutoff and the track's usual one, in Hz; `nil` means
    /// no cutoff (the full band up to half the sample rate).
    public let cutoff: Double?
    public let baselineCutoff: Double?
    /// How suspicious this alone is, 0 to 100.
    public let weight: Double
}

/// The result of `CodecBandwidthAnalysis.analyze`.
public struct CodecBandwidthResult: Sendable, Equatable {
    public let windows: [BandwidthWindow]
    /// The track's usual cutoff (Hz), `nil` for a full-band track.
    public let baselineCutoff: Double?
    public let segments: [CodecBandwidthSegment]
    public let notAssessedReason: String?
}

/// Finds stretches of a track that were encoded differently from the rest,
/// from the bandwidth a lossy encoder leaves behind.
///
/// MP3, AAC, and other perceptual encoders discard everything above a
/// cutoff frequency chosen from the bitrate: about 16 kHz for 128 kbit/s
/// MP3, 11 kHz at 64, lower still for voice settings. That leaves a sharp
/// edge in the spectrum. A segment encoded at another bitrate or with
/// another encoder -- or taken from a lossy file and pasted into a
/// lossless recording -- has its edge somewhere else, or has one where the
/// rest has none, and decoding and re-encoding the whole track doesn't
/// erase that: a later encode can only cut lower, never restore what an
/// earlier one removed.
///
/// That's the audio counterpart of the JPEG ghost check: there, each
/// region's earlier JPEG quality shows as the quality it agrees with best;
/// here, each stretch's earlier encode shows as the bandwidth it kept. What
/// doesn't carry over is the block grid: JPEG ghosts rely on an aligned
/// 8x8 DCT grid, while audio codecs use overlapping, adaptively switched
/// transform windows, so this works on the spectrum's edge instead of on
/// per-coefficient quantization.
///
/// Each `windowDuration` window's averaged spectrum is reduced to levels in
/// 250 Hz bands. A cutoff is the highest band edge where the level drops by
/// at least `minimumDrop` dB from the kilohertz below it to the kilohertz
/// above it and never comes back above that. Windows too quiet, or whose
/// content stops well short of the codec's edge, aren't assessable. A run
/// of at least `minimumRunWindows` assessable windows whose bandwidth
/// differs from the track's median by at least `tolerance` Hz is reported,
/// as long as such windows are a minority.
public enum CodecBandwidthAnalysis {
    public static let windowDuration = 1.0
    /// FFT size for the spectra: about 12 Hz per bin at 48 kHz.
    public static let fftSize = 4096
    /// Width of the bands the spectrum is reduced to, in Hz.
    public static let bandWidth = 250.0
    /// The level drop across a cutoff, in dB.
    public static let minimumDrop = 25.0
    /// A cutoff is looked for above this frequency (Hz).
    public static let lowestCutoff = 2000.0
    /// Windows quieter than this (dBFS) aren't assessable.
    public static let minimumLevel = -70.0
    /// The level just below a cutoff may be at most this far (dB) under the
    /// window's loudest band; deeper than that, the "edge" is the content
    /// running out, not an encoder.
    public static let maximumDepthBelowPeak = 50.0
    /// A stretch's bandwidth must differ from the usual one by this much (Hz).
    public static let defaultTolerance = 1500.0
    public static let minimumWindows = 3
    public static let minimumRunWindows = 2

    /// The cutoff in an averaged power spectrum (`fftSize / 2 + 1` bins),
    /// or `nil` if there is no sharp edge. `assessable` is `false` when the
    /// spectrum is too quiet to tell.
    public static func cutoff(power: [Double], sampleRate: Int) -> (assessable: Bool, cutoff: Double?) {
        let bands = bandLevels(power, sampleRate: sampleRate)
        guard let peak = bands.max(), peak > minimumLevel else { return (false, nil) }
        let lowest = Int(lowestCutoff / bandWidth)
        let span = Int(1000 / bandWidth)
        guard bands.count > lowest + span else { return (false, nil) }

        var best: (band: Int, drop: Double)?
        for edge in max(span, lowest)..<bands.count {
            let below = mean(bands[(edge - span)..<edge])
            let aboveEnd = min(bands.count, edge + span)
            let above = mean(bands[edge..<aboveEnd])
            let restAbove = bands[edge..<bands.count].max() ?? above
            let drop = below - above
            guard drop >= minimumDrop, below - restAbove >= minimumDrop - 5 else { continue }
            if let current = best, current.drop >= drop { continue }
            best = (edge, drop)
        }
        guard let edge = best else { return (true, nil) }
        let below = mean(bands[(edge.band - span)..<edge.band])
        guard peak - below <= maximumDepthBelowPeak else { return (false, nil) }
        return (true, Double(edge.band) * bandWidth)
    }

    /// The bandwidth of every `windowDuration` window of `signal`.
    public static func windows(_ signal: AudioSignal) -> [BandwidthWindow] {
        let length = max(1, Int(windowDuration * Double(signal.sampleRate)))
        var result: [BandwidthWindow] = []
        var start = 0
        while start + fftSize <= signal.samples.count {
            let end = min(signal.samples.count, start + length)
            var measurement: (assessable: Bool, cutoff: Double?) = (false, nil)
            if let power = Spectrum.averagePower(signal, range: start..<end, size: fftSize, maximumFrames: 8) {
                measurement = cutoff(power: power, sampleRate: signal.sampleRate)
            }
            result.append(BandwidthWindow(start: signal.time(ofSample: start), end: signal.time(ofSample: end),
                                          assessable: measurement.assessable, cutoff: measurement.cutoff))
            start += length
        }
        return result
    }

    public static func analyze(_ signal: AudioSignal, tolerance: Double = defaultTolerance) -> CodecBandwidthResult {
        analyze(windows: windows(signal), nyquist: Double(signal.sampleRate) / 2, tolerance: tolerance)
    }

    /// The consistency of measured `windows`; `nyquist` (half the sample
    /// rate) stands in for the bandwidth of a window without a cutoff.
    public static func analyze(windows: [BandwidthWindow], nyquist: Double, tolerance: Double = defaultTolerance) -> CodecBandwidthResult {
        let assessable = windows.indices.filter { windows[$0].assessable }
        guard assessable.count >= minimumWindows else {
            return CodecBandwidthResult(windows: windows, baselineCutoff: nil, segments: [],
                                        notAssessedReason: "fewer than \(minimumWindows) seconds of the track had enough sound to measure its bandwidth")
        }
        func bandwidth(_ index: Int) -> Double { windows[index].cutoff ?? nyquist }
        let baseline = median(assessable.map(bandwidth))
        let baselineCutoff: Double? = baseline >= nyquist ? nil : baseline

        // Runs of consecutive assessable windows off the baseline in the same
        // direction; unassessable windows neither break nor extend a run.
        var runs: [[Int]] = []
        var current: [Int] = []
        var currentSign = 0
        for index in assessable {
            let difference = bandwidth(index) - baseline
            let sign = abs(difference) >= tolerance ? (difference > 0 ? 1 : -1) : 0
            if sign != 0, sign == currentSign {
                current.append(index)
                continue
            }
            if !current.isEmpty { runs.append(current) }
            current = sign != 0 ? [index] : []
            currentSign = sign
        }
        if !current.isEmpty { runs.append(current) }

        let mismatched = runs.reduce(0) { $0 + $1.count }
        guard mismatched * 2 < assessable.count else {
            return CodecBandwidthResult(windows: windows, baselineCutoff: baselineCutoff, segments: [], notAssessedReason: nil)
        }
        let segments = runs.filter { $0.count >= minimumRunWindows }.compactMap { run -> CodecBandwidthSegment? in
            guard let first = run.first, let last = run.last else { return nil }
            let value = median(run.map(bandwidth))
            let difference = abs(value - baseline)
            return CodecBandwidthSegment(
                start: windows[first].start,
                end: windows[last].end,
                cutoff: value >= nyquist ? nil : value,
                baselineCutoff: baselineCutoff,
                weight: min(70, 45 + 4 * (difference - tolerance) / 1000)
            )
        }
        return CodecBandwidthResult(windows: windows, baselineCutoff: baselineCutoff, segments: segments, notAssessedReason: nil)
    }

    /// Levels (dB) of consecutive `bandWidth` bands from 0 Hz to half the sample rate.
    static func bandLevels(_ power: [Double], sampleRate: Int) -> [Double] {
        guard power.count > 1 else { return [] }
        let size = (power.count - 1) * 2
        let nyquist = Double(sampleRate) / 2
        let bandCount = Int(nyquist / bandWidth)
        var sums = [Double](repeating: 0, count: bandCount)
        var counts = [Int](repeating: 0, count: bandCount)
        for bin in 0..<power.count {
            let band = Int(Spectrum.frequency(ofBin: bin, size: size, sampleRate: sampleRate) / bandWidth)
            guard band < bandCount else { continue }
            sums[band] += power[bin]
            counts[band] += 1
        }
        var levels: [Double] = []
        for band in 0..<bandCount {
            levels.append(Spectrum.decibels(counts[band] > 0 ? sums[band] / Double(counts[band]) : 0) + levelOffset(size: size))
        }
        return levels
    }

    /// Scales a Hann-windowed power spectrum so a full-scale sine reads
    /// about 0 dB, making `minimumLevel` comparable to dBFS.
    static func levelOffset(size: Int) -> Double {
        let hannGain = Double(size) / 2
        return -Spectrum.decibels(hannGain * hannGain / 4)
    }

    static func mean(_ values: ArraySlice<Double>) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
