import Foundation
import ForensicLens
import ForensicLensPluginAPI

/// What a plugin library reports about itself: the API version it was
/// built against and the detectors it provides.
public struct PluginDescription: Codable, Equatable, Sendable {
    public let apiVersion: Int
    public let detectors: [PluginWire.DetectorDescription]

    public init(apiVersion: Int, detectors: [PluginWire.DetectorDescription]) {
        self.apiVersion = apiVersion
        self.detectors = detectors
    }
}

/// A loaded plugin, for listing and logging.
public struct PluginInfo: Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let version: String
    public let author: String
    public let directory: URL
}

/// A detector from a loaded plugin, ready to call.
public struct LoadedDetector: Sendable {
    public let identifier: String
    public let plugin: PluginInfo
    public let inputKinds: Set<PluginInputKind>
    public let profile: DetectorProfile
    public let wording: DetectorWording
    /// Whether it runs (`false` when listed in `plugins.disabled` or disabled from the CLI).
    public let enabled: Bool
    let runner: any PluginRunner
}

/// Everything loading the plugins directory produced: the detectors to
/// run, and what was skipped and why.
public final class PluginSet: @unchecked Sendable {
    public let plugins: [PluginInfo]
    public let detectors: [LoadedDetector]
    public let problems: [PluginProblem]
    /// Where plugins were looked for, if anywhere.
    public let directory: URL?
    public let timeout: TimeInterval
    public let health = PluginHealth()

    public init(plugins: [PluginInfo], detectors: [LoadedDetector], problems: [PluginProblem], directory: URL?, timeout: TimeInterval) {
        self.plugins = plugins
        self.detectors = detectors
        self.problems = problems
        self.directory = directory
        self.timeout = timeout
    }

    /// No plugins: what a run without a plugins directory uses.
    public static var empty: PluginSet {
        PluginSet(plugins: [], detectors: [], problems: [], directory: nil, timeout: PluginsConfig.default.timeout)
    }

    /// The enabled detectors that examine `kind`.
    public func detectors(for kind: PluginInputKind) -> [LoadedDetector] {
        detectors.filter { $0.enabled && $0.inputKinds.contains(kind) }
    }

    /// One line per plugin loaded or skipped, for the log.
    public var logLines: [String] {
        var lines: [String] = []
        for plugin in plugins {
            let detectors = self.detectors.filter { $0.plugin.identifier == plugin.identifier }
                .map { $0.enabled ? $0.identifier : "\($0.identifier) (disabled)" }
            lines.append("Plugin loaded: \(plugin.name) \(plugin.version) by \(plugin.author) -- \(detectors.joined(separator: ", "))")
        }
        for problem in problems {
            lines.append("Plugin skipped: \(problem)")
        }
        return lines
    }

    /// The built-in catalog plus the plugins' profiles and wording.
    public func catalog(adding base: DetectorCatalog = .builtIn) -> DetectorCatalog {
        base.adding(profiles: detectors.map(\.profile), wordings: detectors.map(\.wording))
    }
}

/// Loads the plugins in the configured plugins directory.
///
/// For each plugin found (`PluginDiscovery`, which has already validated
/// its manifest): its library is asked -- in a helper process, or in this
/// one with in-process isolation -- which API version it was built for and
/// which detectors it provides, and both must match the manifest. A
/// detector identifier already taken by another plugin skips the later
/// plugin. Nothing here throws: every plugin either loads or becomes a
/// problem with a reason, and the rest load regardless.
public enum PluginLoader {
    /// - Parameter hostExecutable: The `forensiclens-plugin-host` to use for
    ///   process isolation; found next to the running executable if `nil`.
    /// - Parameter disabled: Detector identifiers to load but not run, on top
    ///   of `config.disabled`.
    public static func load(config: PluginsConfig, environment: [String: String] = ProcessInfo.processInfo.environment,
                            hostExecutable: URL? = nil, disabled: Set<String> = []) -> PluginSet {
        guard config.enabled, let directory = config.resolvedDirectory(environment: environment) else {
            return .empty
        }
        let (found, discoveryProblems) = PluginDiscovery.discover(in: directory)
        var problems = discoveryProblems
        let off = Set(config.disabled).union(disabled)
        let host = hostExecutable ?? PluginHostLocator.find(environment: environment)

        var plugins: [PluginInfo] = []
        var detectors: [LoadedDetector] = []
        var pluginIdentifiers = Set<String>()
        var detectorIdentifiers = Set<String>()
        for candidate in found {
            let manifest = candidate.manifest.manifest
            let location = candidate.directory.lastPathComponent
            guard !pluginIdentifiers.contains(manifest.identifier) else {
                problems.append(PluginProblem(location: location, reason: PluginLoadError.duplicatePlugin(manifest.identifier).description))
                continue
            }
            if let taken = candidate.manifest.detectors.first(where: { detectorIdentifiers.contains($0.identifier) }) {
                problems.append(PluginProblem(location: location, reason: PluginLoadError.duplicateDetector(taken.identifier).description))
                continue
            }
            do {
                let runner = try makeRunner(for: candidate, isolation: config.isolation, host: host, timeout: config.timeout)
                let info = PluginInfo(identifier: manifest.identifier, name: manifest.name, version: manifest.version, author: manifest.author,
                                      directory: candidate.directory)
                plugins.append(info)
                pluginIdentifiers.insert(manifest.identifier)
                for detector in candidate.manifest.detectors {
                    detectorIdentifiers.insert(detector.identifier)
                    detectors.append(LoadedDetector(identifier: detector.identifier, plugin: info, inputKinds: detector.inputKinds, profile: detector.profile,
                                                    wording: detector.wording, enabled: !off.contains(detector.identifier), runner: runner))
                }
            } catch let error as PluginLoadError {
                problems.append(PluginProblem(location: location, reason: error.description))
            } catch {
                problems.append(PluginProblem(location: location, reason: "\(error)"))
            }
        }
        return PluginSet(plugins: plugins, detectors: detectors, problems: problems, directory: directory, timeout: config.timeout)
    }

    /// Asks the library what it is, checks that against the manifest, and
    /// returns the runner its calls will go through.
    static func makeRunner(for plugin: DiscoveredPlugin, isolation: PluginsConfig.Isolation, host: URL?, timeout: TimeInterval) throws -> any PluginRunner {
        let description: PluginDescription
        let runner: any PluginRunner
        switch isolation {
        case .process:
            guard let host else {
                throw PluginLoadError.hostUnavailable("\(PluginHostLocator.executableName) wasn't found next to this program; set \(PluginHostLocator.environmentKey), or set plugins.isolation to in-process")
            }
            description = try ProcessRunner.describe(hostExecutable: host, library: plugin.library, timeout: timeout)
            runner = ProcessRunner(hostExecutable: host, library: plugin.library)
        case .inProcess:
            let native = try NativePlugin.load(plugin.library.path)
            description = PluginDescription(apiVersion: native.apiVersion, detectors: try native.describe())
            runner = InProcessRunner(plugin: native)
        }
        try check(description, against: plugin.manifest)
        return runner
    }

    /// The library must be built for the manifest's API version and provide
    /// exactly the manifest's detectors, for the same kinds of input.
    static func check(_ description: PluginDescription, against manifest: ValidatedManifest) throws {
        guard description.apiVersion == manifest.manifest.apiVersion else {
            throw PluginLoadError.apiVersionMismatch(manifest: manifest.manifest.apiVersion, library: description.apiVersion)
        }
        let declared = Dictionary(uniqueKeysWithValues: manifest.detectors.map { ($0.identifier, $0.inputKinds) })
        let provided = Dictionary(description.detectors.map { ($0.identifier, Set($0.inputKinds)) }, uniquingKeysWith: { first, _ in first })
        let missing = Set(declared.keys).subtracting(provided.keys).sorted()
        let extra = Set(provided.keys).subtracting(declared.keys).sorted()
        guard missing.isEmpty, extra.isEmpty else {
            var parts: [String] = []
            if !missing.isEmpty { parts.append("the library doesn't provide \(missing.joined(separator: ", "))") }
            if !extra.isEmpty { parts.append("the manifest doesn't list \(extra.joined(separator: ", "))") }
            throw PluginLoadError.detectorsMismatch(parts.joined(separator: "; "))
        }
        for (identifier, kinds) in declared.sorted(by: { $0.key < $1.key }) where provided[identifier] != kinds {
            throw PluginLoadError.detectorsMismatch("\(identifier) examines different inputs in the library than the manifest says")
        }
    }
}
