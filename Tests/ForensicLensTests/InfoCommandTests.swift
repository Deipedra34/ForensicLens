import XCTest
import ImageDecoding
@testable import forensiclens_cli

/// `forensiclens-cli info` describes a file without analyzing it.
final class InfoCommandTests: XCTestCase {
    private func url(_ name: String) -> URL {
        JPEGReferenceTests.directory.appendingPathComponent(name)
    }

    private func info(_ name: String, options: ImageData.LoadOptions = .default) throws -> InfoCommand.Info {
        try InfoCommand.info(path: name, bytes: [UInt8](Data(contentsOf: url(name))), options: options)
    }

    func testAJPEGIsDescribedWithItsCodingAndQuality() throws {
        let info = try info("color-420-progressive.jpg")
        XCTAssertEqual(info.format, "JPEG")
        XCTAssertEqual(info.width, 37)
        XCTAssertEqual(info.height, 29)
        XCTAssertTrue(info.pixelsDecoded)
        XCTAssertEqual(info.jpeg, InfoCommand.JPEGInfo(coding: "progressive", chromaSubsampling: "4:2:0", quality: 90, standardQuantizationTable: true))

        let text = InfoCommand.text(info)
        XCTAssertTrue(text.contains("Format:      JPEG"), text)
        XCTAssertTrue(text.contains("Pixels:      37 x 29, 3 channels, decoded"), text)
        XCTAssertTrue(text.contains("JPEG coding: progressive, 4:2:0"), text)
        XCTAssertTrue(text.contains("Quality:     90 (estimated from the quantization table; standard IJG table)"), text)
        XCTAssertTrue(text.contains("EXIF:        none"), text)
    }

    func testGrayscaleAndUnusualSamplingAreNamed() throws {
        XCTAssertEqual(try info("gray-q85.jpg").jpeg?.chromaSubsampling, "grayscale")
        XCTAssertEqual(try info("sampling-mixed.jpg").jpeg?.chromaSubsampling, "2x2,2x1,1x2")
        XCTAssertEqual(try info("color-444-q90.jpg").jpeg?.coding, "baseline")
    }

    func testAnUndecodableJPEGSaysWhy() throws {
        let info = try info("unsupported/cmyk.jpg")
        XCTAssertFalse(info.pixelsDecoded)
        XCTAssertNil(info.width)
        XCTAssertNil(info.jpeg?.coding, "the frame header names a variant the decoder doesn't handle")
        XCTAssertTrue(InfoCommand.text(info).contains("Pixels:      not decoded, so only metadata checks run: Unsupported image format variant: JPEG with CMYK"), InfoCommand.text(info))

        let off = try self.info("color-420-q90.jpg", options: ImageData.LoadOptions(decodeJPEGPixels: false))
        XCTAssertFalse(off.pixelsDecoded)
        XCTAssertEqual(off.jpeg?.quality, 90, "the quality comes from the header, decoded or not")
    }

    func testAPNGHasNoJPEGSection() throws {
        let png = PNGReferenceTests.directory.appendingPathComponent("rgb-16.png")
        let info = try InfoCommand.info(path: "rgb-16.png", bytes: [UInt8](Data(contentsOf: png)), options: .default)
        XCTAssertEqual(info.format, "PNG")
        XCTAssertTrue(info.pixelsDecoded)
        XCTAssertNil(info.jpeg)
        XCTAssertFalse(InfoCommand.text(info).contains("Quality"))
    }

    func testTheCommandRunsAndRejectsMissingOrUnknownFiles() async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("forensiclens-info-\(UUID().uuidString).yaml").path
        let ok = await CLI.run(arguments: ["forensiclens-cli", "info", url("color-420-q90.jpg").path, "--config", config])
        XCTAssertEqual(ok, 0)
        let json = await CLI.run(arguments: ["forensiclens-cli", "info", url("color-420-q90.jpg").path, "--json", "--config", config])
        XCTAssertEqual(json, 0)
        let missing = await CLI.run(arguments: ["forensiclens-cli", "info"])
        XCTAssertEqual(missing, 1)
        let notAnImage = await CLI.run(arguments: ["forensiclens-cli", "info", #filePath, "--config", config])
        XCTAssertEqual(notAnImage, 1)
    }
}
