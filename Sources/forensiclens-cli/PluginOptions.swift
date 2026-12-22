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
    static func loadPlugins(_ parsed: ParsedArguments, config: ForensicLensConfig, disabled: Set<String> = []) throws -> PluginSet {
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
        for line in plugins.logLines {
            eprintPlugin(line)
        }
        return plugins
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
