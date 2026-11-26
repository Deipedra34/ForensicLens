import ForensicLens

/// A video stream's packets placed on its timeline: which frame number
/// (in display order) each packet becomes, and when each frame is shown.
///
/// Packets are stored in decode order, which with B-frames isn't the order
/// frames are shown; frame numbers and times here are always in display
/// order, counted from the first frame, so they match both the decoder's
/// output (and with it `FrameSamplingPlan`) and what a viewer sees.
public struct PacketTimeline: Sendable, Equatable {
    /// The packets, in decode order.
    public let packets: [PacketRecord]
    /// For each packet (by decode index), its frame number in display order.
    public let frameNumbers: [Int]
    /// For each frame number, its time in seconds from the first frame.
    public let times: [Double]
    /// For each frame number, whether its time came from the container
    /// rather than being filled in from the frame rate.
    public let hasTimestamp: [Bool]
    /// The usual time between frames, in seconds.
    public let frameDuration: Double

    /// - Parameter frameRate: The stream's declared rate, used for the frame
    ///   duration when timestamps can't give one, and to fill in frames
    ///   that have no timestamp. Without either, 30 fps is assumed.
    public init(packets: [PacketRecord], frameRate: Double? = nil) {
        self.packets = packets
        let positions = PacketRecord.presentationIndices(packets)
        let order = positions.map { packets[$0] }
        var frameNumbers = [Int](repeating: 0, count: packets.count)
        for (frame, position) in positions.enumerated() {
            frameNumbers[position] = frame
        }
        self.frameNumbers = frameNumbers

        let timed = order.compactMap(\.time)
        let measured = FrameSamplingPlan.typicalFrameDuration(timed)
        let declared = frameRate.flatMap { $0 > 0 && $0.isFinite ? 1 / $0 : nil }
        let duration = measured > 0 ? measured : (declared ?? 1.0 / 30)
        self.frameDuration = duration

        let origin = timed.first ?? 0
        var times: [Double] = []
        var hasTimestamp: [Bool] = []
        times.reserveCapacity(order.count)
        for packet in order {
            if let time = packet.time {
                times.append(max(0, time - origin))
                hasTimestamp.append(true)
            } else {
                times.append((times.last.map { $0 + duration }) ?? 0)
                hasTimestamp.append(false)
            }
        }
        self.times = times
        self.hasTimestamp = hasTimestamp
    }

    /// How many frames the stream has.
    public var frameCount: Int {
        times.count
    }

    /// The display time of the packet at decode index `packet`.
    public func time(ofPacket packet: Int) -> Double {
        guard frameNumbers.indices.contains(packet) else { return 0 }
        return times[frameNumbers[packet]]
    }

    /// The stretch from frame `first` to the end of frame `last`.
    public func range(fromFrame first: Int, toFrame last: Int) -> TimeRange {
        let lower = min(max(0, first), max(0, frameCount - 1))
        let upper = min(max(lower, last), max(0, frameCount - 1))
        guard !times.isEmpty else { return TimeRange(start: 0, end: 0) }
        return TimeRange(start: times[lower], end: times[upper] + frameDuration, firstFrame: lower, lastFrame: upper)
    }

    /// The stretch one frame long at frame `frame`.
    public func range(ofFrame frame: Int) -> TimeRange {
        range(fromFrame: frame, toFrame: frame)
    }
}
