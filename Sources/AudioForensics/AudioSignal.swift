import Foundation

/// A decoded audio track: mono samples in the -1...1 range at a fixed
/// sample rate.
///
/// Every audio check works on this, whatever the source file was: a
/// stereo or multichannel track is mixed down to mono when it's decoded,
/// since a splice or a re-encode affects every channel at once. Keeping
/// the samples as `Float` halves the memory of a long track compared with
/// `Double`; measurements accumulate in `Double`.
public struct AudioSignal: Sendable, Equatable {
    public let samples: [Float]
    /// Samples per second; always positive.
    public let sampleRate: Int

    public init(samples: [Float], sampleRate: Int) {
        self.samples = samples
        self.sampleRate = max(1, sampleRate)
    }

    /// Length in seconds.
    public var duration: Double {
        Double(samples.count) / Double(sampleRate)
    }

    /// The time of sample `index`, in seconds.
    public func time(ofSample index: Int) -> Double {
        Double(index) / Double(sampleRate)
    }

    /// The sample index at `seconds`, clamped to the signal.
    public func sampleIndex(at seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return min(samples.count, max(0, Int((seconds * Double(sampleRate)).rounded())))
    }

    /// Root-mean-square amplitude of samples `range` (clamped), 0 for none.
    public func rootMeanSquare(_ range: Range<Int>) -> Double {
        let lower = max(0, range.lowerBound)
        let upper = min(samples.count, range.upperBound)
        guard upper > lower else { return 0 }
        var energy = 0.0
        for index in lower..<upper {
            let value = Double(samples[index])
            energy += value * value
        }
        return (energy / Double(upper - lower)).squareRoot()
    }

    /// The level of samples `range` in dBFS (decibels relative to full
    /// scale), floored at `silenceLevel`.
    public func level(_ range: Range<Int>) -> Double {
        Self.decibels(rootMeanSquare(range))
    }

    /// Digital silence, in dBFS: the floor every level is clamped to.
    public static let silenceLevel = -120.0

    /// An RMS amplitude in dBFS, floored at `silenceLevel`.
    public static func decibels(_ rms: Double) -> Double {
        guard rms.isFinite, rms > 0 else { return silenceLevel }
        return max(silenceLevel, 20 * log10(rms))
    }
}
