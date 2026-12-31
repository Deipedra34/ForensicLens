import ImageDecoding
import VideoForensics

/// `forensiclens-cli formats`: the image formats this build recognizes, how
/// each is decoded, and -- for HEIF/HEIC and WebP, whose codec libraries are
/// loaded at run time -- whether that library was found; then the video and
/// audio formats, and whether the ffmpeg and ffprobe they need were found.
/// Mostly a setup check: it's how a user confirms `brew install libheif` or
/// `brew install ffmpeg` (or the apt equivalent) actually took effect.
enum FormatsCommand {
    static func report() -> String {
        var lines = ["Image formats recognized by this build:", ""]
        let rows: [(name: String, formats: [ImageFormat], support: String)] = [
            ("BMP", [.bmp], "decoded (built in): every analyzer"),
            ("PPM/PGM", [.ppm, .pgm], "decoded (built in): every analyzer"),
            ("JPEG", [.jpeg], "decoded (built in): every analyzer; CMYK, 12-bit, lossless and arithmetic-coded JPEGs get metadata analysis only"),
            ("PNG", [.png], "decoded (built in): every analyzer"),
            ("HEIF/HEIC", [.heif], codecSupport(.libheif)),
            ("WebP", [.webp], codecSupport(.libwebp)),
        ]
        for row in rows {
            let extensions = row.formats.flatMap(\.fileExtensions).map { ".\($0)" }.joined(separator: " ")
            lines.append(padded(row.name, to: 11) + padded(extensions, to: 20) + row.support)
        }
        lines.append("")
        lines.append("HEIF/HEIC and WebP skip the JPEG-specific analyzers (ELA, double compression, JPEG ghost),")
        lines.append("which report \"not applicable\" for them; every other analyzer runs on the decoded pixels.")
        lines.append("Set decoding.jpegPixels: false in the config file to analyze only JPEG metadata, as before 3.7.")
        lines.append("To check one file -- does it decode, and if not why; a JPEG's coding and quality -- run")
        lines.append("forensiclens-cli info <image-path>.")

        lines.append("")
        lines.append("Video and audio formats (decoded by ffmpeg and ffprobe, run as separate programs):")
        lines.append("")
        lines.append(padded("FFmpeg", to: 11) + ffmpegSupport())
        lines.append("")
        for container in VideoContainer.allCases {
            lines.append(padded(container.displayName, to: 11) + padded(extensions(container.fileExtensions), to: 20) + "video: frames, encoding structure, and its audio track")
        }
        for container in AudioContainer.allCases {
            lines.append(padded(container.displayName, to: 11) + padded(extensions(container.fileExtensions), to: 20) + "audio")
        }
        return lines.joined(separator: "\n")
    }

    /// Whether ffmpeg and ffprobe were found (on `FORENSICLENS_FFMPEG_PATH`,
    /// `PATH`, or the usual install locations; a config file's
    /// `video.ffmpegPath` isn't read here).
    private static func ffmpegSupport() -> String {
        guard let tools = try? FFmpegTools.locate() else {
            return "NOT AVAILABLE: video and audio files can't be analyzed until FFmpeg is installed (see README.md, \"Video Forensics\")"
        }
        return "found: \(tools.versionLine() ?? tools.ffmpeg.path)"
    }

    private static func extensions(_ list: [String]) -> String {
        list.map { ".\($0)" }.joined(separator: " ")
    }

    private static func codecSupport(_ library: CodecLibrary) -> String {
        switch library.status {
        case .available(let description):
            return "decoded by \(description)"
        case .unavailable(let reason):
            return "NOT AVAILABLE: \(reason). \(library.installHint)"
        }
    }

    private static func padded(_ text: String, to width: Int) -> String {
        text.count >= width ? text + " " : text + String(repeating: " ", count: width - text.count)
    }
}
