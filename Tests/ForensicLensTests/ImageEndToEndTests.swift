import Foundation
import XCTest
import ImageDecoding
@testable import ForensicLens

/// The whole pipeline on JPEG files: decoded by `ImageData.load`, run
/// through every analyzer by the engine with the default configuration.
///
/// The photos in `Tests/DecoderFixtures/scenes` were written by
/// libjpeg-turbo from a simulated camera capture (see
/// `make_scene_fixtures.py`): a clean one, one with a copy-moved patch, and
/// one with a patch spliced in from another photo. They check that JPEG
/// input reaches the detectors and that obvious edits are found; they say
/// nothing about accuracy on real photographs.
final class ImageEndToEndTests: XCTestCase {
    static let directory = JPEGReferenceTests.directory.deletingLastPathComponent().appendingPathComponent("scenes")

    private let cloneSource = Region(x: 96, y: 96, width: 64, height: 64)
    private let cloneTarget = Region(x: 352, y: 224, width: 64, height: 64)
    private let splice = Region(x: 288, y: 160, width: 96, height: 96)

    private func report(_ name: String) throws -> ForensicReport {
        let image = try ImageData.load([UInt8](Data(contentsOf: Self.directory.appendingPathComponent(name))))
        XCTAssertEqual(image.format, .jpeg)
        XCTAssertEqual(image.pixels?.width, 512)
        XCTAssertEqual(image.pixels?.height, 384)
        return ForensicLensEngine(config: .default).run(on: image)
    }

    /// Every finding, for failure messages.
    private func describe(_ report: ForensicReport) -> String {
        "overall \(report.overallScore) (\(report.verdict))\n" + report.findings.map { finding in
            "\(finding.analyzerID) \(finding.score): \(finding.summary) regions: \(finding.indicators.flatMap(\.regions))"
        }.joined(separator: "\n")
    }

    private func regions(_ finding: AnalyzerFinding?) -> [Region] {
        finding?.indicators.flatMap(\.regions) ?? []
    }

    func testEveryAnalyzerRunsOnTheDecodedPixels() throws {
        let report = try report("clean.jpg")
        for finding in report.findings {
            XCTAssertFalse(finding.summary.hasPrefix("Could not run"), "\(finding.analyzerID): \(finding.summary)")
        }
        XCTAssertEqual(Set(report.findings.map(\.analyzerID)), Set(ForensicLensEngine.builtInAnalyzerIDs))
    }

    func testCleanJPEGIsNotLikelyManipulated() throws {
        let report = try report("clean.jpg")
        XCTAssertNotEqual(report.verdict, "likely manipulated", describe(report))
        XCTAssertLessThan(report.overallScore, 70, describe(report))
    }

    func testCopyMovedRegionIsFlagged() throws {
        let report = try report("cloned.jpg")
        let clone = report.findings.first { $0.analyzerID == "clone" }
        XCTAssertGreaterThan(clone?.score ?? 0, 0, describe(report))
        XCTAssertTrue(regions(clone).contains { $0.intersection(cloneSource) != nil }, describe(report))
        XCTAssertTrue(regions(clone).contains { $0.intersection(cloneTarget) != nil }, describe(report))
        XCTAssertGreaterThan(report.overallScore, try self.report("clean.jpg").overallScore, describe(report))
    }

    func testSplicedRegionIsFlagged() throws {
        let report = try report("spliced.jpg")
        let flagged = report.findings.filter { finding in
            finding.score > 0 && regions(finding).contains { $0.intersection(splice) != nil }
        }
        XCTAssertFalse(flagged.isEmpty, describe(report))
        XCTAssertGreaterThan(report.overallScore, try self.report("clean.jpg").overallScore, describe(report))
    }
}
