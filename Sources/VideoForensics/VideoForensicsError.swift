/// Why a video couldn't be analyzed.
///
/// Every failure in this module surfaces as one of these, with a message
/// meant for the person running the tool: which file, what went wrong, and
/// where it helps, what to do about it. Nothing here force-unwraps or traps
/// on a corrupt or unexpected file; it ends up as `probeFailed`,
/// `unsupportedVideo`, or `decodeFailed` instead.
public enum VideoForensicsError: Error, Equatable, CustomStringConvertible {
    /// `ffmpeg` or `ffprobe` couldn't be found or started.
    case ffmpegUnavailable(String)
    /// The file isn't a video container this module recognizes.
    case notAVideo(String)
    /// `ffprobe` couldn't read the file: corrupt, truncated, or not media.
    case probeFailed(String)
    /// The file is media, but not something this module can analyze (no
    /// decodable frames, zero dimensions, an unknown frame rate, ...).
    case unsupportedVideo(String)
    /// The file has no video stream at all (an audio-only file, say).
    case noVideoStream(String)
    /// `ffmpeg` started but failed while decoding frames.
    case decodeFailed(String)
    /// A `video:` config setting is missing a valid value.
    case invalidConfig(String)
    /// The file has no audio stream (when only audio analysis applies).
    case noAudioStream(String)
    /// The audio stream can't be analyzed (no sample rate, nothing decodable).
    case unsupportedAudio(String)

    public var description: String {
        switch self {
        case .ffmpegUnavailable(let detail):
            return "FFmpeg is not available: \(detail). Video analysis runs the ffmpeg and ffprobe executables; install FFmpeg (see README.md, \"Video Forensics\"), or point FORENSICLENS_FFMPEG_PATH / FORENSICLENS_FFPROBE_PATH or the video.ffmpegPath setting at them."
        case .notAVideo(let detail):
            return "Not a video file: \(detail)"
        case .probeFailed(let detail):
            return "Could not read the video: \(detail)"
        case .unsupportedVideo(let detail):
            return "Unsupported video: \(detail)"
        case .noVideoStream(let detail):
            return "No video stream: \(detail)"
        case .decodeFailed(let detail):
            return "Could not decode the video's frames: \(detail)"
        case .invalidConfig(let detail):
            return "Invalid config: \(detail)"
        case .noAudioStream(let detail):
            return "No audio stream: \(detail)"
        case .unsupportedAudio(let detail):
            return "Unsupported audio: \(detail)"
        }
    }
}
