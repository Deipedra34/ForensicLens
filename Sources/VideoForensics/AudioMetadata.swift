import Foundation
import AudioForensics

/// What `ffprobe` reports about a file's (first) audio stream.
public struct AudioMetadata: Sendable, Equatable, Codable {
    /// FFmpeg's demuxer name(s), e.g. "wav", "mp3", "mov,mp4,m4a,3gp,3g2,mj2".
    public let formatName: String
    /// The index of the analyzed audio stream within the file.
    public let streamIndex: Int
    /// FFmpeg's codec name, e.g. "mp3", "aac", "pcm_s16le", "flac", "opus".
    public let codec: String
    public let codecLongName: String?
    public let sampleRate: Int
    public let channels: Int
    public let channelLayout: String?
    /// Bits per second, from the stream (or, for an audio-only file, the container).
    public let bitRate: Int?
    /// Duration in seconds, from the stream or else the container.
    public let duration: Double?
    /// The `encoder` tag (stream or container), e.g. "LAME3.100" or "Lavf60.16.100".
    public let encoderTag: String?

    public init(formatName: String, streamIndex: Int = 0, codec: String, codecLongName: String? = nil, sampleRate: Int, channels: Int,
                channelLayout: String? = nil, bitRate: Int? = nil, duration: Double? = nil, encoderTag: String? = nil) {
        self.formatName = formatName
        self.streamIndex = streamIndex
        self.codec = codec
        self.codecLongName = codecLongName
        self.sampleRate = sampleRate
        self.channels = channels
        self.channelLayout = channelLayout
        self.bitRate = bitRate
        self.duration = duration
        self.encoderTag = encoderTag
    }

    /// Whether the codec is lossless or uncompressed, so it leaves no
    /// encoder bandwidth or bitrate traces of its own.
    public var isLossless: Bool {
        TranscodeCheck.losslessCodecs.contains(codec.lowercased())
    }
}

extension VideoProbe {
    /// The metadata of the first audio stream of the file at `path`, or
    /// `nil` if it has none.
    public func audioMetadata(of path: String) throws -> AudioMetadata? {
        try Self.parseAudioMetadata(json: probeJSON(path), file: path)
    }

    /// Parses `ffprobe -print_format json -show_format -show_streams`
    /// output for the first audio stream, or `nil` if there is none.
    ///
    /// - Throws: `VideoForensicsError.probeFailed` for output that isn't
    ///   JSON, and `.unsupportedAudio` for an audio stream without a usable
    ///   sample rate.
    public static func parseAudioMetadata(json: Data, file: String) throws -> AudioMetadata? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            throw VideoForensicsError.probeFailed("\(file): ffprobe's output was not valid JSON")
        }
        let streams = (root["streams"] as? [[String: Any]]) ?? []
        let format = (root["format"] as? [String: Any]) ?? [:]
        guard let stream = streams.first(where: { string($0["codec_type"]) == "audio" }) else { return nil }
        guard let sampleRate = int(stream["sample_rate"]), sampleRate > 0 else {
            throw VideoForensicsError.unsupportedAudio("\(file): the audio stream has no sample rate")
        }
        let hasVideo = streams.contains { string($0["codec_type"]) == "video" }
        let streamTags = tags(stream["tags"])
        let formatTags = tags(format["tags"])
        return AudioMetadata(
            formatName: string(format["format_name"]) ?? "unknown",
            streamIndex: int(stream["index"]) ?? 0,
            codec: string(stream["codec_name"]) ?? "unknown",
            codecLongName: string(stream["codec_long_name"]),
            sampleRate: sampleRate,
            channels: max(1, int(stream["channels"]) ?? 1),
            channelLayout: string(stream["channel_layout"]),
            bitRate: int(stream["bit_rate"]) ?? (hasVideo ? nil : int(format["bit_rate"])),
            duration: positive(double(stream["duration"])) ?? positive(double(format["duration"])),
            encoderTag: streamTags["encoder"] ?? formatTags["encoder"]
        )
    }
}
