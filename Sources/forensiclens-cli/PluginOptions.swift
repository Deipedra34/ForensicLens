import Foundation
import ForensicLens
import ForensicLensPlugins
import ForensicLensPluginAPI
import VideoForensics
import AudioForensics

/// Loading plugins for one CLI run, and handing their detectors to the
/// image, video and audio pipelines.
///
/// Without a plugins directory (none configured, no `FORENSICLENS_PLUGINS`,
/// no `~/.forensiclens/plugins`) or with `--no-plugins`, the set is empty
/// and every pipeline runs exactly as it does in a build without plugin
/// support: no extra analyzers, the built-in catalogs, and nothing logged.
extension CLI {
    /// Loads the plugins `config`'s `plugins:` section (or `--plugins <dir>`)
    /// points at, and logs to stderr what loaded and what was skipped and
    /// why. A plugin that can't load is skipped; it never stops the run.
    ///
    /// - Parameter disabled: Plugin detectors to load but not run.
    /// - Throws: `PluginsConfigError` for a bad `plugins:` section, and
    ///   `CLIError` for a bad `--plugins` option.
    /// - Parameter log: Whether to log what loaded and what was skipped.
    static func loadPlugins(_ parsed: ParsedArguments, config: ForensicLensConfig, disabled: Set<String> = [], log: Bool = true) throws -> PluginSet {
        if parsed.flags.contains("--no-plugins") {
            if parsed.options["--plugins"] != nil || parsed.flags.contains("--plugins") {
                throw CLIError.conflictingPluginOptions
            }
            return .empty
        }
        var settings = try PluginsConfig.from(config)
        if let directory = try pathOption("--plugins", in: parsed) {
            settings.enabled = true
            settings.directory = directory
        }
        let plugins = PluginLoader.load(config: settings, disabled: disabled)
        // stderr, so `--json` output on stdout stays pipeable.
        if log {
            for line in plugins.logLines {
                eprintPlugin(line)
            }
        }
        return plugins
    }

    /// The detector identifiers given to `--disable` (comma-separated):
    /// built-in checks and plugin detectors alike.
    static func disabledDetectors(_ parsed: ParsedArguments) throws -> Set<String> {
        if parsed.flags.contains("--disable") { throw CLIError.missingOptionValue("--disable") }
        guard let raw = parsed.options["--disable"] else { return [] }
        var identifiers = Set<String>()
        for part in raw.split(separator: ",") {
            let identifier = part.trimmingCharacters(in: .whitespaces).lowercased()
            if !identifier.isEmpty { identifiers.insert(identifier) }
        }
        guard !identifiers.isEmpty else { throw CLIError.missingOptionValue("--disable") }
        return identifiers
    }

    /// Every built-in check, for images, video and audio.
    static var builtInDetectorIDs: [String] {
        ForensicLensEngine.builtInAnalyzerIDs + [GOPFinding.analyzerID, CrossFramePRNUFinding.analyzerID] + AudioFindings.allIDs
    }

    /// The checks to run once `disabled` is taken out: `requested` itself
    /// for a single-check command, otherwise every known check but the
    /// disabled ones (each still subject to the config). Plugin detectors
    /// in `disabled` were already loaded as disabled (`loadPlugins`).
    ///
    /// - Throws: `CLIError.unknownDetector` for an identifier that's
    ///   neither built in nor provided by a loaded plugin, and
    ///   `.disabledCommand` when the command itself is disabled.
    static func applyingDisabled(_ disabled: Set<String>, to requested: Set<String>?, plugins: PluginSet) throws -> Set<String>? {
        guard !disabled.isEmpty else { return requested }
        let known = Set(builtInDetectorIDs).union(plugins.detectors.map(\.identifier))
        if let unknown = disabled.subtracting(known).sorted().first {
            throw CLIError.unknownDetector(unknown)
        }
        if let requested {
            if let clash = requested.intersection(disabled).sorted().first {
                throw CLIError.disabledCommand(clash)
            }
            return requested
        }
        return known.subtracting(disabled)
    }

    /// Why running plugin detector `detector` on `file` makes no sense, if
    /// it examines none of the kinds of input `accepts` lists.
    static func pluginInputProblem(_ detector: LoadedDetector, accepts: Set<PluginInputKind>, file: String, kind: String) -> String? {
        guard detector.inputKinds.isDisjoint(with: accepts) else { return nil }
        let examines = detector.inputKinds.map(\.rawValue).sorted().joined(separator: " and ")
        return "\(detector.identifier) (plugin \(detector.plugin.name)) examines \(examines) input, and \"\(file)\" is \(kind)."
    }

    static func eprintPlugin(_ message: String) {
        guard let data = (message + "\n").data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }
}

extension PluginSet {
    /// The catalog for an image report: built-in detectors plus the plugins'.
    var imageCatalog: DetectorCatalog { catalog(adding: .builtIn) }
    /// The catalog for a video report.
    var videoCatalog: DetectorCatalog { catalog(adding: VideoDetectors.catalog) }
    /// The catalog for an audio report.
    var audioCatalog: DetectorCatalog { catalog(adding: AudioDetectors.catalog) }
}
