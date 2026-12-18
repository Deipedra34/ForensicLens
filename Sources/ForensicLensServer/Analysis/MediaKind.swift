import Foundation
import ImageDecoding
import VideoForensics

/// What kind of media an uploaded file is, decided exactly as the CLI
/// decides it: a recognized video container (from the leading bytes, or
/// for an unreadable header the extension) is video, then a recognized
/// audio container is audio, and anything else with a recognized image
/// signature is an image.
enum MediaKind: String, Codable, Sendable, CaseIterable {
    case image
    case video
    case audio

    /// Bytes read to recognize an image; every supported signature fits.
    private static let imageHeaderLength = 64

    /// The kind of the file at `path`, or `nil` when it's none ForensicLens
    /// can analyze.
    static func detect(fileAt path: String) -> MediaKind? {
        if VideoContainer.detect(fileAt: path) != nil {
            return .video
        }
        if AudioContainer.detect(fileAt: path) != nil {
            return .audio
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let header = [UInt8](handle.readData(ofLength: imageHeaderLength))
        return ImageFormat.detect(from: header) != nil ? .image : nil
    }

    /// Images are fast enough to analyze while the request waits; video
    /// and audio go through the job queue.
    var isAnalyzedSynchronously: Bool {
        self == .image
    }
}
