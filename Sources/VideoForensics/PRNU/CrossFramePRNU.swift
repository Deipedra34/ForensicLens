import Foundation
import ForensicLens
import ImageDecoding

/// Collects the sensor-noise residuals of sampled frames for the
/// cross-frame consistency check, one frame at a time as they're decoded.
///
/// Residuals come from `SensorNoiseResidual`, the same extraction the image
/// PRNU check uses, taken from a centered crop of each frame at full
/// resolution: a spliced segment replaces whole frames, so any part of the
/// frame shows it, and cropping rather than scaling keeps the fine-grained
/// sensor pattern intact while bounding memory (about 2 MB per frame).
public struct CrossFramePRNUCollector: Sendable {
    /// The side of the centered crop, in pixels.
    public static let cropSize = 512
    /// The most frames compared; beyond this, every Nth sampled frame is
    /// used, keeping the residuals' memory bounded.
    public static let maximumFrames = 120
    /// Frames whose residual is weaker than this (root-mean-square, in gray
    /// levels) carry no usable sensor noise -- black, blown-out, or flat
    /// frames -- and are left out rather than counted as disagreeing.
    public static let minimumResidualStrength = 0.25

    /// Every `stride`-th sample is used.
    public let stride: Int
    /// The samples used so far and their residuals.
    public private(set) var samples: [Int] = []
    private var residuals: [SensorNoiseResidual] = []
    /// Samples left out for lack of measurable noise.
    public private(set) var skippedSamples: [Int] = []

    /// - Parameter plannedSamples: How many frames the sampling plan has.
    public init(plannedSamples: Int) {
        stride = max(1, Int((Double(plannedSamples) / Double(Self.maximumFrames)).rounded(.up)))
    }

    /// Adds `frame`'s residual, if it's one of the samples used and has
    /// measurable noise.
    public mutating func add(_ frame: DecodedFrame) {
        guard frame.sample % stride == 0 else { return }
        let residual = SensorNoiseResidual(of: Self.centerCrop(frame.pixels, size: Self.cropSize), maximumWorkingDimension: Self.cropSize)
        guard residual.rootMeanSquare >= Self.minimumResidualStrength else {
            skippedSamples.append(frame.sample)
            return
        }
        samples.append(frame.sample)
        residuals.append(residual)
    }

    /// Pairwise correlations of the collected residuals.
    public func correlations() -> [[Double?]] {
        let count = residuals.count
        var matrix = [[Double?]](repeating: [Double?](repeating: nil, count: count), count: count)
        for row in 0..<count {
            for column in (row + 1)..<count {
                let value = residuals[row].correlation(with: residuals[column])
                matrix[row][column] = value
                matrix[column][row] = value
            }
        }
        return matrix
    }

    public func result() -> CrossFramePRNUResult {
        CrossFramePRNUConsistency.analyze(correlations: correlations())
    }

    /// The centered `size` x `size` crop of `buffer` (or all of it, along a
    /// side shorter than `size`).
    static func centerCrop(_ buffer: PixelBuffer, size: Int) -> PixelBuffer {
        let width = min(buffer.width, size)
        let height = min(buffer.height, size)
        guard width < buffer.width || height < buffer.height else { return buffer }
        let x0 = (buffer.width - width) / 2
        let y0 = (buffer.height - height) / 2
        let channels = buffer.channels
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * channels)
        for y in y0..<(y0 + height) {
            let start = buffer.offset(x: x0, y: y)
            pixels.append(contentsOf: buffer.pixels[start..<(start + width * channels)])
        }
        return (try? PixelBuffer(width: width, height: height, channels: channels, pixels: pixels)) ?? buffer
    }
}

/// Turns a cross-frame consistency result into the `prnutemporal` finding
/// of a video report.
public enum CrossFramePRNUFinding {
    public static let analyzerID = "prnutemporal"
    public static let displayName = "Cross-Frame Sensor Noise"

    /// - Parameters:
    ///   - samples: The sample index of each compared frame, in the order of
    ///     the correlation matrix (`CrossFramePRNUCollector.samples`).
    ///   - plan: The sampling plan, for the time and frame numbers of each sample.
    public static func finding(from result: CrossFramePRNUResult, samples: [Int], plan: FrameSamplingPlan, skippedSamples: Int = 0) -> AnalyzerFinding {
        if let reason = result.notAssessedReason {
            return AnalyzerFinding(analyzerID: analyzerID, score: 0, summary: "Cross-frame sensor-noise consistency not assessed: \(reason).", indicators: [])
        }
        var notes: [Indicator] = [Indicator(message: "Compared the sensor noise of \(result.frameCount) sampled frames (a \(CrossFramePRNUCollector.cropSize)-pixel centered crop of each).", weight: 0)]
        if skippedSamples > 0 {
            notes.append(Indicator(message: "\(skippedSamples) sampled frame\(skippedSamples == 1 ? " was" : "s were") left out for lack of measurable noise (black, overexposed, or flat).", weight: 0))
        }
        let mean = result.meanCorrelation.map(CrossFramePRNUConsistency.format4) ?? "n/a"

        guard let segment = result.segment, samples.indices.contains(segment.firstSample), samples.indices.contains(segment.lastSample) else {
            return AnalyzerFinding(analyzerID: analyzerID, score: 0,
                                   summary: "The sensor noise is consistent across the \(result.frameCount) compared frames (mean correlation \(mean)).",
                                   indicators: notes)
        }

        let firstSample = samples[segment.firstSample]
        let lastSample = samples[segment.lastSample]
        let ranges = (firstSample...lastSample).compactMap { plan.representedRange(ofSample: $0) }
        let range = TimeRange.spanning(ranges) ?? TimeRange(start: 0, end: 0)
        let message = "\(segment.sampleCount) sampled frames \(TimeRangeDescriber.describe(range)) don't share the sensor noise of the rest of the video: they correlate \(CrossFramePRNUConsistency.format4(segment.crossCorrelation)) with the other frames, which correlate \(CrossFramePRNUConsistency.format4(segment.restCorrelation)) with each other."
        return AnalyzerFinding(
            analyzerID: analyzerID,
            score: segment.score,
            summary: "Part of the video \(TimeRangeDescriber.describe(range)) has different sensor noise from the rest, as if it came from another camera or was re-rendered.",
            indicators: [Indicator(message: message, weight: segment.score, timeRanges: [range])] + notes
        )
    }
}
