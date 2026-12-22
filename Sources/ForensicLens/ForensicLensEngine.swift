import ImageDecoding

/// The library's main entry point: wires up the built-in analyzers,
/// respects config-driven enable/disable flags, and produces a combined
/// `ForensicReport`.
///
/// This is what both `forensiclens-cli` and any other consumer of the
/// `ForensicLens` library should use, rather than constructing individual
/// analyzers by hand. It's the one place that knows the full set of
/// registered analyzers and how their per-analyzer `enabled` flags in
/// `ForensicLensConfig` map to analyzer identifiers.
public struct ForensicLensEngine: Sendable {
    public let config: ForensicLensConfig
    private let analyzers: [any Analyzer]
    /// Calibration profiles and narrative wording for every analyzer that
    /// can run, built-in or added.
    public let catalog: DetectorCatalog

    /// Creates an engine with the given config and the full set of built-in
    /// analyzers (ELA, metadata, clone detection, double-compression
    /// detection, PRNU sensor-noise analysis, CFA demosaicing consistency,
    /// JPEG ghost detection, EXIF thumbnail consistency, AI-generated image
    /// signals, noise-level consistency).
    /// Individual analyzers are
    /// still subject to their `enabled` flag in `config` at run time.
    ///
    /// - Parameter prnuReference: A camera fingerprint for PRNU reference
    ///   verification, typically from
    ///   `PRNUReferenceFingerprint.loadIfConfigured(config.prnu)`. Built
    ///   once and shared by every image this engine analyzes, since
    ///   building it means processing every reference image. `nil` runs
    ///   PRNU analysis's single-image consistency check only.
    /// - Parameter additionalAnalyzers: Analyzers to run after the built-in
    ///   ones -- plugin detectors, for one. One whose identifier is already
    ///   taken is left out, so it can never replace a built-in analyzer.
    /// - Parameter catalog: Calibration profiles and wording, including any
    ///   for the additional analyzers (`DetectorCatalog.adding`).
    public init(config: ForensicLensConfig = .default, prnuReference: PRNUReferenceFingerprint? = nil,
                additionalAnalyzers: [any Analyzer] = [], catalog: DetectorCatalog = .builtIn) {
        self.config = config
        let builtIn: [any Analyzer] = [ELAAnalyzer(), MetadataAnalyzer(), CloneDetectionAnalyzer(), DoubleCompressionAnalyzer(), PRNUAnalyzer(reference: prnuReference), CFAAnalyzer(), JPEGGhostAnalyzer(), ThumbnailConsistencyAnalyzer(), AIGeneratedImageAnalyzer(), NoiseLevelAnalyzer()]
        var identifiers = Set(builtIn.map(\.identifier))
        var added: [any Analyzer] = []
        for analyzer in additionalAnalyzers where identifiers.insert(analyzer.identifier).inserted {
            added.append(analyzer)
        }
        self.analyzers = builtIn + added
        self.catalog = catalog
    }

    /// The identifiers of the built-in analyzers, in run order.
    public static let builtInAnalyzerIDs = ["ela", "metadata", "clone", "doublecompression", "prnu", "cfa", "jpegghost", "thumbnail", "aigenerated", "noiselevel"]

    /// Runs every enabled analyzer against `image` and combines the results
    /// into a `ForensicReport`.
    ///
    /// - Parameters:
    ///   - only: If provided, restricts the run to analyzers whose
    ///     `identifier` is in this set (still subject to `config`'s enabled
    ///     flags). If `nil`, every config-enabled analyzer runs. This is
    ///     what powers the CLI's "run a single analyzer" subcommands.
    ///   - tiling: A CLI-level override of the ordinary, threshold-driven
    ///     tiling decision (`--tile-size` / `--no-tiling`). Defaults to
    ///     `.none`, which leaves `config.tiling` in full control.
    ///
    /// The report carries the suspicion score and every finding, plus the
    /// calibrated confidence and (unless `config.report.narrative` is off)
    /// the plain-language explanation; see `ReportExplainer`.
    ///
    /// Whether this image ends up tiled or not, both single-image and
    /// batch callers go through this one method -- tiling is an internal
    /// detail of how a large image gets analyzed, not a separate code path
    /// either has to know about.
    public func run(on image: ImageData, only: Set<String>? = nil, tiling: TilingOverride = .none) -> ForensicReport {
        var findings: [AnalyzerFinding] = []
        let tiles = TilingCoordinator.plan(for: image, config: config, override: tiling)

        for analyzer in analyzers {
            guard isEnabled(analyzer) else { continue }
            if let only, !only.contains(analyzer.identifier) { continue }

            do {
                findings.append(try TilingCoordinator.run(analyzer, image: image, tiles: tiles, config: config))
            } catch {
                findings.append(AnalyzerFinding(
                    analyzerID: analyzer.identifier,
                    score: 0,
                    summary: "Could not run \(analyzer.displayName): \(error)",
                    indicators: []
                ))
            }
        }

        // The suspicion score, then the calibrated confidence and the
        // plain-language explanation on top of it (`config.report`).
        let imageSize = image.pixels.map { ImageSize(width: $0.width, height: $0.height) }
        return ReportExplainer(settings: config.report, catalog: catalog).explain(SuspicionScorer().score(findings), imageSize: imageSize)
    }

    /// All analyzer identifiers this engine knows about, in run order.
    public var availableAnalyzerIDs: [String] {
        analyzers.map(\.identifier)
    }

    private func isEnabled(_ analyzer: any Analyzer) -> Bool {
        switch analyzer.identifier {
        case "ela": return config.ela.enabled
        case "metadata": return config.metadata.enabled
        case "clone": return config.cloneDetection.enabled
        case "doublecompression": return config.doubleCompression.enabled
        case "prnu": return config.prnu.enabled
        case "cfa": return config.cfa.enabled
        case "jpegghost": return config.jpegGhost.enabled
        case "thumbnail": return config.thumbnail.enabled
        case "aigenerated": return config.aiGenerated.enabled
        case "noiselevel": return config.noiseLevel.enabled
        default: return true
        }
    }
}
