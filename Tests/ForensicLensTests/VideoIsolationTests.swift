import XCTest
import ForensicLens
import ImageDecoding
@testable import VideoForensics

/// Video support is optional and kept apart: the image library doesn't
/// depend on it or know about it, image results don't change because it
/// exists, and without FFmpeg a video fails with a clear message while
/// images work as always. (CI also builds the image library alone and runs
/// the whole suite with no FFmpeg installed.)
final class VideoIsolationTests: XCTestCase {
    private let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testTheImageLibraryNeverReachesIntoTheVideoModule() throws {
        let sources = repositoryRoot.appendingPathComponent("Sources/ForensicLens")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("import VideoForensics"), file.lastPathComponent)
            XCTAssertFalse(text.contains("ffmpeg") || text.contains("ffprobe"), "\(file.lastPathComponent) mentions FFmpeg")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20)

        // The ForensicLens target depends on ImageDecoding alone.
        let manifest = try String(contentsOf: repositoryRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        let compact = manifest.filter { !$0.isWhitespace }
        XCTAssertTrue(compact.contains(#".target(name:"ForensicLens",dependencies:["ImageDecoding"],path:"Sources/ForensicLens")"#), "the ForensicLens target gained a dependency")
    }

    func testTheImageEngineKnowsNothingAboutVideo() {
        let ids = ForensicLensEngine().availableAnalyzerIDs
        XCTAssertFalse(ids.contains("gop"))
        XCTAssertFalse(ids.contains("prnutemporal"))
        XCTAssertFalse(DetectorCatalog.builtIn.profiles.contains { $0.analyzerID == "gop" || $0.analyzerID == "prnutemporal" })
        XCTAssertEqual(VideoDetectors.catalog.profile(for: "gop").family, .encodingStructure, "the video module brings its own")
    }

    func testAVideoSectionInTheConfigChangesNothingForImages() throws {
        let image = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 96, height: 96, seed: 4), format: nil)
        var withVideo = try ConfigLoader.parse("video:\n  sampleEverySeconds: 0.5\n  crossFramePRNU: false\n")
        XCTAssertFalse(withVideo.moduleSettings.isEmpty)
        let plain = ForensicLensEngine().run(on: image)
        XCTAssertEqual(ForensicLensEngine(config: withVideo).run(on: image), plain)
        withVideo.moduleSettings = [:]
        XCTAssertEqual(withVideo, .default)
    }

    func testWithoutFFmpegVideosFailClearlyAndImagesStillWork() throws {
        let environment = [FFmpegTools.ffmpegEnvironmentKey: "/nonexistent/ffmpeg", "PATH": ""]
        XCTAssertThrowsError(try VideoAnalyzer.make(config: .default, environment: environment)) { error in
            guard case .ffmpegUnavailable(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("FORENSICLENS_FFMPEG_PATH points at /nonexistent/ffmpeg"), message)
            XCTAssertTrue("\(error)".hasPrefix("FFmpeg is not available:"), "\(error)")
            XCTAssertTrue("\(error)".contains("README.md, \"Video Forensics\""), "it says where to find setup instructions")
        }
        // The same machine analyzes images as always.
        let image = ImageData(rawBytes: [], pixels: try Fixtures.noiseBuffer(width: 64, height: 64, seed: 9), format: nil)
        XCTAssertFalse(ForensicLensEngine().run(on: image).findings.isEmpty)
    }

    func testTurningVideoAnalysisOffIsReportedAsSuch() throws {
        let config = try ConfigLoader.parse("video:\n  enabled: false\n")
        XCTAssertThrowsError(try VideoAnalyzer.make(config: config, environment: [:])) { error in
            XCTAssertEqual(error as? VideoForensicsError, .invalidConfig("video analysis is turned off (video.enabled: false)"))
        }
        XCTAssertThrowsError(try VideoAnalyzer.make(config: try ConfigLoader.parse("video:\n  maximumFrames: 0\n"), environment: [:])) { error in
            guard case .invalidConfig? = error as? VideoForensicsError else { return XCTFail("\(error)") }
        }
    }
}
