import Foundation

/// One compressed packet of a video stream (normally one frame), as
/// `ffprobe` lists it without decoding anything: timestamps, size, and
/// whether it's a keyframe.
///
/// This is the raw material for encoding-structure analysis
/// (`GOPAnomalyDetector`) and for mapping decoded frame numbers to times.
public struct PacketRecord: Sendable, Equatable, Codable {
    /// Position in the stream, in decode order, from 0.
    public let index: Int
    /// Presentation and decode timestamps, in seconds, if the container has them.
    public let pts: Double?
    public let dts: Double?
    /// Declared duration in seconds, if any.
    public let duration: Double?
    /// Compressed size in bytes.
    public let size: Int
    /// A keyframe: decodable on its own, the start of a group of pictures.
    public let isKeyframe: Bool
    /// The demuxer flagged the packet as corrupt.
    public let isCorrupt: Bool

    public init(index: Int, pts: Double?, dts: Double?, duration: Double? = nil, size: Int, isKeyframe: Bool, isCorrupt: Bool = false) {
        self.index = index
        self.pts = pts
        self.dts = dts
        self.duration = duration
        self.size = size
        self.isKeyframe = isKeyframe
        self.isCorrupt = isCorrupt
    }

    /// The timestamp to place this packet on a timeline by: its
    /// presentation time, else its decode time.
    public var time: Double? {
        pts ?? dts
    }

    /// `packets` in presentation (display) order: the order a decoder hands
    /// frames out, which with B-frames differs from the order they're
    /// stored. A packet without any timestamp stays right after the packet
    /// before it in decode order.
    public static func presentationOrder(_ packets: [PacketRecord]) -> [PacketRecord] {
        presentationIndices(packets).map { packets[$0] }
    }

    /// Positions in `packets`, in presentation order (see `presentationOrder`).
    static func presentationIndices(_ packets: [PacketRecord]) -> [Int] {
        var keys: [Double] = []
        keys.reserveCapacity(packets.count)
        var last = -Double.infinity
        for packet in packets {
            if let time = packet.time { last = time }
            keys.append(last)
        }
        return packets.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }
    }

    /// Parses `ffprobe -show_entries packet=pts_time,dts_time,duration_time,size,flags
    /// -of compact=p=0` output: one `key=value|key=value` line per packet.
    /// Lines that aren't packets are skipped; values of "N/A" become `nil`.
    public static func parseCompact(_ text: String) -> [PacketRecord] {
        var packets: [PacketRecord] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var fields: [String: String] = [:]
            for pair in line.split(separator: "|") {
                guard let equals = pair.firstIndex(of: "=") else { continue }
                fields[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
            }
            guard let sizeText = fields["size"], let size = Int(sizeText) else { continue }
            let flags = fields["flags"] ?? ""
            packets.append(PacketRecord(
                index: packets.count,
                pts: VideoProbe.double(fields["pts_time"]),
                dts: VideoProbe.double(fields["dts_time"]),
                duration: VideoProbe.double(fields["duration_time"]),
                size: size,
                isKeyframe: flags.contains("K"),
                isCorrupt: flags.contains("C")
            ))
        }
        return packets
    }
}

extension VideoProbe {
    /// Every packet of the video stream `metadata` describes, in decode
    /// order. Reads only the container's packet index -- nothing is
    /// decoded -- so this is fast even for long videos.
    public func packets(of path: String, metadata: VideoMetadata) throws -> [PacketRecord] {
        let result = try FFmpegTools.run(tools.ffprobe, arguments: [
            "-v", "error", "-select_streams", String(metadata.streamIndex),
            "-show_entries", "packet=pts_time,dts_time,duration_time,size,flags",
            "-of", "compact=p=0", "-i", Self.inputArgument(path),
        ])
        guard result.status == 0 else {
            throw VideoForensicsError.probeFailed("\(path): \(result.stderr.isEmpty ? "ffprobe exited with status \(result.status) listing packets" : result.stderr)")
        }
        let packets = PacketRecord.parseCompact(String(decoding: result.stdout, as: UTF8.self))
        guard !packets.isEmpty else {
            throw VideoForensicsError.unsupportedVideo("\(path): the video stream has no packets")
        }
        return packets
    }
}
