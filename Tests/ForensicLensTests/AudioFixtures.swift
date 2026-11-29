import Foundation
@testable import AudioForensics

/// Synthetic audio for the audio tests: tones, seeded noise, and ways of
/// joining pieces -- a hard cut (a splice), a crossfade, or a gradual
/// change -- all built in memory and identical on every run.
enum AudioFixtures {
    static let sampleRate = 48_000

    /// A sine tone of `duration` seconds.
    static func tone(frequency: Double, amplitude: Double, duration: Double, phase: Double = 0, sampleRate: Int = sampleRate) -> [Float] {
        let count = Int(duration * Double(sampleRate))
        return (0..<count).map { index in
            Float(amplitude * sin(2 * Double.pi * frequency * Double(index) / Double(sampleRate) + phase))
        }
    }

    /// Gaussian noise with standard deviation `sigma`.
    static func noise(sigma: Double, count: Int, seed: UInt64) -> [Float] {
        var generator = Fixtures.SeededGenerator(seed: seed)
        return (0..<count).map { _ in Float(sigma * Fixtures.nextGaussian(&generator)) }
    }

    /// `a + b`, sample by sample, over the shorter of the two.
    static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        zip(a, b).map { $0 + $1 }
    }

    /// A tone in background noise: what a steady recording of one source sounds like.
    static func recording(frequency: Double, amplitude: Double, noise sigma: Double, duration: Double, phase: Double = 0, seed: UInt64) -> [Float] {
        let signal = tone(frequency: frequency, amplitude: amplitude, duration: duration, phase: phase)
        return mix(signal, noise(sigma: sigma, count: signal.count, seed: seed))
    }

    /// `first` then `second`, joined with a linear crossfade of `overlap` samples.
    static func crossfaded(_ first: [Float], _ second: [Float], overlap: Int) -> [Float] {
        guard overlap > 0, first.count >= overlap, second.count >= overlap else { return first + second }
        var result = Array(first.dropLast(overlap))
        for index in 0..<overlap {
            let t = Float(index) / Float(overlap)
            result.append(first[first.count - overlap + index] * (1 - t) + second[index] * t)
        }
        return result + second.dropFirst(overlap)
    }

    /// A tone whose frequency and amplitude drift smoothly (phase-continuous):
    /// changes a continuous recording does make.
    static func glide(from startFrequency: Double, to endFrequency: Double, amplitudes: (Double, Double), duration: Double, noise sigma: Double, seed: UInt64) -> [Float] {
        let count = Int(duration * Double(sampleRate))
        var phase = 0.0
        var samples: [Float] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let t = Double(index) / Double(max(1, count - 1))
            let frequency = startFrequency + (endFrequency - startFrequency) * t
            let amplitude = amplitudes.0 + (amplitudes.1 - amplitudes.0) * t
            samples.append(Float(amplitude * sin(phase)))
            phase += 2 * Double.pi * frequency / Double(sampleRate)
        }
        return mix(samples, noise(sigma: sigma, count: count, seed: seed))
    }

    static func signal(_ samples: [Float], sampleRate: Int = sampleRate) -> AudioSignal {
        AudioSignal(samples: samples, sampleRate: sampleRate)
    }
}
