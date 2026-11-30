import Foundation
import ImageDecoding

/// Video container formats recognized from a file's leading bytes.
///
/// Recognition only decides whether a file should go to video analysis
/// rather than image analysis; FFmpeg does the actual demuxing, so a
/// container listed here can hold any codec the installed FFmpeg supports.
/// HEIF/HEIC and AVIF still images share MP4's `ftyp` box, and are told
/// apart by its brands: they stay with image analysis.
public enum VideoContainer: String, Sendable, Codable, CaseIterable {
    /// ISO base media: MP4, M4V, 3GP/3G2.
    case mp4
    /// QuickTime (MOV).
    case quickTime
    case matroska
    case webm
    case avi
    /// MPEG transport stream, including 192-byte-packet M2TS.
    case mpegTS
    /// MPEG program stream (VOB, MPG).
    case mpegPS
    case flv

    /// A short name for messages and reports.
    public var displayName: String {
        switch self {
        case .mp4: return "MP4"
        case .quickTime: return "QuickTime"
        case .matroska: return "Matroska"
        case .webm: return "WebM"
        case .avi: return "AVI"
        case .mpegTS: return "MPEG-TS"
        case .mpegPS: return "MPEG-PS"
        case .flv: return "FLV"
        }
    }

    /// The conventional extensions of each container, lowercased, without
    /// the dot.
    public var fileExtensions: [String] {
        switch self {
        case .mp4: return ["mp4", "m4v", "3gp", "3g2"]
        case .quickTime: return ["mov", "qt"]
        case .matroska: return ["mkv"]
        case .webm: return ["webm"]
        case .avi: return ["avi"]
        case .mpegTS: return ["ts", "mts", "m2ts"]
        case .mpegPS: return ["mpg", "mpeg", "vob"]
        case .flv: return ["flv"]
        }
    }

    /// The container whose conventional extension is `fileExtension`.
    public static func forExtension(_ fileExtension: String) -> VideoContainer? {
        let lowered = fileExtension.lowercased()
        return allCases.first { $0.fileExtensions.contains(lowered) }
    }

    /// How many leading bytes `sniff` looks at.
    public static let headerLength = 4096

    /// The container `header` (a file's first bytes) belongs to, or `nil` if
    /// it isn't a recognized video container -- including when it's an
    /// HEIF or AVIF still image.
    public static func sniff(_ header: [UInt8]) -> VideoContainer? {
        if header.count >= 8, ascii(header, 4, 4) == "ftyp" {
            return isoBaseMedia(header)
        }
        if header.count >= 8, ["moov", "mdat", "wide", "free", "skip", "pnot"].contains(ascii(header, 4, 4)) {
            // A QuickTime file from before `ftyp` boxes.
            return .quickTime
        }
        if header.count >= 4, header[0] == 0x1A, header[1] == 0x45, header[2] == 0xDF, header[3] == 0xA3 {
            // EBML; the DocType element names the flavor.
            let prefix = String(decoding: header.prefix(64), as: UTF8.self)
            return prefix.contains("webm") ? .webm : .matroska
        }
        if header.count >= 12, ascii(header, 0, 4) == "RIFF", ascii(header, 8, 4) == "AVI " {
            return .avi
        }
        if header.count >= 4, header[0] == 0x46, header[1] == 0x4C, header[2] == 0x56, header[3] == 0x01 { // "FLV" 1
            return .flv
        }
        if header.count >= 4, header[0] == 0x00, header[1] == 0x00, header[2] == 0x01, header[3] == 0xBA {
            return .mpegPS
        }
        if syncBytes(header, packetSize: 188, offset: 0) || syncBytes(header, packetSize: 192, offset: 4) {
            return .mpegTS
        }
        return nil
    }

    /// The container of a file with leading bytes `header` and extension
    /// `fileExtension`: the sniffed container if there is one; otherwise,
    /// for a file whose bytes look like no known image format either (a
    /// truncated or damaged video, say), the one its extension names. Such a
    /// file then fails in `ffprobe` with a message about the file itself,
    /// rather than being rejected as an unrecognized image.
    public static func detect(header: [UInt8], fileExtension: String?) -> VideoContainer? {
        if let sniffed = sniff(header) {
            return sniffed
        }
        guard let fileExtension, let byExtension = forExtension(fileExtension) else { return nil }
        return looksLikeImage(header) ? nil : byExtension
    }

    /// The container of the file at `path`, read as `detect` does, or `nil`
    /// if it isn't a video (or can't be read at all).
    public static func detect(fileAt path: String) -> VideoContainer? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let header = [UInt8](handle.readData(ofLength: headerLength))
        let fileExtension = URL(fileURLWithPath: path).pathExtension
        return detect(header: header, fileExtension: fileExtension.isEmpty ? nil : fileExtension)
    }

    // MARK: - ISO base media

    /// Brands that mark an `ftyp` file as a video (or audio/video) movie.
    static let movieBrands: Set<String> = [
        "isom", "iso2", "iso3", "iso4", "iso5", "iso6", "iso8", "iso9",
        "mp41", "mp42", "mp71", "avc1", "M4V ", "M4VH", "M4VP", "dash", "MSNV",
        "f4v ", "mmp4", "NDAS", "XAVC", "qt  ",
    ]

    /// Brands of HEIF/HEIC and AVIF still images and image sequences.
    static let stillImageBrands: Set<String> = [
        "heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs",
        "mif1", "mif2", "msf1", "avif", "avis", "avio",
    ]

    private static func isoBaseMedia(_ header: [UInt8]) -> VideoContainer? {
        let declaredSize = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        let boxEnd = min(max(declaredSize, 12), header.count)
        guard boxEnd >= 12 else { return nil }
        let major = ascii(header, 8, 4)
        var brands = [major]
        var offset = 16
        while offset + 4 <= boxEnd {
            brands.append(ascii(header, offset, 4))
            offset += 4
        }

        if AudioContainer.audioBrands.contains(major) {
            // An MPEG-4 audio file (M4A): audio analysis takes it.
            return nil
        }
        if major == "qt  " {
            return .quickTime
        }
        if brands.contains(where: { movieBrands.contains($0) || $0.hasPrefix("3g") }) {
            return brands.contains("qt  ") ? .quickTime : .mp4
        }
        if brands.contains(where: stillImageBrands.contains) {
            return nil
        }
        // Some other ISO base media file; ffprobe will say what's in it.
        return .mp4
    }

    // MARK: - Helpers

    private static func ascii(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> String {
        guard offset >= 0, offset + length <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
    }

    /// Three consecutive transport-stream sync bytes (0x47) `packetSize`
    /// apart, starting at `offset`.
    private static func syncBytes(_ header: [UInt8], packetSize: Int, offset: Int) -> Bool {
        let positions = [offset, offset + packetSize, offset + 2 * packetSize]
        guard let last = positions.last, last < header.count else { return false }
        return positions.allSatisfy { header[$0] == 0x47 }
    }

    /// Whether `header` starts like one of the still-image formats image
    /// analysis reads, or like an ISO base media file `sniff` already ruled
    /// out as a movie (an AVIF still image, say).
    private static func looksLikeImage(_ header: [UInt8]) -> Bool {
        ImageFormat.detect(from: header) != nil || (header.count >= 8 && ascii(header, 4, 4) == "ftyp")
    }
}
