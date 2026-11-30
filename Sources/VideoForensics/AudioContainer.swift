import Foundation
import ImageDecoding

/// Audio file formats recognized from a file's leading bytes.
///
/// As with video, recognition only routes a file to audio analysis; FFmpeg
/// does the demuxing and decoding, so any codec the installed FFmpeg reads
/// inside these containers works. Matroska audio (MKA), WebM audio, and
/// audio-only MP4/MOV files are recognized as video containers first and
/// fall back to audio analysis when they turn out to have no video stream.
public enum AudioContainer: String, Sendable, Codable, CaseIterable {
    /// RIFF WAVE: usually uncompressed PCM.
    case wav
    /// AIFF / AIFC.
    case aiff
    /// MPEG audio (MP3), with or without an ID3 tag.
    case mp3
    /// Raw AAC in ADTS framing.
    case aac
    /// AAC or ALAC in an MPEG-4 audio file (M4A, M4B).
    case m4a
    case flac
    /// Ogg: Vorbis, Opus, or FLAC.
    case ogg

    public var displayName: String {
        switch self {
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .mp3: return "MP3"
        case .aac: return "AAC (ADTS)"
        case .m4a: return "M4A"
        case .flac: return "FLAC"
        case .ogg: return "Ogg"
        }
    }

    public var fileExtensions: [String] {
        switch self {
        case .wav: return ["wav", "wave"]
        case .aiff: return ["aiff", "aif", "aifc"]
        case .mp3: return ["mp3"]
        case .aac: return ["aac"]
        case .m4a: return ["m4a", "m4b"]
        case .flac: return ["flac"]
        case .ogg: return ["ogg", "oga", "opus"]
        }
    }

    public static func forExtension(_ fileExtension: String) -> AudioContainer? {
        let lowered = fileExtension.lowercased()
        return allCases.first { $0.fileExtensions.contains(lowered) }
    }

    /// `ftyp` major brands of MPEG-4 audio files.
    static let audioBrands: Set<String> = ["M4A ", "M4B ", "M4P ", "F4A ", "F4B "]

    /// The format `header` (a file's first bytes) belongs to, or `nil`.
    public static func sniff(_ header: [UInt8]) -> AudioContainer? {
        if header.count >= 12, ascii(header, 0, 4) == "RIFF", ascii(header, 8, 4) == "WAVE" { return .wav }
        if header.count >= 12, ascii(header, 0, 4) == "FORM", ["AIFF", "AIFC"].contains(ascii(header, 8, 4)) { return .aiff }
        if header.count >= 4, ascii(header, 0, 4) == "fLaC" { return .flac }
        if header.count >= 4, ascii(header, 0, 4) == "OggS" { return .ogg }
        if header.count >= 12, ascii(header, 4, 4) == "ftyp", audioBrands.contains(ascii(header, 8, 4)) { return .m4a }
        if header.count >= 3, ascii(header, 0, 3) == "ID3" { return .mp3 }
        if header.count >= 3, header[0] == 0xFF {
            let second = header[1]
            if second & 0xF6 == 0xF0 { return .aac } // ADTS: sync, layer 00
            let layer = (second >> 1) & 0x3
            let bitrateIndex = header[2] >> 4
            let rateIndex = (header[2] >> 2) & 0x3
            if second & 0xE0 == 0xE0, layer != 0, bitrateIndex != 0xF, rateIndex != 0x3 { return .mp3 }
        }
        return nil
    }

    /// The format of a file with leading bytes `header` and extension
    /// `fileExtension`: the sniffed one, or -- for a header no image format
    /// claims either -- the one its extension names.
    public static func detect(header: [UInt8], fileExtension: String?) -> AudioContainer? {
        if let sniffed = sniff(header) { return sniffed }
        guard let fileExtension, let byExtension = forExtension(fileExtension) else { return nil }
        return ImageFormat.detect(from: header) == nil ? byExtension : nil
    }

    /// The format of the file at `path`, or `nil` if it isn't audio (or
    /// can't be read).
    public static func detect(fileAt path: String) -> AudioContainer? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let header = [UInt8](handle.readData(ofLength: 64))
        let fileExtension = URL(fileURLWithPath: path).pathExtension
        return detect(header: header, fileExtension: fileExtension.isEmpty ? nil : fileExtension)
    }

    private static func ascii(_ bytes: [UInt8], _ offset: Int, _ length: Int) -> String {
        guard offset >= 0, offset + length <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<(offset + length)], as: UTF8.self)
    }
}
