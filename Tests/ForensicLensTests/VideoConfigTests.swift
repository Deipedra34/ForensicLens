import XCTest
import ForensicLens
@testable import VideoForensics

/// The `video:` section of `forensiclens.yaml`, which `ConfigLoader` keeps
/// raw and `VideoConfig` parses.
final class VideoConfigTests: XCTestCase {
    func testDefaultsAreConservative() {
        let config = VideoConfig.default
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.sampleEverySeconds, 2)
        XCTAssertEqual(config.sampleEveryFrames, 0)
        XCTAssertEqual(config.maximumFrames, 12)
        XCTAssertEqual(config.maximumFrameDimension, 0, "full resolution keeps the PRNU and CFA signals intact")
        XCTAssertEqual(config.frameAnalyzers, ["ela", "clone", "doublecompression", "prnu", "cfa", "jpegghost", "aigenerated", "noiselevel"])
        XCTAssertTrue(config.gopAnalysis)
        XCTAssertTrue(config.crossFramePRNU)
        XCTAssertNil(config.ffmpegPath)
        XCTAssertNoThrow(try config.validate())
    }

    func testAFullSectionParsesThroughTheConfigFile() throws {
        let yaml = """
        prnu:
          enabled: true
        video:
          enabled: yes
          sampleEverySeconds: 0.5
          sampleEveryFrames: 15
          maximumFrames: 40
          maximumFrameDimension: 1280
          frameAnalyzers: [prnu, cfa, "noiselevel"]
          gopAnalysis: false
          crossFramePRNU: no
          ffmpegPath: /opt/ffmpeg/bin
        """
        let config = try VideoConfig.from(ConfigLoader.parse(yaml))
        XCTAssertEqual(config, VideoConfig(enabled: true, sampleEverySeconds: 0.5, sampleEveryFrames: 15, maximumFrames: 40, maximumFrameDimension: 1280,
                                           frameAnalyzers: ["prnu", "cfa", "noiselevel"], gopAnalysis: false, crossFramePRNU: false, ffmpegPath: "/opt/ffmpeg/bin"))
    }

    func testAPartialSectionKeepsTheOtherDefaults() throws {
        let config = try VideoConfig.from(ConfigLoader.parse("video:\n  maximumFrames: 30\n  frameAnalyzers: clone"))
        XCTAssertEqual(config.maximumFrames, 30)
        XCTAssertEqual(config.frameAnalyzers, ["clone"], "a bare single entry")
        XCTAssertEqual(config.sampleEverySeconds, 2)
        XCTAssertEqual(try VideoConfig.from(.default), .default, "no video section at all")
        XCTAssertNil(try VideoConfig.parse(["ffmpegPath": ""]).ffmpegPath, "an empty path searches as usual")
        XCTAssertEqual(try VideoConfig.parse(["frameAnalyzers": "[]"]).frameAnalyzers, [], "only the inter-frame checks")
    }

    func testInvalidValuesAreRejectedWithTheKeyNamed() {
        let cases: [([String: String], String)] = [
            (["sampleEverySeconds": "0"], "video.sampleEverySeconds must be greater than 0"),
            (["sampleEverySeconds": "often"], "video.sampleEverySeconds must be a number"),
            (["sampleEveryFrames": "-1"], "video.sampleEveryFrames must be 0"),
            (["maximumFrames": "0"], "video.maximumFrames must be between 1 and 1000"),
            (["maximumFrames": "5000"], "video.maximumFrames must be between 1 and 1000"),
            (["maximumFrameDimension": "32"], "video.maximumFrameDimension must be 0"),
            (["gopAnalysis": "maybe"], "video.gopAnalysis must be true or false"),
            (["frameAnalyzers": "[clone, metadata]"], "\"metadata\" reads a file's own metadata"),
            (["frameAnalyzers": "[clone, magic]"], "unknown check \"magic\""),
            (["frameAnalyzers": "[clone"], "must be a list"),
            (["audio": "true"], "unknown key \"audio\" under \"video\""),
        ]
        for (settings, expected) in cases {
            XCTAssertThrowsError(try VideoConfig.parse(settings), "\(settings)") { error in
                guard case .invalidConfig(let message)? = error as? VideoForensicsError else { return XCTFail("\(error)") }
                XCTAssertTrue(message.contains(expected), "\(message) should contain \(expected)")
            }
        }
    }

    func testTheShippedConfigFileDocumentsTheVideoDefaults() throws {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("forensiclens.yaml")
            .path
        let config = try ConfigLoader.load(contentsOfFile: path)
        XCTAssertEqual(try VideoConfig.from(config), .default)
        XCTAssertEqual(config.prnu, ForensicLensConfig.default.prnu, "the video section doesn't disturb image settings")
    }
}
