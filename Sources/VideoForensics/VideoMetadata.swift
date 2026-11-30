import Foundation

/// What `ffprobe` reports about a video's container and its (first) video
/// stream, as recorded in a video report.
///
/// Everything beyond the frame size is optional: containers differ in what
/// they declare (a raw MPEG-TS capture has no duration header, a Matroska
/// file usually has no frame count), and a missing value is left `nil`
/// rather than guessed.
public struct VideoMetadata: Sendable, Equatable, Codable {
    /// FFmpeg's demuxer name(s), e.g. "mov,mp4,m4a,3gp,3g2,mj2" or "matroska,webm".
    public let formatName: String
    public let formatLongName: String?
    /// The index of the analyzed video stream within the file, as FFmpeg
    /// numbers streams.
    public let streamIndex: Int
    /// FFmpeg's codec name, e.g. "h264", "hevc", "vp9", "mjpeg", "ffv1".
    public let codec: String
    public let codecLongName: String?
    /// Codec profile, e.g. "High" or "Main 10".
    public let profile: String?
    /// Pixel format, e.g. "yuv420p".
    public let pixelFormat: String?
    /// Coded frame size, before any rotation a player would apply.
    public let width: Int
    public let height: Int
    /// Average frame rate in frames per second, falling back to the stream's
    /// nominal rate when the average isn't declared.
    public let frameRate: Double?
    /// The rate the stream declares (`r_frame_rate`): for variable frame
    /// rate video, the base rate timestamps are expressed in.
    public let nominalFrameRate: Double?
    /// Duration in seconds, from the stream or else the container.
    public let duration: Double?
    /// The frame count the container declares, if any.
    public let declaredFrameCount: Int?
    /// Bits per second, from the stream or else the container.
    public let bitRate: Int?
    /// Whether the stream is declared to use B-frames (bidirectional
    /// prediction, so decode order differs from display order).
    public let declaresBFrames: Bool?
    /// The `encoder` tag (stream or container), e.g. "Lavf60.16.100" for a
    /// file written by FFmpeg, or a camera's own firmware string.
    public let encoderTag: String?
    /// The `creation_time` tag, as written.
    public let creationTime: String?

    public init(formatName: String, formatLongName: String? = nil, streamIndex: Int = 0, codec: String, codecLongName: String? = nil, profile: String? = nil, pixelFormat: String? = nil,
                width: Int, height: Int, frameRate: Double? = nil, nominalFrameRate: Double? = nil, duration: Double? = nil, declaredFrameCount: Int? = nil,
                bitRate: Int? = nil, declaresBFrames: Bool? = nil, encoderTag: String? = nil, creationTime: String? = nil) {
        self.formatName = formatName
        self.formatLongName = formatLongName
        self.streamIndex = streamIndex
        self.codec = codec
        self.codecLongName = codecLongName
        self.profile = profile
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.nominalFrameRate = nominalFrameRate
        self.duration = duration
        self.declaredFrameCount = declaredFrameCount
        self.bitRate = bitRate
        self.declaresBFrames = declaresBFrames
        self.encoderTag = encoderTag
        self.creationTime = creationTime
    }

    /// Whether every frame is a keyframe by design (Motion JPEG, ProRes,
    /// FFV1, ...), so keyframe placement says nothing about editing.
    public var isIntraOnlyCodec: Bool {
        Self.intraOnlyCodecs.contains(codec.lowercased())
    }

    /// Whether frames are JPEG-compressed images, so the JPEG-specific image
    /// checks (ELA, JPEG ghosts, double compression) mean what they mean on
    /// a photo.
    public var isJPEGBased: Bool {
        ["mjpeg", "mjpegb", "jpegls", "ljpeg"].contains(codec.lowercased())
    }

    static let intraOnlyCodecs: Set<String> = [
        "mjpeg", "mjpegb", "jpegls", "ljpeg", "jpeg2000", "prores", "dnxhd", "ffv1", "huffyuv", "ffvhuff",
        "utvideo", "rawvideo", "png", "qtrle", "v210", "r210", "cfhd", "magicyuv", "dvvideo", "cllc",
    ]
}

/// Reads a video's metadata with `ffprobe`.
public struct VideoProbe: Sendable {
    public let tools: FFmpegTools

    public init(tools: FFmpegTools) {
        self.tools = tools
    }

    /// The input argument for `path`: absolute, with FFmpeg's `file:`
    /// protocol prefix, so a name containing a colon or starting with a dash
    /// is never read as a protocol or an option.
    static func inputArgument(_ path: String) -> String {
        "file:" + URL(fileURLWithPath: path).path
    }

    /// The metadata of the video at `path`.
    ///
    /// - Throws: `VideoForensicsError.probeFailed` if `ffprobe` can't read
    ///   the file, `.noVideoStream` if it has no video stream, or
    ///   `.unsupportedVideo` if the stream has no usable frame size.
    public func metadata(of path: String) throws -> VideoMetadata {
        try Self.parseMetadata(json: probeJSON(path), file: path)
    }

    /// `ffprobe`'s JSON description of the file's container and streams.
    ///
    /// - Throws: `VideoForensicsError.probeFailed` if `ffprobe` can't read it.
    func probeJSON(_ path: String) throws -> Data {
        let result = try FFmpegTools.run(tools.ffprobe, arguments: [
            "-v", "error", "-print_format", "json", "-show_format", "-show_streams", "-i", Self.inputArgument(path),
        ])
        guard result.status == 0 else {
            throw VideoForensicsError.probeFailed("\(path): \(result.stderr.isEmpty ? "ffprobe exited with status \(result.status)" : result.stderr)")
        }
        return result.stdout
    }

    /// Parses `ffprobe -print_format json -show_format -show_streams`
    /// output, taking the first video stream that isn't embedded cover art.
    ///
    /// `ffprobe` writes most numbers as strings ("30000/1001", "12.345000",
    /// "N/A"); both forms are accepted, and anything unparseable is `nil`.
    public static func parseMetadata(json: Data, file: String) throws -> VideoMetadata {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            throw VideoForensicsError.probeFailed("\(file): ffprobe's output was not valid JSON")
        }
        let streams = (root["streams"] as? [[String: Any]]) ?? []
        let format = (root["format"] as? [String: Any]) ?? [:]

        let videoStreams = streams.filter { stream in
            let attachedPicture = int((stream["disposition"] as? [String: Any])?["attached_pic"]) == 1
            return string(stream["codec_type"]) == "video" && !attachedPicture
        }
        guard let stream = videoStreams.first else {
            throw VideoForensicsError.noVideoStream("\(file) has \(streams.isEmpty ? "no streams" : "no video stream (\(streams.compactMap { string($0["codec_type"]) }.joined(separator: ", ")))")")
        }
        guard let width = int(stream["width"]), let height = int(stream["height"]), width > 0, height > 0 else {
            throw VideoForensicsError.unsupportedVideo("\(file): the video stream has no frame size")
        }

        let streamTags = tags(stream["tags"])
        let formatTags = tags(format["tags"])
        let nominal = rate(string(stream["r_frame_rate"]))
        let average = rate(string(stream["avg_frame_rate"]))

        return VideoMetadata(
            formatName: string(format["format_name"]) ?? "unknown",
            formatLongName: string(format["format_long_name"]),
            streamIndex: int(stream["index"]) ?? 0,
            codec: string(stream["codec_name"]) ?? "unknown",
            codecLongName: string(stream["codec_long_name"]),
            profile: string(stream["profile"]),
            pixelFormat: string(stream["pix_fmt"]),
            width: width,
            height: height,
            frameRate: average ?? nominal,
            nominalFrameRate: nominal,
            duration: positive(double(stream["duration"])) ?? positive(double(format["duration"])),
            declaredFrameCount: int(stream["nb_frames"]).flatMap { $0 > 0 ? $0 : nil },
            bitRate: int(stream["bit_rate"]) ?? int(format["bit_rate"]),
            declaresBFrames: int(stream["has_b_frames"]).map { $0 > 0 },
            encoderTag: streamTags["encoder"] ?? formatTags["encoder"],
            creationTime: streamTags["creation_time"] ?? formatTags["creation_time"]
        )
    }

    // MARK: - Lenient value reading

    static func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed == "N/A" ? nil : trimmed
        }
        if let number = value as? Int { return String(number) }
        if let number = value as? Double { return String(number) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? Double { return number.isFinite ? number : nil }
        if let number = value as? Int { return Double(number) }
        guard let text = string(value), let number = Double(text), number.isFinite else { return nil }
        return number
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        guard let text = string(value) else { return nil }
        if let number = Int(text) { return number }
        guard let number = Double(text), number.isFinite, abs(number) < Double(Int.max) else { return nil }
        return Int(number)
    }

    /// A rational rate such as "30000/1001", or `nil` for "0/0" and the like.
    static func rate(_ text: String?) -> Double? {
        guard let text else { return nil }
        let parts = text.split(separator: "/")
        if parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator > 0 {
            return positive(numerator / denominator)
        }
        return positive(Double(text))
    }

    static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    /// Tags with lowercased keys (Matroska writes "ENCODER", MP4 "encoder").
    static func tags(_ value: Any?) -> [String: String] {
        guard let dictionary = value as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, raw) in dictionary {
            if let text = string(raw) { result[key.lowercased()] = text }
        }
        return result
    }
}
