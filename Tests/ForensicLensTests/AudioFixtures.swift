import Foundation
import ForensicLens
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

    /// `samples` with everything above `cutoff` Hz removed: the sharp
    /// low-pass a lossy encoder applies before it codes anything. A
    /// brick-wall filter on 4096-sample FFT blocks, overlap-added with a
    /// square-root Hann window on both sides so the blocks join smoothly.
    static func lowpassed(_ samples: [Float], cutoff: Double, sampleRate: Int = sampleRate) -> [Float] {
        let size = 4096
        let hop = size / 2
        guard let plan = FFT.Plan(size: size) else { return samples }
        let window = (0..<size).map { (0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size))).squareRoot() }
        let cutoffBin = Int(cutoff * Double(size) / Double(sampleRate))
        var output = [Double](repeating: 0, count: samples.count)
        var start = -hop
        while start < samples.count {
            var real = [Double](repeating: 0, count: size)
            var imaginary = [Double](repeating: 0, count: size)
            for offset in 0..<size {
                let index = start + offset
                if index >= 0, index < samples.count { real[offset] = Double(samples[index]) * window[offset] }
            }
            FFT.transform(&real, &imaginary, plan: plan, inverse: false)
            for bin in 0..<size where min(bin, size - bin) > cutoffBin {
                real[bin] = 0
                imaginary[bin] = 0
            }
            FFT.transform(&real, &imaginary, plan: plan, inverse: true)
            for offset in 0..<size {
                let index = start + offset
                if index >= 0, index < samples.count { output[index] += real[offset] * window[offset] }
            }
            start += hop
        }
        return output.map { Float($0) }
    }

    /// A speech-like take with a planted edit: a 440 Hz "voice" sounding for
    /// 300 ms of every 500 over faint room noise (recording A), except that
    /// from `cut` to `rejoin` seconds a stretch of recording B -- a louder
    /// 660 Hz voice over noise 14 dB louder -- is cut in. The cut lands in
    /// the middle of one of B's sounds, so the waveform steps there; the
    /// return to A falls in a pause and leaves no step. Every other start
    /// and stop is shaped by 5 ms ramps, as real sounds are.
    static func splicedTake(duration: Double = 4, cut: Double = 1.4, rejoin: Double = 2.6) -> [Float] {
        let count = Int(duration * Double(sampleRate))
        let noiseA = noise(sigma: 0.002, count: count, seed: 41)
        let noiseB = noise(sigma: 0.01, count: count, seed: 42)
        let ramp = 0.005
        func gate(_ time: Double, on start: Double, off end: Double, rampIn: Bool) -> Double {
            guard time >= start, time < end else { return 0 }
            let rise = rampIn ? min(1, (time - start) / ramp) : 1
            let fall = min(1, (end - time) / ramp)
            return min(rise, fall)
        }
        return (0..<count).map { index in
            let time = Double(index) / Double(sampleRate)
            if time >= cut, time < rejoin {
                // Recording B: cut in mid-sound at `cut`, then a pause and a second sound.
                let first = gate(time, on: cut, off: cut + 0.3, rampIn: false)
                let second = gate(time, on: cut + 0.5, off: cut + 0.8, rampIn: true)
                let voice = 0.45 * sin(2 * Double.pi * 660 * (time - cut) + Double.pi / 2) * max(first, second)
                return Float(voice) + noiseB[index]
            }
            let phase = time.truncatingRemainder(dividingBy: 0.5)
            let envelope = gate(phase, on: 0, off: 0.3, rampIn: true)
            return Float(0.15 * sin(2 * Double.pi * 440 * time) * envelope) + noiseA[index]
        }
    }

    static func signal(_ samples: [Float], sampleRate: Int = sampleRate) -> AudioSignal {
        AudioSignal(samples: samples, sampleRate: sampleRate)
    }
}
