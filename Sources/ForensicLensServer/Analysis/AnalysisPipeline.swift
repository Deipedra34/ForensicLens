import Foundation
import ForensicLens
import ImageDecoding

/// The bridge from an uploaded file to the existing analysis libraries.
///
/// It holds no analysis logic of its own: an image goes to
/// `ForensicLensEngine` (with the same `SuspicionScorer` and reporting the
/// CLI uses), and the report is encoded to JSON with the CLI's own
/// `--json` settings, so the API returns exactly what `forensiclens-cli
/// report <file> --json` would print. Nothing here knows about HTTP.
struct AnalysisPipeline: Sendable {
    let config: ForensicLensConfig
    let prnuReference: PRNUReferenceFingerprint?
    /// The environment the video and audio analyzers look FFmpeg up in.
    let environment: [String: String]

    init(config: ForensicLensConfig, prnuReference: PRNUReferenceFingerprint? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.config = config
        self.prnuReference = prnuReference
        self.environment = environment
    }

    /// Loads the config file at `configPath` (the defaults when it's
    /// missing) and, if it names one, builds the PRNU reference
    /// fingerprint once for the whole server run.
    static func load(configPath: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AnalysisPipeline {
        let config = try ConfigLoader.load(contentsOfFile: configPath)
        let reference = try PRNUReferenceFingerprint.loadIfConfigured(config.prnu)
        return AnalysisPipeline(config: config, prnuReference: reference, environment: environment)
    }

    /// Analyzes an image file and returns its report as JSON.
    func analyzeImage(at url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        let image = try ImageData.load([UInt8](bytes))
        let report = ForensicLensEngine(config: config, prnuReference: prnuReference).run(on: image)
        return try Self.encode(report)
    }

    /// The CLI's `--json` encoding.
    static func encode<Report: Encodable>(_ report: Report) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(report)
    }
}

/// Runs blocking work (decoding, analysis, FFmpeg child processes) on a
/// thread of its own instead of one of Swift concurrency's few shared
/// threads, which the server's event handling also relies on.
enum Blocking {
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
