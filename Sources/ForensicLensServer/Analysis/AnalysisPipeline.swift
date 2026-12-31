import Foundation
import AudioForensics
import ForensicLens
import ForensicLensPlugins
import ImageDecoding
import VideoForensics

/// The bridge from an uploaded file to the existing analysis libraries.
///
/// It holds no analysis logic of its own: an image goes to
/// `ForensicLensEngine` (with the same `SuspicionScorer` and reporting the
/// CLI uses), a video to `VideoAnalyzer`, audio to `AudioAnalyzer`, and the report is encoded to JSON with the CLI's own
/// `--json` settings, so the API returns exactly what `forensiclens-cli
/// report <file> --json` would print. Nothing here knows about HTTP.
struct AnalysisPipeline: Sendable {
    let config: ForensicLensConfig
    let prnuReference: PRNUReferenceFingerprint?
    /// The environment the video and audio analyzers look FFmpeg up in.
    let environment: [String: String]
    /// Plugin detectors, run and reported like the built-in ones.
    let plugins: PluginSet

    init(config: ForensicLensConfig, prnuReference: PRNUReferenceFingerprint? = nil, plugins: PluginSet = .empty,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.config = config
        self.prnuReference = prnuReference
        self.plugins = plugins
        self.environment = environment
    }

    /// Loads the config file at `configPath` (the defaults when it's
    /// missing) and, if it names one, builds the PRNU reference
    /// fingerprint once for the whole server run. Plugins are loaded only
    /// from `pluginsDirectory`, with the config's other `plugins:` settings.
    static func load(configPath: String, pluginsDirectory: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AnalysisPipeline {
        let config = try ConfigLoader.load(contentsOfFile: configPath)
        let reference = try PRNUReferenceFingerprint.loadIfConfigured(config.prnu, loadOptions: config.imageLoadOptions)
        var plugins = PluginSet.empty
        if let pluginsDirectory {
            var settings = try PluginsConfig.from(config)
            settings.enabled = true
            settings.directory = pluginsDirectory
            plugins = PluginLoader.load(config: settings, environment: environment)
        }
        return AnalysisPipeline(config: config, prnuReference: reference, plugins: plugins, environment: environment)
    }

    /// Analyzes an image file and returns its report as JSON.
    func analyzeImage(at url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        let image = try ImageData.load([UInt8](bytes), options: config.imageLoadOptions)
        let report = ForensicLensEngine(config: config, prnuReference: prnuReference, additionalAnalyzers: plugins.imageAnalyzers(),
                                        catalog: plugins.catalog()).run(on: image)
        return try Self.encode(report)
    }

    /// Analyzes a file of the given kind and returns its report as JSON.
    func analyze(at url: URL, kind: MediaKind) throws -> Data {
        switch kind {
        case .image:
            return try analyzeImage(at: url)
        case .video:
            return try analyzeVideo(at: url)
        case .audio:
            return try analyzeAudio(at: url)
        }
    }

    /// Analyzes a video's sampled frames and its audio track. A file in a
    /// video container with no video stream (an M4A without its own
    /// brand, audio-only Matroska or WebM) is analyzed as audio, as the
    /// CLI does.
    func analyzeVideo(at url: URL) throws -> Data {
        do {
            let analyzer = try VideoAnalyzer.make(config: config, environment: environment, prnuReference: prnuReference,
                                                  extraFrameAnalyzers: plugins.frameAnalyzers(), extraAudioChecks: plugins.audioChecks(),
                                                  catalog: plugins.catalog(adding: VideoDetectors.catalog))
            return try Self.encode(try analyzer.analyze(path: url.path))
        } catch VideoForensicsError.noVideoStream {
            return try analyzeAudio(at: url)
        }
    }

    /// Analyzes an audio file.
    func analyzeAudio(at url: URL) throws -> Data {
        let analyzer = try AudioAnalyzer.make(config: config, environment: environment, extraChecks: plugins.audioChecks(),
                                              catalog: plugins.catalog(adding: AudioDetectors.catalog))
        return try Self.encode(try analyzer.analyze(path: url.path))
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
