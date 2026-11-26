import Foundation
import ImageDecoding

/// One decoded, sampled frame.
public struct DecodedFrame: Sendable {
    /// Position in the sampling plan (0 for the first sampled frame).
    public let sample: Int
    /// Frame number in the video, in presentation order.
    public let frameNumber: Int
    /// Seconds from the first frame.
    public let time: Double
    /// The frame as 8-bit RGB.
    public let pixels: PixelBuffer
}

/// What `FrameExtractor.extract` delivered.
public struct FrameExtractionResult: Sendable, Equatable {
    /// How many sampled frames were decoded and handed out.
    public let deliveredFrames: Int
    /// How many the plan asked for.
    public let plannedFrames: Int
    /// What `ffmpeg` reported on the way, if anything (a damaged packet, a
    /// truncated file); empty for a clean decode.
    public let decoderMessages: String

    public var isComplete: Bool {
        deliveredFrames == plannedFrames
    }
}

/// Decodes a sampling plan's frames with `ffmpeg`.
///
/// One `ffmpeg` process decodes the stream once, front to back, keeps only
/// the planned frames (its `select` filter, by frame number), optionally
/// scales them down, and writes them as raw RGB to a pipe. Frames are read
/// off the pipe and handed out one at a time, so memory use stays at about
/// one frame no matter how many are sampled, and `ffmpeg` stops as soon as
/// the last planned frame has been written.
public struct FrameExtractor: Sendable {
    public let tools: FFmpegTools
    /// `ffmpeg`'s major version (`FFmpegTools.majorVersion`), which decides
    /// how to ask for frames to be passed through untouched: `-fps_mode`
    /// from FFmpeg 6 on, `-vsync` before. `nil` (a build from git) is taken
    /// to be recent.
    public let ffmpegMajorVersion: Int?

    public init(tools: FFmpegTools, ffmpegMajorVersion: Int? = nil) {
        self.tools = tools
        self.ffmpegMajorVersion = ffmpegMajorVersion
    }

    /// The size frames are decoded at: the video's own, or scaled down
    /// (keeping the aspect ratio) so the larger side is at most
    /// `maximumDimension`, when that's positive.
    public static func outputSize(width: Int, height: Int, maximumDimension: Int) -> (width: Int, height: Int) {
        let larger = max(width, height)
        guard maximumDimension > 0, larger > maximumDimension else { return (width, height) }
        let scale = Double(maximumDimension) / Double(larger)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// The `ffmpeg` arguments that decode `frameNumbers` of stream
    /// `streamIndex` of `input` to raw RGB on standard output.
    static func arguments(input: String, streamIndex: Int, frameNumbers: [Int], sourceSize: (width: Int, height: Int), outputSize: (width: Int, height: Int), ffmpegMajorVersion: Int?) -> [String] {
        // `select` keeps the frames whose number matches; commas inside the
        // expression are escaped so the filtergraph doesn't split on them.
        let expression = frameNumbers.map { "eq(n\\,\($0))" }.joined(separator: "+")
        var filter = "select='\(expression)'"
        if outputSize != sourceSize {
            filter += ",scale=\(outputSize.width):\(outputSize.height):flags=area"
        }
        let passthrough = (ffmpegMajorVersion ?? Int.max) >= 6 ? ["-fps_mode", "passthrough"] : ["-vsync", "0"]
        return ["-v", "error", "-nostdin", "-noautorotate", "-i", input, "-map", "0:\(streamIndex)", "-vf", filter]
            + passthrough
            + ["-frames:v", String(frameNumbers.count), "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]
    }

    /// Decodes the frames `plan` lists from the video at `path`, handing
    /// each to `handle` in order as soon as it's decoded.
    ///
    /// - Returns: How many frames were delivered. A video that's damaged
    ///   partway through delivers the frames before the damage and reports
    ///   what `ffmpeg` said, rather than failing outright.
    /// - Throws: `VideoForensicsError.decodeFailed` if no frame at all could
    ///   be decoded, or whatever `handle` throws.
    @discardableResult
    public func extract(path: String, metadata: VideoMetadata, plan: FrameSamplingPlan, maximumDimension: Int, handle: (DecodedFrame) throws -> Void) throws -> FrameExtractionResult {
        guard !plan.frameNumbers.isEmpty else {
            return FrameExtractionResult(deliveredFrames: 0, plannedFrames: 0, decoderMessages: "")
        }
        let size = Self.outputSize(width: metadata.width, height: metadata.height, maximumDimension: maximumDimension)
        let frameBytes = size.width * size.height * 3
        let arguments = Self.arguments(input: VideoProbe.inputArgument(path), streamIndex: metadata.streamIndex, frameNumbers: plan.frameNumbers,
                                       sourceSize: (metadata.width, metadata.height), outputSize: size, ffmpegMajorVersion: ffmpegMajorVersion)

        var delivered = 0
        let (status, messages) = try FFmpegTools.runStreaming(tools.ffmpeg, arguments: arguments) { output in
            while delivered < plan.frameNumbers.count, let bytes = try Self.read(exactly: frameBytes, from: output) {
                let pixels = try PixelBuffer(width: size.width, height: size.height, channels: 3, pixels: bytes)
                try handle(DecodedFrame(sample: delivered, frameNumber: plan.frameNumbers[delivered], time: plan.frameTimes[delivered], pixels: pixels))
                delivered += 1
            }
        }

        guard delivered > 0 else {
            let reason = messages.isEmpty ? "ffmpeg exited with status \(status) without producing a frame" : messages
            throw VideoForensicsError.decodeFailed("\(path): \(reason)")
        }
        var notes = messages
        if status != 0, notes.isEmpty {
            notes = "ffmpeg exited with status \(status)"
        }
        return FrameExtractionResult(deliveredFrames: delivered, plannedFrames: plan.frameNumbers.count, decoderMessages: notes)
    }

    /// Exactly `count` bytes from `handle`, or `nil` at the end of the
    /// stream (a partial frame at the very end is dropped).
    static func read(exactly count: Int, from handle: FileHandle) throws -> [UInt8]? {
        var buffer = [UInt8]()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            guard let chunk = try handle.read(upToCount: count - buffer.count), !chunk.isEmpty else { return nil }
            buffer.append(contentsOf: chunk)
        }
        return buffer
    }
}
