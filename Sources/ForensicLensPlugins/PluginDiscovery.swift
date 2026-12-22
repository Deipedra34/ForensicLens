import Foundation

/// A plugin found on disk whose manifest passed validation.
public struct DiscoveredPlugin: Equatable, Sendable {
    /// The plugin's directory.
    public let directory: URL
    public let manifest: ValidatedManifest
    /// Its library file (not loaded yet).
    public let library: URL
}

/// A plugin that was skipped, and why.
public struct PluginProblem: Equatable, Sendable, CustomStringConvertible {
    /// Where it was: the plugin's directory (or the plugins directory itself).
    public let location: String
    public let reason: String

    public init(location: String, reason: String) {
        self.location = location
        self.reason = reason
    }

    public var description: String {
        "\(location): \(reason)"
    }
}

/// Finds plugins in a plugins directory: each subdirectory holding a
/// `forensiclens-plugin.json` is a plugin.
///
/// Only manifests are read here. A plugin whose manifest is missing a field,
/// targets an incompatible API version, or names a library that isn't there
/// is reported as a problem and skipped, without any of its code being
/// loaded.
public enum PluginDiscovery {
    public static func discover(in root: URL) -> (plugins: [DiscoveredPlugin], problems: [PluginProblem]) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return ([], [PluginProblem(location: root.path, reason: "the plugins directory doesn't exist")])
        }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            return ([], [PluginProblem(location: root.path, reason: "the plugins directory can't be read (\(error.localizedDescription))")])
        }

        var plugins: [DiscoveredPlugin] = []
        var problems: [PluginProblem] = []
        for directory in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var entryIsDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &entryIsDirectory), entryIsDirectory.boolValue else { continue }
            let manifestURL = directory.appendingPathComponent(PluginManifest.fileName)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                problems.append(PluginProblem(location: directory.lastPathComponent, reason: "no \(PluginManifest.fileName) in it"))
                continue
            }
            do {
                plugins.append(try inspect(directory, manifest: manifestURL))
            } catch let error as PluginLoadError {
                problems.append(PluginProblem(location: directory.lastPathComponent, reason: error.description))
            } catch {
                problems.append(PluginProblem(location: directory.lastPathComponent, reason: "\(error)"))
            }
        }
        return (plugins, problems)
    }

    static func inspect(_ directory: URL, manifest url: URL) throws -> DiscoveredPlugin {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw PluginLoadError.manifest(.unreadable("permission denied"))
        }
        guard data.count <= 256 * 1024 else {
            throw PluginLoadError.manifest(.unreadable("it's larger than 256 KB"))
        }
        let manifest: ValidatedManifest
        do {
            manifest = try PluginManifestValidator.parse(data)
        } catch let error as PluginManifestError {
            throw PluginLoadError.manifest(error)
        }
        let library = try PluginLibraryFile.locate(manifest.manifest, in: directory)
        return DiscoveredPlugin(directory: directory, manifest: manifest, library: library)
    }
}
