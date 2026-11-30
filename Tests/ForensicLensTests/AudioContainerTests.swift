import XCTest
import ImageDecoding
@testable import VideoForensics

/// Recognizing standalone audio files, and telling them apart from videos
/// and images that share their container families.
final class AudioContainerTests: XCTestCase {
    private func ftyp(_ major: String, _ compatible: [String]) -> [UInt8] {
        var bytes: [UInt8] = [0, 0, 0, UInt8(16 + 4 * compatible.count)] + Array("ftyp".utf8) + Array(major.utf8) + [0, 0, 0, 0]
        for brand in compatible { bytes += Array(brand.utf8) }
        return bytes
    }

    func testAudioFormatsAreRecognizedByTheirSignatures() {
        XCTAssertEqual(AudioContainer.sniff(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8)), .wav)
        XCTAssertEqual(AudioContainer.sniff(Array("FORM".utf8) + [0, 0, 0, 0] + Array("AIFFCOMM".utf8)), .aiff)
        XCTAssertEqual(AudioContainer.sniff(Array("fLaC".utf8) + [0, 0, 0, 34]), .flac)
        XCTAssertEqual(AudioContainer.sniff(Array("OggS".utf8) + [0, 2]), .ogg)
        XCTAssertEqual(AudioContainer.sniff(Array("ID3".utf8) + [4, 0, 0]), .mp3)
        XCTAssertEqual(AudioContainer.sniff([0xFF, 0xFB, 0x90, 0x64]), .mp3, "MPEG-1 layer III, 128 kbit/s, 44.1 kHz")
        XCTAssertEqual(AudioContainer.sniff([0xFF, 0xF1, 0x50, 0x80]), .aac, "ADTS")
        XCTAssertEqual(AudioContainer.sniff(ftyp("M4A ", ["M4A ", "mp42", "isom"])), .m4a)
    }

    func testLookalikesAreNotAudio() {
        XCTAssertNil(AudioContainer.sniff([0xFF, 0xD8, 0xFF, 0xE0]), "JPEG")
        XCTAssertNil(AudioContainer.sniff([0xFF, 0xFF, 0xF0, 0x00]), "an invalid MPEG audio header (bad bitrate index)")
        XCTAssertNil(AudioContainer.sniff(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8 ".utf8)), "WebP")
        XCTAssertNil(AudioContainer.sniff(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("AVI LIST".utf8)), "AVI")
        XCTAssertNil(AudioContainer.sniff(ftyp("isom", ["isom", "avc1"])), "an MP4 movie")
    }

    func testM4AIsAudioAndNotVideo() {
        let m4a = ftyp("M4A ", ["M4A ", "mp42", "isom"])
        XCTAssertNil(VideoContainer.sniff(m4a), "even with isom among its compatible brands")
        XCTAssertNil(VideoContainer.detect(header: m4a, fileExtension: "mp4"))
        XCTAssertEqual(AudioContainer.detect(header: m4a, fileExtension: "mp4"), .m4a)
        XCTAssertEqual(VideoContainer.sniff(ftyp("mp42", ["mp42", "isom"])), .mp4, "an MP4 with another major brand still goes to video first")
    }

    func testTheExtensionDecidesForAnUnreadableHeader() {
        XCTAssertEqual(AudioContainer.detect(header: [1, 2, 3, 4], fileExtension: "MP3"), .mp3)
        XCTAssertEqual(AudioContainer.detect(header: [], fileExtension: "opus"), .ogg)
        XCTAssertNil(AudioContainer.detect(header: [0xFF, 0xD8, 0xFF, 0xE0], fileExtension: "wav"), "a JPEG renamed .wav is still a JPEG")
        XCTAssertNil(AudioContainer.detect(header: [1, 2, 3, 4], fileExtension: "txt"))
        XCTAssertNil(VideoContainer.detect(header: [1, 2, 3, 4], fileExtension: "mp3"))
    }

    func testDetectingAFileOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("audio-sniff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("take.bin")
        try Data(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8)).write(to: file)
        XCTAssertEqual(AudioContainer.detect(fileAt: file.path), .wav)
        XCTAssertNil(VideoContainer.detect(fileAt: file.path))
        XCTAssertNil(AudioContainer.detect(fileAt: directory.appendingPathComponent("missing.wav").path))
    }
}
