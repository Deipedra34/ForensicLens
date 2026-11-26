import XCTest
import ImageDecoding
@testable import VideoForensics

/// Recognizing video files and reading what `ffprobe` says about them.
/// Everything here works on bytes and canned `ffprobe` output, so it runs
/// whether or not FFmpeg is installed.
final class VideoProbeTests: XCTestCase {
    // MARK: - Container sniffing

    private func ftyp(_ major: String, _ compatible: [String]) -> [UInt8] {
        let size = 16 + 4 * compatible.count
        var bytes: [UInt8] = [0, 0, 0, UInt8(size)] + Array("ftyp".utf8) + Array(major.utf8) + [0, 0, 0, 0]
        for brand in compatible { bytes += Array(brand.utf8) }
        return bytes + [0, 0, 0, 8] + Array("free".utf8)
    }

    func testISOBaseMediaMoviesAreVideosAndHEIFStillsAreNot() {
        XCTAssertEqual(VideoContainer.sniff(ftyp("isom", ["isom", "iso2", "avc1", "mp41"])), .mp4)
        XCTAssertEqual(VideoContainer.sniff(ftyp("mp42", ["mp42", "isom"])), .mp4)
        XCTAssertEqual(VideoContainer.sniff(ftyp("qt  ", ["qt  "])), .quickTime)
        XCTAssertEqual(VideoContainer.sniff(ftyp("3gp5", ["3gp5", "isom"])), .mp4)
        XCTAssertNil(VideoContainer.sniff(ftyp("heic", ["mif1", "heic"])), "an iPhone photo")
        XCTAssertNil(VideoContainer.sniff(ftyp("avif", ["avif", "mif1", "miaf"])))
        XCTAssertNil(VideoContainer.sniff(ftyp("msf1", ["msf1", "hevc"])), "an HEIF image sequence (burst/live photo still)")
        XCTAssertEqual(ImageFormat.detect(from: ftyp("heic", ["mif1", "heic"])), .heif, "image analysis still claims it")
    }

    func testOtherContainersAreRecognizedByTheirSignatures() {
        let ebml: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0x82, 0x88] + Array("matroska".utf8)
        XCTAssertEqual(VideoContainer.sniff(ebml), .matroska)
        XCTAssertEqual(VideoContainer.sniff([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82, 0x84] + Array("webm".utf8)), .webm)
        XCTAssertEqual(VideoContainer.sniff(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("AVI LIST".utf8)), .avi)
        XCTAssertNil(VideoContainer.sniff(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8 ".utf8)), "WebP is an image")
        XCTAssertEqual(VideoContainer.sniff(Array("FLV".utf8) + [1, 5, 0, 0, 0, 9]), .flv)
        XCTAssertEqual(VideoContainer.sniff([0x00, 0x00, 0x01, 0xBA, 0x44]), .mpegPS)
        XCTAssertEqual(VideoContainer.sniff([0, 0, 0, 0x14] + Array("moov".utf8)), .quickTime, "a QuickTime file without ftyp")

        var transport = [UInt8](repeating: 0xFF, count: 600)
        for offset in [0, 188, 376] { transport[offset] = 0x47 }
        XCTAssertEqual(VideoContainer.sniff(transport), .mpegTS)
        var m2ts = [UInt8](repeating: 0xFF, count: 600)
        for offset in [4, 196, 388] { m2ts[offset] = 0x47 }
        XCTAssertEqual(VideoContainer.sniff(m2ts), .mpegTS, "192-byte packets with a timecode prefix")
        XCTAssertNil(VideoContainer.sniff([0x47] + [UInt8](repeating: 0, count: 100)), "one sync byte isn't enough")
    }

    func testImagesAreNeverTakenForVideos() {
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 16] + Array("JFIF".utf8)
        XCTAssertNil(VideoContainer.sniff(jpeg))
        XCTAssertNil(VideoContainer.detect(header: jpeg, fileExtension: "mp4"), "a JPEG renamed .mp4 is still a JPEG")
        XCTAssertNil(VideoContainer.detect(header: Array("BM".utf8) + [0, 0], fileExtension: "mov"))
        XCTAssertNil(VideoContainer.detect(header: ftyp("heic", ["mif1", "heic"]), fileExtension: "mov"))
    }

    func testTheExtensionDecidesForAFileWithNoRecognizableHeader() {
        XCTAssertEqual(VideoContainer.detect(header: [0, 1, 2, 3, 4, 5, 6, 7], fileExtension: "MKV"), .matroska, "a damaged video goes to ffprobe, which can say what's wrong")
        XCTAssertEqual(VideoContainer.detect(header: [], fileExtension: "mp4"), .mp4)
        XCTAssertNil(VideoContainer.detect(header: [0, 1, 2, 3], fileExtension: "txt"))
        XCTAssertNil(VideoContainer.detect(header: [0, 1, 2, 3], fileExtension: nil))
        XCTAssertEqual(VideoContainer.forExtension("M2TS"), .mpegTS)
    }

    func testDetectingAFileOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("video-sniff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("clip.bin")
        try Data(ftyp("isom", ["isom", "avc1"])).write(to: movie)
        XCTAssertEqual(VideoContainer.detect(fileAt: movie.path), .mp4, "sniffed from the bytes, whatever the name")
        XCTAssertNil(VideoContainer.detect(fileAt: directory.appendingPathComponent("missing.mp4").path))
    }

    // MARK: - ffprobe metadata

    private let probeJSON = #"""
    {
        "streams": [
            {"index": 0, "codec_name": "aac", "codec_type": "audio", "sample_rate": "48000"},
            {"index": 1, "codec_name": "h264", "codec_long_name": "H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10", "profile": "High",
             "codec_type": "video", "width": 1920, "height": 1080, "has_b_frames": 2, "pix_fmt": "yuv420p",
             "r_frame_rate": "30000/1001", "avg_frame_rate": "30000/1001", "duration": "12.345000", "bit_rate": "8000000", "nb_frames": "370",
             "disposition": {"default": 1, "attached_pic": 0}, "tags": {"creation_time": "2026-11-01T10:00:00.000000Z", "handler_name": "VideoHandler"}},
            {"index": 2, "codec_name": "mjpeg", "codec_type": "video", "width": 300, "height": 300, "disposition": {"attached_pic": 1}}
        ],
        "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2", "format_long_name": "QuickTime / MOV", "duration": "12.400000", "bit_rate": "8100000",
                   "tags": {"major_brand": "isom", "encoder": "Lavf60.16.100"}}
    }
    """#

    func testMetadataComesFromTheFirstRealVideoStream() throws {
        let metadata = try VideoProbe.parseMetadata(json: Data(probeJSON.utf8), file: "clip.mp4")
        XCTAssertEqual(metadata.streamIndex, 1)
        XCTAssertEqual(metadata.codec, "h264")
        XCTAssertEqual(metadata.profile, "High")
        XCTAssertEqual(metadata.width, 1920)
        XCTAssertEqual(metadata.height, 1080)
        XCTAssertEqual(try XCTUnwrap(metadata.frameRate), 29.97, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(metadata.duration), 12.345, accuracy: 1e-9, "the stream's duration before the container's")
        XCTAssertEqual(metadata.declaredFrameCount, 370)
        XCTAssertEqual(metadata.bitRate, 8_000_000)
        XCTAssertEqual(metadata.declaresBFrames, true)
        XCTAssertEqual(metadata.encoderTag, "Lavf60.16.100", "the container's tag when the stream has none")
        XCTAssertEqual(metadata.creationTime, "2026-11-01T10:00:00.000000Z")
        XCTAssertEqual(metadata.formatName, "mov,mp4,m4a,3gp,3g2,mj2")
        XCTAssertFalse(metadata.isIntraOnlyCodec)
        XCTAssertFalse(metadata.isJPEGBased)
    }

    func testMissingAndNotAvailableValuesStayUnknown() throws {
        let json = #"{"streams": [{"index": 0, "codec_type": "video", "codec_name": "mjpeg", "width": "640", "height": "480", "r_frame_rate": "0/0", "avg_frame_rate": "N/A", "duration": "N/A", "tags": {"ENCODER": "Camera 1.2"}}], "format": {}}"#
        let metadata = try VideoProbe.parseMetadata(json: Data(json.utf8), file: "cam.avi")
        XCTAssertEqual(metadata.width, 640, "numbers written as strings are read too")
        XCTAssertNil(metadata.frameRate)
        XCTAssertNil(metadata.duration)
        XCTAssertNil(metadata.declaredFrameCount)
        XCTAssertEqual(metadata.encoderTag, "Camera 1.2", "Matroska-style upper-case tag keys")
        XCTAssertEqual(metadata.formatName, "unknown")
        XCTAssertTrue(metadata.isIntraOnlyCodec)
        XCTAssertTrue(metadata.isJPEGBased)
    }

    func testFilesWithoutAUsableVideoStreamFailClearly() {
        XCTAssertThrowsError(try VideoProbe.parseMetadata(json: Data(#"{"streams": [{"codec_type": "audio"}], "format": {}}"#.utf8), file: "song.m4a")) { error in
            XCTAssertEqual(error as? VideoForensicsError, .noVideoStream("song.m4a has no video stream (audio)"))
        }
        XCTAssertThrowsError(try VideoProbe.parseMetadata(json: Data(#"{"streams": [], "format": {}}"#.utf8), file: "x.mp4")) { error in
            XCTAssertEqual(error as? VideoForensicsError, .noVideoStream("x.mp4 has no streams"))
        }
        XCTAssertThrowsError(try VideoProbe.parseMetadata(json: Data(#"{"streams": [{"codec_type": "video", "width": 0, "height": 0}]}"#.utf8), file: "x.mp4")) { error in
            guard case .unsupportedVideo? = error as? VideoForensicsError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try VideoProbe.parseMetadata(json: Data("not json".utf8), file: "x.mp4")) { error in
            guard case .probeFailed(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.hasPrefix("x.mp4"), message)
        }
    }

    func testRatesAndInputArguments() {
        XCTAssertEqual(try XCTUnwrap(VideoProbe.rate("25/1")), 25)
        XCTAssertNil(VideoProbe.rate("0/0"))
        XCTAssertNil(VideoProbe.rate("1/0"))
        XCTAssertEqual(VideoProbe.rate("24"), 24)
        XCTAssertTrue(VideoProbe.inputArgument("-odd:name.mp4").hasPrefix("file:"), "never read as an option or a protocol")
    }

    // MARK: - Packets

    func testPacketsParseFromCompactOutput() throws {
        let text = """
        pts_time=0.066667|dts_time=0.000000|duration_time=0.033333|size=51234|flags=K__
        pts_time=0.166667|dts_time=0.033333|duration_time=0.033333|size=8123|flags=___
        pts_time=0.100000|dts_time=0.066667|duration_time=N/A|size=2048|flags=__C
        side_data|ignored
        pts_time=N/A|dts_time=N/A|size=1500|flags=_D_
        """
        let packets = PacketRecord.parseCompact(text)
        XCTAssertEqual(packets.count, 4)
        XCTAssertEqual(packets[0], PacketRecord(index: 0, pts: 0.066667, dts: 0, duration: 0.033333, size: 51234, isKeyframe: true))
        XCTAssertFalse(packets[1].isKeyframe)
        XCTAssertTrue(packets[2].isCorrupt)
        XCTAssertNil(packets[2].duration)
        XCTAssertNil(packets[3].time)
        XCTAssertEqual(packets[3].index, 3)

        let display = PacketRecord.presentationOrder(packets).map(\.index)
        XCTAssertEqual(display, [0, 2, 3, 1], "B-frame reordering undone; an untimed packet stays after the one decoded before it")
    }
}
