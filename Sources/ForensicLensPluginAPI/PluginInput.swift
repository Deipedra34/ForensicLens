/// What a detector can examine.
public enum PluginInputKind: String, Codable, Sendable, CaseIterable {
    /// A still image.
    case image
    /// A frame sampled from a video. Its findings are folded into the
    /// video's timeline, like those of the built-in image checks.
    case video
    /// A video's audio track, or an audio file, as mono samples.
    case audio
}

/// Decoded pixels: 8 bits per channel, rows top to bottom, channels
/// interleaved (1 for grayscale, 3 for RGB).
public struct PluginPixels: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let channels: Int
    /// `width * height * channels` bytes.
    public let bytes: [UInt8]

    public init(width: Int, height: Int, channels: Int, bytes: [UInt8]) {
        self.width = width
        self.height = height
        self.channels = channels
        self.bytes = bytes
    }

    /// The value of `channel` at `(x, y)`, or 0 outside the image.
    public func value(x: Int, y: Int, channel: Int = 0) -> UInt8 {
        guard x >= 0, x < width, y >= 0, y < height, channel >= 0, channel < channels else { return 0 }
        let index = (y * width + x) * channels + channel
        return index < bytes.count ? bytes[index] : 0
    }

    /// The luma (Rec. 601) at `(x, y)`, or the gray value for one channel.
    public func luma(x: Int, y: Int) -> Double {
        guard channels >= 3 else { return Double(value(x: x, y: y)) }
        return 0.299 * Double(value(x: x, y: y, channel: 0)) + 0.587 * Double(value(x: x, y: y, channel: 1)) + 0.114 * Double(value(x: x, y: y, channel: 2))
    }
}

/// Decoded audio: mono samples in -1...1.
public struct PluginAudio: Sendable, Equatable {
    public let sampleRate: Int
    public let samples: [Float]

    public init(sampleRate: Int, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    /// Length in seconds.
    public var duration: Double {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }
}

/// Everything a detector is given: the decoded content and what's known
/// about where it came from.
public struct PluginInput: Sendable, Equatable {
    public let kind: PluginInputKind
    /// Set for `image` and `video` inputs.
    public let pixels: PluginPixels?
    /// Set for `audio` inputs.
    public let audio: PluginAudio?
    /// Facts about the input, as text. Keys a host may set: "format" (an
    /// image's container), "codec", "frameNumber" and "time" (for a video
    /// frame), "channels" and "originalSampleRate" (for audio). Detectors
    /// must not rely on any key being present.
    public let metadata: [String: String]

    public init(kind: PluginInputKind, pixels: PluginPixels? = nil, audio: PluginAudio? = nil, metadata: [String: String] = [:]) {
        self.kind = kind
        self.pixels = pixels
        self.audio = audio
        self.metadata = metadata
    }
}
