/// One compressed audio packet (an MP3 or AAC frame), as the container
/// lists it: when it plays and how many bytes it takes.
public struct AudioPacket: Sendable, Equatable, Codable {
    /// Presentation time and duration in seconds, if known.
    public let time: Double?
    public let duration: Double?
    /// Size in bytes.
    public let size: Int

    public init(time: Double?, duration: Double?, size: Int) {
        self.time = time
        self.duration = duration
        self.size = size
    }
}

/// A stretch coded at a bitrate unlike the rest of the track.
public struct BitrateSegment: Sendable, Equatable, Codable {
    public let start: Double
    public let end: Double
    /// The stretch's bitrate and the track's usual one, in bits per second.
    public let bitrate: Double
    public let baseline: Double
    public let weight: Double
}

/// The result of `BitrateConsistency.analyze`.
public struct BitrateConsistencyResult: Sendable, Equatable {
    /// Bits per second in each `windowDuration` window.
    public let bitrates: [Double]
    /// The usual bitrate (the median) and its robust coefficient of variation.
    public let baseline: Double
    public let variation: Double
    /// Whether the stream is constant-bitrate (variation under `constantVariation`).
    public let isConstantBitrate: Bool
    public let segments: [BitrateSegment]
    public let notAssessedReason: String?
}

/// Whether a lossy audio stream is coded at one rate from start to end.
///
/// An encoder run once over a recording keeps to one bitrate setting. A
/// constant-bitrate stream (common for MP3, and for AAC from many
/// devices) has packets of practically the same size throughout; a
/// variable-bitrate stream varies with the content, but around a steady
/// level. A stretch encoded separately -- at another setting, or by
/// another encoder -- and joined in without re-encoding the whole file
/// changes that level for its duration. This reads only packet sizes and
/// timestamps from the container; nothing is decoded.
///
/// Bits are summed per `windowDuration` window. For a constant-bitrate
/// stream, a run of at least `minimumRunWindows` windows off the median by
/// `constantTolerance` (15%) is reported; for a variable-bitrate one, the
/// run has to differ by both `variableTolerance` (35%) and four times the
/// stream's own spread, so ordinary content swings don't count. Re-encoding
/// the whole file after the edit evens this out, which is why the
/// bandwidth check (`CodecBandwidthAnalysis`) complements it.
public enum BitrateConsistency {
    public static let windowDuration = 1.0
    public static let minimumWindows = 4
    public static let minimumRunWindows = 2
    /// Robust coefficient of variation under which a stream is constant-bitrate.
    public static let constantVariation = 0.03
    public static let constantTolerance = 0.15
    public static let variableTolerance = 0.35
    public static let variableSpreadFactor = 4.0

    /// Bits per second in each full window. Packets are placed by their
    /// time, or, without one, by adding up the durations before them; the
    /// last window is dropped when it's less than half full.
    public static func bitrates(_ packets: [AudioPacket]) -> [Double] {
        var placed: [(time: Double, size: Int)] = []
        var clock = 0.0
        for packet in packets {
            let time = packet.time ?? clock
            placed.append((time: time, size: packet.size))
            clock = time + max(0, packet.duration ?? 0)
        }
        guard let first = placed.map({ $0.time }).min(), let last = placed.map({ $0.time }).max(), last > first else { return [] }
        let span = last - first + (packets.last?.duration ?? 0)
        let full = Int(span / windowDuration)
        let partial = span / windowDuration - Double(full)
        let count = full + (partial >= 0.5 ? 1 : 0)
        guard count > 0 else { return [] }
        var bits = [Double](repeating: 0, count: count)
        for packet in placed {
            let window = Int((packet.time - first) / windowDuration)
            if window >= 0, window < count {
                bits[window] += Double(packet.size * 8)
            }
        }
        return bits.map { $0 / windowDuration }
    }

    public static func analyze(_ packets: [AudioPacket]) -> BitrateConsistencyResult {
        analyze(bitrates: bitrates(packets))
    }

    public static func analyze(bitrates: [Double]) -> BitrateConsistencyResult {
        guard bitrates.count >= minimumWindows else {
            return BitrateConsistencyResult(bitrates: bitrates, baseline: 0, variation: 0, isConstantBitrate: false, segments: [],
                                            notAssessedReason: "the stream is shorter than \(minimumWindows) s")
        }
        let baseline = median(bitrates)
        guard baseline > 0 else {
            return BitrateConsistencyResult(bitrates: bitrates, baseline: 0, variation: 0, isConstantBitrate: false, segments: [],
                                            notAssessedReason: "the stream has no packet sizes")
        }
        let spread = 1.4826 * median(bitrates.map { abs($0 - baseline) })
        let variation = spread / baseline
        let constant = variation < constantVariation
        let threshold = constant ? constantTolerance * baseline : max(variableTolerance * baseline, variableSpreadFactor * spread)

        var runs: [ClosedRange<Int>] = []
        var runStart: Int?
        var runSign = 0
        for (index, bitrate) in bitrates.enumerated() {
            let difference = bitrate - baseline
            let sign = abs(difference) >= threshold ? (difference > 0 ? 1 : -1) : 0
            if sign != 0, sign == runSign, runStart != nil { continue }
            if let start = runStart {
                runs.append(start...(index - 1))
                runStart = nil
            }
            if sign != 0 { runStart = index }
            runSign = sign
        }
        if let start = runStart { runs.append(start...(bitrates.count - 1)) }

        let mismatched = runs.reduce(0) { $0 + $1.count }
        guard mismatched * 2 < bitrates.count else {
            return BitrateConsistencyResult(bitrates: bitrates, baseline: baseline, variation: variation, isConstantBitrate: constant, segments: [], notAssessedReason: nil)
        }
        let segments = runs.filter { $0.count >= minimumRunWindows }.map { run in
            BitrateSegment(
                start: Double(run.lowerBound) * windowDuration,
                end: Double(run.upperBound + 1) * windowDuration,
                bitrate: median(run.map { bitrates[$0] }),
                baseline: baseline,
                weight: constant ? 55 : 35
            )
        }
        return BitrateConsistencyResult(bitrates: bitrates, baseline: baseline, variation: variation, isConstantBitrate: constant, segments: segments, notAssessedReason: nil)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}
