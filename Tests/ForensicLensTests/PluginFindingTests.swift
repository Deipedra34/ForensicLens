import XCTest
import ForensicLens
@testable import ForensicLensPluginAPI

/// A plugin's finding is a built-in finding in all but name: the same JSON,
/// read by the same rules.
final class PluginFindingTests: XCTestCase {
    private let flagged = PluginFinding(
        analyzerID: "example.flatregions", score: 62, summary: "Two flat patches.",
        indicators: [
            PluginIndicator(message: "A flat patch.", weight: 62, regions: [PluginRegion(x: 8, y: 16, width: 32, height: 32)]),
            PluginIndicator(message: "Clipped audio.", weight: 40, timeRanges: [PluginTimeRange(start: 1.5, end: 2, firstFrame: 45, lastFrame: 60)]),
            PluginIndicator(message: "A note.", weight: 0),
        ]
    )

    func testAPluginFindingDecodesAsABuiltInFinding() throws {
        let finding = try JSONDecoder().decode(AnalyzerFinding.self, from: JSONEncoder().encode(flagged))
        XCTAssertEqual(finding.analyzerID, "example.flatregions")
        XCTAssertEqual(finding.score, 62)
        XCTAssertEqual(finding.summary, "Two flat patches.")
        XCTAssertEqual(finding.indicators.count, 3)
        XCTAssertEqual(finding.indicators[0].regions, [Region(x: 8, y: 16, width: 32, height: 32)])
        XCTAssertEqual(finding.indicators[1].timeRanges, [TimeRange(start: 1.5, end: 2, firstFrame: 45, lastFrame: 60)])
        XCTAssertTrue(finding.indicators[2].regions.isEmpty && finding.indicators[2].timeRanges.isEmpty)
        XCTAssertEqual(DetectorStatus.classify(finding), .flagged)

        // And back: a built-in finding reads as a plugin finding.
        let back = try JSONDecoder().decode(PluginFinding.self, from: JSONEncoder().encode(finding))
        XCTAssertEqual(back, flagged)
    }

    func testTheHelpersMeanWhatTheBuiltInWordsMean() throws {
        func status(_ finding: PluginFinding) throws -> DetectorStatus {
            DetectorStatus.classify(try JSONDecoder().decode(AnalyzerFinding.self, from: JSONEncoder().encode(finding)))
        }
        XCTAssertEqual(try status(.notApplicable("x", reason: "Grayscale images have no color to compare")), .notApplicable)
        XCTAssertEqual(try status(.notAssessed("x", reason: "the image is smaller than one block")), .notAssessed)
        XCTAssertEqual(try status(.clean("x", summary: "Nothing unusual.")), .clean)
        XCTAssertEqual(PluginFinding.notApplicable("x", reason: "No pixels").summary, "No pixels; not applicable.")
        XCTAssertEqual(PluginFinding.notAssessed("x", reason: "too dark").summary, "Not assessed: too dark.")
    }

    func testScoresAreKeptInRange() {
        XCTAssertEqual(PluginFinding(analyzerID: "x", score: 250, summary: "").score, 100)
        XCTAssertEqual(PluginFinding(analyzerID: "x", score: -3, summary: "").score, 0)
        XCTAssertEqual(PluginFinding(analyzerID: "x", score: .nan, summary: "").score, 0)
    }

    func testPixelsAndAudioAreReadSafely() {
        let pixels = PluginPixels(width: 2, height: 1, channels: 3, bytes: [255, 0, 0, 10, 20, 30])
        XCTAssertEqual(pixels.value(x: 1, y: 0, channel: 2), 30)
        XCTAssertEqual(pixels.value(x: 5, y: 0), 0, "outside the image")
        XCTAssertEqual(pixels.luma(x: 0, y: 0), 0.299 * 255, accuracy: 1e-9)
        XCTAssertEqual(PluginAudio(sampleRate: 8000, samples: [Float](repeating: 0, count: 4000)).duration, 0.5)
        XCTAssertEqual(PluginAudio(sampleRate: 0, samples: [0]).duration, 0)
    }
}
