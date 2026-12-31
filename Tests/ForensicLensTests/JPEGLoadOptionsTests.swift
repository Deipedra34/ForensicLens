import Foundation
import XCTest
import BatchProcessing
import ImageDecoding
@testable import ForensicLens

/// `decoding.jpegPixels` reaches every place images are loaded from disk:
/// batch analysis (and with it `eval` and the server's batch jobs) and the
/// PRNU reference folder.
final class JPEGLoadOptionsTests: XCTestCase {
    private var metadataOnly: ForensicLensConfig {
        var config = ForensicLensConfig.default
        config.decoding.jpegPixels = false
        return config
    }

    private func fixturePath(_ name: String) -> String {
        JPEGReferenceTests.directory.appendingPathComponent(name).path
    }

    private func elaFinding(_ config: ForensicLensConfig) throws -> AnalyzerFinding {
        let result = BatchFileAnalyzer(engine: ForensicLensEngine(config: config), only: ["ela"])
            .analyze(filePath: fixturePath("color-444-q90.jpg"))
        guard case .analyzed(let report) = result.outcome else { throw XCTSkip("not analyzed: \(result.outcome)") }
        return try XCTUnwrap(report.findings.first { $0.analyzerID == "ela" })
    }

    func testBatchAnalysisHonorsTheOption() throws {
        let decoded = try elaFinding(.default)
        let undecoded = try elaFinding(metadataOnly)
        XCTAssertEqual(undecoded.score, 0)
        XCTAssertNotEqual(decoded.summary, undecoded.summary)
    }

    func testPRNUReferenceFolderHonorsTheOption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("forensiclens-jpeg-options-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.jpg", "b.jpg"] {
            try FileManager.default.copyItem(atPath: fixturePath("color-444-q90.jpg"), toPath: root.appendingPathComponent(name).path)
        }

        // Decoded by default. (Whether two tiny identical images make a
        // usable fingerprint isn't this test's business.)
        do {
            _ = try PRNUReferenceFingerprint.load(fromFolder: root.path, maximumWorkingDimension: 2048)
        } catch PRNUReferenceError.undecodableImage(let image, let reason) {
            XCTFail("\(image) wasn't decoded: \(reason)")
        } catch {}

        XCTAssertThrowsError(try PRNUReferenceFingerprint.load(fromFolder: root.path, maximumWorkingDimension: 2048,
                                                               loadOptions: metadataOnly.imageLoadOptions)) { error in
            guard case PRNUReferenceError.undecodableImage(let image, let reason)? = error as? PRNUReferenceError else {
                return XCTFail("expected undecodableImage, got \(error)")
            }
            XCTAssertEqual(image, "a.jpg")
            XCTAssertTrue(reason.contains(ImageData.jpegDecodingDisabled), reason)
        }
    }
}
