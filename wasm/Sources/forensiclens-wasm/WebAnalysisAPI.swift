import Foundation
import ForensicLens
import ImageDecoding

/// The JSON-in, JSON-out API behind the browser demo.
///
/// Everything here is plain Swift over the existing library: the bytes the
/// page hands over are decoded with `ImageData.load` and run through the
/// same `ForensicLensEngine` the CLI uses, with default config. Nothing is
/// reimplemented. The only WebAssembly-specific code is the thin export
/// layer in `Exports.swift`, which moves bytes across the JS boundary and
/// calls into this type.
///
/// Every entry point returns a JSON value, never a thrown error, because
/// nothing can catch a Swift error on the JavaScript side of the boundary.
/// Bad input (empty, corrupt, or unsupported bytes, an unknown analyzer)
/// comes back as `{"error": "..."}` for the page to show.
enum WebAnalysisAPI {
    /// One analyzer, as the page lists it.
    struct AnalyzerInfo: Codable, Equatable {
        let id: String
        let name: String
    }

    /// What was decoded from the bytes, so the page can scale overlays and
    /// explain why pixel analyzers didn't run (for example, a CMYK JPEG).
    struct ImageInfo: Codable, Equatable {
        let format: String?
        let width: Int?
        let height: Int?
        let channels: Int?
        let pixelsDecoded: Bool
        /// Why there are no pixels, when there aren't.
        let pixelDecodingFailure: String?
        /// A JPEG's EXIF orientation (1...8). The browser shows the photo
        /// turned upright, while regions are in stored-pixel coordinates,
        /// so the page turns the overlay to match. `nil` for other formats,
        /// which the page shows as stored.
        let orientation: Int?
        /// A JPEG's quality, estimated from its luminance quantization
        /// table (see `JPEGQuality`); `nil` for other formats.
        let jpegQuality: Int?
    }

    /// The result of one call. Exactly one of `report` and `error` is set;
    /// `image` accompanies a report from `analyze`. Every report carries the
    /// calibrated confidence and the plain-language explanation.
    struct Response: Codable {
        var report: ForensicReport?
        var image: ImageInfo?
        var error: String?
    }

    /// What `combine` accepts: the findings of separate `analyze` calls,
    /// plus the image's size so the explanation can say where in the
    /// picture a flagged area is. A bare JSON array of findings works too.
    struct CombineRequest: Codable {
        let findings: [AnalyzerFinding]
        let width: Int?
        let height: Int?
    }

    /// Default config, except that the narrative is written at full
    /// verbosity: the page shows the brief part up front and the
    /// check-by-check walkthrough behind a disclosure.
    static let config: ForensicLensConfig = {
        var config = ForensicLensConfig.default
        config.report.narrativeVerbosity = .full
        return config
    }()

    static let engine = ForensicLensEngine(config: config)

    /// Display names, read from the analyzers themselves (the same way the
    /// HTML report does) so they can't drift from the library's.
    static let displayNames: [String: String] = {
        let analyzers: [any Analyzer] = [ELAAnalyzer(), MetadataAnalyzer(), CloneDetectionAnalyzer(), DoubleCompressionAnalyzer(), PRNUAnalyzer(), CFAAnalyzer(), JPEGGhostAnalyzer(), ThumbnailConsistencyAnalyzer(), AIGeneratedImageAnalyzer(), NoiseLevelAnalyzer()]
        return Dictionary(uniqueKeysWithValues: analyzers.map { ($0.identifier, $0.displayName) })
    }()

    /// Every analyzer the engine runs, in run order.
    static func analyzers() -> [AnalyzerInfo] {
        engine.availableAnalyzerIDs.map { AnalyzerInfo(id: $0, name: displayNames[$0] ?? $0) }
    }

    /// Decodes `bytes` and runs `analyzerID` alone (or every analyzer if
    /// `nil`). Running one analyzer per call is what lets the page show
    /// progress, analyzer by analyzer, then combine the findings with
    /// `combine`.
    static func analyze(_ bytes: [UInt8], only analyzerID: String?) -> Response {
        guard !bytes.isEmpty else {
            return Response(error: "No image data was provided.")
        }
        if let analyzerID, !engine.availableAnalyzerIDs.contains(analyzerID) {
            return Response(error: "Unknown analyzer \"\(analyzerID)\".")
        }

        let image: ImageData
        do {
            image = try ImageData.load(bytes)
        } catch ImageDecodingError.badMagicNumber {
            return Response(error: "Unrecognized image format. Supported: JPEG, PNG, BMP and PPM/PGM.")
        } catch {
            return Response(error: "Could not decode the image: \(error)")
        }

        let report = engine.run(on: image, only: analyzerID.map { [$0] })
        let info = ImageInfo(
            format: image.format?.rawValue,
            width: image.pixels?.width,
            height: image.pixels?.height,
            channels: image.pixels?.channels,
            pixelsDecoded: image.pixels != nil,
            pixelDecodingFailure: image.pixelDecodingFailure,
            orientation: image.format == .jpeg ? image.exifOrientation : nil,
            jpegQuality: image.jpegQualityEstimate?.quality
        )
        return Response(report: report, image: info)
    }

    /// Combines the findings of separate `analyze` calls (a `CombineRequest`,
    /// or a bare JSON array of `AnalyzerFinding`) into one report, exactly as
    /// a single full run would: `SuspicionScorer` and the confidence
    /// calibration are both order-independent, and the explanation is built
    /// by the same `ReportExplainer` the engine uses.
    static func combine(_ json: [UInt8]) -> Response {
        let data = Data(json)
        let decoder = JSONDecoder()
        let findings: [AnalyzerFinding]
        var imageSize: ImageSize?
        if let request = try? decoder.decode(CombineRequest.self, from: data) {
            findings = request.findings
            if let width = request.width, let height = request.height {
                imageSize = ImageSize(width: width, height: height)
            }
        } else {
            do {
                findings = try decoder.decode([AnalyzerFinding].self, from: data)
            } catch {
                return Response(error: "Could not read the findings to combine: \(error)")
            }
        }
        let scored = SuspicionScorer().score(findings)
        return Response(report: ReportExplainer(settings: config.report).explain(scored, imageSize: imageSize))
    }

    /// `value` as UTF-8 JSON. Falls back to a fixed error object (which
    /// can't fail to encode) rather than ever returning nothing.
    static func json<T: Encodable>(_ value: T) -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(value) {
            return [UInt8](data)
        }
        return Array(#"{"error":"Could not encode the result as JSON."}"#.utf8)
    }
}
