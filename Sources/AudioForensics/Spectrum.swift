import Foundation
import ForensicLens

/// Averaged power spectra of stretches of audio, on the package's own FFT.
///
/// Shared by the checks that compare the spectral content of different
/// parts of a track: the spectral envelope on either side of a possible
/// splice, and the bandwidth a lossy encoder left in each window.
public enum Spectrum {
    /// FFT size used unless a caller asks otherwise: 2048 samples, about
    /// 43 ms at 48 kHz, with bins about 23 Hz apart.
    public static let defaultSize = 2048

    /// The mean power in each frequency bin (`size / 2 + 1` bins, linear
    /// scale) over Hann-windowed frames of `size` samples inside `range`:
    /// at most `maximumFrames` frames, spread evenly over it. `nil` when the
    /// range is shorter than one frame or `size` isn't a power of two.
    public static func averagePower(_ signal: AudioSignal, range: Range<Int>, size: Int = defaultSize, maximumFrames: Int = 8) -> [Double]? {
        let lower = max(0, range.lowerBound)
        let upper = min(signal.samples.count, range.upperBound)
        guard upper - lower >= size, maximumFrames > 0, let plan = FFT.Plan(size: size) else { return nil }

        let window = hann(size)
        let available = upper - lower - size
        let frameCount = min(maximumFrames, available / max(1, size / 2) + 1)
        var starts: [Int] = []
        if frameCount <= 1 {
            starts = [lower]
        } else {
            for frame in 0..<frameCount {
                starts.append(lower + frame * available / (frameCount - 1))
            }
        }

        let binCount = size / 2 + 1
        var total = [Double](repeating: 0, count: binCount)
        var real = [Double](repeating: 0, count: size)
        var imaginary = [Double](repeating: 0, count: size)
        for start in starts {
            for offset in 0..<size {
                real[offset] = Double(signal.samples[start + offset]) * window[offset]
                imaginary[offset] = 0
            }
            FFT.transform(&real, &imaginary, plan: plan, inverse: false)
            for bin in 0..<binCount {
                total[bin] += real[bin] * real[bin] + imaginary[bin] * imaginary[bin]
            }
        }
        let scale = 1 / Double(starts.count)
        return total.map { $0 * scale }
    }

    /// The center frequency of `bin` in an FFT of `size` samples.
    public static func frequency(ofBin bin: Int, size: Int, sampleRate: Int) -> Double {
        Double(bin) * Double(sampleRate) / Double(max(1, size))
    }

    /// Power in decibels, floored so silence stays finite.
    public static func decibels(_ power: Double) -> Double {
        10 * log10(max(power, 1e-20))
    }

    /// The levels, in dB, of `bandCount` bands spaced evenly on a log
    /// frequency scale from `lowest` Hz to half the sample rate: a coarse
    /// spectral envelope that doesn't depend on the exact notes playing.
    public static func bandLevels(_ power: [Double], size: Int, sampleRate: Int, bandCount: Int = 16, lowest: Double = 100) -> [Double] {
        let nyquist = Double(sampleRate) / 2
        guard bandCount > 0, !power.isEmpty, nyquist > lowest else { return [] }
        let ratio = pow(nyquist / lowest, 1 / Double(bandCount))
        var levels: [Double] = []
        for band in 0..<bandCount {
            let low = lowest * pow(ratio, Double(band))
            let high = low * ratio
            var sum = 0.0
            var count = 0
            for bin in 0..<power.count {
                let binFrequency = Self.frequency(ofBin: bin, size: size, sampleRate: sampleRate)
                if binFrequency >= low, binFrequency < high {
                    sum += power[bin]
                    count += 1
                }
            }
            if count == 0 {
                let nearest = min(power.count - 1, max(0, Int((low * Double(size) / Double(sampleRate)).rounded())))
                sum = power[nearest]
                count = 1
            }
            levels.append(decibels(sum / Double(count)))
        }
        return levels
    }

    /// A Hann window of `size` samples.
    static func hann(_ size: Int) -> [Double] {
        guard size > 1 else { return [1] }
        return (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)) }
    }
}
