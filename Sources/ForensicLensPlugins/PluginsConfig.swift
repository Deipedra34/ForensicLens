import Foundation
import ForensicLens

/// Settings for plugins: the `plugins:` section of `forensiclens.yaml`.
///
/// Like `video:` and `audio:`, the section is kept raw by `ConfigLoader`
/// and parsed here, so the core knows nothing about plugins.
public struct PluginsConfig: Sendable, Equatable {
    /// How plugin detectors are run.
    public enum Isolation: String, Sendable, Equatable {
        /// Each call in a short-lived helper process (`forensiclens-plugin-host`):
        /// a plugin that crashes takes down only that process, and one that
        /// hangs is killed at the timeout. The default.
        case process
        /// In this process: faster, but a crash in a plugin crashes
        /// ForensicLens, and a hung call can only be abandoned, not stopped.
        case inProcess = "in-process"
    }

    /// Whether plugins are loaded at all.
    public var enabled: Bool
    /// The plugins directory; `nil` uses `FORENSICLENS_PLUGINS` or
    /// `~/.forensiclens/plugins`, whichever exists.
    public var directory: String?
    /// Plugin detector identifiers not to run.
    public var disabled: [String]
    /// Seconds one plugin call may take before it's stopped and the plugin
    /// is skipped for the rest of the run. 1 to 3600.
    public var timeout: Double
    public var isolation: Isolation

    public init(enabled: Bool = true, directory: String? = nil, disabled: [String] = [], timeout: Double = 30, isolation: Isolation = .process) {
        self.enabled = enabled
        self.directory = directory
        self.disabled = disabled
        self.timeout = timeout
        self.isolation = isolation
    }

    public static let `default` = PluginsConfig()
    public static let environmentKey = "FORENSICLENS_PLUGINS"

    /// The settings in `config`'s `plugins:` section, on top of the defaults.
    public static func from(_ config: ForensicLensConfig) throws -> PluginsConfig {
        try parse(config.moduleSettings["plugins"] ?? [:])
    }

    public static func parse(_ settings: [String: String]) throws -> PluginsConfig {
        var config = PluginsConfig()
        for (key, rawValue) in settings.sorted(by: { $0.key < $1.key }) {
            let value = unquoted(rawValue.trimmingCharacters(in: .whitespaces))
            switch key {
            case "enabled":
                switch value.lowercased() {
                case "true", "yes": config.enabled = true
                case "false", "no": config.enabled = false
                default: throw PluginsConfigError("plugins.enabled must be true or false, got \"\(value)\"")
                }
            case "directory":
                config.directory = value.isEmpty ? nil : value
            case "disabled":
                config.disabled = list(value)
            case "timeout":
                guard let seconds = Double(value), seconds.isFinite, (1...3600).contains(seconds) else {
                    throw PluginsConfigError("plugins.timeout must be a number of seconds from 1 to 3600, got \"\(value)\"")
                }
                config.timeout = seconds
            case "isolation":
                guard let isolation = Isolation(rawValue: value.lowercased()) else {
                    throw PluginsConfigError("plugins.isolation must be process or in-process, got \"\(value)\"")
                }
                config.isolation = isolation
            default:
                throw PluginsConfigError("unknown key \"\(key)\" under \"plugins\"")
            }
        }
        return config
    }

    /// The plugins directory to load from, or `nil` when there is none:
    /// the configured one (even if it doesn't exist, so a typo is reported),
    /// else `FORENSICLENS_PLUGINS`, else `~/.forensiclens/plugins` if it exists.
    public func resolvedDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let directory {
            return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath)
        }
        if let fromEnvironment = environment[Self.environmentKey], !fromEnvironment.isEmpty {
            return URL(fileURLWithPath: (fromEnvironment as NSString).expandingTildeInPath)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".forensiclens/plugins")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: home.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return home
    }

    static func list(_ value: String) -> [String] {
        var inner = value
        if inner.hasPrefix("["), inner.hasSuffix("]") {
            inner = String(inner.dropFirst().dropLast())
        }
        return inner.split(separator: ",").map { unquoted(String($0).trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    static func unquoted(_ value: String) -> String {
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// A `plugins:` setting that doesn't parse.
public struct PluginsConfigError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}
